import AppKit
import SwiftUI
import Carbon
import Combine
import UserNotifications

@MainActor final class Coordinator: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    #if ASIDE_UI_TESTS
    let state = State(pinDefaults:CommandLine.arguments.contains(where:{ ["--verify-ui","--verify-pin-actions","--verify-aside-rail","--verify-picker","--verify-canvas"].contains($0) }) ? UserDefaults(suiteName:"local.siderail.fixture.pins")! : .standard)
    #else
    let state = State(pinDefaults:.standard)
    #endif
    private(set) var panel: RailPanel!
    let picker = ContextPicker()
    let tearOff = TearOff()
    private(set) var canvas: AsideCanvas?
    var edgeRail: EdgeRail!
    private var edgeObservers = Set<AnyCancellable>()
    private var status: NSStatusItem!
    lazy var menuMark: NSImage? = {
        guard let image = NSImage(named:"AsideSwiftMenu")?.copy() as? NSImage else { return nil }
        image.size = NSSize(width:19,height:19)
        image.isTemplate = true
        image.accessibilityDescription = "Aside"
        return image
    }()
    private var hotkey: EventHotKeyRef?
    private var agentRefresh: Timer?
    private var monitor: Any?
    lazy var sideShortcut = RailShortcuts(
        onTap:{ [weak self] code in
            guard let self else { return }
            guard self.canvas?.visible != true else { return }
            if code == kVK_Command {
                guard !self.picker.active else { return }
                self.edgeRail?.toggleFromKeyboard()
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.picker.close()
                    self?.edgeRail?.toggleFromKeyboard()
                }
            }
        },
        route:{ [weak self] key,global in
            guard let self else { return false }
            if case .canvas = key, !self.picker.active {
                guard self.canvas?.visible == true || self.edgeRail?.isVisible == true else { return false }
                DispatchQueue.main.async { self.toggleCanvas() }
                return true
            }
            if self.canvas?.visible == true { return false }
            if self.picker.choosingFile { return false }
            if self.picker.active {
                if case .cancel = key {
                    DispatchQueue.main.async { self.picker.cancelOrClose() }
                    return true
                }
                return false
            }
            if self.edgeRail?.handleKey(key,global:global) == true { return true }
            if case .cancel = key, self.panel == nil { return self.tearOff.escape() }
            return false
        },
        outsideClick:{ [weak self] in self?.edgeRail?.releaseKeyboardOnOutsideClick() }
    )
    private lazy var expandedKeyboard = ExpandedKeyboard { [weak self] in
        guard let self, self.panel?.isVisible == true else { return }
        self.dismiss(restore: self.panel.isKeyWindow && NSApp.isActive)
    }
    private var previousPresentation: NSApplication.PresentationOptions?
    private var previous: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    #if ASIDE_UI_TESTS
        if let i = CommandLine.arguments.firstIndex(of:"--verify-claude-receipt"), i+1 < CommandLine.arguments.count {
            let id = CommandLine.arguments[i+1]
            Task {
                do { try ClaudeDelivery.verifyFixtureReceipt(id); print("Verified the exact instruction, capture metadata and image count against the recorded Claude receipt."); exit(0) }
                catch { print(error.localizedDescription); exit(1) }
            }
            return
        }
    #endif
        if CommandLine.arguments.contains("--access-report") {
            print("Accessibility trust: " + String(AXIsProcessTrusted()))
            print("Screen capture access: " + String(CGPreflightScreenCaptureAccess()))
            NSApp.terminate(nil)
            return
        }
    #if ASIDE_UI_TESTS
        if CommandLine.arguments.contains("--verify-aside-rail") {
            Task { await verifyAsideRail() }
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
        state.reveal = { [weak self] in if self?.panel?.isVisible != true { self?.showRail() } }
        state.dismiss = { [weak self] in self?.dismiss(restore: true) }
        state.hide = { [weak self] in self?.dismiss(restore: false) }
        state.move = { [weak self] screen in
            self?.place(on: screen)
            // AppKit frame coordinates are bottom-up. Quartz uses top-down.
            if let top = NSScreen.screens.first?.frame.maxY {
                CGWarpMouseCursorPosition(CGPoint(x: screen.visibleFrame.midX, y: top - screen.visibleFrame.midY))
            }
            self?.state.notice = "On " + screen.localizedName
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = menuMark
        let menu = NSMenu()
        let openCanvas = menu.addItem(withTitle:"Canvas    ⌘ then C",action:#selector(toggleCanvas),keyEquivalent:"")
        openCanvas.target = self
        let show = menu.addItem(withTitle: "Tear Off    ⌥Space", action: #selector(toggle), keyEquivalent: "")
        show.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Aside", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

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
                if id == 1 { coordinator.toggle() }
            }
            return noErr
        }, 1, &spec, context, nil)
        let id = EventHotKeyID(signature: 0x5352414C, id: 1)
        state.hotkeyOK = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotkey) == noErr

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }
            return self.handle(event) ? nil : event
        }
        state.updateBadge = { [weak self] count in
            self?.status.button?.image = count == 0 ? self?.menuMark : NSImage(systemSymbolName:"bell.badge",accessibilityDescription:"\(count) notifications")
        }
        UNUserNotificationCenter.current().delegate = self
        state.notificationPreferenceChanged = { [weak self] in self?.updateAgentTimer() }
    #if ASIDE_UI_TESTS
        let verifying = CommandLine.arguments.contains("--verify-ui") || CommandLine.arguments.contains("--verify-canvas")
        let preferences = verifying ? UserDefaults(suiteName: "local.siderail.fixture.placement")! : .standard
    #else
        let preferences = UserDefaults.standard
    #endif
        edgeRail = EdgeRail(state: state, open: { [weak self] in self?.showRail() }, defaults: preferences)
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
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.edgeRail.update() }.store(in: &edgeObservers)
        NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.activationPolicy == .regular {
                    self?.state.lastWorkingApp = app
                    self?.state.recordFocus(in:app)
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
                self.state.checkAccess(background:self.panel == nil && !self.edgeRail.detailsVisible)
                self.sideShortcut.start()
            }
        }
        windowRefresh?.tolerance = 1
        updateAgentTimer()
    #if ASIDE_UI_TESTS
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
    #if ASIDE_UI_TESTS
        if CommandLine.arguments.contains("--verify-ui") {
            showRail()
            DispatchQueue.main.asyncAfter(deadline: .now()+1) { self.verifyUI() }
        }
    #endif
    }

    private(set) var windowRefresh: Timer?
    private func updateAgentTimer() {
        agentRefresh?.invalidate()
        let visible = panel?.isVisible == true || edgeRail?.detailsVisible == true
        state.observeBudgets(visible)
        guard visible || UserDefaults.standard.bool(forKey:"desktopNotifications") else { return }
        agentRefresh = Timer.scheduledTimer(withTimeInterval:30,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.state.refreshAgents() }
        }
        agentRefresh?.tolerance = 5
    }
    private func createPanel() {
        panel = RailPanel(contentRect: .init(x: 0, y: 0, width: 366, height: 620),
                          styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        panel.delegate = self
        panel.becomesKeyOnlyIfNeeded = false
        panel.title = "Aside"
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: Rail(s: state))
        host.wantsLayer = true
        host.sizingOptions = []
        // Keep the glass at the native window boundary so WindowServer can
        // sample the live desktop behind our transparent panel.
        let canvas = NSView()
        let surface: NSView
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 34
            glass.contentView = host
            surface = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.addSubview(host)
            surface = blur
        }
        canvas.addSubview(surface)
        surface.translatesAutoresizingMaskIntoConstraints = false
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 24),
            surface.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -24),
            surface.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 40),
            surface.bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -20),
            host.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            host.topAnchor.constraint(equalTo: surface.topAnchor),
            host.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        panel.contentView = canvas

    }
    func windowDidResignKey(_ notification: Notification) {
        guard let expanded = notification.object as? RailPanel else { return }
        // During a page or responder change AppKit can leave the app active
        // with no key window. Preserve keyboard navigation across that change.
        DispatchQueue.main.async { [weak self, weak expanded] in
            guard let self, let expanded, self.panel === expanded,
                  expanded.isVisible, NSApp.isActive, NSApp.keyWindow == nil else { return }
            expanded.makeKey()
        }
    }

    private func place(on screen: NSScreen) {
        panel.setFrame(screen.frame, display: true)
    }
    func showRail() {
        picker.close()
        edgeRail.hide()
        if panel == nil { createPanel() }
        let current = NSWorkspace.shared.frontmostApplication
        state.overviewOrigin = WindowTarget.foreground(in:current)
        previous = current?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : current
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main { place(on: screen) }
        state.selectPage(.navigate)
        state.loadCatalog()
        state.refresh()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        updateAgentTimer()
        state.refreshAgents()
        expandedKeyboard.start()
        protectExpandedKeyboard()
    }

    private func protectExpandedKeyboard() {
        if previousPresentation == nil {
            previousPresentation = NSApp.presentationOptions
            var options = NSApp.presentationOptions
            if !options.contains(.hideDock) { options.insert(.autoHideDock) }
            options.insert(.disableProcessSwitching)
            NSApp.presentationOptions = options
        }
    }
    func applicationDidResignActive(_ notification: Notification) {
        restorePresentation()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if panel?.isVisible == true { protectExpandedKeyboard() }
    }

    @objc private func toggleCanvas() {
        if canvas?.visible == true { canvas?.dismiss(); return }
        guard !picker.active, panel == nil,
              let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        do {
            if canvas == nil {
                let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
    #if ASIDE_UI_TESTS
                let path = CommandLine.arguments.contains("--verify-canvas")
                    ? FileManager.default.temporaryDirectory.appendingPathComponent("aside-test-\(UUID()).plist")
                    : base.appendingPathComponent("Aside/Canvas.plist")
    #else
                let path = base.appendingPathComponent("Aside/Canvas.plist")
    #endif
                let pad = try AsideCanvas(url:path)
                pad.onClose = { [weak self] in self?.edgeRail.show() }
                pad.board.handoff = { [weak self,weak pad] attachment in
                    guard let self, let pad else { return }
                    pad.dismiss()
                    guard !pad.visible else { return }
                    self.edgeRail.hide()
                    self.picker.routeCanvas(attachment)
                }
                canvas = pad
            }
            edgeRail.hide()
            canvas?.show(on:screen)
        } catch { NSAlert(error:error).runModal() }
    }

    @objc func toggle() {
        if picker.active { picker.close(); return }
        guard canvas?.visible != true else { return }
        if panel?.isVisible == true {
            dismiss(restore: panel?.isKeyWindow == true && NSApp.isActive)
            return
        }
        edgeRail.hide()
        picker.start()
    }
    func dismiss(restore: Bool) {
        expandedKeyboard.stop()
        state.stopFileSearch()
        state.pendingPin = nil
        restorePresentation()
        panel?.orderOut(nil)
        panel = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel == nil else { return }
            self.edgeRail.show()
        }
        updateAgentTimer()
        if restore { previous?.activate(options: []) }
        previous = nil
        state.overviewOrigin = nil
    }
    private func restorePresentation() {
        if let previousPresentation {
            NSApp.presentationOptions = previousPresentation
            self.previousPresentation = nil
        }
    }
    private func handle(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if e.keyCode == kVK_Space && mods.intersection([.option,.command,.control,.shift]) == [.option] {
            if !e.isARepeat { toggle() }
            return true
        }
        if e.keyCode == kVK_Tab && mods.contains(.command) { return true }
        let digits: [UInt16:Int] = [18:1,19:2,20:3,21:4,23:5,22:6,26:7,28:8,25:9,29:0]
        if let digit = digits[e.keyCode] {
            let flags = mods.intersection([.command,.shift,.option,.control])
            if flags == [.command] { state.openNumber(digit); return true }
            if state.page == .navigate {
                let rows = state.rows
                if flags == [.command,.shift], rows.indices.contains(state.selection) {
                    state.assign(rows[state.selection],slot:digit)
                    return true
                }

            }
        }
        if mods.contains(.command) {
            switch e.charactersIgnoringModifiers {
            case "o": state.selectPage(.navigate)
            case "g": state.selectPage(.agents)
            case "l": state.selectPage(.chat)
            case ",": state.selectPage(state.page == .settings ? .navigate : .settings)
            default: return false
            }
            return true
        }
        if e.keyCode == 53 {
            if state.page == .settings || state.choosingBundle != nil { state.selectPage(.navigate) }
            else { dismiss(restore:true) }
            return true
        }
        guard state.page == .agents || state.page == .navigate else { return false }
        let rows = state.rows
        switch e.keyCode {
        case 48:
            guard state.page == .navigate, !rows.isEmpty else { return false }
            state.selection = (state.selection + (mods.contains(.shift) ? rows.count-1 : 1)) % rows.count
        case 124 where !state.query.isEmpty, 123 where !state.query.isEmpty: return false
        case 124, 125: state.selection = min(max(0,rows.count-1),state.selection+1)
        case 123, 126: state.selection = max(0,state.selection-1)
        case 36, 76: if rows.indices.contains(state.selection) { state.open(rows[state.selection]) }
        default: return false
        }
        return true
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
        expandedKeyboard.stop()
        restorePresentation()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

#if !ASIDE_UI_TESTS
if CommandLine.arguments.contains(where:{ $0.hasPrefix("--verify-") }) {
    fputs("Interactive verifiers require a dedicated test build.\n",stderr)
    exit(2)
}
#endif
let app = NSApplication.shared
let coordinator = MainActor.assumeIsolated { Coordinator() }
app.delegate = coordinator
app.run()
withExtendedLifetime(coordinator) {}
