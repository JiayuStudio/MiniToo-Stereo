#!/bin/bash
# Fetch the source archive, verify it before extraction and keep existing copies.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p vendor
if [[ -e vendor/zstd-1.5.7 || -L vendor/zstd-1.5.7 ]]; then
    echo 'vendor/zstd-1.5.7 已存在，未覆盖。' >&2
    exit 1
fi
stage="$(mktemp -d "$PWD/vendor/download.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
(
    cd "$stage"
    curl --proto '=https' --proto-redir '=https' --retry 2 -fsSL \
        https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v1.5.7 -o zstd.tgz
    printf '%s  zstd.tgz\n' '37d7284556b20954e56e1ca85b80226768902e2edabd3b649e9e72c0c9012ee3' | shasum -a 256 -c -
    tar -xzf zstd.tgz
)
cmp "$stage/zstd-1.5.7/LICENSE" LICENSES/Zstandard-BSD-3-Clause.txt
mv "$stage/zstd-1.5.7" vendor/zstd-1.5.7
