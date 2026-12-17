#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
zprefix=$(./Scripts/zstd-prefix.sh)
swiftc -D SWALLOW_SECURITY_TESTS -parse-as-library -I Sources/CZstd -Xcc "-I$zprefix/include" "$zprefix/lib/libzstd.a" -module-cache-path build/module-cache \
        Sources/Handoff/TrustedProviders.swift Sources/Capture/PrivateInput.swift Sources/Agents/Usage.swift \
        Sources/Agents/ClaudeUsage.swift Sources/Agents/GrokStatus.swift Sources/Agents/ClaudeStatus.swift \
        Sources/Agents/Attention.swift Sources/Capture/ImageCrop.swift Sources/Capture/ScreenContext.swift \
        Sources/Handoff/ConversationRouter.swift Sources/Handoff/ClaudeReceipt.swift Tests/evidence/Probe.swift -o build/probe
python3 Tests/evidence/check.py
sed -n '/^enum GuideAction/,/^}/p' Sources/Rail/ShortcutGuide.swift > build/Action.swift
swiftc -parse-as-library -module-cache-path build/module-cache Sources/Capture/PrivateInput.swift \
        Sources/Canvas/CanvasBook.swift Sources/Canvas/CanvasView.swift build/Action.swift \
        Sources/Capture/ScreenContext.swift Sources/Capture/ImageCrop.swift Tests/evidence/CanvasPrivacy.swift -o build/canvasprivacy
build/canvasprivacy
swiftc -parse-as-library -module-cache-path build/module-cache Sources/Handoff/TrustedProviders.swift Tests/ProviderTrust.swift -o build/trust
build/trust "$@"
