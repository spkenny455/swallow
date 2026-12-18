#!/bin/sh
# Build a disposable Canvas with experimental per-item metadata and drag handling.
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d "$PWD/build/canvas-lab.XXXXXX")
echo "$d"
prefix=$(./Scripts/zstd-prefix.sh)
set --
for src in Sources/*/*.swift; do
    if [ "$src" != Sources/App/main.swift ]; then set -- "$@" "$src"; fi
done
swiftc -I Sources/CZstd -Xcc "-I$prefix/include" "$prefix/lib/libzstd.a" -module-cache-path build/module-cache -swift-version 5 -parse-as-library "$@" Tests/CanvasLab/*.swift -o "$d/lab"

bundle="$d/Swallow Canvas Lab.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$d/lab" "$bundle/Contents/MacOS/CanvasLab"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CanvasLab</string>
<key>CFBundleName</key><string>Swallow Canvas Lab</string>
<key>CFBundleIdentifier</key><string>local.swallow.canvaslab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force -s - "$bundle"
