#!/usr/bin/env python3
"""Exercise the actual AppKit window lifecycle, removed Esc shortcut and Command-Q."""
from pathlib import Path
import plistlib, subprocess, sys
root = Path(__file__).resolve().parents[1]
app = Path(sys.argv[1]) if len(sys.argv) > 1 else root/'build/ResourceDownloader.app'
def mounts():
    data = plistlib.loads(subprocess.check_output(['hdiutil', 'info', '-plist']))
    return {e['mount-point'] for i in data.get('images', []) for e in i.get('system-entities', []) if 'MediaDownloader-' in e.get('mount-point', '')}
before = mounts()
result = subprocess.run([str(app/'Contents/MacOS/PluginApp'), '--verify-window'], capture_output=True, text=True, timeout=45)
print(result.stdout, end='')
print(result.stderr, end='', file=sys.stderr)
assert result.returncode == 0, result.returncode
assert 'Verified visible floating panel after auxiliary window close' in result.stdout, 'App exited before window lifecycle check'
assert 'Verified idle Esc does not close the window' in result.stdout, 'Esc still exits the app'
assert 'Verified Command-Q exit requested' in result.stdout
assert mounts() == before, 'Command-Q left a private engine image mounted'
print('PASS actual window survived startup and Esc, Command-Q exited process, private mount cleaned')
