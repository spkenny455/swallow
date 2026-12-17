#if SWALLOW_RELEASE
import AppKit
import Sparkle

@MainActor final class SwallowUpdates: NSObject {
    private let controller = SPUStandardUpdaterController(startingUpdater: true,
                                                          updaterDelegate: nil, userDriverDelegate: nil)

    init(menu: NSMenu) {
        super.init()
        let check = menu.addItem(withTitle: "Check for Updates…",
                                 action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                 keyEquivalent: "")
        check.target = controller
        let automatic = menu.addItem(withTitle: "Automatically Check for Updates",
                                     action: #selector(toggle(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.state = controller.updater.automaticallyChecksForUpdates ? .on : .off
    }

    @objc private func toggle(_ item: NSMenuItem) {
        controller.updater.automaticallyChecksForUpdates.toggle()
        item.state = controller.updater.automaticallyChecksForUpdates ? .on : .off
    }
}
#endif
