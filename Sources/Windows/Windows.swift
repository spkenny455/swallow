import AppKit
import ApplicationServices

struct WindowTarget: Equatable {
    let owner: pid_t
    let element: AXUIElement
    let title: String
    let rawTitle: String
    let document: String?
    let menuItem: Bool

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    // AX crosses process boundaries. Ask once per group and fall back for
    // providers which implement only the single-attribute API.
    static func attributes(_ keys:[String],of element:AXUIElement) -> [CFTypeRef?] {
        batch(keys, of:element) ?? Array(repeating:nil,count:keys.count)
    }

    // A timeout is not evidence that the app closed its windows. Retrying
    // every attribute individually would multiply the same timeout.
    private static func batch(_ keys:[String],of element:AXUIElement) -> [CFTypeRef?]? {
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element,keys as CFArray,[],&result)
        if status == .cannotComplete { return nil }
        if status == .success,
           let values = result as? [AnyObject], values.count == keys.count { return values }
        return keys.map { attribute($0,of:element) }
    }

    private static func titleText(_ value: CFTypeRef?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let base = text.lowercased().components(separatedBy:" - google chrome").first ?? ""
        return ["untitled", "untitled window", "untitled video"].contains(base) ? nil : text
    }

    // Inspect native tab controls only when the window has no useful title.
    // Never descend into page content or borrow the front window's active tab.
    private static func contentTitle(in window:AXUIElement) -> String? {
        var containers = [window]
        var documentTitle: String?
        var visited = 0
        while let node = containers.popLast(), visited < 48, !Task.isCancelled {
            visited += 1
            let role = attribute(kAXRoleAttribute,of:node) as? String
            if role == "AXWebArea" {
                documentTitle = documentTitle ?? titleText(attribute(kAXTitleAttribute,of:node))
                continue
            }
            guard ["AXWindow","AXTabGroup","AXGroup","AXSplitGroup","AXToolbar","AXScrollArea"].contains(role ?? "") else { continue }
            let children = attribute(kAXChildrenAttribute,of:node) as? [AXUIElement] ?? []
            if role == "AXTabGroup" {
                let selected = attribute(kAXSelectedChildrenAttribute,of:node) as? [AXUIElement] ?? []
                let tabs = selected.isEmpty ? children.filter {
                    (attribute(kAXSelectedAttribute,of:$0) as? Bool == true) ||
                    (attribute(kAXValueAttribute,of:$0) as? NSNumber)?.boolValue == true
                } : selected
                for tab in tabs {
                    if let title = titleText(attribute(kAXTitleAttribute,of:tab)) ??
                                   titleText(attribute(kAXDescriptionAttribute,of:tab)) { return title }
                }
            }
            containers.append(contentsOf:children.prefix(48).reversed())
        }
        return documentTitle
    }

    static func list(for owner: pid_t, appName: String = "", known: [WindowTarget] = []) -> [Self] {
        let application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application, 0.3)
        guard let values = batch([kAXWindowsAttribute,kAXChildrenAttribute,kAXMainWindowAttribute,kAXFocusedWindowAttribute],of:application)
        else { return known.filter { $0.owner == owner } }
        var windows = values[0] as? [AXUIElement] ?? []
        // Some apps publish secondary windows only through the application’s
        // children or its main/focused window attributes.
        let children = values[1] as? [AXUIElement] ?? []
        for child in children where !windows.contains(where:{ CFEqual($0,child) }) {
            if attribute(kAXRoleAttribute, of:child) as? String == kAXWindowRole { windows.append(child) }
        }
        for candidate in values.suffix(2) {
            if let value = candidate, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let w = value as! AXUIElement
                if !windows.contains(where:{ CFEqual($0,w) }) { windows.append(w) }
            }
        }
        // A Space change can remove a still-open window from AXWindows.
        // Keep its exact AX handle only while its owner still exposes it.
        for old in known where old.owner == owner && !old.menuItem && !windows.contains(where:{ CFEqual($0,old.element) }) {
            if attribute(kAXRoleAttribute,of:old.element) as? String == kAXWindowRole { windows.append(old.element) }
        }
        var counts: [String: Int] = [:]
        var timedOut = false
        var targets: [Self] = windows.compactMap { window in
            guard !timedOut, !Task.isCancelled else { return nil }
            AXUIElementSetMessagingTimeout(window, 0.3)
            guard let fields = batch([kAXRoleAttribute,kAXTitleAttribute,kAXSubroleAttribute,kAXDocumentAttribute],of:window)
            else { timedOut = true; return nil }
            guard fields[0] as? String == kAXWindowRole else { return nil }
            let raw = (fields[1] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let subrole = fields[2] as? String
            if ["AXFloatingWindow","AXSystemFloatingWindow","AXTooltip"].contains(subrole ?? "") { return nil }
            if appName == "Wispr Flow" && raw.caseInsensitiveCompare("Status") == .orderedSame { return nil }
            let document = fields[3] as? String
            let url = document.flatMap(URL.init(string:))
            let documentName = url.flatMap { $0.isFileURL ? $0.lastPathComponent : $0.host }
            let resolved = titleText(raw as CFString) ?? contentTitle(in:window) ?? documentName
            let name = resolved ?? (appName.isEmpty ? "Untitled window" : appName + " window")
            counts[name, default: 0] += 1
            let count = counts[name, default: 1]
            return Self(owner: owner, element: window, title: count == 1 ? name : "\(name) (\(count))", rawTitle: resolved ?? raw, document: document, menuItem:false)
        }
        if timedOut {
            let previous = known.filter { $0.owner == owner }
            return previous.isEmpty ? targets : previous
        }
        guard !targets.isEmpty, !Task.isCancelled,
              let bar = attribute(kAXMenuBarAttribute,of:application), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let headings = attribute(kAXChildrenAttribute,of:bar as! AXUIElement) as? [AXUIElement],
              let heading = headings.first(where:{ heading in
                  if attribute(kAXIdentifierAttribute,of:heading) as? String == "windowMenu" { return true }
                  return ["Window","Venster","Fenster","Fenêtre","Ventana","Finestra"].contains(attribute(kAXTitleAttribute,of:heading) as? String ?? "")
              }),
              let menu = (attribute(kAXChildrenAttribute,of:heading) as? [AXUIElement])?.first,
              let items = attribute(kAXChildrenAttribute,of:menu) as? [AXUIElement] else { return targets }

        // A trailing, separated group containing a known window is a window
        // list. Other checked menu commands must never become destinations.
        var group: [(AXUIElement,String)] = []
        for item in items.reversed() {
            guard !Task.isCancelled else { return targets }
            guard let title = attribute(kAXTitleAttribute,of:item) as? String, !title.isEmpty else { break }
            group.append((item,title))
        }
        guard group.count < items.count, group.contains(where:{ counts[$0.1] != nil }) else { return targets }
        var alreadyListed = counts
        for (item,title) in group.reversed() {
            if let n = alreadyListed[title], n > 0 { alreadyListed[title] = n-1; continue }
            guard attribute(kAXEnabledAttribute,of:item) as? Bool == true,
                  (attribute(kAXChildrenAttribute,of:item) as? [AXUIElement] ?? []).isEmpty,
                  (attribute(kAXMenuItemCmdCharAttribute,of:item) as? String ?? "").isEmpty else { continue }
            counts[title,default:0] += 1
            let count = counts[title]!
            targets.append(Self(owner:owner,element:item,title:count == 1 ? title : "\(title) (\(count))",rawTitle:title,document:nil,menuItem:true))
        }
        return targets
    }

    @MainActor static func focusedElement(in application:NSRunningApplication?) -> AXUIElement? {
        guard let app = application, app.activationPolicy == .regular,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return focusedElement(pid:app.processIdentifier)
    }

    static func focusedElement(pid:pid_t) -> AXUIElement? {
        let owner = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(owner,0.2)
        guard let value = attribute(kAXFocusedWindowAttribute,of:owner),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    @MainActor static func foreground(in application:NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> Self? {
        guard let app = application, let element = focusedElement(in:app) else { return nil }
        let title = titleText(attribute(kAXTitleAttribute,of:element)) ?? app.localizedName ?? "Window"
        return Self(owner:app.processIdentifier,element:element,title:title,rawTitle:title,document:nil,menuItem:false)
    }

    @MainActor func restore() -> Bool {
        guard let app = NSRunningApplication(processIdentifier:owner), isAvailable else { return false }
        app.unhide()
        guard prepare() else { return false }
        return app.isActive || app.activate(options:[])
    }

    // Work with the captured accessibility element. Titles and window ordering
    // can change between presentation and selection.
    // Retry only discovery, never a click, unminimize or raise.
    func prepareSwitch() async -> (prepared:Bool, missing:Bool) {
        for delay in [0, 40, 80] {
            if delay > 0 {
                NSLog("Swallow: busy window owner %d, retrying accessibility check in %d ms",owner,delay)
                try? await Task.sleep(nanoseconds:UInt64(delay)*1_000_000)
            }
            guard !Task.isCancelled else { break }
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element,kAXRoleAttribute as CFString,&value)
            if status == .cannotComplete { continue }
            guard !Task.isCancelled, status == .success,
                  value as? String == (menuItem ? kAXMenuItemRole : kAXWindowRole)
            else { return (false,status == .invalidUIElement) }
            return (raiseAvailableWindow(),false)
        }
        return (false,false)
    }

    var isAvailable: Bool {
        Self.attribute(kAXRoleAttribute,of:element) as? String == (menuItem ? kAXMenuItemRole : kAXWindowRole)
    }

    func prepare() -> Bool {
        isAvailable && raiseAvailableWindow()
    }

    private func raiseAvailableWindow() -> Bool {
        if menuItem { return AXUIElementPerformAction(element,kAXPressAction as CFString) == .success }
        let minimized = Self.attribute(kAXMinimizedAttribute, of: element) as? Bool
        guard !Task.isCancelled else { return false }
        if minimized == true {
            guard AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else { return false }
        }
        guard !Task.isCancelled else { return false }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard !Task.isCancelled else { return false }
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }
}
