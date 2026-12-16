#!/bin/sh
set -eu
if [ "${SWALLOW_INTERACTIVE_TESTS:-}" != 1 ]; then
    echo "This test takes over the desktop. Use an isolated test session and set SWALLOW_INTERACTIVE_TESTS=1." >&2
    exit 2
fi
cd "$(dirname "$0")/.."
out=$(mktemp -d /private/tmp/swallow-canvas-test.XXXXXX)
echo "$out"
zstd_prefix="$(./zstd-prefix.sh)"
set --
for source in *.swift; do
    if [ "$source" != main.swift ]; then set -- "$@" "$source"; fi
done
swiftc -I CZstd -Xcc "-I$zstd_prefix/include" "$zstd_prefix/lib/libzstd.a" -module-cache-path build/module-cache -swift-version 5 -parse-as-library "$@" Tests/CanvasChecks.swift -o "$out/check"
"$out/check" "$out"
