#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--app" ) ]]; then echo "Usage: $0 [--app]" >&2; exit 2; fi
[[ -f Resources/MediaEngines.dmg ]] || { echo "Run python3 scripts/prepare_engines.py first." >&2; exit 1; }
build="${MEDIA_BUILD_DIR:-$PWD/build}"
mkdir -p "$build"
app="$build/ResourceDownloader.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X Sources/Info.plist "$app/Contents/Info.plist"
cp -X Resources/MediaEngines.dmg "$app/Contents/Resources/MediaEngines.dmg"
cp -X THIRD_PARTY.md "$app/Contents/Resources/THIRD_PARTY.md"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 Sources/*.swift -o "$app/Contents/MacOS/PluginApp"
# hdiutil adds Finder metadata to its output; strip only signing-incompatible metadata from our generated app.
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$app" 2>/dev/null || true
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if [[ "${1:-}" == "--app" ]]; then printf '%s\n' "$app"; exit 0; fi
name="$(python3 -c 'import json; m=json.load(open("manifest.json")); print(m["id"]+"-"+str(m["build"])+".phk")')"
output="${MEDIA_PACKAGE_OUTPUT:-$build/$name}"
python3 "${SKILL_DIR:-../../../sdk}/phk.py" pack "$PWD" "$output" --app "$app"
