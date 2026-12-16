import AppKit
import SwiftUI

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var escape: () -> Void = {}
    override func cancelOperation(_ sender:Any?) { escape() }
}

private final class PickSurface: NSView {
    var highlight: CGRect? {
        didSet {
            guard oldValue != highlight else { return }
            if let oldValue { setNeedsDisplay(oldValue.insetBy(dx:-2,dy:-2)) }
            if let highlight { setNeedsDisplay(highlight.insetBy(dx:-2,dy:-2)) }
        }
    }
    var choose: (CGPoint,CGRect?,Bool) -> Void = { _,_,_ in }
    var allowsCrop = false
    private var anchor:CGPoint?
    private(set) var cropping = false
    override func mouseDown(with event:NSEvent) {
        anchor = window?.convertPoint(toScreen:event.locationInWindow)
        cropping = false
    }
    private func region(_ a:CGPoint,_ b:CGPoint) -> CGRect {
        CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
    }
    override func mouseDragged(with event:NSEvent) {
        guard allowsCrop, let anchor, let window else { return }
        let rect = region(anchor,window.convertPoint(toScreen:event.locationInWindow))
        guard cropping || max(rect.width,rect.height) > 5 else { return }
        cropping = true
        highlight = window.convertFromScreen(rect)
    }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseUp(with event:NSEvent) {
        guard let location = window?.convertPoint(toScreen:event.locationInWindow) else { return }
        let origin = anchor ?? location
        choose(origin,cropping ? region(origin,location) : nil,event.modifierFlags.contains(.shift))
        cropping = false
        anchor = nil
    }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    override func draw(_ dirtyRect:NSRect) {
        guard let rect = highlight, !rect.isEmpty else { return }
        let path = NSBezierPath(roundedRect:rect.insetBy(dx:1,dy:1),xRadius:6,yRadius:6)
        NSColor.controlAccentColor.withAlphaComponent(0.08).setFill(); path.fill()
        NSColor.controlAccentColor.setStroke(); path.lineWidth = 2; path.stroke()
    }
}

/// A session lives only from invocation to dismissal. Picking never sends input to the source window.
@MainActor final class ContextPicker: ObservableObject {
    private var panels: [PickerPanel] = []
    private var preview: PickerPanel?
    private var filePanel: NSOpenPanel?
    var fileDirectory = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first
    var choosingFile: Bool { filePanel != nil }
    private var composerHeight: CGFloat = 184
    private var timer: Timer?
    private var hoverTask: Task<Void,Never>?
    private var selectionTask: Task<Void,Never>?
    private var deliveryTask: Task<Void,Never>?
    private var keyMonitor: Any?
    private var lastPoint: CGPoint?
    private var generation = 0
    @Published private(set) var context: ScreenContext?
    private(set) var hovered: PickTarget?
    @Published var draft = ""
    @Published private(set) var messages: [SelectionMessage] = []
    @Published private(set) var destinations: [ConversationDestination] = []
    @Published private(set) var destination: ConversationDestination?
    @Published private(set) var localOnly = false
    enum Page { case agents, conversations, compose }
    @Published private(set) var page = Page.compose
    var choosing: Bool { page != .compose }
    @Published private(set) var earlierCaptures: [SelectionAttachment] = []
    var captures: [SelectionAttachment] { earlierCaptures + (context.map { [SelectionAttachment($0)] } ?? []) }
    func includeDetails(_ include:Bool, at index:Int) {
        guard !routing, captures.indices.contains(index) else { return }
        if earlierCaptures.indices.contains(index) {
            earlierCaptures[index].includeDetails = include
        } else {
            context?.includeDetails = include
        }
    }
    var canAdd: Bool { (context != nil || !earlierCaptures.isEmpty) && context?.imageStatus != "Capturing selection…" && !routing }
    private var adding = false
    @Published private(set) var provider = ""
    @Published var query = "" { didSet { highlighted = nil } }
    @Published var highlighted: Int?
    private var providerQueries: [String:String] = [:]
    private var groups: [String:[ConversationDestination]] = [:]
    var providers: [String] { groups.keys.sorted() }
    @Published private(set) var loadingRoutes = false
    @Published private(set) var routing = false
    @Published private(set) var feedback = ""
    var matches: [ConversationDestination] {
        let rows = groups[provider] ?? []
        return query.isEmpty ? rows : rows.filter { $0.matches(query) }
    }
    func selectProvider(_ name:String) {
        guard groups[name] != nil else { return }
        page = .conversations
        preview?.setFrame(previewFrame(),display:true)
        highlighted = nil
        guard name != provider else { return }
        providerQueries[provider] = query
        provider = name
        query = providerQueries[name] ?? ""
    }
    func chooseDestination() {
        guard preview != nil, !routing, !choosing else { return }
        page = .agents
        highlighted = nil
        preview?.setFrame(previewFrame(),display:true)
        guard !loadingRoutes else { return }
        loadingRoutes = true
        let token = generation
        Task {
            let recent = await Task.detached(priority:.userInitiated) { ConversationRouter.recent() }.value
            guard token == generation else { return }
            destinations = recent
            groups = Dictionary(grouping:recent,by:\.provider)
            if groups[provider] == nil { provider = ""; query = ""; if page == .conversations { page = .agents } }
            loadingRoutes = false
        }
    }
    func clearDestination() {
        guard !routing else { return }
        destination = nil; localOnly = false; page = .compose; feedback = ""; highlighted = nil
        preview?.setFrame(previewFrame(),display:true)
    }
    func finishChoosing(_ value: ConversationDestination?) {
        localOnly = value == nil
        destination = value; page = .compose; feedback = ""
        preview?.setFrame(previewFrame(),display:true)
    }
    func cancelOrClose() {
        if adding {
            selectionTask?.cancel(); selectionTask = nil
            stopPicking()
            adding = false
            preview?.makeKeyAndOrderFront(nil)
        } else if page == .conversations { page = .agents; highlighted = nil; preview?.setFrame(previewFrame(),display:true) }
        else if page == .agents { page = .compose; preview?.setFrame(previewFrame(),display:true) }
        else if let destination, !routing { chooseDestination(); selectProvider(destination.provider) }
        else { close() }
    }
    private var anchor = CGPoint.zero
    private var sourceApp: NSRunningApplication?
    var canSubmit: Bool {
        guard canAdd, !choosing else { return false }
        return !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (destination != nil && feedback.isEmpty)
    }
    func send(to value:ConversationDestination) {
        guard canAdd, choosing else { return }
        finishChoosing(value)
        submit()
    }
    func submit() {
        guard canSubmit else { return }
        if destination == nil && !localOnly { chooseDestination(); return }
        let attachments = captures, input = draft
        guard let destination else {
            messages.append(SelectionMessage(text:input,attachments:attachments))
            draft = ""
            preview?.setFrame(previewFrame(),display:true)
            return
        }
        let token = generation
        routing = true; feedback = ""
        if destination.queues {
            Task {
                let result = await Task.detached(priority:.userInitiated) {
                    Result { try ConversationRouter.queue(destination,input:input,captures:attachments) }
                }.value
                guard token == generation else { return }
                switch result {
                case .success:
                    draft = ""
                    feedback = "Queued in " + destination.title
                    if let url = destination.chat.agent.url, let app = TrustedProviders.app(destination.chat.agent.bundle) {
                        do {
                            _ = try await NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init())
                            if token == generation { close(restore:false) }
                        } catch {
                            if token == generation { feedback = "Message queued. Couldn’t open " + destination.title }
                        }
                    }
                case .failure(let error): feedback = error.localizedDescription
                }
                if token == generation { routing = false }
            }
        } else if destination.chat.claudeRecord != nil {
            deliveryTask = Task {
                do {
                    try await ClaudeDelivery.send(destination,input:input,captures:attachments)
                    guard token == generation else { return }
                    draft = ""; feedback = "Sent to " + destination.title
                } catch {
                    guard token == generation else { return }
                    feedback = error.localizedDescription
                }
                routing = false
                deliveryTask = nil
            }
        } else {
            do {
                try ConversationRouter.validate(input,attachments)
            } catch {
                routing = false; feedback = error.localizedDescription; return
            }
            let message = ConversationRouter.message(input,attachments)
            guard message.utf8.count <= AttachmentLimits.messageBytes else {
                routing = false; feedback = ConversationRouter.messageTooLarge.localizedDescription; return
            }
            guard let url = destination.chat.agent.url, let appURL = TrustedProviders.app(destination.chat.agent.bundle) else {
                routing = false; feedback = destination.provider + " is unavailable."; return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(message,forType:.string) else {
                routing = false; feedback = "Couldn’t copy the message."; return
            }
            NSWorkspace.shared.open([url],withApplicationAt:appURL,configuration:.init()) { app,_ in
                Task { @MainActor in
                    guard token == self.generation else { return }
                    self.routing = false
                    self.feedback = app == nil ? "Couldn’t open the conversation. Message copied." : "Message copied. Paste in " + destination.provider + "."
                }
            }
        }
    }
    var ended: () -> Void = {}
    var tearOff: ((PickTarget,CGRect) -> Void)?
    private var lastShift = false
    func routeCanvas(_ attachment:SelectionAttachment) {
        guard !active else { return }
        generation += 1
        earlierCaptures = [attachment]
        installPickerKeys()
        showPreview(at:NSEvent.mouseLocation)
        chooseDestination()
    }
    var active: Bool { filePanel != nil || !panels.isEmpty || preview != nil || selectionTask != nil }
    var onlyOwner: pid_t?
    private static func flip(_ rect:CGRect) -> CGRect {
        CGRect(x:rect.minX,y:CGDisplayBounds(CGMainDisplayID()).height-rect.maxY,width:rect.width,height:rect.height)
    }
    private func panel(_ rect:NSRect, acceptsTyping:Bool = false) -> PickerPanel {
        let style:NSWindow.StyleMask = acceptsTyping ? [.borderless] : [.borderless,.nonactivatingPanel]
        let p = PickerPanel(contentRect:rect,styleMask:style,backing:.buffered,defer:false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        p.appearance = NSAppearance(named:.aqua)
        p.escape = { [weak self] in self?.cancelOrClose() }
        return p
    }
    func start() {
        guard !active else { return }
        generation += 1
        beginPicking()
    }
    func addContext() {
        guard canAdd, !adding, selectionTask == nil, let preview else { return }
        adding = true
        preview.orderOut(nil)
        beginPicking()
    }
    func chooseFile() {
        guard filePanel == nil, !routing, selectionTask == nil else { return }
        let wasPicking = !panels.isEmpty
        let point = NSEvent.mouseLocation
        let token = generation
        let dialog = NSOpenPanel()
        dialog.prompt = "Attach"
        dialog.canChooseDirectories = false
        dialog.allowsMultipleSelection = true
        dialog.directoryURL = fileDirectory
        let first = preview == nil
        if wasPicking { stopPicking() }
        if first { showPreview(at:point) }
        guard let host = preview else { return }
        host.makeKeyAndOrderFront(nil)
        filePanel = dialog
        NSApp.activate(ignoringOtherApps:true)
        let didChoose: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, self.generation == token else { return }
            if response == .OK {
                do {
                    let files = try dialog.urls.map { try SelectionAttachment(file:$0) }
                    if let captured = self.context {
                        self.earlierCaptures.append(SelectionAttachment(captured))
                        self.context = nil
                    }
                    self.earlierCaptures += files
                    self.feedback = ""
                    self.adding = false
                } catch {
                    let alert = NSAlert(error:error)
                    alert.runModal()
                }
            }
            self.filePanel = nil
            if first && !self.captures.isEmpty {
                self.chooseDestination()
            } else if wasPicking && (first || self.adding) {
                host.orderOut(nil)
                if first { host.contentView = nil; self.preview = nil }
                self.beginPicking()
            } else {
                DispatchQueue.main.async {
                    guard token == self.generation else { return }
                    NSApp.activate(ignoringOtherApps:true)
                    self.preview?.makeKeyAndOrderFront(nil)
                }
            }
        }
        dialog.beginSheetModal(for:host,completionHandler:didChoose)
    }

    private func beginPicking() {
        for screen in NSScreen.screens {
            let p = panel(screen.frame)
            p.hasShadow = false
            // A tiny nonzero alpha on the surface makes the clear area hit-testable by WindowServer.
            p.backgroundColor = NSColor.white.withAlphaComponent(0.005)
            let surface = PickSurface(frame:NSRect(origin:.zero,size:screen.frame.size))
            let floating = tearOff != nil && !adding
            surface.allowsCrop = floating
            surface.choose = { [weak self] point,crop,shift in
                if floating && !shift { self?.pickLive(point,crop:crop) }
                else { self?.select(point) }
            }
            let hint = floating ? "Click to tear off   ·   Drag to crop   ·   ⇧ Click for agents" : "Click to select   ·   Esc to cancel"
            let guide = NSHostingView(rootView:HStack(spacing:8) {
                Image(nsImage:NSImage(named:"AsideSwiftMenu") ?? NSImage()).resizable().frame(width:17,height:17)
                Text(hint).font(.system(size:12,weight:.medium))
                Divider().frame(height:14)
                Button("Choose file…  ⌘O",action:self.chooseFile).buttonStyle(.plain)
            }.padding(.horizontal,14).padding(.vertical,8).glass(18))
            let size = guide.fittingSize
            guide.frame = NSRect(x:surface.bounds.midX-size.width/2,y:screen.visibleFrame.minY-screen.frame.minY+18,width:size.width,height:size.height)
            surface.addSubview(guide)
            p.contentView = surface
            panels.append(p)
            p.orderFrontRegardless()
        }
        let underPointer = panels.first { $0.frame.contains(NSEvent.mouseLocation) }
        (underPointer ?? panels.first)?.makeKey()
        if keyMonitor == nil { installPickerKeys() }
        let clock = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(clock,forMode:.common)
        timer = clock
        poll()
    }
    private func installPickerKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else { return event }
            if self.choosingFile { return event }
            if event.keyCode == 31 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                self.chooseFile(); return nil
            }
            if event.keyCode == 53 { self.cancelOrClose(); return nil }
            if self.adding { return event }
            if event.keyCode == 40 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                self.chooseDestination(); return nil
            }
            let commandOnly = event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command
            if event.keyCode == 51, commandOnly, self.destination != nil || self.localOnly {
                self.clearDestination(); return nil
            }
            if self.page == .compose, self.preview?.isKeyWindow == true, [36,76].contains(event.keyCode),
               event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty,
               (self.preview?.firstResponder as? NSTextView)?.hasMarkedText() != true,
               self.canSubmit {
                self.submit()
                return nil
            }
            if self.choosing {
                let digits: [UInt16] = [18,19,20,21,23,22,26,28,25]
                if commandOnly, let index = digits.firstIndex(of:event.keyCode), self.providers.indices.contains(index) {
                    self.selectProvider(self.providers[index]); return nil
                }
                if event.keyCode == 37 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                    self.finishChoosing(nil); return nil
                }
                let agents = self.page == .agents
                let rows = agents ? [] : self.matches
                let count = agents ? self.providers.count : rows.count
                switch event.keyCode {
                case 125: if count > 0 { self.highlighted = min((self.highlighted ?? -1)+1,count-1) }; return nil
                case 126: if count > 0 { self.highlighted = max((self.highlighted ?? 1)-1,0) }; return nil
                case 36,76:
                    if agents, let i = self.highlighted, self.providers.indices.contains(i) { self.selectProvider(self.providers[i]) }
                    else if let i = self.highlighted, rows.indices.contains(i) {
                        if commandOnly { self.send(to:rows[i]) } else { self.finishChoosing(rows[i]) }
                    }
                    else if !self.query.isEmpty, rows.count == 1 { self.finishChoosing(rows[0]) }
                    return nil
                default: break
                }
            }
            return event
        }
    }
    private func poll() {
        let point = NSEvent.mouseLocation
        let shift = NSEvent.modifierFlags.contains(.shift)
        guard hoverTask == nil, lastPoint != point || shift != lastShift,
              !panels.contains(where:{ ($0.contentView as? PickSurface)?.cropping == true }) else { return }
        lastShift = shift
        let live = tearOff != nil && !adding && !shift
        lastPoint = point
        let q = Self.flip(CGRect(origin:point,size:.zero)).origin, owner = onlyOwner, token = generation
        hoverTask = Task {
            let (hit,area) = await Task.detached(priority:.userInitiated) {
                let hit = ScreenInspector.target(at:q,onlyOwner:owner)
                return (hit,hit.map { live ? ScreenInspector.pane($0) : $0.frame })
            }.value
            guard !Task.isCancelled, generation == token else { return }
            hoverTask = nil
            guard abs(point.x-NSEvent.mouseLocation.x)+abs(point.y-NSEvent.mouseLocation.y) < 6 else { return }
            hovered = hit
            for p in panels {
                guard let surface = p.contentView as? PickSurface, !surface.cropping else { continue }
                surface.highlight = area.map { p.convertFromScreen(Self.flip($0)) }
            }
        }
    }
    private func stopPicking() {
        timer?.invalidate(); timer = nil
        hoverTask?.cancel(); hoverTask = nil
        lastPoint = nil; hovered = nil
        panels.forEach { $0.orderOut(nil) }; panels.removeAll()
    }
    private func pickLive(_ point:CGPoint,crop:CGRect?) {
        guard selectionTask == nil, let tearOff else { return }
        let q = Self.flip(CGRect(origin:point,size:.zero)).origin, owner = onlyOwner, token = generation
        let requested = crop.map(Self.flip)
        selectionTask = Task {
            let result = await Task.detached(priority:.userInitiated) { () -> (PickTarget,CGRect)? in
                guard let hit = ScreenInspector.target(at:q,onlyOwner:owner) else { return nil }
                let rect = requested?.intersection(hit.windowFrame) ?? ScreenInspector.pane(hit)
                return (hit,rect)
            }.value
            guard !Task.isCancelled, token == generation else { return }
            guard let (hit,rect) = result else { selectionTask = nil; lastPoint = nil; return }
            close(restore:false)
            tearOff(hit,rect)
        }
    }
    private func select(_ point:CGPoint) {
        guard selectionTask == nil else { return }
        let q = Self.flip(CGRect(origin:point,size:.zero)).origin, token = generation, owner = onlyOwner
        selectionTask = Task {
            let result = await Task.detached(priority:.userInitiated) { () -> ScreenContext? in
                guard let hit = ScreenInspector.target(at:q,onlyOwner:owner) else { return nil }
                return ScreenInspector.context(for:hit)
            }.value
            guard !Task.isCancelled, token == generation else { return }
            guard var result else { selectionTask = nil; return }
            stopPicking()
            guard !result.target.protected else {
                selectionTask = nil
                feedback = "Protected fields can’t be attached."
                if preview == nil { showPreview(at:point) }
                else { preview?.makeKeyAndOrderFront(nil) }
                adding = false
                return
            }
            let captureImage = CGPreflightScreenCaptureAccess()
            result.imageStatus = captureImage ? "Capturing selection…" : "Screenshot access required"
            if adding, let context { earlierCaptures.append(SelectionAttachment(context)); feedback = "" }
            context = result
            if adding {
                adding = false
                preview?.makeKeyAndOrderFront(nil)
            } else {
                showPreview(at:point)
                chooseDestination()
            }
            if captureImage {
                result.image = await ScreenInspector.snapshot(for:result.target)
                guard !Task.isCancelled, token == generation else { return }
                result.includeDetails = context?.includeDetails ?? false
                result.imageStatus = result.image == nil ? "Image unavailable for this window" : ""
                context = result

            }
            selectionTask = nil
        }
    }
    func fitComposer(_ measured:CGFloat) {
        guard page == .compose, messages.isEmpty || destination != nil else { return }
        let height = max(164,ceil(measured))
        guard height != composerHeight else { return }
        composerHeight = height
        preview?.setFrame(previewFrame(),display:true)
    }

    private func previewFrame() -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        let area = (screen?.visibleFrame ?? NSRect(x:0,y:0,width:800,height:600)).insetBy(dx:8,dy:8)
        let width = min(area.width, page == .compose ? 660 : min(1140,max(700,area.width * 0.78)))
        let height: CGFloat
        switch page {
        case .conversations: height = min(800,max(510,area.height * 0.78))
        case .agents: height = min(490,max(395,area.height * 0.50))
        case .compose: height = messages.isEmpty || destination != nil ? composerHeight : min(480,max(350,area.height * 0.48))
        }
        let visibleHeight = min(height,area.height)
        return NSRect(x:area.midX-width/2,y:area.midY-visibleHeight/2,width:width,height:visibleHeight)

    }
    private func showPreview(at point:CGPoint) {
        anchor = point
        sourceApp = NSWorkspace.shared.frontmostApplication
        let chat = panel(previewFrame(),acceptsTyping:true)
        chat.hasShadow = true
        chat.title = "Aside selection chat"
        let host = NSHostingView(rootView:SelectionChat(picker:self))
        host.sizingOptions = []
        chat.contentView = host
        preview = chat
        NSApp.activate(ignoringOtherApps:true)
        chat.makeKeyAndOrderFront(nil)
    }
    func enableImage() {
        if !CGRequestScreenCaptureAccess(), let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    func close(restore:Bool = true) {
        guard active else { return }
        generation += 1
        filePanel?.cancel(nil); filePanel = nil
        selectionTask?.cancel(); selectionTask = nil
        deliveryTask?.cancel(); deliveryTask = nil
        stopPicking()
        let restoreFocus = restore && preview != nil && NSApp.isActive
        preview?.orderOut(nil); preview?.contentView = nil; preview = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        context = nil; earlierCaptures = []; adding = false; localOnly = false; draft = ""; messages = []; feedback = ""; destination = nil
        providerQueries = [:]; groups = [:]; provider = ""; query = ""
        page = .compose; destinations = []; routing = false; loadingRoutes = false
        if restoreFocus { sourceApp?.activate(options:[]) }
        sourceApp = nil
        ended()
    }
}
