import SwiftUI

@main @MainActor struct AccessChecks {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "Swallow.access.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for (accessibility, recording, expected) in [(false,false,true), (true,false,true),
                                                      (false,true,true), (true,true,false)] {
            let status = AccessStatus(accessibility: accessibility, recording: recording)
            defaults.removeObject(forKey: "accessSetupShown")
            precondition(status.needsSetup(in: defaults) == expected)
            defaults.set(true, forKey: "accessSetupShown")
            precondition(!status.needsSetup(in: defaults))
            let view = AccessSetup(status: status, accessibility: { fatalError() },
                                   recording: { fatalError() }, finish: { fatalError() })
            let host = NSHostingController(rootView: view)
            let size = host.view.fittingSize
            precondition(size.width == 470 && size.height > 200 && size.height < 500)
            print("PASS setup", accessibility, recording, size)
        }
    }
}
