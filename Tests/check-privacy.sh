#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
if grep -RE 'thread/queue/add|turn/start|ClaudeDelivery|SelectionChat|routeCanvas|Shift-click for agents|Send selection' Sources; then
    echo "Unexpected agent delivery code or shortcut" >&2
    exit 1
fi
sed -n '/^enum GuideAction/,/^}/p' Sources/Rail/ShortcutGuide.swift > build/Action.swift
swiftc -parse-as-library -module-cache-path build/module-cache Sources/Capture/PrivateInput.swift \
        Sources/Canvas/CanvasBook.swift Sources/Canvas/CanvasLayout.swift Sources/Canvas/CanvasView.swift Sources/Canvas/NoteEditor.swift build/Action.swift \
        Sources/Capture/ScreenContext.swift Sources/Capture/ImageCrop.swift Tests/evidence/CanvasPrivacy.swift -o build/canvasprivacy
build/canvasprivacy
swiftc -parse-as-library -module-cache-path build/module-cache Sources/App/AccessSetup.swift Tests/AccessChecks.swift -o build/access-checks
build/access-checks
swiftc -parse-as-library -module-cache-path build/module-cache Sources/Agents/TrustedProviders.swift Tests/ProviderTrust.swift -o build/trust
build/trust "$@"
