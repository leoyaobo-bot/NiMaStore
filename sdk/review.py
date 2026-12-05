#!/usr/bin/env python3
"""Maintainer: admit one inspected PHK into the signed release directory."""
import argparse
import base64
from hashlib import sha256
import json
import plistlib
import re
import shutil
import subprocess
from pathlib import Path
import tempfile
import uuid
import zipfile
from phk import managed_window, b64, encode, identity, openssl, sign, target_platform, validate_icon

def verify(data, signature, public):
    if len(public)!=32: raise ValueError("Invalid public key")
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        (root/"pub").write_bytes(bytes.fromhex("302a300506032b6570032100")+public)
        (root/"payload").write_bytes(data)
        (root/"sig").write_bytes(signature)
        openssl("pkeyutl","-verify","-pubin","-keyform","DER","-inkey",root/"pub",
                "-rawin","-in",root/"payload","-sigfile",root/"sig")

MIB = 1024 * 1024


def signed_manifest(receipt):
    envelope = json.loads(receipt)
    public = base64.b64decode(envelope["publicKey"], validate=True)
    payload = base64.b64decode(envelope["manifest"], validate=True)
    verify(payload, base64.b64decode(envelope["signature"], validate=True), public)
    m = json.loads(payload)
    if (str(uuid.UUID(m["id"])) != m["id"] or type(m["build"]) is not int
            or not 1 <= m["build"] <= 2147483647):
        raise ValueError("Invalid identity or build")
    for field, limit in [("name", 24), ("summary", 120)]:
        if set(m[field]) != {"en", "zh-Hans"} or not all(
                isinstance(v, str) and v.strip() and v.isprintable() and len(v) <= limit
                for v in m[field].values()):
            raise ValueError("Invalid " + field)
    if not isinstance(m["authorName"], str) or not m["authorName"].strip() or not m["authorName"].isprintable() or len(m["authorName"]) > 32:
        raise ValueError("Invalid author")
    return m, public


def check_window(stream, manifest, app):
    files = manifest["files"]
    if not 1 <= len(files) <= 256:
        raise ValueError("Invalid window inventory")
    contents = app / "Contents"
    if not isinstance(manifest["files"], list) or not 1 <= len(manifest["files"]) <= 256:
        raise ValueError("Invalid window inventory length")
    names = set()
    total = 0
    for entry in files:
        path, size = entry["path"], entry["size"]
        if (len(path) > 240 or not all(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]*", part)
                                       for part in path.split("/")) or path.lower() in names
                or type(size) is not int or not 0 <= size <= 256 * MIB):
            raise ValueError("Invalid inventory entry")
        names.add(path.lower())
        total += size
        if total > 512 * MIB:
            raise ValueError("Oversized window payload")
        target = contents / path
        target.parent.mkdir(parents=True, exist_ok=True)
        digest = sha256()
        with target.open("xb") as dest:
            while size:
                block = stream.read(min(size, MIB))
                if not block:
                    raise ValueError("Truncated payload")
                dest.write(block)
                digest.update(block)
                size -= len(block)
        if digest.hexdigest() != entry["sha256"]:
            raise ValueError("Window file digest mismatch: " + path)
    if stream.read(1) or not {"info.plist", "macos/pluginapp", "_codesignature/coderesources"} <= names:
        raise ValueError("Window payload does not match inventory")
    plist = plistlib.loads((contents / "Info.plist").read_bytes())
    if managed_window(plist) != manifest.get("managedWindow"):
        raise ValueError("Managed window declaration mismatch")
    if (plist.get("CFBundleIdentifier") != "local.niuma.plugin." + manifest["id"]
            or plist.get("CFBundleExecutable") != "PluginApp"):
        raise ValueError("Window app identity mismatch")
    (contents / "MacOS/PluginApp").chmod(0o755)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)


def inspect_package(package, stage):
    with zipfile.ZipFile(package) as archive:
        entries = archive.infolist()
        if len(entries) != 1:
            raise ValueError("Expected one PHK member")
        entry = entries[0]
        with archive.open(entry) as stream:
            if entry.filename == "window.bin" and entry.compress_type == zipfile.ZIP_STORED:
                size = int.from_bytes(stream.read(4), "big")
                if not 1 <= size <= MIB:
                    raise ValueError("Invalid receipt length")
                receipt = stream.read(size)
                m, public = signed_manifest(receipt)
                if (m["format"], m["action"], m["permissions"]) != (6, "native.window", ["native.application"]):
                    raise ValueError("Invalid window profile")
                check_window(stream, m, stage / "Reviewed.app")
            elif (entry.filename == "plugin.json" and entry.compress_type == zipfile.ZIP_DEFLATED
                  and entry.file_size <= MIB and package.stat().st_size <= MIB + 4096):
                receipt = stream.read()
                m, public = signed_manifest(receipt)
                if (m["format"], m["action"], m["permissions"]) == (4, "web.offline", []):
                    if not m["html"].strip() or len(m["html"].encode()) > MIB // 2:
                        raise ValueError("Invalid offline page")
                elif ((m["format"], m["action"]) == (5, "native.toggle")
                      and m["permissions"] in ([], ["power.assertions"])):
                    code = base64.b64decode(m["program"], validate=True)
                    if (not 32 <= len(code) <= MIB // 2 or code[:8] != bytes.fromhex("cffaedfe0c000001")
                            or code[12:16] != bytes.fromhex("02000000")):
                        raise ValueError("Invalid switch executable")
                else:
                    raise ValueError("Unsupported application profile")
            else:
                raise ValueError("Unexpected PHK structure")
    field = {4: "html", 5: "program", 6: "files"}[m["format"]]
    if "managedWindow" in m and (m["format"] != 6 or m["managedWindow"] != "1"):
        raise ValueError("Unsupported managed window")
    if set(m) - {"iconPNG", "managedWindow"} != {"format", "action", "permissions", "id", "build", "name", "summary", "authorName", field}:
        raise ValueError("Unexpected manifest fields")
    return receipt, m, public


def admit(package, directory, key):
    if not key.is_file(): raise ValueError("Existing market identity required")
    if package.stat().st_size > 514 * MIB + 4096: raise ValueError("Oversized PHK")
    with tempfile.TemporaryDirectory(dir=directory) as temp:
        stage = Path(temp)
        snapshot = stage / "release.phk"
        shutil.copyfile(package, snapshot)
        receipt, m, public = inspect_package(snapshot, stage)
        publish(snapshot, directory, key, receipt, m, public)


def publish(package, directory, key, receipt, m, public):
    icon = None
    if "iconPNG" in m:
        icon = base64.b64decode(m["iconPNG"], validate=True)
        validate_icon(icon)
    cat=directory/"catalog.json"
    entries=[]
    if cat.exists():
        prev=json.loads(cat.read_text())
        data=base64.b64decode(prev["catalog"],validate=True)
        verify(data,base64.b64decode(prev["signature"],validate=True),identity(key))
        entries=json.loads(data)["entries"]
    for item in entries:
        if item["id"]==m["id"] and (item["authorKey"]!=b64(public) or item["build"]>=m["build"]):
            raise ValueError("Publisher mismatch or build already published")
    digest = sha256()
    with package.open("rb") as source:
        for block in iter(lambda: source.read(MIB), b""):
            digest.update(block)
    filename=f'{m["id"]}-{m["build"]}.phk'
    entry=dict(id=m["id"],platform=target_platform(m["action"]),name=m["name"],summary=m["summary"],authorName=m["authorName"],
               authorKey=b64(public),build=m["build"],minimumHostBuild=27 if "managedWindow" in m else 24 if m["format"] in (5, 6) else (23 if icon is not None else 20),filename=filename,
               size=package.stat().st_size,sha256=digest.hexdigest(),receiptSHA256=sha256(receipt).hexdigest())
    if m["format"] in (5, 6):
        entry["action"] = m["action"]
    entries=[item for item in entries if item["id"]!=m["id"]]+[entry]
    payload=encode(dict(schema=1,entries=sorted(entries,key=lambda e:e["id"])))
    result=encode(dict(catalog=b64(payload),signature=b64(sign(payload,key))))
    asset=directory/filename
    if asset.exists():
        with asset.open("rb") as existing:
            old = sha256()
            for block in iter(lambda: existing.read(MIB), b""):
                old.update(block)
        if old.digest() != digest.digest():
            raise ValueError("Asset already exists")
    package.chmod(0o644)
    package.replace(asset)
    icon_file = directory / m["id"] / "icon.png"
    if icon is not None:
        icon_file.parent.mkdir(exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=icon_file.parent, delete=False) as staged:
            staged.write(icon)
        Path(staged.name).chmod(0o644)
        Path(staged.name).replace(icon_file)
    else:
        icon_file.unlink(missing_ok=True)
    with tempfile.NamedTemporaryFile(dir=directory,delete=False) as tmp:
        tmp.write(result)
    Path(tmp.name).chmod(0o644)
    Path(tmp.name).replace(cat)
    print(filename,entry["sha256"])

if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("package",type=Path)
    p.add_argument("directory",type=Path)
    p.add_argument("--key",type=Path,required=True)
    a=p.parse_args()
    admit(a.package,a.directory,a.key)
