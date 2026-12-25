import AppKit
import Carbon

struct Shortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String
    var title: String {
        [(controlKey,"⌃"),(optionKey,"⌥"),(shiftKey,"⇧"),(cmdKey,"⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }.map { $0.1 }.joined() + keyLabel
    }
    func matches(_ other: Shortcut) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }
    static func capture(_ event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Require a command modifier: typing, arrows and Escape must remain available.
        guard !flags.intersection([.command,.option,.control]).isEmpty else { return nil }
        var modifiers: UInt32 = 0
        for (flag, carbon) in [(NSEvent.ModifierFlags.command,cmdKey),(.option,optionKey),(.control,controlKey),(.shift,shiftKey)] {
            if flags.contains(flag) { modifiers |= UInt32(carbon) }
        }
        let names: [UInt16:String] = [49:"Space",36:"↩",48:"⇥",51:"⌫",53:"Esc",123:"←",124:"→",125:"↓",126:"↑",117:"⌦",115:"Home",119:"End",116:"Page Up",121:"Page Down",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12"]
        let label = names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !label.isEmpty else { return nil }
        return Shortcut(keyCode:UInt32(event.keyCode),modifiers:modifiers,keyLabel:label)
    }
}
enum WindowEdge: String, Codable, CaseIterable {
    case top, bottom, left, right
    static func available(topEnabled: Bool) -> [WindowEdge] { allCases.filter { topEnabled || $0 != .top } }
    var title: String { switch self { case .top: return L("↑ 顶部"); case .bottom: return L("↓ 底部"); case .left: return L("← 左侧"); case .right: return L("→ 右侧") } }
    func hidden(_ frame: CGRect, screen: CGRect, revealWidth: Double = 0) -> CGPoint {
        // Fully off-screen positions can make AppKit pull the window back by
        // a titlebar-sized strip. Keep the original 1pt foothold when set to 0.
        let extent = self == .bottom ? frame.height:frame.width
        let strip = min(max(1,CGFloat(HoverSettings.boundedRevealWidth(revealWidth))),max(0,extent-1))
        switch self {
        case .top: return CGPoint(x:frame.minX,y:screen.minY-frame.height+1)
        case .bottom: return CGPoint(x:frame.minX,y:screen.maxY-strip)
        case .left: return CGPoint(x:screen.minX-frame.width+strip,y:frame.minY)
        case .right: return CGPoint(x:screen.maxX-strip,y:frame.minY)
        }
    }
    func shown(_ frame: CGRect, visible: CGRect) -> CGPoint {
        var point = CGPoint(x:min(max(frame.minX,visible.minX),max(visible.minX,visible.maxX-frame.width)),
                            y:min(max(frame.minY,visible.minY),max(visible.minY,visible.maxY-frame.height)))
        switch self {
        case .left: point.x = visible.minX
        case .right: point.x = visible.maxX-frame.width
        case .top: point.y = visible.minY
        case .bottom: point.y = visible.maxY-frame.height
        }
        return point
    }
}
enum BindingStatusKind {
    case normal, notice, error
}

enum BindingTrigger: CaseIterable {
    case hover, keyboard, both

    var title: String {
        switch self {
        case .hover: return L("仅悬停")
        case .keyboard: return L("仅快捷键")
        case .both: return L("两者皆可")
        }
    }
}
struct AppBinding: Codable, Identifiable {
    let id: UUID
    let bundleID: String
    let name: String
    var path: String
    var shortcut: Shortcut?
    // Missing on older bindings: a saved shortcut used both triggers.
    var shortcutOnly: Bool?
    var trigger: BindingTrigger { shortcut == nil ? .hover : (shortcutOnly == true ? .keyboard : .both) }
    var paused: Bool? // Missing on older bindings.
    var isPaused: Bool { paused == true }
    var allowsHover: Bool { !isPaused && trigger != .keyboard }
    var edge: WindowEdge?
    var windowTitle: String?
    var selectedEdge: WindowEdge { edge ?? .top }
    init(url: URL) throws {
        guard url.pathExtension.lowercased() == "app",let bundle = Bundle(url:url),
              let identifier = bundle.bundleIdentifier, bundle.executableURL != nil else {
            throw PeekError.message(L("请选择有效的 .app 应用。"))
        }
        guard identifier != Bundle.main.bundleIdentifier && identifier != "dev.local.Peek" else {
            throw PeekError.message(L("请选择需要控制的其他应用。"))
        }
        id = UUID(); bundleID = identifier; path = url.path
        name = (bundle.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey:"CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
    }
    var runningApplication: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier:bundleID).first { !$0.isTerminated }
    }
    var resolvedURL: URL? {
        let saved = URL(fileURLWithPath:path)
        if FileManager.default.fileExists(atPath:path),Bundle(url:saved)?.bundleIdentifier == bundleID { return saved }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID)
    }
}
enum PeekError: LocalizedError {
    case message(String)
    case failure(String,String)
    var reason: String? { if case .failure(let code,_) = self { return code }; return nil }
    var errorDescription: String? { switch self { case .message(let text),.failure(_,let text): return text } }
}
private enum LegacyAnimationSpeed: Int, Codable {
    case slow, medium, fast
    var duration: Double { switch self { case .slow: return 0.45; case .medium: return 0.22; case .fast: return 0.10 } }
}
enum TopHideMode: String, Codable, CaseIterable {
    case minimize, appHide
    var title: String { self == .appHide ? L("隐藏整个应用"):L("最小化窗口") }
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "shade", "compression": self = .minimize
        case "appHide": self = .appHide
        case "minimize": self = .minimize
        default: throw DecodingError.dataCorrupted(.init(codingPath:decoder.codingPath,debugDescription:"Unknown top hide mode"))
        }
    }
}
enum AppLaunchTrigger: String, Codable, CaseIterable {
    case shortcut, hover, disabled

    var title: String {
        switch self {
        case .shortcut: return L("快捷键启动")
        case .hover: return L("悬停启动")
        case .disabled: return L("不触发")
        }
    }

    func allows(_ source: String) -> Bool {
        // Selecting an app in Peek's menu is an explicit open command.
        source == "menu" || (self == .shortcut && source == "hotkey") || (self == .hover && source == "hover")
    }
}

struct HoverSettings: Codable, Equatable {
    private static let defaultDuration = 0.0
    private static let defaultRevealWidth = 10.0

    var appLaunchTrigger: AppLaunchTrigger = .disabled
    var enabled = true
    var showDelay = 0.0
    var hideDelay = 0.0
    var showDuration: Double
    var hideDuration: Double
    var revealWidth: Double
    var topEnabled = false
    var topHideMode: TopHideMode = .minimize
    var allowSpaceSwitch = true
    static func boundedRevealWidth(_ value: Double) -> Double { value.isFinite ? max(0,min(100,value.rounded())):defaultRevealWidth }
    // Extra title-bar pixels forced on screen must not intercept another app's controls.
    // HoverWindow applies the independent 3pt minimum along the screen edge.
    func triggerWidth(for edge: WindowEdge,visibleStrip: CGRect) -> CGFloat {
        guard edge != .top,!visibleStrip.isNull else { return 0 }
        return min(CGFloat(revealWidth),edge == .bottom ? visibleStrip.height:visibleStrip.width)
    }
    static func boundedDuration(_ value: Double) -> Double { value.isFinite ? max(0,min(1,value)):defaultDuration }
    init(enabled: Bool = true, showDelay: Double = 0, hideDelay: Double = 0,
         showDuration: Double = defaultDuration, hideDuration: Double = defaultDuration, revealWidth: Double = defaultRevealWidth,
         topEnabled: Bool = false, topHideMode: TopHideMode = .minimize, allowSpaceSwitch: Bool = true) {
        self.enabled = enabled; self.showDelay = showDelay; self.hideDelay = hideDelay
        self.showDuration = Self.boundedDuration(showDuration); self.hideDuration = Self.boundedDuration(hideDuration)
        self.revealWidth = Self.boundedRevealWidth(revealWidth)
        self.topEnabled = topEnabled; self.topHideMode = topHideMode; self.allowSpaceSwitch = allowSpaceSwitch
    }
    private enum CodingKeys: String, CodingKey { case appLaunchTrigger, enabled, showDelay, hideDelay, showDuration, hideDuration, showSpeed, hideSpeed, revealWidth, topEnabled, topHideMode, allowSpaceSwitch, topCompressionEnabled, topMinimizeEnabled }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        appLaunchTrigger = try values.decodeIfPresent(AppLaunchTrigger.self,forKey:.appLaunchTrigger) ?? .disabled
        enabled = try values.decodeIfPresent(Bool.self,forKey:.enabled) ?? true
        showDelay = max(0,min(5,try values.decodeIfPresent(Double.self,forKey:.showDelay) ?? 0))
        hideDelay = max(0,min(10,try values.decodeIfPresent(Double.self,forKey:.hideDelay) ?? 0))
        func duration(_ key: CodingKeys,_ legacy: CodingKeys) throws -> Double {
            if let value = try values.decodeIfPresent(Double.self,forKey:key) { return Self.boundedDuration(value) }
            return try values.decodeIfPresent(LegacyAnimationSpeed.self,forKey:legacy)?.duration ?? Self.defaultDuration
        }
        showDuration = try duration(.showDuration,.showSpeed)
        hideDuration = try duration(.hideDuration,.hideSpeed)
        revealWidth = Self.boundedRevealWidth(try values.decodeIfPresent(Double.self,forKey:.revealWidth) ?? Self.defaultRevealWidth)
        let legacyMinimize = try values.decodeIfPresent(Bool.self,forKey:.topMinimizeEnabled) ?? false
        topEnabled = try values.decodeIfPresent(Bool.self,forKey:.topEnabled)
            ?? values.decodeIfPresent(Bool.self,forKey:.topCompressionEnabled) ?? legacyMinimize
        // Legacy titlebar/compression choices remain minimization after migration.
        topHideMode = try values.decodeIfPresent(TopHideMode.self,forKey:.topHideMode) ?? .minimize
        allowSpaceSwitch = try values.decodeIfPresent(Bool.self,forKey:.allowSpaceSwitch) ?? true
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy:CodingKeys.self)
        try values.encode(appLaunchTrigger,forKey:.appLaunchTrigger)
        try values.encode(enabled,forKey:.enabled)
        try values.encode(showDelay,forKey:.showDelay); try values.encode(hideDelay,forKey:.hideDelay)
        try values.encode(showDuration,forKey:.showDuration); try values.encode(hideDuration,forKey:.hideDuration)
        try values.encode(revealWidth,forKey:.revealWidth)
        try values.encode(topEnabled,forKey:.topEnabled)
        try values.encode(topHideMode,forKey:.topHideMode)
        try values.encode(allowSpaceSwitch,forKey:.allowSpaceSwitch)
    }
}
enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return L("跟随系统")
        case .light: return L("浅色")
        case .dark: return L("深色")
        }
    }
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named:.aqua)
        case .dark: NSApp.appearance = NSAppearance(named:.darkAqua)
        }
    }
}
final class BindingStore {
    private let defaults: UserDefaults
    private let key = "ApplicationBindings.v1"
    private(set) var bindings: [AppBinding] = []
    private(set) var hoverSettings = HoverSettings()
    private let hoverKey = "HoverSettings.v1"
    private let menuBarKey = "MenuBarIconVisible.v1"
    private let appearanceKey = "InterfaceAppearance.v1"
    var appearance: AppAppearance {
        get { defaults.string(forKey:appearanceKey).flatMap(AppAppearance.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue,forKey:appearanceKey) }
    }
    private(set) var menuBarIconVisible = true
    private var bindingError: String?
    private var hoverError: String?
    var loadError: String? { bindingError ?? hoverError }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        menuBarIconVisible = defaults.object(forKey:menuBarKey) as? Bool ?? true
        if let raw = defaults.object(forKey:hoverKey) {
            do {
                guard let data = raw as? Data else { throw CocoaError(.propertyListReadCorrupt) }
                hoverSettings = try JSONDecoder().decode(HoverSettings.self,from:data)
            } catch { output("config_read_failed",["key":hoverKey,"reason":"invalid_settings"]); hoverError = L("收放配置无法读取，原始数据已保留。") }
        }
        if let raw = defaults.object(forKey:key) {
            do {
                guard let data = raw as? Data else { throw CocoaError(.propertyListReadCorrupt) }
                let saved = try JSONDecoder().decode([AppBinding].self,from:data)
                guard Set(saved.map(\.id)).count == saved.count, Set(saved.map(\.bundleID)).count == saved.count,
                      saved.allSatisfy({ ($0.shortcut?.keyCode ?? 0) <= UInt32(UInt16.max) }) else { throw CocoaError(.propertyListReadCorrupt) }
                bindings = saved
            } catch { output("config_read_failed",["key":key,"reason":"invalid_bindings"]); bindingError = L("应用配置无法读取，原始数据已保留。") }
        }
    }
    private func save(_ next: [AppBinding]) throws {
        if let bindingError { throw PeekError.message(bindingError) }
        let data = try JSONEncoder().encode(next)
        defaults.set(data,forKey:key); bindings = next; output("bindings_saved",["count":next.count])
    }
    @discardableResult func add(_ url: URL) throws -> UUID {
        var item = try AppBinding(url:url)
        item.edge = .right
        if let existing = bindings.first(where:{$0.bundleID == item.bundleID}) { return existing.id }
        try save(bindings + [item]); output("binding_added",["binding":item.id.uuidString,"bundle":item.bundleID]); return item.id
    }
    @discardableResult func replace(_ id: UUID, with url: URL) throws -> UUID {
        var item = try AppBinding(url:url)
        guard let index = bindings.firstIndex(where:{ $0.id == id }) else { return id }
        let old = bindings[index]
        guard old.bundleID != item.bundleID else { return id }
        guard !bindings.contains(where:{ $0.bundleID == item.bundleID }) else {
            throw PeekError.message(L("{0} 已在列表中，请直接编辑该条目。",item.name))
        }
        // Keep the row's settings but never transfer window identity or recovery records.
        item.edge = old.edge; item.shortcut = old.shortcut; item.shortcutOnly = old.shortcutOnly
        item.paused = old.paused
        var next = bindings
        next[index] = item
        try save(next)
        output("binding_replaced",["previous":id.uuidString,"binding":item.id.uuidString,"bundle":item.bundleID])
        return item.id
    }
    private func checkShortcut(_ shortcut: Shortcut, for id: UUID) throws {
        if let owner = bindings.first(where:{ !$0.isPaused && $0.id != id && $0.shortcut?.matches(shortcut) == true }) {
            throw PeekError.message(L("{0} 正在使用 {1}。请暂停该应用或改用其他快捷键。",owner.name,shortcut.title))
        }
    }
    @discardableResult func togglePause(_ id: UUID) throws -> AppBinding? {
        var next = bindings
        guard let index = next.firstIndex(where:{ $0.id == id }) else { return nil }
        if next[index].isPaused,let shortcut = next[index].shortcut { try checkShortcut(shortcut,for:id) }
        next[index].paused = next[index].isPaused ? nil : true
        try save(next)
        output("binding_pause_changed",["binding":id.uuidString,"paused":next[index].isPaused])
        return next[index]
    }
    func setShortcut(_ shortcut: Shortcut?, for id: UUID, shortcutOnly: Bool? = nil) throws {
        var next = bindings
        guard let index = next.firstIndex(where:{$0.id == id}) else { return }
        // Switching trigger modes on a paused row doesn't reclaim its saved key.
        if let shortcut,!next[index].isPaused || next[index].shortcut?.matches(shortcut) != true {
            try checkShortcut(shortcut,for:id)
        }
        next[index].shortcut = shortcut
        if shortcut == nil { next[index].shortcutOnly = nil }
        else if let shortcutOnly { next[index].shortcutOnly = shortcutOnly ? true : nil }
        try save(next); output("binding_trigger_changed",["binding":id.uuidString,"trigger":String(describing:next[index].trigger)])
    }
    func configure(_ id: UUID, edge: WindowEdge? = nil, windowTitle: String? = nil, changeWindow: Bool = false) throws {
        var next = bindings
        guard let index = next.firstIndex(where:{$0.id == id}) else { return }
        if let edge { next[index].edge = edge }
        if changeWindow { next[index].windowTitle = windowTitle }
        try save(next); output("binding_configured",["binding":id.uuidString,"edge":next[index].selectedEdge.rawValue])
    }
    func configureHover(enabled: Bool? = nil, showDelay: Double? = nil, hideDelay: Double? = nil,
                        showDuration: Double? = nil, hideDuration: Double? = nil, revealWidth: Double? = nil, topEnabled: Bool? = nil, topHideMode: TopHideMode? = nil, allowSpaceSwitch: Bool? = nil, appLaunchTrigger: AppLaunchTrigger? = nil) throws {
        if let hoverError { throw PeekError.message(hoverError) }
        var next = hoverSettings
        if let appLaunchTrigger { next.appLaunchTrigger = appLaunchTrigger }
        if let enabled { next.enabled = enabled }
        if let topEnabled { next.topEnabled = topEnabled }
        if let topHideMode { next.topHideMode = topHideMode }
        if let allowSpaceSwitch { next.allowSpaceSwitch = allowSpaceSwitch }
        if let showDuration { next.showDuration = HoverSettings.boundedDuration(showDuration) }
        if let hideDuration { next.hideDuration = HoverSettings.boundedDuration(hideDuration) }
        if let revealWidth { next.revealWidth = HoverSettings.boundedRevealWidth(revealWidth) }
        if let value = showDelay,value.isFinite { next.showDelay = max(0,min(5,value)) }
        if let value = hideDelay,value.isFinite { next.hideDelay = max(0,min(10,value)) }
        let data = try JSONEncoder().encode(next)
        defaults.set(data,forKey:hoverKey); hoverSettings = next; output("settings_saved",["settings":(try? JSONSerialization.jsonObject(with:data)) ?? [:]])
    }
    func setMenuBarIconVisible(_ visible: Bool) {
        defaults.set(visible,forKey:menuBarKey); menuBarIconVisible = visible
    }
    func remove(_ id: UUID) throws {
        guard bindings.contains(where:{$0.id == id}) else { return }
        try save(bindings.filter{$0.id != id})
        output("binding_removed",["binding":id.uuidString])
    }
}
