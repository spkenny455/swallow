import SwiftUI
import ApplicationServices

struct AccessStatus: Equatable {
    let accessibility: Bool
    let recording: Bool

    static func current() -> Self {
        Self(accessibility: AXIsProcessTrusted(), recording: CGPreflightScreenCaptureAccess())
    }

    var complete: Bool { accessibility && recording }

    func needsSetup(in defaults: UserDefaults) -> Bool {
        !complete && !defaults.bool(forKey: "accessSetupShown")
    }
}

struct AccessSetup: View {
    @State var status: AccessStatus
    let accessibility: () -> Void
    let recording: () -> Void
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                Text("Set up Swallow").font(.title.bold())
            }
            permission("Accessibility", "Use keyboard shortcuts and switch windows.",
                       enabled: status.accessibility, action: accessibility)
            Divider()
            permission("Screen Recording", "Keep a live Tear Off preview of a window.",
                       enabled: status.recording, action: recording)
            Text("You can change access from the Swallow menu at any time. If macOS asks, quit and reopen Swallow.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(status.complete ? "Done" : "Continue", action: finish)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 470)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = .current()
        }
    }

    private func permission(_ title: String, _ detail: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if enabled {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Allow…", action: action).accessibilityLabel("Allow " + title)
            }
        }
    }
}
