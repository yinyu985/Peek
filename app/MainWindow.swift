import AppKit
import UniformTypeIdentifiers
import ApplicationServices
import ServiceManagement

private func label(_ value: String,_ size: CGFloat = 13,_ weight: NSFont.Weight = .regular) -> NSTextField {
    let field = NSTextField(labelWithString:value)
    field.font = .systemFont(ofSize:size,weight:weight)
    field.lineBreakMode = .byTruncatingTail
    // Sidebar and row labels are strictly single-line; never wrap.
    field.usesSingleLineMode = true; field.cell?.wraps = false
    return field
}
// A shared neutral palette for the title bar, sidebar, and content.
private enum Ink {
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
    }
    private static func adaptive(_ light: NSColor,_ dark: NSColor) -> NSColor {
        NSColor(name:nil) { isDark($0) ? dark:light }
    }
    static let base = adaptive(.white,.black)
    static let popup = adaptive(.white,NSColor(srgbRed:0.110,green:0.120,blue:0.139,alpha:1))
    static let rule = adaptive(NSColor(white:0.86,alpha:1),NSColor(srgbRed:0.173,green:0.184,blue:0.204,alpha:1))
    // Preserve the icon green on the mark and switch. Small text needs more contrast on white.
    static let green = NSColor(srgbRed:103/255,green:205/255,blue:137/255,alpha:1)
    static let accent = adaptive(NSColor(srgbRed:0.025,green:0.420,blue:0.226,alpha:1),green)
    static let darkInk = NSColor(srgbRed:0.125,green:0.153,blue:0.184,alpha:1)
    static let lightInk = NSColor(srgbRed:0.902,green:0.925,blue:0.973,alpha:1)
    static let hi = adaptive(darkInk,lightInk)
    static let mid = adaptive(darkInk.withAlphaComponent(0.79),lightInk.withAlphaComponent(0.65))
    static let low = adaptive(darkInk.withAlphaComponent(0.43),lightInk.withAlphaComponent(0.34))
    static let columnTitle = adaptive(darkInk.withAlphaComponent(0.72),lightInk.withAlphaComponent(0.54))
    static let danger = adaptive(NSColor(srgbRed:0.74,green:0.12,blue:0.16,alpha:1),NSColor(srgbRed:1,green:0.60,blue:0.60,alpha:1))
    static let switchOff = adaptive(NSColor(white:0.66,alpha:1),NSColor(srgbRed:0.412,green:0.431,blue:0.471,alpha:1))
    static let shade = adaptive(.black,.white)
    static func controlBorder(enabled: Bool) -> NSColor { shade.withAlphaComponent(enabled ? 0.16:0.08) }
    static func controlFill(enabled: Bool,hovered: Bool = false,pressed: Bool = false) -> NSColor {
        shade.withAlphaComponent(!enabled ? 0.02:pressed ? 0.13:hovered ? 0.09:0.05)
    }
}
private func drawKeyboardFocus(_ control: NSControl,color: NSColor = Ink.accent,lineWidth: CGFloat = 2) {
    guard (control.window as? SettingsWindow)?.showsKeyboardFocus == true,
          control.isEnabled, control.window?.isKeyWindow == true,
          control.window?.firstResponder === control else { return }
    let ring = NSBezierPath(roundedRect:control.bounds.insetBy(dx:1.5,dy:1.5),xRadius:5,yRadius:5)
    color.setStroke(); ring.lineWidth = lineWidth; ring.stroke()
}
// NSButton supplies switch state, accessibility and keyboard handling.
// Only the track and thumb are custom, independent of the key window and system accent.
private final class MiniSwitch: NSButton {
    override init(frame: NSRect) {
        super.init(frame:frame)
        setButtonType(.switch)
        title = ""; isBordered = false; focusRingType = .none
        setAccessibilityRole(.checkBox)
    }
    override func accessibilityValue() -> Any? { state.rawValue }
    required init?(coder: NSCoder) { nil }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top:0,left:0,bottom:0,right:0) }
    override var intrinsicContentSize: NSSize { NSSize(width:38,height:22) }
    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x:bounds.maxX-29,y:bounds.midY-7.5,width:26,height:15)
        let on = state == .on
        let opacity: CGFloat = !isEnabled ? 0.45 : isHighlighted ? 0.78 : 1
        (on ? Ink.green : Ink.switchOff).withAlphaComponent(opacity).setFill()
        NSBezierPath(roundedRect:track,xRadius:7.5,yRadius:7.5).fill()
        NSColor.white.withAlphaComponent(opacity).setFill()
        NSBezierPath(ovalIn:NSRect(x:on ? track.maxX-13:track.minX+2,y:track.minY+2,width:11,height:11)).fill()
        drawKeyboardFocus(self)
    }
}
private final class NumericTextField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder(); superview?.needsDisplay = true; return result
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification); superview?.needsDisplay = true
    }
}
private enum Layout {
    static let settingsControlHeight: CGFloat = 24
    static let bindingControlHeight: CGFloat = 26
    static let rowHeight: CGFloat = 30
    static let generalRowHeight: CGFloat = 24
    static let rowSpacing: CGFloat = 2
    static let cardInset: CGFloat = 8
    static let pageInset: CGFloat = 12
    static let headerHeight: CGFloat = 28
}
// These columns fill a 428pt card, including its side insets.
// Keep slots even when their content is empty or hidden.
private enum ApplicationRowLayout {
    // Keep the shortcut and action columns fixed. English needs extra room for
    // “↓ Bottom” and “Hover only”; only the app name can truncate.
    static var widths: [CGFloat] {
        Localization.language == .english ? [24,96,70,76,66,24,24] : [24,114,60,68,66,24,24]
    }
    static let gaps: [CGFloat] = [6,6,6,6,4,4]
    static let inset: CGFloat = 10
    static let trailingInset: CGFloat = 6
}
// Column captions for the app list. Each caption aligns to the text inside its
// control, not to the control frame, so the label sits over what it names.
private final class ApplicationColumnHeader: NSView {
    private let captions: [(column: Int,title: String,centered: Bool)]
    init(captions: [(column: Int,title: String,centered: Bool)]) {
        self.captions = captions
        super.init(frame:.zero)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    private func leading(_ column: Int) -> CGFloat {
        var x = ApplicationRowLayout.inset
        for index in 0..<column { x += ApplicationRowLayout.widths[index]+ApplicationRowLayout.gaps[index] }
        return x
    }
    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize:11,weight:.medium)
        let attrs: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:Ink.columnTitle]
        let height = ("Ag" as NSString).size(withAttributes:attrs).height
        for caption in captions {
            let column = leading(caption.column)
            let width = ApplicationRowLayout.widths[caption.column]
            let text = caption.title as NSString
            let x = caption.centered ? column+(width-text.size(withAttributes:attrs).width)/2:column+PickerLayout.inset(for:width)
            text.draw(in:NSRect(x:x,y:bounds.midY-height/2,width:width,height:height),withAttributes:attrs)
        }
    }
}
// AppKit's default text/button alignment insets otherwise extend their frames
// beyond the declared column widths.
private final class ApplicationNameField: NSTextField {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top:0,left:0,bottom:0,right:0) }
}
// Clicking the card margins selects the issue. Keep row controls above it.
private final class IssueBorder: NSButton {
    var isCurrent = false {
        didSet { if isCurrent != oldValue { needsDisplay = true } }
    }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top:0,left:0,bottom:0,right:0) }
    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = isCurrent ? 1.5:1
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:width/2,dy:width/2),xRadius:7,yRadius:7)
        Ink.danger.withAlphaComponent(isCurrent ? 1:0.68).setStroke()
        path.lineWidth = width; path.stroke()
        drawKeyboardFocus(self,color:Ink.danger)
    }
}
private final class IssueFooter: NSView {
    private let message = NSTextField(wrappingLabelWithString:"")
    private lazy var collapsed = heightAnchor.constraint(equalToConstant:0)
    private lazy var expanded = [
        heightAnchor.constraint(greaterThanOrEqualToConstant:32),
        heightAnchor.constraint(equalTo:message.heightAnchor,constant:14)
    ]
    var onDetails: ((String,NSView)->Void)?

    override init(frame: NSRect) {
        super.init(frame:frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        let rule = NSBox(); rule.boxType = .separator
        message.font = .systemFont(ofSize:11); message.textColor = Ink.danger
        message.maximumNumberOfLines = 2; message.cell?.truncatesLastVisibleLine = true
        message.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        message.setContentHuggingPriority(.defaultLow,for:.horizontal)
        message.addGestureRecognizer(NSClickGestureRecognizer(target:self,action:#selector(showDetails)))
        message.setAccessibilityCustomActions([NSAccessibilityCustomAction(name:L("查看详情")) { [weak self] in
            self?.showDetails()
            return true
        }])
        for view in [rule,message] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            collapsed,rule.topAnchor.constraint(equalTo:topAnchor),rule.leadingAnchor.constraint(equalTo:leadingAnchor),
            rule.trailingAnchor.constraint(equalTo:trailingAnchor),
            message.leadingAnchor.constraint(equalTo:leadingAnchor,constant:Layout.pageInset),
            message.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-Layout.pageInset),
            message.centerYAnchor.constraint(equalTo:centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }
    @objc private func showDetails() { onDetails?(message.stringValue,message) }

    func display(_ text: String?,kind: BindingStatusKind = .error) {
        if isHidden != (text == nil) {
            isHidden = text == nil
            if isHidden {
                NSLayoutConstraint.deactivate(expanded)
                collapsed.isActive = true
            } else {
                collapsed.isActive = false
                NSLayoutConstraint.activate(expanded)
            }
        }
        message.textColor = kind == .notice ? Ink.mid:Ink.danger
        message.stringValue = text ?? ""
    }
}
private final class SettingsWindow: NSWindow {
    // Focus rings in this app are a keyboard affordance only. A mouse visit
    // must not leave a ring behind on the control it focused.
    var showsKeyboardFocus = false {
        didSet {
            if oldValue != showsKeyboardFocus { (firstResponder as? NSControl)?.needsDisplay = true }
        }
    }
    func trackFocusInput(_ event: NSEvent) {
        switch event.type {
        case .keyDown: showsKeyboardFocus = true
        case .leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel: showsKeyboardFocus = false
        default: break
        }
    }
    override func sendEvent(_ event: NSEvent) {
        trackFocusInput(event)
        super.sendEvent(event)
    }
}
private final class WindowSurface: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) { Ink.base.setFill(); bounds.fill() }
}
private final class SidebarSurface: NSView {
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) { Ink.base.setFill(); bounds.fill() }
}
private final class SidebarMark: NSImageView {
    static let markSize = NSSize(width:74,height:60)
    private static let light = PeekMark.sidebarImage(size:markSize,ink:Ink.darkInk,accent:Ink.green)
    private static let dark = PeekMark.sidebarImage(size:markSize,ink:Ink.lightInk,accent:Ink.green)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
    func refresh() { image = Ink.isDark(effectiveAppearance) ? Self.dark:Self.light }
}
private final class SectionScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let documentView, documentView.frame.height > contentView.bounds.height + 0.5 else { return }
        super.scrollWheel(with: event)
    }
}
private final class GlassCard: NSView {
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect:NSRect(x:0.5,y:0.5,width:bounds.width-1,height:bounds.height-1),xRadius:7,yRadius:7)
        Ink.shade.withAlphaComponent(0.04).setFill(); path.fill()
        Ink.shade.withAlphaComponent(0.08).setStroke(); path.lineWidth = 1; path.stroke()
    }
}
private final class TopAlignedStack: NSStackView {
    override var isFlipped: Bool { true }
}
// Button captions and menu items share the same text and indicator columns.
private enum PickerLayout {
    static let rowHeight: CGFloat = 28
    static let padding: CGFloat = 3
    // Keep extra room for “↓ Bottom” and “Hover only” in the narrow list columns.
    static func inset(for width: CGFloat) -> CGFloat { width <= 84 ? 4:6 }
    static let indicatorWidth: CGFloat = 6
    static let indicatorGap: CGFloat = 4
    static func font(in bounds: NSRect) -> NSFont { .systemFont(ofSize:bounds.width <= 84 ? 11:12) }
    static func textRect(in bounds: NSRect) -> NSRect {
        let inset = inset(for:bounds.width)
        let height = ("Ag" as NSString).size(withAttributes:[.font:font(in:bounds)]).height
        return NSRect(x:bounds.minX+inset,y:bounds.midY-height/2,
                      width:bounds.width-inset*2-indicatorWidth-indicatorGap,height:height)
    }
    static func indicatorRect(in bounds: NSRect) -> NSRect {
        NSRect(x:bounds.maxX-inset(for:bounds.width)-indicatorWidth,y:bounds.midY-3,width:indicatorWidth,height:6)
    }
    static func drawTitle(_ title: String,in bounds: NSRect,color: NSColor) {
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(in:textRect(in:bounds),withAttributes:[.font:font(in:bounds),.foregroundColor:color,.paragraphStyle:paragraph])
    }
}
// Actions, the direction picker and directory links share one text-only style.
// NSButton still supplies keyboard activation and accessibility, but never a bezel.
private class ActionButton: NSButton {
    override var isOpaque: Bool { false }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top:0,left:0,bottom:0,right:0) }
    var showsDisclosure: Bool { false }
    var disclosureExpanded = false { didSet { needsDisplay = true; setAccessibilityValue(showsDisclosure ? (disclosureExpanded ? L("已展开"):L("已收起")):nil) } }
    var isRowAction = false
    var isNavigation = false
    var isChip = false
    // One primary action per page; only its text uses the accent color.
    var isPrimary = false
    var isSecondary = false
    var isRecordingShortcut = false { didSet { needsDisplay = true } }
    var hasError = false { didSet { needsDisplay = true } }
    private(set) var hovered = false
    var actionBlock: (()->Void)?
    init(_ title: String, action: @escaping ()->Void) {
        super.init(frame:.zero); self.title = title; isBordered = false; focusRingType = .none
        setButtonType(.momentaryPushIn); font = .systemFont(ofSize:12)
        actionBlock = action; target = self; self.action = #selector(invoke)
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        let width = (title as NSString).size(withAttributes:[.font:font ?? NSFont.systemFont(ofSize:12)]).width
        return NSSize(width:ceil(width)+16+(image == nil ? 0:18)+(showsDisclosure ? 20:0),height:28)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let selected = isNavigation && state == .on
        let radius: CGFloat = isNavigation ? 6:5
        if selected {
            let pill = NSBezierPath(roundedRect:NSRect(x:0.5,y:0.5,width:bounds.width-1,height:bounds.height-1),xRadius:radius,yRadius:radius)
            Ink.accent.withAlphaComponent(0.10).setFill(); pill.fill()
            Ink.accent.withAlphaComponent(0.34).setStroke(); pill.lineWidth = 1; pill.stroke()
        } else if isRowAction && isEnabled && (hovered || isHighlighted) {
            Ink.danger.withAlphaComponent(isHighlighted ? 0.20:0.13).setFill()
            NSBezierPath(roundedRect:bounds,xRadius:radius,yRadius:radius).fill()
        } else if isChip {
            let pill = NSBezierPath(roundedRect:NSRect(x:0.5,y:0.5,width:bounds.width-1,height:bounds.height-1),xRadius:radius,yRadius:radius)
            Ink.controlFill(enabled:isEnabled,hovered:hovered,pressed:isHighlighted).setFill(); pill.fill()
            (hasError ? Ink.danger:isRecordingShortcut ? Ink.accent:Ink.controlBorder(enabled:isEnabled)).setStroke()
            pill.lineWidth = isRecordingShortcut ? 1.5:1; pill.stroke()
        }
        let color: NSColor
        if hasError { color = Ink.danger }
        else if isRecordingShortcut { color = Ink.accent }
        else if !isEnabled { color = Ink.low }
        else if isRowAction { color = hovered || isHighlighted ? Ink.danger:Ink.mid }
        else if selected { color = Ink.hi }
        else if isChip { color = isPrimary ? Ink.accent:isSecondary ? Ink.mid:Ink.hi }
        else { color = hovered || isHighlighted ? Ink.hi : Ink.mid }
        let size = font?.pointSize ?? 12
        let typeface = selected ? NSFont.systemFont(ofSize:size,weight:.semibold) : font ?? NSFont.systemFont(ofSize:size)
        let attrs: [NSAttributedString.Key:Any] = [.font:typeface,.foregroundColor:color]
        let textSize = (title as NSString).size(withAttributes:attrs)
        let iconSide: CGFloat = isNavigation ? 16:12
        let imageWidth: CGFloat = image == nil ? 0:iconSide+(isNavigation ? 8:6)
        let x = title.isEmpty && image != nil ? (bounds.width-iconSide)/2 : alignment == .left ? (isNavigation ? 12:10):max(4,(bounds.width-textSize.width-imageWidth)/2)
        if let image {
            let tint = NSImage.SymbolConfiguration(paletteColors:[color])
            let config = isRowAction ? NSImage.SymbolConfiguration(pointSize:12,weight:.medium).applying(tint):tint
            let tinted = image.withSymbolConfiguration(config) ?? image
            let size = isRowAction ? tinted.size:NSSize(width:iconSide,height:iconSide)
            tinted.draw(in:NSRect(x:isRowAction ? bounds.midX-size.width/2:x,y:bounds.midY-size.height/2,width:size.width,height:size.height),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingMiddle
        paragraph.alignment = alignment == .left ? .left:.center
        var textAttrs = attrs; textAttrs[.paragraphStyle] = paragraph
        let textX = alignment == .left ? x+imageWidth:4+imageWidth
        (title as NSString).draw(in:NSRect(x:textX,y:bounds.midY-textSize.height/2,width:max(0,bounds.width-textX-4),height:textSize.height),withAttributes:textAttrs)
        if !isRecordingShortcut { drawKeyboardFocus(self) }
    }
    override func becomeFirstResponder() -> Bool { let result = super.becomeFirstResponder(); needsDisplay = true; return result }
    override func resignFirstResponder() -> Bool { let result = super.resignFirstResponder(); needsDisplay = true; return result }
    override func keyDown(with event: NSEvent) {
        if showsDisclosure && [UInt16(125),126,36,49].contains(event.keyCode) { performClick(nil) }
        else { super.keyDown(with:event) }
    }
    @objc private func invoke() {
        // Starting a sheet inside the action must not leave the origin pressed.
        highlight(false)
        if !isNavigation { state = .off }
        actionBlock?()
    }
}
// All dropdowns share the same surface, rows and anchor geometry.
private final class PickerSurface: NSView {
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect:NSRect(x:0.5,y:0.5,width:bounds.width-1,height:bounds.height-1),xRadius:5,yRadius:5)
        Ink.popup.setFill(); path.fill()
        Ink.rule.setStroke(); path.lineWidth = 1; path.stroke()
    }
}
private final class PickerRow: NSButton {
    var keyboardFocused = false { didSet { needsDisplay = true } }
    private var hovered = false
    private let selected: Bool
    override var isOpaque: Bool { false }
    init(_ title: String,selected: Bool) {
        self.selected = selected
        super.init(frame:.zero); self.title = title
        isBordered = false; focusRingType = .none; setButtonType(.momentaryChange)
        font = .systemFont(ofSize:12)
    }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            Ink.controlFill(enabled:true,hovered:hovered,pressed:isHighlighted).setFill()
            NSBezierPath(roundedRect:bounds.insetBy(dx:PickerLayout.padding,dy:1),xRadius:4,yRadius:4).fill()
        }
        PickerLayout.drawTitle(title,in:bounds,color:selected ? Ink.accent:Ink.hi)
        if selected {
            let slot = PickerLayout.indicatorRect(in:bounds)
            Ink.accent.setFill(); NSBezierPath(ovalIn:NSRect(x:slot.midX-2,y:slot.midY-2,width:4,height:4)).fill()
        }
        if keyboardFocused {
            let ring = NSBezierPath(roundedRect:bounds.insetBy(dx:PickerLayout.padding+0.5,dy:0.5),xRadius:4,yRadius:4)
            Ink.accent.setStroke(); ring.lineWidth = 1; ring.stroke()
        }
    }
}
// Hand-drawn stepper: a clear editable box between two glyph buttons, so it
// reads as "you can type here" without borrowing system control chrome.
private final class NumericFieldBox: NSView {
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect:NSRect(x:0.5,y:0.5,width:bounds.width-1,height:bounds.height-1),xRadius:5,yRadius:5)
        let field = subviews.first as? NSTextField
        Ink.controlFill(enabled:field?.isEnabled == true).setFill(); path.fill()
        let editing = field?.currentEditor() != nil
        (editing ? Ink.accent:Ink.controlBorder(enabled:field?.isEnabled == true)).setStroke()
        path.lineWidth = editing ? 2:1; path.stroke()
    }
}
private final class StepGlyphButton: NSButton {
    var plus = true
    var hovered = false
    var actionBlock: (()->Void)?
    init(plus: Bool, action: @escaping ()->Void) {
        super.init(frame:.zero); self.plus = plus; actionBlock = action
        isBordered = false; focusRingType = .none; setButtonType(.momentaryChange)
        target = self; self.action = #selector(invoke)
    }
    required init?(coder: NSCoder) { nil }
    override func becomeFirstResponder() -> Bool { let result = super.becomeFirstResponder(); needsDisplay = true; return result }
    override func resignFirstResponder() -> Bool { let result = super.resignFirstResponder(); needsDisplay = true; return result }
    @objc private func invoke() { highlight(false); state = .off; actionBlock?() }
    override var isOpaque: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:5,yRadius:5)
        Ink.controlFill(enabled:isEnabled,hovered:hovered,pressed:isHighlighted).setFill(); path.fill()
        Ink.controlBorder(enabled:isEnabled).setStroke(); path.lineWidth = 1; path.stroke()
        let ink = !isEnabled ? Ink.low:(hovered || isHighlighted ? Ink.hi:Ink.mid)
        ink.setStroke()
        let glyph = NSBezierPath(); glyph.lineWidth = 1.4; glyph.lineCapStyle = .round
        let cx = bounds.midX, cy = bounds.midY, arm: CGFloat = 3.5
        glyph.move(to:NSPoint(x:cx-arm,y:cy)); glyph.line(to:NSPoint(x:cx+arm,y:cy))
        if plus { glyph.move(to:NSPoint(x:cx,y:cy-arm)); glyph.line(to:NSPoint(x:cx,y:cy+arm)) }
        glyph.stroke()
        drawKeyboardFocus(self)
    }
}
private enum NumericSetting: String, CaseIterable {
    case revealWidth, showDelay, hideDelay, showDuration, hideDuration
    var title: String {
        switch self { case .revealWidth: return L("露出宽度"); case .showDelay: return L("停留后展开"); case .hideDelay: return L("离开后收起"); case .showDuration: return L("展开时长"); case .hideDuration: return L("收起时长") }
    }
    var isDelay: Bool { self == .showDelay || self == .hideDelay }
    var step: Double { self == .revealWidth ? 1:isDelay ? 0.1:0.01 }
    var limit: Double { self == .revealWidth ? 100:self == .showDelay ? 5:self == .hideDelay ? 10:1 }
    var unit: String { self == .revealWidth ? L("像素"):L("秒") }
    func formatted(_ value: Double) -> String { String(format:self == .revealWidth ? "%.0f":"%.2f",value) }
    func value(in settings: HoverSettings) -> Double {
        switch self {
        case .revealWidth: return settings.revealWidth
        case .showDelay: return settings.showDelay
        case .hideDelay: return settings.hideDelay
        case .showDuration: return settings.showDuration
        case .hideDuration: return settings.hideDuration
        }
    }
    func normalized(_ value: Double) -> Double {
        let scale = self == .revealWidth ? 1:isDelay ? 10.0:100.0
        return max(0,min(limit,(value*scale).rounded()/scale))
    }
    func save(_ value: Double,to store: BindingStore) throws {
        switch self {
        case .revealWidth: try store.configureHover(revealWidth:value)
        case .showDelay: try store.configureHover(showDelay:value)
        case .hideDelay: try store.configureHover(hideDelay:value)
        case .showDuration: try store.configureHover(showDuration:value)
        case .hideDuration: try store.configureHover(hideDuration:value)
        }
    }
}
private final class DropdownButton: ActionButton {
    override var showsDisclosure: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let surface = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:5,yRadius:5)
        let active = isEnabled && (hovered || disclosureExpanded || isHighlighted)
        Ink.controlFill(enabled:isEnabled,hovered:active,pressed:isHighlighted).setFill(); surface.fill()
        Ink.controlBorder(enabled:isEnabled).setStroke(); surface.lineWidth = 1; surface.stroke()
        let color = isEnabled ? Ink.hi:Ink.low
        PickerLayout.drawTitle(title,in:bounds,color:color)
        let slot = PickerLayout.indicatorRect(in:bounds)
        let direction: CGFloat = (isFlipped ? 1:-1) * (disclosureExpanded ? -1:1)
        let arrow = NSBezierPath(); arrow.lineWidth = 1.2; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
        arrow.move(to:NSPoint(x:slot.minX,y:slot.midY-direction))
        arrow.line(to:NSPoint(x:slot.midX,y:slot.midY+2*direction))
        arrow.line(to:NSPoint(x:slot.maxX,y:slot.midY-direction))
        (isEnabled ? Ink.mid:Ink.low).setStroke(); arrow.stroke()
        if !disclosureExpanded { drawKeyboardFocus(self) }
    }
}
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let store: BindingStore
    let hotkeys: GlobalShortcutManager
    private let mainPage = NSView()
    private let settingsPage = NSView()
    private let generalPage = NSView()
    private let aboutPage = NSView()
    private let updates: UpdateChecker
    private let updateStatus = label("",12)
    private let updateBadge = NSView()
    private let updateProgress = NSProgressIndicator()
    private lazy var updateButton = ActionButton(L("检查更新")) { [weak self] in
        guard let self else { return }
        switch self.updates.state {
        case .available(let release):
            if release.hasInstaller { self.updates.download() }
            else { NSWorkspace.shared.open(release.destination) }
        case .ready, .unwritable: self.updates.install()
        default: self.updates.check()
        }
    }
    private let rows = TopAlignedStack()
    private var columnSpacing: NSLayoutConstraint?
    private var columnHeight: NSLayoutConstraint?
    private let columnHeader = ApplicationColumnHeader(captions:[
        (2,L("隐藏位置"),false),(3,L("触发方式"),false),(4,L("快捷键"),true)
    ])
    private let settingsRows = TopAlignedStack()
    private let generalRows = TopAlignedStack()
    private let emptyState = TopAlignedStack()
    private var numericFields: [NumericSetting:NSTextField] = [:]
    private var numericControls: [NumericSetting:[NSControl]] = [:]
    private var numericLabels: [NumericSetting:[NSTextField]] = [:]
    private var switches: [String:MiniSwitch] = [:]
    private weak var launchButton: DropdownButton?
    private weak var modeButton: DropdownButton?
    private var pickerRows: [PickerRow] = []
    private var pickerIndex = 0
    private let footer = IssueFooter()
    private var pageError = ""
    private var recordingError = ""
    private var selectedIssue: UUID?
    private var navigationButtons: [NSButton] = []
    private(set) var currentSection = 0
    private var recorderButton: ActionButton?
    private var shortcutButtons: [UUID:ActionButton] = [:]
    private var directionButtons: [UUID:DropdownButton] = [:]
    private var triggerButtons: [UUID:DropdownButton] = [:]
    private var issueBorders: [UUID:IssueBorder] = [:]
    private var recordingTimer: Timer?
    private var recordingPulse = false
    var onPrepareChange: ((UUID,@escaping (Bool)->Void)->Void)?
    var onBindingRemoved: ((UUID)->Void)?
    var onPauseChanged: ((AppBinding)->Void)?
    var onBindingsChanged: (()->Void)?
    var onRecordingChanged: ((Bool)->Void)?
    var onMenuBarIconChanged: (()->Void)?
    var onLanguageChanged: (()->Void)?
    private(set) var brandIcon: NSImageView!
    private(set) var bindingStatus: [UUID:(message:String,kind:BindingStatusKind)] = [:]
    private var pickerSelection: ((Int)->Void)?
    private weak var pickerAnchor: ActionButton?
    private(set) var selectionPanel: NSPanel?
    private var selectionMonitor: Any?
    private var spaceHelpPopover: NSPopover?
    func closeOptions() { closeSelection(); spaceHelpPopover?.close() }
    private lazy var permissionButton = ActionButton("") { [weak self] in self?.openAccessibility() }
    private var lastPermission: Bool?
    private var monitor: Any?
    private var recordingID: UUID?
    private(set) var lastPanel: NSOpenPanel?
    private var sections: [NSView] { [mainPage,settingsPage,generalPage,aboutPage] }
    var showsKeyboardFocus: Bool { (window as? SettingsWindow)?.showsKeyboardFocus == true }
    init(store: BindingStore,hotkeys: GlobalShortcutManager,updates: UpdateChecker) {
        self.updates = updates
        self.store = store; self.hotkeys = hotkeys
        let window = SettingsWindow(contentRect:NSRect(x:0,y:0,width:600,height:340),styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.contentView = WindowSurface(frame:NSRect(x:0,y:0,width:600,height:340))
        window.title = "Peek"; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.backgroundColor = Ink.base
        // Fixed size: the window is a fixed panel, the app list scrolls instead.
        window.isReleasedWhenClosed = false
        // The panel is transient. Restorable windows made macOS prompt to restore
        // them after a forced quit, which blocked launch and left openWindow nil.
        window.isRestorable = false
        super.init(window:window); window.delegate = self; window.center()
        build(); window.setContentSize(NSSize(width:600,height:340)); reload(); showApps()
    }
    required init?(coder: NSCoder) { nil }
    deinit {
        recordingTimer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let selectionMonitor { NSEvent.removeMonitor(selectionMonitor) }
    }
    private func build() {
        guard let root = window?.contentView else { return }
        let sidebar = SidebarSurface(); sidebar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebar)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo:root.leadingAnchor),sidebar.topAnchor.constraint(equalTo:root.topAnchor),sidebar.bottomAnchor.constraint(equalTo:root.bottomAnchor),sidebar.widthAnchor.constraint(equalToConstant:148)
        ])
        root.addSubview(footer)
        footer.onDetails = { [weak self] message,anchor in
            self?.revealIssue()
            self?.showHelp(message,from:anchor)
        }
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo:sidebar.trailingAnchor),
            footer.trailingAnchor.constraint(equalTo:root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo:root.bottomAnchor)
        ])
        for page in sections {
            page.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(page)
            NSLayoutConstraint.activate([
                page.leadingAnchor.constraint(equalTo:sidebar.trailingAnchor),page.trailingAnchor.constraint(equalTo:root.trailingAnchor),
                page.topAnchor.constraint(equalTo:root.topAnchor),page.bottomAnchor.constraint(equalTo:footer.topAnchor)
            ])
        }
        // Single hairline between sidebar and content.
        let rule = NSBox(); rule.boxType = .custom; rule.fillColor = Ink.rule; rule.borderColor = Ink.rule
        rule.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo:sidebar.trailingAnchor),rule.topAnchor.constraint(equalTo:root.topAnchor),
            rule.bottomAnchor.constraint(equalTo:root.bottomAnchor),rule.widthAnchor.constraint(equalToConstant:1)
        ])
        let markSize = SidebarMark.markSize
        let mark = SidebarMark()
        brandIcon = mark
        brandIcon.imageScaling = .scaleNone
        brandIcon.setAccessibilityElement(false)
        brandIcon.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview(brandIcon)
        mark.refresh()
        let brandName = label("Peek",15,.semibold)
        brandName.textColor = Ink.hi
        brandName.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview(brandName)
        NSLayoutConstraint.activate([
            brandIcon.topAnchor.constraint(equalTo:sidebar.topAnchor,constant:40),brandIcon.centerXAnchor.constraint(equalTo:sidebar.centerXAnchor),
            brandIcon.widthAnchor.constraint(equalToConstant:markSize.width),brandIcon.heightAnchor.constraint(equalToConstant:markSize.height),
            brandName.topAnchor.constraint(equalTo:brandIcon.bottomAnchor,constant:2),brandName.centerXAnchor.constraint(equalTo:brandIcon.centerXAnchor)
        ])
        let apps = ActionButton(L("应用")) { [weak self] in self?.showApps() }
        apps.image = NSImage(systemSymbolName:"square.grid.2x2",accessibilityDescription:nil)
        let settings = ActionButton(L("收放")) { [weak self] in self?.showSettings() }
        settings.image = NSImage(systemSymbolName:"arrow.right.to.line",accessibilityDescription:nil)
        let general = ActionButton(L("通用")) { [weak self] in self?.showGeneral() }
        general.image = NSImage(systemSymbolName:"gearshape",accessibilityDescription:nil)
        let about = ActionButton(L("关于")) { [weak self] in self?.navigate(to:3) }
        about.image = NSImage(systemSymbolName:"info.circle",accessibilityDescription:nil)
        about.setAccessibilityLabel(L("关于"))
        for button in [apps,settings,general,about] {
            button.isNavigation = true; button.alignment = .left; button.font = .systemFont(ofSize:13)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant:32).isActive = true
            button.widthAnchor.constraint(equalToConstant:124).isActive = true
        }
        apps.setAccessibilityLabel(L("应用")); settings.setAccessibilityLabel(L("收放")); general.setAccessibilityLabel(L("通用"))
        navigationButtons = [apps,settings,general,about]
        let nav = NSStackView(views:[apps,settings,general,about]); nav.orientation = .vertical; nav.alignment = .leading; nav.spacing = Layout.rowSpacing
        nav.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview(nav)
        NSLayoutConstraint.activate([
            nav.topAnchor.constraint(equalTo:brandName.bottomAnchor,constant:18),nav.leadingAnchor.constraint(equalTo:sidebar.leadingAnchor,constant:12)
        ])
        let add = ActionButton(L("新增应用")) { [weak self] in self?.addApplication() }
        add.image = NSImage(systemSymbolName:"plus",accessibilityDescription:nil)
        add.keyEquivalent = "n"; add.keyEquivalentModifierMask = .command
        add.isChip = true; add.isPrimary = true; add.setContentCompressionResistancePriority(.required,for:.horizontal)
        add.setAccessibilityLabel(L("新增应用"))
        add.widthAnchor.constraint(greaterThanOrEqualToConstant:96).isActive = true
        let header = NSStackView(views:[label(L("应用"),20,.semibold),NSView(),add]); header.orientation = .horizontal
        for stack in [rows,settingsRows,generalRows] { stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = Layout.rowSpacing }
        rows.spacing = 4
        let emptyTitle = label(L("尚未添加应用"),14,.medium); emptyTitle.textColor = Ink.hi
        let emptyHelp = NSTextField(wrappingLabelWithString:L("点击“新增应用”，选择隐藏位置和触发方式。"))
        emptyHelp.font = .systemFont(ofSize:12); emptyHelp.textColor = Ink.mid
        emptyState.orientation = .vertical; emptyState.alignment = .leading; emptyState.spacing = 8
        emptyState.addArrangedSubview(emptyTitle); emptyState.addArrangedSubview(emptyHelp)
        buildSection(mainPage,views:[header,emptyState,rows])
        buildSection(settingsPage,views:[label(L("收放"),20,.semibold),settingsRows])
        buildSection(generalPage,views:[label(L("通用"),20,.semibold),settingsCard(generalRows)])
        buildAbout()
    }
    private func buildAbout() {
        let version = label(updates.version,11)
        version.font = .monospacedSystemFont(ofSize:11,weight:.regular)
        version.textColor = Ink.accent
        version.setAccessibilityLabel(L("版本：{0}",updates.version))
        let badge = NSStackView(views:[version])
        badge.edgeInsets = NSEdgeInsets(top:3,left:7,bottom:3,right:7)
        badge.wantsLayer = true
        badge.layer?.backgroundColor = Ink.green.withAlphaComponent(0.16).cgColor
        badge.layer?.cornerRadius = 4
        badge.widthAnchor.constraint(equalTo:version.widthAnchor,constant:14).isActive = true
        let heading = NSStackView(views:[label("Peek",17,.semibold),badge,NSView()])
        heading.alignment = .centerY; heading.spacing = 8
        let description = label(L("用快捷键或屏幕边缘 Hover 收起、唤出窗口。"),12)
        description.textColor = Ink.mid
        let url = PeekRelease.project
        let project = label(url.absoluteString,12)
        project.allowsEditingTextAttributes = true; project.isSelectable = true
        project.attributedStringValue = NSAttributedString(string:url.absoluteString,attributes:[
            .font:NSFont.systemFont(ofSize:12),.link:url,.foregroundColor:Ink.accent,
            .underlineStyle:NSUnderlineStyle.single.rawValue
        ])
        project.toolTip = url.absoluteString
        let info = TopAlignedStack(views:[heading,description,project])
        info.orientation = .vertical; info.alignment = .leading; info.spacing = 8

        let controls = TopAlignedStack()
        controls.orientation = .vertical; controls.alignment = .leading; controls.spacing = 4
        addSwitchRow(L("自动检查更新"),isOn:updates.automatic,action:#selector(automaticUpdatesChanged(_:)),to:controls)
        let divider = NSBox(); divider.boxType = .separator
        controls.addArrangedSubview(divider)
        updateProgress.style = .spinning
        updateProgress.controlSize = .small
        updateProgress.setAccessibilityElement(false)
        updateButton.isChip = true
        updateButton.isSecondary = true
        updateButton.font = .systemFont(ofSize:12,weight:.medium)
        updateButton.heightAnchor.constraint(equalToConstant:Layout.settingsControlHeight).isActive = true
        updateButton.setContentCompressionResistancePriority(.required,for:.horizontal)
        updateStatus.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let actions = NSStackView(views:[updateProgress,updateStatus,NSView(),updateButton])
        actions.alignment = .centerY; actions.spacing = 8
        controls.addArrangedSubview(actions)
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalTo:controls.widthAnchor),
            actions.widthAnchor.constraint(equalTo:controls.widthAnchor),
            actions.heightAnchor.constraint(equalToConstant:Layout.rowHeight)
        ])
        buildSection(aboutPage,views:[label(L("关于"),20,.semibold),settingsCard(info),settingsCard(controls)])

        let about = navigationButtons[3]
        updateBadge.wantsLayer = true
        updateBadge.layer?.cornerRadius = 3
        updateBadge.layer?.backgroundColor = Ink.green.cgColor
        updateBadge.translatesAutoresizingMaskIntoConstraints = false
        about.addSubview(updateBadge)
        NSLayoutConstraint.activate([
            updateBadge.widthAnchor.constraint(equalToConstant:6),updateBadge.heightAnchor.constraint(equalToConstant:6),
            updateBadge.centerYAnchor.constraint(equalTo:about.centerYAnchor),updateBadge.trailingAnchor.constraint(equalTo:about.trailingAnchor,constant:-12)
        ])
        updates.onChange = { [weak self] in self?.refreshUpdateStatus() }
        refreshUpdateStatus()
    }
    @objc private func automaticUpdatesChanged(_ sender: MiniSwitch) {
        updates.automatic = sender.state == .on
    }
    private func refreshUpdateStatus() {
        let available = updates.state.release
        let busy = updates.state.busy
        var action = L("检查更新")
        updateStatus.textColor = Ink.mid
        switch updates.state {
        case .idle: updateStatus.stringValue = L("软件更新")
        case .checking:
            updateStatus.stringValue = L("正在检查更新…")
        case .current:
            updateStatus.stringValue = L("暂无可用更新")
            updateStatus.textColor = Ink.accent
        case .failed:
            updateStatus.stringValue = L("检查失败，请重试")
            updateStatus.textColor = Ink.danger
        case .available(let release):
            action = release.hasInstaller ? L("下载更新"):L("查看发布页")
            updateStatus.stringValue = L("发现新版本 {0}",release.version)
        case .downloading(let release):
            action = L("下载更新")
            updateStatus.stringValue = L("正在下载 {0}…",release.version)
        case .downloadFailed:
            updateStatus.stringValue = L("下载或校验失败，请重试")
            updateStatus.textColor = Ink.danger
        case .ready(let release):
            action = L("安装并重启")
            updateStatus.stringValue = L("{0} 已下载，可以安装",release.version)
        case .installing:
            action = L("安装并重启")
            updateStatus.stringValue = L("正在验证和安装更新…")
        case .installFailed:
            updateStatus.stringValue = L("安装失败，已保留原版")
            updateStatus.textColor = Ink.danger
        case .unwritable:
            action = L("安装并重启")
            updateStatus.stringValue = L("请将 Peek 移到可写的应用程序目录")
            updateStatus.textColor = Ink.danger
        }
        updateStatus.toolTip = updateStatus.stringValue
        updateProgress.isHidden = !busy
        if busy { updateProgress.startAnimation(nil) } else { updateProgress.stopAnimation(nil) }
        updateButton.isEnabled = !busy
        updateButton.isPrimary = available != nil
        updateButton.title = action
        updateButton.toolTip = available?.destination.absoluteString
        updateButton.invalidateIntrinsicContentSize()
        updateBadge.isHidden = available == nil
        navigationButtons[3].setAccessibilityLabel(available == nil ? L("关于"):L("关于，有可用更新"))
    }
    // The same outer width as application cards, with a single shared inset.
    private func settingsCard(_ content: NSStackView) -> NSView {
        let card = GlassCard(); card.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo:card.topAnchor,constant:Layout.cardInset),
            content.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:-Layout.cardInset),
            content.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:12),
            content.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-12)
        ])
        return card
    }
    private func buildSection(_ page: NSView,views: [NSView]) {
        guard let header = views.first else { return }
        let scroll = SectionScrollView()
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false; scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none; scroll.horizontalScrollElasticity = .none
        let headerArea = NSView(); headerArea.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false; scroll.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(headerArea); headerArea.addSubview(header); page.addSubview(scroll)
        let contentTop: NSLayoutConstraint
        if page === mainPage {
            page.addSubview(columnHeader); columnHeader.translatesAutoresizingMaskIntoConstraints = false
            let height = columnHeader.heightAnchor.constraint(equalToConstant:16); columnHeight = height
            let gap = scroll.topAnchor.constraint(equalTo:columnHeader.bottomAnchor,constant:6); columnSpacing = gap
            NSLayoutConstraint.activate([height,columnHeader.topAnchor.constraint(equalTo:headerArea.bottomAnchor,constant:18),columnHeader.leadingAnchor.constraint(equalTo:scroll.leadingAnchor),columnHeader.trailingAnchor.constraint(equalTo:scroll.trailingAnchor)])
            contentTop = gap
        } else { contentTop = scroll.topAnchor.constraint(equalTo:headerArea.bottomAnchor,constant:page === generalPage ? 10:18) }
        NSLayoutConstraint.activate([
            headerArea.topAnchor.constraint(equalTo:page.topAnchor,constant:40),
            headerArea.leadingAnchor.constraint(equalTo:page.leadingAnchor,constant:Layout.pageInset),
            headerArea.trailingAnchor.constraint(equalTo:page.trailingAnchor,constant:-Layout.pageInset),
            headerArea.heightAnchor.constraint(equalToConstant:Layout.headerHeight),
            header.leadingAnchor.constraint(equalTo:headerArea.leadingAnchor),header.trailingAnchor.constraint(equalTo:headerArea.trailingAnchor),
            header.centerYAnchor.constraint(equalTo:headerArea.centerYAnchor),
            contentTop,scroll.leadingAnchor.constraint(equalTo:page.leadingAnchor,constant:Layout.pageInset),
            scroll.trailingAnchor.constraint(equalTo:page.trailingAnchor,constant:-Layout.pageInset),scroll.bottomAnchor.constraint(equalTo:page.bottomAnchor,constant:-Layout.pageInset)
        ])
        let content = TopAlignedStack(views:Array(views.dropFirst()))
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 18
        content.translatesAutoresizingMaskIntoConstraints = false; scroll.documentView = content
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo:scroll.contentView.trailingAnchor),
            content.topAnchor.constraint(equalTo:scroll.contentView.topAnchor)
        ])
        for view in views.dropFirst() { view.widthAnchor.constraint(equalTo:content.widthAnchor).isActive = true }
    }
    @objc func showApps() { navigate(to:0) }
    @objc func showSettings() { navigate(to:1) }
    @objc func showGeneral() { reloadGeneral(); navigate(to:2) }
    func setShowsKeyboardFocus(_ value: Bool) { (window as? SettingsWindow)?.showsKeyboardFocus = value }
    func focusLanguagePicker() {
        if let button = generalRows.arrangedSubviews.first?.subviews.compactMap({ $0 as? DropdownButton }).first {
            window?.makeFirstResponder(button)
        }
    }
    private func navigate(to index: Int) {
        window?.makeFirstResponder(nil); stopRecording(); closeOptions()
        if currentSection != index { pageError = "" }
        currentSection = index
        refreshIssues()
        for (i,page) in sections.enumerated() { page.isHidden = i != index }
        for (i,button) in navigationButtons.enumerated() {
            button.state = i == index ? .on:.off; button.needsDisplay = true
        }
    }
    private func addSwitchRow(_ title: String,isOn: Bool,action: Selector,to stack: NSStackView,spaceHelp: Bool = false,topHelp: Bool = false) {
        let row = NSView(); row.translatesAutoresizingMaskIntoConstraints = false
        let caption = label(title,13); caption.textColor = Ink.mid
        let toggle = MiniSwitch()
        toggle.state = isOn ? .on:.off
        toggle.target = self; toggle.action = action
        switches[NSStringFromSelector(action)] = toggle
        toggle.setAccessibilityLabel(title)
        caption.translatesAutoresizingMaskIntoConstraints = false; toggle.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(caption); row.addSubview(toggle); stack.addArrangedSubview(row)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo:stack.widthAnchor),row.heightAnchor.constraint(equalToConstant:stack === generalRows ? Layout.generalRowHeight:Layout.rowHeight),
            caption.leadingAnchor.constraint(equalTo:row.leadingAnchor),caption.centerYAnchor.constraint(equalTo:row.centerYAnchor),
            caption.trailingAnchor.constraint(lessThanOrEqualTo:toggle.leadingAnchor,constant:-12),
            toggle.trailingAnchor.constraint(equalTo:row.trailingAnchor,constant:stack === generalRows ? -24:0),toggle.centerYAnchor.constraint(equalTo:row.centerYAnchor)
        ])
        if spaceHelp || topHelp {
            addGeneralHelp(to:row,
                label:topHelp ? L("顶部收放说明"):L("桌面切换说明"),
                toolTip:topHelp ? L("顶部可最小化窗口或隐藏整个应用。点击查看影响范围和动画说明。"):L("关闭：只在当前桌面收放。开启：允许激活窗口时切换到它所在的桌面，不搬动窗口的桌面归属。推荐把应用分配给所有桌面。"),
                action:topHelp ? #selector(showTopHelp(_:)):#selector(showSpaceHelp(_:)))
        }
    }
    private func addGeneralHelp(to row: NSView,label: String,toolTip: String,action: Selector) {
        let info = NSButton(image:NSImage(systemSymbolName:"info.circle",accessibilityDescription:label)!,target:self,action:action)
        info.isBordered = false; info.contentTintColor = Ink.mid
        info.setAccessibilityLabel(label)
        info.toolTip = toolTip
        info.setAccessibilityHelp(toolTip)
        info.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(info)
        NSLayoutConstraint.activate([
            info.trailingAnchor.constraint(equalTo:row.trailingAnchor),
            info.centerYAnchor.constraint(equalTo:row.centerYAnchor),
            info.widthAnchor.constraint(equalToConstant:18),
            info.heightAnchor.constraint(equalToConstant:22)
        ])
    }
    @objc private func showTopHelp(_ sender: NSButton) {
        showHelp(L("macOS 和许多应用会限制窗口移出屏幕顶部。\n\n最小化窗口：只收起绑定窗口。隐藏整个应用：同一应用的所有窗口一起隐藏，恢复时将绑定窗口置前，保留原位置和尺寸。\n\n两种方式都通过顶部对应区段或快捷键恢复，鼠标移开后按离开延迟收起。停留和离开延迟有效；过渡由 macOS 控制，不使用 Peek 的展开、收起时长。\n\n关闭后，位置菜单移除“顶部”，已有顶部绑定暂停收起，已收起的窗口仍可召回。"),from:sender)
    }
    @objc private func showTopModeHelp(_ sender: NSButton) {
        showHelp(L("隐藏整个应用会同时隐藏该应用的所有窗口。\n\n如果应用有多个窗口，例如浏览器或 Finder，建议使用“最小化窗口”，只收起绑定窗口。\n\n此设置统一用于所有选择顶部收放的应用。"),from:sender)
    }
    @objc private func showSpaceHelp(_ sender: NSButton) {
        showHelp(L("关闭：只在当前桌面收放。\n\n开启：Hover 或快捷键可能切走当前桌面，转到窗口所在的桌面。不会把窗口搬到当前桌面；能否切换由 macOS 决定。\n\n推荐：Dock 中右键目标应用 → 选项 → 分配给 → 所有桌面。"),from:sender)
    }
    private func showHelp(_ message: String,from sender: NSView) {
        spaceHelpPopover?.close()
        let text = NSTextField(wrappingLabelWithString:message)
        text.font = .systemFont(ofSize:12); text.textColor = Ink.mid
        let width: CGFloat = 288
        let measured = (message as NSString).boundingRect(with:NSSize(width:width-24,height:1000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:text.font!]).height
        let content = NSViewController(); content.view = NSView(frame:NSRect(x:0,y:0,width:width,height:ceil(measured)+28))
        text.translatesAutoresizingMaskIntoConstraints = false; content.view.addSubview(text)
        NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo:content.view.leadingAnchor,constant:12),text.trailingAnchor.constraint(equalTo:content.view.trailingAnchor,constant:-12),text.topAnchor.constraint(equalTo:content.view.topAnchor,constant:10),text.bottomAnchor.constraint(lessThanOrEqualTo:content.view.bottomAnchor,constant:-10)])
        let popover = NSPopover(); popover.behavior = .transient
        popover.contentViewController = content; spaceHelpPopover = popover
        popover.show(relativeTo:sender.bounds,of:sender,preferredEdge:.minY)
    }
    private func updateSettings() {
        let settings = store.hoverSettings
        switches[NSStringFromSelector(#selector(hoverChanged(_:)))]?.state = settings.enabled ? .on:.off
        for setting in NumericSetting.allCases {
            let enabled = !setting.isDelay || settings.enabled
            let field = numericFields[setting]
            if field?.currentEditor() == nil { field?.stringValue = setting.formatted(setting.value(in:settings)) }
            field?.textColor = enabled ? Ink.hi:Ink.low
            for control in numericControls[setting] ?? [] { control.isEnabled = enabled; control.needsDisplay = true }
            field?.superview?.needsDisplay = true
            for caption in numericLabels[setting] ?? [] { caption.textColor = enabled ? Ink.mid:Ink.low }
        }
    }
    private func reloadSettings() {
        numericFields.removeAll(); numericControls.removeAll(); numericLabels.removeAll()
        for view in settingsRows.arrangedSubviews { settingsRows.removeArrangedSubview(view); view.removeFromSuperview() }
        let settings = store.hoverSettings
        let rhythmRows = NSStackView(); rhythmRows.orientation = .vertical; rhythmRows.alignment = .leading; rhythmRows.spacing = Layout.rowSpacing
        let rhythm = settingsCard(rhythmRows)
        addSwitchRow(L("自动收放"),isOn:settings.enabled,action:#selector(hoverChanged(_:)),to:rhythmRows)
        for setting in NumericSetting.allCases {
            let title = setting.title, value = setting.value(in:settings)
            let enabled = !setting.isDelay || settings.enabled
            let caption = label(title,12); caption.textColor = Ink.mid
            let minus = StepGlyphButton(plus:false) { [weak self] in self?.stepValue(setting,-setting.step) }
            minus.setAccessibilityLabel(L("{0}：减少 {1} {2}",title,setting.step,setting.unit))
            let plus = StepGlyphButton(plus:true) { [weak self] in self?.stepValue(setting,setting.step) }
            plus.setAccessibilityLabel(L("{0}：增加 {1} {2}",title,setting.step,setting.unit))
            minus.isEnabled = enabled; plus.isEnabled = enabled
            // Editable box: obvious enough that typing is expected, styled by us.
            let box = NumericFieldBox(); box.translatesAutoresizingMaskIntoConstraints = false
            let field = NumericTextField(string:setting.formatted(value))
            field.alignment = .center; field.isBordered = false; field.drawsBackground = false
            field.focusRingType = .none; field.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
            field.textColor = enabled ? Ink.hi:Ink.low
            field.identifier = NSUserInterfaceItemIdentifier(setting.rawValue)
            field.isEnabled = enabled
            field.target = self; field.action = #selector(numericFieldChanged(_:)); field.cell?.sendsActionOnEndEditing = true
            field.setAccessibilityLabel(title+"，\(setting.unit)")
            field.toolTip = setting == .revealWidth ? L("0–100 逻辑像素（macOS pt）；0 保留最小边缘。左、右、底部共用，下次收起时生效。底部可能受系统最小标题栏限制。"):(setting.isDelay ? L("等待后才展开或收起。0–{0} 秒；步进 {1} 秒。",Int(setting.limit),setting.step):L("仅控制左、右、底部的移动动画；顶部最小化和隐藏应用的过渡由 macOS 控制。"))
            field.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo:box.leadingAnchor,constant:4),field.trailingAnchor.constraint(equalTo:box.trailingAnchor,constant:-4),
                field.centerYAnchor.constraint(equalTo:box.centerYAnchor),box.widthAnchor.constraint(equalToConstant:44),box.heightAnchor.constraint(equalToConstant:22)
            ])
            for control in [minus,plus] {
                control.translatesAutoresizingMaskIntoConstraints = false
                control.widthAnchor.constraint(equalToConstant:24).isActive = true
                control.heightAnchor.constraint(equalToConstant:22).isActive = true
            }
            let unit = label(setting.unit,11); unit.textColor = enabled ? Ink.mid:Ink.low
            caption.textColor = enabled ? Ink.mid:Ink.low
            numericFields[setting] = field; numericControls[setting] = [field,minus,plus]; numericLabels[setting] = [caption,unit]
            unit.widthAnchor.constraint(equalToConstant:24).isActive = true
            let row = NSStackView(views:[caption,NSView(),minus,box,plus,unit])
            row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 5
            row.translatesAutoresizingMaskIntoConstraints = false
            rhythmRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo:rhythmRows.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant:Layout.rowHeight).isActive = true
        }
        settingsRows.addArrangedSubview(rhythm)
        rhythm.widthAnchor.constraint(equalTo:settingsRows.widthAnchor).isActive = true
    }
    @discardableResult private func addGeneralButtonRow(_ title: String,button: ActionButton,width: CGFloat) -> NSStackView {
        let caption = label(title,13); caption.textColor = Ink.mid
        let row = NSStackView(views:[caption,NSView(),button]); row.orientation = .horizontal; row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top:0,left:0,bottom:0,right:24)
        generalRows.addArrangedSubview(row)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo:generalRows.widthAnchor),row.heightAnchor.constraint(equalToConstant:Layout.generalRowHeight),
            button.widthAnchor.constraint(equalToConstant:width),button.heightAnchor.constraint(equalToConstant:Layout.settingsControlHeight)
        ])
        return row
    }
    private func reloadGeneral() {
        if !generalRows.arrangedSubviews.isEmpty { updateGeneral(); return }
        let language = DropdownButton(Localization.language.title,action:{})
        language.isChip = true; language.setAccessibilityLabel(L("语言"))
        language.actionBlock = { [weak self,weak language] in
            guard let self,let language else { return }
            self.showPicker(AppLanguage.allCases.map(\.title),selected:AppLanguage.allCases.firstIndex(of:Localization.language) ?? 0,from:language,label:L("语言")) { [weak self] index in
                guard let self else { return }
                Localization.select(AppLanguage.allCases[index])
                self.onLanguageChanged?()
            }
        }
        addGeneralButtonRow(L("语言"),button:language,width:104)
        let appearance = DropdownButton(store.appearance.title,action:{})
        appearance.isChip = true; appearance.setAccessibilityLabel(L("外观"))
        appearance.actionBlock = { [weak self,weak appearance] in
            guard let self,let appearance else { return }
            let options = AppAppearance.allCases
            self.showPicker(options.map(\.title),selected:options.firstIndex(of:self.store.appearance) ?? 0,from:appearance,label:L("外观")) { [weak self,weak appearance] index in
                guard let self else { return }
                let choice = options[index]
                self.store.appearance = choice
                appearance?.title = choice.title
                choice.apply()
            }
        }
        addGeneralButtonRow(L("外观"),button:appearance,width:104)
        let state = SMAppService.mainApp.status
        addSwitchRow(L("开机自启"),isOn:state == .enabled || state == .requiresApproval,action:#selector(loginChanged(_:)),to:generalRows)
        addSwitchRow(L("在菜单栏显示图标"),isOn:store.menuBarIconVisible,action:#selector(menuBarIconChanged(_:)),to:generalRows)
        let launchLabel = L("应用未启动时")
        let launch = DropdownButton(store.hoverSettings.appLaunchTrigger.title,action:{})
        launchButton = launch
        launch.isChip = true; launch.setAccessibilityLabel(launchLabel)
        launch.actionBlock = { [weak self,weak launch] in
            guard let self,let launch else { return }
            let options = AppLaunchTrigger.allCases
            self.showPicker(options.map(\.title),selected:options.firstIndex(of:self.store.hoverSettings.appLaunchTrigger) ?? 0,from:launch,label:launchLabel) { [weak self] index in
                guard let self else { return }
                do { try self.store.configureHover(appLaunchTrigger:options[index]); self.onBindingsChanged?(); self.setStatus("") }
                catch { self.setStatus(error.localizedDescription) }
                self.updateGeneral()
            }
        }
        addGeneralButtonRow(launchLabel,button:launch,width:156)
        addSwitchRow(L("顶部收放（实验）"),isOn:store.hoverSettings.topEnabled,action:#selector(topEnabledChanged(_:)),to:generalRows,topHelp:true)
        let mode = DropdownButton(store.hoverSettings.topHideMode.title,action:{})
        modeButton = mode
        mode.isChip = true; mode.isEnabled = store.hoverSettings.topEnabled
        mode.setAccessibilityLabel(L("顶部收起方式"))
        mode.actionBlock = { [weak self,weak mode] in
            guard let self,let mode else { return }
            self.showPicker(TopHideMode.allCases.map(\.title),selected:TopHideMode.allCases.firstIndex(of:self.store.hoverSettings.topHideMode) ?? 0,from:mode,label:L("顶部收起方式")) { [weak self] index in
                guard let self else { return }
                do { try self.store.configureHover(topHideMode:TopHideMode.allCases[index]); self.onBindingsChanged?(); self.setStatus("") }
                catch { self.setStatus(error.localizedDescription) }
                self.reloadGeneral()
            }
        }
        let modeRow = addGeneralButtonRow(L("顶部收起方式"),button:mode,width:156)
        addGeneralHelp(to:modeRow,label:L("顶部收起方式说明"),
            toolTip:L("多窗口应用建议使用最小化；隐藏应用会同时隐藏它的所有窗口。"),
            action:#selector(showTopModeHelp(_:)))
        addSwitchRow(L("允许切换桌面"),isOn:store.hoverSettings.allowSpaceSwitch,action:#selector(spaceSwitchChanged(_:)),to:generalRows,spaceHelp:true)
        do {
            let hint = label(L("请在系统设置的登录项中允许 Peek。"),11); hint.textColor = .secondaryLabelColor; hint.identifier = NSUserInterfaceItemIdentifier("loginHint"); generalRows.addArrangedSubview(hint)
            let openLogin = ActionButton(L("打开登录项设置")) { SMAppService.openSystemSettingsLoginItems() }
            openLogin.isChip = true; openLogin.identifier = NSUserInterfaceItemIdentifier("loginHint"); generalRows.addArrangedSubview(openLogin)
        }
        addPermissionRow()
        updateGeneral()
    }
    private func updateGeneral() {
        refreshPermission(AXIsProcessTrusted())
        let state = SMAppService.mainApp.status
        let states: [(Selector,Bool)] = [
            (#selector(loginChanged(_:)),state == .enabled || state == .requiresApproval),
            (#selector(menuBarIconChanged(_:)),store.menuBarIconVisible),
            (#selector(topEnabledChanged(_:)),store.hoverSettings.topEnabled),
            (#selector(spaceSwitchChanged(_:)),store.hoverSettings.allowSpaceSwitch)]
        for (action,value) in states { switches[NSStringFromSelector(action)]?.state = value ? .on:.off }
        launchButton?.title = store.hoverSettings.appLaunchTrigger.title
        modeButton?.title = store.hoverSettings.topHideMode.title
        modeButton?.isEnabled = store.hoverSettings.topEnabled; modeButton?.needsDisplay = true
        for view in generalRows.arrangedSubviews where view.identifier?.rawValue == "loginHint" { view.isHidden = state != .requiresApproval }
    }
    @objc private func numericFieldChanged(_ sender: NSTextField) {
        guard let key = sender.identifier?.rawValue,let setting = NumericSetting(rawValue:key) else { return }
        guard let typed = Double(sender.stringValue.trimmingCharacters(in:.whitespaces)),typed.isFinite,typed >= 0,typed <= setting.limit else {
            sender.stringValue = setting.formatted(setting.value(in:store.hoverSettings))
            setStatus(L("{0}为 0–{1} {2}。",setting.title,Int(setting.limit),setting.unit)); return
        }
        do {
            try setting.save(setting.normalized(typed),to:store)
            onBindingsChanged?(); setStatus("")
        } catch { setStatus(error.localizedDescription) }
        let saved = setting.value(in:store.hoverSettings)
        sender.stringValue = setting.formatted(saved)
        sender.textColor = sender.isEnabled ? Ink.hi:Ink.low
    }
    @objc private func hoverChanged(_ sender: MiniSwitch) {
        do { try store.configureHover(enabled:sender.state == .on); onBindingsChanged?(); setStatus(""); updateSettings() }
        catch { setStatus(error.localizedDescription); updateSettings() }
    }
    @objc private func topEnabledChanged(_ sender: MiniSwitch) {
        do { try store.configureHover(topEnabled:sender.state == .on); onBindingsChanged?(); setStatus("") }
        catch { setStatus(error.localizedDescription) }
        closeOptions(); updateGeneral()
        for binding in store.bindings {
            directionButtons[binding.id]?.title = binding.selectedEdge == .top && !store.hoverSettings.topEnabled ? L("已停用"):binding.selectedEdge.title
            updateBindingStatus(binding)
        }
    }
    @objc private func spaceSwitchChanged(_ sender: MiniSwitch) {
        do { try store.configureHover(allowSpaceSwitch:sender.state == .on); onBindingsChanged?(); setStatus("") }
        catch { setStatus(error.localizedDescription) }
        reloadGeneral()
    }
    @objc private func menuBarIconChanged(_ sender: MiniSwitch) {
        store.setMenuBarIconVisible(sender.state == .on); onMenuBarIconChanged?(); reloadGeneral()
    }
    @objc private func loginChanged(_ sender: MiniSwitch) {
        do {
            if sender.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            setStatus("")
            output("login_item_changed",["status":SMAppService.mainApp.status.rawValue])
        } catch {
            setStatus(L("{0}：{1}",L("无法更改开机自启"),error.localizedDescription))
        }
        reloadGeneral()
    }
    // Recovery failures can prevent quitting and must remain visible across pages.
    func showRecoveryAlert(_ message: String) {
        guard let window,window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = L("操作未完成"); alert.informativeText = message
        alert.addButton(withTitle:L("好")); alert.beginSheetModal(for:window)
    }
    private func setStatus(_ message: String) {
        if let id = recordingID {
            recordingError = message
            recorderButton?.hasError = !message.isEmpty; recorderButton?.toolTip = message
            recorderButton?.setAccessibilityHelp(message)
            selectedIssue = id
            if let binding = store.bindings.first(where:{$0.id == id}) { updateBindingStatus(binding) }
        } else {
            pageError = message
        }
        refreshIssues()
    }
    private func bindingIssue(_ binding: AppBinding) -> String? {
        let id = binding.id
        if recordingID == id, !recordingError.isEmpty { return recordingError }
        var reasons: [String] = []
        if recordingID != id,let error = hotkeys.errors[id] { reasons.append(Localization.refresh(error)) }
        if let status = bindingStatus[id],status.kind == .error,!status.message.isEmpty { reasons.append(status.message) }
        if !binding.isPaused,binding.selectedEdge == .top,!store.hoverSettings.topEnabled {
            reasons.append(L("顶部收放已关闭。此绑定保留原位置，但不会自动收起。已收起的窗口仍可召回；可在下拉框选择其他位置，或到“通用”开启顶部收放。"))
        }
        return reasons.isEmpty ? nil:reasons.joined(separator:" ")
    }
    private func refreshIssues() {
        guard currentSection == 0 else {
            footer.display(pageError.isEmpty ? nil:pageError)
            return
        }
        // Keep the chosen row selected while other apps report errors.
        if let id = selectedIssue,issueBorders[id]?.isHidden != false { selectedIssue = nil }
        if selectedIssue == nil {
            selectedIssue = store.bindings.first { issueBorders[$0.id]?.isHidden == false }?.id
        }
        for (id,border) in issueBorders { border.isCurrent = pageError.isEmpty && id == selectedIssue }
        if !pageError.isEmpty { footer.display(pageError); return }
        if let id = selectedIssue,let binding = store.bindings.first(where:{$0.id == id}),
           let reason = bindingIssue(binding) {
            footer.display(L("{0}：{1}",binding.name,reason))
        } else if let error = store.loadError {
            footer.display(Localization.refresh(error))
        } else if let binding = store.bindings.first(where:{ bindingStatus[$0.id]?.kind == .notice }),
                  let notice = bindingStatus[binding.id] {
            footer.display(L("{0}：{1}",binding.name,notice.message),kind:.notice)
        } else {
            footer.display(nil)
        }
    }
    private func revealIssue() {
        guard currentSection == 0,pageError.isEmpty,let id = selectedIssue,
              let card = directionButtons[id]?.superview else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        card.scrollToVisible(card.bounds)
    }
    private func updatePauseButton(_ button: ActionButton,binding: AppBinding) {
        let paused = binding.isPaused
        let label = paused ? L("恢复 {0}",binding.name) : L("暂停 {0}",binding.name)
        button.image = NSImage(systemSymbolName:paused ? "play.fill":"pause.fill",accessibilityDescription:label)
        button.toolTip = paused ? L("恢复"):L("暂停")
        button.setAccessibilityHelp(paused ? L("恢复快捷键和悬停管理"):L("显示所有窗口并暂停快捷键和悬停管理"))
        button.setAccessibilityLabel(label)
        button.needsDisplay = true
    }
    func reload() {
        let section = currentSection
        stopRecording(); shortcutButtons.removeAll(); directionButtons.removeAll(); triggerButtons.removeAll(); issueBorders.removeAll(); onBindingsChanged?()
        for view in rows.arrangedSubviews { rows.removeArrangedSubview(view); view.removeFromSuperview() }
        rows.isHidden = store.bindings.isEmpty
        columnHeader.isHidden = store.bindings.isEmpty
        columnHeight?.constant = columnHeader.isHidden ? 0:16; columnSpacing?.constant = columnHeader.isHidden ? 0:6
        emptyState.isHidden = !store.bindings.isEmpty
        for binding in store.bindings {
            let icon = NSImageView(image:NSWorkspace.shared.icon(forFile:binding.resolvedURL?.path ?? binding.path))
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.heightAnchor.constraint(equalToConstant:24).isActive = true
            let name = ApplicationNameField(labelWithString:binding.name)
            name.font = .systemFont(ofSize:13.5,weight:.medium)
            name.lineBreakMode = .byTruncatingTail; name.usesSingleLineMode = true; name.cell?.wraps = false
            name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            icon.setAccessibilityElement(false); name.setAccessibilityElement(false)
            let shortcut = ActionButton("") { [weak self] in self?.record(binding.id) }
            shortcutButtons[binding.id] = shortcut; shortcut.font = .monospacedSystemFont(ofSize:11,weight:.medium); shortcut.isChip = true
            updateShortcutButton(shortcut,binding:binding)
            let pause = ActionButton("",action:{})
            updatePauseButton(pause,binding:binding)
            pause.actionBlock = { [weak self,weak pause] in
                guard let self,let pause else { return }
                self.stopRecording(); self.closeOptions()
                do {
                    guard let updated = try self.store.togglePause(binding.id) else { return }
                    self.bindingStatus.removeValue(forKey:binding.id)
                    self.hotkeys.reload(self.store.bindings)
                    self.updatePauseButton(pause,binding:updated)
                    self.onPauseChanged?(updated)
                    self.onBindingsChanged?()
                    self.refreshShortcutStates()
                    self.setStatus("")
                } catch { self.setStatus(L("{0}：{1}",binding.name,error.localizedDescription)) }
            }
            let remove = ActionButton("") { [weak self] in self?.remove(binding.id) }
            remove.image = NSImage(systemSymbolName:"trash",accessibilityDescription:L("删除 {0}",binding.name))
            remove.setAccessibilityLabel(L("删除 {0}",binding.name)); remove.toolTip = L("删除绑定")
            let inactiveTop = binding.selectedEdge == .top && !store.hoverSettings.topEnabled
            let direction = DropdownButton(inactiveTop ? L("已停用"):binding.selectedEdge.title,action:{})
            directionButtons[binding.id] = direction
            direction.isChip = true; direction.font = .systemFont(ofSize:11)
            direction.setAccessibilityLabel(L("隐藏位置：")+binding.selectedEdge.title)
            direction.actionBlock = { [weak self,weak direction] in if let direction { self?.showDirections(binding,from:direction) } }
            let trigger = DropdownButton(binding.trigger.title,action:{})
            triggerButtons[binding.id] = trigger
            trigger.isChip = true
            trigger.setAccessibilityLabel(L("触发方式：{0}",binding.trigger.title))
            trigger.actionBlock = { [weak self,weak trigger] in if let trigger { self?.showTriggers(binding,from:trigger) } }
            for control in [shortcut,direction,trigger] {
                control.translatesAutoresizingMaskIntoConstraints = false; control.heightAnchor.constraint(equalToConstant:Layout.bindingControlHeight).isActive = true
                control.setContentCompressionResistancePriority(.defaultHigh,for:.horizontal)
            }
            for button in [pause,remove] {
                button.isRowAction = true
                button.heightAnchor.constraint(equalTo:button.widthAnchor).isActive = true
            }
            let card = GlassCard(); card.translatesAutoresizingMaskIntoConstraints = false
            card.heightAnchor.constraint(equalToConstant:44).isActive = true
            let columns: [NSView] = [icon,name,direction,trigger,shortcut,pause,remove]
            for (index,column) in columns.enumerated() {
                column.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(column)
                NSLayoutConstraint.activate([
                    column.widthAnchor.constraint(equalToConstant:ApplicationRowLayout.widths[index]),
                    column.centerYAnchor.constraint(equalTo:card.centerYAnchor)
                ])
                if index == 0 {
                    column.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:ApplicationRowLayout.inset).isActive = true
                } else {
                    column.leadingAnchor.constraint(equalTo:columns[index-1].trailingAnchor,constant:ApplicationRowLayout.gaps[index-1]).isActive = true
                }
            }
            let border = IssueBorder(title:"",target:self,action:#selector(selectIssue(_:)))
            border.isBordered = false; border.focusRingType = .none
            border.identifier = NSUserInterfaceItemIdentifier(binding.id.uuidString)
            border.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(border,positioned:.above,relativeTo:name)
            // One accessible hit area for the existing icon and name, even on error rows.
            let edit = ActionButton("") { [weak self] in self?.chooseApplication(replacing:binding.id) }
            edit.toolTip = L("更换应用：{0}",binding.name); edit.setAccessibilityLabel(edit.toolTip)
            edit.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(edit,positioned:.above,relativeTo:border)
            NSLayoutConstraint.activate([
                edit.leadingAnchor.constraint(equalTo:icon.leadingAnchor),edit.trailingAnchor.constraint(equalTo:name.trailingAnchor),
                edit.centerYAnchor.constraint(equalTo:card.centerYAnchor),edit.heightAnchor.constraint(equalToConstant:Layout.bindingControlHeight),
                border.leadingAnchor.constraint(equalTo:card.leadingAnchor),border.trailingAnchor.constraint(equalTo:card.trailingAnchor),
                border.topAnchor.constraint(equalTo:card.topAnchor),border.bottomAnchor.constraint(equalTo:card.bottomAnchor)
            ])
            issueBorders[binding.id] = border
            updateBindingStatus(binding)
            remove.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-ApplicationRowLayout.trailingInset).isActive = true
            rows.addArrangedSubview(card); card.widthAnchor.constraint(equalTo:rows.widthAnchor).isActive = true
        }
        reloadSettings(); reloadGeneral()
        pageError = ""
        navigate(to:section)
    }
    private func stepValue(_ setting: NumericSetting,_ delta: Double) {
        // Commit a live text edit before changing its value or replacing the row.
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor { window?.makeFirstResponder(nil) }
        let next = setting.normalized(setting.value(in:store.hoverSettings)+delta)
        do {
            try setting.save(next,to:store)
            onBindingsChanged?(); setStatus("")
        } catch { setStatus(error.localizedDescription) }
        updateSettings()
    }
    static func applicationPanel() -> NSOpenPanel {
        let panel = NSOpenPanel(); panel.title = L("选择应用"); panel.prompt = L("添加")
        panel.allowedContentTypes = [.applicationBundle]; panel.canChooseFiles = true
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false; panel.directoryURL = URL(fileURLWithPath:"/Applications",isDirectory:true)
        return panel
    }
    @objc func addApplication() { chooseApplication(replacing:nil) }
    private func chooseApplication(replacing oldID: UUID?) {
        guard let window,window.attachedSheet == nil else { return }
        showApps(); setStatus("")
        let panel = Self.applicationPanel(); lastPanel = panel
        if let oldID,let binding = store.bindings.first(where:{ $0.id == oldID }) {
            panel.prompt = L("更换")
            panel.message = L("更换应用：{0}",binding.name)
        }
        panel.beginSheetModal(for:window) { [weak self] result in
            guard let self else { return }; self.lastPanel = nil
            guard result == .OK,let url = panel.url else { return }
            do {
                let id: UUID
                if let oldID {
                    id = try self.store.replace(oldID,with:url)
                    guard id != oldID else { return }
                    self.detachBinding(oldID)
                } else {
                    id = try self.store.add(url)
                    self.reload()
                }
                if let button = self.directionButtons[id] { window.makeFirstResponder(button) }
            }
            catch { self.setStatus(error.localizedDescription) }
        }
    }
    private func prepare(_ id: UUID, action: @escaping ()->Void) {
        stopRecording()
        if let onPrepareChange { onPrepareChange(id) { [weak self] success in
            if success { action() } else { self?.setBindingStatus(id,L("窗口尚未恢复，暂时不能更改绑定。请稍后重试。"),.error) }
        } } else { action() }
    }
    private func remove(_ id: UUID) {
        stopRecording(); closeOptions()
        do {
            try store.remove(id)
            detachBinding(id)
        } catch { setBindingStatus(id,error.localizedDescription,.error) }
    }
    private func detachBinding(_ id: UUID) {
        onBindingRemoved?(id)
        bindingStatus.removeValue(forKey:id)
        hotkeys.reload(store.bindings); reload()
    }
    func setBindingStatus(_ id: UUID,_ message: String,_ kind: BindingStatusKind) {
        guard let binding = store.bindings.first(where:{$0.id == id}) else { return }
        let text = Localization.refresh(message)
        if kind == .error && currentSection == 0 { pageError = "" }
        bindingStatus[id] = (text,kind)
        updateBindingStatus(binding)
        if currentSection == 0 { refreshIssues() }
    }
    private func updateBindingStatus(_ binding: AppBinding) {
        let id = binding.id
        let message = bindingIssue(binding)
        let hint = message ?? bindingStatus[id]?.message
        directionButtons[id]?.toolTip = bindingStatus[id]?.kind == .normal ? bindingStatus[id]?.message : nil
        directionButtons[id]?.setAccessibilityHelp(hint)
        let border = issueBorders[id]
        border?.isHidden = message == nil
        border?.setAccessibilityLabel(message.map { L("{0}：{1}",binding.name,$0) })
    }
    @objc private func selectIssue(_ sender: IssueBorder) {
        guard !sender.isHidden,let key = sender.identifier?.rawValue,let id = UUID(uuidString:key) else { return }
        selectedIssue = id
        pageError = ""
        refreshIssues()
        // A longer explanation can take a second line at the bottom.
        revealIssue()
    }
    func showDirections(_ binding: AppBinding,from anchor: NSView) {
        let edges = WindowEdge.available(topEnabled:store.hoverSettings.topEnabled)
        showPicker(edges.map(\.title),selected:edges.firstIndex(of:binding.selectedEdge) ?? -1,from:anchor,label:L("隐藏位置")) { [weak self] index in
            self?.setEdge(binding.id,edges[index])
        }
    }
    private func showTriggers(_ binding: AppBinding,from anchor: NSView) {
        let triggers = BindingTrigger.allCases
        showPicker(triggers.map(\.title),selected:triggers.firstIndex(of:binding.trigger) ?? 0,from:anchor,label:L("触发方式")) { [weak self] index in
            self?.setTrigger(binding.id,triggers[index])
        }
    }
    private func setTrigger(_ id: UUID,_ trigger: BindingTrigger) {
        guard let binding = store.bindings.first(where:{$0.id == id}),binding.trigger != trigger else { return }
        if trigger != .hover,binding.shortcut == nil {
            record(id,trigger:trigger); return
        }
        do {
            try store.setShortcut(trigger == .hover ? nil : binding.shortcut,for:id,shortcutOnly:trigger == .keyboard)
            hotkeys.reload(store.bindings); reload()
            if showsKeyboardFocus,let button = triggerButtons[id] { window?.makeFirstResponder(button) }
        } catch { setBindingStatus(id,error.localizedDescription,.error) }
    }
    private func showPicker(_ titles: [String],selected: Int,from anchor: NSView,label: String,onSelect: @escaping (Int)->Void) {
        stopRecording()
        if selectionPanel != nil,pickerAnchor === anchor { closeSelection(); return }
        closeOptions()
        anchor.window?.contentView?.layoutSubtreeIfNeeded()
        pickerRows = []; pickerIndex = max(0,min(selected,titles.count-1))
        pickerSelection = onSelect; pickerAnchor = anchor as? ActionButton
        pickerAnchor?.disclosureExpanded = true
        let rowHeight = PickerLayout.rowHeight, padding = PickerLayout.padding
        let width = anchor.bounds.width
        let height = CGFloat(titles.count)*rowHeight + padding*2
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:width,height:height),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = true
        let surface = PickerSurface(frame:NSRect(x:0,y:0,width:width,height:height))
        surface.autoresizingMask = [.width,.height]
        panel.contentView = surface
        for (index,title) in titles.enumerated() {
            let y = height - padding - CGFloat(index+1)*rowHeight
            let row = PickerRow(title,selected:index == selected)
            row.frame = NSRect(x:0,y:y,width:width,height:rowHeight)
            row.autoresizingMask = [.width]
            row.tag = index; row.target = self; row.action = #selector(pickerRowPressed(_:))
            row.setAccessibilityLabel("\(label)：\(title)")
            row.setAccessibilityValue(index == selected ? L("已选择"):L("未选择"))
            row.state = index == selected ? .on:.off
            row.keyboardFocused = NSApp.currentEvent?.type == .keyDown && index == pickerIndex
            pickerRows.append(row); surface.addSubview(row)
        }
        selectionPanel = panel
        guard let window = window as? SettingsWindow,let anchorWindow = anchor.window else { closeSelection(); return }
        let inWindow = anchor.convert(anchor.bounds,to:nil)
        let anchorRect = anchorWindow.convertToScreen(inWindow)
        var origin = NSPoint(x:anchorRect.minX,y:anchorRect.minY-height-4)
        if let screen = window.screen ?? NSScreen.main,origin.y < screen.visibleFrame.minY {
            origin.y = anchorRect.maxY+4
        }
        panel.setFrame(NSRect(origin:origin,size:NSSize(width:width,height:height)),display:false)
        window.addChildWindow(panel,ordered:.above)
        panel.orderFront(nil)
        selectionMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown,.keyDown,.scrollWheel]) { [weak self,weak window] event in
            guard let self else { return event }
            // Local monitors see menu events before the settings window does.
            window?.trackFocusInput(event)
            if event.type == .keyDown {
                guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { self.closeSelection(); return event }
                switch event.keyCode {
                case 53: self.closeSelection(); return nil
                case 48:
                    let anchor = self.pickerAnchor; self.closeSelection()
                    if event.modifierFlags.contains(.shift) { anchor?.window?.selectPreviousKeyView(anchor) }
                    else { anchor?.window?.selectNextKeyView(anchor) }; return nil
                case 125: self.movePicker(to:(self.pickerIndex+1) % self.pickerRows.count)
                case 126: self.movePicker(to:(self.pickerIndex+self.pickerRows.count-1) % self.pickerRows.count)
                case 115: self.movePicker(to:0)
                case 119: self.movePicker(to:self.pickerRows.count-1)
                case 36,76,49: self.pickerRowPressed(self.pickerRows[self.pickerIndex])
                default: break
                }
                return nil
            }
            if let content = panel.contentView,event.window === panel,
               content.bounds.contains(content.convert(event.locationInWindow,from:nil)) { return event }
            // Leave a second click on the anchor for its action to close the menu.
            if event.type == .leftMouseDown,event.window === anchor.window,
               anchor.bounds.contains(anchor.convert(event.locationInWindow,from:nil)) { return event }
            self.closeSelection(); return event
        }
    }
    private func movePicker(to index: Int) {
        pickerIndex = index
        for (i,row) in pickerRows.enumerated() { row.keyboardFocused = i == index }
        if pickerRows.indices.contains(index) { NSAccessibility.post(element:pickerRows[index],notification:.focusedUIElementChanged) }
    }
    private func closeSelection() {
        if let selectionMonitor { NSEvent.removeMonitor(selectionMonitor) }
        selectionMonitor = nil
        if let selectionPanel { selectionPanel.parent?.removeChildWindow(selectionPanel); selectionPanel.orderOut(nil) }
        selectionPanel = nil; pickerSelection = nil
        let anchor = pickerAnchor
        pickerAnchor?.disclosureExpanded = false; pickerAnchor = nil; pickerRows = []
        if showsKeyboardFocus,let anchor,anchor.window?.isKeyWindow == true { anchor.window?.makeFirstResponder(anchor) }
    }
    @objc private func pickerRowPressed(_ sender: NSButton) {
        let selection = pickerSelection
        closeSelection()
        selection?(sender.tag)
    }
    private func setEdge(_ id: UUID,_ edge: WindowEdge) {
        guard edge != .top || store.hoverSettings.topEnabled,
              let current = store.bindings.first(where:{$0.id == id}),current.selectedEdge != edge else { return }
        prepare(id) { [weak self] in
            guard let self else { return }
            do { try self.store.configure(id,edge:edge,windowTitle:nil,changeWindow:true); self.bindingStatus.removeValue(forKey:id); self.reload(); if self.showsKeyboardFocus,let button = self.directionButtons[id] { self.window?.makeFirstResponder(button) } }
            catch { self.setBindingStatus(id,error.localizedDescription,.error) }
        }
    }
    private func addPermissionRow() {
        permissionButton.isChip = true
        permissionButton.isSecondary = true
        let row = addGeneralButtonRow(L("辅助功能"),button:permissionButton,width:104)
        addGeneralHelp(to:row,label:L("为什么需要辅助功能权限？"),
            toolTip:permissionExplanation,action:#selector(showPermissionHelp(_:)))
    }

    func refreshPermission(_ granted: Bool) {
        guard lastPermission != granted else { return }
        lastPermission = granted
        let status = granted ? L("已授权"):L("未授权")
        permissionButton.title = granted ? L("查看"):L("授权")
        permissionButton.isPrimary = !granted
        permissionButton.needsDisplay = true
        permissionButton.setAccessibilityLabel(L("{0}：{1}",L("辅助功能"),permissionButton.title))
        permissionButton.setAccessibilityValue(status)
    }

    private var permissionExplanation: String {
        L("Peek 需要辅助功能权限才能移动其他应用的窗口，帮你把窗口收起到屏幕边缘，或在需要时唤回。")
    }

    @objc private func showPermissionHelp(_ sender: NSButton) {
        showHelp(permissionExplanation,from:sender)
    }

    func showPermissionNeeded() {
        showGeneral()
        permissionButton.scrollToVisible(permissionButton.bounds)
    }
    private func openAccessibility() {
        if !AXIsProcessTrusted() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary) }
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
    private func updateShortcutButton(_ button: ActionButton,binding: AppBinding) {
        button.title = binding.shortcut?.title ?? L("录制")
        button.setAccessibilityLabel(L("{0}：{1}",binding.name,binding.shortcut?.title ?? L("录制快捷键")))
        button.hasError = hotkeys.errors[binding.id] != nil
        if binding.isPaused,let shortcut = binding.shortcut {
            button.toolTip = L("已暂停，未占用 {0}。点击可重新录制。",shortcut.title)
        } else {
            button.toolTip = hotkeys.errors[binding.id].map(Localization.refresh) ?? binding.shortcut?.title ?? L("录制快捷键")
        }
        button.setAccessibilityHelp(button.toolTip); button.invalidateIntrinsicContentSize()
    }
    private func record(_ id: UUID,trigger: BindingTrigger? = nil) {
        guard let window,window.attachedSheet == nil,let button = shortcutButtons[id] else { return }
        showApps(); setStatus("")
        hotkeys.suspend(); onRecordingChanged?(true); recordingID = id; recorderButton = button
        if let binding = store.bindings.first(where:{$0.id == id}) { updateBindingStatus(binding) }
        refreshIssues()
        button.hasError = false
        button.isRecordingShortcut = true
        button.title = L("● 录制"); button.toolTip = L("Esc 取消，Delete 清除")
        button.setAccessibilityLabel(L("正在录制快捷键")); button.setAccessibilityHelp(button.toolTip)
        button.invalidateIntrinsicContentSize()
        window.makeFirstResponder(button)
        recordingTimer = Timer.scheduledTimer(withTimeInterval:0.6,repeats:true) { [weak self] _ in
            guard let self else { return }; self.recordingPulse.toggle()
            self.recorderButton?.title = self.recordingPulse ? L("○ 录制"):L("● 录制")
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown { self.stopRecording(); return event }
            if event.keyCode == 53 && event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
                self.stopRecording()
                if trigger != nil,let button = self.triggerButtons[id] { self.window?.makeFirstResponder(button) }
                return nil
            }
            guard !event.isARepeat else { return nil }
            if [UInt16(51),UInt16(117)].contains(event.keyCode) && event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
                do { try self.store.setShortcut(nil,for:id); self.finishRecording(id) }
                catch { self.setStatus(error.localizedDescription) }; return nil
            }
            guard let shortcut = Shortcut.capture(event) else { self.setStatus(L("请同时按住 ⌘、⌥ 或 ⌃。")); return nil }
            do {
                if let error = self.hotkeys.validate(shortcut) { throw PeekError.message(error) }
                try self.store.setShortcut(shortcut,for:id,shortcutOnly:trigger.map { $0 == .keyboard })
                self.finishRecording(id)
            } catch { self.setStatus(error.localizedDescription) }
            return nil
        }
    }
    private func finishRecording(_ id: UUID) {
        stopRecording(); reload()
        if let button = shortcutButtons[id] { window?.makeFirstResponder(button) }
    }
    private func stopRecording() {
        guard recordingID != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        recordingTimer?.invalidate(); recordingTimer = nil; recordingPulse = false
        hotkeys.reload(store.bindings)
        recordingError = ""
        recorderButton?.isRecordingShortcut = false
        recorderButton = nil; recordingID = nil
        refreshShortcutStates()
        onRecordingChanged?(false); setStatus("")
    }
    // Reloading Carbon registrations can change conflicts on any row.
    private func refreshShortcutStates() {
        for binding in store.bindings {
            if let button = shortcutButtons[binding.id] { updateShortcutButton(button,binding:binding) }
            updateBindingStatus(binding)
        }
    }
    func windowDidBecomeKey(_ notification: Notification) { reloadGeneral() }
    func windowDidResignKey(_ notification: Notification) { closeOptions(); stopRecording() }
    func windowWillClose(_ notification: Notification) { closeOptions(); stopRecording(); output("main_window_closed",["app_keeps_running":true]) }
}
