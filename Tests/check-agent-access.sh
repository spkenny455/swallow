#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d /private/tmp/swallow-access.XXXXXX)
echo "$out"
dest="$out/Swallow.app/Contents"
mkdir -p "$dest/MacOS" "$dest/Resources"
cp Resources/Info.plist "$dest/"
plutil -replace CFBundleIdentifier -string "local.swallow.test.$(uuidgen)" "$dest/Info.plist"
cp Resources/Swallow* "$dest/Resources/"
cp -R Resources/swallow "$dest/Resources/"
prefix=$(./Scripts/zstd-prefix.sh)
spark="$PWD/build/sparkle-2.11.0"
set --
if [ -d "$spark/Sparkle.framework" ]; then
    mkdir -p "$dest/Frameworks"
    ditto "$spark/Sparkle.framework" "$dest/Frameworks/Sparkle.framework"
    set -- -D SWALLOW_RELEASE -F "$spark" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
fi
swiftc "$@" -D SWALLOW_UI_TESTS -I Sources/CZstd -Xcc "-I$prefix/include" "$prefix/lib/libzstd.a" -swift-version 5 -module-cache-path build/module-cache Sources/*/*.swift Tests/DesktopChecks.swift Tests/CanvasAccessMenu.swift -o "$dest/MacOS/Siderail"
codesign --force -s - "$dest/.."
python3 Tests/check-agent-access.py "$out"
