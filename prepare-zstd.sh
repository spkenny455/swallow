#!/bin/sh
# Fetch only the reviewed release and verify it before extracting or compiling.
set -eu
cd "$(dirname "$0")"
mkdir -p build
work=$(mktemp -d "$PWD/build/deps.XXXXXX")
trap 'rm -rf "$work"' EXIT
curl --proto '=https' --proto-redir '=https' -fSL --retry 3 --max-time 120 \
    https://github.com/meta/zstd/releases/download/v1.6.0/zstd-1.6.0.tar.gz -o "$work/zstd.tar.gz"
echo "2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8  $work/zstd.tar.gz" | shasum -a 256 -c -
tar -xzf "$work/zstd.tar.gz" -C "$work"
src="$work/zstd-1.6.0/lib"
make -C "$src" -j3 libzstd.a
prefix="$PWD/build/zstd"
mkdir -p "$prefix/include" "$prefix/lib"
cp "$src/zstd.h" "$src/zstd_errors.h" "$prefix/include/"
cp "$src/libzstd.a" "$prefix/lib/"
