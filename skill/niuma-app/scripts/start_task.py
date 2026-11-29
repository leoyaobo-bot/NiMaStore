"""Resolve a NiuMaStore task once and keep its workflow and packer together."""
import argparse
from contextlib import contextmanager
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import tempfile
from uuid import UUID, uuid4
import zipfile

REMOTE = "https://github.com/leoyaobo-bot/NiuMaStore.git"
REQUIRED = ("SKILL.md", "workflow.md", "scripts/phk.py", "scripts/start_task.py")


def git(repo, *args):
    result = subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True,
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never"},
        timeout=15,
    )
    return result.stdout


def fetch_tree(repo):
    repo.mkdir(exist_ok=True)
    if not (repo / "HEAD").exists():
        git(repo, "init", "--bare")
    git(repo, "config", "remote.origin.url", REMOTE)
    git(repo, "config", "remote.origin.promisor", "true")
    git(repo, "config", "remote.origin.partialclonefilter", "blob:none")
    git(repo, "fetch", "--quiet", "--no-tags", "--depth=1", "--filter=blob:none",
        "origin", "refs/heads/main")
    return git(repo, "rev-parse", "FETCH_HEAD:skill/niuma-app").decode().strip()


def extract_skill(repo, tree, dest):
    # A partial clone otherwise opens a separate GitHub connection for each missing file.
    objects = git(repo, "rev-list", "--objects", "--no-object-names", "--missing=print", tree)
    missing = [oid[1:].decode("ascii") for oid in objects.splitlines() if oid.startswith(b"?")]
    if missing:
        git(repo, "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--filter=blob:none",
            "origin", *missing)
    data = git(repo, "archive", "--format=zip", tree)
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for entry in archive.infolist():
            path = PurePosixPath(entry.filename)
            if (path.is_absolute() or ".." in path.parts or "\\" in entry.filename
                    or ":" in entry.filename):
                raise ValueError("Invalid path in skill")
            if entry.is_dir():
                continue
            mode = entry.external_attr >> 16
            if stat.S_IFMT(mode) not in (0, stat.S_IFREG):
                raise ValueError("Unsupported file in skill")
            target = dest.joinpath(*path.parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read(entry))
            target.chmod(0o755 if mode & 0o111 else 0o644)


def save_snapshot(staged, versions):
    for name in REQUIRED:
        if not (staged / name).is_file():
            raise ValueError("Incomplete skill: " + name)
    digest = hashlib.sha256()
    for path in sorted(staged.rglob("*")):
        if path.is_symlink():
            raise ValueError("Unexpected link in skill")
        if path.is_file():
            digest.update(path.relative_to(staged).as_posix().encode() + b"\0")
            digest.update(hashlib.sha256(path.read_bytes()).digest())
            digest.update(bytes([bool(path.stat().st_mode & stat.S_IXUSR)]))
    revision = digest.hexdigest()
    if not (versions / revision).exists():
        staged.rename(versions / revision)
    return revision


def write_record(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data), encoding="utf-8")
    os.replace(tmp, path)


@contextmanager
def locked(cache):
    with (cache / "session.lock").open("a+b") as lock:
        if os.name == "nt":
            import msvcrt
            if not lock.tell():
                lock.write(b"0")
                lock.flush()
            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
        else:
            import fcntl
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        yield


def start(installed, cache, task=None):
    resume = task is not None
    task = str(UUID(str(task))) if resume else str(uuid4())
    versions, tasks = cache / "versions", cache / "tasks"
    tasks.mkdir(parents=True, exist_ok=True)
    versions.mkdir(exist_ok=True)
    pin = tasks / (task + ".json")
    current = cache / "current.json"
    with locked(cache):
        if resume:
            if not pin.is_file():
                raise FileNotFoundError("Unknown task in this cache: " + task)
            revision = json.loads(pin.read_text())["revision"]
            status = "pinned"
        else:
            last = json.loads(current.read_text()) if current.exists() else {}
            revision = last.get("revision")
            with tempfile.TemporaryDirectory(dir=cache) as tmp:
                staged = Path(tmp) / "skill"
                try:
                    repo = cache / "upstream.git"
                    tree = fetch_tree(repo)
                    if tree == last.get("tree") and (versions / revision).is_dir():
                        status = "current"
                    else:
                        staged.mkdir()
                        extract_skill(repo, tree, staged)
                        revision = save_snapshot(staged, versions)
                        write_record(current, {"tree": tree, "revision": revision})
                        status = "synced"
                except (OSError, subprocess.SubprocessError, ValueError, zipfile.BadZipFile):
                    status = "offline"
                    if not revision or not (versions / revision).is_dir():
                        fallback = Path(tmp) / "installed"
                        shutil.copytree(installed, fallback, symlinks=True,
                                        ignore=shutil.ignore_patterns(".*", "__pycache__", "*.pyc"))
                        revision = save_snapshot(fallback, versions)
                        write_record(current, {"revision": revision})
            write_record(pin, {"revision": revision})
    root = versions / revision
    if not root.is_dir():
        raise FileNotFoundError("Pinned skill snapshot missing: " + str(root))
    return {"task_id": task, "status": status, "revision": revision, "skill_dir": str(root),
            "workflow": str(root / "workflow.md"), "packer": str(root / "scripts/phk.py")}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--task", type=UUID, help="resume an existing task UUID")
    args = parser.parse_args()
    default_cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "NiuMaStore/skill-v1"
    cache = Path(os.environ.get("NIUMASTORE_CACHE_DIR", default_cache)).expanduser().resolve()
    print(json.dumps(start(Path(__file__).resolve().parents[1], cache, args.task),
                     ensure_ascii=False))
