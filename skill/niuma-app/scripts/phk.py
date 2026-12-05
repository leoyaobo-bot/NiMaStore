#!/usr/bin/env python3
"""Package an offline page, native menu switch or signed macOS window app for Happy Horse. Requires Python 3 and OpenSSL 3."""
import argparse
import base64
import hashlib
import json
import os
import plistlib
import re
import struct
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid
import zipfile
import zlib

def openssl(*args, output=None):
    candidates = [os.environ.get("PHK_OPENSSL"), shutil.which("openssl"),
                  "/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/opt/openssl@3/bin/openssl"]
    for candidate in filter(None, candidates):
        if Path(candidate).is_file() and subprocess.check_output([candidate, "version"]).startswith(b"OpenSSL 3"):
            return subprocess.check_output([candidate, *map(str, args)], stderr=None)
    raise ValueError("Install OpenSSL 3 (brew install openssl@3) or set PHK_OPENSSL.")

def target_platform(action):
    # These are signed runtime profiles, independent of the author's workstation.
    return {"native.toggle": "macos", "native.window": "macos", "web.offline": "web"}[action]


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()

def b64(data):
    return base64.b64encode(data).decode()

ICON_LIMIT = 128 * 1024

def validate_icon(data):
    if (len(data) > ICON_LIMIT or len(data) < 33 or
            not data.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")):
        raise ValueError("icon.png must be a square PNG up to 512 px and 128 KiB.")
    width, height = struct.unpack_from(">II", data, 16)
    if width != height or not 1 <= width <= 512:
        raise ValueError("icon.png must be square, from 1 to 512 pixels per side.")
    pos = 8
    compressed = bytearray()
    while pos + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, pos)
        end = pos + 8 + size
        if end + 4 > len(data) or zlib.crc32(data[pos + 4:end]) != int.from_bytes(data[end:end+4], "big"):
            break
        if kind == b"acTL":
            raise ValueError("Use a still PNG for icon.png.")
        if kind == b"IDAT":
            compressed.extend(data[pos + 8:end])
        pos = end + 4
        if kind == b"IEND":
            if size or pos != len(data):
                break
            decoder = zlib.decompressobj()
            try:
                # Upper bound for a 512-square, 16-bit RGBA image incl. interlace filter bytes.
                pixels = decoder.decompress(compressed, 512 * 512 * 8 + 2048)
            except zlib.error:
                break
            if pixels and decoder.eof and not decoder.unused_data:
                return
            break
    raise ValueError("icon.png is incomplete or invalid.")

def identity(key):
    key.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not key.exists():
        with tempfile.TemporaryDirectory(dir=key.parent) as folder:
            fresh = Path(folder)/"new.pem"
            openssl("genpkey", "-algorithm", "ED25519", "-out", fresh)
            fresh.chmod(0o600)
            os.link(fresh, key)
    der = openssl("pkey", "-in", key, "-pubout", "-outform", "DER")
    if len(der) != 44 or der[:12].hex() != "302a300506032b6570032100":
        raise ValueError("Expected an Ed25519 author identity")
    return der[12:]

def sign(payload, key):
    with tempfile.TemporaryDirectory() as temp:
        file = Path(temp)/"payload"
        file.write_bytes(payload)
        return openssl("pkeyutl", "-sign", "-rawin", "-inkey", key, "-in", file)

SWIFT_STARTER = """import Darwin

// Initialize your feature before signaling ready. Closing stdin stops the tool.
var byte = UInt8(ascii: "R")
guard write(STDOUT_FILENO, &byte, 1) == 1 else { exit(1) }
while read(STDIN_FILENO, &byte, 1) < 0 && errno == EINTR {}
"""

def native_program(folder):
    if not shutil.which("xcrun"):
        raise ValueError("Building a native switch requires an Apple silicon Mac and Swift. On macOS install Command Line Tools with xcode-select --install, then retry.")
    if subprocess.run(["xcrun", "--find", "swiftc"], capture_output=True).returncode:
        raise ValueError("Swift compiler missing. Install macOS Command Line Tools with xcode-select --install, then retry.")
    sources = sorted(folder.glob("*.swift"))
    if not sources:
        raise ValueError("Add main.swift to the native project.")
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "worker"
        subprocess.run(["xcrun", "swiftc", "-O", "-target", "arm64-apple-macosx15.0",
                        *sources, "-o", exe], check=True)
        if exe.stat().st_size > 512*1024:
            raise ValueError("Compiled program exceeds 512 KiB.")
        return b64(exe.read_bytes())

def managed_window(plist):
    if "NiMaManagedWindow" not in plist:
        return None
    if (plist["NiMaManagedWindow"] != "1" or plist.get("LSUIElement") is not True
            or plist.get("LSBackgroundOnly", False) is not False):
        raise ValueError('Managed windows require NiMaManagedWindow="1", LSUIElement=true and no LSBackgroundOnly.')
    return "1"


def pack_window(manifest, app, key, dest):
    if app is None or manifest.pop("permissions") != ["native.application"]:
        raise ValueError("Supply --app Tool.app and declare native.application.")
    del manifest["type"]
    contents = app / "Contents"
    plist = plistlib.loads((contents / "Info.plist").read_bytes())
    if managed_window(plist):
        manifest["managedWindow"] = "1"
    if (plist.get("CFBundleIdentifier") != "local.niuma.plugin." + manifest["id"]
            or plist.get("CFBundleExecutable") != "PluginApp"):
        raise ValueError("Set CFBundleIdentifier to local.niuma.plugin.<id> and CFBundleExecutable to PluginApp.")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    inventory = []
    names = set()
    total = 0
    for path in sorted(contents.rglob("*")):
        if path.is_symlink():
            raise ValueError(f"Package real files instead of symlinks: {path.name}")
        if path.is_dir():
            continue
        name = path.relative_to(contents).as_posix()
        if (not path.is_file() or len(name) > 240 or name.lower() in names
                or not all(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]*", part) for part in name.split("/"))):
            raise ValueError(f"Unsupported bundle path: {name}")
        names.add(name.lower())
        size = path.stat().st_size
        total += size
        if len(names) > 256 or size > 256 * 1024**2 or total > 512 * 1024**2:
            raise ValueError("Window inventory exceeds the package limits.")
        with path.open("rb") as f:
            digest = hashlib.sha256()
            for block in iter(lambda: f.read(1 << 20), b""):
                digest.update(block)
        inventory.append(dict(path=name, size=size, sha256=digest.hexdigest()))
    if not {"macos/pluginapp", "_codesignature/coderesources", "info.plist"} <= names:
        raise ValueError("Missing executable, Info.plist or code signature.")
    manifest.update(format=6, action="native.window", permissions=["native.application"], files=inventory)
    payload = encode(manifest)
    public = identity(key)
    receipt = encode(dict(manifest=b64(payload), publicKey=b64(public), signature=b64(sign(payload, key))))
    if len(receipt) > 1024 * 1024:
        raise ValueError("Signed window receipt exceeds 1 MiB.")
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        output = Path(tmp) / "archive"
        with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_STORED) as archive:
            with archive.open("window.bin", "w") as stream:
                stream.write(struct.pack(">I", len(receipt)) + receipt)
                for entry in inventory:
                    with (contents / entry["path"]).open("rb") as f:
                        shutil.copyfileobj(f, stream, 1 << 20)
        output.replace(dest)
    print(dest, "platform:", target_platform(manifest["action"]), "author fingerprint", hashlib.sha256(public).hexdigest())

def pack(folder, key, dest, app=None):
    m = json.loads((folder/"manifest.json").read_text())
    native = m.get("type") == "native.toggle"
    expected = {"id","name","summary","authorName","build"}
    window = m.get("type") == "native.window"
    if native or window:
        expected.update(("type", "permissions"))
    if set(m) != expected or str(uuid.UUID(m["id"])) != m["id"]:
        raise ValueError("Keep the generated UUID and the fields in the template")
    for field, limit in [("name",24),("summary",120)]:
        if set(m[field]) != {"en","zh-Hans"} or not all(isinstance(v,str) and v.strip() and v.isprintable() and len(v)<=limit for v in m[field].values()):
            raise ValueError(f"{field}: supply Chinese and English, 1–{limit} characters")
    if type(m["build"]) != int or not 1<=m["build"]<=2147483647 or not isinstance(m["authorName"],str) or not m["authorName"].strip() or not m["authorName"].isprintable() or len(m["authorName"])>32:
        raise ValueError("Invalid build or authorName")
    icon_path = folder / "icon.png"
    if icon_path.is_symlink() or (icon_path.exists() and not icon_path.is_file()):
        raise ValueError("Place a regular icon.png beside manifest.json.")
    if icon_path.is_file():
        with icon_path.open("rb") as stream:
            icon = stream.read(ICON_LIMIT + 1)
        validate_icon(icon)
        m["iconPNG"] = b64(icon)
    if window:
        return pack_window(m, app, key, dest)
    if app is not None:
        raise ValueError("--app requires a native.window manifest.")
    if native:
        if m["permissions"] not in ([], ["power.assertions"]):
            raise ValueError("Native switches support no permissions or power.assertions.")
        del m["type"]
        m.update(format=5, action="native.toggle", program=native_program(folder))
    else:
        page=(folder/"index.html").read_text()
        if not page.strip() or len(page.encode())>512*1024:
            raise ValueError("index.html must contain 1–524288 bytes")
        m.update(format=4,action="web.offline",permissions=[],html=page)
    payload=encode(m)
    public=identity(key)
    envelope=encode(dict(manifest=b64(payload),publicKey=b64(public),signature=b64(sign(payload,key))))
    if len(envelope)>1024*1024: raise ValueError("Signed package exceeds 1 MiB")
    with tempfile.TemporaryDirectory(dir=dest.parent) as temp:
        output=Path(temp)/"archive"
        with zipfile.ZipFile(output,"w",compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("plugin.json",envelope)
        output.replace(dest)
    print(dest, "platform:", target_platform(m["action"]), "author fingerprint", hashlib.sha256(public).hexdigest())

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    commands=parser.add_subparsers(dest="command",required=True)
    init=commands.add_parser("init")
    init.add_argument("project",type=Path)
    types = init.add_mutually_exclusive_group()
    types.add_argument("--native-window", action="store_true", help="Package an independently built macOS window app")
    types.add_argument("--native-switch", action="store_true", help="Create a Swift menu switch project")
    build=commands.add_parser("pack")
    build.add_argument("project",type=Path)
    build.add_argument("output",type=Path)
    build.add_argument("--app", type=Path, help="Signed native window .app bundle")
    build.add_argument("--key",type=Path,default=Path.home()/".happyhorse"/"author.pem")
    args=parser.parse_args()
    if args.command=="init":
        args.project.mkdir()
        m=dict(id=str(uuid.uuid4()),name={"zh-Hans":"我的工具","en":"My Tool"},summary={"zh-Hans":"整理输入的文字。","en":"Organize the text you enter."},authorName="My Studio",build=1)
        if args.native_window:
            m.update(type="native.window", permissions=["native.application"])
        if args.native_switch:
            m.update(type="native.toggle", permissions=[])
            (args.project/"main.swift").write_text(SWIFT_STARTER)
        (args.project/"manifest.json").write_text(json.dumps(m,indent=2,ensure_ascii=False)+"\n")
        if not args.native_switch and not args.native_window:
            (args.project/"index.html").write_text('<!doctype html><meta charset="utf-8"><h1>Hello, Happy Horse!</h1>\n')
    else:
        pack(args.project,args.key,args.output,args.app)
if __name__=="__main__":
    try: main()
    except (ValueError,OSError,subprocess.SubprocessError) as error: raise SystemExit(str(error))
