import SwiftUI

@main @MainActor struct AccessChecks {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(AccessFlow.needsInstall(URL(fileURLWithPath: "/Volumes/Install Swallow 2/Swallow.app")))
        precondition(AccessFlow.needsInstall(URL(fileURLWithPath: "/private/test/AppTranslocation/UUID/d/Swallow.app")))
        precondition(!AccessFlow.needsInstall(URL(fileURLWithPath: "/Applications/Swallow.app")))
        let flow = AccessFlow()
        var prompts = [AccessStep]()
        func check(_ ax: Bool, _ capture: Bool, _ expected: AccessStep, listener: Bool = true, hotkey: Bool = true) {
            flow.refresh(accessibility: ax, recording: capture, listener: listener,
                         hotkey: hotkey) { prompts.append($0) }
            precondition(flow.step == expected && flow.recording == capture)
            if expected != .ready {
                let view = AccessSetup(flow: flow, settings: { _ in fatalError() })
                let host = NSHostingController(rootView: view)
                let size = host.view.fittingSize
                precondition(size.width == 500 && size.height > 200 && size.height < 500)
            }
        }
        check(false, false, .accessibility)
        check(false, false, .accessibility)
        precondition(prompts == [.accessibility])
        check(true, false, .recording)
        check(true, false, .recording)
        check(true, true, .shortcuts, listener: false)
        check(true, true, .tearOff, hotkey: false)
        check(true, true, .ready)
        precondition(prompts == [.accessibility, .recording])
        check(false, true, .accessibility)
        check(true, true, .ready)
        precondition(prompts == [.accessibility, .recording, .accessibility])
        let relaunched = AccessFlow()
        relaunched.refresh(accessibility: true, recording: false, listener: true, hotkey: true) { prompts.append($0) }
        precondition(relaunched.step == .recording && prompts.last == .recording)
        print("PASS installer, denial, sequential prompts, relaunch, partial grants, listener and hotkey failures, recovery")
    }
}
