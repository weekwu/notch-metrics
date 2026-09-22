#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h}"
OUT="$ROOT/NotchMetrics.app"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/notchmetrics-build.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/ModuleCache"
export SWIFT_MODULE_CACHE_PATH="$BUILD_DIR/SwiftModuleCache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFT_MODULE_CACHE_PATH" "$BUILD_DIR/NotchMetrics.app/Contents/MacOS" "$BUILD_DIR/NotchMetrics.app/Contents/Resources"
cp "$ROOT/Resources/Info.plist" "$BUILD_DIR/NotchMetrics.app/Contents/Info.plist"
cp "$ROOT/../LICENSE" "$BUILD_DIR/NotchMetrics.app/Contents/Resources/LICENSE"
cp "$ROOT/../THIRD_PARTY_NOTICES.md" "$BUILD_DIR/NotchMetrics.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
xcrun clang -arch arm64 -mmacosx-version-min=15.0 -O2 -Wall -Wextra -Werror -c "$ROOT/Native/SMC.c" -o "$BUILD_DIR/SMC.o"
xcrun swiftc -O -target arm64-apple-macos15.0 -warnings-as-errors -framework AppKit -framework SwiftUI -framework IOKit -framework CFNetwork "$ROOT"/Sources/*.swift "$BUILD_DIR/SMC.o" -o "$BUILD_DIR/NotchMetrics.app/Contents/MacOS/NotchMetrics"
codesign --force --sign - "$BUILD_DIR/NotchMetrics.app"
codesign --verify --deep --strict "$BUILD_DIR/NotchMetrics.app"
rm -rf "$OUT"
ditto "$BUILD_DIR/NotchMetrics.app" "$OUT"
echo "$OUT"
