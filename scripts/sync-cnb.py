#!/usr/bin/env python3
"""Mirror signed release bytes from GitHub to CNB."""
import argparse
import importlib.util
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

SPEC = importlib.util.spec_from_file_location('release_plan', Path(__file__).with_name('sync-gitee.py'))
PLAN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PLAN)
PLAN.LIMIT = 64_000_000_000
TARGETS = {'client': 'MR.Y/NiMa', 'store': 'MR.Y/NiMaStore'}
SOURCES = {'client': 'leoyaobo-bot/NiMa', 'store': 'leoyaobo-bot/NiMaStore'}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect())


def api(url, method='GET', fields=None):
    parsed = urllib.parse.urlsplit(url)
    if (parsed.scheme != 'https' or parsed.netloc != 'api.cnb.cool' or
            parsed.username or parsed.fragment):
        raise ValueError('Refusing CNB credential outside API origin')
    request = urllib.request.Request(url, method=method,
        data=None if fields is None else json.dumps(fields).encode(),
        headers={'Authorization': 'Bearer ' + os.environ['CNB_TOKEN'],
                 'Accept': 'application/json', 'Content-Type': 'application/json',
                 'User-Agent': 'NiMa-Release-Mirror'})
    for attempt in range(3):
        try:
            with OPENER.open(request, timeout=120) as response:
                body = response.read()
                return json.loads(body) if body else {}
        except urllib.error.HTTPError as error:
            if error.code == 404 and method == 'GET':
                return None
            if method != 'GET' or error.code < 500 or attempt == 2:
                raise RuntimeError(f'CNB API {method}: HTTP {error.code}') from None
        except (urllib.error.URLError, TimeoutError):
            if method != 'GET' or attempt == 2:
                raise RuntimeError(f'CNB API {method}: network failure') from None
        time.sleep(2 ** attempt)


def put_file(url, file):
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.fragment:
        raise ValueError('Upload requires an HTTPS presigned URL')

    def quoted(value):
        return '"' + str(value).replace('\\', '\\\\').replace('"', '\\"').replace('\r', '\\r').replace('\n', '\\n') + '"'

    # Neither the presigned URL nor the CNB token enters argv or logs.
    config = '\n'.join(['url = ' + quoted(url), 'upload-file = ' + quoted(Path(file).resolve()),
        'silent', 'show-error', 'fail', 'output = "/dev/null"', 'connect-timeout = 30',
        'max-time = 5400', 'header = "Content-Type: application/octet-stream"',
        'write-out = "%{http_code} %{size_upload} %{time_total}"']) + '\n'
    result = subprocess.run(['curl', '-q', '--config', '-'], input=config,
                            capture_output=True, text=True, timeout=5430)
    try:
        status, sent, elapsed = result.stdout.split()
        status, sent, elapsed = int(status), float(sent), float(elapsed)
        if not all(math.isfinite(v) and v >= 0 for v in (sent, elapsed)):
            raise ValueError()
    except ValueError:
        raise RuntimeError('CNB upload: invalid transfer statistics') from None
    print(f'Upload {Path(file).name}: HTTP {status}, {sent:.0f} bytes, {elapsed:.1f}s', flush=True)
    if result.returncode or not 200 <= status < 300:
        raise RuntimeError(f'CNB upload failed (curl {result.returncode}, HTTP {status})')


def upload(base, release_id, file):
    file = Path(file)
    name = PLAN.safe_name(file.name)
    endpoint = base + '/' + urllib.parse.quote(str(release_id), safe='')
    signed = api(endpoint + '/asset-upload-url', 'POST',
                 {'asset_name': name, 'size': file.stat().st_size, 'overwrite': False, 'ttl': 0})
    verify = urllib.parse.urljoin('https://api.cnb.cool/', signed['verify_url'])
    parsed = urllib.parse.urlsplit(verify)
    expected = urllib.parse.urlsplit(endpoint).path + '/asset-upload-confirmation/'
    if (parsed.scheme != 'https' or parsed.netloc != 'api.cnb.cool' or
            not parsed.path.startswith(expected) or parsed.fragment):
        raise ValueError('Refusing untrusted upload confirmation URL')
    query = dict(urllib.parse.parse_qsl(parsed.query, keep_blank_values=True))
    if query.get('overwrite', 'false').lower() != 'false':
        raise ValueError('Refusing confirmation that permits attachment overwrite')
    query['ttl'] = '0'
    verify = urllib.parse.urlunsplit(parsed._replace(query=urllib.parse.urlencode(query)))
    put_file(signed['upload_url'], file)
    api(verify, 'POST')


def publish(target, release, commit, directory):
    base = 'https://api.cnb.cool/' + target + '/-/releases'
    tag = urllib.parse.quote(release['tag'], safe='')
    lookup = base + '/tags/' + tag
    existing = api(lookup)
    fields = {'name': release['name'], 'body': release['body'], 'prerelease': release['prerelease']}
    if existing is None:
        existing = api(base, 'POST', dict(fields, tag_name=release['tag'],
            target_commitish=commit, draft=False, make_latest='false'))
    elif any(existing.get(key) != value for key, value in fields.items()):
        api(base + '/' + str(existing['id']), 'PATCH', fields)
        existing = api(lookup)
    for asset in release['assets']:
        matches = [a for a in (existing.get('assets') or []) if a['name'] == asset['name']]
        if len(matches) > 1:
            raise RuntimeError('Duplicate CNB attachment: ' + asset['name'])
        if not matches:
            print('Uploading ' + asset['name'] + f" ({Path(asset['path']).stat().st_size} bytes)", flush=True)
            upload(base, existing['id'], asset['path'])
            existing = api(lookup)
            matches = [a for a in (existing.get('assets') or []) if a['name'] == asset['name']]
            if len(matches) != 1:
                raise RuntimeError('Confirmed CNB attachment missing')
        public = 'https://cnb.cool/' + target + '/-/releases/download/' + tag + '/' + urllib.parse.quote(asset['name'], safe='')
        check = directory / 'verify-package'
        # Reuse the anonymous downloader, which never attaches Authorization.
        PLAN.download(public, check)
        if PLAN.digest(check) != asset['sha256']:
            raise RuntimeError('CNB attachment SHA-256 mismatch; refusing overwrite: ' + asset['name'])
        if matches[0].get('size') != check.stat().st_size:
            raise RuntimeError('CNB attachment size mismatch: ' + asset['name'])
        print(json.dumps({'tag': release['tag'], 'file': asset['name'],
            'size': check.stat().st_size, 'sha256': asset['sha256'], 'download': public}, ensure_ascii=False), flush=True)


def push_git(root, target, directory):
    askpass = directory / 'askpass.sh'
    askpass.write_text('#!/bin/sh\ncase "$1" in *sername*) printf "%s\\n" "cnb";; *) printf "%s\\n" "$CNB_TOKEN";; esac\n')
    askpass.chmod(0o700)
    env = dict(os.environ, GIT_ASKPASS=str(askpass), GIT_TERMINAL_PROMPT='0', LC_ALL='C')
    subprocess.run(['git', '-C', str(root), '-c', 'credential.helper=', 'push',
                    'https://cnb.cool/' + target + '.git', 'HEAD:refs/heads/main', '--tags'], env=env, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('kind', choices=TARGETS)
    parser.add_argument('--root', type=Path, default=Path.cwd())
    args = parser.parse_args()
    if not os.environ.get('CNB_TOKEN'):
        raise ValueError('Set the CNB_TOKEN repository secret')
    target = TARGETS[args.kind]
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        releases = PLAN.store_plan(args.root) if args.kind == 'store' else PLAN.client_plan(
            SOURCES[args.kind], directory, PLAN.channel_tags(args.root))
        commit = subprocess.check_output(['git', '-C', str(args.root), 'rev-parse', 'HEAD'], text=True).strip()
        push_git(args.root, target, directory)
        print('Git source mirror synchronized: ' + commit, flush=True)
        for release in releases:
            publish(target, release, commit, directory)
        print(f'PASS {target}: {len(releases)} releases synchronized and anonymously verified', flush=True)


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        message = str(error)
        for key in ('CNB_TOKEN', 'GH_TOKEN'):
            if os.environ.get(key):
                message = message.replace(os.environ[key], '[redacted]')
        print('Sync failed: ' + message, file=sys.stderr)
        sys.exit(1)
