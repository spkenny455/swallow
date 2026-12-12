#!/bin/sh
set -eu
if [ "${ASIDE_INTERACTIVE_TESTS:-}" != 1 ]; then
    echo "This test takes over the desktop. Use an isolated test session and set ASIDE_INTERACTIVE_TESTS=1." >&2
    exit 2
fi
cd "$(dirname "$0")/.."
app="$PWD/build/AsideUITests.app"
[ -d "$app" ] || { echo "Run ./build.sh --ui-tests first." >&2; exit 2; }
scratch=$(mktemp -d /private/tmp/siderail-check.XXXXXX)
fixture="$scratch/SiderailWindowFixture.app"
mkdir -p "$fixture/Contents/MacOS" "$scratch/modules"
open -n -W --stdout "$scratch/access" "$app" --args --access-report
if ! grep -q 'Accessibility trust: true' "$scratch/access"; then
    cat "$scratch/access"
    echo "Installed app lacks Accessibility; cross-app focus was not tested." >&2
    exit 2
fi
# The fixture is a separate application. The installed verifier enumerates only
# its windows and checks the actual focused AX element after native key events.
sed -e 's/local.siderail.overlay/local.siderail.windowfixture/' -e 's/<string>Siderail<\//<string>WindowFixture<\//g' -e 's/<key>LSUIElement<\/key><true\/>/<key>LSUIElement<\/key><false\/>/' Info.plist > "$fixture/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "Window Fixture" "$fixture/Contents/Info.plist"
plutil -replace CFBundleName -string "Window Fixture" "$fixture/Contents/Info.plist"
plutil -insert CFBundleURLTypes -json '[{"CFBundleURLSchemes":["aside-fixture"],"CFBundleTypeRole":"Viewer"}]' "$fixture/Contents/Info.plist"
swiftc Tests/WindowFixture.swift -module-cache-path "$scratch/modules" -o "$fixture/Contents/MacOS/WindowFixture"
codesign --force --sign - "$fixture"
if [ "${1:-}" = "--tear-test" ]; then
    open -n "$fixture" --args --ready "$scratch/ready" --tear-test
else
    open -n "$fixture" --args --ready "$scratch/ready"
fi
for _ in $(seq 1 50); do
    [ ! -s "$scratch/ready" ] || break
    sleep 0.1
done
fixture_pid=$(cat "$scratch/ready")
trap 'kill "$fixture_pid" 2>/dev/null || true' EXIT
if [ "${1:-}" = "--tear-test" ]; then
    echo "$scratch"
    open -g -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-picker --tear-test "$scratch" || { cat "$scratch/results" "$scratch/errors"; exit 1; }
    cat "$scratch/results" "$scratch/errors"
    grep -q 'Verified Tear Off round trip' "$scratch/results"
    exit
fi
if [ "${1:-}" = "--picker" ]; then
    open -g -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-picker --render-chat "$scratch/chat.png"
    cat "$scratch/results" "$scratch/errors"
    grep -q 'Verified installed picker shortcut' "$scratch/results"
    exit
fi
if [ "${1:-}" = "--waiting-trip" ]; then
    open -g -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-pin-actions --waiting-trip "${2:-}"
    cat "$scratch/results" "$scratch/errors"
    grep -q 'Verified exact window return' "$scratch/results"
    exit
fi
if [ "${1:-}" = "--split-timing" ]; then
    open -g -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-pin-actions --split-timing
    cat "$scratch/results" "$scratch/errors"
    grep -q '11 splits' "$scratch/results"
    exit
fi
if [ "${1:-}" = "--pin-actions" ]; then
    open -g -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-pin-actions "${2:-}"
    cat "$scratch/results" "$scratch/errors"
    grep -q 'without system input' "$scratch/results"
    exit
fi
if [ "${1:-}" = "--pin-check" ]; then
    open -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-ui --pin-check
    cat "$scratch/results" "$scratch/errors"
    grep -q 'Verified selected tab titles, full-height window list and one-click pin promotion' "$scratch/results"
    exit
fi
if [ "${1:-}" = "--rail-only" ]; then
    open -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-ui
    cat "$scratch/results" "$scratch/errors"
    grep -q 'matching icon/title centers' "$scratch/results"
    grep -q 'sleeping Finder pin opened its folder' "$scratch/results"
    exit
fi
search_dir=$(mktemp -d /Users/Shared/SiderailSearchTest.XXXXXX)
document="$search_dir/SiderailFixture$(uuidgen | tr -d '-').rtf"
phrase="cerulean $(uuidgen | tr -d '-' | tr '[:upper:]' '[:lower:]')"
trap 'kill "$fixture_pid" 2>/dev/null || true; rm -f "$document"; rmdir "$search_dir"' EXIT
printf '{\\rtf1 Before %s after.}' "$phrase" > "$document"
mdimport -i "$document"
for _ in $(seq 1 180); do
    if mdfind -onlyin "$search_dir" "kMDItemTextContent == '$phrase*'cd" | grep -Fqx "$document"; then break; fi
    sleep 1
done
mdfind -onlyin "$search_dir" "kMDItemTextContent == '$phrase*'cd" | grep -Fqx "$document" || { echo "Spotlight has not indexed the fixture." >&2; exit 1; }
open -n -W --stdout "$scratch/results" --stderr "$scratch/errors" "$app" --args --verify-ui --fixture-document "$document" "$phrase"
cat "$scratch/results"
grep -q 'focused Siderail Test Alpha' "$scratch/results"
grep -q 'focused Siderail Test Beta' "$scratch/results"
grep -q "Return focused the exact Beta window" "$scratch/results"
grep -q 'Return opened the exact RTF' "$scratch/results"
grep -q 'dismissed it after focus loss' "$scratch/results"
grep -q "direct Beta window selection" "$scratch/results"
grep -q "Verified global right Command-" "$scratch/results"
grep -q "dragging from the rail header" "$scratch/results"
