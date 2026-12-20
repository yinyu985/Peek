import AppKit

// AppKit and AX run on different queues. Use WindowServer button state so
// window writes also stop when a drag starts between two Hover samples.
enum PointerInteraction {
    static var releaseDelay: TimeInterval {
        max(0,0.2-CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:.leftMouseUp))
    }
    static var isBusy: Bool {
        CGEventSource.buttonState(.combinedSessionState,button:.left) ||
        CGEventSource.buttonState(.combinedSessionState,button:.right) ||
        CGEventSource.buttonState(.combinedSessionState,button:.center) ||
        releaseDelay > 0
    }
}
enum SystemInterface {
    private static let dockLayer = CGWindowLevelForKey(.dockWindow)

    static func isHotCorner(_ point: CGPoint) -> Bool {
        var displays = [CGDirectDisplayID](repeating:0,count:32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displays.count),&displays,&count) == .success else { return true }
        return displays.prefix(Int(count)).contains { display in
            let s = CGDisplayBounds(display)
            return s.contains(point) && (point.x < s.minX+16 || point.x >= s.maxX-16) &&
                (point.y < s.minY+16 || point.y >= s.maxY-16)
        }
    }
    static var pausesAutomaticControl: Bool {
        guard let pointer = CGEvent(source:nil)?.location else { return true }
        return isHotCorner(pointer) || isPresented
    }
    static var isPresented: Bool {
        guard let list = ApplicationHoverArea.visibleWindows() else { return true }
        let dockPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").map(\.processIdentifier))
        return hasSystemOverlay(in:list,dockPIDs:dockPIDs)
    }
    static func hasSystemOverlay(in list: [[String:Any]],dockPIDs: Set<pid_t>) -> Bool {
        for info in list {
            // The auto-hidden Dock can briefly occupy the entire display in
            // WindowServer. Its own layer is not Mission Control or Launchpad.
            guard let pid = info[kCGWindowOwnerPID as String] as? NSNumber,dockPIDs.contains(pid.int32Value),
                  (info[kCGWindowLayer as String] as? NSNumber)?.int32Value != dockLayer,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String:Any],
                  let frame = CGRect(dictionaryRepresentation:bounds as CFDictionary) else { continue }
            if frame.width > 400 && frame.height > 300 { return true }
        }
        return false
    }
}
struct HoverWindow {
    let id: UUID
    let edge: WindowEdge
    let screen: CGRect
    let frame: CGRect
    let hidden: Bool
    var manualHide: Bool = false
    var identity: WindowIdentity? = nil
    var pid: pid_t? { identity?.pid }
    var revealWidth: CGFloat = 0
    var onCurrentSpace = true
    var observedAt = ProcessInfo.processInfo.systemUptime
    var automaticHideDeferred = false
    // A saved recovery can provide an explicit recall entry even when the
    // live visibility is unknown. Never treat this as confirmed hidden state.
    var recallPending = false
    var manuallyMinimized = false
    var completedHoverReveal = false
    var completedMenuReveal = false
    var requiresRecall: Bool { hidden || recallPending || manuallyMinimized }
    func allowsHover(topEnabled: Bool) -> Bool {
        // A saved segment without a live target is only a launch/reopen shortcut.
        edge != .top || topEnabled || (identity != nil && (hidden || recallPending))
    }
    // Use the window's segment, not the whole display edge. Half-open spans
    // keep adjoining windows from sharing a trigger at their common boundary.
    func containsTrigger(_ pointer: CGPoint) -> Bool {
        guard pointer.x >= screen.minX,pointer.x < screen.maxX,
              pointer.y >= screen.minY,pointer.y < screen.maxY else { return false }
        // Reserve all four corners, including the approach to a hot corner.
        let atHorizontalEnd = pointer.x < screen.minX+16 || pointer.x >= screen.maxX-16
        let atVerticalEnd = pointer.y < screen.minY+16 || pointer.y >= screen.maxY-16
        guard !(atHorizontalEnd && atVerticalEnd) else { return false }
        switch edge {
        case .left,.right:
            guard pointer.y >= max(frame.minY,screen.minY),pointer.y < min(frame.maxY,screen.maxY) else { return false }
            let width = max(3,revealWidth)
            return edge == .left ? pointer.x < screen.minX+width:pointer.x >= screen.maxX-width
        case .top,.bottom:
            guard pointer.x >= max(frame.minX,screen.minX),pointer.x < min(frame.maxX,screen.maxX) else { return false }
            return edge == .top ? pointer.y < screen.minY+3:pointer.y >= screen.maxY-max(3,revealWidth)
        }
    }
    // The menu bar (or any gap above an unaligned window) is the route from
    // the top trigger into the window, not an exit from the revealed window.
    // This extends only the keep-open area, never the activation trigger.
    func containsOpenArea(_ pointer: CGPoint) -> Bool {
        if frame.insetBy(dx:-2,dy:-2).contains(pointer) { return true }
        guard edge == .top,pointer.x >= max(screen.minX,frame.minX)-2,
              pointer.x < min(screen.maxX,frame.maxX)+2 else { return false }
        return pointer.y >= screen.minY && pointer.y <= frame.minY+2
    }
}
// WindowServer geometry includes newly opened viewers, panels and menus even
// when an app has not published them through AX yet. No window titles needed.
enum ApplicationHoverArea {
    private static let cursorLayer = CGWindowLevelForKey(.cursorWindow)

    static func visibleWindows() -> [[String:Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
    }
    static func contains(_ pointer: CGPoint,pid: pid_t,windows: [[String:Any]]?) -> Bool? {
        guard let windows else { return nil }
        // Front to back: a sibling covered by another app is not under the mouse.
        for info in windows {
            if let alpha = info[kCGWindowAlpha as String] as? Double,alpha <= 0 { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String:Any],
                  let frame = CGRect(dictionaryRepresentation:bounds as CFDictionary),
                  frame.width > 0,frame.height > 0,frame.contains(pointer) else { continue }
            // WindowServer can list the mouse cursor itself in front of the
            // window under the pointer. It does not occlude app windows.
            guard let layer = info[kCGWindowLayer as String] as? NSNumber else { return nil }
            if layer.int32Value == cursorLayer { continue }
            guard let owner = info[kCGWindowOwnerPID as String] as? NSNumber else { return nil }
            return owner.int32Value == pid
        }
        return false
    }
}
// Pure timing model. Hover sends explicit show/hide intent, never a toggle.
struct HoverTracker {
    var edgeSince: TimeInterval?
    var outsideSince: TimeInterval?
    var entered = false
    var rearm = true
    var fired = false
    mutating func update(hidden: Bool) { edgeSince = nil; outsideSince = nil; entered = false; rearm = hidden; fired = false }
    mutating func sample(_ pointer: CGPoint,window: HoverWindow,now: TimeInterval,showDelay: Double,hideDelay: Double,background: Bool = false,allowReveal: Bool = true) -> Bool? {
        let atEdge = window.containsTrigger(pointer)
        if atEdge { outsideSince = nil } else { rearm = false; edgeSince = nil }
        // A previous entry still owns leave tracking, but must not prevent a
        // deliberate return to the edge after another app took focus.
        if window.requiresRecall || (background && (!entered || atEdge)) {
            if !atEdge { fired = false; return nil }
            guard allowReveal else { edgeSince = nil; return nil }
            guard !rearm,!fired else { return nil }
            if edgeSince == nil { edgeSince = now }
            if now-edgeSince! >= showDelay { fired = true; return true }
        } else {
            // The top corridor and the 2pt tolerance keep an existing visit
            // alive. Passing through either is not entry into the window.
            if window.containsOpenArea(pointer) {
                outsideSince = nil
                if window.frame.contains(pointer) { entered = true; fired = false }
            } else if !atEdge && entered && !fired {
                if outsideSince == nil { outsideSince = now }
                if now-outsideSince! >= hideDelay { fired = true; return false }
            }
        }
        return nil
    }
}
final class HoverController {
    var onIntent: ((UUID,Bool)->Void)?
    var onInteractionEnded: (()->Void)?
    var interactionProvider: ()->Bool = { PointerInteraction.isBusy }
    var foregroundProvider: ()->pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    private var wasInteracting = false
    private var geometryAfter: TimeInterval = 0
    private var awaitingGeometry = Set<UUID>()
    private var bindings: [UUID:AppBinding] = [:]
    private var bindingOrder: [UUID] = []
    // One reveal per continuous visit. State/focus refreshes cannot release it.
    private var edgeOwner: UUID?
    // Keep the original hit region even if discovery briefly loses the owner
    // or the revealed window changes its position while the mouse is still.
    private var consumedSegment: HoverWindow?
    private var settings = HoverSettings()
    private var windows: [UUID:HoverWindow] = [:]
    private var trackers: [UUID:HoverTracker] = [:]
    private var pendingReveals = Set<UUID>()
    private var timer: Timer?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    var pointerProvider: ()->CGPoint = {
        let point = NSEvent.mouseLocation
        return CGPoint(x:point.x,y:(NSScreen.screens.first?.frame.maxY ?? 0)-point.y)
    }
    private func mouseInAX() -> CGPoint { pointerProvider() }
    var suspended = false
    private var lastTick: TimeInterval = 0
    func configure(_ items: [AppBinding],settings: HoverSettings = HoverSettings()) {
        self.settings = settings
        let items = items.filter(\.allowsHover)
        bindings = Dictionary(items.map{($0.id,$0)},uniquingKeysWith:{$1})
        bindingOrder = items.map(\.id)
        windows = windows.filter { settings.enabled && bindings[$0.key]?.selectedEdge == $0.value.edge && (settings.allowSpaceSwitch || $0.value.onCurrentSpace) }
        if let segment = consumedSegment,!settings.enabled || bindings[segment.id]?.selectedEdge != segment.edge {
            consumedSegment = nil
        }
        trackers = trackers.filter { windows[$0.key] != nil }
        awaitingGeometry.formIntersection(windows.keys)
        pendingReveals.formIntersection(windows.keys)
        updateTimer()
    }
    func update(_ window: HoverWindow) {
        guard settings.enabled,bindings[window.id]?.selectedEdge == window.edge else { return }
        guard settings.allowSpaceSwitch || window.onCurrentSpace else { remove(window.id); return }
        let previous = windows.updateValue(window,forKey:window.id)
        if window.completedMenuReveal {
            // Start a new visit. Leaving the window to click its menu item must not hide it again.
            trackers[window.id] = HoverTracker()
            pendingReveals.remove(window.id)
        }
        if window.automaticHideDeferred,var tracker = trackers[window.id] {
            tracker.outsideSince = nil; tracker.fired = false; tracker.entered = true
            trackers[window.id] = tracker
        }
        let hoverRevealed = window.completedHoverReveal && pendingReveals.remove(window.id) != nil
        if !interactionProvider(),!wasInteracting,window.observedAt >= geometryAfter,
           awaitingGeometry.remove(window.id) != nil {
            var tracker = HoverTracker(); tracker.update(hidden:window.requiresRecall)
            // Dragging a resize handle can leave the pointer outside the new frame.
            let sameVisit = window.identity != nil && previous?.identity == window.identity &&
                previous?.onCurrentSpace == window.onCurrentSpace &&
                !window.requiresRecall && trackers[window.id]?.entered == true
            tracker.entered = hoverRevealed || sameVisit
            // A drop over the edge is not a new hover, even when the target
            // is a visible background window instead of a tucked one.
            tracker.rearm = window.containsTrigger(mouseInAX())
            trackers[window.id] = tracker
            updateTimer(); return
        }
        // Geometry refreshes must not restart dwell timers or lose leave tracking.
        if !hoverRevealed,let previous, previous.hidden == window.hidden, previous.recallPending == window.recallPending,
           previous.manuallyMinimized == window.manuallyMinimized,previous.edge == window.edge,
           previous.screen == window.screen, previous.identity == window.identity,
           previous.onCurrentSpace == window.onCurrentSpace { return }
        var tracker = HoverTracker(); tracker.update(hidden:window.requiresRecall)
        // A Hover reveal owns the leave gesture even if the pointer moves away
        // before the restored window can receive a sample inside its content.
        tracker.entered = hoverRevealed
        let point = mouseInAX()
        tracker.rearm = window.hidden && window.manualHide && window.containsTrigger(point)
        output("hover_tracking",["binding":window.id.uuidString,"hidden":window.hidden,"recall_pending":window.recallPending,"rearm":tracker.rearm,"mouse_x":point.x,"mouse_y":point.y,"screen_x":window.screen.minX,"screen_y":window.screen.minY,"screen_width":window.screen.width,"screen_height":window.screen.height])
        trackers[window.id] = tracker; updateTimer()
    }
    func remove(_ id: UUID) { windows.removeValue(forKey:id); trackers.removeValue(forKey:id); awaitingGeometry.remove(id); pendingReveals.remove(id); updateTimer() }
    func stop() {
        timer?.invalidate(); timer = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        windows.removeAll(); trackers.removeAll(); awaitingGeometry.removeAll(); wasInteracting = false
        edgeOwner = nil; consumedSegment = nil
        pendingReveals.removeAll()
    }
    deinit { stop() }
    private func updateTimer() {
        if windows.isEmpty && consumedSegment == nil { stop(); return }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching:[.mouseMoved,.leftMouseDragged]) { [weak self] _ in self?.tick() }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching:[.mouseMoved,.leftMouseDragged]) { [weak self] event in self?.tick(); return event }
        }
        if timer == nil {
            let value = Timer(timeInterval:0.05,repeats:true) { [weak self] _ in self?.tick() }
            value.tolerance = 0.01; RunLoop.main.add(value,forMode:.common); timer = value
        }
    }
    private func tick() {
        guard !suspended else { return }
        let pointer = mouseInAX()
        if consumedSegment?.containsTrigger(pointer) == false { consumedSegment = nil }
        if windows.isEmpty {
            if consumedSegment == nil { stop() }
            return
        }
        let corner = SystemInterface.isHotCorner(pointer)
        let now = ProcessInfo.processInfo.systemUptime
        if !corner { guard now-lastTick >= 1.0/60 else { return }; lastTick = now }
        if corner || SystemInterface.isPresented {
            // Discard elapsed dwell/leave time. Closing Launchpad must not
            // immediately replay an old hide or reveal gesture.
            for (id,window) in windows {
                var tracker = HoverTracker(); tracker.update(hidden:window.requiresRecall)
                tracker.rearm = window.containsTrigger(pointer)
                trackers[id] = tracker
            }
            pendingReveals.removeAll(); edgeOwner = nil; consumedSegment = nil
            return
        }
        if interactionProvider() {
            wasInteracting = true
            awaitingGeometry.formUnion(windows.keys)
            return
        }
        if wasInteracting {
            wasInteracting = false
            geometryAfter = ProcessInfo.processInfo.systemUptime
            onInteractionEnded?() // Read fresh AX frames before any leave decision.
        }
        let frontPID = foregroundProvider()
        let candidates = bindingOrder.filter { id in
            !awaitingGeometry.contains(id) && windows[id].map { window in
                window.allowsHover(topEnabled:settings.topEnabled) && window.containsTrigger(pointer)
            } == true
        }
        if edgeOwner.map({ candidates.contains($0) }) != true {
            // Preserve the owner while the pointer stays in its segment. For
            // overlapping segments prefer the foreground app, then list order.
            edgeOwner = candidates.first(where:{ windows[$0]?.pid != nil && windows[$0]?.pid == frontPID }) ?? candidates.first
        }
        if consumedSegment == nil,let owner = edgeOwner,let window = windows[owner],window.onCurrentSpace,!window.requiresRecall,window.pid == frontPID,frontPID != nil {
            consumedSegment = window
        }
        var intents: [(UUID,Bool)] = []
        var applicationWindows: [[String:Any]]?
        var readApplicationWindows = false
        for id in bindingOrder {
            guard let window = windows[id],!awaitingGeometry.contains(id),var tracker = trackers[id] else { continue }
            // Disabling the experiment still permits recall of an owned hidden
            // window, but must never enqueue another top hide.
            guard window.allowsHover(topEnabled:settings.topEnabled) else { continue }
            if !window.requiresRecall,window.onCurrentSpace,window.edge == .top,settings.topHideMode == .appHide,
               let pid = window.pid,!window.containsOpenArea(pointer),!window.containsTrigger(pointer) {
                if !readApplicationWindows {
                    applicationWindows = ApplicationHoverArea.visibleWindows(); readApplicationWindows = true
                }
                let inside = ApplicationHoverArea.contains(pointer,pid:pid,windows:applicationWindows)
                if inside != false {
                    // Unknown geometry must not hide an application. A real
                    // sibling also starts leave tracking without changing binding.
                    tracker.outsideSince = nil; tracker.fired = false
                    if inside == true { tracker.entered = true }
                    trackers[id] = tracker; continue
                }
            }
            let background = !window.onCurrentSpace || (window.pid.map { $0 != frontPID } ?? false)
            let intent = tracker.sample(pointer,window:window,now:now,showDelay:settings.showDelay,hideDelay:settings.hideDelay,background:background,
                                        allowReveal:id == edgeOwner && consumedSegment == nil)
            trackers[id] = tracker
            if let intent {
                if intent { consumedSegment = window; pendingReveals.insert(id) }
                intents.append((id,intent))
            }
        }
        // Finish sampling before callbacks can change focus or window state.
        for (id,intent) in intents {
            let frame = windows[id]?.frame ?? .zero
            output("hover_intent",["binding":id.uuidString,"show":intent,"mouse_x":pointer.x,"mouse_y":pointer.y,
                "frame_x":frame.minX,"frame_y":frame.minY,"frame_width":frame.width,"frame_height":frame.height])
            onIntent?(id,intent)
        }
    }
}
