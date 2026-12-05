# Bundled runtime notices

The engine resource image contains unmodified upstream executables. Sources and release checksums are pinned in scripts/engines.lock.json; do not use an arbitrary replacement downloaded from a mirror.

- yt-dlp 2026.11.23: https://github.com/yt-dlp/yt-dlp/releases/tag/2026.11.23 . Project source https://github.com/yt-dlp/yt-dlp/tree/2026.11.23 . Source project license Unlicense; the standalone executable includes third-party components and is distributed under GPLv3+; see upstream LICENSE and README licensing section.
- Deno 2.9.8: https://github.com/denoland/deno/releases/tag/v2.9.8 . Source https://github.com/denoland/deno/tree/v2.9.8 . MIT license, Copyright the Deno authors. Upstream also contains third-party component notices.
- FFmpeg / ffprobe 8.0.1: built locally from https://ffmpeg.org/releases/ffmpeg-8.0.1.tar.xz after verifying the official detached PGP release signature. Build uses only LGPL components, no GPL/nonfree external codec libraries. FFmpeg.LICENSE (LGPL2.1+) and FFmpeg.README in the resource image contain license, source hash and the exact build configuration. Rebuild script: scripts/build_ffmpeg.py.

The current artifact is a local development/test build, not a marketplace publication. Preserve these notices and upstream obligations before redistribution. No upstream project is affiliated with this application.
