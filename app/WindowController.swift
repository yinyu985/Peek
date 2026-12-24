import AppKit
import ApplicationServices

// Read-only identity lookup. Never infer a recovery target from its title.
@_silgen_name("_AXUIElementGetWindow") private func axGetWindowNumber(_ element: AXUIElement,_ number: UnsafeMutablePointer<CGWindowID>) -> AXError
private func axWindowNumber(_ element: AXUIElement) -> CGWindowID? {
    var number: CGWindowID = 0
    return axGetWindowNumber(element,&number) == .success && number != 0 ? number:nil
}

private func axRead(_ element: AXUIElement,_ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element,key as CFString,&value)
    if result != .success,let seen = Thread.current.threadDictionary["Peek.axFailures"] as? NSMutableSet {
        let signature = "\(key):\(result.rawValue)"
        if !seen.contains(signature) { seen.add(signature); output("ax_read_failed",["attribute":key,"ax_code":result.rawValue]) }
    }
    return result == .success ? value:nil
}
func axFrame(_ window: AXUIElement) -> CGRect? {
    guard let p = axRead(window,kAXPositionAttribute),CFGetTypeID(p) == AXValueGetTypeID(),
          let s = axRead(window,kAXSizeAttribute),CFGetTypeID(s) == AXValueGetTypeID(),
          AXValueGetType(p as! AXValue) == .cgPoint,AXValueGetType(s as! AXValue) == .cgSize else { return nil }
    var point = CGPoint.zero; var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue,.cgPoint,&point),AXValueGetValue(s as! AXValue,.cgSize,&size),
          point.x.isFinite,point.y.isFinite,size.width > 0,size.height > 0 else { return nil }
    return CGRect(origin:point,size:size)
}
extension DockStrip {
    static func current() -> DockStrip? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.05)
        guard let children = axRead(app,kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for list in children {
            AXUIElementSetMessagingTimeout(list,0.05)
            guard axRead(list,kAXRoleAttribute) as? String == kAXListRole,
                  let orientation = axRead(list,kAXOrientationAttribute) as? String,
                  orientation == kAXVerticalOrientationValue || orientation == kAXHorizontalOrientationValue,
                  let frame = axFrame(list) else { continue }
            var displays = [CGDirectDisplayID](repeating:0,count:32)
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(UInt32(displays.count),&displays,&count) == .success else { return nil }
            let side = CFPreferencesCopyAppValue("orientation" as CFString,"com.apple.dock" as CFString) as? String
            return DockStrip(frame:frame,vertical:orientation == kAXVerticalOrientationValue,orientation:side,
                             screens:displays.prefix(Int(count)).map(CGDisplayBounds))
        }
        return nil
    }
}
private func serverFrame(_ number: CGWindowID,visibleOwner: pid_t? = nil) -> CGRect? {
    guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow,number) as? [[String:Any]])?.first,
          let bounds = info[kCGWindowBounds as String] as? [String:Any] else { return nil }
    if let visibleOwner {
        guard (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number,
              (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == visibleOwner,
              (info[kCGWindowIsOnscreen as String] as? Bool) == true else { return nil }
    }
    return CGRect(dictionaryRepresentation:bounds as CFDictionary)
}
// Main thread only. AX and WindowServer use the primary display's top-left origin.
private func displaySnapshot() -> [(CGRect,CGRect)] {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    func convert(_ frame: CGRect) -> CGRect { CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height) }
    return NSScreen.screens.map { (convert($0.frame),convert($0.visibleFrame)) }
}
private func axMove(_ window: AXUIElement,_ point: CGPoint) -> Bool {
    var value = CGPoint(x:point.x.rounded(),y:point.y.rounded())
    let result = AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&value)!)
    if result != .success { output("ax_write_failed",["attribute":kAXPositionAttribute,"ax_code":result.rawValue]) }; return result == .success
}
private func axResize(_ window: AXUIElement,_ size: CGSize) -> Bool {
    output("window_resize_requested",["width":size.width,"height":size.height])
    var value = size
    let result = AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&value)!)
    if result != .success { output("ax_write_failed",["attribute":kAXSizeAttribute,"ax_code":result.rawValue]) }; return result == .success
}
private func near(_ a: CGPoint,_ b: CGPoint) -> Bool { abs(a.x-b.x) < 2 && abs(a.y-b.y) < 2 }
private func onScreenWindows() -> [[String:Any]] {
    CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
}
enum WindowAnimationMode: String { case windowMove, windowResize, systemMinimize, systemHide }
struct ProcessStart: Codable, Equatable {
    let seconds: UInt64
    let microseconds: UInt64
    static func read(_ pid: pid_t) -> ProcessStart? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size else { return nil }
        return ProcessStart(seconds:info.pbi_start_tvsec,microseconds:info.pbi_start_tvusec)
    }
}
enum ProcessIdentity { case same, gone, unknown }
struct WindowIdentity: Codable, Equatable {
    let pid: pid_t
    let processStart: ProcessStart
    let number: CGWindowID
}
enum WindowHideStrategy: String, Codable {
    case edgeMove, compression, minimize, shade, parked, appHide
    var animationMode: WindowAnimationMode {
        switch self { case .edgeMove, .shade, .parked: return .windowMove; case .appHide: return .systemHide; case .compression: return .windowResize; case .minimize: return .systemMinimize }
    }
}
struct WindowRecovery: Codable, Equatable {
    let bindingID: UUID
    let pid: pid_t
    let launch: Double
    let bundle: String
    // Old title keys are ignored by Codable. New journals contain no titles.
    var ownedFrame: CGRect? = nil
    var ownedScreen: CGRect? = nil
    var original: CGRect
    var processStart: ProcessStart? = nil
    var applicationHidden: Bool? = nil // True only after journaling our own app hide.
    var hiddenSpaceIDs: [UInt64]? = nil
    // Decode old journals only. New operations never park or create title bars.
    var parkedFrame: CGRect? = nil
    var shadeSpaceIDs: [UInt64]? = nil
    var windowNumber: CGWindowID? = nil
    var hideStrategy: WindowHideStrategy? = nil
    var originalMinimized: Bool? = nil
    var compressedFrame: CGRect? = nil // Last geometry written by Peek, never the expanded size.
    var compressionInProgress: Bool? = nil
    var detachedRecoveryID: UUID? = nil
    var journalID: UUID { detachedRecoveryID ?? bindingID }
    func lostEdgeDisplay(_ screens: [CGRect]) -> Bool {
        hideStrategy == .edgeMove && ownedScreen.map { !screens.contains($0) } == true
    }
    var identity: WindowIdentity? {
        guard let processStart,let windowNumber else { return nil }
        return WindowIdentity(pid:pid,processStart:processStart,number:windowNumber)
    }
}
private final class ManagedWindow {
    var element: AXUIElement
    var recovery: WindowRecovery
    var number: CGWindowID
    var hidden = false
    var hasShown = false
    var generation = 0
    var tuckedOrigin: CGPoint?
    // Hover width captured at hide time, not the title bar's actual exposure.
    var revealWidth: CGFloat = 0
    var recalledWith: ApplicationRecallMethod?
    var inheritsHiddenState = false
    var needsSavedLayout = false
    var hasManagedState = false
    init(_ element: AXUIElement,_ record: WindowRecovery,_ number: CGWindowID) {
        self.element = element; recovery = record; self.number = number
    }
}
// AppKit may interpolate even a single AXPosition change for ~250 ms.
// This attribute belongs to the whole process, not the window. Only bracket
// the synchronous geometry write, never focus, polling or a frame delay.
private struct EdgePositionWriter {
    private static let attribute = "AXEnhancedUserInterface" as CFString
    private let target: ManagedWindow
    private let app: AXUIElement
    private var canSuppress = true
    private(set) var suppressed = false

    init(_ target: ManagedWindow) {
        self.target = target
        app = AXUIElementCreateApplication(target.recovery.pid)
        AXUIElementSetMessagingTimeout(app,0.1)
    }
    private func enhanced() -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app,Self.attribute,&value) == .success,
              let value,CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value as? Bool
    }
    private func restore(_ identity: WindowIdentity) -> Bool {
        // A setter can report kAXErrorNotImplemented despite changing the
        // value. Trust readback, and never follow a reused PID.
        for _ in 0..<2 {
            guard ProcessStart.read(identity.pid) == identity.processStart else { return false }
            _ = AXUIElementSetAttributeValue(app,Self.attribute,kCFBooleanTrue)
            if enhanced() == true { return true }
        }
        return false
    }
    mutating func move(to point: CGPoint,correcting size: CGSize? = nil,validate: () throws -> Void) throws {
        let element = target.element
        func write() throws {
            try validate()
            if let size {
                guard axResize(element,size) else { throw PeekError.message(L("窗口尺寸恢复失败。")) }
                try validate()
            }
            guard axMove(element,point) else { throw PeekError.failure("ax_move_rejected",L("窗口拒绝移动，已尝试恢复原位。")) }
        }
        var writable = DarwinBoolean(false)
        guard canSuppress,!NSWorkspace.shared.isVoiceOverEnabled,!NSWorkspace.shared.isSwitchControlEnabled,
              let identity = target.recovery.identity,enhanced() == true,
              AXUIElementIsAttributeSettable(app,Self.attribute,&writable) == .success,writable.boolValue else {
            canSuppress = false
            return try write()
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element,&pid) == .success,pid == identity.pid,
              ProcessStart.read(pid) == identity.processStart,axWindowNumber(element) == identity.number else {
            throw WindowInterruption.superseded
        }
        _ = AXUIElementSetAttributeValue(app,Self.attribute,kCFBooleanFalse)
        let state = enhanced()
        defer {
            if state != true,!restore(identity) {
                canSuppress = false
                output("edge_motion_restore_failed",["pid":pid,"window":identity.number])
            }
        }
        if state == false { suppressed = true } else { canSuppress = false }
        try write()
    }
}
private struct RecallAnchor: Codable, Equatable {
    let screen: CGRect
    let frame: CGRect
    var hidden: Bool? = nil // Optional for migration from geometry-only anchors.
    var identity: WindowIdentity? = nil
    var confirmedForHide: Bool? = nil
    var lastHiddenSize: CGSize? = nil
}
private enum WindowInterruption: Error { case userInteraction, superseded, sizeMismatch, dockHover }
final class WindowController {
    private let worker = DispatchQueue(label:"Peek.WindowControl",qos:.userInitiated)
    private var windows: [UUID:ManagedWindow] = [:] // Worker queue only.
    private var records: [UUID:WindowRecovery] = [:]
    private var busyIDs = Set<UUID>() // Main queue only.
    private var pendingToggles = Set<UUID>()
    private enum PendingReveal { case hover, menu, statusItem(WindowIdentity) }
    private var pendingReveals: [UUID:PendingReveal] = [:]
    private var detachedIDs = Set<UUID>() // Main queue only; discard late callbacks after removal.
    private var quitting = false
    private var requestEpoch: [UUID:UInt] = [:] // Main queue only.
    // Display changes invalidate geometry even when a worker is blocked in AX.
    private var displayEpoch = 0
    private var displayRevision: Int {
        epochLock.lock(); defer { epochLock.unlock() }
        return displayEpoch
    }
    private(set) var recoveryReadFailed = false
    private var journalIssue: RecoveryJournal.Issue?
    var recoveryWarning: String { journalIssue?.localizedDescription ?? L("窗口恢复文件无法读取。原件已保留，窗口管理已暂停。请检查文件后重新启动 Peek。") }
    private var hoverRefreshPending = false // Main queue only.
    private var queuedRefresh: [AppBinding]? // Keep the latest geometry request during a slow AX pass.
    // AX discovery can lag behind the click. Freeze eligibility with one
    // WindowServer read, then let normal discovery identify the bound window.
    private struct ResumeVisit {
        let candidates: [WindowIdentity]
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        init?(_ binding: AppBinding) {
            guard let app = binding.runningApplication,!app.isHidden,
                  let start = ProcessStart.read(app.processIdentifier),
                  let list = ApplicationHoverArea.visibleWindows() else { return nil }
            let pid = app.processIdentifier
            candidates = list.compactMap { info in
                guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                      let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
                return WindowIdentity(pid:pid,processStart:start,number:number)
            }
            if candidates.isEmpty { return nil }
        }
    }
    private var resumeVisits: [UUID:ResumeVisit] = [:] // Main queue only.
    private let epochLock = NSLock()
    private var epoch = 0
    private var observer: NSObjectProtocol?
    private let journal: RecoveryJournal
    private var waitingIntentValid: (()->Bool)? // Worker only; a new focus request supersedes long waits.
    private var requestStillValid: (()->Bool)? // Worker only; recheck at mutation/wait boundaries.
    private var latestForegroundIntent: UUID? // Main only; another explicit recall supersedes a slow focus wait.
    private let recallMemory: ApplicationRecallMemory
    private let anchorDefaults: UserDefaults
    private var anchors: [String:RecallAnchor] = [:] // Worker queue only.
    private var skippedSizes: [UUID:CGSize] = [:] // Suppress repeated discovery logs.
    private var automaticRequest = false
    private var skipInheritanceOnce = Set<UUID>() // Direction changes and user layout changes are not app restarts.
    var onWindowState: ((HoverWindow)->Void)?
    var onWindowRemoved: ((UUID)->Void)?
    var onBindingStatus: ((UUID,String,BindingStatusKind)->Void)?
    var onPermissionNeeded: (()->Void)?
    var animationSettings = HoverSettings() // Read on main, captured per request.
    var bindingProvider: ((UUID)->AppBinding?)? // Main queue only.
    private func allowsRequest(_ binding: AppBinding,source: String) -> Bool {
        let current: AppBinding
        if let bindingProvider {
            guard let saved = bindingProvider(binding.id) else { return false }
            current = saved
        } else { current = binding }
        guard !binding.isPaused,!current.isPaused,current.selectedEdge == binding.selectedEdge else { return false }
        switch source {
        case "menu": return current.bundleID == binding.bundleID
        case "status_item": return current.bundleID == "com.tencent.xinWeChat" && current.selectedEdge != .top
        case "hotkey": return current.shortcut != nil && current.shortcut == binding.shortcut
        case "hover": return animationSettings.enabled && current.allowsHover
        default: return current.shortcut != nil || animationSettings.enabled
        }
    }
    var interactionProvider: ()->Bool = { PointerInteraction.isBusy }
    var foregroundProvider: ()->pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var pointerProvider: ()->CGPoint? = { CGEvent(source:nil)?.location }
    private func respectUserInteraction() throws {
        if requestStillValid?() == false { throw WindowInterruption.superseded }
        if interactionProvider() || (automaticRequest && SystemInterface.pausesAutomaticControl) { throw WindowInterruption.userInteraction }
    }
    init(recoveryURL: URL? = nil,recallDefaults: UserDefaults = .standard) {
        recallMemory = ApplicationRecallMemory(defaults:recallDefaults)
        anchorDefaults = recallDefaults
        var migratedSizes = false
        if let data = recallDefaults.data(forKey:"RecallAnchors.v1"),
           let saved = try? JSONDecoder().decode([String:RecallAnchor].self,from:data) {
            anchors = saved.mapValues { old in
                var anchor = old
                if anchor.lastHiddenSize == nil,anchor.hidden == true,anchor.confirmedForHide == true {
                    anchor.lastHiddenSize = anchor.frame.size
                    migratedSizes = true
                }
                return anchor
            }
        }
        journal = RecoveryJournal(url:recoveryURL ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Peek/window-recovery.json"))
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.activeSpaceDidChangeNotification,object:nil,queue:.main) { [weak self] _ in
            guard let self else { return }
            self.resumeVisits.removeAll()
            self.epochLock.lock(); self.epoch += 1; self.epochLock.unlock()
        }
        do {
            records = try journal.load()
            if migratedSizes,let data = try? JSONEncoder().encode(anchors) {
                anchorDefaults.set(data,forKey:"RecallAnchors.v1")
            }
        } catch {
            recoveryReadFailed = true; journalIssue = error as? RecoveryJournal.Issue
            output("recovery_read_failed",["reason":(error as? RecoveryJournal.Issue)?.rawValue ?? "journal_read_or_decode","domain":(error as NSError).domain,"code":(error as NSError).code])
        }
    }
    deinit { if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }
    func displaysChanged() {
        resumeVisits.removeAll()
        epochLock.lock(); defer { epochLock.unlock() }
        displayEpoch += 1
        epoch += 1
    }
    private func spaceEpoch() -> Int { epochLock.lock(); defer { epochLock.unlock() }; return epoch }
    private func persist() throws {
        guard !recoveryReadFailed else { throw PeekError.message(recoveryWarning) }
        do { try journal.save(records) } catch {
            output("journal_save_failed",["reason":(error as? RecoveryJournal.Issue)?.rawValue ?? "write_failed","domain":(error as NSError).domain,"code":(error as NSError).code]); throw error
        }
    }
    private func processIdentity(_ record: WindowRecovery) -> ProcessIdentity {
        guard record.pid > 0 else { return .unknown }
        if let current = ProcessStart.read(record.pid),let saved = record.processStart {
            return current == saved ? .same:.gone
        }
        if kill(record.pid,0) != 0 && errno == ESRCH { return .gone }
        // Old journals have AppKit's launch date, which differs slightly from
        // the kernel timestamp. Missing AppKit metadata is unknown, not death.
        guard record.processStart == nil else { return .unknown }
        return DispatchQueue.main.sync {
            guard let app = NSRunningApplication(processIdentifier:record.pid),
                  app.bundleIdentifier == record.bundle,let launch = app.launchDate,
                  abs(launch.timeIntervalSince1970-record.launch)<0.001,!app.isTerminated else { return .unknown }
            return .same
        }
    }
    private func alive(_ record: WindowRecovery) -> Bool { processIdentity(record) == .same }
    private func application(_ record: WindowRecovery) throws -> NSRunningApplication {
        switch processIdentity(record) {
        case .gone: throw PeekError.failure("process_ended",L("原应用进程已结束或已重启，已停止操作旧窗口。"))
        case .unknown: throw PeekError.failure("process_identity_unknown",L("应用身份暂时无法确认，已保留恢复记录，请稍后重试。"))
        case .same: break
        }
        for _ in 0..<20 {
            if let app = DispatchQueue.main.sync(execute:{ NSRunningApplication(processIdentifier:record.pid) }) { return app }
            Thread.sleep(forTimeInterval:0.025)
        }
        throw PeekError.message(L("应用状态暂时无法读取，已保留恢复记录，请稍后重试。"))
    }
    private func compressionAlreadyRestored(_ record: WindowRecovery) -> Bool {
        guard record.hideStrategy == .compression,let number = record.windowNumber else { return false }
        // A read-only confirmation of the exact window's full original frame.
        // Electron can temporarily omit AXWindows even after restoring its size.
        for sample in 0..<4 {
            guard alive(record),
                  let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow,number) as? [[String:Any]])?.first,
                  (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number,
                  (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == record.pid,
                  let bounds = info[kCGWindowBounds as String] as? [String:Any],
                  let actual = CGRect(dictionaryRepresentation:bounds as CFDictionary),
                  near(actual.origin,record.original.origin),sameSize(actual.size,record.original.size) else { return false }
            if sample < 3 { Thread.sleep(forTimeInterval:0.05) }
        }
        return true
    }
    private func recoveredElement(_ record: WindowRecovery) -> AXUIElement? {
        guard alive(record),let number = record.windowNumber else { return nil }
        let app = AXUIElementCreateApplication(record.pid); AXUIElementSetMessagingTimeout(app,0.35)
        var candidates = axRead(app,kAXWindowsAttribute) as? [AXUIElement] ?? []
        // Some apps omit AXWindows during activation but publish the main or
        // focused element. All candidates must still have the exact saved ID.
        for key in [kAXFocusedWindowAttribute,kAXMainWindowAttribute] {
            if let value = axRead(app,key),CFGetTypeID(value) == AXUIElementGetTypeID() {
                candidates.append(value as! AXUIElement)
            }
        }
        guard let matching = candidates.first(where:{ axWindowNumber($0) == number }) else { return nil }
        AXUIElementSetMessagingTimeout(matching,0.25)
        return matching
    }
    // An unreadable AX handle is not proof of closure. Require a live,
    // non-hidden process and agreement from AX and the all-Spaces server list.
    private func targetEnded(_ record: WindowRecovery) -> Bool {
        if processIdentity(record) == .gone { return true }
        guard alive(record),let number = record.windowNumber,
              NSRunningApplication(processIdentifier:record.pid)?.isHidden == false else { return false }
        for _ in 0..<3 {
            let app = AXUIElementCreateApplication(record.pid)
            AXUIElementSetMessagingTimeout(app,0.25)
            guard alive(record),NSRunningApplication(processIdentifier:record.pid)?.isHidden == false,
                  let elements = axRead(app,kAXWindowsAttribute) as? [AXUIElement] else { return false }
            let ids = elements.compactMap(axWindowNumber)
            guard ids.count == elements.count,!ids.contains(number),
                  let list = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]],
                  !list.contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number}) else { return false }
            Thread.sleep(forTimeInterval:0.05)
        }
        return true
    }
    private func retireEndedTarget(_ id: UUID,confirmFocused: Bool = false) throws {
        // End app-hide ownership when a verified replacement is visible.
        if let target = windows[id],try adoptVisibleApplicationWindow(target,confirmFocused:confirmFocused) { return }
        guard let record = windows[id]?.recovery ?? records[id] else { return }
        let saved = records[id]
        if saved?.hideStrategy == .edgeMove || (saved == nil && windows[id]?.recovery.hideStrategy == nil),
           let (element,number,frame) = visibleReplacement(for:record,confirmFocused:confirmFocused) {
            if let saved {
                var detached = saved
                detached.detachedRecoveryID = UUID()
                records.removeValue(forKey:id)
                records[detached.journalID] = detached
                do { try persist() } catch {
                    records.removeValue(forKey:detached.journalID); records[id] = saved; throw error
                }
            }
            let target = ManagedWindow(element,WindowRecovery(bindingID:id,pid:record.pid,launch:record.launch,bundle:record.bundle,
                original:frame,processStart:record.processStart,windowNumber:number),number)
            target.hasShown = true
            windows[id] = target
            output(saved == nil ? "window_target_selected":"window_recovery_detached",
                ["binding":id.uuidString,"pid":record.pid,"previous_window":record.windowNumber ?? 0,
                 "window":number,"replay_hidden":false])
            return
        }
        guard targetEnded(record) else { return }
        let oldWindow = windows.removeValue(forKey:id)
        if let oldRecord = records.removeValue(forKey:id) {
            do { try persist() } catch { windows[id] = oldWindow; records[id] = oldRecord; throw error }
        }
    }
    private func matchesHiddenSize(_ size: CGSize,for id: UUID) -> Bool {
        guard let saved = anchors[id.uuidString]?.lastHiddenSize else { return true }
        return saved == size
    }
    // A recreated window can have a different frame. Only infer a new main
    // window when the application publishes one unambiguous document window.
    private func canAdoptResizedWindow(_ window: AXUIElement,among listed: [AXUIElement],pid: pid_t,confirmFocused: Bool) -> Bool {
        guard let number = axWindowNumber(window),axRead(window,kAXModalAttribute) as? Bool == false,
              axRead(window,"AXFullScreen") as? Bool != true,WindowSpaces.membership(number) == .current else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.25)
        if confirmFocused,foregroundProvider() == pid,
           let focused = axRead(app,kAXFocusedWindowAttribute),CFEqual(focused,window) { return true }
        guard let main = axRead(app,kAXMainWindowAttribute),CFEqual(main,window),
              listed.contains(where:{ CFEqual($0,window) }),
              listed.allSatisfy({ other in
                  if CFEqual(other,window) { return true }
                  guard let role = axRead(other,kAXSubroleAttribute) as? String else { return false }
                  return role != kAXStandardWindowSubrole || axRead(other,kAXMinimizedAttribute) as? Bool == true
              }) else { return false }
        var resizable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window,kAXSizeAttribute as CFString,&resizable) == .success,resizable.boolValue,
              let zoom = axRead(window,kAXZoomButtonAttribute),CFGetTypeID(zoom) == AXUIElementGetTypeID() else { return false }
        return axRead(zoom as! AXUIElement,kAXEnabledAttribute) as? Bool == true
    }
    private func rejectChangedSize(_ size: CGSize,for id: UUID) -> WindowInterruption {
        if let saved = anchors[id.uuidString]?.lastHiddenSize,skippedSizes[id] != size {
            skippedSizes[id] = size
            output("window_size_skipped",["binding":id.uuidString,"width":size.width,"height":size.height,
                "last_hidden_width":saved.width,"last_hidden_height":saved.height])
        }
        return .sizeMismatch
    }
    private func checkLiveSize(_ target: ManagedWindow,expected: CGSize) throws {
        guard alive(target.recovery),axWindowNumber(target.element) == target.number,let frame = axFrame(target.element) else {
            throw PeekError.message(L("目标窗口状态无法确认，未执行收放。"))
        }
        // The destination and journal were calculated for this operation's geometry.
        if frame.size != expected { throw WindowInterruption.userInteraction }
    }
    private func remember(_ snapshot: HoverWindow,completedHide: Bool = false) {
        let key = snapshot.id.uuidString
        // Only live snapshots of the selected window can update the anchor.
        guard !snapshot.recallPending,!snapshot.manuallyMinimized,let target = windows[snapshot.id],let identity = target.recovery.identity,
              snapshot.identity == identity,!target.inheritsHiddenState else { return }
        let previousSize = anchors[key]?.lastHiddenSize
        let visibleResize = !snapshot.hidden && previousSize != nil && previousSize != snapshot.frame.size
        guard target.hasManagedState || visibleResize else { return }
        if !snapshot.hidden,interactionProvider() { return }
        if visibleResize {
            target.hasManagedState = true
            output("window_size_updated",["binding":key,"pid":identity.pid,"window":identity.number,
                "width":snapshot.frame.width,"height":snapshot.frame.height])
        }
        let size = completedHide || visibleResize ? snapshot.frame.size:previousSize
        let anchor = RecallAnchor(screen:snapshot.screen,frame:snapshot.frame,hidden:snapshot.hidden,identity:identity,
            confirmedForHide:true,lastHiddenSize:size)
        guard anchor != anchors[key] else { return }
        anchors[key] = anchor
        if let data = try? JSONEncoder().encode(anchors) { anchorDefaults.set(data,forKey:"RecallAnchors.v1") }
    }
    private func knownWindowNumber(_ id: UUID,pid: pid_t,processStart: ProcessStart?) -> CGWindowID? {
        guard let anchor = anchors[id.uuidString],anchor.confirmedForHide == true,
              let identity = anchor.identity,identity.pid == pid,identity.processStart == processStart else { return nil }
        return identity.number
    }
    private func hasNoStandardWindows(_ app: NSRunningApplication,for id: UUID) -> Bool {
        guard !app.isHidden else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element,0.25)
        guard let list = axRead(element,kAXWindowsAttribute) as? [AXUIElement] else { return false }
        let known = knownWindowNumber(id,pid:app.processIdentifier,processStart:ProcessStart.read(app.processIdentifier))
        return list.allSatisfy { window in
            // AppKit can expose the same standard window as AXDialog while minimized.
            if let known,axWindowNumber(window) == known,axRead(window,kAXMinimizedAttribute) as? Bool == true { return false }
            guard let role = axRead(window,kAXSubroleAttribute) as? String else { return false }
            return role != kAXStandardWindowSubrole
        }
    }
    private func openForRecall(_ binding: AppBinding,source: String,token: UInt,settings: HoverSettings,trace: String) throws {
        try checkForegroundWait()
        try DispatchQueue.main.sync {
            guard !self.quitting,self.latestForegroundIntent == binding.id,self.animationSettings == settings,
                  self.requestEpoch[binding.id,default:0] == token,self.allowsRequest(binding,source:source) else {
                throw WindowInterruption.superseded
            }
            guard settings.appLaunchTrigger.allows(source) || binding.runningApplication != nil else {
                throw WindowInterruption.superseded
            }
            guard let url = binding.resolvedURL else { throw PeekError.message(L("找不到目标应用，请检查是否已安装。")) }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true; config.createsNewApplicationInstance = false; config.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at:url,configuration:config) { _,error in
                output(error == nil ? "recall_open_accepted":"recall_open_failed",["request":trace,"binding":binding.id.uuidString,"domain":(error as NSError?)?.domain ?? "","code":(error as NSError?)?.code ?? 0])
            }
        }
    }
    private func visibleReplacement(for old: WindowRecovery,confirmFocused: Bool) -> (AXUIElement,CGWindowID,CGRect)? {
        guard let oldNumber = old.windowNumber,alive(old),!interactionProvider() else { return nil }
        let epoch = spaceEpoch()
        let application = AXUIElementCreateApplication(old.pid)
        AXUIElementSetMessagingTimeout(application,0.25)
        var replacement: (AXUIElement,CGWindowID,CGRect)?
        for sample in 0..<3 {
            guard alive(old),spaceEpoch() == epoch,!interactionProvider(),
                  NSRunningApplication(processIdentifier:old.pid)?.isHidden == false,
                  let listed = axRead(application,kAXWindowsAttribute) as? [AXUIElement],
                  listed.allSatisfy({ element in
                      guard let number = axWindowNumber(element) else { return false }
                      return number != oldNumber
                  }) else { return nil }
            var candidates: [AXUIElement] = []
            for key in [kAXFocusedWindowAttribute,kAXMainWindowAttribute] {
                var value: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(application,key as CFString,&value)
                if result == .noValue || result == .attributeUnsupported { continue }
                guard result == .success,let value,CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                let element = value as! AXUIElement
                guard let number = axWindowNumber(element),number != oldNumber else { return nil }
                candidates.append(element)
            }
            // A still-published old window is not a confirmed replacement.
            // Most passes already found the original in AX. Only inspect the screen
            // when there is an actual replacement candidate to verify.
            guard !candidates.isEmpty,let point = CGEvent(source:nil)?.location,!SystemInterface.isHotCorner(point),
                  let visible = ApplicationHoverArea.visibleWindows(),!SystemInterface.isPresented(in:visible),
                  !visible.contains(where:{ ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == oldNumber }) else { return nil }
            let verified = candidates.compactMap { element -> (AXUIElement,CGWindowID,CGRect)? in
                AXUIElementSetMessagingTimeout(element,0.25)
                var pid: pid_t = 0
                guard AXUIElementGetPid(element,&pid) == .success,pid == old.pid,
                      axRead(element,kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                      axRead(element,kAXMinimizedAttribute) as? Bool == false,
                      axRead(element,"AXFullScreen") as? Bool != true,
                      let number = axWindowNumber(element),let frame = axFrame(element),
                      matchesHiddenSize(frame.size,for:old.bindingID) || canAdoptResizedWindow(element,among:listed,pid:old.pid,confirmFocused:confirmFocused),
                      WindowSpaces.membership(number) == .current,
                      let info = visible.first(where:{ ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number &&
                          ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == old.pid }),
                      let bounds = info[kCGWindowBounds as String] as? [String:Any],
                      let actual = CGRect(dictionaryRepresentation:bounds as CFDictionary),
                      near(frame.origin,actual.origin),sameSize(frame.size,actual.size) else { return nil }
                return (element,number,frame)
            }.first
            guard let verified else { return nil }
            if let previous = replacement {
                guard previous.1 == verified.1,near(previous.2.origin,verified.2.origin),sameSize(previous.2.size,verified.2.size) else { return nil }
            }
            replacement = verified
            if sample < 2 { Thread.sleep(forTimeInterval:0.025) }
        }
        guard alive(old),spaceEpoch() == epoch,
              !interactionProvider(),!SystemInterface.pausesAutomaticControl else { return nil }
        return replacement
    }
    @discardableResult
    private func adoptVisibleApplicationWindow(_ target: ManagedWindow,confirmFocused: Bool = false) throws -> Bool {
        let old = target.recovery
        guard old.hideStrategy == .appHide,old.applicationHidden == true,old.windowNumber == target.number,
              let (element,number,frame) = visibleReplacement(for:old,confirmFocused:confirmFocused),
              !interactionProvider(),!SystemInterface.pausesAutomaticControl else { return false }
        let saved = records.removeValue(forKey:old.bindingID)
        do { try persist() } catch { records[old.bindingID] = saved; throw error }
        target.element = element; target.number = number
        target.recovery = WindowRecovery(bindingID:old.bindingID,pid:old.pid,launch:old.launch,bundle:old.bundle,
            original:frame,
            processStart:old.processStart,windowNumber:number)
        target.hidden = false; target.hasShown = true; target.generation += 1
        target.inheritsHiddenState = false; target.needsSavedLayout = false; target.hasManagedState = false
        target.recalledWith = nil; target.tuckedOrigin = nil; target.revealWidth = 0
        output("application_window_replaced",["binding":old.bindingID.uuidString,"pid":old.pid,
            "previous_window":old.windowNumber ?? 0,"window":number,"reason":"visible_application_replaced_hidden_target"])
        return true
    }
    // Reattach ownership, not visibility. This is read-only with respect to the
    // application: hidden AXWindows need not be published until explicit recall.
    private func reattachApplicationRecovery(_ binding: AppBinding,confirmFocused: Bool = false) throws -> ManagedWindow? {
        guard windows[binding.id] == nil,let saved = records[binding.id],saved.bundle == binding.bundleID,
              saved.hideStrategy == .appHide,saved.applicationHidden == true,
              alive(saved),let number = saved.windowNumber else { return nil }
        let target = ManagedWindow(recoveredElement(saved) ?? AXUIElementCreateApplication(saved.pid),saved,number)
        target.hasManagedState = isConfirmed(saved)
        target.hidden = true; windows[binding.id] = target
        try adoptVisibleApplicationWindow(target,confirmFocused:confirmFocused)
        output("recovery_reattached",["binding":binding.id.uuidString,"pid":saved.pid,"window":number,"strategy":"appHide"])
        return target
    }
    // Re-anchor only a confirmed system migration. Never move or focus a window
    // here. Commit the new recovery position before publishing its trigger.
    private func adoptRelocatedEdge(_ target: ManagedWindow,actual: CGRect,screens: [CGRect],edge: WindowEdge? = nil) throws {
        let old = target.recovery
        var pid: pid_t = 0
        guard target.hidden,old.hideStrategy == .edgeMove,let identity = old.identity,identity.number == target.number,
              records[old.journalID] == old,let owned = old.ownedFrame,let from = old.ownedScreen,
              old.original.size == owned.size,old.original.intersects(from),
              let move = RecoveryGeometry.relocatedEdge(owned:owned,from:from,actual:actual,screens:screens),
              edge == nil || edge == move.edge,!interactionProvider(),alive(old),
              AXUIElementGetPid(target.element,&pid) == .success,pid == identity.pid,
              axWindowNumber(target.element) == identity.number,
              (axRead(target.element,kAXMinimizedAttribute) as? Bool) == false,
              (axRead(target.element,"AXFullScreen") as? Bool) != true,
              WindowSpaces.membership(identity.number) == .current,
              serverFrame(identity.number,visibleOwner:pid) == actual,axFrame(target.element) == actual,
              let visible = DispatchQueue.main.sync(execute:{ () -> CGRect? in
                  let current = displaySnapshot()
                  guard current.map({ $0.0 }) == screens else { return nil }
                  return current.first(where:{ $0.0 == move.screen })?.1
              }) else { throw PeekError.message(L("原显示器已断开，请恢复窗口后重新绑定。")) }
        var updated = old
        updated.original = CGRect(origin:move.edge.shown(actual,visible:visible),size:actual.size)
        updated.ownedScreen = move.screen; updated.ownedFrame = actual
        records[old.journalID] = updated
        do { try persist() } catch { records[old.journalID] = old; throw error }
        target.recovery = updated; target.tuckedOrigin = actual.origin
        // Migration preserves the same strip, including any title-bar clamp.
        // Keep the original trigger width rather than adopting that clamp.
        target.generation += 1
        output("window_edge_relocated",["binding":old.bindingID.uuidString,"window":identity.number,
            "edge":move.edge.rawValue,"x":actual.minX,"y":actual.minY,"visible_strip":move.strip])
    }
    private func reconcileEdgeLayout(_ target: ManagedWindow,actual: CGRect,screens: [CGRect],edge: WindowEdge) throws {
        guard target.hidden,target.recovery.applicationHidden != true,target.recovery.hideStrategy != .minimize else { return }
        let lost = target.recovery.lostEdgeDisplay(screens)
        guard lost || target.tuckedOrigin.map({ near(actual.origin,$0) }) != true else { return }
        if screens.contains(where:{ $0.intersection(actual).recoveryArea > actual.recoveryArea*0.5 }) {
            target.hidden = false; target.hasShown = true
        } else if lost {
            try adoptRelocatedEdge(target,actual:actual,screens:screens,edge:edge)
        }
    }
    // A recovery journal is also a retry entry. Unknown visibility is not
    // hidden state and must not overwrite the last confirmed anchor. Only an
    // explicit Hover/hotkey request may perform the pending recovery writes.
    private func pendingRecoverySnapshot(_ binding: AppBinding,screens: [CGRect],allowOtherSpaces: Bool) -> HoverWindow? {
        guard var record = records[binding.id],record.bundle == binding.bundleID,
              alive(record),let number = record.windowNumber else { return nil }
        if record.lostEdgeDisplay(screens) {
            guard windows[binding.id] == nil,let element = recoveredElement(record),let actual = axFrame(element) else { return nil }
            let pending = ManagedWindow(element,record,number); pending.hidden = true
            do { try adoptRelocatedEdge(pending,actual:actual,screens:screens,edge:binding.selectedEdge) } catch { return nil }
            record = pending.recovery
        }
        let membership = record.hideStrategy == .appHide ? applicationMembership(record):WindowSpaces.membership(number)
        guard membership == .current || (allowOtherSpaces && membership == .other),
              let screen = screens.max(by: { a,b in
                  let aa = a.intersection(record.original),bb = b.intersection(record.original)
                  return (aa.isNull ? 0:aa.width*aa.height) < (bb.isNull ? 0:bb.width*bb.height)
              }),screen.intersects(record.original) else { return nil }
        return HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen,frame:record.original,hidden:false,
            identity:record.identity,onCurrentSpace:membership == .current,recallPending:true)
    }
    // Both discovery and explicit requests reconcile the old target before
    // branching on the remaining journal. Never repeat that AX pass here.
    private func selectAfterReconciliation(_ binding: AppBinding,allowOtherSpaces: Bool = false,confirmFocused: Bool = false) throws -> ManagedWindow {
        var replaced: ManagedWindow?
        if let existing = windows[binding.id] {
            if axWindowNumber(existing.element) != existing.number || axFrame(existing.element) == nil,
               let refreshed = recoveredElement(existing.recovery) { existing.element = refreshed }
            if existing.recovery.hideStrategy == .appHide,alive(existing.recovery) { return existing }
            if alive(existing.recovery),axWindowNumber(existing.element) == existing.number,let frame = axFrame(existing.element) {
                if existing.needsSavedLayout,anchors[binding.id.uuidString]?.frame.size != frame.size {
                    existing.needsSavedLayout = false; existing.inheritsHiddenState = false
                }
                return existing
            }
            // A journal owns a particular hidden window. A visible application
            // binding does not: startup/login windows can disappear while their
            // WindowServer IDs remain listed. Do not wait for ID destruction.
            guard records[binding.id] == nil,existing.recovery.hideStrategy == nil,
                  alive(existing.recovery),
                  NSRunningApplication(processIdentifier:existing.recovery.pid)?.isHidden == false else {
                throw PeekError.message(L("原目标窗口已失效或暂时无法读取；请恢复后重新绑定，不会替换成其他窗口。"))
            }
            replaced = existing // Keep it until a verified replacement is ready.
        }
        // Retry any saved crash recovery before selecting a fresh window.
        if let saved = records[binding.id],alive(saved),saved.windowNumber == nil {
            throw PeekError.message(L("旧恢复记录缺少窗口 ID。请手动恢复窗口，退出并重开目标应用后重试；不会按标题猜测窗口。"))
        }
        if let target = try reattachApplicationRecovery(binding,confirmFocused:confirmFocused) { return target }
        guard records[binding.id] == nil || restoreRecord(binding.id,allowSpaceSwitch:allowOtherSpaces) else {
            throw PeekError.failure("recovery_incomplete",L("窗口尚未恢复，请打开目标应用后再按快捷键重试。"))
        }
        guard let app = binding.runningApplication,let launch = app.launchDate else {
            throw PeekError.message(L("请先打开 {0} 的目标窗口，再按快捷键。",binding.name))
        }
        guard !app.isHidden else { throw PeekError.message(L("请先从 Dock 显示 {0}，再绑定窗口。",binding.name)) }
        let application = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(application,0.35)
        let listed = axRead(application,kAXWindowsAttribute) as? [AXUIElement] ?? []
        var candidates = listed
        for key in [kAXFocusedWindowAttribute,kAXMainWindowAttribute] {
            if let value = axRead(application,key),CFGetTypeID(value) == AXUIElementGetTypeID(),
               !candidates.contains(where:{CFEqual($0,value)}) { candidates.append(value as! AXUIElement) }
        }
        let anchor = anchors[binding.id.uuidString]
        let processStart = ProcessStart.read(app.processIdentifier)
        let knownNumber = knownWindowNumber(binding.id,pid:app.processIdentifier,processStart:processStart)
        var resized: [AXUIElement] = []
        var mismatchedSize: CGSize?
        let standard = candidates.filter { element in
            var pid: pid_t = 0
            guard AXUIElementGetPid(element,&pid) == .success,pid == app.processIdentifier else { return false }
            if axRead(element,kAXSubroleAttribute) as? String == kAXStandardWindowSubrole { return true }
            return knownNumber != nil && axWindowNumber(element) == knownNumber &&
                axRead(element,kAXMinimizedAttribute) as? Bool == true
        }
        var all = standard.filter { element in
            guard let minimized = axRead(element,kAXMinimizedAttribute) as? Bool,let frame = axFrame(element) else { return false }
            if let knownNumber,axWindowNumber(element) == knownNumber { return true }
            // A minimized window has no focused/main status. Never pick one by list order.
            if minimized { return standard.count == 1 && matchesHiddenSize(frame.size,for:binding.id) }
            guard matchesHiddenSize(frame.size,for:binding.id) else {
                resized.append(element); mismatchedSize = frame.size; return false
            }
            return true
        }
        if all.isEmpty {
            all = resized.filter { canAdoptResizedWindow($0,among:listed,pid:app.processIdentifier,confirmFocused:confirmFocused) }
        }
        if all.isEmpty,let mismatchedSize { throw rejectChangedSize(mismatchedSize,for:binding.id) }
        if let replaced {
            guard replaced.recovery.pid == app.processIdentifier,alive(replaced.recovery) else {
                throw PeekError.message(L("应用身份暂时无法确认，已保留恢复记录，请稍后重试。"))
            }
        }
        let selected: AXUIElement
        if let title = binding.windowTitle {
            let matches = all.filter { axRead($0,kAXTitleAttribute) as? String == title }
            guard matches.count == 1 else { throw PeekError.message(L("找不到唯一匹配的窗口，请重新选择窗口。")) }
            selected = matches[0]
        } else if let knownNumber,let exact = all.first(where:{ axWindowNumber($0) == knownNumber }) {
            selected = exact
        } else if let focused = axRead(application,kAXFocusedWindowAttribute),CFGetTypeID(focused) == AXUIElementGetTypeID(),all.contains(where:{CFEqual($0,focused)}) {
            selected = focused as! AXUIElement
        } else if let main = axRead(application,kAXMainWindowAttribute),CFGetTypeID(main) == AXUIElementGetTypeID(),all.contains(where:{CFEqual($0,main)}) {
            selected = main as! AXUIElement
        } else if replaced == nil,let first = all.first { selected = first }
        else { throw PeekError.message(L("这个应用尚无可管理的普通窗口。")) }
        AXUIElementSetMessagingTimeout(selected,0.25)
        var observedFrame = axFrame(selected)
        func selectableNumber() -> CGWindowID? {
            guard let number = axWindowNumber(selected) else { return nil }
            if axRead(selected,kAXMinimizedAttribute) as? Bool == true {
                let membership = WindowSpaces.membership(number)
                return membership == .current || (allowOtherSpaces && membership == .other) ? number:nil
            }
            let visible = onScreenWindows().contains(where:{
                ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number && ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier
            })
            guard visible || (allowOtherSpaces && WindowSpaces.membership(number) == .other) else { return nil }
            return number
        }
        var observedNumber = selectableNumber()
        // AX and WindowServer snapshots can settle on different run-loop turns.
        for _ in 0..<8 where observedNumber == nil {
            Thread.sleep(forTimeInterval:0.04)
            observedFrame = axFrame(selected)
            observedNumber = selectableNumber()
        }
        guard let frame = observedFrame,let number = observedNumber else {
            throw PeekError.message(L("无法确认当前桌面的目标窗口；未移动或切换桌面。"))
        }
        if number != knownNumber,!matchesHiddenSize(frame.size,for:binding.id) {
            let current = axRead(application,kAXWindowsAttribute) as? [AXUIElement] ?? []
            guard canAdoptResizedWindow(selected,among:current,pid:app.processIdentifier,confirmFocused:confirmFocused) else {
                throw rejectChangedSize(frame.size,for:binding.id)
            }
            output("window_size_adopted",["binding":binding.id.uuidString,"window":number,"width":frame.width,
                "height":frame.height,"source":confirmFocused ? "hotkey":"discovery"])
        }
        skippedSizes.removeValue(forKey:binding.id)
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(selected,kAXPositionAttribute as CFString,&writable) == .success,writable.boolValue else { throw PeekError.message(L("这个窗口不支持位置控制。")) }
        let record = WindowRecovery(bindingID:binding.id,pid:app.processIdentifier,launch:launch.timeIntervalSince1970,bundle:binding.bundleID,original:frame,processStart:processStart,windowNumber:number)
        let managed = ManagedWindow(selected,record,number)
        managed.hasManagedState = isConfirmed(record)
        if let replaced {
            replaced.generation += 1
            managed.hasShown = replaced.hasShown
            // This is not an app restart: never replay the startup/login
            // window's geometry or a completed hide on the new main window.
            managed.needsSavedLayout = false
        } else {
            let inherit = skipInheritanceOnce.remove(binding.id) == nil && managed.hasManagedState &&
                frame.size == anchor?.frame.size && axRead(selected,kAXMinimizedAttribute) as? Bool == false
            managed.inheritsHiddenState = inherit && anchor?.hidden == true
            managed.needsSavedLayout = inherit
        }
        output("window_target_selected",["binding":binding.id.uuidString,"pid":record.pid,"window":number,
            "previous_window":replaced?.number ?? anchor?.identity?.number ?? 0,"replaced_unowned":replaced != nil,
            "replay_hidden":managed.inheritsHiddenState])
        windows[binding.id] = managed
        return managed
    }
    private func isConfirmed(_ record: WindowRecovery) -> Bool {
        guard let identity = record.identity,let saved = anchors[record.bindingID.uuidString] else { return false }
        return saved.confirmedForHide == true && saved.identity == identity
    }
    private func serverOwns(_ record: WindowRecovery) -> Bool {
        guard alive(record),let number = record.windowNumber,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow,number) as? [[String:Any]] else { return false }
        return list.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number &&
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == record.pid }
    }
    private func applicationMembership(_ record: WindowRecovery) -> WindowSpaceMembership {
        guard let number = record.windowNumber else { return .unknown }
        let direct = WindowSpaces.membership(number)
        // App hide removes windows from public WindowServer listings. Retain
        // their last confirmed Space assignment before hiding, not visibility.
        if direct == .unknown,record.hideStrategy == .appHide,
           let assigned = record.hiddenSpaceIDs ?? record.shadeSpaceIDs,let active = WindowSpaces.activeSpaceIDs() {
            return WindowSpaces.classify(assigned:Set(assigned),active:active)
        }
        return direct
    }
    private func unhideOwnedApplication(_ target: ManagedWindow,activate: Bool = false) throws {
        guard target.recovery.hideStrategy == .appHide,target.recovery.applicationHidden == true,
              alive(target.recovery) else {
            throw PeekError.message(L("无法确认原窗口的隐藏记录，已保留恢复信息。"))
        }
        let app = try application(target.recovery)
        if try adoptVisibleApplicationWindow(target) { return }
        // An external recall may already have completed. Do not queue another
        // reopen event that could arrive after the user's next hide request.
        if !app.isHidden,alive(target.recovery),
           onScreenWindows().contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}) {
            if axWindowNumber(target.element) == target.number,axFrame(target.element) != nil { return }
            if let element = recoveredElement(target.recovery) { target.element = element; return }
        }
        let began = ProcessInfo.processInfo.systemUptime
        let preferred: ApplicationRecallMethod = activate ? recallMemory.preferred(for:target.recovery.bundle):.unhide
        var method = preferred
        var triedAlternative = false
        func issue(_ method: ApplicationRecallMethod) {
            output("application_recall_method",["bundle":target.recovery.bundle,"method":method.rawValue,
                "fallback":triedAlternative,"requested_after_ms":(ProcessInfo.processInfo.systemUptime-began)*1000])
            switch method {
            case .unhide:
                DispatchQueue.main.sync {
                    _ = app.unhide()
                    if activate { _ = app.activate(options:[]) }
                }
                let appAX = AXUIElementCreateApplication(target.recovery.pid)
                AXUIElementSetMessagingTimeout(appAX,0.35)
                _ = AXUIElementSetAttributeValue(appAX,kAXHiddenAttribute as CFString,kCFBooleanFalse)
                if activate {
                    let result = AXUIElementSetAttributeValue(appAX,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
                    output("application_recall_requested",["pid":target.recovery.pid,"AX_frontmost":result.rawValue])
                }
            case .reopen:
                guard let url = app.bundleURL else { return }
                let pid = target.recovery.pid
                let start = ProcessStart.read(pid)
                DispatchQueue.main.sync {
                    guard let start,ProcessStart.read(pid) == start else { return }
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    configuration.createsNewApplicationInstance = false
                    configuration.addsToRecentItems = false
                    NSWorkspace.shared.openApplication(at:url,configuration:configuration) { reopened,error in
                        output("application_reopen_requested",["pid":pid,"same_process":reopened?.processIdentifier == pid,"accepted":error == nil])
                    }
                }
            }
        }
        if activate { try checkForegroundWait() }
        issue(method)
        repeat {
            if activate { try checkForegroundWait() }
            if try adoptVisibleApplicationWindow(target) { return }
            if !app.isHidden,alive(target.recovery),
               onScreenWindows().contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}) {
                var ready = axWindowNumber(target.element) == target.number && axFrame(target.element) != nil
                if !ready,let element = recoveredElement(target.recovery) { target.element = element; ready = true }
                if ready {
                    if activate { target.recalledWith = method }
                    output("application_recalled",["bundle":target.recovery.bundle,"method":method.rawValue,
                        "fallback":triedAlternative,"elapsed_ms":(ProcessInfo.processInfo.systemUptime-began)*1000])
                    return
                }
            }
            // A learned method runs immediately. Only an unsuccessful first
            // method incurs the compatibility wait before trying its alternative.
            if activate,!triedAlternative,ProcessInfo.processInfo.systemUptime-began >= 0.4,alive(target.recovery) {
                triedAlternative = true; method = preferred.alternative; issue(method)
            }
            Thread.sleep(forTimeInterval:0.025)
        } while ProcessInfo.processInfo.systemUptime-began < 3.5
        throw PeekError.failure("unhide_timeout",L("应用尚未恢复可见，已保留恢复记录。"))
    }
    private func setApplicationVisibility(_ target: ManagedWindow,binding: AppBinding,show: Bool?,
                                          settings: HoverSettings,screens: [CGRect],epoch: Int,source: String) throws -> HoverWindow {
        let began = ProcessInfo.processInfo.systemUptime
        var automaticHideDeferred = false
        target.recalledWith = nil
        let app = try application(target.recovery)
        let owned = target.recovery.hideStrategy == .appHide && target.recovery.applicationHidden == true
        guard !app.isHidden || owned else {
            throw PeekError.message(L("应用由你隐藏；请先从 Dock 显示应用。"))
        }
        let canHide = show == nil && isFocused(target)
        let hide = show.map { !$0 } ?? (!target.hidden && !app.isHidden && canHide)
        // Repeated hide requests must not unhide the app just to inspect AX.
        if hide,app.isHidden,let snapshot = applicationSnapshot(target,binding:binding,screens:screens,allowOtherSpaces:settings.allowSpaceSwitch) {
            return snapshot
        }
        let membership = applicationMembership(target.recovery)
        guard membership == .current || (!hide && settings.allowSpaceSwitch && membership == .other) else {
            throw PeekError.message(L("目标窗口不在当前桌面或归属未知；请手动切换，或开启“允许切换桌面”。"))
        }
        try respectUserInteraction()
        if hide {
            guard settings.topEnabled else { throw PeekError.message(L("顶部收放已关闭。请在“通用”开启，或选择底部、左侧、右侧。")) }
            guard axWindowNumber(target.element) == target.number,
                  (axRead(target.element,"AXFullScreen") as? Bool) != true,
                  (axRead(target.element,kAXMinimizedAttribute) as? Bool) == false,
                  let frame = axFrame(target.element),serverOwns(target.recovery),
                  onScreenWindows().contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}) else {
                throw PeekError.message(L("目标窗口状态无法确认，未执行收放。"))
            }
            let old = target.recovery
            let previousRecord = records[binding.id]
            target.recovery = WindowRecovery(bindingID:old.bindingID,pid:old.pid,launch:old.launch,bundle:old.bundle,
                original:frame,processStart:old.processStart ?? ProcessStart.read(old.pid),applicationHidden:true,
                hiddenSpaceIDs:WindowSpaces.assignedSpaceIDs(target.number).map { Array($0) },
                windowNumber:target.number,hideStrategy:.appHide)
            records[binding.id] = target.recovery
            do { try persist() } catch { target.recovery = old; records[binding.id] = previousRecord; throw error }
            do {
                try respectUserInteraction()
                try checkLiveSize(target,expected:frame.size)
                guard spaceEpoch() == epoch,!app.isHidden else { throw PeekError.message(L("应用或桌面状态改变，已停止收起。")) }
            } catch {
                // The hide was not issued. Never claim a hide performed by the user.
                target.recovery = old; records[binding.id] = previousRecord; try persist(); throw error
            }
            // Recheck at the actual mutation, not only at the Hover sample:
            // the pointer or a newly opened viewer may have changed meanwhile.
            let accepted: Bool? = DispatchQueue.main.sync {
                if source == "hover" {
                    guard let pointer = self.pointerProvider() else { return nil }
                    if screens.contains(where: { screen in
                        let window = HoverWindow(id:binding.id,edge:.top,screen:screen,frame:frame,hidden:false)
                        return screen.intersects(frame) && (window.containsOpenArea(pointer) || window.containsTrigger(pointer))
                    }) { return nil }
                    guard ApplicationHoverArea.contains(pointer,pid:target.recovery.pid,
                        windows:ApplicationHoverArea.visibleWindows()) == false else { return nil }
                }
                return app.hide()
            }
            if let accepted {
                output("application_hide_requested",["accepted":accepted,"binding":binding.id.uuidString])
                let deadline = ProcessInfo.processInfo.systemUptime+1.5
                repeat {
                    guard alive(target.recovery) else { throw PeekError.message(L("应用身份暂时无法确认，已保留恢复记录，请稍后重试。")) }
                    if app.isHidden,let visible = ApplicationHoverArea.visibleWindows(),!visible.contains(where:{($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == target.recovery.pid && ($0[kCGWindowLayer as String] as? Int) == 0}) { break }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw PeekError.message(L("应用隐藏尚未确认，已尝试恢复。")) }
                    Thread.sleep(forTimeInterval:0.025)
                } while true
                target.hidden = true; target.hasShown = false
            } else {
                target.recovery = old; records[binding.id] = previousRecord; try persist()
                target.hidden = false; target.hasShown = true; automaticHideDeferred = true
                output("application_hide_deferred",["binding":binding.id.uuidString,"reason":"pointer_in_application_or_unknown"])
            }
        } else {
            if owned { try unhideOwnedApplication(target,activate:true) }
            guard axWindowNumber(target.element) == target.number,
                  (axRead(target.element,"AXFullScreen") as? Bool) != true,
                  (axRead(target.element,kAXMinimizedAttribute) as? Bool) == false else {
                throw PeekError.message(L("目标窗口状态无法确认，未执行收放。"))
            }
            try focus(target,allowSpaceSwitch:settings.allowSpaceSwitch)
            let deadline = ProcessInfo.processInfo.systemUptime+2.5
            repeat {
                try checkForegroundWait()
                let focused = axRead(AXUIElementCreateApplication(target.recovery.pid),kAXFocusedWindowAttribute)
                if !app.isHidden,WindowSpaces.membership(target.number) == .current,
                   let focused,CFGetTypeID(focused) == AXUIElementGetTypeID(),axWindowNumber(focused as! AXUIElement) == target.number,
                   onScreenWindows().contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}),
                   let actual = axFrame(target.element) {
                    target.recovery.original = actual; break
                }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw PeekError.message(L("同一窗口的位置或焦点尚未恢复，未记作召回成功。")) }
                Thread.sleep(forTimeInterval:0.025)
            } while true
            target.hidden = false; target.hasShown = true
            if let method = target.recalledWith { recallMemory.remember(method,for:target.recovery.bundle) }
        }
        let frame = target.recovery.original
        guard let screen = screens.max(by:{ a,b in
            let aa = a.intersection(frame),bb = b.intersection(frame)
            return (aa.isNull ? 0:aa.width*aa.height) < (bb.isNull ? 0:bb.width*bb.height)
        }),screen.intersects(frame) else { throw PeekError.message(L("原显示器已断开，请恢复窗口后重新绑定。")) }
        output("window_toggle",["success":true,"bundle":binding.bundleID,"hidden":target.hidden,"backend":"appHide","animation_mode":"systemHide","source":source,"duration_ms":(ProcessInfo.processInfo.systemUptime-began)*1000])
        return HoverWindow(id:binding.id,edge:.top,screen:screen,frame:frame,hidden:target.hidden,manualHide:target.hidden && source == "hotkey",
            identity:target.recovery.identity,onCurrentSpace:applicationMembership(target.recovery) == .current,automaticHideDeferred:automaticHideDeferred)
    }
    private func waitRestoredFrame(_ target: ManagedWindow,_ frame: CGRect) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime+1.2
        var stable = 0
        repeat {
            guard alive(target.recovery),axWindowNumber(target.element) == target.number else { return false }
            let matches = axFrame(target.element).map { near($0.origin,frame.origin) && sameSize($0.size,frame.size) } == true &&
                serverFrame(target.number).map { near($0.origin,frame.origin) && sameSize($0.size,frame.size) } == true
            stable = matches ? stable+1:0
            if stable >= 3 { return true }
            Thread.sleep(forTimeInterval:0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }
    private func restoreLegacyOrHiddenApplication(_ target: ManagedWindow) -> Bool {
        guard alive(target.recovery) else { return processIdentity(target.recovery) == .gone }
        if target.recovery.hideStrategy == .appHide {
            if (try? adoptVisibleApplicationWindow(target)) == true { return true }
            guard applicationMembership(target.recovery) == .current else { output("recovery_deferred",["binding":target.recovery.bindingID.uuidString,"reason":"app_not_on_confirmed_current_space"]); return false }
            do { try unhideOwnedApplication(target) } catch { output("recovery_deferred",["binding":target.recovery.bindingID.uuidString,"reason":"unhide_not_confirmed","message":error.localizedDescription]); return false }
            return true // Hiding did not alter geometry.
        }
        guard serverOwns(target.recovery) else {
            guard let all = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] else { return false }
            return !all.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number } && targetEnded(target.recovery)
        }
        guard WindowSpaces.membership(target.number) == .current else { return false }
        if let refreshed = recoveredElement(target.recovery) { target.element = refreshed }
        guard let actual = axFrame(target.element),axWindowNumber(target.element) == target.number else { return false }
        if near(actual.origin,target.recovery.original.origin) { return true }
        guard let parked = target.recovery.parkedFrame,near(actual.origin,parked.origin),sameSize(actual.size,parked.size) else {
            return false // Unknown ownership: retain the journal instead of undoing user edits.
        }
        guard !interactionProvider(),WindowSpaces.membership(target.number) == .current,axMove(target.element,target.recovery.original.origin) else { return false }
        return waitRestoredFrame(target,CGRect(origin:target.recovery.original.origin,size:actual.size))
    }
    private func applicationSnapshot(_ target: ManagedWindow,binding: AppBinding,screens: [CGRect],allowOtherSpaces: Bool) -> HoverWindow? {
        guard alive(target.recovery),
              target.recovery.hideStrategy == .appHide else { return nil }
        // Refresh must also finish app-hide ownership after login/main-window
        // replacement, otherwise Hover keeps waiting on the old hidden target.
        if (try? adoptVisibleApplicationWindow(target)) == true {
            let frame = target.recovery.original
            guard let screen = screens.first(where:{ $0.intersects(frame) }) else { return nil }
            return HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen,frame:frame,hidden:false,
                identity:target.recovery.identity,onCurrentSpace:true)
        }
        let membership = applicationMembership(target.recovery)
        guard membership == .current || (allowOtherSpaces && membership == .other) else { return nil }
        guard let app = DispatchQueue.main.sync(execute:{ NSRunningApplication(processIdentifier:target.recovery.pid) }) else { return nil }
        let appHidden = app.isHidden
        // External reveal (Dock, Command-Tab, new window) ends ownership; don't
        // hide the application again merely because a sibling became visible.
        let externallyShown = !appHidden
        if externallyShown,serverOwns(target.recovery),let actual = serverFrame(target.number),
           onScreenWindows().contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}) {
            target.hidden = false; target.hasShown = true; target.recovery.original = actual
            target.recovery.hideStrategy = nil; target.recovery.applicationHidden = nil; target.recovery.hiddenSpaceIDs = nil; target.recovery.parkedFrame = nil
            records.removeValue(forKey:binding.id); try? persist()
            guard let screen = screens.first(where:{$0.intersects(actual)}) else { return nil }
            return HoverWindow(id:binding.id,edge:.top,screen:screen,frame:actual,hidden:false,identity:target.recovery.identity,onCurrentSpace:membership == .current)
        }
        guard appHidden else { return nil }
        let frame = target.recovery.original
        guard let screen = screens.max(by:{a,b in
            let aa = a.intersection(frame),bb = b.intersection(frame)
            return (aa.isNull ? 0:aa.width*aa.height) < (bb.isNull ? 0:bb.width*bb.height)
        }),screen.intersects(frame) else { return nil }
        return HoverWindow(id:binding.id,edge:.top,screen:screen,frame:frame,hidden:true,identity:target.recovery.identity,onCurrentSpace:membership == .current)
    }
    private func recallMinimizedWindow(_ target: ManagedWindow,allowSpaceSwitch: Bool) throws {
        try checkForegroundWait()
        guard !(try application(target.recovery)).isHidden,
              axWindowNumber(target.element) == target.number,
              axRead(target.element,"AXFullScreen") as? Bool != true else {
            throw PeekError.message(L("目标窗口状态无法确认，未执行收放。"))
        }
        if WindowSpaces.membership(target.number) == .other,allowSpaceSwitch {
            try activateForSpaceSwitch(target)
            let deadline = ProcessInfo.processInfo.systemUptime + 2.5
            while WindowSpaces.membership(target.number) == .other,ProcessInfo.processInfo.systemUptime < deadline {
                try checkForegroundWait()
                Thread.sleep(forTimeInterval:0.04)
            }
        }
        guard WindowSpaces.membership(target.number) == .current else {
            throw PeekError.message(L("目标窗口不在当前桌面或归属未知；请手动切换，或开启“允许切换桌面”。"))
        }
        try checkForegroundWait()
        try setMinimized(false,target)
        // AXMinimized can clear before the Dock animation puts the window back on screen.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            try checkForegroundWait()
            if alive(target.recovery),axWindowNumber(target.element) == target.number,
               WindowSpaces.membership(target.number) == .current,
               onScreenWindows().contains(where:{ ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number }),
               let frame = axFrame(target.element) {
                target.needsSavedLayout = false
                if target.recovery.hideStrategy == nil {
                    target.hidden = false; target.recovery.original = frame
                }
                return
            }
            Thread.sleep(forTimeInterval:0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw PeekError.message(L("同一窗口的位置或焦点尚未恢复，未记作召回成功。"))
    }
    private func setMinimized(_ minimized: Bool,_ target: ManagedWindow) throws {
        guard alive(target.recovery),axWindowNumber(target.element) == target.number else { throw PeekError.message(L("目标窗口身份已改变，已停止操作。")) }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target.element,kAXMinimizedAttribute as CFString,&writable) == .success,writable.boolValue else {
            throw PeekError.message(L("这个窗口不支持最小化；不会隐藏整个应用。"))
        }
        let result = AXUIElementSetAttributeValue(target.element,kAXMinimizedAttribute as CFString,minimized ? kCFBooleanTrue:kCFBooleanFalse)
        guard result == .success else {
            output("ax_write_failed",["attribute":kAXMinimizedAttribute,"ax_code":result.rawValue])
            throw PeekError.failure("minimize_rejected",L("窗口拒绝最小化状态变更。"))
        }
        let deadline = ProcessInfo.processInfo.systemUptime+2
        repeat {
            var number: CGWindowID = 0
            let identity = axGetWindowNumber(target.element,&number)
            if identity == .invalidUIElement || (identity == .success && number != 0 && number != target.number) {
                throw PeekError.message(L("目标窗口已关闭或身份已改变。"))
            }
            // Dock animation can temporarily make AX identity/state unreadable.
            // Retry reads within the deadline; never substitute another element.
            if identity == .success,number == target.number,(axRead(target.element,kAXMinimizedAttribute) as? Bool) == minimized { return }
            Thread.sleep(forTimeInterval:0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw PeekError.message(L("最小化状态未确认；保留恢复记录，不记作收起成功。"))
    }
    private func sameSize(_ a: CGSize,_ b: CGSize) -> Bool { abs(a.width-b.width)<2 && abs(a.height-b.height)<2 }
    private func activateForSpaceSwitch(_ target: ManagedWindow) throws {
        try checkForegroundWait()
        let app = try application(target.recovery)
        guard WindowSpaces.membership(target.number) == .other else { throw PeekError.message(L("目标窗口已离开当前桌面或归属未知，已停止聚焦。")) }
        _ = AXUIElementSetAttributeValue(target.element,kAXMainAttribute as CFString,kCFBooleanTrue)
        DispatchQueue.main.sync { _ = app.activate(options:[]) }
    }
    private func checkForegroundWait() throws {
        try respectUserInteraction()
        if waitingIntentValid?() == false { throw WindowInterruption.superseded }
    }
    private func isFocused(_ target: ManagedWindow) -> Bool {
        guard foregroundProvider() == target.recovery.pid else { return false }
        let app = AXUIElementCreateApplication(target.recovery.pid); AXUIElementSetMessagingTimeout(app,0.25)
        guard let focused = axRead(app,kAXFocusedWindowAttribute),CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        return axWindowNumber(focused as! AXUIElement) == target.number
    }
    private func focus(_ target: ManagedWindow,allowSpaceSwitch: Bool = false) throws {
        try checkForegroundWait()
        guard alive(target.recovery),axWindowNumber(target.element) == target.number else {
            throw PeekError.message(L("目标窗口身份已改变，已停止操作。"))
        }
        let membership = WindowSpaces.membership(target.number)
        guard membership == .current || (allowSpaceSwitch && membership == .other) else {
            throw PeekError.message(L("目标窗口已离开当前桌面或归属未知，已停止聚焦。"))
        }
        let appAX = AXUIElementCreateApplication(target.recovery.pid)
        _ = AXUIElementSetAttributeValue(target.element,kAXMainAttribute as CFString,kCFBooleanTrue)
        let result = AXUIElementSetAttributeValue(appAX,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
        let app = try application(target.recovery)
        if result != .success { DispatchQueue.main.sync { _ = app.activate(options:[]) } }
        // Stop at the first confirmation. A `for ... where` loop would keep
        // making synchronous AX calls even after focus had been confirmed.
        func waitForFocus(_ ready: () -> Bool) throws -> Bool {
            let deadline = ProcessInfo.processInfo.systemUptime + 0.2
            var delay = 0.004
            while !ready() {
                let remaining = deadline-ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { return false }
                Thread.sleep(forTimeInterval:min(remaining,delay))
                try checkForegroundWait()
                delay = min(0.025,delay*2)
            }
            return true
        }
        guard try waitForFocus({ app.isActive }) else { throw PeekError.message(L("窗口未能取得焦点，请再按快捷键重试。")) }
        let raise = AXUIElementPerformAction(target.element,kAXRaiseAction as CFString)
        guard try waitForFocus({ isFocused(target) }) else {
            output("focus_failed",["reason":"wrong_focused_window","ax_raise":raise.rawValue,"window":target.number]); throw PeekError.message(L("窗口未能取得焦点，请再按快捷键重试。"))
        }
        output("window_focused",["binding":target.recovery.bindingID.uuidString,"pid":target.recovery.pid])
    }
    // Discover without moving/focusing windows. The worker serializes this with
    // animations; polling keeps geometry current after external window changes.
    func refreshHover(_ bindings: [AppBinding]) {
        guard !recoveryReadFailed,!quitting,AXIsProcessTrusted() else { return }
        if !resumeVisits.isEmpty {
            let now = ProcessInfo.processInfo.systemUptime
            resumeVisits = resumeVisits.filter { id,visit in
                animationSettings.enabled && now < visit.deadline && bindings.contains {
                    $0.id == id && $0.allowsHover && ($0.selectedEdge != .top || animationSettings.topEnabled)
                }
            }
        }
        if hoverRefreshPending { queuedRefresh = bindings; return }
        let bindings = bindings.filter { !$0.isPaused && !detachedIDs.contains($0.id) && !busyIDs.contains($0.id) }
        guard !bindings.isEmpty else { return }
        let epochs = requestEpoch
        hoverRefreshPending = true
        let allowSpaceSwitch = animationSettings.allowSpaceSwitch
        let topEnabled = animationSettings.topEnabled
        let allowHoverLaunch = animationSettings.appLaunchTrigger == .hover
        let revision = displayRevision
        let screens = displaySnapshot().map { $0.0 }
        worker.async {
            var snapshots: [HoverWindow] = []
            var missing: [UUID] = []
            var rehide: [(AppBinding,WindowIdentity)] = []
            for binding in bindings {
                guard self.displayRevision == revision else { break }
                do { try self.retireEndedTarget(binding.id) }
                catch { continue } // Preserve ownership if reconciliation couldn't save the journal.
                if self.windows[binding.id] == nil,self.records[binding.id] == nil,
                   let anchor = self.anchors[binding.id.uuidString],screens.contains(anchor.screen) {
                    let running = binding.runningApplication
                    if running == nil && !allowHoverLaunch { missing.append(binding.id); continue }
                    let noWindows: Bool
                    if let running,!running.isHidden {
                        noWindows = self.hasNoStandardWindows(running,for:binding.id)
                    } else { noWindows = running == nil }
                    if noWindows {
                        guard binding.selectedEdge != .top || topEnabled else { missing.append(binding.id); continue }
                        snapshots.append(HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:anchor.screen,frame:anchor.frame,hidden:true))
                        continue
                    }
                }
                // Startup restoration can fail once and leave only a journal.
                // Reconcile on every discovery pass without unhiding/focusing.
                if self.records[binding.id] != nil && self.windows[binding.id] == nil {
                    _ = try? self.reattachApplicationRecovery(binding)
                    if self.windows[binding.id] == nil {
                        if let state = self.pendingRecoverySnapshot(binding,screens:screens,allowOtherSpaces:allowSpaceSwitch) {
                            snapshots.append(state)
                        } else { missing.append(binding.id) }
                        continue
                    }
                }
                if let target = self.windows[binding.id],target.hidden,
                   target.recovery.hideStrategy == .appHide {
                    if let state = self.applicationSnapshot(target,binding:binding,screens:screens,allowOtherSpaces:allowSpaceSwitch)
                        ?? self.pendingRecoverySnapshot(binding,screens:screens,allowOtherSpaces:allowSpaceSwitch) {
                        snapshots.append(state)
                    } else { missing.append(binding.id) }
                    continue
                }
                guard let target = try? self.selectAfterReconciliation(binding,allowOtherSpaces:allowSpaceSwitch),
                      NSRunningApplication(processIdentifier:target.recovery.pid)?.isHidden == false,
                      let actual = axFrame(target.element) else {
                    missing.append(binding.id); continue
                }
                let membership = WindowSpaces.membership(target.number)
                guard let minimized = axRead(target.element,kAXMinimizedAttribute) as? Bool else { missing.append(binding.id); continue }
                if minimized,target.recovery.hideStrategy != .minimize {
                    // Keep the edge reachable without claiming this minimization for quit recovery.
                    target.inheritsHiddenState = false; target.needsSavedLayout = false
                    guard binding.selectedEdge != .top || topEnabled,
                          membership == .current || (allowSpaceSwitch && membership == .other),
                          let identity = target.recovery.identity,axWindowNumber(target.element) == identity.number,
                          let screen = screens.filter({ $0.intersects(actual) }).max(by:{
                              $0.intersection(actual).recoveryArea < $1.intersection(actual).recoveryArea
                          }) else { missing.append(binding.id); continue }
                    snapshots.append(HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen,frame:actual,
                        hidden:false,identity:identity,onCurrentSpace:membership == .current,manuallyMinimized:true))
                    continue
                }
                if target.inheritsHiddenState {
                    if let identity = target.recovery.identity { rehide.append((binding,identity)) }
                    // Do not publish a visible state or start Hover leave
                    // tracking until the inherited state has been applied.
                    continue
                }
                guard membership == .current || (allowSpaceSwitch && membership == .other) else { missing.append(binding.id); continue }
                guard (axRead(target.element,"AXFullScreen") as? Bool) != true else { missing.append(binding.id); continue }
                if target.recovery.hideStrategy == .minimize {
                    target.hidden = minimized; target.hasShown = !minimized
                }
                guard self.displayRevision == revision else { break }
                do { try self.reconcileEdgeLayout(target,actual:actual,screens:screens,edge:binding.selectedEdge) }
                catch { missing.append(binding.id); continue }
                if !target.hidden {
                    target.recovery.hideStrategy = nil; target.recovery.originalMinimized = nil
                    target.recovery.original = actual
                    target.generation += 1 // Invalidate any delayed correction.
                    if self.records.removeValue(forKey:binding.id) != nil { try? self.persist() }
                }
                var frame = target.hidden ? target.recovery.original:actual
                if target.hidden {
                    frame.size = actual.size
                    if binding.selectedEdge == .left || binding.selectedEdge == .right { frame.origin.y = actual.minY }
                    else if binding.selectedEdge == .bottom { frame.origin.x = actual.minX }
                }
                guard let screen = screens.max(by: { a,b in
                    let aa = a.intersection(frame),bb = b.intersection(frame)
                    return (aa.isNull ? 0:aa.width*aa.height) < (bb.isNull ? 0:bb.width*bb.height)
                }),screen.intersects(frame) else { missing.append(binding.id); continue }
                snapshots.append(HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen,frame:frame,hidden:target.hidden,identity:target.recovery.identity,revealWidth:target.revealWidth,onCurrentSpace:membership == .current))
            }
            if self.displayRevision == revision {
                for snapshot in snapshots { self.remember(snapshot) }
            }
            DispatchQueue.main.async {
                self.hoverRefreshPending = false
                if let queued = self.queuedRefresh {
                    self.queuedRefresh = nil
                    self.refreshHover(queued)
                }
                guard !self.quitting,self.displayRevision == revision else { return }
                // A pass started before pause must not consume a later resume.
                func current(_ id: UUID) -> Bool { epochs[id] == self.requestEpoch[id] && !self.detachedIDs.contains(id) }
                for id in missing where current(id) { self.onWindowRemoved?(id) }
                for var snapshot in snapshots where current(snapshot.id) {
                    // A failed AX read or a saved segment is not an observation
                    // of a live window. Retry on the next ordinary refresh.
                    if let identity = snapshot.identity,let visit = self.resumeVisits.removeValue(forKey:snapshot.id) {
                        snapshot.resumed = snapshot.onCurrentSpace && !snapshot.requiresRecall &&
                            ProcessInfo.processInfo.systemUptime < visit.deadline && visit.candidates.contains(identity)
                    }
                    self.onWindowState?(snapshot)
                }
                for (binding,identity) in rehide where current(binding.id) && !self.busyIDs.contains(binding.id) {
                    self.request(binding,show:false,source:"lifecycle",expectedWindow:identity)
                }
            }
        }
    }
    func revealFromStatusItem(_ binding: AppBinding,window: WindowIdentity) {
        request(binding,show:true,source:"status_item",expectedWindow:window)
    }
    func revealFromMenu(_ binding: AppBinding) { request(binding,show:true,source:"menu") }
    func toggle(_ binding: AppBinding) { request(binding,show:nil,source:"hotkey") }
    func setVisible(_ show: Bool,binding: AppBinding,window: WindowIdentity?) { request(binding,show:show,source:"hover",expectedWindow:window) }
    private func request(_ binding: AppBinding,show: Bool?,source: String,expectedWindow: WindowIdentity? = nil) {
        let trace = UUID().uuidString
        func skipped(_ reason: String) { output("request_skipped",["request":trace,"binding":binding.id.uuidString,"reason":reason]) }
        output("window_request",["request":trace,"binding":binding.id.uuidString,"bundle":binding.bundleID,"source":source,"intent":show.map{$0 ? "show":"hide"} ?? "toggle"])
        guard !quitting else { skipped("quitting"); return }
        guard !detachedIDs.contains(binding.id),allowsRequest(binding,source:source) else { skipped("binding_disabled_or_changed"); return }
        let automatic = source != "hotkey" && source != "menu"
        if automatic,SystemInterface.pausesAutomaticControl { skipped("system_interface_or_hot_corner"); return }
        if source == "lifecycle",binding.selectedEdge == .top,!animationSettings.topEnabled { skipped("top_disabled"); return }
        if show != false,!animationSettings.appLaunchTrigger.allows(source),binding.runningApplication == nil {
            skipped("app_launch_disabled"); return
        }
        guard AXIsProcessTrusted() else { skipped("accessibility_permission_missing"); onPermissionNeeded?(); return }
        if !automatic || source == "status_item" || (source == "hover" && show == true) {
            resumeVisits.removeValue(forKey:binding.id)
            latestForegroundIntent = binding.id
        }
        if busyIDs.contains(binding.id) {
            if source == "hotkey" {
                if pendingToggles.contains(binding.id) { pendingToggles.remove(binding.id) }
                else { pendingToggles.insert(binding.id) }
            } else if source == "menu" {
                pendingToggles.remove(binding.id)
                pendingReveals[binding.id] = .menu
            } else if source == "status_item",let expectedWindow {
                // An in-flight hide/reveal must keep its own identity. Retry this
                // click after it finishes only if its original target is still tucked.
                pendingReveals[binding.id] = .statusItem(expectedWindow)
            } else if show == true,pendingReveals[binding.id] == nil { pendingReveals[binding.id] = .hover }
            output("window_request_coalesced",["request":trace,"binding":binding.id.uuidString,"source":source]); return
        }
        guard !recoveryReadFailed else { skipped("journal_unavailable"); onBindingStatus?(binding.id,recoveryWarning,.error); return }
        let intentAtStart = latestForegroundIntent
        let token = requestEpoch[binding.id,default:0]
        let enqueued = ProcessInfo.processInfo.systemUptime
        busyIDs.insert(binding.id)
        let revision = displayRevision
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animation = animationSettings
        func perform(_ deadline: TimeInterval?) {
            Thread.current.threadDictionary["Peek.request"] = trace
            Thread.current.threadDictionary["Peek.axFailures"] = NSMutableSet()
            defer { for key in ["Peek.request","Peek.stage","Peek.axFailures"] { Thread.current.threadDictionary.removeObject(forKey:key) } }
            let screens = DispatchQueue.main.sync { displaySnapshot() }
            if deadline == nil {
                let delay = (ProcessInfo.processInfo.systemUptime-enqueued)*1000
                output("window_queue_delay",["binding":binding.id.uuidString,"wait_ms":Int(delay),"source":source])
            }
            // A request can wait behind discovery or another window's animation.
            func valid() -> Bool {
                DispatchQueue.main.sync {
                    let current = self.animationSettings
                    return !self.quitting && self.displayRevision == revision && !self.detachedIDs.contains(binding.id) && current.allowSpaceSwitch == animation.allowSpaceSwitch &&
                        (binding.selectedEdge != .top || (current.topEnabled == animation.topEnabled && current.topHideMode == animation.topHideMode)) &&
                        self.requestEpoch[binding.id,default:0] == token && self.allowsRequest(binding,source:source)
                }
            }
            func intentValid() -> Bool { DispatchQueue.main.sync { self.latestForegroundIntent == intentAtStart } }
            guard valid(),DispatchQueue.main.sync(execute:{ self.animationSettings == animation }),
                  (deadline == nil && source != "menu") || intentValid() else {
                output("request_cancelled",["binding":binding.id.uuidString,"reason":"intent_or_configuration_changed"])
                DispatchQueue.main.async {
                    guard self.requestEpoch[binding.id,default:0] == token else { return }
                    self.busyIDs.remove(binding.id)
                    self.pendingToggles.remove(binding.id); self.pendingReveals.removeValue(forKey:binding.id)
                }
                return
            }
            var completionKind: BindingStatusKind = .normal
            var message = ""; var success = false; var mutated = false; var snapshot: HoverWindow?
            var phase = "identify" { didSet { Thread.current.threadDictionary["Peek.stage"] = phase; output("request_stage",["stage":phase]) } }
            Thread.current.threadDictionary["Peek.stage"] = phase
            var mutationEpoch: Int?
            self.automaticRequest = automatic
            self.requestStillValid = valid; self.waitingIntentValid = intentValid
            defer { self.automaticRequest = false; self.requestStillValid = nil; self.waitingIntentValid = nil }
            do {
                try self.journal.checkUnchanged()
                try self.respectUserInteraction()
                // The pointer may have reached the Dock while this reveal was queued.
                if source == "hover",show == true,binding.selectedEdge != .top,
                   let dock = DockStrip.current(),let point = self.pointerProvider(),
                   dock.blocksQueuedReveal(point,edge:binding.selectedEdge,triggerWidth:animation.revealWidth) {
                    throw WindowInterruption.dockHover
                }
                if source == "status_item" {
                    guard intentValid(),let target = self.windows[binding.id],target.hidden,
                          let identity = expectedWindow,target.recovery.identity == identity,
                          target.recovery.hideStrategy == .edgeMove,self.alive(target.recovery),
                          axWindowNumber(target.element) == identity.number,let actual = axFrame(target.element),
                          let tucked = target.tuckedOrigin ?? self.records[binding.id]?.ownedFrame?.origin,
                          near(actual.origin,tucked),self.serverOwns(target.recovery) else { throw WindowInterruption.superseded }
                }
                let directToggle = source == "hotkey" && deadline == nil && show == nil
                try self.retireEndedTarget(binding.id,confirmFocused:directToggle)
                // A queued hover can outlive its target. With Top off only Peek's
                // own outstanding recovery may be recalled, never a replacement.
                let recoveryOnly = source == "hover" && binding.selectedEdge == .top && !animation.topEnabled
                if recoveryOnly {
                    guard show == true,let expectedWindow,let record = self.records[binding.id],
                          record.identity == expectedWindow,self.alive(record) else { throw WindowInterruption.superseded }
                }
                if show == false,self.windows[binding.id] == nil { throw WindowInterruption.userInteraction }
                let recalled = deadline != nil || show != false && (self.windows[binding.id]?.inheritsHiddenState == true ||
                    (self.windows[binding.id] == nil && self.records[binding.id] == nil))
                if let deadline, self.windows[binding.id] == nil, self.records[binding.id] == nil,
                   (try? self.selectAfterReconciliation(binding,allowOtherSpaces:animation.allowSpaceSwitch)) == nil {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw PeekError.message(L("应用打开超时，请稍后重试。")) }
                    self.worker.asyncAfter(deadline:.now()+0.1,execute:DispatchWorkItem { perform(deadline) }); return
                }
                if source != "status_item",deadline == nil,show != false,self.windows[binding.id] == nil,self.records[binding.id] == nil {
                    let app = binding.runningApplication
                    let empty = app.map { self.hasNoStandardWindows($0,for:binding.id) } ?? true
                    if empty {
                        phase = "launch"
                        try self.openForRecall(binding,source:source,token:token,settings:animation,trace:trace)
                        let until = ProcessInfo.processInfo.systemUptime + 12
                        self.worker.asyncAfter(deadline:.now()+0.1,execute:DispatchWorkItem { perform(until) }); return
                    }
                }
                if let deadline { output("recall_window_ready",["wait_ms":Int((ProcessInfo.processInfo.systemUptime-deadline+12)*1000)]) }
                let target = try self.selectAfterReconciliation(binding,allowOtherSpaces:animation.allowSpaceSwitch,confirmFocused:directToggle)
                if recoveryOnly,target.recovery.identity != expectedWindow { throw WindowInterruption.superseded }
                if source == "status_item",target.recovery.identity != expectedWindow || !target.hidden {
                    throw WindowInterruption.superseded
                }
                let manuallyMinimized = target.recovery.hideStrategy != .minimize &&
                    (axRead(target.element,kAXMinimizedAttribute) as? Bool) == true
                if manuallyMinimized {
                    guard show != false,source == "hotkey" || source == "menu" || source == "hover",
                          expectedWindow == nil || expectedWindow == target.recovery.identity else { throw WindowInterruption.superseded }
                    phase = "recall_minimized"
                    try self.recallMinimizedWindow(target,allowSpaceSwitch:animation.allowSpaceSwitch)
                }
                let toggleFocused = recalled && directToggle && self.anchors[binding.id.uuidString]?.lastHiddenSize != nil && !target.hidden && !target.inheritsHiddenState && self.isFocused(target)
                let show = manuallyMinimized || (recalled && !toggleFocused) ? true:show
                // Queued automatic hides belong to the window that armed them.
                if show == false && (expectedWindow == nil || expectedWindow != target.recovery.identity ||
                                     (source == "lifecycle" && !target.inheritsHiddenState)) {
                    output("automatic_hide_skipped",["binding":binding.id.uuidString,"expected_window":expectedWindow?.number ?? 0,
                        "window":target.number,"source":source,"reason":source == "lifecycle" && !target.inheritsHiddenState ? "saved_hide_no_longer_applies":"target_changed"])
                    throw WindowInterruption.superseded
                }
                // Managed windows still align to the configured edge on shortcut
                // and hover recall, even after a drag away from that edge.
                let focusOnly = !target.hidden && target.recovery.hideStrategy == nil && !target.needsSavedLayout &&
                    ((show == true && (manuallyMinimized || recalled || !target.hasManagedState || expectedWindow != target.recovery.identity)) ||
                     (show == nil && !target.hasManagedState && !self.isFocused(target)))
                if source != "lifecycle" { target.inheritsHiddenState = false }
                // App hide never changes geometry, including the first login
                // window published during launch. Use the application's layout.
                if binding.selectedEdge == .top,animation.topHideMode == .appHide { target.needsSavedLayout = false }
                if target.needsSavedLayout,WindowSpaces.membership(target.number) == .current,
                   let saved = self.anchors[binding.id.uuidString],screens.contains(where:{$0.0 == saved.screen}),
                   axRead(target.element,"AXFullScreen") as? Bool != true {
                    try self.respectUserInteraction()
                    guard self.alive(target.recovery),axWindowNumber(target.element) == target.number else {
                        throw PeekError.message(L("目标窗口身份已改变，已停止操作。"))
                    }
                    try self.checkLiveSize(target,expected:saved.frame.size)
                    phase = "restore_layout"
                    let before = target.recovery
                    let layoutEpoch = self.spaceEpoch(); mutationEpoch = layoutEpoch
                    // Journal the new window's own identity before restoring
                    // application geometry. Never reuse an old window journal.
                    self.records[binding.id] = before; try self.persist(); mutated = true
                    target.hidden = true // Partial layout writes also need recovery.
                    try self.respectUserInteraction()
                    guard self.spaceEpoch() == layoutEpoch,WindowSpaces.membership(target.number) == .current else {
                        throw PeekError.message(L("桌面状态已改变，已停止收放。"))
                    }
                    guard self.alive(target.recovery),axWindowNumber(target.element) == target.number else {
                        throw PeekError.message(L("目标窗口身份已改变，已停止操作。"))
                    }
                    guard axMove(target.element,saved.frame.origin),let actual = axFrame(target.element) else {
                        throw PeekError.message(L("窗口拒绝恢复保存的位置，请稍后重试。"))
                    }
                    target.recovery.original = actual
                    self.records[binding.id] = target.recovery; try self.persist()
                    target.needsSavedLayout = false; target.hidden = false
                }
                var currentEpoch = self.spaceEpoch(); mutationEpoch = currentEpoch
                if target.recovery.hideStrategy == .appHide ||
                   (target.recovery.hideStrategy == nil && binding.selectedEdge == .top && animation.topHideMode == .appHide) {
                    mutated = true
                    phase = "application_visibility"
                    snapshot = try self.setApplicationVisibility(target,binding:binding,show:show,
                        settings:animation,screens:screens.map { $0.0 },epoch:currentEpoch,source:source)
                    message = snapshot?.hidden == true ? L("应用已隐藏，可从顶部唤回"):L("应用已显示")
                    success = true
                } else {
                guard !(try self.application(target.recovery)).isHidden else {
                    throw PeekError.message(L("应用由你隐藏；请先从 Dock 显示应用。"))
                }
                guard (axRead(target.element,"AXFullScreen") as? Bool) != true else { throw PeekError.message(L("请先退出目标窗口的全屏模式，再使用收放。")) }
                guard let visibleWindows = ApplicationHoverArea.visibleWindows() else { throw PeekError.message(L("目标窗口状态无法确认，未执行收放。")) }
                let onScreen = visibleWindows.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number }
                guard let start = axFrame(target.element),let minimized = axRead(target.element,kAXMinimizedAttribute) as? Bool else {
                    throw PeekError.message(L("目标窗口状态无法确认，未执行收放。"))
                }
                if minimized && target.recovery.hideStrategy != .minimize { throw PeekError.message(L("窗口由你最小化；Peek 不会自动恢复。")) }
                if target.recovery.hideStrategy == .minimize && !minimized {
                    target.hidden = false; target.recovery.hideStrategy = nil; target.recovery.originalMinimized = nil
                    self.records.removeValue(forKey:binding.id); try self.persist()
                }
                // A window may be tucked beyond an edge or on another Space.
                if !onScreen || target.hidden {
                    target.hidden = true; target.hasShown = false
                    if let saved = self.records[binding.id],saved.pid == target.recovery.pid,
                       saved.launch == target.recovery.launch,saved.windowNumber == target.number {
                        target.recovery = saved
                    }
                }
                // Other apps and macOS tiling can reveal a window while our state says hidden.
                // Trust its actual on-screen geometry before deciding or saving a layout.
                guard self.displayRevision == revision else { throw WindowInterruption.superseded }
                try self.reconcileEdgeLayout(target,actual:start,screens:screens.map { $0.0 },edge:binding.selectedEdge)
                output("window_before",["binding":binding.id.uuidString,"hidden":target.hidden,"x":start.minX,"y":start.minY,"width":start.width,"height":start.height,"saved_x":target.recovery.original.minX,"saved_y":target.recovery.original.minY])
                let reference = target.hidden ? target.recovery.original:start
                // Never migrate an unconfirmed off-screen journal onto a replacement display.
                guard let screen = screens.max(by:{ a,b in
                    let aa = a.0.intersection(reference),bb = b.0.intersection(reference)
                    return (aa.isNull ? 0:aa.width*aa.height) < (bb.isNull ? 0:bb.width*bb.height)
                }), screen.0.intersects(reference) else { throw PeekError.message(L("原显示器已断开，请恢复窗口后重新绑定。")) }
                // On-screen geometry does not mean the user can see the window.
                // From another app, a shortcut recalls it; from the target (or
                // Peek's own controls), the next shortcut can tuck it away.
                let canHide = show == nil && self.isFocused(target)
                let hide = show.map{!$0} ?? (!target.hidden && canHide)
                // A visible window belongs to the user: remember their latest layout.
                if !target.hidden {
                    let old = target.recovery
                    target.recovery = WindowRecovery(bindingID:old.bindingID,pid:old.pid,launch:old.launch,bundle:old.bundle,original:start,processStart:old.processStart ?? ProcessStart.read(old.pid),windowNumber:target.number)
                }
                // App hiding is handled separately before reading hidden AX geometry.
                let topStrategy: WindowHideStrategy = .minimize
                let strategy: WindowHideStrategy = target.recovery.hideStrategy ?? (binding.selectedEdge == .top ? topStrategy:.edgeMove)
                if hide && binding.selectedEdge == .top && !animation.topEnabled {
                    throw PeekError.message(L("顶部收放已关闭。请在“通用”开启，或选择底部、左侧、右侧。"))
                }
                let membership = WindowSpaces.membership(target.number)
                var focusPrepared = false
                if membership != .current {
                    guard !hide,animation.allowSpaceSwitch,membership == .other else {
                        throw PeekError.message(L("目标窗口不在当前桌面或归属未知；请手动切换，或开启“允许切换桌面”。"))
                    }
                    // Only activation may ask macOS to switch. Never move a window
                    // between Spaces, synthesize desktop keys, or change system settings.
                    phase = "switch_space"
                    try self.activateForSpaceSwitch(target)
                    let deadline = ProcessInfo.processInfo.systemUptime+2.5
                    var stableSince: TimeInterval?
                    var observedEpoch = currentEpoch
                    repeat {
                        try self.checkForegroundWait()
                        let now = ProcessInfo.processInfo.systemUptime,newEpoch = self.spaceEpoch()
                        let visible = onScreenWindows().contains{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}
                        if newEpoch == observedEpoch,(visible || minimized),WindowSpaces.membership(target.number) == .current {
                            if stableSince == nil { stableSince = now }
                            if now-stableSince! >= 0.15 { break }
                        } else { stableSince = nil }
                        observedEpoch = newEpoch
                        guard now < deadline else { throw PeekError.failure("space_switch_timeout",L("macOS 未确认切换到目标窗口的桌面；请手动切换，或将应用分配给所有桌面。")) }
                        Thread.sleep(forTimeInterval:0.04)
                    } while true
                    currentEpoch = self.spaceEpoch(); mutationEpoch = currentEpoch
                    if !minimized { try self.focus(target); focusPrepared = true }
                }
                let stableSize = target.recovery.original.size
                let shown = binding.selectedEdge.shown(CGRect(origin:target.recovery.original.origin,size:stableSize),visible:screen.1)
                let destination = hide ? binding.selectedEdge.hidden(CGRect(origin:shown,size:stableSize),screen:screen.0,revealWidth:animation.revealWidth):shown
                let destinationFrame = CGRect(origin:destination,size:stableSize)
                if hide && binding.selectedEdge != .top && screens.contains(where:{$0.0 != screen.0 && $0.0.intersects(destinationFrame)}) { throw PeekError.message(L("该方向连接另一块显示器，请选择外侧边缘。")) }
                try self.respectUserInteraction()
                guard self.displayRevision == revision,self.spaceEpoch() == currentEpoch,WindowSpaces.membership(target.number) == .current else {
                    throw PeekError.message(L("桌面状态已改变，已停止收放。"))
                }
                if focusOnly {
                    if !focusPrepared { try self.focus(target) }
                    guard let actual = axFrame(target.element),axWindowNumber(target.element) == target.number else {
                        throw PeekError.message(L("目标窗口状态无法确认，未执行收放。"))
                    }
                    target.hasShown = true
                    snapshot = HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen.0,frame:actual,hidden:false,
                        identity:target.recovery.identity)
                    message = L("窗口已展开"); success = true
                } else {
                func checkHoverHide() throws {
                    guard hide && source == "hover" else { return }
                    guard let pointer = self.pointerProvider() else { throw WindowInterruption.userInteraction }
                    let area = HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen.0,frame:start,hidden:false,identity:target.recovery.identity,revealWidth:target.revealWidth)
                    if area.containsOpenArea(pointer) || area.containsTrigger(pointer) {
                        snapshot = area; snapshot?.automaticHideDeferred = true; throw WindowInterruption.superseded
                    }
                }
                try checkHoverHide()
                let beforeJournal = target.recovery, previousRecord = self.records[binding.id]
                target.recovery.hideStrategy = strategy
                if strategy == .edgeMove && hide { target.recovery.ownedFrame = destinationFrame; target.recovery.ownedScreen = screen.0 }
                if hide && strategy == .minimize { target.recovery.originalMinimized = false }
                phase = "journal_before_mutation"
                self.records[binding.id] = target.recovery
                do { try self.persist() } catch { target.recovery = beforeJournal; self.records[binding.id] = previousRecord; throw error }
                phase = strategy == .minimize ? "minimize_or_restore":"edge_move"
                do {
                    try self.respectUserInteraction()
                    if hide { try self.checkLiveSize(target,expected:start.size) }
                    try checkHoverHide()
                } catch {
                    target.recovery = beforeJournal; self.records[binding.id] = previousRecord; try self.persist(); throw error
                }
                mutated = true; target.generation += 1
                if strategy == .minimize {
                    let began = ProcessInfo.processInfo.systemUptime
                    if hide {
                        try self.setMinimized(true,target)
                    } else {
                        // An ordinary visible/background window may be recalled without
                        // ever being minimized. Never unminimize a user-owned window.
                        if minimized {
                            guard target.recovery.originalMinimized == false else { throw PeekError.message(L("这个最小化状态不属于 Peek，未执行恢复。")) }
                            try self.setMinimized(false,target)
                        }
                        try self.respectUserInteraction()
                        guard self.spaceEpoch() == currentEpoch else { throw PeekError.message(L("桌面已切换，停止召回并保留恢复记录。")) }
                        if !focusPrepared { try self.focus(target) }
                        try self.respectUserInteraction()
                        if let actual = axFrame(target.element),abs(actual.width-stableSize.width)>1 || abs(actual.height-stableSize.height)>1 { _ = axResize(target.element,stableSize) }
                        guard axMove(target.element,shown) else { throw PeekError.message(L("顶部位置恢复失败。")) }
                    }
                    Thread.sleep(forTimeInterval:0.1)
                    guard self.spaceEpoch() == currentEpoch else { throw PeekError.message(L("桌面已切换，未确认本次收放。")) }
                    guard axWindowNumber(target.element) == target.number,
                          (axRead(target.element,kAXMinimizedAttribute) as? Bool) == hide,
                          let actual = axFrame(target.element) else { throw PeekError.message(L("窗口状态无法确认，未记作成功。")) }
                    if !hide {
                        let focused = axRead(AXUIElementCreateApplication(target.recovery.pid),kAXFocusedWindowAttribute)
                        guard let focused,CFGetTypeID(focused) == AXUIElementGetTypeID(),axWindowNumber(focused as! AXUIElement) == target.number,
                              onScreenWindows().contains(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number}),
                              near(actual.origin,shown),abs(actual.width-stableSize.width)<2,abs(actual.height-stableSize.height)<2 else {
                            throw PeekError.message(L("同一窗口的位置或焦点尚未恢复，未记作召回成功。"))
                        }
                    }
                    target.hidden = hide; target.hasShown = !hide
                    snapshot = HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen.0,frame:CGRect(origin:shown,size:stableSize),hidden:hide,manualHide:hide && source == "hotkey",identity:target.recovery.identity)
                    message = hide ? L("窗口已最小化，可从顶部唤回"):L("窗口已恢复至顶部")
                    output("window_toggle",["success":true,"bundle":binding.bundleID,"edge":binding.selectedEdge.rawValue,"hidden":hide,"backend":strategy.rawValue,"animation_mode":strategy.animationMode.rawValue,"duration_ms":(ProcessInfo.processInfo.systemUptime-began)*1000])
                    success = true
                } else {

                let duration = reduceMotion ? 0.0:(hide ? animation.hideDuration:animation.showDuration)
                // Restore an owned strip in one write before raising it. Waiting
                // for activation first can leave only the strip in front for
                // several frames. Keep focus-first for other layouts and Spaces.
                let moveBeforeFocus = duration == 0 && !hide && !focusPrepared && target.hidden && onScreen &&
                    membership == .current && strategy == .edgeMove && previousRecord == beforeJournal &&
                    beforeJournal.ownedFrame == start && beforeJournal.ownedScreen == screen.0 &&
                    beforeJournal.identity?.number == target.number
                if !hide && !focusPrepared && !moveBeforeFocus { try self.focus(target) }
                var writer = EdgePositionWriter(target)
                func validateMove() throws {
                    guard self.displayRevision == revision,self.spaceEpoch() == currentEpoch else { throw WindowInterruption.superseded }
                    if self.interactionProvider() { throw WindowInterruption.userInteraction }
                }
                let began = ProcessInfo.processInfo.systemUptime
                repeat {
                    if moveBeforeFocus {
                        try self.checkForegroundWait()
                        guard WindowSpaces.membership(target.number) == .current else { throw WindowInterruption.superseded }
                    } else { try self.respectUserInteraction() }
                    guard self.spaceEpoch() == currentEpoch else { throw PeekError.message(L("桌面已切换，已停止动画。")) }
                    guard self.alive(target.recovery),axWindowNumber(target.element) == target.number else {
                        throw PeekError.message(L("目标窗口身份已改变，已停止操作。"))
                    }
                    let t = duration == 0 ? 1:min(1,(ProcessInfo.processInfo.systemUptime-began)/duration)
                    let eased = t*t*(3-2*t)
                    let point = CGPoint(x:start.minX+(destination.x-start.minX)*eased,y:start.minY+(destination.y-start.minY)*eased)
                    try writer.move(to:point,validate:validateMove)
                    if t >= 1 { break }; Thread.sleep(forTimeInterval:1.0/60)
                } while true
                let positionSent = ProcessInfo.processInfo.systemUptime
                if moveBeforeFocus { try self.focus(target) }
                // Some apps must keep their title bar on screen. The same
                // acceptance rule applies to both early and final readback.
                func acceptsPosition(_ frame: CGRect) -> Bool {
                    if near(frame.origin,destination) { return true }
                    guard hide,binding.selectedEdge == .bottom,abs(frame.minX-shown.x)<2,
                          frame.minY > shown.y+2,frame.minY >= screen.0.maxY-64 else { return false }
                    let strip = screen.0.intersection(frame)
                    return !strip.isNull && strip.height <= min(64,stableSize.height*0.2)
                }
                func readMovedFrame() throws -> CGRect {
                    // AX reports the logical layout. A system transition can
                    // keep drawing intermediate frames long after AX accepts
                    // the move. Never use those frames as a new size or origin.
                    let deadline = ProcessInfo.processInfo.systemUptime + 0.06
                    var delay = 0.004
                    while true {
                        try self.respectUserInteraction()
                        guard self.displayRevision == revision,self.spaceEpoch() == currentEpoch else { throw WindowInterruption.superseded }
                        guard self.alive(target.recovery),axWindowNumber(target.element) == target.number else {
                            throw PeekError.message(L("目标窗口身份已改变，已停止操作。"))
                        }
                        let actual = axFrame(target.element)
                        let remaining = deadline-ProcessInfo.processInfo.systemUptime
                        if let actual,acceptsPosition(actual),self.sameSize(actual.size,stableSize) { return actual }
                        if remaining <= 0 {
                            guard let actual else { throw PeekError.message(L("窗口状态无法确认，未记作成功。")) }
                            return actual
                        }
                        Thread.sleep(forTimeInterval:min(delay,remaining)); delay *= 2
                    }
                }
                var final = try readMovedFrame()
                if !self.sameSize(final.size,stableSize) {
                    try self.respectUserInteraction()
                    guard self.displayRevision == revision,self.spaceEpoch() == currentEpoch else { throw WindowInterruption.superseded }
                    try writer.move(to:destination,correcting:stableSize,validate:validateMove)
                    final = try readMovedFrame()
                }
                guard self.displayRevision == revision,self.spaceEpoch() == currentEpoch else { throw WindowInterruption.superseded }
                let visibleStrip = screen.0.intersection(final)
                guard acceptsPosition(final) else {
                    output("window_position_mismatch",["binding":binding.id.uuidString,"requested_x":destination.x,"requested_y":destination.y,"actual_x":axFrame(target.element)?.minX ?? 0,"actual_y":axFrame(target.element)?.minY ?? 0])
                    throw PeekError.message(L("目标应用拒绝了窗口移动，已恢复原位置。"))
                }
                let clamped = !near(final.origin,destination)
                if clamped {
                    output("window_edge_clamped",["edge":"bottom","requested_y":destination.y,"actual_y":final.minY,"visible_strip":visibleStrip.height])
                }
                if abs(final.width-stableSize.width)>1 || abs(final.height-stableSize.height)>1 {
                    output("window_size_observed",["binding":binding.id.uuidString,"width":final.width,"height":final.height,"original_width":stableSize.width,"original_height":stableSize.height])
                }
                guard abs(final.width-stableSize.width)<2 && abs(final.height-stableSize.height)<2 else {
                    throw PeekError.message(L("窗口宽高发生变化，已停止收起并恢复原尺寸。"))
                }
                target.hidden = hide; target.hasShown = !hide; target.generation += 1
                if !hide && !self.isFocused(target) { throw PeekError.message(L("窗口未能取得焦点，请再按快捷键重试。")) }
                target.tuckedOrigin = hide ? final.origin:nil
                if hide && target.recovery.ownedFrame != final { target.recovery.ownedFrame = final; self.records[binding.id] = target.recovery; try self.persist() }
                if hide {
                    target.revealWidth = animation.triggerWidth(for:binding.selectedEdge,visibleStrip:visibleStrip)
                }
                let generation = target.generation
                if hide {
                    self.worker.asyncAfter(deadline:.now()+0.6) { [weak self,weak target] in
                        guard let self,let target,!self.interactionProvider(),self.windows[binding.id] === target,target.generation == generation,target.hidden,
                              self.displayRevision == revision,let later = axFrame(target.element) else { return }
                        // Delayed observation is read-only. A later resize may be
                        // the user's work, not drift that we are entitled to undo.
                        output("window_settled",["binding":binding.id.uuidString,"expected_x":destination.x,"expected_y":destination.y,"actual_x":later.minX,"actual_y":later.minY,"width":later.width,"height":later.height])
                        let visibleArea = screen.0.intersection(later)
                        if !near(later.origin,destination), !visibleArea.isNull,
                           visibleArea.width * visibleArea.height > later.width * later.height * 0.5 {
                            guard self.displayRevision == revision else { return }
                            target.hidden = false; target.hasShown = true
                            target.recovery.original = later; target.generation += 1
                            self.records.removeValue(forKey:binding.id); try? self.persist()
                            DispatchQueue.main.async {
                                guard self.displayRevision == revision else { return }
                                let updated = HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen.0,frame:later,hidden:false,identity:target.recovery.identity,revealWidth:target.revealWidth)
                                self.onWindowState?(updated)
                                self.onBindingStatus?(binding.id,L("检测到窗口位置变化，已同步状态；快捷键仍可使用。"),.normal)
                            }
                        }
                    }
                }
                snapshot = HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen.0,frame:CGRect(origin:shown,size:stableSize),hidden:hide,manualHide:hide && source == "hotkey",identity:target.recovery.identity,revealWidth:target.revealWidth)
                message = hide ? L("窗口已收至{0}",binding.selectedEdge.title):L("窗口已展开")
                if clamped {
                    completionKind = .notice
                    message = L("底部会保留部分标题栏，可改用左侧或右侧。")
                }
                var details: [String:Any] = ["success":true,"bundle":binding.bundleID,"edge":binding.selectedEdge.rawValue,"hidden":hide,"pid":target.recovery.pid,"window":target.number,"x":final.minX,"y":final.minY,"width":final.width,"height":final.height,"source":source,"animation_ms":duration*1000,"position_sent_ms":(positionSent-enqueued)*1000,"move_before_focus":moveBeforeFocus,"duration_ms":(ProcessInfo.processInfo.systemUptime-began)*1000]
                details["native_motion_suppressed"] = writer.suppressed
                if let displayed = serverFrame(target.number,visibleOwner:target.recovery.pid) {
                    details["server_at_target"] = near(displayed.origin,final.origin) && self.sameSize(displayed.size,final.size)
                }
                output("window_toggle",details)
                success = true
                }
                }
                }
                // A visible window no longer needs crash recovery. Keeping its old
                // frame would undo later user positioning on the next app launch.
                guard self.displayRevision == revision else { throw WindowInterruption.superseded }
                if snapshot?.hidden == false {
                    if let target = self.windows[binding.id] {
                        target.recovery.hideStrategy = nil; target.recovery.originalMinimized = nil
                        target.recovery.applicationHidden = nil; target.recovery.hiddenSpaceIDs = nil; target.recovery.parkedFrame = nil
                        target.recovery.compressedFrame = nil; target.recovery.compressionInProgress = nil
                    }
                    self.records.removeValue(forKey:binding.id); try self.persist()
                }
            } catch where self.displayRevision != revision {
                // The move may already have succeeded. Keep its journal and
                // let discovery verify the window against the new displays.
                if mutated,self.records[binding.id]?.hideStrategy == .edgeMove {
                    self.windows.removeValue(forKey:binding.id)
                }
                success = false; snapshot = nil; message = ""
                output("request_cancelled",["binding":binding.id.uuidString,"reason":"display_changed"])
            } catch WindowInterruption.dockHover {
                output("request_cancelled",["binding":binding.id.uuidString,"reason":"dock_hover"])
            } catch WindowInterruption.sizeMismatch {
                self.windows[binding.id]?.inheritsHiddenState = false
                if source == "hotkey" { message = L("请点一下要收起的主窗口，再按快捷键。") }
                output("request_skipped",["binding":binding.id.uuidString,"source":source,"reason":"hidden_size_mismatch"])
            } catch WindowInterruption.superseded {
                if mutated,self.records[binding.id] != nil {
                    self.windows.removeValue(forKey:binding.id)
                    snapshot = self.pendingRecoverySnapshot(binding,screens:screens.map { $0.0 },allowOtherSpaces:animation.allowSpaceSwitch)
                }
                output("request_cancelled",["binding":binding.id.uuidString,"reason":snapshot?.automaticHideDeferred == true ? "pointer_returned":"intent_or_configuration_changed"])
            } catch WindowInterruption.userInteraction {
                // Keep the hidden application reachable after an interrupted request.
                if let target = self.windows[binding.id],target.recovery.hideStrategy == .appHide {
                    target.hidden = true
                    snapshot = self.applicationSnapshot(target,binding:binding,screens:screens.map { $0.0 },allowOtherSpaces:animation.allowSpaceSwitch)
                } else if let target = self.windows[binding.id],let actual = axFrame(target.element),
                   target.recovery.hideStrategy != .minimize || (axRead(target.element,kAXMinimizedAttribute) as? Bool) != nil {
                    target.generation += 1
                    let visible = target.recovery.hideStrategy == .minimize ? (axRead(target.element,kAXMinimizedAttribute) as? Bool) == false:screens.contains { screen in
                        let area = screen.0.intersection(actual)
                        return !area.isNull && area.width*area.height > actual.width*actual.height*0.5
                    }
                    target.hidden = !visible; target.hasShown = visible
                    if visible {
                        target.recovery.hideStrategy = nil; target.recovery.originalMinimized = nil
                        target.recovery.original = actual; target.recovery.applicationHidden = false
                        self.records.removeValue(forKey:binding.id); try? self.persist()
                    }
                    let frame = visible ? actual:target.recovery.original
                    if let screen = screens.max(by: { a,b in
                        let aa = a.0.intersection(frame),bb = b.0.intersection(frame)
                        return (aa.isNull ? 0:aa.width*aa.height) < (bb.isNull ? 0:bb.width*bb.height)
                    }) {
                        snapshot = HoverWindow(id:binding.id,edge:binding.selectedEdge,screen:screen.0,frame:frame,hidden:!visible,identity:target.recovery.identity,revealWidth:target.revealWidth)
                        snapshot?.automaticHideDeferred = visible && source == "hover" && show == false && expectedWindow == target.recovery.identity
                    }
                }
                output("window_yielded_to_user",["binding":binding.id.uuidString,"source":source])
            } catch {
                success = false; message = error.localizedDescription
                if mutated,!self.interactionProvider(),!SystemInterface.pausesAutomaticControl,mutationEpoch == self.spaceEpoch(),let target = self.windows[binding.id],self.records[binding.id] != nil {
                    target.hidden = true
                    if self.restore(target) {
                        // Keep the exact handle even if it closed mid-animation;
                        // discovery must not silently select a sibling window.
                        target.hidden = false; target.hasShown = false; target.recovery.hideStrategy = nil
                        target.recovery.applicationHidden = nil; target.recovery.hiddenSpaceIDs = nil
                        target.recovery.compressedFrame = nil; target.recovery.compressionInProgress = nil
                        self.records.removeValue(forKey:binding.id); try? self.persist()
                    }
                    else { message = L("{0} 恢复尚未完成，请稍后再按快捷键重试。",message) }
                }
                if let target = self.windows[binding.id],target.hidden {
                    snapshot = self.applicationSnapshot(target,binding:binding,screens:screens.map { $0.0 },allowOtherSpaces:animation.allowSpaceSwitch)
                }
                if snapshot == nil {
                    snapshot = self.pendingRecoverySnapshot(binding,screens:screens.map { $0.0 },allowOtherSpaces:animation.allowSpaceSwitch)
                }
                let failed = self.windows[binding.id]
                output("window_toggle",["success":false,"bundle":binding.bundleID,"binding":binding.id.uuidString,"source":source,"stage":phase,"reason":(error as? RecoveryJournal.Issue)?.rawValue ?? (error as? PeekError)?.reason ?? "\(phase)_failed","message_key":Localization.messageKey(error.localizedDescription) ?? (error as NSError).domain,"code":(error as NSError).code,"elapsed_ms":Int((ProcessInfo.processInfo.systemUptime-enqueued)*1000),"message":message,
                    "pid":failed?.recovery.pid ?? 0,"window":failed?.number ?? 0,
                    "element_window":failed.flatMap { axWindowNumber($0.element) } ?? 0,
                    "frame_readable":failed.flatMap { axFrame($0.element) } != nil,
                    "has_recovery":self.records[binding.id] != nil,
                    "strategy":failed?.recovery.hideStrategy?.rawValue ?? "none"])
            }
            output("request_finished",["binding":binding.id.uuidString,"outcome":success ? "completed":(message.isEmpty ? "cancelled":"failed"),"stage":phase,"elapsed_ms":Int((ProcessInfo.processInfo.systemUptime-enqueued)*1000)])
            if success,self.displayRevision == revision,let snapshot {
                if let target = self.windows[binding.id] {
                    target.inheritsHiddenState = false
                    if !snapshot.automaticHideDeferred,snapshot.identity != nil,snapshot.identity == target.recovery.identity,!target.hasManagedState {
                        target.hasManagedState = true
                        output("window_target_confirmed",["binding":binding.id.uuidString,"pid":target.recovery.pid,
                            "window":target.number,"source":source])
                    }
                }
                self.remember(snapshot,completedHide:snapshot.hidden)
            }
            if success,source == "hover",show == true { snapshot?.completedHoverReveal = true }
            if success,source == "menu" { snapshot?.completedMenuReveal = true }
            let status: BindingStatusKind = success ? completionKind : (message.isEmpty ? .normal : .error)
            DispatchQueue.main.async {
                guard !self.detachedIDs.contains(binding.id),self.requestEpoch[binding.id,default:0] == token else { return }
                self.busyIDs.remove(binding.id)
                guard self.displayRevision == revision else {
                    self.pendingToggles.remove(binding.id); self.pendingReveals.removeValue(forKey:binding.id)
                    return
                }
                self.onBindingStatus?(binding.id,message,status)
                if let snapshot { self.onWindowState?(snapshot) } else if !message.isEmpty { self.onWindowRemoved?(binding.id) }
                let pendingToggle = self.pendingToggles.remove(binding.id) != nil
                let pendingReveal = self.pendingReveals.removeValue(forKey:binding.id)
                guard !self.quitting else { return }
                if pendingToggle {
                    if success { self.toggle(binding) }
                    return
                }
                switch pendingReveal {
                case .menu where self.latestForegroundIntent == binding.id:
                    if !success || snapshot?.hidden != false { self.revealFromMenu(binding) }
                case .statusItem(let window) where self.latestForegroundIntent == binding.id:
                    self.revealFromStatusItem(binding,window:window)
                case .hover where success && snapshot?.hidden == true:
                    self.setVisible(true,binding:binding,window:snapshot?.identity)
                default: break
                }
            }
        }
        // The mouse-up that selects the menu item is part of the command, not a drag.
        let delay = source == "menu" ? PointerInteraction.releaseDelay : 0
        worker.asyncAfter(deadline:.now()+delay,execute:DispatchWorkItem { perform(nil) })
    }
    private func restore(_ target: ManagedWindow,allowSpaceSwitch: Bool = false,forPause: Bool = false) -> Bool {
        guard alive(target.recovery) else { return processIdentity(target.recovery) == .gone }
        if compressionAlreadyRestored(target.recovery) { return true }
        if target.recovery.hideStrategy == .appHide || target.recovery.hideStrategy == .parked || target.recovery.hideStrategy == .shade {
            return restoreLegacyOrHiddenApplication(target)
        }
        if axWindowNumber(target.element) != target.number || axFrame(target.element) == nil,
           let refreshed = recoveredElement(target.recovery) { target.element = refreshed }
        var observedNumber: CGWindowID = 0
        let identity = axGetWindowNumber(target.element,&observedNumber)
        if identity == .invalidUIElement {
            // A stale AX element is not proof that the window closed.
            return targetEnded(target.recovery)
        }
        guard identity == .success,observedNumber == target.number else { return false }
        // Only Pause requests all windows back. If the user minimized a tucked
        // window, wait for the Dock to return it before checking owned geometry.
        if forPause,target.recovery.hideStrategy == .edgeMove,
           axRead(target.element,kAXMinimizedAttribute) as? Bool == true {
            do { try recallMinimizedWindow(target,allowSpaceSwitch:false) } catch { return false }
        }
        guard axFrame(target.element) != nil else { return false }
        if WindowSpaces.membership(target.number) == .other,allowSpaceSwitch {
            do {
                try activateForSpaceSwitch(target)
                let end = ProcessInfo.processInfo.systemUptime+2.5
                while WindowSpaces.membership(target.number) == .other && ProcessInfo.processInfo.systemUptime < end {
                    try checkForegroundWait(); Thread.sleep(forTimeInterval:0.025)
                }
            } catch { return false }
        }
        func mayWrite() -> Bool {
            alive(target.recovery) && axWindowNumber(target.element) == target.number && WindowSpaces.membership(target.number) == .current && !interactionProvider() && requestStillValid?() != false
        }
        guard mayWrite() else {
            output("recovery_deferred",["binding":target.recovery.bindingID.uuidString,"reason":"identity_space_or_interaction_unconfirmed"]); return false
        }
        if target.recovery.hideStrategy == .compression,let actual = axFrame(target.element) {
            if sameSize(actual.size,target.recovery.original.size),near(actual.origin,target.recovery.original.origin) { return true }
            guard let compact = target.recovery.compressedFrame else { return false }
            if target.recovery.compressionInProgress == true && (!sameSize(actual.size,compact.size) || !near(actual.origin,compact.origin)) { return false }
            if !sameSize(actual.size,compact.size) { return true } // External resize: do not overwrite it.
            if !near(actual.origin,compact.origin) { target.recovery.original.origin = actual.origin }
            guard let minimized = axRead(target.element,kAXMinimizedAttribute) as? Bool else { return false }
            guard mayWrite(),axResize(target.element,target.recovery.original.size) else { return false }
            let sizeDeadline = ProcessInfo.processInfo.systemUptime+1.5
            repeat {
                if axFrame(target.element).map({near($0.origin,target.recovery.original.origin) && sameSize($0.size,target.recovery.original.size)}) == true,
                   (minimized || serverFrame(target.number).map({near($0.origin,target.recovery.original.origin) && sameSize($0.size,target.recovery.original.size)}) == true) { return true }
                Thread.sleep(forTimeInterval:0.025)
            } while ProcessInfo.processInfo.systemUptime < sizeDeadline
            return false
        }
        if target.recovery.hideStrategy == .minimize {
            guard target.recovery.originalMinimized == false,let minimized = axRead(target.element,kAXMinimizedAttribute) as? Bool else { return false }
            if !minimized { return true } // Already restored externally: respect the user's geometry.
            guard mayWrite() else { return false }
            do { try setMinimized(false,target); return true } catch { return false }
        }
        if !target.hidden { return true }
        guard mayWrite(),let actual = axFrame(target.element),let server = serverFrame(target.number),near(actual.origin,server.origin),sameSize(actual.size,server.size),
              let minimized = axRead(target.element,kAXMinimizedAttribute) as? Bool,!minimized else { return false }
        let id = target.recovery.bindingID
        let layoutEpoch = spaceEpoch()
        let screens = DispatchQueue.main.sync { displaySnapshot().map { $0.0 } }
        let visible = onScreenWindows().contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.number }
        if target.recovery.lostEdgeDisplay(screens),
           RecoveryGeometry.decide(actual:actual,owned:nil,screens:screens,onScreen:visible) != .preserveVisible {
            do { try adoptRelocatedEdge(target,actual:actual,screens:screens) } catch { return false }
        }
        var owned = target.recovery.ownedFrame ?? target.tuckedOrigin.map { CGRect(origin:$0,size:target.recovery.original.size) }
        // Old edge journals omitted the tuck destination. Accept only an exact
        // reconstruction from an independently confirmed hidden anchor and binding.
        if owned == nil,target.recovery.detachedRecoveryID == nil,target.recovery.hideStrategy == .edgeMove,let anchor = anchors[id.uuidString],anchor.hidden == true,
           anchor.identity == nil || anchor.identity == target.recovery.identity,
           screens.contains(anchor.screen),sameSize(anchor.frame.size,target.recovery.original.size),
           let (edge,width) = DispatchQueue.main.sync(execute:{ bindingProvider?(id).map { ($0.selectedEdge,animationSettings.revealWidth) } }),edge != .top {
            owned = CGRect(origin:edge.hidden(anchor.frame,screen:anchor.screen,revealWidth:width),size:anchor.frame.size)
        }
        if target.recovery.lostEdgeDisplay(screens) { owned = nil }
        switch RecoveryGeometry.decide(actual:actual,owned:owned,screens:screens,onScreen:visible) {
        case .preserveVisible:
            guard target.recovery.detachedRecoveryID == nil else { return true }
            if let screen = screens.max(by:{ $0.intersection(actual).recoveryArea < $1.intersection(actual).recoveryArea }) {
                let confirmed = isConfirmed(target.recovery)
                if confirmed {
                    anchors[id.uuidString] = RecallAnchor(screen:screen,frame:actual,hidden:false,identity:target.recovery.identity,
                        confirmedForHide:true,lastHiddenSize:anchors[id.uuidString]?.lastHiddenSize.map { _ in actual.size })
                }
                if let data = try? JSONEncoder().encode(anchors) { anchorDefaults.set(data,forKey:"RecallAnchors.v1") }
            }
            skipInheritanceOnce.insert(id); output("recovery_user_layout_preserved",["binding":id.uuidString]); return true
        case .unknown: output("recovery_deferred",["binding":id.uuidString,"reason":"unconfirmed_owned_geometry"]); return false
        case .restore: break
        }
        guard screens.contains(where:{ $0.intersects(target.recovery.original) }),target.recovery.ownedScreen.map(screens.contains) != false,
              mayWrite(),spaceEpoch() == layoutEpoch,axFrame(target.element) == actual,
              axMove(target.element,target.recovery.original.origin) else { return false }
        Thread.sleep(forTimeInterval:0.06)
        return axFrame(target.element).map { near($0.origin,target.recovery.original.origin) && abs($0.width-target.recovery.original.width)<2 && abs($0.height-target.recovery.original.height)<2 } ?? false
    }
    func forget(_ id: UUID,completion: @escaping (Bool)->Void) {
        invalidateRequests(id)
        worker.async {
            let success = self.restoreRecord(id)
            if success { self.skipInheritanceOnce.insert(id) }
            DispatchQueue.main.async { if success { self.onWindowRemoved?(id) }; completion(success) }
        }
    }
    private func invalidateRequests(_ id: UUID) {
        resumeVisits.removeValue(forKey:id)
        requestEpoch[id,default:0] &+= 1
        busyIDs.remove(id); pendingToggles.remove(id); pendingReveals.removeValue(forKey:id)
        if latestForegroundIntent == id { latestForegroundIntent = nil }
    }
    func pauseChanged(_ binding: AppBinding) {
        let id = binding.id
        if !binding.isPaused {
            if animationSettings.enabled,binding.allowsHover { resumeVisits[id] = ResumeVisit(binding) }
            return
        }
        invalidateRequests(id); onWindowRemoved?(id)
        let app = binding.runningApplication // Never launch or follow a replacement process.
        worker.async {
            self.skipInheritanceOnce.insert(id)
            let keys = self.records.values.filter { $0.bindingID == id }.map(\.journalID)
            // Wait out the pause button's mouse-up even when no journal exists.
            let delay = PointerInteraction.releaseDelay
            if delay > 0 { Thread.sleep(forTimeInterval:delay) }
            var restored = !self.recoveryReadFailed
            for key in keys where !self.restoreRecord(key,forPause:true) { restored = false }
            // Older edge journals need the hidden anchor to verify ownership.
            // Clear it only after recovery, so resume never replays a completed hide.
            if self.records[id] == nil,self.anchors[id.uuidString]?.hidden == true {
                self.anchors[id.uuidString]?.hidden = false
                if let data = try? JSONEncoder().encode(self.anchors) { self.anchorDefaults.set(data,forKey:"RecallAnchors.v1") }
            }
            self.windows.removeValue(forKey:id)
            if let app,!app.isTerminated,!self.recoveryReadFailed,
               DispatchQueue.main.sync(execute:{ !self.quitting && self.bindingProvider?(id)?.isPaused == true }) {
                if !self.showPausedWindows(app) { restored = false }
            }
            output("binding_paused",["binding":id.uuidString,"restored":restored])
            if !restored {
                DispatchQueue.main.async {
                    guard self.bindingProvider?(id)?.isPaused == true else { return }
                    self.onBindingStatus?(id,L("已暂停，但未能显示所有窗口。"),.error)
                }
            }
        }
    }
    // Pause is an explicit show-all command. Unlike quit/delete it also
    // restores manually minimized windows, without moving them between Spaces.
    private func showPausedWindows(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        guard AXIsProcessTrusted(),!app.isTerminated,!interactionProvider() else { return false }
        if app.isHidden && !DispatchQueue.main.sync(execute:{ app.unhide() }) { return false }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element,0.25)
        guard let list = axRead(element,kAXWindowsAttribute) as? [AXUIElement] else { return false }
        var success = true,hasCurrent = false
        for window in list {
            var owner: pid_t = 0
            guard AXUIElementGetPid(window,&owner) == .success,owner == pid,let number = axWindowNumber(window) else {
                success = false; continue
            }
            switch WindowSpaces.membership(number) {
            case .other: continue
            case .unknown: success = false; continue
            case .current: hasCurrent = true
            }
            guard axRead(window,kAXMinimizedAttribute) as? Bool == true else { continue }
            guard !app.isTerminated,axWindowNumber(window) == number,!interactionProvider(),
                  AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse) == .success else {
                success = false; continue
            }
        }
        if hasCurrent { DispatchQueue.main.sync { _ = app.activate(options:[.activateAllWindows]) } }
        return success
    }
    func detach(_ id: UUID) {
        detachedIDs.insert(id); invalidateRequests(id); onWindowRemoved?(id)
        worker.async {
            let restored = self.restoreRecord(id)
            // The recovery record remains independent of the deleted binding.
            self.windows.removeValue(forKey:id)
            output("binding_detached",["binding":id.uuidString,"restored":restored,"recovery_retained":self.records[id] != nil])
        }
    }
    private func restoreRecord(_ id: UUID,allowSpaceSwitch: Bool = false,forPause: Bool = false) -> Bool {
        let started = ProcessInfo.processInfo.systemUptime
        let strategy = records[id]?.hideStrategy?.rawValue ?? "none"
        let result = reconcileRecord(id,allowSpaceSwitch:allowSpaceSwitch,forPause:forPause)
        output("recovery_result",["binding":id.uuidString,"strategy":strategy,"restored":result,"retained":records[id] != nil,"elapsed_ms":Int((ProcessInfo.processInfo.systemUptime-started)*1000)])
        return result
    }
    private func reconcileRecord(_ id: UUID,allowSpaceSwitch: Bool,forPause: Bool) -> Bool {
        // A transient read failure must never discard our ownership journal.
        do { try journal.checkUnchanged() } catch { output("recovery_deferred",["binding":id.uuidString,"reason":"journal_changed_or_unreadable"]); return false }
        if records[id] == nil,windows[id]?.hidden != true { return retireClosedRecord(id) }
        let identity = records[id].map(processIdentity)
        if identity == .unknown { output("recovery_deferred",["binding":id.uuidString,"reason":"process_identity_unknown"]); return false }
        if identity == .same && interactionProvider() {
            // Wait out mouse-up debounce after a quit/delete click, not a continuing drag.
            let end = ProcessInfo.processInfo.systemUptime+0.3
            while interactionProvider(),ProcessInfo.processInfo.systemUptime < end { Thread.sleep(forTimeInterval:0.025) }
            guard !interactionProvider() else { output("recovery_deferred",["reason":"user_interaction","binding":id.uuidString]); return false }
        }
        if let record = records[id],compressionAlreadyRestored(record) {
            output("recovery_original_frame_confirmed",["binding":id.uuidString])
        } else if let managed = windows[id] {
            guard restore(managed,allowSpaceSwitch:allowSpaceSwitch,forPause:forPause) else { return false }
        } else if let record = records[id],identity == .same {
            guard let number = record.windowNumber else {
                output("recovery_identity_missing",["binding":id.uuidString]); return false
            }
            let target: ManagedWindow
            if record.hideStrategy == .appHide {
                // A detached journal must use the same application handoff as
                // live management, without activating on quit/delete/startup.
                target = ManagedWindow(recoveredElement(record) ?? AXUIElementCreateApplication(record.pid),record,number)
            } else {
                guard let element = recoveredElement(record) else {
                    if targetEnded(record) { return retireClosedRecord(id) }
                    output("recovery_deferred",["binding":id.uuidString,"reason":"exact_ax_window_unavailable"]); return false
                }
                target = ManagedWindow(element,record,number)
            }
            target.hidden = true
            guard restore(target,allowSpaceSwitch:allowSpaceSwitch,forPause:forPause) else { return false }
        }
        return retireClosedRecord(id)
    }
    private func retireClosedRecord(_ id: UUID) -> Bool {
        let previousWindow = windows.removeValue(forKey:id),previousRecord = records.removeValue(forKey:id)
        do { try persist() } catch {
            windows[id] = previousWindow; records[id] = previousRecord
            return false
        }
        DispatchQueue.main.async { self.onWindowRemoved?(id) }
        return true
    }
    func restoreAll(completion: @escaping (Bool)->Void) {
        worker.async {
            var success = true
            for id in Array(self.records.keys) { if !self.restoreRecord(id) { success = false } }
            DispatchQueue.main.async { completion(success) }
        }
    }
    func restoreForQuit(completion: @escaping (Bool)->Void) {
        quitting = true
        if recoveryReadFailed { DispatchQueue.main.async { completion(true) }; return } // Leave original journal untouched.
        restoreAll { restored in
            self.worker.async {
                var saved = true
                do { try self.persist() } catch { saved = false }
                output("quit_recovery_saved",["restored":restored,"pending":self.records.count,"saved":saved])
                DispatchQueue.main.async { if !saved { self.quitting = false }; completion(saved) }
            }
        }
    }
}
