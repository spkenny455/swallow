import AppKit
import SwiftUI
import Carbon
import Combine
import UserNotifications

@MainActor final class Coordinator: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    #if SWALLOW_UI_TESTS
    let state = State(pinDefaults:CommandLine.arguments.contains(where:{ ["--verify-ui","--verify-pin-actions","--verify-swallow-rail","--verify-picker","--verify-canvas","--verify-canvas-input"].contains($0) }) ? UserDefaults(suiteName:"local.siderail.fixture.pins")! : .standard)
    #else
    let state = State(pinDefaults:.standard)
    #endif
    var setupWindow: NSWindow?
    private var agentBridge:CanvasAccessBridge?
    #if SWALLOW_RELEASE
    private var updates: SwallowUpdates?
    #endif
    let picker = ContextPicker()
    let tearOff = TearOff()
    private(set) var canvas: SwallowCanvas?
    var edgeRail: EdgeRail!
    private var edgeObservers = Set<AnyCancellable>()
    private var status: NSStatusItem!
    lazy var menuMark = menuIcon("SwallowMenu")
    private lazy var unreadMark = menuIcon("SwallowMark")

    private func menuIcon(_ name:String) -> NSImage? {
        guard let image = NSImage(named:name)?.copy() as? NSImage else { return nil }
        image.size = NSSize(width:19,height:19)
        image.isTemplate = true
        image.accessibilityDescription = "Swallow"
        return image
    }

    private func showUnread(_ count:Int) {
        status.button?.image = count == 0 ? menuMark : unreadMark
        status.button?.setAccessibilityLabel(count == 0 ? "Swallow" : (count == 1 ? "Swallow, 1 notification" : "Swallow, \(count) notifications"))
    }

    private var hotkey: EventHotKeyRef?
    private var agentRefresh: Timer?
    lazy var sideShortcut = RailShortcuts(
        onTap:{ [weak self] code in
            guard let self else { return }
            if self.canvas?.visible == true {
                self.edgeRail?.toggleOverCanvas()
                return
            }
            self.edgeRail?.guide?.lights.flash(.rail)
            if !self.picker.active {
                // Both Command keys must arm digits before the next event.
                self.edgeRail?.toggleFromKeyboard()
            } else if code == kVK_RightCommand {
                DispatchQueue.main.async { [weak self] in
                    self?.picker.close()
                    self?.edgeRail?.toggleFromKeyboard()
                }
            }
        },
        route:{ [weak self] key,global in
            guard let self else { return false }
            if case .guide = key, !self.picker.active {
                guard self.canvas?.visible == true || self.edgeRail?.isVisible == true || self.edgeRail?.guide != nil else { return false }
                DispatchQueue.main.async {
                    self.edgeRail.toggleGuide(canvas:self.canvas?.visible == true ? self.canvas?.frame : nil)
                    self.edgeRail.guide?.lights.flash(.shortcuts)
                }
                return true
            }
            if case .cancel = key, self.edgeRail?.guide != nil, !self.picker.active {
                self.edgeRail.closeGuide()
                return true
            }
            if case .canvas = key, !self.picker.active {
                guard self.canvas?.visible == true || self.edgeRail?.isVisible == true else { return false }
                self.edgeRail?.guide?.lights.flash(.canvas)
                DispatchQueue.main.async { self.toggleCanvas() }
                return true
            }
            if case .tab = key { return self.canvas?.handleTab() ?? false }
            if self.canvas?.visible == true {
                guard self.edgeRail?.acceptingCanvasKeys == true else { return false }
                if case .cancel = key {
                    self.edgeRail.hide()
                    return true
                }
                return self.edgeRail.handleKey(key,global:global)
            }
            if self.picker.active {
                if case .cancel = key {
                    DispatchQueue.main.async { self.picker.close() }
                    return true
                }
                return false
            }
            if self.edgeRail?.handleKey(key,global:global) == true { return true }
            if case .cancel = key { return self.tearOff.escape() }
            return false
        },
        outsideClick:{ [weak self] in self?.edgeRail?.releaseKeyboardOnOutsideClick() }
    )
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        sideShortcut.onNewInput = { [weak self] in self?.state.cancelPendingSwitch() }
        if CommandLine.arguments.contains("--access-report") {
            print("Accessibility trust: " + String(AXIsProcessTrusted()))
            print("Screen capture access: " + String(CGPreflightScreenCaptureAccess()))
            NSApp.terminate(nil)
            return
        }
    #if SWALLOW_RELEASE
        if AccessFlow.needsInstall(Bundle.main.bundleURL) {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Open Swallow from Applications"
            alert.informativeText = "Quit any older copy. Drag Swallow into Applications, eject the installer, then open Swallow from Applications to set up permissions."
            alert.addButton(withTitle: "Quit Swallow")
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
    #endif
    #if SWALLOW_UI_TESTS
        if CommandLine.arguments.contains("--verify-canvas-input") {
            Task { await verifyCanvasInput() }
            return
        }
        if CommandLine.arguments.contains("--verify-swallow-rail") {
            Task { await verifySwallowRail() }
            return
        }
        if CommandLine.arguments.contains("--verify-pin-actions") {
            Task { await verifyPinActions() }
            return
        }
    #endif
        picker.tearOff = { [weak self] target,rect in self?.tearOff.add(target,rect) }
        picker.ended = { [weak self] in self?.edgeRail?.show() }
        state.lastWorkingApp = NSWorkspace.shared.frontmostApplication
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = menuMark
        let menu = NSMenu()
        let openCanvas = menu.addItem(withTitle:"Canvas    ⌘ then C",action:#selector(toggleCanvas),keyEquivalent:"")
        openCanvas.target = self
        agentBridge=CanvasAccessBridge(menu:menu,defaults:.standard) { [weak self] in
            guard let self else { throw CocoaError(.userCancelled) }
            return try self.loadCanvas()
        }

        let show = menu.addItem(withTitle: "Tear Off    ⌥Space", action: #selector(toggle), keyEquivalent: "")
        show.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle:"Enable Desktop Notifications…",action:#selector(enableNotifications),keyEquivalent:"").target = self
        menu.addItem(withTitle:"Accessibility…",action:#selector(windowAccess),keyEquivalent:"").target = self
        menu.addItem(withTitle:"Screen Recording…",action:#selector(screenAccess),keyEquivalent:"").target = self
        menu.addItem(.separator())
    #if SWALLOW_RELEASE
        updates = SwallowUpdates(menu: menu)
        menu.addItem(.separator())
    #endif
        menu.addItem(withTitle: "Quit Swallow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    #if SWALLOW_UI_TESTS
        if CommandLine.arguments.contains("--verify-access-menu"), let agentBridge {
            verifyAccessMenu(menu,agentBridge)
            return
        }
    #endif
    #if SWALLOW_RELEASE && SWALLOW_UI_TESTS
        if CommandLine.arguments.contains("--verify-release-menu") {
            guard let actual = status.menu,
                  let manual = actual.item(withTitle: "Check for Updates…"),
                  let target = manual.target, let action = manual.action, target.responds(to: action),
                  let automatic = actual.item(withTitle: "Automatically Check for Updates"),
                  automatic.state == .off, let toggle = automatic.action, let owner = automatic.target,
                  NSApp.sendAction(toggle, to: owner, from: automatic), automatic.state == .on,
                  NSApp.sendAction(toggle, to: owner, from: automatic), automatic.state == .off
            else { exit(42) }
            print("PASS launched status menu, manual target, default off and both toggle directions")
            exit(0)
        }
    #endif

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr,
                  pressed.signature == 0x5352414C else { return OSStatus(eventNotHandledErr) }
            let coordinator = Unmanaged<Coordinator>.fromOpaque(context).takeUnretainedValue()
            let id = pressed.id
            Task { @MainActor in
                if id == 1 {
                    if coordinator.canvas?.visible != true { coordinator.edgeRail?.guide?.lights.flash(.tear) }
                    coordinator.toggle()
                }
            }
            return noErr
        }, 1, &spec, context, nil)
        let id = EventHotKeyID(signature: 0x5352414C, id: 1)
        state.hotkeyOK = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotkey) == noErr

        state.updateBadge = { [weak self] count in
            self?.showUnread(count)
        }
        UNUserNotificationCenter.current().delegate = self
    #if SWALLOW_UI_TESTS
        let verifying = CommandLine.arguments.contains("--verify-ui") || CommandLine.arguments.contains("--verify-canvas")
        let preferences = verifying ? UserDefaults(suiteName: "local.siderail.fixture.placement")! : .standard
    #else
        let preferences = UserDefaults.standard
    #endif
        edgeRail = EdgeRail(state:state,defaults:preferences,agentAccess:agentBridge?.access)
        edgeRail.detailsChanged = { [weak self] in
            guard let self else { return }
            if self.edgeRail.detailsVisible { self.state.refreshAgents() }
            self.updateAgentTimer()
        }
        state.$windows.combineLatest(state.$pins).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.edgeRail.update()
        }.store(in: &edgeObservers)
        state.$usage.combineLatest(state.$railNotifications,state.$returnWindow,state.$tripNotice).combineLatest(state.$finishedReadingUsage.removeDuplicates()).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.edgeRail.update()
        }.store(in: &edgeObservers)
        // Avoid leaving a live crop visible when the Mac changes users or sleeps.
        for event in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for:event)
                .receive(on:DispatchQueue.main).sink { [weak self] _ in
                    self?.tearOff.stop()
                }.store(in:&edgeObservers)
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.edgeRail.update() }.store(in: &edgeObservers)
        NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.activationPolicy == .regular {
                    self?.state.lastWorkingApp = app
                    self?.state.observeFocus(in:app)
                }
            }.store(in:&edgeObservers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main).sink { [weak self] _ in
                guard let self, self.edgeRail.isVisible else { return }
                self.state.refresh()
            }.store(in: &edgeObservers)
        state.refresh()
        state.refreshAgents()
        edgeRail.show()
        sideShortcut.start()
        windowRefresh = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.state.checkAccess(background:!self.edgeRail.detailsVisible)
                self.sideShortcut.start()
            }
        }
        windowRefresh?.tolerance = 1
        updateAgentTimer()
    #if !SWALLOW_UI_TESTS
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--request-") }) {
            checkSetup()
        }
    #endif
    #if SWALLOW_UI_TESTS
        if CommandLine.arguments.contains("--verify-picker") {
            Task { await verifyPicker() }
        }
        if CommandLine.arguments.contains("--verify-canvas") {
            Task { await verifyPicker() }
        }
    #endif
        if CommandLine.arguments.contains("--request-window-access") {
            print("Installed bundle Accessibility: " + String(AXIsProcessTrusted()))
            fflush(stdout)
            if !AXIsProcessTrusted() { state.enableWindowAccess() }
        }
        if CommandLine.arguments.contains("--request-screen-access"), !CGPreflightScreenCaptureAccess() {
            picker.enableImage()
        }
    #if SWALLOW_UI_TESTS
        if CommandLine.arguments.contains("--verify-ui") {
            DispatchQueue.main.asyncAfter(deadline: .now()+1) { self.verifyUI() }
        }
    #endif
    }

    private let access = AccessFlow()
    private var accessTimer: Timer?

    private func checkSetup() {
        let trusted = AXIsProcessTrusted()
        if trusted { sideShortcut.start() }
        let recording = CGPreflightScreenCaptureAccess()
        var prompt: AccessStep?
        access.refresh(accessibility: trusted, recording: recording, listener: sideShortcut.listening,
                       hotkey: state.hotkeyOK) { prompt = $0 }
        if access.step == .ready {
            accessTimer?.invalidate()
            accessTimer = nil
            setupWindow?.close()
            setupWindow = nil
            return
        }
        if setupWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Swallow"
            window.isReleasedWhenClosed = false
            let host = NSHostingController(rootView: AccessSetup(flow: access) { [weak self] step in
                if step == .recording { self?.screenAccess() } else { self?.windowAccess() }
            })
            window.contentViewController = host
            window.setContentSize(host.view.fittingSize)
            window.center()
            setupWindow = window
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            accessTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkSetup() }
            }
        }
        if prompt == .accessibility { state.enableWindowAccess() }
        if prompt == .recording { picker.enableImage() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if setupWindow != nil { checkSetup() }
    }

    private(set) var windowRefresh: Timer?
    private func updateAgentTimer() {
        agentRefresh?.invalidate()
        let visible = edgeRail?.detailsVisible == true
        state.observeBudgets(visible)
        guard visible || UserDefaults.standard.bool(forKey:"desktopNotifications") else { return }
        agentRefresh = Timer.scheduledTimer(withTimeInterval:30,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.state.refreshAgents() }
        }
        agentRefresh?.tolerance = 5
    }
    @objc private func windowAccess() { state.enableWindowAccess() }
    @objc private func screenAccess() {
        if CGPreflightScreenCaptureAccess() {
            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        } else { picker.enableImage() }
    }

    @objc private func enableNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.badge]) { [weak self] granted,_ in
            Task { @MainActor in
                UserDefaults.standard.set(granted,forKey:"desktopNotifications")
                self?.updateAgentTimer()
                if !granted, let url = URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private func loadCanvas() throws -> SwallowCanvas {
        if let canvas { return canvas }
        let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
    #if SWALLOW_UI_TESTS
        let path = (CommandLine.arguments.contains("--verify-canvas-input") || CommandLine.arguments.contains("--verify-canvas") || CommandLine.arguments.contains("--verify-access-menu"))
            ? FileManager.default.temporaryDirectory.appendingPathComponent("swallow-test-\(UUID())/Canvas.plist")
            : base.appendingPathComponent("Aside/Canvas.plist")
    #else
        let path = base.appendingPathComponent("Aside/Canvas.plist")
    #endif
        let pad = try SwallowCanvas(url:path)
        pad.board.onShortcut = { [weak self] action in self?.edgeRail.guide?.lights.flash(action) }
        edgeRail.beforeWindowSwitch = { [weak pad] in
            if pad?.visible == true { pad?.dismiss(restoreFocus:false) }
        }
        pad.onClose = { [weak self] in
            guard let rail = self?.edgeRail else { return }
            rail.closeGuide()
            if rail.isVisible { rail.hide() }
            rail.show()
        }
        canvas = pad
        return pad
    }

    @objc private func toggleCanvas() {
        if canvas?.visible == true { canvas?.dismiss(); return }
        guard !picker.active,
              let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        do {
            let pad = try loadCanvas()
            edgeRail.hide()
            pad.show(on:screen)
        } catch { NSAlert(error:error).runModal() }
    }

    @objc func toggle() {
        if picker.active { picker.close(); return }
        guard canvas?.visible != true else { return }
    #if !SWALLOW_UI_TESTS
        checkSetup()
        if let setupWindow {
            NSApp.activate()
            setupWindow.makeKeyAndOrderFront(nil)
            return
        }
    #endif
        edgeRail.hide()
        dismissGuideForPicker()
        picker.start()
    }

    private func dismissGuideForPicker() {
        if let guide = edgeRail.guide {
            // The picker must never target the guide itself.
            guide.ignoresMouseEvents = true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self,weak guide] in
                if self?.edgeRail.guide === guide { self?.edgeRail.closeGuide() }
            }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        let content = response.notification.request.content
        let id = content.userInfo["chatID"] as? String
        let status = content.userInfo["status"] as? String
        let activity = content.userInfo["activity"] as? Double
        let name = content.body
        Task { @MainActor in
            defer { completion() }
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, let id else { return }
            if let status, let activity {
                self.state.visit(AttentionItem(id:id,name:name,status:status,activity:activity))
            } else if let item = self.state.attention.first(where:{ $0.id == id }) {
                item.run()
            } else {
                // Older banners have only an ID. Open their thread without acknowledging a newer reply.
                self.state.visit(AttentionItem(id:id,name:name,status:"Legacy notification",activity:0))
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        tearOff.stop()
        canvas?.board.finishEditing()
        try? canvas?.session.flush()
        state.observeBudgets(false)
        agentRefresh?.invalidate()
        windowRefresh?.invalidate()
        sideShortcut.stop()
        if let hotkey { UnregisterEventHotKey(hotkey) }
    }
}

#if !SWALLOW_UI_TESTS
if CommandLine.arguments.contains(where:{ $0.hasPrefix("--verify-") }) {
    fputs("Interactive verifiers require a dedicated test build.\n",stderr)
    exit(2)
}
#endif
if ["canvas","--help"].contains(CommandLine.arguments.dropFirst().first ?? "") || URL(fileURLWithPath:CommandLine.arguments[0]).lastPathComponent == "swallow" {
    let first=CommandLine.arguments.dropFirst().first
    CanvasAccessBridge.run(Array(CommandLine.arguments.dropFirst(first == "canvas" ? 2 : 1)))
}
let app = NSApplication.shared
let coordinator = MainActor.assumeIsolated { Coordinator() }
app.delegate = coordinator
app.run()
withExtendedLifetime(coordinator) {}
