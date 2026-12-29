#!/usr/bin/env python3
"""Unit tests for tools/assets/publish_r2.py (pure stdlib S3 SigV4 R2 publisher & free-tier guard)."""
from __future__ import annotations

import contextlib
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
import urllib.parse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_packs as bp  # noqa: E402
import publish_r2 as pr2  # noqa: E402


TEST_BUCKET = 'byond-free-assets'
TEST_ACCESS_KEY = 'AKIAIOSFODNN7EXAMPLE'
TEST_SECRET_KEY = 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'
TEST_REGION = 'auto'


def _hmac_bytes(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode('utf-8'), hashlib.sha256).digest()


def _verify_sigv4_request(
    method: str,
    raw_path_and_query: str,
    headers: dict[str, str],
    body: bytes,
    access_key: str,
    secret_key: str,
    region: str,
) -> bool:
    auth = headers.get('authorization', '')
    if not auth.startswith('AWS4-HMAC-SHA256 '):
        return False
    parts = {}
    for item in auth[len('AWS4-HMAC-SHA256 '):].split(','):
        k, _, v = item.strip().partition('=')
        parts[k] = v
    cred = parts.get('Credential', '')
    signed_headers_raw = parts.get('SignedHeaders', '')
    provided_sig = parts.get('Signature', '')
    if not cred or not signed_headers_raw or not provided_sig:
        return False

    amz_date = headers.get('x-amz-date', '')
    payload_sha = headers.get('x-amz-content-sha256', '')
    if payload_sha != hashlib.sha256(body).hexdigest():
        return False
    date_stamp = amz_date[:8]
    expected_scope = f'{date_stamp}/{region}/s3/aws4_request'
    if cred != f'{access_key}/{expected_scope}':
        return False

    split = urllib.parse.urlsplit(raw_path_and_query)
    canonical_uri = split.path
    q_pairs = urllib.parse.parse_qsl(split.query, keep_blank_values=True)
    sorted_q = sorted(
        (urllib.parse.quote(k, safe=''), urllib.parse.quote(v, safe=''))
        for k, v in q_pairs
    )
    canonical_query = '&'.join(f'{k}={v}' for k, v in sorted_q)

    signed_names = signed_headers_raw.split(';')
    canonical_headers = ''
    for name in signed_names:
        val = headers.get(name.lower())
        if val is None:
            return False
        canonical_headers += f'{name.lower()}:{" ".join(val.strip().split())}\n'

    canonical_req = '\n'.join([
        method.upper(),
        canonical_uri,
        canonical_query,
        canonical_headers,
        signed_headers_raw,
        payload_sha,
    ])
    string_to_sign = '\n'.join([
        'AWS4-HMAC-SHA256',
        amz_date,
        expected_scope,
        hashlib.sha256(canonical_req.encode('utf-8')).hexdigest(),
    ])
    k_date = _hmac_bytes(f'AWS4{secret_key}'.encode('utf-8'), date_stamp)
    k_region = _hmac_bytes(k_date, region)
    k_service = _hmac_bytes(k_region, 's3')
    k_signing = _hmac_bytes(k_service, 'aws4_request')
    expected_sig = hmac.new(k_signing, string_to_sign.encode('utf-8'), hashlib.sha256).hexdigest()
    return hmac.compare_digest(provided_sig, expected_sig)


class MockR2State:
    def __init__(self, page_size: int = 2):
        self.lock = threading.Lock()
        self.objects: dict[str, dict] = {}
        self.ops: list[tuple[str, str]] = []
        self.page_size = page_size
        self.fail_head_for_key: str | None = None
        self.echo_secret_on_error: bool = False


def make_r2_handler(state: MockR2State):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return

        def _read_body(self) -> bytes:
            raw_len = int(self.headers.get('Content-Length') or '0')
            return self.rfile.read(raw_len) if raw_len > 0 else b''

        def _auth_ok(self, body: bytes) -> bool:
            lower_headers = {k.lower(): v for k, v in self.headers.items()}
            return _verify_sigv4_request(
                self.command,
                self.path,
                lower_headers,
                body,
                TEST_ACCESS_KEY,
                TEST_SECRET_KEY,
                TEST_REGION,
            )

        def _parse_bucket_and_key(self) -> tuple[str, str, dict[str, str]]:
            split = urllib.parse.urlsplit(self.path)
            unquoted = urllib.parse.unquote(split.path).lstrip('/')
            if '/' in unquoted:
                bucket, key = unquoted.split('/', 1)
            else:
                bucket, key = unquoted, ''
            params = dict(urllib.parse.parse_qsl(split.query, keep_blank_values=True))
            return bucket, key, params

        def _send_bytes(self, code: int, body: bytes, headers: dict[str, str] | None = None, head_only: bool = False):
            self.send_response(code)
            self.send_header('Content-Length', str(len(body)))
            if headers:
                for hk, hv in headers.items():
                    self.send_header(hk, hv)
            self.end_headers()
            if not head_only and body:
                self.wfile.write(body)

        def do_GET(self):
            body = self._read_body()
            if not self._auth_ok(body):
                err = f'Forbidden {TEST_SECRET_KEY}'.encode('utf-8') if state.echo_secret_on_error else b'Forbidden'
                self._send_bytes(403, err)
                return

            bucket, key, params = self._parse_bucket_and_key()
            if bucket != TEST_BUCKET:
                self._send_bytes(404, b'NoSuchBucket')
                return

            if not key and params.get('list-type') == '2':
                prefix = params.get('prefix', '')
                token = params.get('continuation-token')
                start_idx = int(token) if token else 0
                with state.lock:
                    state.ops.append(('LIST', prefix))
                    matching = [
                        (k, v) for k, v in sorted(state.objects.items())
                        if k.startswith(prefix)
                    ]
                page = matching[start_idx:start_idx + state.page_size]
                next_idx = start_idx + state.page_size
                truncated = next_idx < len(matching)
                lines = [
                    '<?xml version="1.0" encoding="UTF-8"?>',
                    '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">',
                    f'  <Name>{TEST_BUCKET}</Name>',
                    f'  <IsTruncated>{"true" if truncated else "false"}</IsTruncated>',
                ]
                if truncated:
                    lines.append(f'  <NextContinuationToken>{next_idx}</NextContinuationToken>')
                for obj_key, meta in page:
                    lines.extend([
                        '  <Contents>',
                        f'    <Key>{obj_key}</Key>',
                        f'    <Size>{len(meta["bytes"])}</Size>',
                        f'    <ETag>&quot;{meta["etag"]}&quot;</ETag>',
                        '    <LastModified>2026-12-29T12:00:00.000Z</LastModified>',
                        '  </Contents>',
                    ])
                lines.append('</ListBucketResult>')
                xml_bytes = '\n'.join(lines).encode('utf-8')
                self._send_bytes(200, xml_bytes, {'Content-Type': 'application/xml'})
                return

            with state.lock:
                state.ops.append(('GET', key))
                entry = state.objects.get(key)
            if entry is None:
                self._send_bytes(404, b'NoSuchKey')
                return
            self._send_bytes(200, entry['bytes'], {
                'Content-Type': entry['content_type'],
                'Cache-Control': entry['cache_control'],
                'ETag': f'"{entry["etag"]}"',
            })

        def do_HEAD(self):
            body = self._read_body()
            if not self._auth_ok(body):
                self._send_bytes(403, b'', head_only=True)
                return
            bucket, key, _ = self._parse_bucket_and_key()
            if bucket != TEST_BUCKET:
                self._send_bytes(404, b'', head_only=True)
                return
            with state.lock:
                state.ops.append(('HEAD', key))
                if state.fail_head_for_key and key == state.fail_head_for_key:
                    entry = None
                else:
                    entry = state.objects.get(key)
            if entry is None:
                self._send_bytes(404, b'', head_only=True)
                return
            self._send_bytes(200, entry['bytes'], {
                'Content-Type': entry['content_type'],
                'Cache-Control': entry['cache_control'],
                'ETag': f'"{entry["etag"]}"',
            }, head_only=True)

        def do_PUT(self):
            body = self._read_body()
            if not self._auth_ok(body):
                self._send_bytes(403, b'SignatureDoesNotMatch')
                return
            bucket, key, _ = self._parse_bucket_and_key()
            if bucket != TEST_BUCKET or not key:
                self._send_bytes(404, b'NoSuchBucket')
                return
            etag = hashlib.md5(body).hexdigest()
            with state.lock:
                state.ops.append(('PUT', key))
                state.objects[key] = {
                    'bytes': body,
                    'etag': etag,
                    'content_type': self.headers.get('Content-Type', 'application/octet-stream'),
                    'cache_control': self.headers.get('Cache-Control', ''),
                }
            self._send_bytes(200, b'', {'ETag': f'"{etag}"'})

        def do_DELETE(self):
            body = self._read_body()
            if not self._auth_ok(body):
                self._send_bytes(403, b'SignatureDoesNotMatch')
                return
            bucket, key, _ = self._parse_bucket_and_key()
            if bucket != TEST_BUCKET or not key:
                self._send_bytes(404, b'NoSuchBucket')
                return
            with state.lock:
                state.ops.append(('DELETE', key))
                state.objects.pop(key, None)
            self._send_bytes(204, b'')

    return Handler


class PublishR2Test(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / 'game'
        self.dist = Path(self.tmp.name) / 'dist'
        self.secret_dir = Path(self.tmp.name) / 'secrets'
        self.secret_dir.mkdir(parents=True)

        (self.root / 'icons' / 'ui').mkdir(parents=True)
        (self.root / 'sound').mkdir(parents=True)
        (self.root / 'UI' / 'tgui').mkdir(parents=True)
        (self.root / 'icons' / 'ui' / 'hud.dmi').write_bytes(b'\x89PNG\r\n\x1a\nhud-v1')
        (self.root / 'sound' / 'click.ogg').write_bytes(b'OggS-click-v1')
        (self.root / 'UI' / 'tgui' / 'app.js').write_text('console.log("v1");\n', encoding='utf-8')

        self.cfg_path = self.root / 'assets.json'
        self.cfg_path.write_text(json.dumps({
            'schema': 1,
            'base_url': 'https://assets.example.invalid/civ13',
            'starter_pack': 'base',
            'pack_subdir': 'packs',
            'ui_subdir': 'ui',
            'packs': {
                'base': {
                    'include': ['icons/ui/*.dmi', 'sound/*.ogg'],
                    'priority': 100,
                    'keep_time': -1,
                },
            },
            'ui_groups': {
                'tgui': {
                    'files': {'app.js': 'UI/tgui/app.js'},
                },
            },
        }), encoding='utf-8')

        self.r2_state = MockR2State(page_size=2)
        self.httpd = ThreadingHTTPServer(('127.0.0.1', 0), make_r2_handler(self.r2_state))
        self.port = self.httpd.server_address[1]
        self.endpoint_url = f'http://127.0.0.1:{self.port}'
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

        self.cred_json = self.secret_dir / 'r2.json'
        self.cred_json.write_text(json.dumps({
            'endpoint_url': self.endpoint_url,
            'bucket': TEST_BUCKET,
            'access_key_id': TEST_ACCESS_KEY,
            'secret_access_key': TEST_SECRET_KEY,
            'region': TEST_REGION,
        }), encoding='utf-8')

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.tmp.cleanup()

    def build_version(self, tag: str):
        (self.root / 'icons' / 'ui' / 'hud.dmi').write_bytes(f'\x89PNG\r\n\x1a\nhud-{tag}'.encode('utf-8'))
        (self.root / 'UI' / 'tgui' / 'app.js').write_text(f'console.log("{tag}");\n', encoding='utf-8')
        bp.run_build(self.cfg_path, self.root, self.dist, clean=True)
        return json.loads((self.dist / 'manifest.json').read_text(encoding='utf-8'))

    def make_client(self) -> pr2.R2S3Client:
        creds = pr2.resolve_credentials(self.dist, credentials_file=self.cred_json, env={})
        return pr2.R2S3Client(creds=creds, timeout=10, sleep_fn=lambda _s: None)

    def test_atomic_cutover_uploads_manifest_last_and_idempotent_rerun_skips_assets(self):
        manifest = self.build_version('v1')
        pack_key = f"civ13/{manifest['packs']['base']['file']}"
        ui_key = f"civ13/{manifest['ui_groups']['tgui']['files']['app.js']}"
        manifest_key = 'civ13/manifest.json'

        client = self.make_client()
        res1 = pr2.publish_to_r2(
            dist_dir=self.dist,
            game='civ13',
            client=client,
            expect_base_url='https://assets.example.invalid/civ13',
        )
        self.assertTrue(res1['ok'])
        self.assertEqual(sorted(res1['uploaded']), sorted([pack_key, ui_key]))
        self.assertEqual(res1['skipped'], [])
        self.assertTrue(res1['manifest_uploaded'])

        # Verify strict atomic ordering: asset PUTs -> asset HEADs -> manifest.json PUT -> history PUT.
        put_pack_idx = self.r2_state.ops.index(('PUT', pack_key))
        put_ui_idx = self.r2_state.ops.index(('PUT', ui_key))
        head_pack_idx = self.r2_state.ops.index(('HEAD', pack_key))
        head_ui_idx = self.r2_state.ops.index(('HEAD', ui_key))
        put_manifest_idx = self.r2_state.ops.index(('PUT', manifest_key))
        self.assertLess(put_pack_idx, head_pack_idx)
        self.assertLess(put_ui_idx, head_ui_idx)
        self.assertLess(head_pack_idx, put_manifest_idx)
        self.assertLess(head_ui_idx, put_manifest_idx)

        # Verify Cache-Control and Content-Type stored on R2.
        self.assertEqual(self.r2_state.objects[pack_key]['cache_control'], pr2.IMMUTABLE_CACHE_CONTROL)
        self.assertEqual(self.r2_state.objects[pack_key]['content_type'], 'application/zip')
        self.assertEqual(self.r2_state.objects[ui_key]['cache_control'], pr2.IMMUTABLE_CACHE_CONTROL)
        self.assertEqual(self.r2_state.objects[ui_key]['content_type'], 'text/javascript; charset=utf-8')
        self.assertEqual(self.r2_state.objects[manifest_key]['cache_control'], pr2.MANIFEST_CACHE_CONTROL)

        # --check passes against live R2 state.
        chk = pr2.publish_to_r2(dist_dir=self.dist, game='civ13', client=client, check_only=True)
        self.assertEqual(chk['mode'], 'check')
        self.assertEqual(chk['assets_verified'], 2)

        # Second publish with identical build performs 0 asset PUTs and 0 manifest PUTs.
        self.r2_state.ops.clear()
        res2 = pr2.publish_to_r2(dist_dir=self.dist, game='civ13', client=client)
        self.assertEqual(res2['uploaded'], [])
        self.assertEqual(sorted(res2['skipped']), sorted([pack_key, ui_key]))
        self.assertFalse(res2['manifest_uploaded'])
        put_keys = [k for op, k in self.r2_state.ops if op == 'PUT']
        self.assertEqual(put_keys, ['civ13/_history/generations.json'])

    def test_retains_n_generations_prunes_older_and_preserves_status_and_other_games(self):
        # Seed unrelated objects that must never be pruned.
        self.r2_state.objects['civ13/status.json'] = {
            'bytes': b'{"players":5}',
            'etag': hashlib.md5(b'{"players":5}').hexdigest(),
            'content_type': 'application/json; charset=utf-8',
            'cache_control': 'public, max-age=15',
        }
        self.r2_state.objects['kepler-station/packs/station_12345678.zip'] = {
            'bytes': b'PK-kepler',
            'etag': hashlib.md5(b'PK-kepler').hexdigest(),
            'content_type': 'application/zip',
            'cache_control': pr2.IMMUTABLE_CACHE_CONTROL,
        }

        client = self.make_client()
        gen_keys: list[tuple[str, str]] = []
        for idx in range(1, 5):
            m = self.build_version(f'v{idx}')
            pk = f"civ13/{m['packs']['base']['file']}"
            uk = f"civ13/{m['ui_groups']['tgui']['files']['app.js']}"
            gen_keys.append((pk, uk))
            res = pr2.publish_to_r2(
                dist_dir=self.dist,
                game='civ13',
                client=client,
                keep_generations=3,
            )
            if idx <= 3:
                self.assertEqual(res['pruned'], [])
            else:
                # On v4, v1 keys must be pruned while v2, v3, and v4 stay intact!
                self.assertEqual(sorted(res['pruned']), sorted(list(gen_keys[0])))

        for pk, uk in gen_keys[1:]:
            self.assertIn(pk, self.r2_state.objects)
            self.assertIn(uk, self.r2_state.objects)
        self.assertNotIn(gen_keys[0][0], self.r2_state.objects)
        self.assertNotIn(gen_keys[0][1], self.r2_state.objects)
        self.assertIn('civ13/status.json', self.r2_state.objects)
        self.assertIn('kepler-station/packs/station_12345678.zip', self.r2_state.objects)

    def test_budget_guard_aborts_before_write_and_pre_cutover_head_failure_keeps_old_manifest(self):
        m1 = self.build_version('v1')
        client = self.make_client()
        pr2.publish_to_r2(dist_dir=self.dist, game='civ13', client=client)
        old_manifest_bytes = self.r2_state.objects['civ13/manifest.json']['bytes']

        # Build v2 and enforce an artificially tiny bucket byte cap -> must fail with 0 PUTs!
        m2 = self.build_version('v2')
        self.r2_state.ops.clear()
        with self.assertRaisesRegex(pr2.R2PublishError, 'free-tier budget exceeded'):
            pr2.publish_to_r2(
                dist_dir=self.dist,
                game='civ13',
                client=client,
                max_bucket_bytes=100,
            )
        self.assertEqual([op for op, _ in self.r2_state.ops if op in ('PUT', 'DELETE')], [])
        self.assertEqual(self.r2_state.objects['civ13/manifest.json']['bytes'], old_manifest_bytes)

        # Simulate R2 HEAD failure on new pack right before manifest cutover -> manifest MUST NOT flip!
        new_pack_key = f"civ13/{m2['packs']['base']['file']}"
        self.r2_state.fail_head_for_key = new_pack_key
        try:
            with self.assertRaisesRegex(pr2.R2PublishError, 'pre-cutover verification failed'):
                pr2.publish_to_r2(dist_dir=self.dist, game='civ13', client=client)
        finally:
            self.r2_state.fail_head_for_key = None
        self.assertEqual(self.r2_state.objects['civ13/manifest.json']['bytes'], old_manifest_bytes)

        # Reject --max-bucket-gib above free-tier guard (> 9.9 GiB).
        with self.assertRaisesRegex(pr2.R2PublishError, '9.9 GiB'):
            pr2.resolve_max_bucket_bytes(10.0)

    def test_dotenv_credentials_redaction_and_cli_dry_run_json(self):
        self.build_version('v1')
        dotenv_path = self.secret_dir / 'r2.env'
        dotenv_path.write_text(
            f'# Private R2 credentials\n'
            f'R2_ENDPOINT_URL="{self.endpoint_url}"\n'
            f'R2_BUCKET={TEST_BUCKET}\n'
            f'R2_ACCESS_KEY_ID={TEST_ACCESS_KEY}\n'
            f'R2_SECRET_ACCESS_KEY="{TEST_SECRET_KEY}"\n',
            encoding='utf-8',
        )

        # Credentials file inside --dist-dir must be rejected.
        unsafe_cred = self.dist / 'leaked.env'
        unsafe_cred.write_text(dotenv_path.read_text(encoding='utf-8'), encoding='utf-8')
        with self.assertRaisesRegex(pr2.R2PublishError, 'inside --dist-dir'):
            pr2.resolve_credentials(self.dist, credentials_file=unsafe_cred, env={})
        unsafe_cred.unlink()

        # Dry-run via CLI --json (including asset_packs.py --source-dir / --prefix / --max-gib aliases) writes nothing to R2.
        out_buf = io.StringIO()
        with contextlib.redirect_stdout(out_buf):
            rc = pr2.main([
                '--source-dir', str(self.dist),
                '--prefix', 'civ13',
                '--credentials-file', str(dotenv_path),
                '--max-gib', '8.5',
                '--keep-generations', '3',
                '--timeout-seconds', '30',
                '--dry-run',
                '--json',
            ])
        self.assertEqual(rc, 0)
        summary = json.loads(out_buf.getvalue())
        self.assertTrue(summary['ok'])
        self.assertEqual(summary['mode'], 'dry-run')
        self.assertEqual(len(summary['uploaded']), 2)
        self.assertEqual(self.r2_state.objects, {})

        # Secret redaction: if an error echoes secret_access_key, error output never leaks it.
        bad_env = self.secret_dir / 'bad.env'
        bad_env.write_text(
            f'R2_ENDPOINT_URL={self.endpoint_url}\n'
            f'R2_BUCKET={TEST_BUCKET}\n'
            f'R2_ACCESS_KEY_ID={TEST_ACCESS_KEY}\n'
            f'R2_SECRET_ACCESS_KEY=wrong-secret-triggering-403\n',
            encoding='utf-8',
        )
        self.r2_state.echo_secret_on_error = True
        err_buf = io.StringIO()
        with contextlib.redirect_stdout(err_buf):
            rc_err = pr2.main([
                '--dist-dir', str(self.dist),
                '--game', 'civ13',
                '--credentials-file', str(bad_env),
                '--json',
            ])
        self.assertEqual(rc_err, 1)
        err_json = json.loads(err_buf.getvalue())
        self.assertFalse(err_json['ok'])
        self.assertNotIn('wrong-secret-triggering-403', err_json['error'])
        self.assertNotIn(TEST_ACCESS_KEY, err_json['error'])


if __name__ == '__main__':
    unittest.main()
