import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let titles = ["", "Untitled Video"] + (1...7).map { "Fixture document " + String($0) } + ["Siderail Test Alpha","Siderail Test Beta"]
let windows = titles.map { title in
    let win = NSWindow(contentRect:NSRect(x:160,y:150,width:280,height:160),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    win.title = title
    if title.isEmpty || title == "Untitled Video" {
        let tabs = NSTabView(frame:win.contentView!.bounds)
        for label in ["Inactive tab", title.isEmpty ? "Design notebook" : "Launch calendar"] {
            let item = NSTabViewItem(identifier:label)
            item.label = label
            item.view = NSView()
            tabs.addTabViewItem(item)
        }
        tabs.selectTabViewItem(at:1)
        win.contentView = tabs
    }
    if title == "Siderail Test Alpha" {
        let button = NSButton(title:"Review launch deck",target:nil,action:nil)
        button.frame = NSRect(x:40,y:48,width:200,height:40)
        button.setAccessibilityLabel("Review launch deck")
        if CommandLine.arguments.contains("--tear-test") {
            win.setContentSize(NSSize(width:730,height:500))
            win.center()
            let scroll = NSScrollView(frame:NSRect(x:160,y:30,width:540,height:430))
            let pane = NSView(frame:scroll.bounds)
            scroll.documentView = pane
            win.contentView?.addSubview(scroll)
            let header = NSTextField(labelWithString:"Launch notes")
            header.font = .systemFont(ofSize:25,weight:.semibold)
            header.frame = NSRect(x:30,y:341,width:430,height:42)
            pane.addSubview(header)
            let body = NSTextField(wrappingLabelWithString:"The first group is ready. I’ve updated the deck with the latest feedback and the revised release dates.")
            body.font = .systemFont(ofSize:18)
            body.frame = NSRect(x:30,y:218,width:450,height:110)
            pane.addSubview(body)
            button.frame = NSRect(x:24,y:184,width:190,height:38)
            pane.addSubview(button)
            let entry = NSTextField(frame:NSRect(x:28,y:26,width:475,height:46))
            entry.placeholderString = "Reply"
            entry.font = .systemFont(ofSize:17)
            entry.bezelStyle = .roundedBezel
            pane.addSubview(entry)
            win.initialFirstResponder = entry
            let count = NSTextField(labelWithString:"")
            count.frame = NSRect(x:30,y:123,width:400,height:26)
            count.textColor = .secondaryLabelColor
            pane.addSubview(count)
            var tick = 0
            Timer.scheduledTimer(withTimeInterval:0.3,repeats:true) { _ in
                tick += 1
                count.stringValue = "Updated " + String(tick) + " times"
            }
        } else { win.contentView?.addSubview(button) }
    }
    win.makeKeyAndOrderFront(nil)
    return win
}
// A Window menu that lists one more destination than AXWindows exposes.
final class WindowActions: NSObject {
    private var extra: NSWindow?
    @objc func tabShortcut(_ sender:NSMenuItem) {
        windows.first { $0.title == "Siderail Test Alpha" }?.makeKeyAndOrderFront(nil)
    }
    @objc func selectWindow(_ sender: NSMenuItem) {
        if let window = windows.first(where: { $0.title == sender.title }) { window.makeKeyAndOrderFront(nil); return }
        if extra == nil {
            extra = NSWindow(contentRect:NSRect(x:160,y:150,width:280,height:160),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            extra?.title = sender.title
        }
        extra?.makeKeyAndOrderFront(nil)
    }
}
let actions = WindowActions()
let bar = NSMenu()
let appMenu = NSMenuItem()
appMenu.submenu = NSMenu(title:"Fixture")
let tabShortcut = NSMenuItem(title:"Fixture tab 2",action:#selector(WindowActions.tabShortcut(_:)),keyEquivalent:"2")
tabShortcut.target = actions
tabShortcut.keyEquivalentModifierMask = .command
appMenu.submenu?.addItem(tabShortcut)
bar.addItem(appMenu)
let heading = NSMenuItem(title:"Window",action:nil,keyEquivalent:"")
let menu = NSMenu(title:"Window")
menu.autoenablesItems = false
menu.addItem(withTitle:"Minimize",action:nil,keyEquivalent:"m")
menu.addItem(.separator())
for title in windows.map(\.title).filter({ !$0.isEmpty && $0 != "Untitled Video" }) + ["Siderail Test Archive"] {
    let item = menu.addItem(withTitle:title,action:#selector(WindowActions.selectWindow(_:)),keyEquivalent:"")
    item.target = actions
}
let closeObservation = NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:nil,queue:.main) { note in
    if let window = note.object as? NSWindow, let item = menu.item(withTitle:window.title) {
        menu.removeItem(item)
    }
}
heading.submenu = menu
bar.addItem(heading)
app.mainMenu = bar
DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
    if let i = CommandLine.arguments.firstIndex(of:"--ready"), i+1 < CommandLine.arguments.count {
        if CommandLine.arguments.contains("--focus-fixture") {
            app.activate(ignoringOtherApps:true)
            windows.last?.makeKeyAndOrderFront(nil)
        }
        try? String(getpid()).write(toFile:CommandLine.arguments[i+1],atomically:true,encoding:.utf8)
    }
}
var lateWindow: NSWindow?
let observation = DistributedNotificationCenter.default().addObserver(forName:Notification.Name("local.siderail.fixture.newWindow"),object:nil,queue:.main) { _ in
    lateWindow = NSWindow(contentRect:NSRect(x:160,y:150,width:280,height:160),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    lateWindow?.title = "New window event fixture"
    lateWindow?.orderBack(nil)
}
final class FixtureLinks:NSObject, NSApplicationDelegate {
    func application(_ application:NSApplication, open urls:[URL]) {
        guard let url = urls.first, url.scheme == "swallow-fixture", url.host == "threads",
              url.path == "/beta" else { return }
        windows.first { $0.title == "Siderail Test Beta" }?.makeKeyAndOrderFront(nil)
        application.activate(ignoringOtherApps:true)
    }
}
let fixtureLinks = FixtureLinks()
app.delegate = fixtureLinks
app.run()
