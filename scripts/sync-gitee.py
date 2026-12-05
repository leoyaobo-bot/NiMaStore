#!/usr/bin/env python3
"""Copy public GitHub releases to Gitee without changing signed bytes."""
import argparse
import base64
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

API = "https://gitee.com/api/v5/repos/"
LIMIT = 100_000_000
GIT_FILE_LIMIT = 50_000_000


def safe_name(name):
    if not name or name in (".", "..") or any(c in name for c in '/\\\r\n\x00"'):
        raise ValueError("Unsafe filename")
    return name


def digest(path):
    result = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def upload_file(url, fields, file):
    file = Path(file)
    name = safe_name(file.name)

    def quoted(value):
        return '"' + str(value).replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n').replace('\r', '\\r') + '"'

    marker = "\n--NIMA-UPLOAD-STATS--\n"
    lines = ["url = " + quoted(url), 'request = "POST"', "silent", "show-error", "fail",
             "connect-timeout = 30", "max-time = 5400", 'header = "Accept: application/json"',
             "write-out = " + quoted(marker + "%{http_code} %{size_upload} %{speed_upload} %{time_total} %{time_starttransfer}")]
    for key, value in fields.items():
        lines.append("form-string = " + quoted(key + "=" + str(value)))
    path = str(file.resolve()).replace('\\', '\\\\').replace('"', '\\"')
    lines.append("form = " + quoted('file=@"' + path + '";filename="' + name + '";type=application/octet-stream'))
    result = subprocess.run(["curl", "-q", "--config", "-"], input="\n".join(lines) + "\n",
                            text=True, capture_output=True, timeout=5430)
    body, found, statistics = result.stdout.rpartition(marker)
    values = statistics.strip().split() if found else []
    try:
        if len(values) != 5:
            raise ValueError()
        status = int(values[0])
        sent, speed, elapsed, first = map(float, values[1:])
        if not all(math.isfinite(value) and value >= 0 for value in (sent, speed, elapsed, first)):
            raise ValueError()
    except ValueError:
        raise RuntimeError("Attachment upload failed: invalid transfer statistics") from None
    summary = f"HTTP {status}, sent {sent:.0f} bytes, {speed:.0f} B/s, total {elapsed:.3f}s, first response {first:.3f}s"
    if result.returncode or not (200 <= status < 300):
        raise RuntimeError(f"Attachment upload failed (curl {result.returncode}; {summary})")
    print("Uploaded " + name + ": " + summary, flush=True)
    return json.loads(body)


def api(url, method="GET", fields=None, file=None):
    headers = {"User-Agent": "NiMa-Gitee-Sync", "Accept": "application/json"}
    data = None
    if fields is not None:
        fields = dict(fields)
        fields["access_token"] = os.environ["GITEE_TOKEN"]
        if file is not None:
            return upload_file(url, fields, file)
        data = urllib.parse.urlencode(fields).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    if url.startswith("https://api.github.com/") and os.environ.get("GH_TOKEN"):
        headers["Authorization"] = "Bearer " + os.environ["GH_TOKEN"]
    for attempt in range(3):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers, method=method), timeout=900 if file else 240) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            if error.code == 404 and method == "GET":
                return None
            # A POST may have succeeded before a connection error. Do not retry
            # uploads or create duplicate releases automatically.
            if method != "GET" or error.code < 500 or attempt == 2:
                raise RuntimeError(f"API {method} {urllib.parse.urlparse(url).path}: HTTP {error.code}") from None
        except urllib.error.URLError as error:
            if method != "GET" or attempt == 2:
                raise RuntimeError(f"API {method} {urllib.parse.urlparse(url).path}: network error ({type(error.reason).__name__})") from None
        time.sleep(2 ** attempt)


def download(url, destination):
    if not url.startswith("https://"):
        raise ValueError("Download requires HTTPS")
    for attempt in range(3):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "NiMa-Gitee-Sync"})
            with urllib.request.urlopen(request, timeout=240) as response, Path(destination).open("wb") as output:
                if not response.url.startswith("https://"):
                    raise ValueError("Download redirected outside HTTPS")
                while True:
                    block = response.read(1024 * 1024)
                    if not block:
                        break
                    output.write(block)
            return
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise RuntimeError("Anonymous package download failed") from None
            time.sleep(2 ** attempt)


def store_plan(root):
    envelope = json.loads((root / "apps/catalog.json").read_bytes())
    catalog = json.loads(base64.b64decode(envelope["catalog"], validate=True))
    releases = []
    seen = set()
    for entry in catalog["entries"]:
        name = safe_name(entry["filename"])
        app_id = str(uuid.UUID(entry["id"]))
        build = entry["build"]
        if not isinstance(build, int) or isinstance(build, bool) or build < 1:
            raise ValueError("Invalid app build")
        if name != f"{app_id}-{build}.phk" or name in seen:
            raise ValueError("Invalid or duplicate app filename")
        seen.add(name)
        path = root / "apps" / name
        if path.is_symlink() or not path.is_file():
            raise ValueError("App package must be a regular file")
        if digest(path) != entry["sha256"]:
            raise ValueError("SHA-256 mismatch: " + name)
        if path.stat().st_size != entry["size"] or entry["size"] > LIMIT:
            raise ValueError("App size mismatch or Gitee attachment limit exceeded: " + name)
        title = entry.get("name", {}).get("zh-Hans", app_id)
        releases.append({"tag": f"app-{app_id}-{build}", "name": f"{title} · {build}",
                         "body": "Published app package mirrored byte-for-byte from GitHub NiMaStore/apps. Verify against the original signed catalog and package.",
                         "prerelease": False, "assets": [{"name": name, "path": str(path), "sha256": entry["sha256"]}]})
    return sorted(releases, key=lambda release: Path(release["assets"][0]["path"]).stat().st_size)


def channel_tags(root):
    tags = set()
    for path in sorted((root / "channels").glob("*.json")):
        release = json.loads(path.read_bytes())["manifest"].get("release")
        if release:
            parts = urllib.parse.urlparse(release["downloadURL"]).path.split("/")
            if len(parts) != 7 or parts[3:5] != ["releases", "download"]:
                raise ValueError("Invalid channel download path")
            tags.add(urllib.parse.unquote(parts[5]))
    if os.environ.get("GITHUB_EVENT_NAME") == "release":
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes())
        tags.add(event["release"]["tag_name"])
    return tags


def client_plan(repository, directory, selected):
    releases = []
    page = 1
    while True:
        items = api(f"https://api.github.com/repos/{repository}/releases?per_page=100&page={page}")
        if not isinstance(items, list):
            raise RuntimeError("Cannot read GitHub releases")
        for item in items:
            if item["draft"] or item["tag_name"] not in selected:
                continue
            assets = []
            for asset in item["assets"]:
                name = safe_name(asset["name"])
                if asset["size"] > LIMIT:
                    raise ValueError("Gitee attachment limit exceeded: " + name)
                path = directory / str(asset["id"]) / name
                path.parent.mkdir(parents=True, exist_ok=True)
                download(asset["browser_download_url"], path)
                actual = digest(path)
                if path.stat().st_size != asset["size"] or (asset.get("digest") and asset["digest"] != "sha256:" + actual):
                    raise ValueError("GitHub asset digest/size mismatch: " + name)
                assets.append({"name": name, "path": str(path), "sha256": actual})
            releases.append({"tag": item["tag_name"], "name": item["name"] or item["tag_name"],
                             "body": "Mirror of " + item["html_url"] + "\n\n" + (item["body"] or ""),
                             "prerelease": item["prerelease"], "assets": assets})
        if len(items) < 100:
            break
        page += 1
    missing = selected - {release["tag"] for release in releases}
    if missing:
        raise ValueError("Channel release is not published: " + ", ".join(sorted(missing)))
    return list(reversed(releases))


def git_environment(directory):
    askpass = directory / "askpass.sh"
    askpass.write_text('#!/bin/sh\ncase "$1" in *sername*) printf "%s\\n" "leoyaobo";; *) printf "%s\\n" "$GITEE_TOKEN";; esac\n')
    askpass.chmod(0o700)
    return dict(os.environ, GIT_ASKPASS=str(askpass), GIT_TERMINAL_PROMPT="0", LC_ALL="C")


def push_git(root, target, directory):
    env = git_environment(directory)
    subprocess.run(["git", "-C", str(root), "-c", "credential.helper=", "push",
                    "https://gitee.com/" + target + ".git", "HEAD:refs/heads/main", "--tags"], env=env, check=True)


def tracked_files(root):
    return [name for name in subprocess.check_output(["git", "-C", str(root), "ls-files", "-z"]).decode().split("\0") if name]


def snapshot_plan(root):
    files, excluded = {}, []
    for name in tracked_files(root):
        path = root / name
        if name == ".gitee-mirror.json" or path.is_symlink():
            raise ValueError("Unsupported source symlink or reserved mirror filename")
        size, sha = path.stat().st_size, digest(path)
        if size > GIT_FILE_LIMIT or path.suffix.lower() in {".phk", ".dmg"}:
            excluded.append({"path": name, "size": size, "sha256": sha})
        else:
            files[name] = sha
    return files, excluded


def validate_snapshot(root, manifest):
    names = set(tracked_files(root)) - {".gitee-mirror.json"}
    if names != set(manifest["files"]):
        raise RuntimeError("Gitee mirror edited outside sync; refusing overwrite")
    for name in names:
        path = root / name
        if path.is_symlink() or not path.is_file() or digest(path) != manifest["files"][name]:
            raise RuntimeError("Gitee mirror edited outside sync; refusing overwrite")


def push_store_snapshot(root, target, directory, source_commit):
    # Gitee community Git blobs are limited to 50 MB. Keep canonical history
    # on GitHub; publish a provenance-recorded, fast-forward-only source mirror.
    files, excluded = snapshot_plan(root)
    mirror = directory / "mirror"
    subprocess.run(["git", "init", "-q", str(mirror)], check=True)
    env = git_environment(directory)
    url = "https://gitee.com/" + target + ".git"
    heads = subprocess.check_output(["git", "ls-remote", "--heads", url, "refs/heads/main"], env=env, text=True)
    if heads.strip():
        subprocess.run(["git", "-C", str(mirror), "fetch", "--quiet", url, "main"], env=env, check=True)
        subprocess.run(["git", "-C", str(mirror), "switch", "--detach", "FETCH_HEAD"], check=True)
        marker = mirror / ".gitee-mirror.json"
        if not marker.is_file():
            raise RuntimeError("Existing Gitee main is not a managed mirror; refusing overwrite")
        validate_snapshot(mirror, json.loads(marker.read_bytes()))
        for name in tracked_files(mirror):
            (mirror / name).unlink()
    for name in files:
        destination = mirror / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / name, destination)
    manifest = {"schema": 1, "source_repository": "https://github.com/leoyaobo-bot/NiMaStore",
                "source_commit": source_commit, "files": files, "external_files": excluded,
                "note": "Runtime binaries and Git files above 50 MB remain in canonical GitHub history. Published .phk packages are mirrored unchanged as Gitee Release attachments."}
    (mirror / ".gitee-mirror.json").write_text(json.dumps(manifest, ensure_ascii=False, sort_keys=True, indent=2) + "\n")
    subprocess.run(["git", "-C", str(mirror), "add", "--force", "--all"], check=True)
    changed = subprocess.run(["git", "-C", str(mirror), "diff", "--cached", "--quiet"]).returncode
    if changed:
        subprocess.run(["git", "-C", str(mirror), "-c", "user.name=GitHub Mirror", "-c", "user.email=mirror@users.noreply.github.com",
                        "commit", "-q", "-m", "Mirror GitHub " + source_commit], check=True)
    commit = subprocess.check_output(["git", "-C", str(mirror), "rev-parse", "HEAD"], text=True).strip()
    subprocess.run(["git", "-C", str(mirror), "-c", "credential.helper=", "push", url, "HEAD:refs/heads/main"], env=env, check=True)
    print(f"Store source snapshot {source_commit}: {len(files)} files, {len(excluded)} large blobs recorded in .gitee-mirror.json", flush=True)
    return commit


def publish(target, release, commit, directory):
    base = API + target
    tag = urllib.parse.quote(release["tag"], safe="")
    existing = api(base + "/releases/tags/" + tag)
    fields = {"tag_name": release["tag"], "name": release["name"], "body": release["body"],
              "prerelease": str(release["prerelease"]).lower()}
    if existing is None:
        existing = api(base + "/releases", "POST", dict(fields, target_commitish=commit))
    elif any(existing.get(key) != value for key, value in {"name": release["name"], "body": release["body"], "prerelease": release["prerelease"]}.items()):
        existing = api(base + "/releases/" + str(existing["id"]), "PATCH", fields)
    attachments = base + "/releases/" + str(existing["id"]) + "/attach_files"
    files = api(attachments + "?per_page=100")
    if not isinstance(files, list):
        raise RuntimeError("Cannot list Gitee attachments")
    for asset in release["assets"]:
        matches = [item for item in files if item["name"] == asset["name"]]
        if len(matches) > 1:
            raise RuntimeError("Duplicate Gitee attachment: " + asset["name"])
        remote = matches[0] if matches else api(attachments, "POST", {}, file=asset["path"])
        # Read back without authentication. A successful upload alone does not
        # establish that users who cannot reach GitHub can actually download it.
        url = remote.get("browser_download_url") or attachments + "/" + str(remote["id"]) + "/download"
        check = directory / "verify-package"
        download(url, check)
        if digest(check) != asset["sha256"]:
            raise RuntimeError("Gitee attachment SHA-256 mismatch; refusing overwrite: " + asset["name"])
        print(json.dumps({"tag": release["tag"], "file": asset["name"], "sha256": asset["sha256"], "download": url}, ensure_ascii=False), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=["client", "store"])
    parser.add_argument("target", choices=["leoyaobo/ni-ma", "leoyaobo/ni-ma-store"])
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--plan-only", action="store_true")
    args = parser.parse_args()
    expected = "leoyaobo/ni-ma" if args.kind == "client" else "leoyaobo/ni-ma-store"
    if args.target != expected:
        raise ValueError("Source/target mismatch")
    if not args.plan_only and not os.environ.get("GITEE_TOKEN"):
        raise ValueError("Set GITEE_TOKEN or the legacy GITEE Actions secret")
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        repository = "leoyaobo-bot/NiMa" if args.kind == "client" else "leoyaobo-bot/NiMaStore"
        releases = store_plan(args.root) if args.kind == "store" else client_plan(repository, directory, channel_tags(args.root))
        if args.plan_only:
            print(json.dumps(releases, ensure_ascii=False))
            return
        commit = subprocess.check_output(["git", "-C", str(args.root), "rev-parse", "HEAD"], text=True).strip()
        if args.kind == "store":
            commit = push_store_snapshot(args.root, args.target, directory, commit)
        else:
            push_git(args.root, args.target, directory)
        print("Git source mirror synchronized: " + commit, flush=True)
        for release in releases:
            publish(args.target, release, commit, directory)
        print(f"PASS {args.target}: {len(releases)} releases synchronized and anonymously verified", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        message = str(error)
        for name in ("GITEE_TOKEN", "GH_TOKEN"):
            if os.environ.get(name):
                message = message.replace(os.environ[name], "[redacted]")
        print("Sync failed: " + message, file=sys.stderr)
        sys.exit(1)
