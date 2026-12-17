import SwiftUI
import ApplicationServices

enum AccessStep: Equatable {
    case accessibility, recording, shortcuts, tearOff, ready

    static func check(accessibility: Bool, recording: Bool, listener: Bool, hotkey: Bool) -> Self {
        if !accessibility { return .accessibility }
        if !recording { return .recording }
        if !listener { return .shortcuts }
        return hotkey ? .ready : .tearOff
    }
}

@MainActor final class AccessFlow: ObservableObject {
    @Published private(set) var step: AccessStep = .ready
    @Published private(set) var recording = false
    private var requested = Set<AccessStep>()

    func refresh(accessibility: Bool, recording: Bool, listener: Bool, hotkey: Bool,
                 request: (AccessStep) -> Void) {
        let next = AccessStep.check(accessibility: accessibility, recording: recording,
                                    listener: listener, hotkey: hotkey)
        if self.recording != recording { self.recording = recording }
        if step != next { step = next }
        if next == .ready { requested.removeAll(); return }
        guard next == .accessibility || next == .recording,
              requested.insert(next).inserted else { return }
        request(next)
    }

    static func needsInstall(_ url: URL) -> Bool {
        url.path.hasPrefix("/Volumes/Install Swallow") || url.path.contains("/AppTranslocation/") ||
            (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }
}

struct AccessSetup: View {
    @ObservedObject var flow: AccessFlow
    let settings: (AccessStep) -> Void

    private var advice: String {
        switch flow.step {
        case .accessibility, .recording:
            return "Enable Swallow in System Settings. If Swallow is missing, use + to add it from Applications. If it’s already on, remove the old entry with − first, then add it again. Quit and reopen Swallow if macOS asks."
        case .shortcuts:
            return "The keyboard listener couldn’t start. Quit and reopen Swallow. If this continues, remove Swallow from Accessibility and add the Applications copy again."
        case .tearOff:
            return "Option-Space is unavailable. Quit any other copy of Swallow or app using that shortcut, then reopen Swallow."
        case .ready: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                Text("Set up Swallow").font(.title.bold())
            }
            permission("Accessibility", "Required for keyboard shortcuts and window switching.",
                       enabled: flow.step != .accessibility)
            Divider()
            permission("Screen Recording", "Required for live Tear Off previews.", enabled: flow.recording)
            Text(advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Quit Swallow") { NSApp.terminate(nil) }
                Spacer()
                if flow.step != .tearOff {
                    Button("Open System Settings") {
                        settings(flow.step == .recording ? .recording : .accessibility)
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 500)
    }

    private func permission(_ title: String, _ detail: String, enabled: Bool) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if enabled {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("Required").fontWeight(.medium)
            }
        }
    }
}
