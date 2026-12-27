#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
skill_dir="${SKILL_DIR:-../../../sdk}"
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/rail-build.XXXXXX")
app="$build_dir/RailTickets.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/ui"
cp -X prototype/station-data.js ui/{codes,rail-inventory,rail-http-order,rail-standby,rail-match}.js ui/sky-{light,dark}.png "$app/Contents/Resources/ui/"
id=$(plutil -extract id raw packaging/manifest.json)
build=$(plutil -extract build raw packaging/manifest.json)
python3 - "$app/Contents/Info.plist" "$id" "$build" <<'PY'
import sys,plistlib
path,identifier,build=sys.argv[1:]
with open(path,"wb") as out:
    plistlib.dump(dict(CFBundleIdentifier="local.niuma.plugin."+identifier,CFBundleExecutable="PluginApp",
        CFBundlePackageType="APPL",CFBundleVersion=build,CFBundleShortVersionString="1.0",CFBundleName="火车票抢票",
        LSMinimumSystemVersion="15.0",LSUIElement=True,NiMaManagedWindow="1",NSHighResolutionCapable=True),out)
PY
app_flags=()
if [[ "${1:-}" == "--app" ]]; then app_flags=(-D RAIL_TEST_ONLY); fi
xcrun swiftc ${app_flags[@]+"${app_flags[@]}"} -swift-version 5 -enable-bare-slash-regex -O -target arm64-apple-macosx15.0 Sources/*.swift -o "$app/Contents/MacOS/PluginApp"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
bash tests/native-only.sh "$app"
echo "$app"
if [[ "${1:-}" == "--app" ]]; then exit 0; fi
mkdir -p dist
python3 "$skill_dir/phk.py" pack packaging "dist/火车票抢票-$build.phk" --app "$app"
