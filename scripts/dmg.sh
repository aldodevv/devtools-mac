#!/bin/bash
# Makes dist/DevTools-<version>.dmg.
#   ./scripts/dmg.sh          the version that is already in Info.plist
#   ./scripts/dmg.sh 0.3.0    sets that version first
set -euo pipefail
cd "$(dirname "$0")/.."
PLIST=Resources/Info.plist
NOW=$(plutil -extract CFBundleShortVersionString raw "$PLIST")
VERSION=${1:-$NOW}
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Version must look like 1.2 or 1.2.3, not “$VERSION”"; exit 1; }
if [ "$VERSION" != "$NOW" ]; then
  # Written as text so the rest of the file keeps its layout.
  BUILD=$(plutil -extract CFBundleVersion raw "$PLIST")
  sed -i '' -e "s|\(<key>CFBundleShortVersionString</key><string>\)[^<]*|\1$VERSION|" -e "s|\(<key>CFBundleVersion</key><string>\)[^<]*|\1$((BUILD + 1))|" "$PLIST"
  echo "Version $NOW -> $VERSION"
fi
./scripts/build.sh
OUT="dist/DevTools-$VERSION.dmg" STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p dist
cp -R build/DevTools.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname "DevTools $VERSION" -srcfolder "$STAGE" -format ULFO "$OUT"
ID=$(codesign -dvv build/DevTools.app 2>&1 | sed -n 's/^Authority=//p' | head -1)
[ -z "$ID" ] || codesign --force --timestamp=none -s "$ID" "$OUT"
hdiutil verify -quiet "$OUT"
echo "Made $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
