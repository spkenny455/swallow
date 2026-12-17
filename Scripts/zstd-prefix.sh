#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
prefix=${ZSTD_PREFIX:-"$PWD/build/zstd"}
if [ ! -f "$prefix/lib/libzstd.a" ] && [ -z "${ZSTD_PREFIX:-}" ]; then
    prefix=$(brew --prefix zstd)
fi
if ! printf '#include <zstd.h>\n#if ZSTD_VERSION_NUMBER < 10600\n#error Update Zstandard\n#endif\n' | cc -I"$prefix/include" -x c -E - >/dev/null 2>&1 || [ ! -f "$prefix/lib/libzstd.a" ]; then
    echo "Run ./prepare-zstd.sh to build the reviewed Zstandard dependency." >&2
    exit 1
fi
printf '%s\n' "$prefix"
