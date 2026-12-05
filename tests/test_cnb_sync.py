import importlib.util
import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
import urllib.parse
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('sync_cnb', Path(__file__).resolve().parents[1] / 'scripts/sync-cnb.py')
SYNC = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SYNC)
BASE = 'https://api.cnb.cool/MR.Y/NiMa/-/releases'


class CNBSyncTests(unittest.TestCase):
    def test_token_cannot_be_sent_to_non_api_origin(self):
        with patch.dict(os.environ, CNB_TOKEN='fixture-secret'):
            with self.assertRaises(ValueError):
                SYNC.api('https://other.example/upload', 'POST', {})

    def test_metadata_token_only_in_authorization(self):
        requests = []
        def receive(request, timeout):
            requests.append(request)
            return io.BytesIO(b'{"id":"1"}')
        with patch.dict(os.environ, CNB_TOKEN='fixture-secret'), patch.object(SYNC.OPENER, 'open', receive):
            self.assertEqual(SYNC.api(BASE, 'POST', {'name':'Example'}), {'id':'1'})
        request = requests[0]
        self.assertEqual(request.get_header('Authorization'), 'Bearer fixture-secret')
        self.assertNotIn('fixture-secret', request.full_url)
        self.assertNotIn(b'fixture-secret', request.data)

    def test_existing_different_bytes_are_not_overwritten(self):
        calls = []
        def remote(url, method='GET', fields=None):
            calls.append(method)
            return {'id':'1', 'name':'Example', 'body':'Mirror', 'prerelease':False,
                    'assets':[{'name':'example.phk','browser_download_url':'https://cnb.cool/file'}]}
        def download(url, destination):
            Path(destination).write_bytes(b'wrong bytes')
        release = {'tag':'v1','name':'Example','body':'Mirror','prerelease':False,
                   'assets':[{'name':'example.phk','sha256':'a'*64,'path':'unused'}]}
        with tempfile.TemporaryDirectory() as temp, patch.object(SYNC, 'api', remote), patch.object(SYNC.PLAN, 'download', download):
            with self.assertRaisesRegex(RuntimeError, 'refusing overwrite'):
                SYNC.publish('MR.Y/NiMa', release, 'commit', Path(temp))
        self.assertEqual(calls, ['GET'])

    def test_null_assets_from_new_release_are_treated_as_empty(self):
        remote = {'id':'1','name':'Example','body':'Mirror','prerelease':False,'assets':None}
        payload = b'signed bytes'
        def upload(base, release_id, file):
            remote['assets'] = [{'name':'example.phk','size':12}]
        def download(url, destination):
            Path(destination).write_bytes(payload)
        with tempfile.TemporaryDirectory() as temp:
            package = Path(temp)/'example.phk'; package.write_bytes(payload)
            release = {'tag':'v1','name':'Example','body':'Mirror','prerelease':False,
                       'assets':[{'name':'example.phk','path':str(package),'sha256':hashlib.sha256(payload).hexdigest()}]}
            with patch.object(SYNC,'api',return_value=remote), patch.object(SYNC,'upload',upload), patch.object(SYNC.PLAN,'download',download):
                SYNC.publish('MR.Y/NiMa', release, 'commit', Path(temp))

    def test_empty_metadata_patch_response_is_followed_by_readback(self):
        events = []
        current = {'id':'1','name':'Old','body':'Old','prerelease':False,'assets':[]}
        def remote(url, method='GET', fields=None):
            events.append(method)
            if method == 'PATCH':
                current.update(fields)
                return {}
            return dict(current)
        release = {'tag':'v1','name':'New','body':'New','prerelease':False,'assets':[]}
        with tempfile.TemporaryDirectory() as temp, patch.object(SYNC, 'api', remote):
            SYNC.publish('MR.Y/NiMa', release, 'commit', Path(temp))
        self.assertEqual(events, ['GET','PATCH','GET'])

    def test_upload_is_confirmed_after_put_without_overwrite(self):
        events = []
        signed = {'upload_url':'https://bucket.cos.ap-shanghai.myqcloud.com/file?sign=fixture',
                  'verify_url':BASE+'/1/asset-upload-confirmation/token/file', 'expires_in_sec':3600}
        def remote(url, method='GET', fields=None):
            events.append((url,method,fields))
            return signed if url.endswith('asset-upload-url') else {}
        def put(url, file):
            events.append(('PUT', Path(file).read_bytes()))
        with tempfile.TemporaryDirectory() as temp, patch.object(SYNC, 'api', remote), patch.object(SYNC, 'put_file', put):
            package = Path(temp)/'example.phk'; package.write_bytes(b'signed bytes')
            SYNC.upload(BASE, '1', package)
        self.assertEqual(events[0][2], {'asset_name':'example.phk','size':12,'overwrite':False,'ttl':0})
        self.assertEqual(events[1], ('PUT', b'signed bytes'))
        self.assertTrue(events[2][0].endswith('?ttl=0'))
        self.assertEqual(events[2][1], 'POST')

    def test_confirmation_keeps_query_without_duplicating_ttl(self):
        calls = []
        def remote(url, method='GET', fields=None):
            calls.append(url)
            return {'upload_url':'https://bucket.myqcloud.com/file',
                    'verify_url':BASE+'/1/asset-upload-confirmation/token/file?ttl=0&overwrite=false'}
        with tempfile.TemporaryDirectory() as temp, patch.object(SYNC,'api',remote), patch.object(SYNC,'put_file'):
            package = Path(temp)/'example.phk'; package.write_bytes(b'signed bytes')
            SYNC.upload(BASE,'1',package)
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(calls[-1]).query)
        self.assertEqual(query, {'ttl':['0'],'overwrite':['false']})

    def test_untrusted_confirmation_never_receives_token(self):
        signed = {'upload_url':'https://bucket.myqcloud.com/file', 'verify_url':'https://other.example/confirm'}
        with tempfile.TemporaryDirectory() as temp, patch.object(SYNC, 'api', return_value=signed), patch.object(SYNC, 'put_file') as put:
            package = Path(temp)/'example.phk'; package.write_bytes(b'signed bytes')
            with self.assertRaises(ValueError):
                SYNC.upload(BASE, '1', package)
            put.assert_not_called()


if __name__ == '__main__':
    unittest.main()
