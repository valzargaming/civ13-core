#!/usr/bin/env python3
"""Build deterministic, content-hashed BYOND preload_rsc .zip packs, UI webroot assets, and manifest.json.

Reads a game-neutral pack config JSON, resolves globs/files strictly inside --root, writes:
- Deterministic content-hashed `<pack>_<sha8>.zip` archives for client.preload_rsc
- Content-hashed UI webroot files (`<stem>.<sha12><ext>`) for CDN/webroot delivery
- Atomic `manifest.json` (schema 1) consumed by `core/modules/assets/asset_manifest.dm`

Usage:
    py -3 tools/assets/build_packs.py --config assets.json --root . --out-dir dist/assets
    py -3 tools/assets/build_packs.py --config assets.json --root . --out-dir dist/assets --check
    py -3 tools/assets/build_packs.py --config assets.json --root . --out-dir dist/assets --clean --json
"""
import argparse
import fnmatch
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import sys
import tempfile
import zipfile

MANIFEST_SCHEMA = 1
FIXED_ZIP_TIME = (2020, 1, 1, 0, 0, 0)
FIXED_ZIP_EXT_ATTR = 0o644 << 16

ID_RE = re.compile(r'^[A-Za-z0-9_-]{1,64}$')
SEG_RE = re.compile(r'^[A-Za-z0-9._-]+$')
BASE_URL_RE = re.compile(r'^https?://[^/?#\\"\'<>\s:][^?#\\"\'<>\s]*$', re.IGNORECASE)

# Already-compressed formats gain little from deflate and decode faster as ZIP_STORED.
STORED_EXTENSIONS = frozenset({
    '.br', '.dmi', '.gif', '.gz', '.jpeg', '.jpg', '.mp3', '.ogg', '.opus',
    '.png', '.webp', '.woff', '.woff2', '.xz', '.zip', '.zst',
})

CONFIG_KEYS = frozenset({
    'schema', 'base_url', 'starter_pack', 'pack_subdir', 'ui_subdir',
    'max_pack_bytes', 'packs', 'ui_groups',
})
PACK_KEYS = frozenset({
    'include', 'exclude', 'priority', 'keep_time', 'max_bytes', 'selectors',
    'compress', 'allow_empty',
})
UI_GROUP_KEYS = frozenset({
    'files', 'include', 'include_dirs', 'exclude', 'preserve_paths', 'allow_empty',
})


class PackBuildError(Exception):
    """Raised when pack configuration, source paths, budgets, or --check validation fail."""


def validate_id(value, label):
    if not isinstance(value, str) or not ID_RE.match(value):
        raise PackBuildError(f'{label} must match ^[A-Za-z0-9_-]{{1,64}}$: {value!r}')
    return value


def validate_rel_posix(path_str, label):
    if not isinstance(path_str, str) or not path_str or len(path_str) > 256:
        raise PackBuildError(f'{label} must be a non-empty relative path (<= 256 chars): {path_str!r}')
    if '\\' in path_str or path_str.startswith('/') or path_str.endswith('/'):
        raise PackBuildError(f'{label} must be a clean forward-slash relative path: {path_str!r}')
    parts = path_str.split('/')
    for seg in parts:
        if not seg or seg in ('.', '..') or not SEG_RE.match(seg):
            raise PackBuildError(f'{label} contains unsafe segment {seg!r}: {path_str!r}')
    return path_str


def validate_subdir(value, label):
    if value is None or value == '':
        return ''
    return validate_rel_posix(value, label)


def normalize_base_url(url, label='base_url'):
    if url is None or url == '':
        return None
    if not isinstance(url, str) or len(url) > 512 or not BASE_URL_RE.match(url):
        raise PackBuildError(f'{label} must be a valid http(s):// URL without query/fragment: {url!r}')
    if any(ord(ch) <= 32 or ord(ch) >= 127 for ch in url):
        raise PackBuildError(f'{label} contains control or non-ASCII characters: {url!r}')
    norm = url.rstrip('/')
    if norm.lower() in ('http:', 'https:'):
        raise PackBuildError(f'{label} is missing a host: {url!r}')
    return norm


def resolve_inside_root(root_resolved, rel_path, label):
    if not isinstance(rel_path, str) or not rel_path:
        raise PackBuildError(f'{label} must be a non-empty relative path: {rel_path!r}')
    if os.path.isabs(rel_path) or rel_path.startswith(('~', '/', '\\')) or ':' in rel_path.split('/')[0]:
        raise PackBuildError(f'{label} must be relative to --root: {rel_path!r}')
    norm_rel = rel_path.replace('\\', '/')
    for part in norm_rel.split('/'):
        if part == '..':
            raise PackBuildError(f'{label} must stay inside --root (no ".."): {rel_path!r}')
    candidate = (root_resolved / norm_rel).resolve()
    try:
        posix_rel = candidate.relative_to(root_resolved).as_posix()
    except ValueError as exc:
        raise PackBuildError(f'{label} resolves outside --root: {rel_path!r}') from exc
    return candidate, posix_rel


def _has_glob(pattern):
    return any(ch in pattern for ch in ('*', '?', '['))


def _matches_any(rel_posix, patterns):
    for pat in patterns:
        if fnmatch.fnmatch(rel_posix, pat):
            return True
        # Match "**/foo" against top-level "foo" too.
        if pat.startswith('**/') and fnmatch.fnmatch(rel_posix, pat[3:]):
            return True
    return False


def expand_patterns(root_resolved, includes, excludes, label):
    if not isinstance(includes, list) or not all(isinstance(p, str) and p for p in includes):
        raise PackBuildError(f'{label} include must be a list of non-empty path/glob strings')
    if excludes is None:
        excludes = []
    if not isinstance(excludes, list) or not all(isinstance(p, str) and p for p in excludes):
        raise PackBuildError(f'{label} exclude must be a list of non-empty glob strings')
    clean_excludes = [p.replace('\\', '/').lstrip('./') for p in excludes]

    matched = {}
    for raw_pat in includes:
        pat = raw_pat.replace('\\', '/')
        if os.path.isabs(raw_pat) or pat.startswith('/') or '..' in pat.split('/') or ':' in pat.split('/')[0]:
            raise PackBuildError(f'{label} pattern must be relative inside --root: {raw_pat!r}')
        if not _has_glob(pat):
            target, rel_posix = resolve_inside_root(root_resolved, pat, f'{label} include')
            if not target.exists() or not target.is_file():
                raise PackBuildError(f'{label} missing file: {raw_pat}')
            validate_rel_posix(rel_posix, f'{label} entry')
            if not _matches_any(rel_posix, clean_excludes):
                matched[rel_posix] = target
        else:
            for candidate in sorted(root_resolved.glob(pat)):
                if not candidate.is_file():
                    continue
                resolved = candidate.resolve()
                try:
                    rel_posix = resolved.relative_to(root_resolved).as_posix()
                except ValueError as exc:
                    raise PackBuildError(f'{label} symlink escapes --root: {candidate}') from exc
                validate_rel_posix(rel_posix, f'{label} entry')
                if not _matches_any(rel_posix, clean_excludes):
                    matched[rel_posix] = resolved
    return sorted(matched.items(), key=lambda item: item[0])


def validate_int(value, label, minimum=None, allow_none=False):
    if value is None and allow_none:
        return None
    if isinstance(value, bool) or not isinstance(value, int):
        raise PackBuildError(f'{label} must be an integer: {value!r}')
    if minimum is not None and value < minimum:
        raise PackBuildError(f'{label} must be >= {minimum}: {value}')
    return value


def validate_selectors(raw, label):
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise PackBuildError(f'{label} selectors must be a JSON object')
    out = {}
    for axis in sorted(raw.keys()):
        validate_id(axis, f'{label} selector key')
        vals = raw[axis]
        if not isinstance(vals, list) or not all(isinstance(v, str) and v for v in vals):
            raise PackBuildError(f'{label} selector {axis!r} must be a list of non-empty strings')
        dedup = sorted(set(vals))
        if dedup:
            out[axis] = dedup
    return out


def load_config(config_path):
    try:
        raw = json.loads(Path(config_path).read_text(encoding='utf-8'))
    except Exception as exc:
        raise PackBuildError(f'failed to read config {config_path}: {exc}') from exc
    if not isinstance(raw, dict):
        raise PackBuildError('config root must be a JSON object')
    unknown = sorted(set(raw.keys()) - CONFIG_KEYS)
    if unknown:
        raise PackBuildError(f'config has unknown keys: {", ".join(unknown)}')
    schema = raw.get('schema', MANIFEST_SCHEMA)
    if schema != MANIFEST_SCHEMA:
        raise PackBuildError(f'unsupported config schema: {schema!r} (expected {MANIFEST_SCHEMA})')

    base_url = normalize_base_url(raw.get('base_url'), 'config base_url')
    pack_subdir = validate_subdir(raw.get('pack_subdir', ''), 'pack_subdir')
    ui_subdir = validate_subdir(raw.get('ui_subdir', 'ui'), 'ui_subdir')
    max_pack_bytes = validate_int(raw.get('max_pack_bytes'), 'max_pack_bytes', minimum=1, allow_none=True)

    raw_packs = raw.get('packs', {})
    if not isinstance(raw_packs, dict):
        raise PackBuildError('config packs must be a JSON object')
    packs = {}
    for pid in sorted(raw_packs.keys()):
        validate_id(pid, 'pack id')
        spec = raw_packs[pid]
        if not isinstance(spec, dict):
            raise PackBuildError(f'pack {pid!r} must be a JSON object')
        bad_keys = sorted(set(spec.keys()) - PACK_KEYS)
        if bad_keys:
            raise PackBuildError(f'pack {pid!r} has unknown keys: {", ".join(bad_keys)}')
        compress = spec.get('compress', 'auto')
        if compress not in ('auto', 'deflate', 'stored'):
            raise PackBuildError(f'pack {pid!r} compress must be auto, deflate, or stored')
        allow_empty = spec.get('allow_empty', False)
        if not isinstance(allow_empty, bool):
            raise PackBuildError(f'pack {pid!r} allow_empty must be a boolean')
        packs[pid] = {
            'include': spec.get('include', []),
            'exclude': spec.get('exclude', []),
            'priority': validate_int(spec.get('priority', 50), f'pack {pid!r} priority'),
            'keep_time': validate_int(spec.get('keep_time', 300), f'pack {pid!r} keep_time', minimum=-1),
            'max_bytes': validate_int(spec.get('max_bytes', max_pack_bytes), f'pack {pid!r} max_bytes', minimum=1, allow_none=True),
            'selectors': validate_selectors(spec.get('selectors'), f'pack {pid!r}'),
            'compress': compress,
            'allow_empty': allow_empty,
        }

    starter_pack = raw.get('starter_pack')
    if starter_pack is not None:
        validate_id(starter_pack, 'starter_pack')
        if starter_pack not in packs:
            raise PackBuildError(f'starter_pack {starter_pack!r} is not defined in packs')

    raw_ui = raw.get('ui_groups', {})
    if not isinstance(raw_ui, dict):
        raise PackBuildError('config ui_groups must be a JSON object')
    ui_groups = {}
    for gid in sorted(raw_ui.keys()):
        validate_id(gid, 'ui_group id')
        spec = raw_ui[gid]
        if not isinstance(spec, dict):
            raise PackBuildError(f'ui_group {gid!r} must be a JSON object')
        bad_keys = sorted(set(spec.keys()) - UI_GROUP_KEYS)
        if bad_keys:
            raise PackBuildError(f'ui_group {gid!r} has unknown keys: {", ".join(bad_keys)}')
        preserve_paths = spec.get('preserve_paths', False)
        if not isinstance(preserve_paths, bool):
            raise PackBuildError(f'ui_group {gid!r} preserve_paths must be a boolean')
        allow_empty = spec.get('allow_empty', False)
        if not isinstance(allow_empty, bool):
            raise PackBuildError(f'ui_group {gid!r} allow_empty must be a boolean')
        ui_groups[gid] = {
            'files': spec.get('files', {}),
            'include': spec.get('include', []),
            'include_dirs': spec.get('include_dirs', []),
            'exclude': spec.get('exclude', []),
            'preserve_paths': preserve_paths,
            'allow_empty': allow_empty,
        }

    return {
        'schema': MANIFEST_SCHEMA,
        'base_url': base_url,
        'starter_pack': starter_pack,
        'pack_subdir': pack_subdir,
        'ui_subdir': ui_subdir,
        'packs': packs,
        'ui_groups': ui_groups,
    }


def _compress_type_for(rel_posix, mode):
    if mode == 'stored':
        return zipfile.ZIP_STORED
    if mode == 'deflate':
        return zipfile.ZIP_DEFLATED
    ext = PurePosixPath(rel_posix).suffix.lower()
    return zipfile.ZIP_STORED if ext in STORED_EXTENSIONS else zipfile.ZIP_DEFLATED


def build_deterministic_zip(entries, compress_mode='auto'):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, mode='w') as zf:
        for rel_posix, src_path in entries:
            data = src_path.read_bytes()
            ctype = _compress_type_for(rel_posix, compress_mode)
            info = zipfile.ZipInfo(filename=rel_posix, date_time=FIXED_ZIP_TIME)
            info.compress_type = ctype
            info.external_attr = FIXED_ZIP_EXT_ATTR
            info.create_system = 3  # Unix permissions for consistent cross-OS bytes
            if ctype == zipfile.ZIP_DEFLATED:
                zf.writestr(info, data, compress_type=ctype, compresslevel=6)
            else:
                zf.writestr(info, data, compress_type=ctype)
    return buf.getvalue()


def versioned_rel_path(logical_name, digest):
    p = PurePosixPath(logical_name)
    name = p.name
    dot = name.rfind('.')
    if dot > 0:
        hashed_name = f'{name[:dot]}.{digest}{name[dot:]}'
    else:
        hashed_name = f'{name}.{digest}'
    return hashed_name if str(p.parent) == '.' else f'{p.parent.as_posix()}/{hashed_name}'


def resolve_ui_group_sources(root_resolved, gid, spec):
    sources = {}  # logical_name -> Path
    raw_files = spec['files']
    if not isinstance(raw_files, dict):
        raise PackBuildError(f'ui_group {gid!r} files must be a JSON object')
    for logical, src_rel in sorted(raw_files.items()):
        validate_rel_posix(logical, f'ui_group {gid!r} logical file')
        target, _ = resolve_inside_root(root_resolved, src_rel, f'ui_group {gid!r} file {logical!r}')
        if not target.exists() or not target.is_file():
            raise PackBuildError(f'ui_group {gid!r} missing file: {src_rel}')
        sources[logical] = target

    includes = list(spec['include'])
    raw_dirs = spec['include_dirs']
    if not isinstance(raw_dirs, list) or not all(isinstance(d, str) and d for d in raw_dirs):
        raise PackBuildError(f'ui_group {gid!r} include_dirs must be a list of relative directory strings')
    for raw_dir in raw_dirs:
        dir_path, rel_dir = resolve_inside_root(root_resolved, raw_dir, f'ui_group {gid!r} include_dir')
        if not dir_path.exists() or not dir_path.is_dir():
            raise PackBuildError(f'ui_group {gid!r} missing directory: {raw_dir}')
        includes.append(f'{rel_dir}/**/*')

    if includes:
        expanded = expand_patterns(root_resolved, includes, spec['exclude'], f'ui_group {gid!r}')
        for rel_posix, target in expanded:
            logical = rel_posix if spec['preserve_paths'] else PurePosixPath(rel_posix).name
            validate_rel_posix(logical, f'ui_group {gid!r} logical file')
            if logical in sources and sources[logical] != target:
                raise PackBuildError(
                    f'ui_group {gid!r} duplicate logical filename {logical!r} '
                    f'(enable preserve_paths or disambiguate in files)'
                )
            sources[logical] = target

    if not sources and not spec['allow_empty']:
        raise PackBuildError(f'ui_group {gid!r} matched 0 files')
    return sorted(sources.items(), key=lambda item: item[0])


def atomic_write_bytes(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.name}.', suffix='.tmp', dir=str(path.parent))
    try:
        with os.fdopen(fd, 'wb') as handle:
            handle.write(data)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def plan_build(config, root, base_url_override=None):
    root_resolved = Path(root).resolve()
    if not root_resolved.is_dir():
        raise PackBuildError(f'--root is not a directory: {root}')

    effective_base_url = config['base_url']
    if base_url_override is not None:
        effective_base_url = normalize_base_url(base_url_override, '--base-url')

    outputs = {}  # out_rel_posix -> bytes
    manifest_packs = {}
    pack_subdir = config['pack_subdir']

    for pid, spec in config['packs'].items():
        entries = expand_patterns(root_resolved, spec['include'], spec['exclude'], f'pack {pid!r}')
        if not entries and not spec['allow_empty']:
            raise PackBuildError(f'pack {pid!r} matched 0 files')
        zip_bytes = build_deterministic_zip(entries, compress_mode=spec['compress'])
        if spec['max_bytes'] is not None and len(zip_bytes) > spec['max_bytes']:
            raise PackBuildError(
                f'pack {pid!r} exceeds max_bytes ({len(zip_bytes)} > {spec["max_bytes"]})'
            )
        digest = hashlib.sha256(zip_bytes).hexdigest()
        sha8 = digest[:8]
        zip_name = f'{pid}_{sha8}.zip'
        out_rel = f'{pack_subdir}/{zip_name}' if pack_subdir else zip_name
        validate_rel_posix(out_rel, f'pack {pid!r} output')
        if out_rel in outputs:
            raise PackBuildError(f'output path collision: {out_rel}')
        outputs[out_rel] = zip_bytes
        manifest_packs[pid] = {
            'file': out_rel,
            'sha256': digest,
            'sha8': sha8,
            'size_bytes': len(zip_bytes),
            'file_count': len(entries),
            'priority': spec['priority'],
            'keep_time': spec['keep_time'],
            'selectors': spec['selectors'],
            'entries': [rel for rel, _ in entries],
        }

    manifest_ui_groups = {}
    ui_subdir = config['ui_subdir']
    for gid, spec in config['ui_groups'].items():
        items = resolve_ui_group_sources(root_resolved, gid, spec)
        group_files = {}
        version_hasher = hashlib.sha256()
        for logical, src_path in items:
            data = src_path.read_bytes()
            file_sha = hashlib.sha256(data).hexdigest()
            sha12 = file_sha[:12]
            version_hasher.update(f'{logical}={file_sha}\n'.encode('utf-8'))
            hashed_rel = versioned_rel_path(logical, sha12)
            out_rel = f'{ui_subdir}/{gid}/{hashed_rel}' if ui_subdir else f'{gid}/{hashed_rel}'
            validate_rel_posix(out_rel, f'ui_group {gid!r} output')
            if out_rel in outputs and outputs[out_rel] != data:
                raise PackBuildError(f'UI output path collision: {out_rel}')
            outputs[out_rel] = data
            group_files[logical] = out_rel
        group_version = version_hasher.hexdigest()[:12] if items else None
        manifest_ui_groups[gid] = {
            'version': group_version,
            'files': group_files,
        }

    manifest = {
        'schema': MANIFEST_SCHEMA,
        'generated_by': 'tools/assets/build_packs.py',
        'base_url': effective_base_url,
        'starter_pack': config['starter_pack'],
        'packs': manifest_packs,
        'ui_groups': manifest_ui_groups,
    }
    return manifest, outputs


def format_manifest_bytes(manifest):
    return (json.dumps(manifest, indent=2, sort_keys=False) + '\n').encode('utf-8')


def check_outputs(out_dir, manifest_path, manifest, outputs):
    out_root = Path(out_dir)
    expected_manifest = format_manifest_bytes(manifest)
    if not manifest_path.exists():
        raise PackBuildError(f'--check failed: manifest missing at {manifest_path}')
    actual_manifest = manifest_path.read_bytes()
    if actual_manifest != expected_manifest:
        raise PackBuildError(f'--check failed: manifest drift at {manifest_path}')

    for rel_posix, expected_bytes in sorted(outputs.items()):
        target = out_root / rel_posix
        if not target.exists() or not target.is_file():
            raise PackBuildError(f'--check failed: missing output file {rel_posix}')
        actual_sha = hashlib.sha256(target.read_bytes()).hexdigest()
        expected_sha = hashlib.sha256(expected_bytes).hexdigest()
        if actual_sha != expected_sha:
            raise PackBuildError(f'--check failed: content mismatch for {rel_posix}')


def write_outputs(out_dir, manifest_path, manifest, outputs, config, clean=False):
    out_root = Path(out_dir)
    out_root.mkdir(parents=True, exist_ok=True)
    written = []
    for rel_posix, data in sorted(outputs.items()):
        target = out_root / rel_posix
        if target.exists() and target.is_file() and target.read_bytes() == data:
            continue
        atomic_write_bytes(target, data)
        written.append(rel_posix)

    manifest_bytes = format_manifest_bytes(manifest)
    if not manifest_path.exists() or manifest_path.read_bytes() != manifest_bytes:
        atomic_write_bytes(manifest_path, manifest_bytes)

    removed = []
    if clean:
        expected_resolved = {(out_root / rel).resolve() for rel in outputs}
        expected_resolved.add(manifest_path.resolve())
        scan_roots = set()
        if config['packs']:
            scan_roots.add(out_root / config['pack_subdir'] if config['pack_subdir'] else out_root)
        if config['ui_groups']:
            scan_roots.add(out_root / config['ui_subdir'] if config['ui_subdir'] else out_root)
        for scan_root in sorted(scan_roots):
            if not scan_root.exists():
                continue
            for existing in sorted(scan_root.rglob('*')):
                if not existing.is_file():
                    continue
                if existing.resolve() in expected_resolved:
                    continue
                # Only prune hashed pack zips or files inside managed ui_subdir / pack_subdir.
                rel_from_out = existing.resolve().relative_to(out_root.resolve()).as_posix()
                if scan_root == out_root and not rel_from_out.endswith('.zip'):
                    continue
                existing.unlink()
                removed.append(rel_from_out)
    return written, removed


def run_build(config_path, root, out_dir, manifest_path=None, base_url=None, check=False, clean=False):
    config = load_config(config_path)
    out_root = Path(out_dir)
    mpath = Path(manifest_path) if manifest_path else (out_root / 'manifest.json')
    manifest, outputs = plan_build(config, root, base_url_override=base_url)
    if check:
        check_outputs(out_root, mpath, manifest, outputs)
        return {
            'ok': True,
            'mode': 'check',
            'manifest': str(mpath),
            'packs': len(manifest['packs']),
            'ui_groups': len(manifest['ui_groups']),
            'files': len(outputs),
        }
    written, removed = write_outputs(out_root, mpath, manifest, outputs, config, clean=clean)
    return {
        'ok': True,
        'mode': 'build',
        'manifest': str(mpath),
        'packs': len(manifest['packs']),
        'ui_groups': len(manifest['ui_groups']),
        'files': len(outputs),
        'written': written,
        'removed': removed,
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', required=True, type=Path, help='Path to asset pack config JSON')
    parser.add_argument('--root', default=Path('.'), type=Path, help='Game repository root containing source assets')
    parser.add_argument('--out-dir', required=True, type=Path, help='Output directory for .zip packs and UI webroot files')
    parser.add_argument('--manifest', default=None, type=Path, help='Output manifest.json path (default: <out-dir>/manifest.json)')
    parser.add_argument('--base-url', default=None, help='Override config base_url in emitted manifest.json')
    parser.add_argument('--check', action='store_true', help='Verify existing outputs and manifest match sources without writing')
    parser.add_argument('--clean', action='store_true', help='Remove stale pack/UI files inside managed output subdirectories')
    parser.add_argument('--json', action='store_true', help='Emit machine-readable JSON summary')
    args = parser.parse_args(argv)

    try:
        summary = run_build(
            args.config,
            args.root,
            args.out_dir,
            manifest_path=args.manifest,
            base_url=args.base_url,
            check=args.check,
            clean=args.clean,
        )
    except PackBuildError as exc:
        if args.json:
            print(json.dumps({'ok': False, 'error': str(exc)}))
        else:
            print(f'ERROR: {exc}', file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(summary, indent=2))
    else:
        print(
            f"{summary['mode']}: {summary['packs']} pack(s), {summary['ui_groups']} UI group(s), "
            f"{summary['files']} output file(s) -> {summary['manifest']}"
        )
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
