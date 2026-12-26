import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import publish as pub
import phk

ID = '33aade65-3397-4515-ac17-28544ebf7d2d'


class PublishTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        env = patch.dict(os.environ, GIT_AUTHOR_NAME='Test', GIT_COMMITTER_NAME='Test',
                         GIT_AUTHOR_EMAIL='test@example.com', GIT_COMMITTER_EMAIL='test@example.com')
        env.start()
        self.addCleanup(env.stop)
        self.root = self.base / 'repo'
        self.root.mkdir()
        self.remote = self.base / 'remote.git'
        self.git('init', '-q', '-b', 'main')
        self.git('init', '-q', '--bare', str(self.remote))
        self.git('remote', 'add', 'origin', str(self.remote))
        self.key = self.base / 'market.pem'
        phk.identity(self.key)
        apps = self.root / 'apps'
        apps.mkdir()
        payload = phk.encode(dict(schema=1, entries=[]))
        (apps/'catalog.json').write_bytes(phk.encode(dict(catalog=phk.b64(payload),
            signature=phk.b64(phk.sign(payload, self.key)))))
        self.package(1)
        self.save()

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.root).decode().strip()

    def save(self):
        self.git('add', 'apps', 'submissions')
        self.git('commit', '-qm', 'fixture')
        self.git('push', '-q', 'origin', 'main')

    def package(self, build):
        text = {'en': 'Demo', 'zh-Hans': '测试'}
        (self.base/'manifest.json').write_text(json.dumps(dict(id=ID, name=text, summary=text,
                                                               authorName='test', build=build)))
        (self.base/'index.html').write_text('demo')
        folder = self.root/'submissions'/ID
        folder.mkdir(exist_ok=True, parents=True)
        phk.pack(self.base, self.base/'author.pem', folder/f'{ID}-{build}.phk')

    def run_release(self, answer):
        with patch('builtins.input', return_value=answer):
            return pub.release(self.root, self.key, str(self.remote))

    def test_cancel_publish_repeat_and_upgrade(self):
        start = self.git('rev-parse', 'origin/main')
        self.assertFalse(self.run_release('n'))
        self.assertEqual(start, self.git('rev-parse', 'origin/main'))
        self.assertTrue(self.run_release('Y'))
        self.git('merge', '--ff-only', 'origin/main')
        self.assertFalse(self.run_release('Y'))
        self.package(2)
        self.save()
        self.assertTrue(self.run_release('Y'))
        self.assertEqual(self.git('diff', '--name-only', 'HEAD', 'origin/main').splitlines(),
                         [f'apps/{ID}-2.phk', 'apps/catalog.json'])

    def test_wrong_key_and_bad_package_do_not_publish(self):
        before = self.git('rev-parse', 'origin/main')
        other = self.base / 'other.pem'
        phk.identity(other)
        with self.assertRaises(Exception):
            pub.release(self.root, other, str(self.remote))
        next(self.root.glob('submissions/*/*.phk')).write_bytes(b'bad')
        self.save()
        bad = self.git('rev-parse', 'origin/main')
        self.assertNotEqual(before, bad)
        with self.assertRaises(Exception):
            self.run_release('Y')
        self.assertEqual(bad, self.git('rev-parse', 'origin/main'))

    def test_preview_does_not_prompt_or_push(self):
        before = self.git('rev-parse', 'origin/main')
        with patch('builtins.input', side_effect=AssertionError):
            self.assertFalse(pub.release(self.root, self.key, str(self.remote), preview=True))
        self.assertEqual(before, self.git('rev-parse', 'origin/main'))

    def test_concurrent_change_blocks_batch(self):
        def concurrent_push(_):
            self.git('commit', '--allow-empty', '-qm', 'another review')
            self.git('push', '-q', 'origin', 'main')
            return 'Y'
        with patch('builtins.input', side_effect=concurrent_push):
            with self.assertRaisesRegex(ValueError, 'main 已变化'):
                pub.release(self.root, self.key, str(self.remote))
        self.assertEqual(self.git('rev-parse', 'HEAD'), self.git('rev-parse', 'origin/main'))

    def test_only_github_is_checked_and_stale_catalog_is_retried(self):
        calls = []
        def download(args):
            calls.append(args[-1])
            Path(args[-2]).write_bytes(b'stale' if len(calls) == 1 else b'catalog')
            return subprocess.CompletedProcess(args, 0)
        with patch.object(pub.subprocess, 'run', side_effect=download), patch.object(pub.time, 'sleep'):
            pub.verify_downloads({'catalog.json': pub.hashlib.sha256(b'catalog').hexdigest()})
        self.assertEqual(calls, [f'https://raw.githubusercontent.com/{pub.REPO}/main/apps/catalog.json'] * 2)
