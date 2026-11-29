#!/usr/bin/env python3
"""Maintainer: admit one inspected PHK into the signed release directory."""
import argparse
import base64
from hashlib import sha256
import json
from pathlib import Path
import tempfile
import uuid
import zipfile
from phk import b64, encode, identity, openssl, sign, validate_icon

def verify(data, signature, public):
    if len(public)!=32: raise ValueError("Invalid public key")
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        (root/"pub").write_bytes(bytes.fromhex("302a300506032b6570032100")+public)
        (root/"payload").write_bytes(data)
        (root/"sig").write_bytes(signature)
        openssl("pkeyutl","-verify","-pubin","-keyform","DER","-inkey",root/"pub",
                "-rawin","-in",root/"payload","-sigfile",root/"sig")

def admit(package, directory, key):
    if not key.is_file(): raise ValueError("Existing market identity required")
    if package.stat().st_size>1048576+4096: raise ValueError("Oversized PHK")
    with zipfile.ZipFile(package) as z:
        if z.namelist()!=["plugin.json"] or z.infolist()[0].file_size>1048576: raise ValueError("Unexpected PHK structure")
        receipt=z.read("plugin.json")
    envelope=json.loads(receipt)
    public=base64.b64decode(envelope["publicKey"],validate=True)
    payload=base64.b64decode(envelope["manifest"],validate=True)
    verify(payload,base64.b64decode(envelope["signature"],validate=True),public)
    m=json.loads(payload)
    if (m["format"]!=4 or m["permissions"]!=[] or m["action"]!="web.offline" or
        str(uuid.UUID(m["id"]))!=m["id"] or type(m["build"]) is not int or m["build"]<1):
        raise ValueError("Unsupported manifest")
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
    data=package.read_bytes()
    filename=f'{m["id"]}-{m["build"]}.phk'
    entry=dict(id=m["id"],name=m["name"],summary=m["summary"],authorName=m["authorName"],
               authorKey=b64(public),build=m["build"],minimumHostBuild=23 if icon is not None else 20,filename=filename,
               size=len(data),sha256=sha256(data).hexdigest(),receiptSHA256=sha256(receipt).hexdigest())
    entries=[item for item in entries if item["id"]!=m["id"]]+[entry]
    payload=encode(dict(schema=1,entries=sorted(entries,key=lambda e:e["id"])))
    result=encode(dict(catalog=b64(payload),signature=b64(sign(payload,key))))
    asset=directory/filename
    if asset.exists() and asset.read_bytes()!=data: raise ValueError("Asset already exists")
    asset.write_bytes(data)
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
