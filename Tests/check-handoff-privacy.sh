#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
fixture=$(mktemp -d "$PWD/build/handoff.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
prefix="$(./Scripts/zstd-prefix.sh)"
swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
    -module-cache-path "$PWD/build/module-cache" -I Sources/CZstd -Xcc "-I$prefix/include" "$prefix/lib/libzstd.a" \
        Sources/Capture/PrivateInput.swift Sources/Handoff/TrustedProviders.swift Sources/Agents/Usage.swift \
        Sources/Agents/ClaudeUsage.swift Sources/Agents/ClaudeStatus.swift Sources/Agents/GrokStatus.swift \
        Sources/Agents/Attention.swift Sources/Capture/ImageCrop.swift Sources/Capture/ScreenContext.swift \
        Sources/Handoff/ConversationRouter.swift Tests/HandoffPrivacyChecks.swift -o "$fixture/check"
"$fixture/check" "$fixture"
