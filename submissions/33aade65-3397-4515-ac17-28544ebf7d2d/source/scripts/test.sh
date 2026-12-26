#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/media-downloader-tests.XXXXXX")"
cleanup() {
    if [[ -n "${mounted:-}" ]]; then hdiutil detach "$mounted" -quiet || return 1; fi
    rm -r "$work"
}
trap cleanup EXIT
export MEDIA_DIAGNOSTICS_DIR="$work/diagnostics"
engine="${MEDIA_ENGINE_DIR:-}"
if [[ -z "$engine" ]]; then
    engine="$work/engines"
    mkdir "$engine"
    hdiutil attach -readonly -nobrowse -quiet -mountpoint "$engine" Resources/MediaEngines.dmg
    mounted="$engine"
fi
[[ -x "$engine/yt-dlp" && -x "$engine/ffmpeg" ]] || { echo "Prepare engines first." >&2; exit 1; }
xcrun swiftc -swift-version 5 -parse-as-library Sources/MediaModels.swift Sources/MediaSupport.swift Sources/MediaService.swift Sources/TencentVideo.swift Tests/MediaServiceTests.swift Tests/DownloadTransferTests.swift Tests/AnalysisRetryTests.swift Tests/TencentVideoTests.swift -o "$work/service-tests"
"$work/service-tests" "$engine"
cat > "$work/PanelTestMain.swift" <<'SWIFT'
import AppKit
@main struct TestMain {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        PanelLayoutTests.run()
        ThumbnailLayoutTests.run()
        ListLayoutTests.run()
        try await VideoCoverTests.run()
        try await DownloaderModelTests.run()
    }
}
SWIFT
xcrun swiftc -swift-version 5 -parse-as-library Sources/MediaModels.swift Sources/MediaSupport.swift Sources/MediaService.swift Sources/TencentVideo.swift Sources/DownloaderUI.swift Tests/PanelLayoutTests.swift Tests/ThumbnailLayoutTests.swift Tests/ListLayoutTests.swift Tests/DownloaderModelTests.swift Tests/VideoCoverTests.swift "$work/PanelTestMain.swift" -o "$work/panel-tests"
"$work/panel-tests"
xcrun swiftc -typecheck -swift-version 5 -target arm64-apple-macosx15.0 Sources/*.swift
