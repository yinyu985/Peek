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
        return isPresented(in:list)
    }
    static func isPresented(in list: [[String:Any]]) -> Bool {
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
// WindowServer can report the entire display for the Dock. Its AX list
// instead keeps the icon strip's span even when parked just off screen.
struct DockStrip {
    let frame: CGRect
    let screen: CGRect
    let edge: WindowEdge

    // A floating or magnified Dock need not touch the physical edge. Match
    // its host once, then project the list's entire span onto that edge.
    init?(frame: CGRect,vertical: Bool,orientation: String?,screens: [CGRect]) {
        let edges: [WindowEdge] = !vertical ? [.bottom] :
            (orientation == "left" ? [.left] : orientation == "right" ? [.right] : [.left,.right])
        var nearest: (screen: CGRect,edge: WindowEdge,distance: CGFloat)?
        for s in screens {
            guard vertical ? (s.minY..<s.maxY).contains(frame.midY) : (s.minX..<s.maxX).contains(frame.midX) else { continue }
            for side in edges {
                let distance = vertical ? abs(frame.midX - (side == .left ? s.minX : s.maxX)) : abs(frame.midY - s.maxY)
                if distance < (nearest?.distance ?? .infinity) { nearest = (s,side,distance) }
            }
        }
        guard let nearest else { return nil }
        self.frame = frame; screen = nearest.screen; edge = nearest.edge
    }

    // Caller already hit-tested the binding's trigger. Position along the
    // other axis (and thus the speed of the Dock animation) is irrelevant.
    func covers(_ point: CGPoint,edge: WindowEdge,screen: CGRect) -> Bool {
        guard edge == self.edge,screen == self.screen else { return false }
        return edge == .bottom ? (frame.minX..<frame.maxX).contains(point.x) : (frame.minY..<frame.maxY).contains(point.y)
    }

    func blocksQueuedReveal(_ point: CGPoint,edge: WindowEdge,triggerWidth: CGFloat) -> Bool {
        guard screen.contains(point),covers(point,edge:edge,screen:screen) else { return false }
        let width = max(3,triggerWidth)
        switch edge {
        case .left: return point.x < max(screen.minX+width,frame.maxX)
        case .right: return point.x >= min(screen.maxX-width,frame.minX)
        case .bottom: return point.y >= min(screen.maxY-width,frame.minY)
        case .top: return false
        }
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
    var resumed = false
    var completedHoverReveal = false
    var completedMenuReveal = false
    var requiresRecall: Bool { hidden || recallPending || manuallyMinimized }
    func isBackground(frontPID: pid_t?) -> Bool {
        !onCurrentSpace || (pid.map { $0 != frontPID } ?? false)
    }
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
    var suspended = false {
        didSet { if !suspended { scheduleSample() } }
    }
    private var lastTick: TimeInterval = 0
    private var nextSample: TimeInterval = 0
    private var lastPassiveScan: TimeInterval = 0
    private var dockSample: DockStrip?
    private var dockLastSuccess: TimeInterval = -.infinity
    private var dockLastRead: TimeInterval = -.infinity
    private var dockRead: UUID?

    // Learn the resting span before a fast approach starts the Dock animation.
    // Use existing discovery updates, not an additional polling timer.
    private func refreshDock() {
        guard dockRead == nil else { return }
        let token = UUID(); dockRead = token
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let strip = DockStrip.current()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.dockRead == token else { return }
                self.dockRead = nil
                self.dockLastRead = ProcessInfo.processInfo.systemUptime
                if let strip {
                    if self.dockSample?.frame != strip.frame || self.dockSample?.screen != strip.screen || self.dockSample?.edge != strip.edge {
                        output("dock_strip",["edge":strip.edge.rawValue,"x":strip.frame.minX,"y":strip.frame.minY,"width":strip.frame.width,"height":strip.frame.height,"screen_x":strip.screen.minX,"screen_y":strip.screen.minY])
                    }
                    self.dockSample = strip; self.dockLastSuccess = self.dockLastRead
                } else if self.dockLastRead-self.dockLastSuccess > 5,self.dockSample != nil {
                    self.dockSample = nil; output("dock_strip_unavailable")
                }
                // Finish the pending edge sample now, not one 60 Hz frame later.
                // tick reads the current pointer and rechecks eligibility.
                if self.edgeOwner != nil { self.tick(immediate:true) }
            }
        }
    }
    private func dockAllowsReveal(_ window: HoverWindow,at point: CGPoint,now: TimeInterval) -> Bool? {
        let stale = now-dockLastRead >= 0.25
        if stale { refreshDock() }
        if dockSample?.covers(point,edge:window.edge,screen:window.screen) == true { return false }
        return stale ? nil : true
    }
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
        updateMonitoring()
    }
    func update(_ window: HoverWindow) {
        guard settings.enabled,bindings[window.id]?.selectedEdge == window.edge else { return }
        guard settings.allowSpaceSwitch || window.onCurrentSpace else { remove(window.id); return }
        let previous = windows.updateValue(window,forKey:window.id)
        if window.edge != .top,ProcessInfo.processInfo.systemUptime-dockLastRead >= 1 { refreshDock() }
        // Coalesce snapshots from the same discovery pass. Re-sample even a
        // stationary pointer after a reveal, resize or missed mouse event.
        defer { updateMonitoring() }
        if window.completedMenuReveal {
            // Start a new visit. Leaving the window to click its menu item must not hide it again.
            trackers[window.id] = HoverTracker()
            pendingReveals.remove(window.id)
        }
        if window.automaticHideDeferred,var tracker = trackers[window.id] {
            tracker.outsideSince = nil; tracker.fired = false; tracker.entered = true
            trackers[window.id] = tracker
        }
        // Resume starts a visit even when the pointer is over Peek, not the
        // target. Reuse normal leave timing and all keep-open checks.
        let beginVisit = window.resumed || (window.completedHoverReveal && pendingReveals.remove(window.id) != nil)
        if !interactionProvider(),!wasInteracting,window.observedAt >= geometryAfter,
           awaitingGeometry.remove(window.id) != nil {
            var tracker = HoverTracker(); tracker.update(hidden:window.requiresRecall)
            // Dragging a resize handle can leave the pointer outside the new frame.
            let sameVisit = window.identity != nil && previous?.identity == window.identity &&
                previous?.onCurrentSpace == window.onCurrentSpace &&
                !window.requiresRecall && trackers[window.id]?.entered == true
            tracker.entered = beginVisit || sameVisit
            // A drop over the edge is not a new hover, even when the target
            // is a visible background window instead of a tucked one.
            tracker.rearm = window.containsTrigger(mouseInAX())
            trackers[window.id] = tracker
            return
        }
        // Geometry refreshes must not restart dwell timers or lose leave tracking.
        if !beginVisit,let previous, previous.hidden == window.hidden, previous.recallPending == window.recallPending,
           previous.manuallyMinimized == window.manuallyMinimized,previous.edge == window.edge,
           previous.screen == window.screen, previous.identity == window.identity,
           previous.onCurrentSpace == window.onCurrentSpace { return }
        var tracker = HoverTracker(); tracker.update(hidden:window.requiresRecall)
        // A Hover reveal owns the leave gesture even if the pointer moves away
        // before the restored window can receive a sample inside its content.
        tracker.entered = beginVisit
        let point = mouseInAX()
        tracker.rearm = window.hidden && window.manualHide && window.containsTrigger(point)
        output("hover_tracking",["binding":window.id.uuidString,"hidden":window.hidden,"recall_pending":window.recallPending,"rearm":tracker.rearm,"mouse_x":point.x,"mouse_y":point.y,"screen_x":window.screen.minX,"screen_y":window.screen.minY,"screen_width":window.screen.width,"screen_height":window.screen.height])
        trackers[window.id] = tracker
    }
    func remove(_ id: UUID) { windows.removeValue(forKey:id); trackers.removeValue(forKey:id); awaitingGeometry.remove(id); pendingReveals.remove(id); updateMonitoring() }
    func stop() {
        timer?.invalidate(); timer = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        windows.removeAll(); trackers.removeAll(); awaitingGeometry.removeAll(); wasInteracting = false
        dockSample = nil; dockRead = nil; dockLastRead = -.infinity; dockLastSuccess = -.infinity
        edgeOwner = nil; consumedSegment = nil
        pendingReveals.removeAll()
    }
    deinit { stop() }
    private func updateMonitoring() {
        if windows.isEmpty && consumedSegment == nil { stop(); return }
        if globalMonitor == nil {
            let mask: NSEvent.EventTypeMask = [.mouseMoved,.leftMouseDragged,.leftMouseUp,.rightMouseUp,.otherMouseUp]
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching:mask) { [weak self] in self?.mouseEvent($0) }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching:mask) { [weak self] event in self?.mouseEvent(event); return event }
        }
        scheduleSample()
    }
    private func mouseEvent(_ event: NSEvent) {
        guard !suspended else { return }
        switch event.type {
        case .leftMouseDragged:
            // Even a drag shorter than one frame must wait for fresh geometry.
            wasInteracting = true; awaitingGeometry.formUnion(windows.keys)
            scheduleSample(after:0.25)
        case .leftMouseUp: scheduleSample(after:0.21)
        case .mouseMoved:
            // Coalesce high-rate events before querying screens or button state.
            let remaining = lastTick + 1.0/60 - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { tick() }
            else if settings.showDelay == 0,edgeOwner == nil,consumedSegment == nil,!wasInteracting,
                    let point = event.cgEvent?.location,windows.values.contains(where:{ $0.containsTrigger(point) && $0.allowsHover(topEnabled:settings.topEnabled) }) {
                // Don't throttle the first contact with a trigger. The event
                // is only a hint; never act on a stale event coordinate.
                tick(immediate:true)
            } else { scheduleSample(after:remaining) }
        default: tick()
        }
    }
    // One wake-up for the earliest outstanding deadline. An ordinary stationary
    // pointer owns no timer. Never drop the last move of a throttled burst.
    private func scheduleSample(after delay: TimeInterval = 0) {
        guard !suspended,!windows.isEmpty || consumedSegment != nil else { return }
        let due = ProcessInfo.processInfo.systemUptime + delay
        if timer != nil,nextSample <= due + 0.0005 { return }
        timer?.invalidate(); nextSample = due
        let value = Timer(fire:Date(timeIntervalSinceNow:delay),interval:0,repeats:false) { [weak self] _ in
            self?.timer = nil; self?.tick()
        }
        timer = value; RunLoop.main.add(value,forMode:.common)
    }
    private func tick(immediate: Bool = false) {
        guard !suspended else { return }
        let pointer = mouseInAX()
        if consumedSegment?.containsTrigger(pointer) == false { consumedSegment = nil }
        if windows.isEmpty {
            if consumedSegment == nil { stop() }
            return
        }
        let corner = SystemInterface.isHotCorner(pointer)
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = lastTick + 1.0/60 - now
        if !immediate,!corner,remaining > 0 { scheduleSample(after:remaining); return }
        lastTick = now
        timer?.invalidate(); timer = nil
        if !corner,interactionProvider() {
            wasInteracting = true
            awaitingGeometry.formUnion(windows.keys)
            scheduleSample(after:max(0.1,PointerInteraction.releaseDelay))
            return
        }
        if !corner,wasInteracting {
            wasInteracting = false
            geometryAfter = now
            onInteractionEnded?() // Read fresh AX frames before any leave decision.
        }
        // Use local geometry first. Ordinary moves outside any active gesture
        // need neither a Dock query nor a list of all on-screen windows.
        let frontPID = foregroundProvider()
        var checkOverlay = false
        var passive = false
        for (id,window) in windows where !awaitingGeometry.contains(id) && window.allowsHover(topEnabled:settings.topEnabled) {
            guard let tracker = trackers[id] else { continue }
            if window.containsTrigger(pointer) {
                if consumedSegment == nil && !tracker.rearm && !tracker.fired { checkOverlay = true }
            } else if !window.requiresRecall {
                if window.containsOpenArea(pointer) {
                    if tracker.outsideSince != nil || (window.frame.contains(pointer) &&
                        (tracker.fired || (!tracker.entered && !window.isBackground(frontPID:frontPID)))) { checkOverlay = true }
                } else {
                    if tracker.entered && !tracker.fired { checkOverlay = true }
                    if window.onCurrentSpace,window.edge == .top,settings.topHideMode == .appHide,window.pid != nil {
                        passive = true
                    }
                }
            }
        }
        // A sibling can start a visit on its own. Limit only passive searches;
        // leaving an active visit always uses fresh z-order without waiting.
        if passive && !checkOverlay {
            let wait = lastPassiveScan + 0.1 - now
            if wait > 0 { scheduleSample(after:wait) } else { checkOverlay = true }
        }
        let needsList = !corner && checkOverlay
        let scene = needsList ? ApplicationHoverArea.visibleWindows() : nil
        if needsList { lastPassiveScan = now }
        if corner || (needsList && (scene.map { SystemInterface.isPresented(in:$0) } ?? true)) {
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
        var deadline: TimeInterval?
        for id in bindingOrder {
            guard let window = windows[id],!awaitingGeometry.contains(id),var tracker = trackers[id] else { continue }
            // Disabling the experiment still permits recall of an owned hidden
            // window, but must never enqueue another top hide.
            guard window.allowsHover(topEnabled:settings.topEnabled) else { continue }
            if !window.requiresRecall,window.onCurrentSpace,window.edge == .top,settings.topHideMode == .appHide,
               let pid = window.pid,let scene,!window.containsOpenArea(pointer),!window.containsTrigger(pointer) {
                let inside = ApplicationHoverArea.contains(pointer,pid:pid,windows:scene)
                if inside != false {
                    // Unknown geometry must not hide an application. A real
                    // sibling also starts leave tracking without changing binding.
                    tracker.outsideSince = nil; tracker.fired = false
                    if inside == true { tracker.entered = true }
                    // A panel can close under a stationary pointer.
                    scheduleSample(after:0.35)
                    trackers[id] = tracker; continue
                }
            }
            let background = window.isBackground(frontPID:frontPID)
            var allowReveal = id == edgeOwner && consumedSegment == nil
            if allowReveal,window.edge != .top,window.requiresRecall || background,!tracker.rearm,!tracker.fired {
                // Pending reads preserve dwell time. A hit on the Dock resets
                // dwell without consuming the free sections of the same edge.
                guard let allowed = dockAllowsReveal(window,at:pointer,now:now) else {
                    tracker.outsideSince = nil; trackers[id] = tracker; continue
                }
                allowReveal = allowed
            }
            let intent = tracker.sample(pointer,window:window,now:now,showDelay:settings.showDelay,hideDelay:settings.hideDelay,background:background,
                                        allowReveal:allowReveal)
            trackers[id] = tracker
            if !tracker.fired {
                if let since = tracker.edgeSince,id == edgeOwner,consumedSegment == nil,window.requiresRecall || background {
                    deadline = min(deadline ?? .infinity,since + settings.showDelay)
                }
                if let since = tracker.outsideSince,tracker.entered {
                    deadline = min(deadline ?? .infinity,since + settings.hideDelay)
                }
            }
            if let intent {
                if intent { consumedSegment = window; pendingReveals.insert(id) }
                intents.append((id,intent))
            }
        }
        // While a delay is running, detect intervening system overlays, but
        // don't keep ticking after a gesture has fired or been cancelled.
        if let deadline { scheduleSample(after:min(0.15,max(0,deadline-ProcessInfo.processInfo.systemUptime))) }
        // Finish sampling before callbacks can change focus or window state.
        for (id,intent) in intents {
            let frame = windows[id]?.frame ?? .zero
            output("hover_intent",["binding":id.uuidString,"show":intent,"mouse_x":pointer.x,"mouse_y":pointer.y,
                "frame_x":frame.minX,"frame_y":frame.minY,"frame_width":frame.width,"frame_height":frame.height])
            onIntent?(id,intent)
        }
    }
}
