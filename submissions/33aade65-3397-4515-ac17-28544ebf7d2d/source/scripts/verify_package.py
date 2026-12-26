#!/usr/bin/env python3
"""Verify the signed PHK and restore it using the host's single executable convention."""
from pathlib import Path
import os, base64, hashlib, json, plistlib, re, shutil, subprocess, sys, tempfile, zipfile, struct
ROOT=Path(__file__).resolve().parents[1]
manifest=json.loads((ROOT/'manifest.json').read_text())
package=Path(sys.argv[1]) if len(sys.argv)>1 else Path(os.environ.get('MEDIA_BUILD_DIR') or ROOT/'build')/(manifest['id']+'-'+str(manifest['build'])+'.phk')
def mounts():
    data=plistlib.loads(subprocess.check_output(['/usr/bin/hdiutil','info','-plist']))
    return {e['mount-point'] for i in data.get('images',[]) for e in i.get('system-entities',[]) if e.get('mount-point') and 'MediaDownloader-' in e['mount-point']}
prior=mounts()
with tempfile.TemporaryDirectory(prefix='media-phk-verify-') as directory:
    temp=Path(directory);app=temp/'ResourceDownloader.app';contents=app/'Contents';total=0
    with zipfile.ZipFile(package) as z:
        assert z.namelist()==['window.bin']
        with z.open('window.bin') as stream:
            size=struct.unpack('>I',stream.read(4))[0];assert 0<size<1024*1024
            envelope=json.loads(stream.read(size));payload=base64.b64decode(envelope['manifest'],validate=True);m=json.loads(payload)
            assert m['format']==6 and m['action']=='native.window'
            for field in ['id','build','name','summary','authorName','permissions']:assert m[field]==manifest[field],field
            public=base64.b64decode(envelope['publicKey'],validate=True);signature=base64.b64decode(envelope['signature'],validate=True)
            assert len(public)==32 and len(signature)==64
            (temp/'public.der').write_bytes(bytes.fromhex('302a300506032b6570032100')+public)
            (temp/'payload').write_bytes(payload);(temp/'signature').write_bytes(signature)
            candidates=[shutil.which('openssl'),'/opt/homebrew/opt/openssl@3/bin/openssl','/usr/local/opt/openssl@3/bin/openssl']
            openssl=next(p for p in candidates if p and Path(p).is_file() and subprocess.check_output([p,'version']).startswith(b'OpenSSL 3'))
            subprocess.run([openssl,'pkeyutl','-verify','-pubin','-keyform','DER','-inkey',str(temp/'public.der'),'-rawin','-in',str(temp/'payload'),'-sigfile',str(temp/'signature')],check=True)
            assert 0<len(m['files'])<=256;names=set()
            for item in m['files']:
                path=item['path'];assert all(re.fullmatch(r'[A-Za-z0-9_-][A-Za-z0-9._-]*',part) for part in path.split('/'))
                assert path.lower() not in names;names.add(path.lower());assert 0<=item['size']<=256*1024**2
                total+=item['size'];assert total<=512*1024**2
                target=contents/path;assert target.resolve().is_relative_to(contents.resolve());target.parent.mkdir(parents=True,exist_ok=True)
                digest=hashlib.sha256();remaining=item['size']
                with target.open('wb') as output:
                    while remaining:
                        data=stream.read(min(1024*1024,remaining));assert data;remaining-=len(data);digest.update(data);output.write(data)
                assert digest.hexdigest()==item['sha256'],path
            assert stream.read(1)==b''
    info=plistlib.loads((contents/'Info.plist').read_bytes());assert info['CFBundleIdentifier']=='local.niuma.plugin.'+manifest['id'] and info['CFBundleExecutable']=='PluginApp'
    executable=contents/'MacOS/PluginApp';executable.chmod(0o755)
    subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(app)],check=True)
    assert subprocess.check_output(['/usr/bin/lipo','-archs',str(executable)],text=True).strip()=='arm64'
    subprocess.run([str(executable),'--verify-engines'],check=True,timeout=120)
    subprocess.run([sys.executable,str(ROOT/'scripts/verify_window.py'),str(app)],check=True,timeout=60)
    subprocess.run([sys.executable,str(ROOT/'scripts/verify_download_exit.py'),str(app)],check=True,timeout=60)
assert mounts()==prior,'Engine verification left a private mounted image'
print('PASS PHK signature, manifest, file hashes, restored app codesign, arm64, actual bundled engines, window lifecycle, Esc does not quit, Command-Q, download exit protection and mount cleanup')
print('Package SHA-256:',hashlib.sha256(package.read_bytes()).hexdigest())
print('Author fingerprint:',hashlib.sha256(public).hexdigest())
