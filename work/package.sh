#!/bin/bash
set -eu
cd "$(dirname "$0")"
dest="../outputs/Antigravity 账本.app"
stage="$(mktemp -d)"
app="$stage/Antigravity 账本.app"
mkdir -p "$app/Contents"/{MacOS,Resources,Helpers}
if ! test -f Ledger.icns; then
 swiftc -target arm64-apple-macosx15.0 Icon.swift -o MakeIcon
 ./MakeIcon Ledger.iconset
 iconutil -c icns Ledger.iconset
fi
cp Ledger.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
if test -f share-link.local; then
  share_url="$(tr -d '\r\n' < share-link.local | xargs)"
  if test -n "$share_url"; then
    /usr/libexec/PlistBuddy -c "Delete :LedgerDefaultShareURL" "$app/Contents/Info.plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Add :LedgerDefaultShareURL string $share_url" "$app/Contents/Info.plist"
  fi
fi
cp Ledger "$app/Contents/MacOS/"
if ! test -e "$app/Contents/Helpers/agy"; then
  if test -f agy; then
    cp -c agy "$app/Contents/Helpers/agy"
  elif test -x "$dest/Contents/Helpers/agy"; then
    cp -c "$dest/Contents/Helpers/agy" "$app/Contents/Helpers/agy"
  else
    echo "Missing agy binary (neither work/agy nor $dest/Contents/Helpers/agy found)" >&2
    exit 1
  fi
fi
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$dest"
if test -d "$dest/Contents"; then
  python3 - "$app/Contents" "$dest/Contents" <<'PYTHON'
import ctypes,sys,os
libc=ctypes.CDLL(None,use_errno=True)
if libc.renamex_np(os.fsencode(sys.argv[1]),os.fsencode(sys.argv[2]),ctypes.c_uint(2)) != 0:
    e=ctypes.get_errno()
    raise OSError(e,os.strerror(e))
PYTHON
else
  cp -cR "$app/Contents" "$dest/"
fi
xattr -d com.apple.FinderInfo "$dest" 2>/dev/null || true
codesign --verify --deep "$dest"
rm -r "$stage"
