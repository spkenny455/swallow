import AppKit
import SwiftUI
import Carbon
import ApplicationServices
import UserNotifications

struct Entry: Identifiable {
    let id: String
    let name: String
    let detail: String
    let symbol: String
    var icon: NSImage? = nil
    var pin: Pin? = nil
    var element: AXUIElement? = nil
    var pairLabels: [(String,NSImage?)]? = nil
    let run: @MainActor () -> Void
}

@MainActor final class State: ObservableObject {
    @Published var windows: [Entry] = []
    @Published var scanningWindows = false
    private let pinDefaults: UserDefaults
    @Published var pins: [Int:Pin] {
        didSet { if let data = try? JSONEncoder().encode(pins) { pinDefaults.set(data,forKey:"destinationPins") } }
    }
    init(pinDefaults:UserDefaults = .standard) {
        self.pinDefaults = pinDefaults
        pins = pinDefaults.data(forKey:"destinationPins").flatMap { try? JSONDecoder().decode([Int:Pin].self,from:$0) } ?? [:]
    }
    var pendingPin: Int?
    var reopeningPins: [Int:Date] = [:]
    var pairRecall: Task<Void,Never>?
    var splitFrames: [AXUIElement:WindowSplit] = [:]
    var livePins: [Int:AXUIElement] = [:]
    @Published var attention: [Entry] = []
    @Published var railNotifications: [AttentionItem] = []
    @Published var returnWindow: WindowTarget?
    @Published var tripNotice = ""
    var lastWorkingApp: NSRunningApplication?
    private var openingConversation = false
    @Published var finishedReadingUsage = false
    @Published var usage: [String:[UsageWindow]] = [:]
    private let notificationStart: Double = {
        let key = "notificationStart"
        if let date = UserDefaults.standard.object(forKey:key) as? Date { return date.timeIntervalSince1970 }
        let date = Date()
        UserDefaults.standard.set(date,forKey:key)
        return date.timeIntervalSince1970
    }()
    private var acknowledged = UserDefaults.standard.dictionary(forKey:"acknowledgedEvents") as? [String:String] ?? [:]
    private var currentEvents: [String:String] = [:]
    var updateBadge: (Int) -> Void = { _ in }
    private var announced = UserDefaults.standard.dictionary(forKey:"announcedEvents") as? [String:String] ?? [:]
    @Published var windowAccess = false
    private var knownWindows: [WindowTarget] = []
    private var windowScan: Task<Void, Never>?
    @Published var hotkeyOK = true
    private var readTask: Task<Void, Never>?

    func acknowledge(_ id:String, event expected:String? = nil) {
        guard let event = expected ?? currentEvents[id], currentEvents[id] == nil || currentEvents[id] == event else { return }
        railNotifications.removeAll { $0.id == id && $0.status != "Needs input" && $0.eventID == event }
        acknowledged[id] = event
        UserDefaults.standard.set(acknowledged,forKey:"acknowledgedEvents")
        attention.removeAll { $0.id == id }
        updateBadge(attention.count)
    }

    func refresh(background:Bool = false) {
        let workspace = NSWorkspace.shared
        let running = workspace.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.bundleIdentifier != Bundle.main.bundleIdentifier }.sorted {
            ($0.localizedName ?? "") < ($1.localizedName ?? "")
        }
        // A periodic scan can reuse the same observed app set.
        if background, !running.isEmpty, running == observedApps {
            refreshWindows(for:running,background:true)
            return
        }
    #if SWALLOW_UI_TESTS
        let scanOwners = CommandLine.arguments.contains(where:{ ["--verify-ui","--verify-pin-actions","--verify-picker","--verify-canvas"].contains($0) }) ? running.filter { $0.bundleIdentifier == "local.siderail.windowfixture" } : running
    #else
        let scanOwners = running
    #endif
        refreshWindows(for: scanOwners)
    }

    func applicationIcon(_ id:String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:id) else { return nil }
        return NSWorkspace.shared.icon(forFile:url.path)
    }
    func budgetIcon(_ provider:BudgetProvider) -> NSImage? {
        for id in provider.appIDs {
            if let icon = applicationIcon(id) { return icon }
        }
        return nil
    }
    func visit(_ item:AttentionItem) {
        let agent = item.agent
        guard let link = agent.url, let app = TrustedProviders.app(agent.bundle) else {
            tripNotice = "Couldn’t open " + agent.name
            return
        }
        openConversation(item,link:link,app:app)
    }

    func openConversation(_ item:AttentionItem, link:URL, app:URL) {
        guard !openingConversation else { return }
        openingConversation = true
        tripNotice = ""
        let origin = returnWindow == nil ? (WindowTarget.foreground() ?? WindowTarget.foreground(in:lastWorkingApp)) : nil
        NSWorkspace.shared.open([link],withApplicationAt:app,configuration:NSWorkspace.OpenConfiguration()) { [weak self] _,error in
            Task { @MainActor in
                self?.finishVisit(item,origin:origin,success:error == nil)
            }
        }
    }

    private func finishVisit(_ item:AttentionItem, origin:WindowTarget?, success:Bool) {
        openingConversation = false
        guard success else {
            let message = "Couldn’t open " + item.agent.name
            tripNotice = message
            return
        }
        if returnWindow == nil, let origin { returnWindow = origin }
        acknowledge(item.id,event:item.eventID)
    }

    func returnFromConversation() {
        guard let target = returnWindow else { return }
        if target.restore() {
            returnWindow = nil
            tripNotice = ""
        } else {
            tripNotice = target.isAvailable ? "Couldn’t focus " + target.title : "That window has closed"
            if !target.isAvailable { returnWindow = nil }
        }
    }

    private var budgetTask: Task<Void,Never>?
    private var codexRefresh = CodexRefresh()
    private var lastBudgetRead = Date.distantPast

    // Only poll while a budget surface is visible. The small Desktop reports
    // are independent of notification scans and of the slower CLI request.
    func observeBudgets(_ visible:Bool, home:URL = FileManager.default.homeDirectoryForCurrentUser) {
        guard visible else {
            budgetTask?.cancel()
            budgetTask = nil
            return
        }
        guard budgetTask == nil else { return }
        let installed = BudgetProvider.allCases.filter { provider in
            provider.detected(home:home) { NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0) != nil }
        }
        budgetTask = Task { [self] in
            var nextRolloutRead = Date.distantPast
            var local: [UsageWindow] = []
            while !Task.isCancelled {
                let reports = await Task.detached(priority:.utility) {
                    let claude = ClaudeUsage.read(base:home.appendingPathComponent("Library/Application Support/Claude"))
                    let grok = GrokStatus.read(home:home,usageOnly:true)
                    return (claude,grok.usage)
                }.value
                guard !Task.isCancelled else { return }
                if Date() >= nextRolloutRead {
                    local = await Task.detached(priority:.utility) {
                        AgentData.codexUsage(root:home.appendingPathComponent(".codex"))
                    }.value
                    nextRolloutRead = Date().addingTimeInterval(10)
                }
                guard !Task.isCancelled else { return }
                let now = Date()
                let codex = codexRefresh.readings(local:local,now:now).filter { ($0.resets ?? .distantPast) > now }
                let values: [BudgetProvider:[UsageWindow]] = [.claude:reports.0,.grok:reports.1,.openAI:codex]
                var detected: [String:[UsageWindow]] = [:]
                for provider in BudgetProvider.allCases where installed.contains(provider) || values[provider]?.isEmpty == false {
                    detected[provider.rawValue] = values[provider] ?? []
                }
                if usage != detected || detected.values.contains(where:{ windows in
                    let old = UsageWindow.overview(windows,now:lastBudgetRead)
                    let current = UsageWindow.overview(windows,now:now)
                    return old != current || old?.isLastKnown(at:lastBudgetRead) != current?.isLastKnown(at:now)
                        || old?.compactReset(now:lastBudgetRead) != current?.compactReset(now:now)
                }) {
                    usage = detected
                }
                lastBudgetRead = now
                if !finishedReadingUsage { finishedReadingUsage = true }
                if detected[BudgetProvider.openAI.rawValue] != nil, let executable = CodexQuota.codexExecutable,
                   codexRefresh.begin(local:local,now:now) {
                    checkCodex(executable)
                }
                try? await Task.sleep(nanoseconds:2_000_000_000)
            }
        }
    }

    private func checkCodex(_ executable:URL) {
        Task { [self] in
            let rows = await Task.detached(priority:.utility) {
                (try? CodexQuota.accountLimits(executable:executable)) ?? []
            }.value
            codexRefresh.finish(rows,now:Date())
            if rows.isEmpty { NSLog("Swallow: Codex account usage unavailable. Backing off before the next check.") }
        }
    }

    private var lastAgentRead = Date.distantPast
    func refreshAgents() {
        guard readTask == nil, Date().timeIntervalSince(lastAgentRead) >= 5 else { return }
        readTask = Task { [self] in
            defer { readTask = nil; lastAgentRead = Date() }
            let data = await Task.detached(priority: .utility) { AgentData.read() }.value
            guard !Task.isCancelled else { return }
            let candidates = (data.attention ?? []) + data.claude.chats + data.cursor + data.grok.chats
            let rail = AttentionItem.notifications(candidates,since:notificationStart,acknowledged:acknowledged,keepOpenRequests:true)
            if rail != railNotifications { railNotifications = rail }
            let pending = AttentionItem.notifications(candidates,since:notificationStart,acknowledged:acknowledged)
            currentEvents = Dictionary(pending.map { ($0.id,$0.eventID) },uniquingKeysWith: { first,_ in first })
            attention = pending.map { item in
                let detail = item.agent.name + " · " + (item.status == "Needs input" ? "Needs input" : "New reply")
                return Entry(id:item.id,name:item.name,detail:detail,symbol:"text.bubble") { [weak self] in
                    self?.visit(item)
                }
            }
            updateBadge(attention.count)
            guard UserDefaults.standard.bool(forKey:"desktopNotifications") else { return }
            for item in pending where item.allowsBanner && announced[item.id] != item.eventID {
                let content = UNMutableNotificationContent()
                content.title = item.agent.name + " · " + (item.status == "Needs input" ? "Needs input" : "New reply")
                content.body = "Open Swallow to see the conversation."
                content.userInfo = ["chatID":item.id,"status":item.status,"activity":item.activity]
                let event = item.eventID
                announced[item.id] = event
                let request = UNNotificationRequest(identifier:item.id,content:content,trigger:nil)
                do { try await UNUserNotificationCenter.current().add(request) }
                catch { if announced[item.id] == event { announced.removeValue(forKey:item.id) } }
            }
            UserDefaults.standard.set(announced,forKey:"announcedEvents")

        }
    }

    private var observers: [pid_t:AXObserver] = [:]
    private var ownerScans: [pid_t:Task<Void,Never>] = [:]
    private var revisions: [pid_t:Int] = [:]
    private var observedApps: [NSRunningApplication] = []
    private var focusRequest: Task<Void,Never>?
    func cancelPendingSwitch() {
        focusRequest?.cancel()
        focusRequest = nil
    }

    private var currentID: String?
    private var previousID: String?

    private var focusObservation: Task<Void,Never>?

    // AX notifications and background scans must not wait on the front app
    // inside the same run loop that passes normal keyboard input through.
    func observeFocus(in app:NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        guard let app, app.isActive, observers[app.processIdentifier] != nil else { return }
        focusObservation?.cancel()
        let pid = app.processIdentifier
        focusObservation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let element = await Task.detached(priority:.userInitiated) {
                WindowTarget.focusedElement(pid:pid)
            }.value
            guard !Task.isCancelled, app.isActive, let element else { return }
            _ = self?.rememberFocus(element)
        }
    }

    // Keep actual window identities, independent of title changes and pin order.
    @discardableResult
    func recordFocus(in app:NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> Entry? {
        guard let app, app.isActive, observers[app.processIdentifier] != nil,
              let element = WindowTarget.focusedElement(in:app) else { return nil }
        focusObservation?.cancel()
        return rememberFocus(element)
    }

    private func rememberFocus(_ element: AXUIElement) -> Entry? {
        guard let focused = windows.first(where:{ $0.element.map { CFEqual($0,element) } == true }) else { return nil }
        if currentID != focused.id {
            previousID = currentID
            currentID = focused.id
        }
        return focused
    }

    func goBack() {
        guard recordFocus() != nil, let previousID,
              let target = windows.first(where:{ $0.id == previousID }),
              let element = target.element, WindowSplit.frame(of:element) != nil else { return }
        open(target)
    }

    deinit {
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
        }
    }

    private func observeWindows(_ apps:[NSRunningApplication]) {
        observedApps = apps
        let live = Set(apps.map(\.processIdentifier))
        for pid in observers.keys.filter({ !live.contains($0) }) {
            if let observer = observers.removeValue(forKey:pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
            }
            ownerScans.removeValue(forKey:pid)?.cancel()
            revisions.removeValue(forKey:pid)
        }
        for pid in live where observers[pid] == nil {
            var observer: AXObserver?
            guard AXObserverCreate(pid,{ _,element,_,context in
                guard let context else { return }
                var owner: pid_t = 0
                guard AXUIElementGetPid(element,&owner) == .success else { return }
                let state = Unmanaged<State>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { state.windowCreated(owner) }
            },&observer) == .success, let observer else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.2)
            let context = Unmanaged.passUnretained(self).toOpaque()
            let created = AXObserverAddNotification(observer,app,kAXWindowCreatedNotification as CFString,context)
            let focused = AXObserverAddNotification(observer,app,kAXFocusedWindowChangedNotification as CFString,context)
            // Unsupported apps continue to use the periodic scan.
            if created == .success || focused == .success {
                CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
                observers[pid] = observer
            } else if created == .notificationUnsupported && focused == .notificationUnsupported {
                observers[pid] = observer
            }
        }
    }

    private func windowCreated(_ pid:pid_t) {
        guard let app = observedApps.first(where:{ $0.processIdentifier == pid }) else { return }
        observeFocus(in:app)
        ownerScans[pid]?.cancel()
        let known = knownWindows.filter { $0.owner == pid }
        let name = app.localizedName ?? ""
        ownerScans[pid] = Task {
            try? await Task.sleep(nanoseconds:40_000_000)
            guard !Task.isCancelled else { return }
            let scan = Task.detached(priority:.userInitiated) { WindowTarget.list(for:pid,appName:name,known:known) }
            let found = await withTaskCancellationHandler(operation:{ await scan.value },onCancel:{ scan.cancel() })
            guard !Task.isCancelled else { return }
            revisions[pid,default:0] += 1
            publishWindows(knownWindows.filter { $0.owner != pid } + found,running:observedApps)
            ownerScans.removeValue(forKey:pid)
        }
    }

    private var lastScan = Date.distantPast
    func checkAccess(background:Bool = false) {
        if AXIsProcessTrusted() != windowAccess { refresh() }
        else if windowAccess && !scanningWindows && Date().timeIntervalSince(lastScan) >= 5 {
            refresh(background:background)
        }
    }
    private func refreshWindows(for running: [NSRunningApplication],background:Bool = false) {
        windowScan?.cancel()
        windowAccess = AXIsProcessTrusted()
        observeWindows(windowAccess ? running : [])
        let atStart = revisions
        guard windowAccess else { scanningWindows = false; knownWindows = []; windows = []; return }
        lastScan = Date()
        scanningWindows = true
        let owners = running.map { ($0.processIdentifier, $0.localizedName ?? "") }
        let known = knownWindows
        windowScan = Task { [weak self] in
            let scan = Task.detached(priority: background ? .utility : .userInitiated) {
                await withTaskGroup(of: (Int,[WindowTarget]).self) { group in
                    for (index,owner) in owners.enumerated() {
                        group.addTask {
                            guard !Task.isCancelled else { return (index,[]) }
                            return (index,WindowTarget.list(for:owner.0,appName:owner.1,known:known))
                        }
                    }
                    // Completion order must never renumber the rail.
                    var lists = Array(repeating:[WindowTarget](),count:owners.count)
                    for await (index,windows) in group { lists[index] = windows }
                    return lists.flatMap { $0 }
                }
            }
            let targets = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            guard let self, !Task.isCancelled else { return }
            scanningWindows = false
            let changed = Set(revisions.keys.filter { self.revisions[$0] != atStart[$0] })
            publishWindows(targets.filter { !changed.contains($0.owner) } + knownWindows.filter { changed.contains($0.owner) },running:running)
            if let slot = pendingPin { pendingPin = nil; openPin(slot) }
        }
    }

    // AX round trips can wait hundreds of milliseconds. A slow destination
    // must not stall normal typing or win over a newer switch.
    private func raise(_ target:WindowTarget, owner:NSRunningApplication, id:String) {
        cancelPendingSwitch()
        let origin = NSWorkspace.shared.frontmostApplication?.processIdentifier
        func activate() {
            guard !owner.isActive else { return }
            NSApp.yieldActivation(to:owner)
            owner.unhide()
            owner.activate(options:[])
        }
        let pin = livePins.first { CFEqual($0.value,target.element) }?.key
        func unavailable(_ missing:Bool) {
            if (owner.isTerminated || missing), let key = pin ?? numbered.first(where:{ $0.entry.id == id })?.pinKey {
                pendingPin = key
            } else {
                reportWindowError("This window is unavailable.")
            }
            refresh()
        }
        // Split placement and restoration require ordered, synchronous raises.
        if splitFrames[target.element] != nil {
            guard !owner.isTerminated && target.prepare() else {
                unavailable(!target.isAvailable)
                return
            }
            activate()
            if !target.menuItem { AXUIElementPerformAction(target.element,kAXRaiseAction as CFString) }
            return
        }
        focusRequest = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority:.userInitiated) {
                await target.prepareSwitch()
            }
            let (prepared,missing) = await withTaskCancellationHandler(operation:{ await work.value },onCancel:{ work.cancel() })
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.focusRequest = nil } }
            let current = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard current == origin || current == target.owner else { return }
            guard prepared && !owner.isTerminated else {
                unavailable(missing)
                return
            }
            activate()
            if !target.menuItem && origin != target.owner {
                let raise = Task.detached(priority:.userInitiated) {
                    if !Task.isCancelled { _ = AXUIElementPerformAction(target.element,kAXRaiseAction as CFString) }
                }
                await withTaskCancellationHandler(operation:{ await raise.value },onCancel:{ raise.cancel() })
            }
        }
    }

    private func publishWindows(_ targets:[WindowTarget],running:[NSRunningApplication]) {
        // Preserve the existing actions only when their exact AX identities,
        // titles and documents still match. Pins and focus can change separately.
        if targets == knownWindows && windows.count == targets.count {
            observeFocus()
            refreshPinIdentities()
            pruneSplitFrames()
            return
        }
        knownWindows = targets
        let priorOrder = Dictionary(windows.enumerated().map { ($0.element.id,$0.offset) },uniquingKeysWith:min)
        var previousIDs: [AXUIElement:String] = [:]
        for window in windows {
            if let element = window.element { previousIDs[element] = window.id }
        }
        let owners = Dictionary(running.map { ($0.processIdentifier,$0) },uniquingKeysWith:{ first,_ in first })
        var ownerIcons: [pid_t:NSImage] = [:]
        let entries = targets.compactMap { target -> Entry? in
            guard let owner = owners[target.owner] else { return nil }
            let id = previousIDs[target.element] ?? "window-" + UUID().uuidString
            if ownerIcons[target.owner] == nil {
                ownerIcons[target.owner] = owner.icon ?? owner.bundleURL.map { NSWorkspace.shared.icon(forFile:$0.path) }
            }
            return Entry(id: id, name: target.title, detail: owner.localizedName ?? "Window", symbol: "macwindow", icon: ownerIcons[target.owner], pin: owner.bundleIdentifier.map { Pin(bundle: $0, appName: owner.localizedName ?? "App", title: target.rawTitle, document: target.document, appPath:owner.bundleURL?.path) }, element: target.element) { [weak self] in
                self?.raise(target, owner:owner, id:id)
            }
        }
        windows = entries.enumerated().sorted { a,b in
            (priorOrder[a.element.id] ?? priorOrder.count + a.offset) < (priorOrder[b.element.id] ?? priorOrder.count + b.offset)
        }.map(\.element)
        observeFocus()
        pruneSplitFrames()
        refreshPinIdentities()
    }

    private func pruneSplitFrames() {
        if !splitFrames.isEmpty {
            // A scan can temporarily omit a live window and recreate its rail row later.
            let listed = Set(windows.compactMap(\.element))
            splitFrames = splitFrames.filter { window,_ in
                if listed.contains(window) { return true }
                var role: CFTypeRef?
                return AXUIElementCopyAttributeValue(window,kAXRoleAttribute as CFString,&role) != .invalidUIElement
            }
        }
    }

    private var clearWindowError: DispatchWorkItem?
    func reportWindowError(_ message:String) {
        clearWindowError?.cancel()
        tripNotice = message
        let clear = DispatchWorkItem { [weak self] in
            if self?.tripNotice == message { self?.tripNotice = "" }
        }
        clearWindowError = clear
        DispatchQueue.main.asyncAfter(deadline:.now()+10,execute:clear)
    }

    func enableWindowAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

}

extension View {
    @ViewBuilder func glass(_ radius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}
