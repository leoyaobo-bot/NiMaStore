#!/usr/bin/env python3
"""Fetch pinned, checksum-verified runtimes into a private compressed resource image."""
from pathlib import Path
import concurrent.futures, hashlib, json, subprocess, zipfile, shutil
ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / '.cache' / 'engines'
STAGE = CACHE / 'volume'
ASSETS = [
 ('yt-dlp', 'https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.23/yt-dlp_macos', '57654854886d0398a798895aadf5173e2749fbb5e249b9f3728022ab376e11fb'),
 ('deno.zip', 'https://github.com/denoland/deno/releases/download/v2.9.8/deno-aarch64-apple-darwin.zip', '9f0bf660393da2eaff044cdc7444cb08c73f235849b61d224d825a194ce7c98e'),
]
def fetch(asset):
    name, url, expected = asset
    path = CACHE / name
    if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        part = path.with_suffix(path.suffix + '.part')
        subprocess.run(['curl','--fail','--location','--retry','5','--retry-all-errors','--continue-at','-','--connect-timeout','20','--max-time','600','--silent','--show-error',url,'-o',str(part)], check=True)
        if hashlib.sha256(part.read_bytes()).hexdigest() != expected:
            part.unlink()
            raise ValueError('Checksum mismatch: ' + name)
        part.replace(path)
    print('Verified', name, flush=True)
    return path

def main():
    STAGE.mkdir(parents=True, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(fetch, ASSETS))
    for name in ['yt-dlp']:
        shutil.copy2(CACHE/name, STAGE/name)
    with zipfile.ZipFile(CACHE/'deno.zip') as z:
        (STAGE/'deno').write_bytes(z.read('deno'))
    for name in ['yt-dlp','deno']:
        (STAGE/name).chmod(0o755)
    subprocess.run(['python3', str(ROOT/'scripts/build_ffmpeg.py')], check=True)
    shutil.copy2(ROOT/'.cache/ffmpeg/ffmpeg-8.0.1/COPYING.GPLv3', STAGE/'COPYING.GPLv3')
    notices = ROOT/'THIRD_PARTY.md'
    if notices.exists(): shutil.copy2(notices, STAGE/'THIRD_PARTY.md')
    resources = ROOT/'Resources'
    resources.mkdir(exist_ok=True)
    subprocess.run(['/usr/bin/hdiutil','create','-ov','-format','ULMO','-fs','HFS+','-volname','ResourceDownloaderEngines','-srcfolder',str(STAGE),str(resources/'MediaEngines.dmg')],check=True)
    lock = [dict(name=n,url=u,sha256=h) for n,u,h in ASSETS]
    (ROOT/'scripts'/'engines.lock.json').write_text(json.dumps(lock, indent=2)+'\n')
    print('Created', resources/'MediaEngines.dmg', flush=True)
if __name__ == '__main__': main()
