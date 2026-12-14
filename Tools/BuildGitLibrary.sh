#!/bin/bash
set -euo pipefail
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
cd "$(dirname "$0")/.."
archive=Vendor/libgit2-1.9.7.tar.gz
expected=1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7
test "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" = "$expected"
build=.build/vendor/libgit2-build
if [[ -f "$build/libgit2.a" ]]; then exit 0; fi
mkdir -p .build/vendor
tar -xzf "$archive" -C .build/vendor
cmake -S .build/vendor/libgit2-1.9.7 -B "$build" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES='arm64;x86_64' \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF -DBUILD_CLI=OFF \
  -DUSE_SSH=OFF -DUSE_HTTPS=OFF -DUSE_NTLMCLIENT=OFF -DUSE_GSSAPI=OFF \
  -DUSE_BUNDLED_ZLIB=ON -DREGEX_BACKEND=builtin -DUSE_ICONV=OFF
cmake --build "$build" --parallel 8
