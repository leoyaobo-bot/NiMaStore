"""Verify the PHK envelope and run integration tests on its actual executable."""
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

package = Path(sys.argv[1])
candidates = [shutil.which('openssl'), '/opt/homebrew/opt/openssl@3/bin/openssl',
              '/usr/local/opt/openssl@3/bin/openssl']
openssl = next(p for p in candidates if p and Path(p).is_file()
               and subprocess.check_output([p, 'version']).startswith(b'OpenSSL 3'))
with zipfile.ZipFile(package) as archive:
    assert archive.namelist() == ['plugin.json']
    envelope = json.loads(archive.read('plugin.json'))
payload = base64.b64decode(envelope['manifest'], validate=True)
public = base64.b64decode(envelope['publicKey'], validate=True)
signature = base64.b64decode(envelope['signature'], validate=True)
assert len(public) == 32 and len(signature) == 64
manifest = json.loads(payload)
assert manifest['format'] == 5 and manifest['action'] == 'native.toggle'
assert manifest['permissions'] == ['power.assertions']
assert manifest['name']['zh-Hans'] == '禁止休眠'
assert manifest['authorName'] == 'leoyaobo-bot' and manifest['build'] == 2
program = base64.b64decode(manifest['program'], validate=True)
assert len(program) <= 512 * 1024
with tempfile.TemporaryDirectory(prefix='keep-awake-package-') as folder:
    root = Path(folder)
    (root/'public.der').write_bytes(bytes.fromhex('302a300506032b6570032100') + public)
    (root/'payload').write_bytes(payload)
    (root/'signature').write_bytes(signature)
    subprocess.run([openssl, 'pkeyutl', '-verify', '-pubin', '-keyform', 'DER',
                    '-inkey', str(root/'public.der'), '-rawin', '-in', str(root/'payload'),
                    '-sigfile', str(root/'signature')], check=True)
    worker = root/'worker'
    worker.write_bytes(program)
    worker.chmod(0o700)
    arch = subprocess.check_output(['/usr/bin/lipo', '-archs', str(worker)], text=True).strip()
    assert arch == 'arm64', arch
    print('Verified signature, permissions, author, build, arm64 and program size.', flush=True)
    subprocess.run([sys.executable, '-m', 'unittest', 'discover', '-s',
                    str(Path(__file__).parent), '-p', 'test_*.py', '-v'],
                   env=dict(os.environ, KEEP_AWAKE_WORKER=str(worker)), check=True)
print('Package SHA-256:', hashlib.sha256(package.read_bytes()).hexdigest())
print('Public author fingerprint:', hashlib.sha256(public).hexdigest())
