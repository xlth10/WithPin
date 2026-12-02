#!/usr/bin/env bash
set -euo pipefail

PLATFORM_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "$PLATFORM_ROOT/.." && pwd)"
cd "$PLATFORM_ROOT"

mode="${1:-release}"
case "$mode" in debug|release) ;; *) echo 'Usage: macos/build.sh [debug|release]' >&2; exit 2 ;; esac
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PLATFORM_ROOT/.build/module-cache}"
swift build --disable-sandbox -c "$mode"
built="$(swift build --disable-sandbox -c "$mode" --show-bin-path)"
bundle="$PROJECT_ROOT/dist/WithPin.app"
mkdir -p "$bundle/Contents/MacOS"
install -m 0755 "$built/WithPin" "$bundle/Contents/MacOS/WithPin"
install -m 0644 "$PLATFORM_ROOT/Info.plist" "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
