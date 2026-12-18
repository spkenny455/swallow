#!/bin/sh
set -eu
cd "$(dirname "$0")"
case "${1:-}" in
    --check) ;;
    --ui-tests|"")
        identity="${SIDERAIL_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/{print $2; exit}')}"
        if [ -z "$identity" ]; then
            echo "Swallow needs an Apple Development signing identity for stable Accessibility access." >&2
            exit 1
        fi ;;
    *) echo "Usage: $0 [--check | --ui-tests]" >&2; exit 2 ;;
esac
mode="${1:-}"
set -- Sources/*/*.swift
if [ "$mode" = --ui-tests ]; then set -- -D SWALLOW_UI_TESTS "$@" Tests/DesktopChecks.swift Tests/CanvasAccessMenu.swift; fi
mkdir -p build/module-cache
stage=$(mktemp -d "$PWD/build/staging.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Swallow.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/SwallowMark.svg Resources/SwallowMenu.svg Resources/Swallow.icns Resources/Zstandard-LICENSE.txt "$app/Contents/Resources/"
zstd_prefix="$(./Scripts/zstd-prefix.sh)"
swiftc -I Sources/CZstd -Xcc "-I$zstd_prefix/include" "$zstd_prefix/lib/libzstd.a" -swift-version 5 -O -module-cache-path "$PWD/build/module-cache" "$@" -o "$app/Contents/MacOS/Siderail"
cp -R Resources/swallow "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [ "$mode" = --check ]; then
    if LC_ALL=C grep -aq 'Verified Tear Off round trip' "$app/Contents/MacOS/Siderail"; then
        echo "Test harness leaked into the production executable." >&2
        exit 1
    fi
    plutil -lint "$app/Contents/Info.plist"
    echo "Production executable linked ($(stat -f %z "$app/Contents/MacOS/Siderail") bytes)."
    exit 0
fi
codesign --force --options runtime --sign "$identity" "$app"
codesign --verify --strict "$app"
destination="$PWD/build/Swallow.app"
if [ "$mode" = --ui-tests ]; then destination="$PWD/build/SwallowUITests.app"; fi
if [ -e "$destination" ]; then
    mv "$destination" "$stage/previous.app"
fi
mv "$app" "$destination" || {
    if [ -e "$stage/previous.app" ]; then mv "$stage/previous.app" "$destination"; fi
    exit 1
}
codesign --verify --strict "$destination"
echo "$destination"
