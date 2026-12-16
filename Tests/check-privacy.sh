#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
zprefix=$(./zstd-prefix.sh)
swiftc -D SWALLOW_SECURITY_TESTS -parse-as-library -I CZstd -Xcc "-I$zprefix/include" "$zprefix/lib/libzstd.a" -module-cache-path build/module-cache TrustedProviders.swift PrivateInput.swift Usage.swift ClaudeUsage.swift GrokStatus.swift ClaudeStatus.swift Attention.swift ImageCrop.swift ScreenContext.swift ConversationRouter.swift ClaudeReceipt.swift Tests/evidence/Probe.swift -o build/probe
python3 Tests/evidence/check.py
sed -n '/^enum GuideAction/,/^}/p' ShortcutGuide.swift > build/Action.swift
swiftc -parse-as-library -module-cache-path build/module-cache PrivateInput.swift CanvasBook.swift CanvasView.swift build/Action.swift ScreenContext.swift ImageCrop.swift Tests/evidence/CanvasPrivacy.swift -o build/canvasprivacy
build/canvasprivacy
swiftc -parse-as-library -module-cache-path build/module-cache TrustedProviders.swift Tests/ProviderTrust.swift -o build/trust
build/trust "$@"
