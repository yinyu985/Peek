import AppKit
import ApplicationServices

func output(_ event: String,_ fields: [String:Any] = [:]) {
    DiagnosticLog.shared.record(event,fields)
}
final class Controller: NSObject,NSApplicationDelegate,NSMenuDelegate {
    let store = BindingStore()
    let hotkeys = GlobalShortcutManager()
    @MainActor private lazy var updates = UpdateChecker()
    let toggler = WindowController()
    let hover = HoverController()
    let dockPresence = DockPresenceController()
    var hoverWindows: [UUID:HoverWindow] = [:]
    private var hoverDiscoveryTimer: Timer?
    private var pendingDiscovery: Timer?
    private var displayFrames = NSScreen.screens.map(\.frame)
    private var startupRecoveryPending = true
    private var statusClickMonitor: Any?
    private var statusClick: (id: UUID,window: WindowIdentity,frame: CGRect)?
    private var pendingStatusClick: DispatchWorkItem?
    var mainWindow: MainWindowController!
    var item: NSStatusItem?
    private let statusMenu = NSMenu()
    var terminationPending = false
    var terminationApproved = false
    var terminateSignal: DispatchSourceSignal?
    func applicationDidFinishLaunching(_ notification: Notification) {
        store.appearance.apply()
        signal(SIGTERM,SIG_IGN)
        terminateSignal = DispatchSource.makeSignalSource(signal:SIGTERM,queue:.main)
        terminateSignal?.setEventHandler { NSApp.terminate(nil) }; terminateSignal?.resume()
        for binding in store.bindings where binding.windowTitle != nil { try? store.configure(binding.id,windowTitle:nil,changeWindow:true) }
        makeMainWindow()
        hotkeys.onPress = { [weak self] id in
            guard let self else { return }
            guard let binding = self.store.bindings.first(where:{$0.id == id}) else { return }
            self.toggler.toggle(binding)
        }
        toggler.bindingProvider = { [weak self] id in self?.store.bindings.first(where:{$0.id == id}) }
        toggler.animationSettings = store.hoverSettings
        hover.configure(store.bindings,settings:store.hoverSettings)
        hover.onInteractionEnded = { [weak self] in self?.refreshHoverTargets() }
        hover.onIntent = { [weak self] id,show in
            guard let self,let binding = self.store.bindings.first(where:{$0.id == id}) else { return }
            self.toggler.setVisible(show,binding:binding,window:self.hoverWindows[id]?.identity)
        }
        toggler.onWindowState = { [weak self] snapshot in
            guard let self,self.store.bindings.contains(where:{ !$0.isPaused && $0.id == snapshot.id && $0.selectedEdge == snapshot.edge }) else { return }
            self.hoverWindows[snapshot.id] = snapshot; self.hover.update(snapshot)
        }
        toggler.onWindowRemoved = { [weak self] id in
            self?.hoverWindows.removeValue(forKey:id); self?.hover.remove(id)
        }
        toggler.onBindingStatus = { [weak self] id,message,kind in self?.mainWindow.setBindingStatus(id,message,kind) }
        toggler.onPermissionNeeded = { [weak self] in self?.openWindow(); self?.mainWindow.showPermissionNeeded() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification,NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification,NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification,NSWorkspace.screensDidWakeNotification] {
            center.addObserver(self,selector:#selector(workspaceChanged(_:)),name:name,object:nil)
        }
        // A bound app may replace its window without activating or posting AX
        // notifications. Keep a slow fallback for that and for permission changes.
        let discovery = Timer(timeInterval:2,repeats:true) { [weak self] _ in self?.refreshHoverTargets() }
        discovery.tolerance = 0.25
        RunLoop.main.add(discovery,forMode:.common); hoverDiscoveryTimer = discovery
        refreshHoverTargets()
        statusClickMonitor = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.leftMouseUp,.rightMouseDown]) { [weak self] in self?.handleStatusClick($0) }
        hotkeys.reload(store.bindings); mainWindow.reload()
        let needsPermission = !AXIsProcessTrusted()
        if needsPermission { mainWindow.showPermissionNeeded() }
        rebuildMenus(); openWindow()
        // Ask once on first launch. Subsequent requests are initiated by the user.
        let promptKey = "AccessibilityPromptShown.v1"
        if needsPermission && !UserDefaults.standard.bool(forKey:promptKey) {
            UserDefaults.standard.set(true,forKey:promptKey)
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
        }
        updates.start()
        if toggler.recoveryReadFailed { mainWindow.showRecoveryAlert(toggler.recoveryWarning) }
        output("ready",["version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") ?? "unknown","build":Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") ?? "unknown","os":ProcessInfo.processInfo.operatingSystemVersionString,"pid":ProcessInfo.processInfo.processIdentifier,"bindings":store.bindings.count,"hotkey_errors":hotkeys.errors.count,"mode":"window edge","trusted":AXIsProcessTrusted(),"menu_bar_icon":store.menuBarIconVisible])
    }
    @MainActor private func makeMainWindow() {
        mainWindow = MainWindowController(store:store,hotkeys:hotkeys,updates:updates)
        mainWindow.onPrepareChange = { [weak self] id,completion in self?.toggler.forget(id,completion:completion) }
        mainWindow.onBindingRemoved = { [weak self] id in self?.toggler.detach(id) }
        mainWindow.onPauseChanged = { [weak self] binding in self?.toggler.pauseChanged(binding) }
        mainWindow.onBindingsChanged = { [weak self] in
            guard let self else { return }
            self.toggler.animationSettings = self.store.hoverSettings
            self.hover.configure(self.store.bindings,settings:self.store.hoverSettings)
            self.refreshHoverTargets()
        }
        mainWindow.onRecordingChanged = { [weak self] recording in self?.hover.suspended = recording }
        mainWindow.onMenuBarIconChanged = { [weak self] in self?.updateMenuBarIcon() }
        mainWindow.onLanguageChanged = { [weak self] in
            guard let self else { return }
            let frame = self.mainWindow.window?.frame
            let restoreKeyboardFocus = self.mainWindow.showsKeyboardFocus
            let statuses = self.mainWindow.bindingStatus
            self.mainWindow.close()
            self.makeMainWindow()
            if let frame { self.mainWindow.window?.setFrame(frame,display:false) }
            for (id,status) in statuses { self.mainWindow.setBindingStatus(id,status.message,status.kind) }
            self.mainWindow.showGeneral()
            self.rebuildMenus(); self.openWindow()
            if restoreKeyboardFocus {
                self.mainWindow.setShowsKeyboardFocus(true); self.mainWindow.focusLanguagePicker()
            }
        }
    }
    private func rebuildMenus() {
        let menu = NSMenu()
        menu.addItem(withTitle:L("打开 Peek"),action:#selector(openWindow),keyEquivalent:",").target = self
        menu.addItem(.separator()); menu.addItem(withTitle:L("退出 Peek"),action:#selector(quit),keyEquivalent:"q").target = self
        let mainMenu = NSMenu(); let root = NSMenuItem(); mainMenu.addItem(root); root.submenu = menu
        let fileMenu = NSMenu(title:L("文件"))
        let closeItem = fileMenu.addItem(withTitle:L("关闭窗口"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        closeItem.keyEquivalentModifierMask = .command
        let fileRoot = NSMenuItem(title:L("文件"),action:nil,keyEquivalent:""); fileRoot.submenu = fileMenu
        mainMenu.addItem(fileRoot)
        NSApp.mainMenu = mainMenu
        statusMenu.delegate = self
        updateMenuBarIcon()
        item?.button?.toolTip = L("Peek — 一个快捷键，唤回窗口。")
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let font = NSFont.menuFont(ofSize:0)
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes:[.font:font]).width) }
        let rows = store.bindings.map { binding in
            var name = binding.name
            if width(name) > 180 {
                repeat { name.removeLast() } while width(name + "…") > 180
                name += "…"
            }
            return (binding:binding,name:name,shortcut:binding.isPaused ? L("已暂停") : binding.shortcut?.title ?? L("仅悬停"))
        }
        // Keep the entire row a native menu command. The shortcut is display text only.
        let style = NSMutableParagraphStyle()
        let trailing = (rows.map { width($0.name) + width($0.shortcut) }.max() ?? 0) + 24
        style.tabStops = [NSTextTab(textAlignment:.right,location:trailing,options:[:])]
        for row in rows {
            let binding = row.binding
            let entry = menu.addItem(withTitle:binding.name,action:binding.isPaused ? nil : #selector(openBinding(_:)),keyEquivalent:"")
            entry.isEnabled = !binding.isPaused
            entry.target = self
            entry.representedObject = binding.id
            entry.attributedTitle = NSAttributedString(string:row.name + "\t" + row.shortcut,attributes:[.font:font,.paragraphStyle:style])
            entry.setAccessibilityLabel(L("{0}：{1}",binding.name,row.shortcut))
            let icon = NSWorkspace.shared.icon(forFile:binding.resolvedURL?.path ?? binding.path)
            icon.size = NSSize(width:16,height:16)
            entry.image = icon
        }
        if !rows.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle:L("打开 Peek"),action:#selector(openWindow),keyEquivalent:"").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle:L("退出 Peek"),action:#selector(quit),keyEquivalent:"").target = self
    }
    @objc private func openBinding(_ sender: NSMenuItem) {
        guard !terminationPending,let id = sender.representedObject as? UUID,
              let binding = store.bindings.first(where:{ $0.id == id }),!binding.isPaused else { return }
        toggler.revealFromMenu(binding)
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        let current = NSScreen.screens.map(\.frame)
        guard mainWindow != nil,!terminationPending,current != displayFrames else { return }
        displayFrames = current
        toggler.displaysChanged()
        hover.stop(); hoverWindows.removeAll()
        refreshHoverTargets()
    }
    @objc private func workspaceChanged(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           !store.bindings.contains(where:{ !$0.isPaused && $0.bundleID == app.bundleIdentifier }) { return }
        guard !terminationPending,pendingDiscovery == nil else { return }
        let timer = Timer(timeInterval:0.15,repeats:false) { [weak self] _ in
            self?.pendingDiscovery = nil
            self?.refreshHoverTargets()
        }
        pendingDiscovery = timer; RunLoop.main.add(timer,forMode:.common)
    }
    func refreshHoverTargets() {
        guard !terminationPending else { return }
        let granted = AXIsProcessTrusted()
        mainWindow.refreshPermission(granted)
        guard granted else { return }
        // The first grant can arrive after startup, even while settings are closed.
        if startupRecoveryPending {
            startupRecoveryPending = false
            toggler.restoreAll { success in
                if !success { output("recovery_deferred",["records_preserved":true]) }
            }
        }
        toggler.refreshHover(store.bindings)
    }
    private func handleStatusClick(_ event: NSEvent) {
        pendingStatusClick?.cancel()
        pendingStatusClick = nil
        guard !terminationPending,let point = event.cgEvent?.location,
              event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else { statusClick = nil; return }
        if event.type == .leftMouseUp {
            guard let click = statusClick else { return }
            statusClick = nil
            guard click.frame.contains(point) else { return }
            // Let WeChat finish its native click and Peek's drag guard settle.
            let work = DispatchWorkItem { [weak self] in
                guard let self,!self.terminationPending,let state = self.hoverWindows[click.id],
                      state.hidden,state.identity == click.window,
                      let binding = self.store.bindings.first(where:{ $0.id == click.id }) else { return }
                self.toggler.revealFromStatusItem(binding,window:click.window)
            }
            pendingStatusClick = work
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25,execute:work)
            return
        }
        statusClick = nil
        guard event.type == .leftMouseDown,let binding = store.bindings.first(where:{ !$0.isPaused && $0.bundleID == "com.tencent.xinWeChat" }),
              binding.selectedEdge != .top,let state = hoverWindows[binding.id],state.hidden,let window = state.identity,
              let screenTop = NSScreen.screens.first?.frame.maxY,
              NSScreen.screens.contains(where:{ screen in
                  let bar = CGRect(x:screen.frame.minX,y:screenTop-screen.frame.maxY,width:screen.frame.width,
                                   height:max(NSStatusBar.system.thickness,screen.safeAreaInsets.top))
                  return bar.contains(point)
              }) else { return }
        if let frame = menuExtraFrame(at:point,pid:window.pid) {
            statusClick = (binding.id,window,frame)
        }
    }
    private func menuExtraFrame(at point: CGPoint,pid: pid_t) -> CGRect? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
              let hit else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(hit,&owner) == .success,owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(hit,0.15)
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(hit,kAXSubroleAttribute as CFString,&role) == .success,
              role as? String == "AXMenuExtra" else { return nil }
        return axFrame(hit)
    }
    func updateMenuBarIcon() {
        if store.menuBarIconVisible {
            guard item == nil else { return }
            let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
            status.button?.image = PeekMark.image()
            status.button?.toolTip = L("Peek — 一个快捷键，唤回窗口。"); status.menu = statusMenu
            item = status
        } else if let existing = item {
            NSStatusBar.system.removeStatusItem(existing); item = nil
        }
        output("menu_bar_icon_changed",["visible":store.menuBarIconVisible])
    }
    @objc func openWindow() {
        guard let window = mainWindow?.window else { return }
        dockPresence.show(window)
        output("main_window_opened",["visible":true])
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationApproved { return .terminateNow }
        guard !terminationPending else { return .terminateCancel }
        terminationPending = true; hotkeys.suspend(); hover.stop()
        toggler.restoreForQuit { success in
            output("quit_ready",["recovery_saved":success])
            if !success {
                self.terminationPending = false; self.hotkeys.reload(self.store.bindings); self.hover.configure(self.store.bindings,settings:self.store.hoverSettings)
                for snapshot in self.hoverWindows.values { self.hover.update(snapshot) }
                self.openWindow(); self.mainWindow.showRecoveryAlert(L("窗口恢复记录无法保存，请检查磁盘空间后再退出。"))
            }
            if success { self.terminationApproved = true; NSApp.terminate(nil) }
        }
        return .terminateCancel
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication,hasVisibleWindows flag: Bool) -> Bool { guard mainWindow != nil else { return true }; openWindow(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { if let statusClickMonitor { NSEvent.removeMonitor(statusClickMonitor) }; pendingStatusClick?.cancel(); hotkeys.suspend(); output("app_quitting"); DiagnosticLog.shared.flush() }
}
signal(SIGPIPE,SIG_IGN)
// Peek keeps running with no window, so macOS state restoration has nothing to
// restore but still prompts after a forced quit. That prompt blocks
// applicationDidFinishLaunching and made a reopen crash on a nil mainWindow.
UserDefaults.standard.set(true,forKey:"ApplePersistenceIgnoreState")
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let controller = Controller(); app.delegate = controller; app.run()
