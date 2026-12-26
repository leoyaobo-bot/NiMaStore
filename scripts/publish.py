"""Publish reviewed NiMaStore submissions from an isolated snapshot of origin/main."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'sdk'))
import review

REPO = 'leoyaobo-bot/NiMaStore'
GITHUB_APPS = f'https://raw.githubusercontent.com/{REPO}/main/apps/'

def git(root, *args):
    return subprocess.check_output(['git', *args], cwd=root, text=True).strip()


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            result.update(block)
    return result.hexdigest()


def catalog(apps, key):
    envelope = json.loads((apps/'catalog.json').read_bytes())
    data = base64.b64decode(envelope['catalog'], validate=True)
    review.verify(data, base64.b64decode(envelope['signature'], validate=True), review.identity(key))
    entries = json.loads(data)['entries']
    by_id = {e['id']: e for e in entries}
    if len(entries) != len(by_id):
        raise ValueError('市场清单存在重复 UUID')
    return by_id


def candidates(repo, current):
    latest = {}
    for path in sorted(repo.glob('submissions/*/*.phk')):
        app = path.parent.name
        build = int(path.stem.split('-')[-1])
        if (str(uuid.UUID(app)) != app or build < 1 or path.name != f'{app}-{build}.phk'
                or path.is_symlink() or not path.is_file()):
            raise ValueError(f'投稿路径异常 {path.name}')
        old = current.get(app, {}).get('build', 0)
        if build > old and build > latest.get(app, (0,))[0]:
            latest[app] = (build, path)
    for app, (build, path) in latest.items():
        with tempfile.TemporaryDirectory() as stage:
            _, manifest, author = review.inspect_package(path, Path(stage))
        if manifest['id'] != app or manifest['build'] != build:
            raise ValueError(f'文件名与签名内容不符 {path.name}')
        if app in current and current[app]['authorKey'] != review.b64(author):
            raise ValueError(f'作者身份不匹配 {app}')
        name = manifest['name']['zh-Hans']
        old = current.get(app, {}).get('build', '首次上架')
        print(f'{name}  {old} → {build}  {path.name}')
        print('  作者指纹', hashlib.sha256(author).hexdigest())
        yield path, f'{name} {build}'


def release(root, key, remote, preview=False, verify_only=False):
    if not key.is_file():
        raise ValueError('找不到已有市场签名密钥')
    git(root, 'fetch', 'origin', 'refs/heads/main:refs/remotes/origin/main')
    base = git(root, 'rev-parse', 'origin/main')
    print('远端 main', base, flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)/'store'
        git(root, 'clone', '-q', '--local', '--no-checkout', str(root), str(repo))
        git(repo, 'checkout', '-q', '--detach', base)
        apps = repo/'apps'
        if any(p.is_symlink() for p in apps.rglob('*')) or apps.is_symlink():
            raise ValueError('市场目录中不允许符号链接')
        current = catalog(apps, key)
        if verify_only:
            files = [apps/e['filename'] for e in current.values()]
            for path in files:
                if digest(path) != current[path.stem.rsplit('-', 1)[0]]['sha256']:
                    raise ValueError(f'市场包与清单不符 {path.name}')
            return assets(apps, files)
        pending = list(candidates(repo, current))
        if not pending:
            print('没有待上架的新版本。')
            return {}
        if preview or input('确认以上全部版本都已审核并试装？输入 Y 签名并推送，其他输入取消：').strip() != 'Y':
            print('未签名，未推送。')
            return {}
        for package, _ in pending:
            review.admit(package, apps, key)
        files = [apps/package.name for package, _ in pending]
        signed = catalog(apps, key)
        for path in files:
            if signed[path.stem.rsplit('-', 1)[0]]['sha256'] != digest(path):
                raise ValueError(f'签名清单摘要不符 {path.name}')
        checks = assets(apps, files)
        git(repo, 'add', '--', 'apps')
        git(repo, 'commit', '-qm', '上架' + '、'.join(name for _, name in pending))
        commit = git(repo, 'rev-parse', 'HEAD')
        git(repo, 'remote', 'set-url', 'origin', remote)
        if git(repo, 'ls-remote', 'origin', 'refs/heads/main').split()[0] != base:
            raise ValueError('远端 main 已变化，请重新运行并核对')
        git(repo, 'push', 'origin', 'HEAD:refs/heads/main')
        print('已推送 main', commit, flush=True)
        git(root, 'fetch', 'origin', 'refs/heads/main:refs/remotes/origin/main')
        return checks


def assets(apps, files):
    paths = [apps/'catalog.json'] + files
    for path in files:
        icon = apps/path.stem.rsplit('-', 1)[0]/'icon.png'
        if icon.exists():
            paths.append(icon)
    return {p.relative_to(apps).as_posix(): digest(p) for p in paths}


def verify_downloads(checks, timeout=900):
    deadline = time.monotonic() + timeout
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp)/'download'
        for filename, expected in checks.items():
            while True:
                result = subprocess.run(['curl', '-q', '-fsSL', '--max-time', '150',
                                         '--proto', '=https', '-o', str(target), GITHUB_APPS + filename])
                if not result.returncode and digest(target) == expected:
                    print('GitHub', filename, '校验通过', flush=True)
                    break
                if time.monotonic() >= deadline:
                    raise ValueError(f'GitHub 下载验证未完成 {filename}，稍后运行 ./scripts/publish.sh --verify')
                print(f'等待重试 GitHub 下载 {filename}', flush=True)
                time.sleep(15)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--dry-run', action='store_true', help='仅预览并验包')
    mode.add_argument('--verify', action='store_true', help='仅核验已上架内容')
    args = parser.parse_args()
    remote = git(ROOT, 'remote', 'get-url', 'origin')
    if remote.removesuffix('.git') not in (f'https://github.com/{REPO}', f'git@github.com:{REPO}'):
        raise ValueError('origin 并非官方 NiMaStore 仓库')
    checks = release(ROOT, Path.home()/'.happyhorse/niumastore/catalog.pem', remote,
                     args.dry_run, args.verify)
    if checks:
        verify_downloads(checks)
        print('GitHub 市场内容验证通过。')


if __name__ == '__main__':
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        sys.exit('已中断。若已推送，请用 --verify 复核。')
    except Exception as exc:
        sys.exit(f'操作未完成：{exc}')
