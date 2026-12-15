#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-.build}"
app="$out/OpenGlide.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/cache"
export CLANG_MODULE_CACHE_PATH="$out/cache"
swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" -O -whole-module-optimization Sources/OpenGlide/*.swift -o "$app/Contents/MacOS/OpenGlide"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Summit.png Resources/AppIcon.icns LICENSE "$app/Contents/Resources/"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app"
