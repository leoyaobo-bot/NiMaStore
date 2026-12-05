#!/usr/bin/env python3
"""Test actual AppKit download exit protection and private image cleanup."""
from pathlib import Path
import plistlib, subprocess, sys
root = Path(__file__).resolve().parents[1]
app = Path(sys.argv[1]) if len(sys.argv) > 1 else root/'build/ResourceDownloader.app'
def mounts():
    data = plistlib.loads(subprocess.check_output(['hdiutil', 'info', '-plist']))
    return {e['mount-point'] for i in data.get('images', []) for e in i.get('system-entities', []) if 'MediaDownloader-' in e.get('mount-point', '')}
before = mounts()
try:
    result = subprocess.run([str(app/'Contents/MacOS/PluginApp'), '--verify-download-exit'], capture_output=True, text=True, timeout=50)
except subprocess.TimeoutExpired as error:
    print(error.stdout, error.stderr)
    raise
print(result.stdout, end='')
print(result.stderr, end='', file=sys.stderr)
assert result.returncode == 0, result.returncode
assert 'Verified download Esc ignored' in result.stdout, 'Esc unexpectedly exited during download'
for marker in ['Verified download close confirmation shown', 'Verified continue download kept window open', 'Verified explicit download exit confirmed']:
    assert marker in result.stdout, marker
assert mounts() == before, 'Confirmed exit left engine image mounted'
print('PASS actual download Esc ignored, close prompt, continue download, confirmed exit and mount cleanup')
