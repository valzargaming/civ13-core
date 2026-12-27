#!/usr/bin/env python3
"""Unit tests for tools/assets/build_packs.py."""
import contextlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_packs as bp  # noqa: E402


class BuildPacksTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / 'game'
        self.out = Path(self.tmp.name) / 'dist'
        (self.root / 'icons' / 'ui').mkdir(parents=True)
        (self.root / 'icons' / 'turf').mkdir(parents=True)
        (self.root / 'sound' / 'ambience').mkdir(parents=True)
        (self.root / 'UI' / 'tgui').mkdir(parents=True)
        (self.root / 'UI' / 'css').mkdir(parents=True)

        (self.root / 'icons' / 'ui' / 'hud.dmi').write_bytes(b'\x89PNG\r\n\x1a\nhud-bytes')
        (self.root / 'icons' / 'turf' / 'snow.dmi').write_bytes(b'\x89PNG\r\n\x1a\nsnow-bytes')
        (self.root / 'sound' / 'ambience' / 'wind.ogg').write_bytes(b'OggS-wind-audio')
        (self.root / 'sound' / 'ambience' / 'chime.wav').write_bytes(b'RIFF' + b'A' * 256)
        (self.root / 'UI' / 'tgui' / 'app.js').write_text('console.log("hi");\n', encoding='utf-8')
        (self.root / 'UI' / 'tgui' / 'app.css').write_text('body { color: #fff; }\n', encoding='utf-8')
        (self.root / 'UI' / 'css' / 'base.css').write_text('html { margin: 0; }\n', encoding='utf-8')

        self.config = {
            'schema': 1,
            'base_url': 'https://cdn.example.invalid/game/',
            'starter_pack': 'base',
            'pack_subdir': 'packs',
            'ui_subdir': 'ui',
            'packs': {
                'base': {
                    'include': ['icons/ui/**/*.dmi', 'sound/ambience/chime.wav'],
                    'priority': 100,
                    'keep_time': -1,
                },
                'region_north': {
                    'include': ['icons/turf/snow.dmi', 'sound/ambience/*.ogg'],
                    'priority': 60,
                    'keep_time': 600,
                    'selectors': {
                        'regions': ['north'],
                        'zones': ['tundra'],
                        'tech_levels': ['iron', 'bronze'],
                    },
                },
            },
            'ui_groups': {
                'tgui': {
                    'files': {
                        'app.js': 'UI/tgui/app.js',
                        'app.css': 'UI/tgui/app.css',
                    },
                },
                'common_css': {
                    'include_dirs': ['UI/css'],
                },
            },
        }
        self.cfg_path = self.root / 'assets.json'
        self.write_config()

    def tearDown(self):
        self.tmp.cleanup()

    def write_config(self, data=None):
        self.cfg_path.write_text(json.dumps(data if data is not None else self.config), encoding='utf-8')

    def test_deterministic_build_compression_and_manifest_schema(self):
        res1 = bp.run_build(self.cfg_path, self.root, self.out)
        self.assertTrue(res1['ok'])
        manifest_path = self.out / 'manifest.json'
        manifest1 = json.loads(manifest_path.read_text(encoding='utf-8'))

        self.assertEqual(manifest1['schema'], 1)
        self.assertEqual(manifest1['base_url'], 'https://cdn.example.invalid/game')
        self.assertEqual(manifest1['starter_pack'], 'base')

        base_pack = manifest1['packs']['base']
        self.assertTrue(base_pack['file'].startswith('packs/base_'))
        self.assertTrue(base_pack['file'].endswith('.zip'))
        self.assertEqual(base_pack['sha8'], base_pack['sha256'][:8])
        self.assertEqual(base_pack['entries'], ['icons/ui/hud.dmi', 'sound/ambience/chime.wav'])
        self.assertEqual(base_pack['keep_time'], -1)
        self.assertEqual(base_pack['priority'], 100)

        # Verify compression strategy: .dmi stored, .wav deflated, fixed timestamp.
        zip_path = self.out / base_pack['file']
        with zipfile.ZipFile(zip_path, 'r') as zf:
            infos = {info.filename: info for info in zf.infolist()}
            self.assertEqual(infos['icons/ui/hud.dmi'].compress_type, zipfile.ZIP_STORED)
            self.assertEqual(infos['sound/ambience/chime.wav'].compress_type, zipfile.ZIP_DEFLATED)
            self.assertEqual(infos['icons/ui/hud.dmi'].date_time, bp.FIXED_ZIP_TIME)

        # Verify selectors sorted deterministically and UI groups hashed.
        north = manifest1['packs']['region_north']
        self.assertEqual(north['selectors']['tech_levels'], ['bronze', 'iron'])
        tgui = manifest1['ui_groups']['tgui']
        self.assertEqual(len(tgui['version']), 12)
        self.assertTrue(tgui['files']['app.js'].startswith('ui/tgui/app.'))
        self.assertTrue((self.out / tgui['files']['app.js']).exists())
        self.assertIn('base.css', manifest1['ui_groups']['common_css']['files'])

        # Touch mtime and rebuild in a second directory: bytes must be identical.
        os.utime(self.root / 'icons' / 'ui' / 'hud.dmi', (1700000000, 1700000000))
        out2 = Path(self.tmp.name) / 'dist2'
        bp.run_build(self.cfg_path, self.root, out2)
        self.assertEqual((self.out / 'manifest.json').read_bytes(), (out2 / 'manifest.json').read_bytes())
        self.assertEqual((self.out / base_pack['file']).read_bytes(), (out2 / base_pack['file']).read_bytes())

    def test_hash_rotation_clean_and_check_drift(self):
        bp.run_build(self.cfg_path, self.root, self.out)
        # --check succeeds immediately after build.
        chk = bp.run_build(self.cfg_path, self.root, self.out, check=True)
        self.assertEqual(chk['mode'], 'check')

        old_manifest = json.loads((self.out / 'manifest.json').read_text(encoding='utf-8'))
        old_zip = old_manifest['packs']['base']['file']
        old_js = old_manifest['ui_groups']['tgui']['files']['app.js']

        # Mutate source files -> --check must fail with drift before rebuild.
        (self.root / 'icons' / 'ui' / 'hud.dmi').write_bytes(b'\x89PNG\r\n\x1a\nhud-bytes-v2')
        (self.root / 'UI' / 'tgui' / 'app.js').write_text('console.log("v2");\n', encoding='utf-8')
        with self.assertRaisesRegex(bp.PackBuildError, 'manifest drift'):
            bp.run_build(self.cfg_path, self.root, self.out, check=True)

        # Rebuild with --clean rotates hashes and removes stale outputs.
        res = bp.run_build(self.cfg_path, self.root, self.out, clean=True)
        new_manifest = json.loads((self.out / 'manifest.json').read_text(encoding='utf-8'))
        self.assertNotEqual(new_manifest['packs']['base']['file'], old_zip)
        self.assertNotEqual(new_manifest['ui_groups']['tgui']['files']['app.js'], old_js)
        self.assertFalse((self.out / old_zip).exists())
        self.assertFalse((self.out / old_js).exists())
        self.assertIn(old_zip, res['removed'])
        self.assertIn(old_js, res['removed'])

        # Corrupting a zip on disk must fail --check even when manifest matches.
        corrupt_target = self.out / new_manifest['packs']['base']['file']
        corrupt_target.write_bytes(b'corrupted')
        with self.assertRaisesRegex(bp.PackBuildError, 'content mismatch'):
            bp.run_build(self.cfg_path, self.root, self.out, check=True)

    def test_budget_and_validation_errors(self):
        # Exceeding max_bytes fails.
        tight = json.loads(json.dumps(self.config))
        tight['packs']['base']['max_bytes'] = 10
        self.write_config(tight)
        with self.assertRaisesRegex(bp.PackBuildError, 'exceeds max_bytes'):
            bp.run_build(self.cfg_path, self.root, self.out)

        # Path traversal in pack include fails.
        escape = json.loads(json.dumps(self.config))
        escape['packs']['base']['include'] = ['../outside.dmi']
        self.write_config(escape)
        with self.assertRaisesRegex(bp.PackBuildError, 'inside --root'):
            bp.run_build(self.cfg_path, self.root, self.out)

        # Bad base_url fails.
        bad_url = json.loads(json.dumps(self.config))
        bad_url['base_url'] = 'ftp://evil.example/assets'
        self.write_config(bad_url)
        with self.assertRaisesRegex(bp.PackBuildError, 'http\\(s\\)://'):
            bp.run_build(self.cfg_path, self.root, self.out)

        # Unknown starter_pack fails.
        bad_starter = json.loads(json.dumps(self.config))
        bad_starter['starter_pack'] = 'nonexistent'
        self.write_config(bad_starter)
        with self.assertRaisesRegex(bp.PackBuildError, 'starter_pack'):
            bp.run_build(self.cfg_path, self.root, self.out)

        # Empty pack fails unless allow_empty is True.
        empty_pack = json.loads(json.dumps(self.config))
        empty_pack['packs']['base']['include'] = ['icons/ui/*.missing']
        self.write_config(empty_pack)
        with self.assertRaisesRegex(bp.PackBuildError, 'matched 0 files'):
            bp.run_build(self.cfg_path, self.root, self.out)

        # Duplicate flattened UI filename fails cleanly.
        (self.root / 'UI' / 'css' / 'sub').mkdir()
        (self.root / 'UI' / 'css' / 'sub' / 'base.css').write_text('body{}\n', encoding='utf-8')
        self.write_config(self.config)
        with self.assertRaisesRegex(bp.PackBuildError, 'duplicate logical filename'):
            bp.run_build(self.cfg_path, self.root, self.out)

        # preserve_paths disambiguates duplicate basenames cleanly.
        preserved = json.loads(json.dumps(self.config))
        preserved['ui_groups']['common_css']['preserve_paths'] = True
        self.write_config(preserved)
        bp.run_build(self.cfg_path, self.root, self.out)
        m = json.loads((self.out / 'manifest.json').read_text(encoding='utf-8'))
        self.assertIn('UI/css/base.css', m['ui_groups']['common_css']['files'])
        self.assertIn('UI/css/sub/base.css', m['ui_groups']['common_css']['files'])

    def test_cli_json_and_base_url_override(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = bp.main([
                '--config', str(self.cfg_path),
                '--root', str(self.root),
                '--out-dir', str(self.out),
                '--base-url', 'https://mirror.example.invalid/v2/',
                '--json',
            ])
        self.assertEqual(rc, 0)
        summary = json.loads(buf.getvalue())
        self.assertTrue(summary['ok'])
        self.assertEqual(summary['packs'], 2)
        self.assertEqual(summary['ui_groups'], 2)
        m = json.loads((self.out / 'manifest.json').read_text(encoding='utf-8'))
        self.assertEqual(m['base_url'], 'https://mirror.example.invalid/v2')

    def test_excludes_optional_fields_and_compress_modes(self):
        (self.root / 'icons' / 'ui' / 'ignored.bak').write_bytes(b'ignore-me')
        cfg = {
            'schema': 1,
            'packs': {
                'minimal': {
                    'include': ['icons/ui/**/*', 'sound/ambience/chime.wav'],
                    'exclude': ['**/*.bak'],
                    'compress': 'deflate',
                },
            },
        }
        self.write_config(cfg)
        bp.run_build(self.cfg_path, self.root, self.out)
        m = json.loads((self.out / 'manifest.json').read_text(encoding='utf-8'))
        self.assertIsNone(m['base_url'])
        self.assertIsNone(m['starter_pack'])
        minimal = m['packs']['minimal']
        self.assertEqual(minimal['entries'], ['icons/ui/hud.dmi', 'sound/ambience/chime.wav'])
        with zipfile.ZipFile(self.out / minimal['file'], 'r') as zf:
            for info in zf.infolist():
                self.assertEqual(info.compress_type, zipfile.ZIP_DEFLATED)


if __name__ == '__main__':
    unittest.main()
