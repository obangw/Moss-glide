#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-.build}"
mkdir -p "$out/cache"
export CLANG_MODULE_CACHE_PATH="$out/cache"
swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" -D TESTING Sources/OpenGlide/*.swift Tests/*.swift -o "$out/OpenGlideTests"
"$out/OpenGlideTests" "${@:2}"
