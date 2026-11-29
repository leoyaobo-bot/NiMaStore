"""Sign a window plugin inventory and stream its files into one offline package."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('app', type=Path)
parser.add_argument('output', type=Path)
parser.add_argument('--key', type=Path, required=True)
parser.add_argument('--openssl', required=True)
parser.add_argument('--build', type=int, default=1)
args = parser.parse_args()
root = args.app / 'Contents'
files = sorted(p for p in root.rglob('*') if p.is_file())
entries = []
for path in files:
    with path.open('rb') as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    entries.append(dict(path=path.relative_to(root).as_posix(), size=path.stat().st_size, sha256=digest.hexdigest()))
manifest = dict(format=3, id='d12893f2-46ff-496d-ad33-2eb10869c44b', build=args.build,
                action='application.window', name={'en':'PDF Conversion Tool','zh-Hans':'PDF转换工具'},
                summary={'zh-Hans':'可将 Word、PowerPoint 文件和图片转成 PDF，断网也能用。','en':'Convert Word documents, PowerPoint presentations, and images to PDF, even offline.'},
                permissions=['files.userSelected'], files=entries)
with tempfile.TemporaryDirectory() as tmp:
    payload = Path(tmp) / 'manifest'
    payload.write_bytes(json.dumps(manifest,ensure_ascii=False,separators=(',',':')).encode())
    pub = subprocess.check_output([args.openssl,'pkey','-in',args.key,'-pubout','-outform','DER'])
    if len(pub)!=44 or pub[:12]!=bytes.fromhex('302a300506032b6570032100'):
        raise ValueError('Expected an Ed25519 publisher key')
    sig = subprocess.check_output([args.openssl,'pkeyutl','-sign','-rawin','-inkey',args.key,'-in',payload])
    receipt = json.dumps({k:base64.b64encode(v).decode() for k,v in dict(
        manifest=payload.read_bytes(), publicKey=pub[12:], signature=sig).items()}, separators=(',',':')).encode()
    with args.output.open('wb') as out:
        out.write(b'HHPLUG3\n'+struct.pack('>I', len(receipt))+receipt)
        for path in files:
            with path.open('rb') as source:
                shutil.copyfileobj(source, out, 1 << 20)
