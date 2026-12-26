#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" -gt 1 || ( "$#" -eq 1 && "$1" != "--app" ) ]]; then
    echo "Usage: $0 [--app]" >&2
    exit 2
fi
build="${NIUMA_BUILD_DIR:-$PWD/build}"
mkdir -p "$build"
stage="$(mktemp -d "$build/.pdf-plugin.XXXXXXXX")"
trap 'rm -r "$stage"' EXIT
app="$stage/Tool.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Sources/Info.plist "$contents/Info.plist"
cp -X Resources/{OfflineOffice,LegacyOffice}.dmg "$contents/Resources/"
cp -RX Sources/{en,zh-Hans}.lproj "$contents/Resources/"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 -module-name PDFConversionPlugin \
    Sources/{PDFPluginApp,OfflineOfficeComponent,WordPDFEngine,PDFConversionView,PDFSplit}.swift Sources/Localization.swift -o "$contents/MacOS/PluginApp"
codesign --force --sign "${NIUMA_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
if [[ "${1:-}" == "--app" ]]; then
    if [[ -e "$build/PDFConversion.app" ]]; then
        mv "$build/PDFConversion.app" "$stage/previous.app"
    fi
    if ! mv "$app" "$build/PDFConversion.app"; then
        [[ ! -e "$stage/previous.app" ]] || mv "$stage/previous.app" "$build/PDFConversion.app"
        exit 1
    fi
    printf '%s\n' "$build/PDFConversion.app"
    exit 0
fi
args=(pack "$PWD" "$stage/PDFConversion.phk" --app "$app")
if [[ -n "${PHK_AUTHOR_KEY:-}" ]]; then args+=(--key "$PHK_AUTHOR_KEY"); fi
python3 "${SKILL_DIR:-../../../sdk}/phk.py" "${args[@]}"
mv "$stage/PDFConversion.phk" "$build/PDFConversion.phk"
printf '%s\n' "$build/PDFConversion.phk"
