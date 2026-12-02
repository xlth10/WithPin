#!/usr/bin/env bash
set -euo pipefail
PLATFORM_ROOT="$(cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(cd -- "$PLATFORM_ROOT/.." && pwd)"
VERSION=45.4.1
ASSET="electron-v${VERSION}-win32-x64.zip"
SHA256=2ba6223afa9121f42831fefe92c434334907540165294fc56697449d12e7cfe9
STAGE="$(mktemp -d)"
trap 'rm -r -- "$STAGE"' EXIT
RUNTIME="${1:-$STAGE/$ASSET}"
if [[ $# -eq 0 ]]; then
  curl --fail --location --retry 2 "https://github.com/electron/electron/releases/download/v${VERSION}/${ASSET}" --output "$RUNTIME"
fi
printf '%s  %s\n' "$SHA256" "$RUNTIME" | shasum -a 256 --check
TARGET="$STAGE/WithPin"
unzip -q "$RUNTIME" -d "$TARGET"
mv "$TARGET/electron.exe" "$TARGET/WithPin.exe"
mkdir -p "$TARGET/resources/app" "$ROOT/dist"
cp -R "$PLATFORM_ROOT/app/." "$TARGET/resources/app/"
cp "$PLATFORM_ROOT/使用说明.txt" "$TARGET/README.txt"
(cd "$STAGE" && zip -1 -q -r "WithPin-Windows-x64.zip" WithPin)
mv "$STAGE/WithPin-Windows-x64.zip" "$ROOT/dist/WithPin-Windows-x64.zip"
(cd "$ROOT/dist" && shasum -a 256 WithPin-Windows-x64.zip > WithPin-Windows-x64.zip.sha256)
printf 'Windows 试用包 %s\n' "$ROOT/dist/WithPin-Windows-x64.zip"
