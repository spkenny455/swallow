<a href="https://swallow.fyi"><img src="Resources/Readme.svg" width="100%" alt="Swallow — Workspace navigation for the agent age"></a>

<p align="center">
  <strong>Jump straight to the window you want, even when five of them are called Terminal.</strong>
</p>
<p align="center">
  <a href="https://github.com/spkenny455/swallow/releases/download/v0.1/Swallow-0.1.dmg"><strong>Download for Mac</strong></a> &nbsp; · &nbsp;
  <a href="#install-and-run">Install</a> &nbsp; · &nbsp;
  <a href="#shortcuts">Shortcuts</a> &nbsp; · &nbsp;
  <a href="#permissions-and-data">Privacy</a> &nbsp; · &nbsp;
  <a href="https://swallow.fyi">swallow.fyi ↗</a>
</p>

## Give each window a number

Pin your editor to **1**, Claude Code to **2** and your browser to **3**. While Claude works, stay in your editor. When you need the terminal, tap <kbd>Left ⌘</kbd> then <kbd>2</kbd>. Double-tap <kbd>Left ⌘</kbd> to come right back.

Swallow lives at the edge of your Mac. Open the window list to see what's running, which agents have replied and how much of your OpenAI, Claude and Grok budgets you have left, where available.

<table>
<tr><td width="50%" valign="top">

### Compare two windows

Read a change beside the browser preview. Pick your editor on its own again and Swallow restores its size and position from before the split.

</td><td width="50%" valign="top">

### Picture in picture for anything

Like YouTube’s mini player, but for any part of your screen. Press <kbd>⌥</kbd> + <kbd>Space</kbd>, then click a pane or drag over a test run to float it above your editor. Click it to work in the original window.

</td></tr>
<tr><td valign="top">

### Sketch over your workspace

Open **Canvas** to draw a flow, double-click to type or drop in an image. Close it and pick up on the same sheet later. Your notes autosave locally.

</td><td valign="top">

### Share a selection with an agent

Press <kbd>⌥</kbd> + <kbd>Space</kbd>, release both keys, then **Shift-click** the item you want to share. Choose an agent and a conversation, then review the attachment before sending.

</td></tr>
</table>

## Install and run

[**Download Swallow 0.1 for Mac ↗**](https://github.com/spkenny455/swallow/releases/download/v0.1/Swallow-0.1.dmg) · macOS 14+ · Apple silicon & Intel · [Release notes and checksum](https://github.com/spkenny455/swallow/releases/tag/v0.1)

1. Open the downloaded **Swallow-0.1.dmg**.
2. Drag **Swallow** onto the **Applications** folder in the installer.
3. Eject the disk image, then open **Swallow** from Applications.

Swallow is signed with Developer ID and notarized by Apple. It runs in the menu bar.

### Try your first switch

1. Click the **swallow in the menu bar** and choose **Accessibility…**. Allow Swallow in System Settings so it can focus and move windows.
2. Tap and release **left Command**. Click the pin beside a window you use often and note its number.
3. Switch to another window. Tap and release **left Command**, then press the number. You're back.

For live previews and image capture, choose **Screen Recording…** from the same menu. Notifications are optional.

<details>
<summary><strong>Build from source instead</strong></summary>

### 1. Set up Xcode

1. Install **Xcode 26 or newer** from the Mac App Store. Open it and finish installing its tools.
2. In **Xcode → Settings → Accounts**, add your Apple account. Select your team, open **Manage Certificates**, then choose **+ → Apple Development** if you don't already have one.
3. In **Settings → Locations**, select your Xcode version under **Command Line Tools**.

The build uses your certificate to sign the app so macOS can recognize it across updates. You can skip signing if you only want to [check the build](#verify-a-build).

### 2. Build and open Swallow

Open **Terminal** in a folder where you want to keep the source. For a first install, paste this whole block. It stops if any step fails.

```sh
git clone https://github.com/spkenny455/swallow.git &&
cd swallow &&
./prepare-zstd.sh &&
./build.sh &&
mkdir -p "$HOME/Applications" &&
ditto build/Swallow.app "$HOME/Applications/Swallow.app" &&
open "$HOME/Applications/Swallow.app"
```

### Setup help, compatibility and signing

- **No signing identity?** Run `security find-identity -v -p codesigning`. If no Apple Development identity appears, revisit step 1. The build uses the first matching identity. Set `SIDERAIL_SIGN_IDENTITY` to a certificate fingerprint to choose another.
- **Can't find the app?** In Finder, press ⇧⌘G and enter `~/Applications`. Open **Swallow.app**. Look for its menu bar icon.
- **System requirements.** The app declares macOS 14 as its minimum. Your Xcode version and local compiler deployment target can require a newer system. Liquid Glass requires macOS 26.
- **Dependency.** The preparation script downloads Zstandard 1.6.0, verifies its SHA-256 and compiles it locally. Alternatively, set `ZSTD_PREFIX` to an existing Zstandard 1.6.0 or newer installation containing `include/zstd.h` and `lib/libzstd.a`.
- **Older names.** The Siderail executable, bundle identifier and Aside storage path preserve existing permissions and Canvas notes.

</details>

## Shortcuts

**Tap and release** left <kbd>⌘</kbd> before pressing the next key. For <kbd>⌥</kbd> + <kbd>Space</kbd>, hold both together.

| To | Press |
| --- | --- |
| Show the window list | <kbd>Left ⌘</kbd> |
| Jump to window 1 | <kbd>Left ⌘</kbd> then <kbd>1</kbd> |
| Return to your last window | Double-tap <kbd>Left ⌘</kbd> |
| Bring window 2 alongside | <kbd>Left ⌘</kbd> then hold <kbd>⇧</kbd>, tap <kbd>2</kbd> and release Shift |
| Split windows 1 and 2 | <kbd>Left ⌘</kbd> then hold <kbd>⇧</kbd> and tap <kbd>1</kbd> then <kbd>2</kbd> |
| Create a live Tear Off | <kbd>⌥</kbd> + <kbd>Space</kbd> then click a pane or drag to crop |
| Choose an agent conversation | <kbd>⌥</kbd> + <kbd>Space</kbd> then Shift-click |
| Open or close Canvas | <kbd>Left ⌘</kbd> then <kbd>C</kbd> |
| See the full shortcut guide | <kbd>Left ⌘</kbd> then <kbd>?</kbd> |

## Permissions and data

- Accessibility supports shortcuts, window discovery, focus, tiling, picking elements and Claude handoff. Screen Recording supports selection images and live Tear Off panels. Notifications are optional.
- Canvas stores notes, ink, view state, file references and embedded image copies in `~/Library/Application Support/Aside/Canvas.plist`. Pins, notification state and preferences use macOS user defaults.
- Agent readers inspect locally available usage reports, session metadata, databases and recent log tails. These formats can change independently of Swallow. Missing or stale data can affect limits, unread status and destinations. The Codex usage cache keeps file stamps and derived limits in memory.
- A handoff includes selected text or the clicked control, its selected image where available, and files you explicitly attach. Inspect an attachment to include its extra context. Window titles, URLs, document paths, and images of larger text fields require opting in. Check visible pixels before sharing. Accessibility protection depends on what the source app reports. Codex uses a local CLI queue and checks its receipt. Claude delivery controls the desktop app and uses the clipboard, then checks the local transcript. Copy-and-open destinations place text on the clipboard for manual delivery. A provider can process submitted content remotely. A queue receipt does not establish that an agent replied. Clipboard history tools may retain copies. Provider signing identities are checked before handoff. Unsigned helpers are rejected. Text files are limited to 8 MiB, images to 25 MiB and 32 megapixels, and outgoing messages to 64 MiB including encoding. The local Canvas archive limit is 256 MiB.

## Verify a build

From the repository folder, run `./prepare-zstd.sh` once if you skipped installation. Then run the following checks with Python 3 available. The first command compiles and links without signing or installing the app.

```sh
./build.sh --check
./Tests/check-background.sh
./Tests/check-handoff-privacy.sh
./Tests/check-privacy.sh
```

These checks use synthetic records, temporary storage, a local test receiver and offscreen rendering. They do not send real messages or require access to your conversations. Run `./Tests/check-background.sh --benchmark` for the optional synthetic workload.

**Interactive tests control the desktop.** Use a separate, disposable macOS session without personal accounts. The default executable excludes the interactive verifier. The `--ui-tests` build produces `build/SwallowUITests.app` with that verifier enabled. The installed-app and Canvas scripts also require `SWALLOW_INTERACTIVE_TESTS=1`. The separate routing integration script invokes the installed Codex CLI against a disposable home. None of these integrations run in the background suite.

## Source and distribution

Start with [main.swift](Sources/App/main.swift) for app startup and global shortcuts.

| Folder | What lives here |
| --- | --- |
| [App](Sources/App) | Menu bar, lifecycle and shared state |
| [Windows](Sources/Windows) · [Rail](Sources/Rail) | Window discovery, pins, splits, switcher and keyboard guide |
| [Capture](Sources/Capture) · [Handoff](Sources/Handoff) | Tear Off, selection privacy, conversation picker and delivery |
| [Agents](Sources/Agents) | Local agent activity and usage budgets |
| [Canvas](Sources/Canvas) | Drawing, typed notes and local storage |
| [CZstd](Sources/CZstd) | Swift import for the Zstandard library |
| [Resources](Resources) · [Scripts](Scripts) | App metadata, artwork, dependency checks and Git hook |
| [Tests](Tests) · [website](website) | Test suites and the Swallow website |

The app statically links Zstandard. The build includes its [BSD notice](Resources/Zstandard-LICENSE.txt). Swallow is licensed under the [MIT License](LICENSE). Keep private captures, agent records, Canvas archives, build products and signing material out of source control.

## Local checks before committing

Install Gitleaks and copy the executable script `Scripts/pre-commit` to `.git/hooks/pre-commit` in each new checkout unless a hook already exists. The script scans staged changes and blocks private captures and local data. Hooks stay local. Keep private desktop screenshots out of public packages. See the [website guide](website/README.md) for the packaging command.
