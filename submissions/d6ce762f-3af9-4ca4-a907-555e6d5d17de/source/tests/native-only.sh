#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
if grep -Ein 'WebKit|WKWebView|evaluateJavaScript|callAsyncJavaScript' Sources/*.swift build.sh; then exit 1; fi
if [ -n "${1:-}" ]; then
  if otool -L "$1/Contents/MacOS/PluginApp" | grep -i WebKit; then exit 1; fi
  if grep -REi 'document\.|\.click\(|webkit\.' "$1/Contents/Resources/ui"; then exit 1; fi
fi
