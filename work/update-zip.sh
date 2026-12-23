#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p ../outputs
if ! test -f Ledger.icns; then
  swiftc -target arm64-apple-macosx15.0 Icon.swift -o MakeIcon
  ./MakeIcon Ledger.iconset
  iconutil -c icns Ledger.iconset
fi
bash ./compile.sh
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
name="Antigravity 账本"
app="$stage/$name.app"
mkdir -p "$app/Contents"/{MacOS,Resources}
cp Ledger.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
cp Ledger "$app/Contents/MacOS/"
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
archive="$PWD/../outputs/Antigravity-Ledger-Update-Mac.zip"
rm -f "$archive"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$archive"
ditto -x -k "$archive" "$stage/check"
codesign --verify --deep --strict "$stage/check/$name.app"
du -sh "$archive"
shasum -a 256 "$archive"
