#!/usr/bin/env python3
"""Package an offline page or a sandboxed native menu switch for Happy Horse. Requires Python 3 and OpenSSL 3."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid
import zipfile

def openssl(*args, output=None):
    candidates = [os.environ.get("PHK_OPENSSL"), shutil.which("openssl"),
                  "/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/opt/openssl@3/bin/openssl"]
    for candidate in filter(None, candidates):
        if Path(candidate).is_file() and subprocess.check_output([candidate, "version"]).startswith(b"OpenSSL 3"):
            return subprocess.check_output([candidate, *map(str, args)], stderr=None)
    raise ValueError("Install OpenSSL 3 (brew install openssl@3) or set PHK_OPENSSL.")

def encode(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()

def b64(data):
    return base64.b64encode(data).decode()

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

def pack(folder, key, dest):
    m = json.loads((folder/"manifest.json").read_text())
    native = m.get("type") == "native.toggle"
    expected = {"id","name","summary","authorName","build"}
    if native:
        expected.update(("type", "permissions"))
    if set(m) != expected or str(uuid.UUID(m["id"])) != m["id"]:
        raise ValueError("Keep the generated UUID and the fields in the template")
    for field, limit in [("name",24),("summary",120)]:
        if set(m[field]) != {"en","zh-Hans"} or not all(isinstance(v,str) and v.strip() and v.isprintable() and len(v)<=limit for v in m[field].values()):
            raise ValueError(f"{field}: supply Chinese and English, 1–{limit} characters")
    if type(m["build"]) != int or not 1<=m["build"]<=2147483647 or not isinstance(m["authorName"],str) or not m["authorName"].strip() or not m["authorName"].isprintable() or len(m["authorName"])>32:
        raise ValueError("Invalid build or authorName")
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
    print(dest, "author fingerprint",hashlib.sha256(public).hexdigest())

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    commands=parser.add_subparsers(dest="command",required=True)
    init=commands.add_parser("init")
    init.add_argument("project",type=Path)
    init.add_argument("--native-switch", action="store_true", help="Create a Swift menu switch project")
    build=commands.add_parser("pack")
    build.add_argument("project",type=Path)
    build.add_argument("output",type=Path)
    build.add_argument("--key",type=Path,default=Path.home()/".happyhorse"/"author.pem")
    args=parser.parse_args()
    if args.command=="init":
        args.project.mkdir()
        m=dict(id=str(uuid.uuid4()),name={"zh-Hans":"我的工具","en":"My Tool"},summary={"zh-Hans":"整理输入的文字。","en":"Organize the text you enter."},authorName="My Studio",build=1)
        if args.native_switch:
            m.update(type="native.toggle", permissions=[])
            (args.project/"main.swift").write_text(SWIFT_STARTER)
        (args.project/"manifest.json").write_text(json.dumps(m,indent=2,ensure_ascii=False)+"\n")
        if not args.native_switch:
            (args.project/"index.html").write_text('<!doctype html><meta charset="utf-8"><h1>Hello, Happy Horse!</h1>\n')
    else:
        pack(args.project,args.key,args.output)
if __name__=="__main__":
    try: main()
    except (ValueError,OSError,subprocess.SubprocessError) as error: raise SystemExit(str(error))
