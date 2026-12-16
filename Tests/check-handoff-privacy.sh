#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
fixture=$(mktemp -d "$PWD/build/handoff.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
prefix="$(./zstd-prefix.sh)"
swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
    -module-cache-path "$PWD/build/module-cache" -I CZstd -Xcc "-I$prefix/include" "$prefix/lib/libzstd.a" \
    PrivateInput.swift TrustedProviders.swift Usage.swift ClaudeUsage.swift ClaudeStatus.swift GrokStatus.swift \
    Attention.swift ImageCrop.swift ScreenContext.swift ConversationRouter.swift Tests/HandoffPrivacyChecks.swift -o "$fixture/check"
"$fixture/check" "$fixture"
