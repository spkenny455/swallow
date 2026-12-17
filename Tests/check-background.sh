#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
scratch=$(mktemp -d "$PWD/build/checks.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
prefix="$(./Scripts/zstd-prefix.sh)"

compile_check() {
    swiftc -parse-as-library -D SWALLOW_BACKGROUND -swift-version 5 -O -warnings-as-errors \
        -module-cache-path "$PWD/build/module-cache" -I Sources/CZstd -Xcc "-I$prefix/include" "$prefix/lib/libzstd.a" \
        Sources/Capture/PrivateInput.swift Sources/Rail/RailMotion.swift Sources/Agents/Usage.swift \
        Sources/Agents/ClaudeUsage.swift Sources/Agents/ClaudeStatus.swift Sources/Agents/GrokStatus.swift \
        Sources/Agents/Agents.swift Sources/Agents/Attention.swift Sources/Canvas/CanvasBook.swift \
        Sources/Handoff/ClaudeReceipt.swift Sources/Capture/ImageCrop.swift \
        "Tests/$1.swift" -o "$scratch/$1"
}
case "${1:-}" in
    --benchmark)
        compile_check ScanBenchmark
        echo "Scan number and milliseconds (0 is cold)"
        TMPDIR="$scratch/" /usr/bin/time -l "$scratch/ScanBenchmark" ;;
    "")
        for test in OverviewChecks BackgroundChecks; do
            compile_check "$test"
            TMPDIR="$scratch/" "$scratch/$test"
        done ;;
    *) echo "Usage: $0 [--benchmark]" >&2; exit 2 ;;
esac
