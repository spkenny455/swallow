import AppKit

/// One grant for every local CLI client, separate from macOS privacy permissions.
@MainActor final class CanvasAgentAccess: NSObject {
    enum Level:String {
        case off = "Off"
        case write = "Read and Write"
    }
    weak var entry:NSMenuItem?
    private let defaults:UserDefaults
    private let preference="canvasAgentAccess"
    private(set) var level:Level
    private(set) var alert:NSAlert?

    private let home:URL
    init(menu:NSMenu,defaults:UserDefaults,home:URL) {
        self.home=home
        self.defaults=defaults
        let saved=defaults.persistentDomain(forName:Bundle.main.bundleIdentifier ?? "")?[preference] as? String
        level=Level(rawValue:saved ?? "") ?? .off
        super.init()
        entry=menu.addItem(withTitle:"Agent Access…",action:#selector(review),keyEquivalent:"")
        entry?.target=self
    }

    static let setupPrompt = """
    I use Swallow Canvas on this Mac. For Swallow tasks, use ~/.local/bin/swallow canvas. Read ~/.agents/skills/swallow/SKILL.md, then run ~/.local/bin/swallow canvas --help and ~/.local/bin/swallow canvas list. For setup, only list the sheets. Don’t open or change any sheet. If the sandbox blocks local app access, request permission for the list command alone. If that’s unavailable or denied, stop and tell me. Only confirm a connection after a successful list and report the sheet names.
    """

    var enabled:Bool { level == .write }
    #if SWALLOW_UI_TESTS
    var testPasteboard:NSPasteboard?
    #endif

    @discardableResult func copySetupPrompt() -> Bool {
        guard enabled else { return presentAccess() }
        return copyText()
    }

    private func copyText() -> Bool {
        #if SWALLOW_UI_TESTS
        let board=testPasteboard ?? .general
        #else
        let board=NSPasteboard.general
        #endif
        board.clearContents()
        return board.setString(Self.setupPrompt,forType:.string)
    }

    @objc private func review() { _ = presentAccess() }

    private func presentAccess() -> Bool {
        NSApp.activate()
        if let alert {
            alert.window.makeKeyAndOrderFront(nil)
            return false
        }
        let prompt=NSAlert()
        alert=prompt
        prompt.messageText=enabled ? "Agent access is on" : "Enable agent access?"
        prompt.informativeText=enabled
            ? "Local tools running as you can read and edit all Canvas sheets. Paste the setup prompt into your agent to connect."
            : "Local tools running as you will be able to read and edit all current and future Canvas sheets. Agents may send content to their providers.\n\nSwallow will install the CLI and skill, then copy a setup prompt to paste into your agent."
        prompt.addButton(withTitle:enabled ? "Copy Setup Prompt" : "Enable and Copy")
        prompt.addButton(withTitle:"Cancel")
        if enabled { prompt.addButton(withTitle:"Turn Off Access") }
        prompt.window.level=NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+2)
        let result=prompt.runModal()
        alert=nil
        do {
            if result == .alertThirdButtonReturn && enabled {
                level = .off
                defaults.removeObject(forKey:preference)
                try updateLinks(enable:false)
            } else if result == .alertFirstButtonReturn {
                if !enabled {
                    try updateLinks(enable:true)
                    level = .write
                    defaults.set(level.rawValue,forKey:preference)
                }
                return copyText()
            }
        } catch { NSAlert(error:error).runModal() }
        return false
    }

    private func updateLinks(enable:Bool) throws {
        let fm=FileManager.default
        let skill=Bundle.main.resourceURL!.appendingPathComponent("swallow")
        let links=[(".local/bin/swallow",Bundle.main.executableURL!),
                   (".agents/skills/swallow",skill),(".claude/skills/swallow",skill)]
        if enable && !fm.fileExists(atPath:skill.appendingPathComponent("SKILL.md").path) {
            throw CocoaError(.fileNoSuchFile)
        }
        var added=[URL]()
        do {
            for (relative,target) in links {
                let url=home.appendingPathComponent(relative)
                if (try? fm.destinationOfSymbolicLink(atPath:url.path))==target.path {
                    if !enable { try fm.removeItem(at:url) }
                } else if enable {
                    try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                    // symlink creation fails on conflict and never replaces an existing skill.
                    try fm.createSymbolicLink(at:url,withDestinationURL:target)
                    added.append(url)
                }
            }
        } catch {
            for url in added where (try? fm.destinationOfSymbolicLink(atPath:url.path)) != nil { try? fm.removeItem(at:url) }
            throw error
        }
    }
}
