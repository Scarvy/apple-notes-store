#!/bin/sh
# Builds dist/Notes Export.app (release, this Mac's architecture) and signs it with SIGNING_IDENTITY,
# else the first Developer ID or Apple Development identity, else ad hoc. A stable signature keeps the
# app's Full Disk Access across rebuilds.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product NotesExportApp
app="dist/Notes Export.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/NotesExportApp" "$app/Contents/MacOS/NotesExport"
cp Resources/Info.plist "$app/Contents/Info.plist"
identity="${SIGNING_IDENTITY:-$(security find-identity -v -p codesigning \
    | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p;s/.*"\(Apple Development:.*\)"/\1/p' | head -1)}"
codesign --force --options runtime --sign "${identity:--}" "$app"
echo "Built $app (signed by ${identity:-ad hoc})"
