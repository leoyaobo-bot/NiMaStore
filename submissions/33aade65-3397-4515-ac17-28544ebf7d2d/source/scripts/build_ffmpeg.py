#!/usr/bin/env python3
"""Build a small LGPL-only merger from the signed official FFmpeg release."""
from pathlib import Path
import hashlib, json, os, shutil, subprocess, tarfile
ROOT=Path(__file__).resolve().parents[1]
CACHE=ROOT/'.cache'/'ffmpeg'
VERSION='8.0.1'
FLAGS=['--disable-everything','--disable-autodetect','--disable-doc','--disable-debug','--enable-small','--enable-ffmpeg','--enable-ffprobe','--enable-securetransport','--enable-protocol=file,http,https,tcp,tls,crypto','--enable-demuxer=mov,matroska,mpegts,hls,concat,aac,mp3,ogg,flv,avi','--enable-muxer=mp4,mov,matroska,webm,mpegts,adts,mp3,ogg','--enable-parser=aac,h264,hevc,opus,vp9,mpegaudio,mpeg4video','--enable-decoder=aac,h264,hevc,opus,vp9,mp3,png,mjpeg,wrapped_avframe,mpeg4','--enable-bsf=aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb,vp9_superframe','--enable-filter=anull,null,color,testsrc,sine,format,scale,aformat,aresample','--enable-indev=lavfi','--enable-encoder=mpeg4,aac','--extra-cflags=-mmacosx-version-min=15.0','--extra-ldflags=-mmacosx-version-min=15.0']
def main():
    CACHE.mkdir(parents=True,exist_ok=True)
    tar=CACHE/f'ffmpeg-{VERSION}.tar.xz'
    for name,url in [(tar.name,f'https://ffmpeg.org/releases/{tar.name}'),(tar.name+'.asc',f'https://ffmpeg.org/releases/{tar.name}.asc'),('ffmpeg-devel.asc','https://ffmpeg.org/ffmpeg-devel.asc')]:
        target=CACHE/name
        if not target.exists():subprocess.run(['curl','-fL','--retry','3','--retry-all-errors','--silent','--show-error',url,'-o',str(target)],check=True)
    keyhome=CACHE/'gnupg';keyhome.mkdir(mode=0o700,exist_ok=True)
    subprocess.run(['gpg','--no-autostart','--homedir',str(keyhome),'--batch','--import',str(CACHE/'ffmpeg-devel.asc')],check=True,stdout=subprocess.DEVNULL)
    subprocess.run(['gpg','--no-autostart','--homedir',str(keyhome),'--batch','--verify',str(tar)+'.asc',str(tar)],check=True)
    src=CACHE/f'ffmpeg-{VERSION}'
    if not src.exists():
        with tarfile.open(tar) as archive:
            for item in archive.getmembers():
                if not (CACHE/item.name).resolve().is_relative_to(CACHE.resolve()):raise ValueError('Unsafe archive path')
            archive.extractall(CACHE)
    marker=CACHE/'build-flags.json'
    if not marker.exists() or json.loads(marker.read_text())!=FLAGS or not (src/'ffmpeg').exists():
        log=CACHE/'build.log'
        with log.open('w') as stream:
            subprocess.run(['./configure',*FLAGS],cwd=src,stdout=stream,stderr=subprocess.STDOUT,check=True)
            subprocess.run(['make','-j',str(min(os.cpu_count() or 4,10))],cwd=src,stdout=stream,stderr=subprocess.STDOUT,check=True)
        marker.write_text(json.dumps(FLAGS))
    volume=ROOT/'.cache/engines/volume';volume.mkdir(parents=True,exist_ok=True)
    for name in ['ffmpeg','ffprobe']:
        shutil.copy2(src/name,volume/name);(volume/name).chmod(0o755)
    shutil.copy2(src/'COPYING.LGPLv2.1',volume/'FFmpeg.LICENSE')
    (volume/'FFmpeg.README').write_text('FFmpeg '+VERSION+'\nSource: https://ffmpeg.org/releases/'+tar.name+'\nSHA256: '+hashlib.sha256(tar.read_bytes()).hexdigest()+'\nOfficial PGP release signature verified with isolated keyring.\nConfigure flags:\n'+'\n'.join(FLAGS)+'\nNo GPL/nonfree/external codec libraries enabled.\n')
    print('Built LGPL-only FFmpeg',VERSION,flush=True)
if __name__=='__main__':main()
