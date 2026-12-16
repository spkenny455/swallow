<img src="Resources/AsideSwift.svg" alt="Aside Swift" width="64" height="64">

# Aside

Aside is a native macOS menu bar utility. It combines a floating window rail, a local drawing canvas, live window previews and handoff to existing agent conversations. There is no bundled model.

Tap and release left ⌘, then press **?** or click the keyboard in the rail to see shortcuts. Keycaps light up when Aside recognizes an action. Shortcuts still run. Press Esc to dismiss the guide. The menu bar holds notification and access controls.

## Build and check

Run these commands from this directory on a Mac with Xcode 26 or newer, its command-line tools and Zstandard (`brew install zstd`). Set `ZSTD_PREFIX` to an existing prefix containing `include/zstd.h` and `lib/libzstd.a` to build without Homebrew.

```sh
./Tests/check-background.sh
./build.sh --check
./Tests/check-background.sh --benchmark
```

These commands do not start Aside, interact with the desktop, send messages, read real agent history or require a signing identity. The tests use temporary directories, synthetic agent records and in-memory graphics. The build check links the optimized executable in temporary staging, validates the plist and checks for a test-only marker. The benchmark scans 12 synthetic log tails and 256 session records. Compare scan 0 separately from the median of scans 1–10. Process memory figures include fixture creation.

For a signed local build run `./build.sh`. This writes `build/Aside.app` without installing or starting it. Set `SIDERAIL_SIGN_IDENTITY` to a signing identity fingerprint or use the first available Apple Development identity. The executable and bundle ID retain their historical Siderail names for continuity. The plist declares macOS 14 as the minimum. The build uses the local SDK and Swift compiler deployment target. Liquid Glass requires macOS 26.

**Interactive tests control the desktop.** Use a separate, disposable macOS session without personal accounts. The default executable excludes the interactive verifier. The `--ui-tests` build produces `build/AsideUITests.app` with that verifier enabled. The installed-app and Canvas scripts also require `ASIDE_INTERACTIVE_TESTS=1`. The separate routing integration script invokes the installed Codex CLI against a disposable home. None of these integrations run in the background suite.

## Permissions and data

- Accessibility supports shortcuts, window discovery, focus, tiling, picking elements and Claude handoff. Screen Recording supports selection images and live Tear Off panels. Notifications are optional.
- Canvas stores notes, ink, view state, file references and embedded image copies in `~/Library/Application Support/Aside/Canvas.plist`. Pins, notification state and preferences use macOS user defaults.
- Agent readers inspect locally available usage reports, session metadata, databases and recent log tails. These formats can change independently of Aside. Missing or stale data can affect limits, unread status and destinations. The Codex usage cache keeps file stamps and derived limits in memory.
- A handoff can include selected text, app and window metadata, images and file contents. Codex uses a local CLI queue and checks its receipt. Claude delivery controls the desktop app and uses the clipboard, then checks the local transcript. Copy-and-open destinations place text on the clipboard for manual delivery. A provider can process submitted content remotely. A queue receipt does not establish that an agent replied.

## Source and distribution

`main.swift` coordinates the app. Window discovery, rail presentation, shortcuts and splitting are separate from the Canvas, selection and routing code. `Tests/` holds both the background checks and the opt-in desktop verifier.

The app statically links Zstandard. The build includes its [BSD notice](Resources/Zstandard-LICENSE.txt). A license for Aside itself has yet to be selected. Before public distribution, review asset rights, platform compatibility, signing, notarization and the files included in the release. Keep private captures, agent records, Canvas archives, build products and signing material out of source control.
