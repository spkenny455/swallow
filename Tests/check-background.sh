#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/module-cache
scratch=$(mktemp -d "$PWD/build/checks.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
prefix="$(./zstd-prefix.sh)"

compile_check() {
    swiftc -parse-as-library -D SWALLOW_BACKGROUND -swift-version 5 -O -warnings-as-errors \
        -module-cache-path "$PWD/build/module-cache" -I CZstd -Xcc "-I$prefix/include" "$prefix/lib/libzstd.a" \
        PrivateInput.swift RailMotion.swift Usage.swift ClaudeUsage.swift ClaudeStatus.swift GrokStatus.swift Agents.swift Attention.swift CanvasBook.swift ClaudeReceipt.swift ImageCrop.swift \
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
