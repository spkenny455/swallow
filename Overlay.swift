import AppKit
import SwiftUI
import Carbon
import ApplicationServices
import UserNotifications

enum Page: String, CaseIterable { case navigate = "Overview", agents = "Agents", chat = "Chat", settings = "Settings" }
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
    @Published var page = Page.navigate
    @Published var query = "" { didSet { selection = 0; pendingPin = nil; updateFileSearch() } }
    @Published var selection = 0
    @Published var apps: [Entry] = []
    @Published var windows: [Entry] = []
    @Published var choosingBundle: String?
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
    var overviewOrigin: WindowTarget?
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
    var notificationPreferenceChanged: () -> Void = {}
    var updateBadge: (Int) -> Void = { _ in }
    private var announced = UserDefaults.standard.dictionary(forKey:"announcedEvents") as? [String:String] ?? [:]
    @Published var attentionAvailable = false
    @Published var windowAccess = false
    private var knownWindows: [WindowTarget] = []
    private var windowScan: Task<Void, Never>?
    @Published var displays: [Entry] = []
    @Published var agents: [Entry] = []
    @Published var quota = "Reading local usage…"
    @Published var draft = ""
    @Published var turns: [Turn] = []
    @Published var notice = ""
    @Published var hotkeyOK = true
    @Published var aliases = UserDefaults.standard.string(forKey: "aliases") ?? "" {
        didSet { UserDefaults.standard.set(aliases, forKey: "aliases") }
    }
    var reveal: () -> Void = {}
    var dismiss: () -> Void = {}
    var hide: () -> Void = {}
    var move: (NSScreen) -> Void = { _ in }
    private var readTask: Task<Void, Never>?
    let providers = [("com.openai.codex","Codex"),("com.anysphere.sand","Grok Bot"),("com.anthropic.claudefordesktop","Claude"),("com.todesktop.230313mzl4w4u92","Cursor")]

    private let fileSearch = FileSearch()
    @Published private(set) var fileRows: [Entry] = []
    @Published private(set) var searchingFiles = false

    func stopFileSearch() {
        fileSearch.stop()
        fileRows = []
        searchingFiles = false
    }

    private func updateFileSearch() {
        stopFileSearch()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard page == .navigate, choosingBundle == nil, !term.isEmpty, !windowMode else { return }
        searchingFiles = true
        fileSearch.find(term) { [weak self] urls, nameHits, finished in
            guard let self else { return }
            fileRows = urls.map { url in
                let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                return Entry(id: "file-" + url.path, name: url.lastPathComponent, detail: nameHits.contains(url) ? folder : "In document · " + folder, symbol: "doc") { [weak self] in
                    guard FileManager.default.fileExists(atPath: url.path), NSWorkspace.shared.open(url) else {
                        self?.notice = "Couldn’t open " + url.lastPathComponent
                        return
                    }
                    self?.hide()
                }
            }
            searchingFiles = !finished
        }
    }

    private var catalogStarted = false
    @Published private var installedApps: [Entry] = []
    var windowMode: Bool {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return text == "/window" || text.hasPrefix("/window ")
    }
    var rows: [Entry] {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let term = windowMode ? String(text.dropFirst(7)).trimmingCharacters(in:.whitespaces) : text
        var items: [Entry]
        if page == .agents { items = agents + attention }
        else if let choosingBundle { items = windows.filter { $0.pin?.bundle == choosingBundle } }
        else if windowMode { items = numbered.map(\.entry) }
        else {
            items = numbered.map(\.entry) + (displays.count > 1 ? displays : [])
            if !term.isEmpty {
                let running = Set(apps.compactMap { $0.pin?.bundle })
                items += apps + installedApps.filter { $0.pin.map { !running.contains($0.bundle) } ?? false }
            }
        }
        guard !term.isEmpty else { return items }
        let words = term.split(whereSeparator: { $0.isWhitespace })
        let matches = items.filter { item in words.allSatisfy { word in
            (item.name + " " + item.detail).localizedStandardContains(String(word))
        } }
        return matches + fileRows
    }
    private nonisolated static func applicationURLs() -> [URL] {
        let fm = FileManager.default
        let roots = ["/Applications","/System/Applications",NSHomeDirectory()+"/Applications"]
        var urls: [URL] = []
        for root in roots {
            guard let files = fm.enumerator(at:URL(fileURLWithPath:root),includingPropertiesForKeys:nil,options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { continue }
            for case let url as URL in files where url.pathExtension == "app" { urls.append(url); files.skipDescendants() }
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func loadCatalog() {
        guard !catalogStarted else { return }
        catalogStarted = true
        Task { [self] in
            let urls = await Task.detached(priority:.utility) { Self.applicationURLs() }.value
            var seen = Set<String>()
            installedApps = urls.compactMap { url in
                guard let id = Bundle(url:url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier, seen.insert(id).inserted else { return nil }
                let name = url.deletingPathExtension().lastPathComponent
                return Entry(id:"installed-"+id,name:name,detail:"Application",symbol:"app",pin:Pin(bundle:id,appName:name,appPath:url.path)) { [weak self] in
                    self?.hide()
                    NSWorkspace.shared.openApplication(at:url,configuration:NSWorkspace.OpenConfiguration())
                }
            }
        }
    }
    func selectPage(_ new: Page) { page = new; query = ""; notice = ""; choosingBundle = nil }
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
        // The fallback timer only needs to refresh window identities when
        // the same processes are running. Full search refreshes its catalog on open.
        if background, !running.isEmpty, running == observedApps {
            refreshWindows(for:running,background:true)
            return
        }
        apps = running.map { app in
            Entry(id: "app-\(app.processIdentifier)", name: app.localizedName ?? "Application", detail: "Running app", symbol: "app", icon: app.icon, pin: app.bundleIdentifier.map { Pin(bundle:$0, appName: app.localizedName ?? "App", appPath:app.bundleURL?.path) }) { [weak self] in
                NSApp.yieldActivation(to: app)
                self?.hide()
                app.unhide()
                app.activate(options: [])
            }
        }
    #if ASIDE_UI_TESTS
        let scanOwners = CommandLine.arguments.contains(where:{ ["--verify-ui","--verify-pin-actions","--verify-picker","--verify-canvas"].contains($0) }) ? running.filter { $0.bundleIdentifier == "local.siderail.windowfixture" } : running
    #else
        let scanOwners = running
    #endif
        refreshWindows(for: scanOwners)
        displays = NSScreen.screens.enumerated().map { index, screen in
            Entry(id: "display-\(index)", name: screen.localizedName, detail: "Display \(index+1) · \(Int(screen.frame.width)) × \(Int(screen.frame.height))", symbol: "display") { [weak self] in self?.move(screen) }
        }
        agents = providers.compactMap { id, name in
            guard let url = workspace.urlForApplication(withBundleIdentifier: id) else { return nil }
            return Entry(id: id, name: name, detail: id == "com.openai.codex" ? "Agent workspace" : "Usage limits unavailable", symbol: "app", icon: workspace.icon(forFile: url.path)) { [weak self] in
                self?.hide()
                workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    func budgetIcon(_ provider:BudgetProvider) -> NSImage? {
        if let icon = agents.first(where:{ provider.appIDs.contains($0.id) })?.icon { return icon }
        guard let url = provider.appIDs.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0) }).first else { return nil }
        return NSWorkspace.shared.icon(forFile:url.path)
    }
    func visit(_ item:AttentionItem) {
        let agent = item.agent
        guard let link = agent.url, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:agent.bundle) else {
            tripNotice = "Couldn’t open " + agent.name
            notice = tripNotice
            return
        }
        openConversation(item,link:link,app:app)
    }

    func openConversation(_ item:AttentionItem, link:URL, app:URL) {
        guard !openingConversation else { return }
        openingConversation = true
        tripNotice = ""
        let origin = returnWindow == nil ? (overviewOrigin ?? WindowTarget.foreground() ?? WindowTarget.foreground(in:lastWorkingApp)) : nil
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
            notice = message
            return
        }
        if returnWindow == nil, let origin { returnWindow = origin }
        acknowledge(item.id,event:item.eventID)
        if overviewOrigin != nil || NSApp.keyWindow is RailPanel { hide() }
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
                    quota = AgentData.summary(codex)
                }
                lastBudgetRead = now
                if !finishedReadingUsage { finishedReadingUsage = true }
                if detected[BudgetProvider.openAI.rawValue] != nil, let executable = ConversationRouter.codexExecutable,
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
                (try? ConversationRouter.accountLimits(executable:executable)) ?? []
            }.value
            codexRefresh.finish(rows,now:Date())
            if rows.isEmpty { NSLog("Aside: Codex account usage unavailable. Backing off before the next check.") }
        }
    }

    private var lastAgentRead = Date.distantPast
    func refreshAgents() {
        guard readTask == nil, Date().timeIntervalSince(lastAgentRead) >= 5 else { return }
        readTask = Task { [self] in
            defer { readTask = nil; lastAgentRead = Date() }
            let data = await Task.detached(priority: .utility) { AgentData.read() }.value
            guard !Task.isCancelled else { return }
            attentionAvailable = data.attention != nil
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
                content.body = item.name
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
    private var currentID: String?
    private var previousID: String?

    // Keep actual window identities, independent of title changes and pin order.
    @discardableResult
    func recordFocus(in app:NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> Entry? {
        guard let app, app.isActive, observers[app.processIdentifier] != nil,
              let element = WindowTarget.focusedElement(in:app),
              let focused = windows.first(where:{ $0.element.map { CFEqual($0,element) } == true }) else { return nil }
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
        recordFocus(in:app)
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
                var targets: [WindowTarget] = []
                for (pid,name) in owners {
                    guard !Task.isCancelled else { break }
                    targets += WindowTarget.list(for: pid, appName:name, known:known)
                }
                return targets
            }
            let targets = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            guard let self, !Task.isCancelled else { return }
            scanningWindows = false
            let changed = Set(revisions.keys.filter { self.revisions[$0] != atStart[$0] })
            publishWindows(targets.filter { !changed.contains($0.owner) } + knownWindows.filter { changed.contains($0.owner) },running:running)
            if let slot = pendingPin { pendingPin = nil; openPin(slot) }
        }
    }

    private func publishWindows(_ targets:[WindowTarget],running:[NSRunningApplication]) {
        // Preserve the existing actions only when their exact AX identities,
        // titles and documents still match. Pins and focus can change separately.
        if targets == knownWindows && windows.count == targets.count {
            recordFocus()
            refreshPinIdentities()
            pruneSplitFrames()
            return
        }
        knownWindows = targets
        let currentRows = rows
        let selectedID = currentRows.indices.contains(selection) ? currentRows[selection].id : nil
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
                guard !owner.isTerminated && target.prepare() else {
                    if let self, (owner.isTerminated || !target.isAvailable),
                       let key = self.numbered.first(where:{ $0.entry.id == id })?.pinKey {
                        self.pendingPin = key
                        self.refresh()
                    } else {
                        self?.refresh()
                        self?.notice = "This window is unavailable."
                    }
                    return
                }
                NSApp.yieldActivation(to: owner)
                self?.hide()
                owner.unhide()
                owner.activate(options: [])
                if !target.menuItem { AXUIElementPerformAction(target.element, kAXRaiseAction as CFString) }
            }
        }
        windows = entries.enumerated().sorted { a,b in
            (priorOrder[a.element.id] ?? priorOrder.count + a.offset) < (priorOrder[b.element.id] ?? priorOrder.count + b.offset)
        }.map(\.element)
        recordFocus()
        pruneSplitFrames()
        refreshPinIdentities()
        if selection > 0, let selectedID, let index = rows.firstIndex(where: { $0.id == selectedID }) { selection = index }
        else { selection = min(selection, max(0,rows.count-1)) }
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

    func enableWindowAccess() {
        hide()
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func send() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        draft = ""
        turns.append(Turn(role: "user", content: prompt))
        let reply: String
        switch LocalCommand.parse(prompt, aliases: aliases) {
        case .apps: reply = apps.map(\.name).joined(separator: ", ")
        case .displays: reply = displays.enumerated().map { "Display " + String($0.offset + 1) + " · " + $0.element.name }.joined(separator: "\n")
        case .agents: reply = agents.map(\.name).joined(separator: ", ")
        case .limits: reply = "Codex: " + quota
        case .help, .unknown: reply = "Commands: apps, displays, agents, limits, or switch to followed by an app name or display number."
        case .switchTo(let name):
            let target = (apps + agents).first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                ?? displays.enumerated().first { "display " + String($0.offset + 1) == name }?.element
            if let target {
                turns.append(Turn(role: "assistant", content: "Opening " + target.name))
                target.run()
                return
            }
            reply = "No matching destination. Type apps, agents or displays to see available names."
        }
        turns.append(Turn(role: "assistant", content: reply))
    }

}

private let ink = Color(red: 0.095, green: 0.14, blue: 0.22)
private let accent = Color(red: 0.16, green: 0.34, blue: 0.66)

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

struct Rail: View {
    @ObservedObject var s: State
    @FocusState private var input: Bool

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = geo.size.width < 840 ? 24 : 44
            VStack(spacing: 0) {
                header.padding(.horizontal, inset).padding(.top, 25)
                VStack(alignment: .leading, spacing: 22) {
                    switch s.page {
                    case .navigate, .agents: destinations
                    case .chat: chat
                    case .settings: settings
                    }
                }
                .frame(maxWidth: 1020, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, inset)
                .padding(.top, geo.size.height > 760 ? 22 : 14)
                if !s.notice.isEmpty { Text(s.notice).foregroundStyle(accent) }
                HStack(spacing: 18) {
                    if s.page == .navigate || s.page == .agents {
                        Text("↑ ↓  Choose")
                        if s.page == .navigate { Text("⌘1–0  Open window").fixedSize() }
                        Label("Open", systemImage: "return")
                    }
                    Spacer()
                    Text(s.hotkeyOK ? "⌥ Space   Close" : "Open from menu bar")
                    Text(s.page == .settings ? "esc   Back" : "esc   Dismiss")
                }.font(.callout).foregroundStyle(ink.opacity(0.7)).padding(.horizontal, inset).padding(.vertical, 23)
            }
            .frame(width: geo.size.width, height: geo.size.height)

        }
        .foregroundStyle(ink).buttonStyle(.plain).preferredColorScheme(.light)
        .onAppear { input = true }.onChange(of: s.page) { _,_ in input = true }
    }
    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.righthalf.inset.filled").font(.title2)
                Text("Aside").font(.system(size: 21, weight: .semibold)).tracking(-0.7)
                Spacer()
                Button { s.selectPage(s.page == .settings ? .navigate : .settings) } label: { Image(systemName: "slider.horizontal.3").frame(width: 40,height: 40).glass(20,interactive: true) }.help("Settings  ⌘,")
                Button { s.dismiss() } label: { Image(systemName: "xmark").frame(width: 40,height: 40).glass(20,interactive: true) }.help("Dismiss  esc")
            }
            HStack(spacing: 2) {
                ForEach(Array([Page.navigate,.agents,.chat].enumerated()), id: \.offset) { i, p in
                    Button { s.selectPage(p) } label: {
                        HStack(spacing: 7) { Text(p.rawValue).fontWeight(.semibold); Text(["⌘O","⌘G","⌘L"][i]).font(.caption).opacity(0.68) }
                            .padding(.horizontal, 15).padding(.vertical, 9)
                            .foregroundStyle(ink)
                            .background(s.page == p ? Color.white.opacity(0.75) : .clear, in: Capsule())
                    }
                }
            }.padding(5).glass(26)
        }
    }
    @ViewBuilder private var destinations: some View {
        if s.page == .agents { Text("Agents").font(.title.bold()) }
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass").foregroundStyle(accent)
            WorkspaceSearchField(text:$s.query,placeholder:s.page == .agents ? "Find an agent or notification" : "Search files, apps and windows")
        }.font(.title3).padding(.horizontal, 20).frame(height: 54).glass(20)
        if s.page == .agents {
            Label("Codex  ·  " + s.quota, systemImage: "gauge.with.dots.needle.67percent").font(.callout).foregroundStyle(accent)
        }
        HStack(alignment: .top, spacing: 24) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if s.page == .navigate {
                            if !s.windowAccess {
                                Button { s.enableWindowAccess() } label: {
                                    Label("Enable window switching in Accessibility", systemImage: "macwindow").padding(10).glass(12)
                                }
                            }
                            section("Windows",items:s.rows.filter { $0.element != nil || $0.id.hasPrefix("pin-") },kind:.window)
                            if !s.query.isEmpty && !s.windowMode { section("Applications",items:s.rows.filter { $0.id.hasPrefix("app-") || $0.id.hasPrefix("installed-") },kind:.result) }
                            if !s.fileRows.isEmpty { section("Files",items:s.fileRows,kind:.result) }
                            if s.windowAccess && s.windows.isEmpty && s.query.isEmpty {
                                Text(s.scanningWindows ? "Finding windows…" : "No accessible windows found.").foregroundStyle(.secondary)
                            }
                            if s.displays.count > 1 { section("Displays", items:s.displays,kind:.display) }
                        } else {
                            section("Installed agents", items:s.agents,kind:.app)
                            section("Notifications", items:s.attention,kind:.thread)
                        }
                        if s.rows.isEmpty && !s.query.isEmpty { Text(s.searchingFiles ? "Searching files…" : "No matches").foregroundStyle(.secondary) }
                    }.padding(6).frame(maxWidth:.infinity,alignment:.leading)
                }.onChange(of:s.selection) { _,i in if s.rows.indices.contains(i) { reader.scrollTo(s.rows[i].id) } }
            }
            if s.page == .navigate { agentOverview.frame(minWidth:215,idealWidth:295,maxWidth:310) }
        }
    }
    private var agentOverview: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                VStack(alignment:.leading,spacing:14) {
                    Text("Usage remaining").font(.headline)
                    ForEach(BudgetProvider.allCases.filter { s.usage[$0.rawValue] != nil },id:\.self) { provider in
                        UsageRow(name:provider.rawValue,icon:s.budgetIcon(provider),windows:s.usage[provider.rawValue] ?? [])
                    }
                }.padding(17).glass(22)
                VStack(alignment:.leading,spacing:12) {
                    HStack { Image(systemName:"bell"); Text("Notifications").font(.headline); Spacer() }
                    if s.attention.isEmpty { Text(s.attentionAvailable ? "You’re caught up" : "Checking activity…").foregroundStyle(.secondary).font(.callout) }
                    ForEach(s.attention) { item in
                        let provider = String(item.detail.components(separatedBy:" · ").first ?? "")
                        let needsInput = item.detail.hasSuffix("Needs input")
                        HStack(alignment:.center,spacing:8) {
                            Button { item.run() } label: {
                                HStack(spacing:10) {
                                    if let icon = s.agents.first(where:{ $0.name == provider })?.icon { Image(nsImage:icon).resizable().frame(width:30,height:30) }
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(item.name).font(.system(size:14,weight:.semibold)).lineLimit(2)
                                        HStack(spacing:5) {
                                            Circle().fill(needsInput ? Color.orange : accent).frame(width:5,height:5)
                                            Text(needsInput ? "Needs your input" : "Reply ready").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength:0)
                                }.contentShape(Rectangle())
                            }.accessibilityLabel("\(provider), \(item.name), \(item.detail)")
                            Button { s.acknowledge(item.id) } label: {
                                Image(systemName:"checkmark.circle").font(.system(size:16)).foregroundStyle(.secondary).padding(3)
                            }.help("Mark as handled")
                        }.padding(.vertical,4)
                    }
                }.padding(17).glass(22)
            }.padding(4)
        }
    }
    private enum Kind { case display, app, window, thread, result }
    @ViewBuilder private func section(_ title: String, items: [Entry], kind: Kind) -> some View {
        let ids = Set(items.map(\.id))
        let rows = s.rows.filter { ids.contains($0.id) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.system(size: 17,weight: .semibold))
                if kind == .thread || kind == .window || kind == .result {
                    LazyVStack(spacing: 3) { ForEach(rows) { tile($0,kind: kind) } }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: kind == .app ? 137 : 282), spacing: 12)], alignment: .leading, spacing: 12) {
                        ForEach(rows) { tile($0,kind: kind) }
                    }
                }
            }
        }
    }
    private func tile(_ entry: Entry, kind: Kind) -> some View {
        let selected = s.rows.indices.contains(s.selection) && s.rows[s.selection].id == entry.id
        return Button { s.open(entry) } label: {
            Group {
                if kind == .app {
                    VStack(spacing: 7) {
                        if let icon = entry.icon { Image(nsImage: icon).resizable().frame(width: 60,height: 60) }
                        Text(entry.name).font(.system(size: 14,weight: .medium)).lineLimit(2)
                        if s.page == .agents { Text(entry.detail).font(.caption).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, minHeight: 105)
                } else {
                    HStack(spacing: 13) {
                        if let icon = entry.icon { Image(nsImage: icon).resizable().frame(width: 25, height: 25) }
                        else { Image(systemName: entry.symbol).font(.system(size: kind == .display ? 27 : 17,weight: .medium)) }
                        VStack(alignment: .leading,spacing: 4) {
                            Text(entry.name).font(.system(size: 14,weight: .semibold)).lineLimit(1)
                            Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        if kind == .window, let row = s.numbered.first(where:{ $0.entry.id == entry.id }), let slot = row.slot {
                            if row.pinKey != nil { Image(systemName:"pin.fill").font(.caption2).foregroundStyle(.secondary) }
                            Text("⌘\(slot)").font(.system(.callout, design:.rounded).weight(.medium))
                                .padding(.horizontal,7).padding(.vertical,4).background(.white.opacity(0.55),in:RoundedRectangle(cornerRadius:6))
                        }
                    }.padding(.horizontal,16).frame(maxWidth: .infinity, minHeight: kind == .window || kind == .result ? 42 : kind == .thread ? 52 : 70)
                }
            }
            .background(.white.opacity(selected ? 0.53 : kind == .app ? 0 : 0.19), in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(selected ? accent.opacity(0.75) : .clear,lineWidth: 1.5) }
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }.id(entry.id).help(entry.name)
        .contextMenu {
            if kind == .window {
                if let row = s.numbered.first(where: { $0.entry.id == entry.id }) {
                    if let key = row.pinKey { Button("Unpin window") { s.unpin(key) } }
                    else if let slot = row.slot { Button("Keep ⌘\(slot) for this window") { s.assign(entry,slot:slot) } }
                } else if entry.id.hasPrefix("pin-"), let key = Int(entry.id.dropFirst(4)) {
                    Button("Unpin window") { s.unpin(key) }
                }
                if entry.element != nil {
                    Menu("Pin to shortcut") { ForEach(State.slotOrder,id:\.self) { slot in
                        Button("⌘\(slot)") { s.assign(entry,slot:slot) }
                    } }
                }
            }
        }
    }
    @ViewBuilder private var chat: some View {
        HStack {
            Text("Local chat").font(.system(size: 44,weight: .medium)).tracking(-2)
            Spacer()
            Button("New chat") { s.turns = []; s.draft = "" }.padding(10).glass(14,interactive: true).disabled(s.turns.isEmpty)
        }
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if s.turns.isEmpty {
                        HStack(spacing: 8) { ForEach(["apps","displays","agents","limits"], id: \.self) { command in
                            Button(command.capitalized) { s.draft = command; s.send() }.padding(12).glass(14,interactive: true)
                        } }
                    }
                    ForEach(s.turns) { t in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(t.role == "user" ? "You" : "Local agent").font(.caption.bold()).foregroundStyle(accent)
                            Text(t.content).textSelection(.enabled)
                        }.padding(16).glass(18).id(t.id)
                    }
                }.padding(5).frame(maxWidth: .infinity,alignment: .leading)
            }.onChange(of: s.turns.count) { _,_ in if let id = s.turns.last?.id { reader.scrollTo(id,anchor: .bottom) } }
        }
        HStack {
            TextField("Enter a local command",text: $s.draft).textFieldStyle(.plain).focused($input).onSubmit { s.send() }
            Button { s.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(accent) }.help("Send")
        }.font(.title3).padding(16).glass(20)
    }
    @ViewBuilder private var settings: some View {
        HStack {
            Text("Settings").font(.system(size:44,weight:.medium)).tracking(-2)
            Spacer()
            Button("Done") { s.selectPage(.navigate) }.padding(10).glass(12)
        }
        Button("Enable desktop notifications…") {
            UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.badge]) { granted,_ in
                UserDefaults.standard.set(granted,forKey:"desktopNotifications")
                Task { @MainActor in s.notificationPreferenceChanged(); s.notice = granted ? "Desktop notifications enabled." : "Check Aside in System Settings → Notifications." }
            }
        }.padding(12).glass(12)
        VStack(alignment: .leading, spacing: 12) {
            Text("Command aliases").font(.title3.bold())
            Text("Enter one alias per line, such as work = switch to Cursor.").foregroundStyle(.secondary)
            TextEditor(text: $s.aliases).font(.system(.body,design: .monospaced)).scrollContentBackground(.hidden).frame(height: 160)
        }.padding(22).glass(22)
    }
}

final class RailPanel: NSPanel { override var canBecomeKey: Bool { true } }
