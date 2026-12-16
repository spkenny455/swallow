<img src="Resources/SwallowMark.svg" alt="Swallow" width="64" height="64">

# Swallow

[swallow.fyi](https://swallow.fyi)

Swallow is a keyboard-driven workspace switcher for macOS. Pin individual windows, keep a live piece of another app on top, and sketch on a scratchpad without leaving your work. Agent integrations are optional. Swallow has no bundled model.

## Build from source

Use a Mac with Xcode 26 or newer, its command-line tools, Git and Python 3 for the checks. Open Xcode to finish setup. To run the app with a stable signing identity, add your Apple account in Xcode Settings and create an Apple Development certificate under Manage Certificates. You can run the build check and offline tests without one.

```sh
git clone https://github.com/spkenny455/swallow.git
cd swallow
./prepare-zstd.sh
./build.sh --check
```

The dependency script downloads Zstandard 1.6.0, verifies its SHA-256 and compiles it in the local build folder. Alternatively, set `ZSTD_PREFIX` to an existing Zstandard 1.6.0 or newer installation with `include/zstd.h` and `lib/libzstd.a`.

### Install for your account

Quit any running copy of Swallow first. Run these commands from the checkout for a first install.

```sh
./build.sh
mkdir -p "$HOME/Applications"
ditto build/Swallow.app "$HOME/Applications/Swallow.app"
open "$HOME/Applications/Swallow.app"
```

The build selects the first Apple Development identity. To choose another, set `SIDERAIL_SIGN_IDENTITY` to its signing fingerprint. The historical Canvas storage folder, Siderail executable and bundle ID preserve macOS permissions across compatible builds. The plist declares macOS 14 as the minimum. The compiler deployment target depends on the local SDK. Liquid Glass requires macOS 26.

### First use

Open Swallow in the menu bar to grant Accessibility for window controls. Grant Screen Recording if you want live previews or captured images. Pin a window from the rail, then try these shortcuts.

| Action | Keys |
| --- | --- |
| Focus the first pinned window | Tap and release left ⌘, then press 1 |
| Return to the previous window | Double-tap left ⌘ |
| Split the first two windows | Tap left ⌘, then hold ⇧ and press 1 followed by 2 |
| Open Canvas | Tap left ⌘, then C |
| Float a live preview | Press ⌥ Space and click a pane or drag over an area |
| Show the shortcut guide | Tap left ⌘, then ? |

## Verify a build

```sh
./Tests/check-background.sh
./Tests/check-handoff-privacy.sh
./Tests/check-privacy.sh
```

These checks use synthetic records, temporary storage, a local test receiver and offscreen rendering. They do not send real messages or require access to your conversations. Run `./Tests/check-background.sh --benchmark` for the optional synthetic workload.

**Interactive tests control the desktop.** Use a separate, disposable macOS session without personal accounts. The default executable excludes the interactive verifier. The `--ui-tests` build produces `build/SwallowUITests.app` with that verifier enabled. The installed-app and Canvas scripts also require `SWALLOW_INTERACTIVE_TESTS=1`. The separate routing integration script invokes the installed Codex CLI against a disposable home. None of these integrations run in the background suite.

## Permissions and data

- Accessibility supports shortcuts, window discovery, focus, tiling, picking elements and Claude handoff. Screen Recording supports selection images and live Tear Off panels. Notifications are optional.
- Canvas stores notes, ink, view state, file references and embedded image copies in `~/Library/Application Support/Aside/Canvas.plist`. Pins, notification state and preferences use macOS user defaults.
- Agent readers inspect locally available usage reports, session metadata, databases and recent log tails. These formats can change independently of Swallow. Missing or stale data can affect limits, unread status and destinations. The Codex usage cache keeps file stamps and derived limits in memory.
- A handoff includes selected text or the clicked control, its selected image where available, and files you explicitly attach. Inspect an attachment to include its extra context. Window titles, URLs, document paths, and images of larger text fields require opting in. Check visible pixels before sharing. Accessibility protection depends on what the source app reports. Codex uses a local CLI queue and checks its receipt. Claude delivery controls the desktop app and uses the clipboard, then checks the local transcript. Copy-and-open destinations place text on the clipboard for manual delivery. A provider can process submitted content remotely. A queue receipt does not establish that an agent replied. Clipboard history tools may retain copies. Provider signing identities are checked before handoff. Unsigned helpers are rejected. Text files are limited to 8 MiB, images to 25 MiB and 32 megapixels, and outgoing messages to 64 MiB including encoding. The local Canvas archive limit is 256 MiB.

## Source and distribution

`main.swift` coordinates the app. Window discovery, rail presentation, shortcuts and splitting are separate from the Canvas, selection and routing code. `Tests/` holds both the background checks and the opt-in desktop verifier.

The app statically links Zstandard. The build includes its [BSD notice](Resources/Zstandard-LICENSE.txt). Swallow is licensed under the [MIT License](LICENSE). Keep private captures, agent records, Canvas archives, build products and signing material out of source control.

## Local checks before committing

Install Gitleaks and copy the executable script `pre-commit` to `.git/hooks/pre-commit` in each new checkout unless a hook already exists. The script scans staged changes and blocks private captures and local data. Hooks stay local. Keep private desktop screenshots out of public packages. See website/README.md for the packaging command.
