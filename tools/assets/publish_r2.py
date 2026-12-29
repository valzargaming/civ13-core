#!/usr/bin/env python3
"""Zero-dependency Cloudflare R2 asset publisher and 10 GB free-tier budget guard.

Publishes deterministic outputs created by `tools/assets/build_packs.py` (`packs/*`,
`ui/*`, and `manifest.json`) to an S3-compatible Cloudflare R2 bucket under `<game>/`
using pure Python 3 standard library AWS Signature Version 4 (`AWS4-HMAC-SHA256`).

Unattended atomic update guarantees:
1. Validates local `manifest.json` (schema 1) and verifies every referenced `.zip` pack
   and hashed UI file exists inside `--dist-dir` with matching byte size and SHA-256.
2. Lists the shared R2 bucket once (`ListObjectsV2`) to measure exact multi-game bucket
   usage and identify already-present content-hashed objects (skipping redundant uploads
   to save R2 Class A writes).
3. Enforces a configurable bucket size ceiling (default `8.5` GiB, safely under R2's
   10 GB free tier) before writing to R2.
4. Uploads all new `packs/*` and `ui/*` objects with `Cache-Control: public, max-age=31536000, immutable`
   and accurate `Content-Type`.
5. Verifies every file listed in `manifest.json` via `HEAD` on R2 (`200 OK` and exact
   `Content-Length`) before cutover.
6. Uploads `<game>/manifest.json` LAST with `Cache-Control: no-cache, must-revalidate` so
   live or reconnecting players never hit a 404 during unattended auto-updates.
7. Records manifest generation history in `<game>/_history/generations.json` and prunes
   unreferenced old `packs/*` and `ui/*` hashes while preserving the latest N manifest
   generations (default 3) for in-flight region handovers.

Usage:
    py -3 tools/assets/publish_r2.py --dist-dir dist/assets --game civ13 --credentials-file /etc/civ13/r2.json
    py -3 tools/assets/publish_r2.py --dist-dir dist/assets --game civ13 --dry-run --json
    py -3 tools/assets/publish_r2.py --dist-dir dist/assets --game civ13 --check --json
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import datetime as dt
import hashlib
import hmac
import json
import os
from pathlib import Path, PurePosixPath
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

MANIFEST_SCHEMA = 1
DEFAULT_KEEP_GENERATIONS = 3
DEFAULT_MAX_BUCKET_GIB = 8.5
MAX_FREE_TIER_GIB = 9.9
GIB_BYTES = 1024 * 1024 * 1024

IMMUTABLE_CACHE_CONTROL = 'public, max-age=31536000, immutable'
MANIFEST_CACHE_CONTROL = 'no-cache, must-revalidate'
HISTORY_CACHE_CONTROL = 'no-store'

GAME_SLUG_RE = re.compile(r'^[a-z0-9][a-z0-9_-]{0,63}$')
ACCOUNT_ID_RE = re.compile(r'^[A-Za-z0-9]{8,64}$')
BUCKET_RE = re.compile(r'^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$')
SEG_RE = re.compile(r'^[A-Za-z0-9._-]+$')
BASE_URL_RE = re.compile(r'^https?://[^/?#\\"\'<>\s:][^?#\\"\'<>\s]*$', re.IGNORECASE)
TRANSIENT_HTTP_CODES = frozenset({408, 429, 500, 502, 503, 504})

MIME_BY_EXT = {
    '.br': 'application/octet-stream',
    '.css': 'text/css; charset=utf-8',
    '.dmi': 'image/png',
    '.gif': 'image/gif',
    '.html': 'text/html; charset=utf-8',
    '.ico': 'image/x-icon',
    '.jpeg': 'image/jpeg',
    '.jpg': 'image/jpeg',
    '.js': 'text/javascript; charset=utf-8',
    '.json': 'application/json; charset=utf-8',
    '.map': 'application/json; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8',
    '.mp3': 'audio/mpeg',
    '.ogg': 'audio/ogg',
    '.opus': 'audio/ogg; codecs=opus',
    '.png': 'image/png',
    '.svg': 'image/svg+xml',
    '.txt': 'text/plain; charset=utf-8',
    '.wasm': 'application/wasm',
    '.wav': 'audio/wav',
    '.webm': 'video/webm',
    '.webp': 'image/webp',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
    '.zip': 'application/zip',
}


class R2PublishError(RuntimeError):
    """Raised when validation, budget checks, or R2 operations fail."""


@dataclass(frozen=True)
class R2Credentials:
    endpoint_url: str
    bucket: str
    access_key_id: str
    secret_access_key: str
    region: str = 'auto'


@dataclass(frozen=True)
class R2ObjectMeta:
    key: str
    size: int
    etag: str = ''
    last_modified: str = ''


@dataclass(frozen=True)
class LocalAsset:
    rel_path: str
    r2_key: str
    abs_path: Path
    size_bytes: int
    sha256: str
    md5: str
    content_type: str


def redact_secrets(message: str, secrets_to_hide: list[str]) -> str:
    out = str(message)
    for secret in secrets_to_hide:
        if secret and len(secret) >= 4 and secret in out:
            out = out.replace(secret, '[REDACTED]')
    return out


def validate_game_slug(value: str) -> str:
    cleaned = (value or '').strip()
    if not GAME_SLUG_RE.match(cleaned):
        raise R2PublishError(
            f'--game must match ^[a-z0-9][a-z0-9_-]{{0,63}}$: {value!r}'
        )
    return cleaned


def validate_rel_posix(path_str: str, label: str) -> str:
    if not isinstance(path_str, str) or not path_str or len(path_str) > 256:
        raise R2PublishError(f'{label} must be a non-empty relative path (<= 256 chars): {path_str!r}')
    if '\\' in path_str or path_str.startswith('/') or path_str.endswith('/'):
        raise R2PublishError(f'{label} must be a forward-slash relative path: {path_str!r}')
    for seg in path_str.split('/'):
        if not seg or seg in ('.', '..') or not SEG_RE.match(seg):
            raise R2PublishError(f'{label} contains unsafe segment {seg!r}: {path_str!r}')
    return path_str


def normalize_base_url(url: str | None, label: str = 'base_url') -> str | None:
    if url is None or url == '':
        return None
    if not isinstance(url, str) or len(url) > 512 or not BASE_URL_RE.match(url):
        raise R2PublishError(f'{label} must be a valid http(s):// URL without query/fragment: {url!r}')
    if any(ord(ch) <= 32 or ord(ch) >= 127 for ch in url):
        raise R2PublishError(f'{label} contains control or non-ASCII characters: {url!r}')
    norm = url.rstrip('/')
    if norm.lower() in ('http:', 'https:'):
        raise R2PublishError(f'{label} is missing a host: {url!r}')
    return norm


def content_type_for(rel_posix: str) -> str:
    ext = PurePosixPath(rel_posix).suffix.lower()
    return MIME_BY_EXT.get(ext, 'application/octet-stream')


def parse_credentials_file(path: Path) -> dict[str, str]:
    if not path.is_file():
        raise R2PublishError(f'credentials file not found: {path}')
    text = path.read_text(encoding='utf-8-sig').strip()
    if not text:
        raise R2PublishError(f'credentials file is empty: {path}')
    if text.startswith('{'):
        try:
            raw = json.loads(text)
        except ValueError as exc:
            raise R2PublishError(f'invalid JSON in credentials file {path}') from exc
        if not isinstance(raw, dict):
            raise R2PublishError(f'credentials file root must be a JSON object: {path}')
        return {str(k).strip(): str(v).strip() for k, v in raw.items() if v is not None and str(v).strip()}

    parsed: dict[str, str] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith('#'):
            continue
        if line.startswith('export '):
            line = line[7:].strip()
        if '=' not in line:
            raise R2PublishError(f'invalid line in credentials file {path}')
        key, val = line.split('=', 1)
        key = key.strip()
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
            val = val[1:-1]
        if key and val:
            parsed[key] = val
    return parsed


def resolve_credentials(
    dist_dir: Path,
    credentials_file: Path | None = None,
    account_id: str | None = None,
    endpoint_url: str | None = None,
    bucket: str | None = None,
    region: str | None = None,
    env: dict[str, str] | None = None,
) -> R2Credentials:
    environ = env if env is not None else os.environ
    cred_path_raw = credentials_file or (
        Path(environ['R2_CREDENTIALS_FILE']) if environ.get('R2_CREDENTIALS_FILE') else None
    )

    file_vals: dict[str, str] = {}
    if cred_path_raw is not None:
        cred_resolved = Path(cred_path_raw).resolve()
        dist_resolved = dist_dir.resolve()
        if cred_resolved == dist_resolved or dist_resolved in cred_resolved.parents:
            raise R2PublishError('refusing credentials file located inside --dist-dir')
        file_vals = parse_credentials_file(cred_resolved)

    def pick(*keys: str, explicit: str | None = None, default: str | None = None) -> str | None:
        if explicit is not None and str(explicit).strip():
            return str(explicit).strip()
        for k in keys:
            if environ.get(k, '').strip():
                return environ[k].strip()
        for k in keys:
            if file_vals.get(k, '').strip():
                return file_vals[k].strip()
        return default

    eff_account = pick('R2_ACCOUNT_ID', 'CF_ACCOUNT_ID', 'account_id', explicit=account_id)
    eff_endpoint = pick('R2_ENDPOINT_URL', 'endpoint_url', explicit=endpoint_url)
    eff_bucket = pick('R2_BUCKET', 'bucket', explicit=bucket)
    eff_access = pick('R2_ACCESS_KEY_ID', 'AWS_ACCESS_KEY_ID', 'access_key_id')
    eff_secret = pick('R2_SECRET_ACCESS_KEY', 'AWS_SECRET_ACCESS_KEY', 'secret_access_key')
    eff_region = pick('R2_REGION', 'region', explicit=region, default='auto') or 'auto'

    if not eff_endpoint:
        if not eff_account:
            raise R2PublishError(
                'missing R2 account_id (pass --account-id, set R2_ACCOUNT_ID, or provide endpoint_url)'
            )
        if not ACCOUNT_ID_RE.match(eff_account):
            raise R2PublishError('invalid R2 account_id format')
        eff_endpoint = f'https://{eff_account}.r2.cloudflarestorage.com'

    norm_endpoint = normalize_base_url(eff_endpoint, 'R2 endpoint_url')
    if not norm_endpoint:
        raise R2PublishError('invalid R2 endpoint_url')
    if not eff_bucket or not BUCKET_RE.match(eff_bucket):
        raise R2PublishError(f'missing or invalid R2 bucket name: {eff_bucket!r}')
    if not eff_access or not eff_secret:
        raise R2PublishError(
            'missing R2 credentials (set R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY or pass --credentials-file)'
        )

    return R2Credentials(
        endpoint_url=norm_endpoint,
        bucket=eff_bucket,
        access_key_id=eff_access,
        secret_access_key=eff_secret,
        region=eff_region,
    )


def _rfc3986_quote(value: str, safe: str = '') -> str:
    return urllib.parse.quote(value, safe=safe)


def _hmac_sha256(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode('utf-8'), hashlib.sha256).digest()


def build_sigv4_headers(
    method: str,
    endpoint_url: str,
    path: str,
    query_params: dict[str, str] | None,
    payload: bytes,
    creds: R2Credentials,
    extra_headers: dict[str, str] | None = None,
    now_utc: dt.datetime | None = None,
) -> tuple[str, dict[str, str]]:
    """Constructs a signed URL and AWS Signature Version 4 header dict for an S3/R2 request."""
    parsed_ep = urllib.parse.urlsplit(endpoint_url)
    base_path = parsed_ep.path.rstrip('/')
    full_path = f'{base_path}{path}' if path.startswith('/') else f'{base_path}/{path}'
    encoded_path = '/'.join(_rfc3986_quote(seg, safe='') for seg in full_path.split('/'))

    qp = query_params or {}
    sorted_q = sorted((_rfc3986_quote(str(k)), _rfc3986_quote(str(v))) for k, v in qp.items())
    canonical_querystring = '&'.join(f'{k}={v}' for k, v in sorted_q)

    ts = now_utc or dt.datetime.now(dt.timezone.utc)
    amz_date = ts.strftime('%Y%m%dT%H%M%SZ')
    date_stamp = ts.strftime('%Y%m%d')
    payload_hash = hashlib.sha256(payload).hexdigest()

    host_header = parsed_ep.netloc
    headers_to_sign: dict[str, str] = {
        'host': host_header,
        'x-amz-content-sha256': payload_hash,
        'x-amz-date': amz_date,
    }
    out_headers: dict[str, str] = {
        'X-Amz-Content-Sha256': payload_hash,
        'X-Amz-Date': amz_date,
        'User-Agent': 'civ13-core-publish-r2/1.0',
    }
    if extra_headers:
        for h_name, h_val in extra_headers.items():
            clean_val = ' '.join(str(h_val).strip().split())
            out_headers[h_name] = clean_val
            lower_name = h_name.lower()
            if lower_name in ('cache-control', 'content-type'):
                headers_to_sign[lower_name] = clean_val

    signed_header_names = sorted(headers_to_sign.keys())
    canonical_headers = ''.join(f'{name}:{headers_to_sign[name]}\n' for name in signed_header_names)
    signed_headers_str = ';'.join(signed_header_names)

    canonical_request = '\n'.join([
        method.upper(),
        encoded_path,
        canonical_querystring,
        canonical_headers,
        signed_headers_str,
        payload_hash,
    ])
    credential_scope = f'{date_stamp}/{creds.region}/s3/aws4_request'
    string_to_sign = '\n'.join([
        'AWS4-HMAC-SHA256',
        amz_date,
        credential_scope,
        hashlib.sha256(canonical_request.encode('utf-8')).hexdigest(),
    ])

    k_date = _hmac_sha256(f'AWS4{creds.secret_access_key}'.encode('utf-8'), date_stamp)
    k_region = _hmac_sha256(k_date, creds.region)
    k_service = _hmac_sha256(k_region, 's3')
    k_signing = _hmac_sha256(k_service, 'aws4_request')
    signature = hmac.new(k_signing, string_to_sign.encode('utf-8'), hashlib.sha256).hexdigest()

    out_headers['Authorization'] = (
        f'AWS4-HMAC-SHA256 Credential={creds.access_key_id}/{credential_scope}, '
        f'SignedHeaders={signed_headers_str}, Signature={signature}'
    )
    if method.upper() in ('PUT', 'POST'):
        out_headers['Content-Length'] = str(len(payload))

    url = f'{parsed_ep.scheme}://{parsed_ep.netloc}{encoded_path}'
    if canonical_querystring:
        url = f'{url}?{canonical_querystring}'
    return url, out_headers


class R2S3Client:
    """Zero-dependency S3-compatible client for Cloudflare R2."""

    def __init__(
        self,
        creds: R2Credentials,
        timeout: int = 120,
        max_retries: int = 3,
        opener=None,
        sleep_fn=time.sleep,
    ):
        self.creds = creds
        self.timeout = timeout
        self.max_retries = max_retries
        self.sleep_fn = sleep_fn
        if opener is not None:
            self._opener = opener
        else:
            ctx = ssl.create_default_context()
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
            self._opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx))

    def _secrets(self) -> list[str]:
        return [self.creds.access_key_id, self.creds.secret_access_key]

    def request(
        self,
        method: str,
        key: str | None = None,
        query_params: dict[str, str] | None = None,
        payload: bytes = b'',
        extra_headers: dict[str, str] | None = None,
        allow_404: bool = False,
    ) -> tuple[int, dict[str, str], bytes]:
        path = f'/{self.creds.bucket}' if not key else f'/{self.creds.bucket}/{key}'
        attempt = 0
        while True:
            attempt += 1
            url, headers = build_sigv4_headers(
                method=method,
                endpoint_url=self.creds.endpoint_url,
                path=path,
                query_params=query_params,
                payload=payload,
                creds=self.creds,
                extra_headers=extra_headers,
            )
            data_arg = payload if method.upper() in ('PUT', 'POST') else None
            req = urllib.request.Request(url, data=data_arg, headers=headers, method=method.upper())
            try:
                with self._opener.open(req, timeout=self.timeout) as resp:
                    status = int(resp.getcode() or 200)
                    resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                    body = b'' if method.upper() == 'HEAD' else resp.read()
                    return status, resp_headers, body
            except urllib.error.HTTPError as exc:
                status = int(exc.code)
                try:
                    err_body = exc.read()
                except Exception:
                    err_body = b''
                resp_headers = {k.lower(): v for k, v in (exc.headers.items() if exc.headers else [])}
                if status == 404 and allow_404:
                    return 404, resp_headers, b''
                if status in TRANSIENT_HTTP_CODES and attempt <= self.max_retries:
                    self.sleep_fn(0.25 * (2 ** (attempt - 1)))
                    continue
                snippet = err_body.decode('utf-8', errors='replace').strip()[:240]
                msg = redact_secrets(
                    f'R2 {method.upper()} {key or "/"} failed with HTTP {status}: {snippet}',
                    self._secrets(),
                )
                raise R2PublishError(msg) from exc
            except (urllib.error.URLError, TimeoutError, OSError) as exc:
                if attempt <= self.max_retries:
                    self.sleep_fn(0.25 * (2 ** (attempt - 1)))
                    continue
                msg = redact_secrets(
                    f'R2 {method.upper()} {key or "/"} network error: {exc}',
                    self._secrets(),
                )
                raise R2PublishError(msg) from exc

    def list_objects(self, prefix: str = '') -> dict[str, R2ObjectMeta]:
        objects: dict[str, R2ObjectMeta] = {}
        continuation: str | None = None
        while True:
            qp: dict[str, str] = {'list-type': '2', 'max-keys': '1000'}
            if prefix:
                qp['prefix'] = prefix
            if continuation:
                qp['continuation-token'] = continuation
            _, _, xml_bytes = self.request('GET', key=None, query_params=qp)
            try:
                root = ET.fromstring(xml_bytes)
            except ET.ParseError as exc:
                raise R2PublishError('invalid XML from R2 ListObjectsV2') from exc

            for elem in root.iter():
                tag = elem.tag.split('}', 1)[-1]
                if tag != 'Contents':
                    continue
                obj_key = ''
                obj_size = 0
                obj_etag = ''
                obj_lastmod = ''
                for child in elem:
                    ctag = child.tag.split('}', 1)[-1]
                    text = (child.text or '').strip()
                    if ctag == 'Key':
                        obj_key = text
                    elif ctag == 'Size':
                        obj_size = int(text or '0')
                    elif ctag == 'ETag':
                        obj_etag = text.strip('"')
                    elif ctag == 'LastModified':
                        obj_lastmod = text
                if obj_key:
                    objects[obj_key] = R2ObjectMeta(
                        key=obj_key,
                        size=obj_size,
                        etag=obj_etag,
                        last_modified=obj_lastmod,
                    )

            is_truncated = False
            next_token = None
            for elem in root:
                tag = elem.tag.split('}', 1)[-1]
                text = (elem.text or '').strip()
                if tag == 'IsTruncated' and text.lower() == 'true':
                    is_truncated = True
                elif tag == 'NextContinuationToken' and text:
                    next_token = text
            if not is_truncated:
                break
            if not next_token:
                raise R2PublishError('R2 ListObjectsV2 returned IsTruncated=true without NextContinuationToken')
            continuation = next_token
        return objects

    def get_bytes(self, key: str, allow_404: bool = False) -> bytes | None:
        status, _, body = self.request('GET', key=key, allow_404=allow_404)
        if status == 404:
            return None
        return body

    def head_size(self, key: str) -> int | None:
        status, headers, _ = self.request('HEAD', key=key, allow_404=True)
        if status == 404:
            return None
        raw_len = headers.get('content-length')
        if raw_len is None:
            return None
        try:
            return int(raw_len)
        except ValueError:
            return None

    def put_bytes(self, key: str, data: bytes, content_type: str, cache_control: str) -> None:
        self.request(
            'PUT',
            key=key,
            payload=data,
            extra_headers={
                'Content-Type': content_type,
                'Cache-Control': cache_control,
            },
        )

    def delete_key(self, key: str) -> None:
        self.request('DELETE', key=key, allow_404=True)


def extract_manifest_rel_files(manifest: dict) -> list[str]:
    if not isinstance(manifest, dict):
        raise R2PublishError('manifest root must be a JSON object')
    if manifest.get('schema') != MANIFEST_SCHEMA:
        raise R2PublishError(f'unsupported manifest schema: {manifest.get("schema")!r}')

    files: set[str] = set()
    packs = manifest.get('packs') or {}
    if not isinstance(packs, dict):
        raise R2PublishError('manifest packs must be a JSON object')
    for pid, entry in packs.items():
        if not isinstance(entry, dict):
            raise R2PublishError(f'pack {pid!r} must be a JSON object')
        rel = validate_rel_posix(entry.get('file', ''), f'pack {pid!r} file')
        if not rel.lower().endswith('.zip'):
            raise R2PublishError(f'pack {pid!r} file must end with .zip: {rel!r}')
        files.add(rel)

    ui_groups = manifest.get('ui_groups') or {}
    if not isinstance(ui_groups, dict):
        raise R2PublishError('manifest ui_groups must be a JSON object')
    for gid, group in ui_groups.items():
        if not isinstance(group, dict):
            raise R2PublishError(f'ui_group {gid!r} must be a JSON object')
        gfiles = group.get('files') or {}
        if not isinstance(gfiles, dict):
            raise R2PublishError(f'ui_group {gid!r} files must be a JSON object')
        for logical, rel_out in gfiles.items():
            validate_rel_posix(logical, f'ui_group {gid!r} logical key')
            rel = validate_rel_posix(rel_out, f'ui_group {gid!r} output')
            files.add(rel)
    return sorted(files)


def inspect_local_build(
    dist_dir: Path,
    game: str,
    manifest_path: Path | None = None,
    expect_base_url: str | None = None,
) -> tuple[Path, bytes, dict, list[LocalAsset]]:
    dist_resolved = dist_dir.resolve()
    if not dist_resolved.is_dir():
        raise R2PublishError(f'--dist-dir is not a directory: {dist_dir}')

    mpath = (manifest_path or (dist_resolved / 'manifest.json')).resolve()
    if not mpath.is_file():
        raise R2PublishError(f'manifest.json not found at {mpath}')

    manifest_bytes = mpath.read_bytes()
    try:
        manifest = json.loads(manifest_bytes.decode('utf-8'))
    except Exception as exc:
        raise R2PublishError(f'invalid manifest JSON at {mpath}: {exc}') from exc

    if expect_base_url is not None:
        expected_norm = normalize_base_url(expect_base_url, '--expect-base-url')
        actual_norm = normalize_base_url(manifest.get('base_url'), 'manifest base_url')
        if actual_norm != expected_norm:
            raise R2PublishError(
                f'manifest base_url mismatch: expected {expected_norm!r}, got {actual_norm!r}'
            )
    elif manifest.get('base_url') is not None:
        normalize_base_url(manifest.get('base_url'), 'manifest base_url')

    rel_files = extract_manifest_rel_files(manifest)

    pack_expectations: dict[str, tuple[int | None, str | None]] = {}
    for pid, entry in (manifest.get('packs') or {}).items():
        rel = entry['file']
        size_exp = entry.get('size_bytes')
        sha_exp = entry.get('sha256')
        if size_exp is not None and (isinstance(size_exp, bool) or not isinstance(size_exp, int) or size_exp < 0):
            raise R2PublishError(f'pack {pid!r} has invalid size_bytes: {size_exp!r}')
        if sha_exp is not None and (not isinstance(sha_exp, str) or not re.fullmatch(r'[0-9a-f]{64}', sha_exp)):
            raise R2PublishError(f'pack {pid!r} has invalid sha256: {sha_exp!r}')
        pack_expectations[rel] = (size_exp, sha_exp)

    assets: list[LocalAsset] = []
    for rel in rel_files:
        candidate = (dist_resolved / rel).resolve()
        try:
            candidate.relative_to(dist_resolved)
        except ValueError as exc:
            raise R2PublishError(f'asset path escapes --dist-dir: {rel!r}') from exc
        if not candidate.is_file():
            raise R2PublishError(f'missing local asset referenced by manifest.json: {rel}')
        data = candidate.read_bytes()
        sha256_hex = hashlib.sha256(data).hexdigest()
        md5_hex = hashlib.md5(data).hexdigest()
        if rel in pack_expectations:
            exp_size, exp_sha = pack_expectations[rel]
            if exp_size is not None and len(data) != exp_size:
                raise R2PublishError(
                    f'size mismatch for {rel}: disk has {len(data)} bytes, manifest expects {exp_size}'
                )
            if exp_sha is not None and sha256_hex != exp_sha:
                raise R2PublishError(
                    f'sha256 mismatch for {rel}: disk has {sha256_hex}, manifest expects {exp_sha}'
                )
        else:
            # Verify hashed UI filenames carry their 12-hex SHA-256 token.
            sha12 = sha256_hex[:12]
            leaf = PurePosixPath(rel).name
            if f'.{sha12}.' not in leaf and not leaf.endswith(f'.{sha12}'):
                raise R2PublishError(
                    f'UI asset hash mismatch for {rel}: expected .{sha12} token in filename'
                )

        assets.append(LocalAsset(
            rel_path=rel,
            r2_key=f'{game}/{rel}',
            abs_path=candidate,
            size_bytes=len(data),
            sha256=sha256_hex,
            md5=md5_hex,
            content_type=content_type_for(rel),
        ))
    return mpath, manifest_bytes, manifest, assets


def _object_matches_local(remote: R2ObjectMeta | None, local: LocalAsset) -> bool:
    if remote is None or remote.size != local.size_bytes:
        return False
    # Non-multipart S3/R2 ETags are 32-char lowercase hex MD5 digests.
    if remote.etag and re.fullmatch(r'[0-9a-fA-F]{32}', remote.etag):
        return remote.etag.lower() == local.md5.lower()
    return True


def _is_managed_asset_key(game: str, r2_key: str) -> bool:
    prefix_packs = f'{game}/packs/'
    prefix_ui = f'{game}/ui/'
    return r2_key.startswith(prefix_packs) or r2_key.startswith(prefix_ui)


def _load_prior_generations(client: R2S3Client, game: str, all_objects: dict[str, R2ObjectMeta]) -> tuple[bytes | None, set[str], list[dict]]:
    manifest_key = f'{game}/manifest.json'
    history_key = f'{game}/_history/generations.json'

    live_manifest_bytes: bytes | None = None
    live_rel_files: set[str] = set()
    prior_gens: list[dict] = []

    if manifest_key in all_objects:
        live_manifest_bytes = client.get_bytes(manifest_key, allow_404=True)
        if live_manifest_bytes:
            try:
                live_parsed = json.loads(live_manifest_bytes.decode('utf-8'))
                live_files = extract_manifest_rel_files(live_parsed)
                live_rel_files = set(live_files)
                prior_gens.append({
                    'manifest_sha256': hashlib.sha256(live_manifest_bytes).hexdigest(),
                    'files': live_files,
                })
            except Exception:
                pass

    if history_key in all_objects:
        hist_bytes = client.get_bytes(history_key, allow_404=True)
        if hist_bytes:
            try:
                hist_parsed = json.loads(hist_bytes.decode('utf-8'))
                raw_gens = hist_parsed.get('generations', []) if isinstance(hist_parsed, dict) else []
                if isinstance(raw_gens, list):
                    for item in raw_gens:
                        if not isinstance(item, dict):
                            continue
                        m_sha = item.get('manifest_sha256')
                        files = item.get('files')
                        if isinstance(m_sha, str) and m_sha and isinstance(files, list):
                            clean_files = [
                                f for f in files
                                if isinstance(f, str) and (f.startswith('packs/') or f.startswith('ui/'))
                            ]
                            prior_gens.append({
                                'manifest_sha256': m_sha,
                                'published_at': item.get('published_at'),
                                'files': sorted(set(clean_files)),
                            })
            except Exception:
                pass

    return live_manifest_bytes, live_rel_files, prior_gens


def build_retained_generations(
    new_manifest_sha: str,
    new_rel_files: list[str],
    prior_gens: list[dict],
    keep_generations: int,
    now_iso: str,
) -> list[dict]:
    retained: list[dict] = [{
        'manifest_sha256': new_manifest_sha,
        'published_at': now_iso,
        'files': sorted(set(new_rel_files)),
    }]
    seen = {new_manifest_sha}
    for gen in prior_gens:
        if len(retained) >= keep_generations:
            break
        m_sha = gen.get('manifest_sha256')
        if not isinstance(m_sha, str) or not m_sha or m_sha in seen:
            continue
        seen.add(m_sha)
        entry = {
            'manifest_sha256': m_sha,
            'files': sorted(set(gen.get('files') or [])),
        }
        if gen.get('published_at'):
            entry['published_at'] = gen['published_at']
        retained.append(entry)
    return retained


def resolve_max_bucket_bytes(max_bucket_gib: float, max_bucket_bytes: int | None = None) -> int:
    if max_bucket_bytes is not None:
        if max_bucket_bytes < 1 or max_bucket_bytes > int(MAX_FREE_TIER_GIB * GIB_BYTES):
            raise R2PublishError(
                f'--max-bucket-bytes must be between 1 and {int(MAX_FREE_TIER_GIB * GIB_BYTES)} (< 10 GB R2 free tier)'
            )
        return max_bucket_bytes
    if max_bucket_gib <= 0 or max_bucket_gib > MAX_FREE_TIER_GIB:
        raise R2PublishError(
            f'--max-bucket-gib must be > 0 and <= {MAX_FREE_TIER_GIB} GiB to stay inside Cloudflare R2 free tier'
        )
    return int(max_bucket_gib * GIB_BYTES)


def publish_to_r2(
    dist_dir: Path,
    game: str,
    client: R2S3Client,
    manifest_path: Path | None = None,
    expect_base_url: str | None = None,
    keep_generations: int = DEFAULT_KEEP_GENERATIONS,
    max_bucket_bytes: int = int(DEFAULT_MAX_BUCKET_GIB * GIB_BYTES),
    dry_run: bool = False,
    check_only: bool = False,
) -> dict:
    slug = validate_game_slug(game)
    if keep_generations < 1 or keep_generations > 50:
        raise R2PublishError('--keep-generations must be between 1 and 50')

    mpath, manifest_bytes, manifest, assets = inspect_local_build(
        dist_dir=dist_dir,
        game=slug,
        manifest_path=manifest_path,
        expect_base_url=expect_base_url,
    )
    manifest_key = f'{slug}/manifest.json'
    history_key = f'{slug}/_history/generations.json'
    manifest_sha = hashlib.sha256(manifest_bytes).hexdigest()

    all_objects = client.list_objects()
    current_bucket_bytes = sum(obj.size for obj in all_objects.values())

    if check_only:
        missing = [a.r2_key for a in assets if not _object_matches_local(all_objects.get(a.r2_key), a)]
        if missing:
            raise R2PublishError(f'--check failed: missing or mismatched R2 objects: {", ".join(missing[:10])}')
        remote_manifest = client.get_bytes(manifest_key, allow_404=True)
        if remote_manifest is None:
            raise R2PublishError(f'--check failed: missing remote manifest {manifest_key}')
        if remote_manifest != manifest_bytes:
            raise R2PublishError(f'--check failed: remote manifest {manifest_key} differs from {mpath}')
        if current_bucket_bytes > max_bucket_bytes:
            raise R2PublishError(
                f'--check failed: R2 bucket usage {current_bucket_bytes} exceeds cap {max_bucket_bytes}'
            )
        return {
            'ok': True,
            'mode': 'check',
            'game': slug,
            'bucket': client.creds.bucket,
            'manifest_key': manifest_key,
            'manifest_sha256': manifest_sha,
            'assets_verified': len(assets),
            'bucket_bytes': current_bucket_bytes,
            'max_bucket_bytes': max_bucket_bytes,
        }

    live_manifest_bytes, live_rel_files, prior_gens = _load_prior_generations(client, slug, all_objects)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    retained_gens = build_retained_generations(
        new_manifest_sha=manifest_sha,
        new_rel_files=[a.rel_path for a in assets],
        prior_gens=prior_gens,
        keep_generations=keep_generations,
        now_iso=now_iso,
    )
    history_bytes = (json.dumps({
        'schema': 1,
        'game': slug,
        'keep_generations': keep_generations,
        'generations': retained_gens,
    }, indent=2) + '\n').encode('utf-8')

    retained_keys = {f'{slug}/{rel}' for gen in retained_gens for rel in gen['files']}
    live_keys = {f'{slug}/{rel}' for rel in live_rel_files}

    to_upload: list[LocalAsset] = []
    skipped: list[str] = []
    upload_delta_bytes = 0
    for asset in assets:
        existing = all_objects.get(asset.r2_key)
        if _object_matches_local(existing, asset):
            skipped.append(asset.r2_key)
        else:
            to_upload.append(asset)
            old_size = existing.size if existing else 0
            upload_delta_bytes += asset.size_bytes - old_size

    prunable_pre_cutover: list[R2ObjectMeta] = []
    prunable_post_cutover: list[R2ObjectMeta] = []
    for key, meta in sorted(all_objects.items()):
        if not _is_managed_asset_key(slug, key):
            continue
        if key in retained_keys:
            continue
        if key in live_keys:
            # Referenced by live manifest right now (happens when keep_generations == 1);
            # must only be deleted AFTER new manifest.json is uploaded!
            prunable_post_cutover.append(meta)
        else:
            prunable_pre_cutover.append(meta)

    old_manifest_size = all_objects[manifest_key].size if manifest_key in all_objects else 0
    old_history_size = all_objects[history_key].size if history_key in all_objects else 0
    meta_delta = (len(manifest_bytes) - old_manifest_size) + (len(history_bytes) - old_history_size)

    pre_prune_bytes = sum(m.size for m in prunable_pre_cutover)
    post_prune_bytes = sum(m.size for m in prunable_post_cutover)
    total_prune_bytes = pre_prune_bytes + post_prune_bytes

    peak_without_pre_prune = current_bucket_bytes + upload_delta_bytes + max(0, meta_delta)
    peak_with_pre_prune = peak_without_pre_prune - pre_prune_bytes
    projected_final_bytes = current_bucket_bytes + upload_delta_bytes + meta_delta - total_prune_bytes

    if projected_final_bytes > max_bucket_bytes or peak_with_pre_prune > max_bucket_bytes:
        raise R2PublishError(
            f'R2 free-tier budget exceeded: projected={projected_final_bytes} bytes '
            f'(peak={peak_with_pre_prune} bytes) > max_bucket_bytes={max_bucket_bytes}'
        )

    need_pre_prune = peak_without_pre_prune > max_bucket_bytes
    manifest_changed = live_manifest_bytes != manifest_bytes
    all_pruned_keys = [m.key for m in prunable_pre_cutover] + [m.key for m in prunable_post_cutover]

    if dry_run:
        return {
            'ok': True,
            'mode': 'dry-run',
            'game': slug,
            'bucket': client.creds.bucket,
            'manifest_key': manifest_key,
            'manifest_sha256': manifest_sha,
            'manifest_changed': manifest_changed,
            'packs': len(manifest.get('packs') or {}),
            'ui_groups': len(manifest.get('ui_groups') or {}),
            'uploaded': [a.r2_key for a in to_upload],
            'skipped': skipped,
            'pruned': all_pruned_keys,
            'retained_generations': len(retained_gens),
            'bucket_bytes_before': current_bucket_bytes,
            'bucket_bytes_after': projected_final_bytes,
            'max_bucket_bytes': max_bucket_bytes,
        }

    # 1. If peak upload would exceed cap without reclaiming already-unreferenced generations,
    #    delete only generations not referenced by the currently live manifest.json.
    pruned_now: list[str] = []
    if need_pre_prune:
        for meta in prunable_pre_cutover:
            client.delete_key(meta.key)
            pruned_now.append(meta.key)

    # 2. Upload all new or updated immutable packs/* and ui/* objects BEFORE manifest.json.
    for asset in to_upload:
        client.put_bytes(
            key=asset.r2_key,
            data=asset.abs_path.read_bytes(),
            content_type=asset.content_type,
            cache_control=IMMUTABLE_CACHE_CONTROL,
        )

    # 3. Verify EVERY file listed in manifest.json is live in R2 with exact Content-Length.
    for asset in assets:
        remote_size = client.head_size(asset.r2_key)
        if remote_size is None:
            raise R2PublishError(
                f'pre-cutover verification failed: {asset.r2_key} missing on R2 before manifest upload'
            )
        if remote_size != asset.size_bytes:
            raise R2PublishError(
                f'pre-cutover verification failed: {asset.r2_key} size {remote_size} != {asset.size_bytes}'
            )

    # 4. Atomic cutover: upload <game>/manifest.json LAST.
    if manifest_changed:
        client.put_bytes(
            key=manifest_key,
            data=manifest_bytes,
            content_type='application/json; charset=utf-8',
            cache_control=MANIFEST_CACHE_CONTROL,
        )

    # 5. Record retained generation metadata and prune remaining unreferenced old objects.
    client.put_bytes(
        key=history_key,
        data=history_bytes,
        content_type='application/json; charset=utf-8',
        cache_control=HISTORY_CACHE_CONTROL,
    )

    remaining_to_prune = (
        prunable_post_cutover if need_pre_prune else (prunable_pre_cutover + prunable_post_cutover)
    )
    for meta in remaining_to_prune:
        client.delete_key(meta.key)
        pruned_now.append(meta.key)

    return {
        'ok': True,
        'mode': 'publish',
        'game': slug,
        'bucket': client.creds.bucket,
        'manifest_key': manifest_key,
        'manifest_sha256': manifest_sha,
        'manifest_uploaded': manifest_changed,
        'packs': len(manifest.get('packs') or {}),
        'ui_groups': len(manifest.get('ui_groups') or {}),
        'uploaded': [a.r2_key for a in to_upload],
        'skipped': skipped,
        'verified': len(assets),
        'pruned': pruned_now,
        'retained_generations': len(retained_gens),
        'bucket_bytes_before': current_bucket_bytes,
        'bucket_bytes_after': projected_final_bytes,
        'max_bucket_bytes': max_bucket_bytes,
    }


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Publish content-hashed BYOND asset packs and UI files atomically to Cloudflare R2.'
    )
    parser.add_argument(
        '--dist-dir', '--source-dir', '--out-dir', '--dir',
        dest='dist_dir',
        required=True,
        type=Path,
        help='Directory built by build_packs.py containing manifest.json, packs/*, and ui/*',
    )
    parser.add_argument(
        '--game', '--prefix',
        dest='game',
        default=os.environ.get('R2_GAME_PREFIX', ''),
        required=not bool(os.environ.get('R2_GAME_PREFIX')),
        help='Game slug / R2 namespace prefix (for example civ13, pocket-stronghold, kepler-station)',
    )
    parser.add_argument('--manifest', default=None, type=Path, help='Explicit manifest.json path override')
    parser.add_argument(
        '--credentials-file', '--creds-file',
        dest='credentials_file',
        default=None,
        type=Path,
        help='Path to private JSON or .env credentials file outside --dist-dir (or set R2_CREDENTIALS_FILE)',
    )
    parser.add_argument('--bucket', default=None, help='Cloudflare R2 bucket name (or set R2_BUCKET)')
    parser.add_argument('--account-id', default=None, help='Cloudflare account ID (or set R2_ACCOUNT_ID)')
    parser.add_argument('--endpoint-url', default=None, help='Optional S3 endpoint URL override')
    parser.add_argument('--region', default=None, help='S3 SigV4 region (default: auto)')
    parser.add_argument(
        '--expect-base-url',
        default=None,
        help='Optional guard verifying manifest.json base_url matches expected public CDN URL',
    )
    parser.add_argument(
        '--keep-generations',
        type=int,
        default=DEFAULT_KEEP_GENERATIONS,
        help=f'Recent manifest generations to retain during pruning (default: {DEFAULT_KEEP_GENERATIONS})',
    )
    parser.add_argument(
        '--max-bucket-gib', '--max-gib',
        dest='max_bucket_gib',
        type=float,
        default=DEFAULT_MAX_BUCKET_GIB,
        help=f'Shared R2 bucket ceiling in GiB (< {MAX_FREE_TIER_GIB} GiB free tier; default: {DEFAULT_MAX_BUCKET_GIB})',
    )
    parser.add_argument(
        '--max-bucket-bytes',
        type=int,
        default=None,
        help='Exact integer override for shared R2 bucket byte ceiling',
    )
    parser.add_argument(
        '--timeout', '--timeout-seconds',
        dest='timeout',
        type=int,
        default=120,
        help='HTTP request timeout in seconds (default: 120)',
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument('--dry-run', action='store_true', help='Plan upload/prune against R2 without writing')
    mode_group.add_argument('--check', action='store_true', help='Verify R2 matches local manifest and budget')
    parser.add_argument('--json', action='store_true', help='Print machine-readable JSON output')
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    try:
        max_bytes = resolve_max_bucket_bytes(args.max_bucket_gib, args.max_bucket_bytes)
        creds = resolve_credentials(
            dist_dir=args.dist_dir,
            credentials_file=args.credentials_file,
            account_id=args.account_id,
            endpoint_url=args.endpoint_url,
            bucket=args.bucket,
            region=args.region,
        )
        client = R2S3Client(creds=creds, timeout=args.timeout)
        summary = publish_to_r2(
            dist_dir=args.dist_dir,
            game=args.game,
            client=client,
            manifest_path=args.manifest,
            expect_base_url=args.expect_base_url,
            keep_generations=args.keep_generations,
            max_bucket_bytes=max_bytes,
            dry_run=args.dry_run,
            check_only=args.check,
        )
    except R2PublishError as exc:
        if args.json:
            print(json.dumps({'ok': False, 'error': str(exc)}))
        else:
            print(f'ERROR: {exc}', file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(summary, indent=2))
    elif summary['mode'] == 'check':
        print(
            f"check: {summary['game']} -> s3://{summary['bucket']}/{summary['manifest_key']} "
            f"({summary['assets_verified']} asset(s) verified, {summary['bucket_bytes']} / {summary['max_bucket_bytes']} bytes)"
        )
    else:
        print(
            f"{summary['mode']}: {summary['game']} -> s3://{summary['bucket']}/{summary['manifest_key']} "
            f"(uploaded={len(summary['uploaded'])}, skipped={len(summary['skipped'])}, "
            f"pruned={len(summary['pruned'])}, bucket={summary['bucket_bytes_after']}/{summary['max_bucket_bytes']} bytes)"
        )
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
