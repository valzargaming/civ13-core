#!/usr/bin/env python3
"""Offline tests for build_storeys.py: the converter is replaced by a recorded fake."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_storeys as bs  # noqa: E402

COMMIT = '0123456789abcdef0123456789abcdef01234567'


class FakeDevtools:
    def __init__(self, plan=None, lint=None):
        self.plan = plan or {'edits': 3, 'resize': {'maxZ': 1}, 'unresolvedCount': 0, 'leftBehindCount': 0}
        self.lint = lint or {'problems': [], 'parserDiagnostics': []}
        self.calls = []

    def __call__(self, command, cwd=None):
        args = command[2:]
        self.calls.append(args)
        if args[0] == 'storeys':
            return json.dumps({'data': self.plan})
        if args[0] == 'lint':
            return json.dumps({'data': self.lint})
        return json.dumps({'data': {}})


class BuildStoreysTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / 'maps').mkdir()
        (self.root / 'maps' / 'station.dmm').write_text('"a" = (/turf,/area)\n', encoding='utf-8')
        (self.root / 'maps' / 'fort.dmm').write_text('"a" = (/turf,/area)\n', encoding='utf-8')
        cli = self.root / '.cache' / f'byond-devtools-{COMMIT}' / 'src'
        cli.mkdir(parents=True)
        (cli / 'cli.js').write_text('', encoding='utf-8')
        self.config = {'devtools': COMMIT, 'dme': 'game.dme', 'maps': [
            {'map': 'maps/station.dmm', 'out': 'maps/station.storeys.dmm', 'surface': 1, 'profile_file': 'maps/station.profile.json'},
            {'map': 'maps/fort.dmm', 'out': 'maps/fort.storeys.dmm', 'surface': 6, 'profile': 'ps13', 'below': [4, 5]},
        ]}

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, config=None):
        (self.root / 'storeys.json').write_text(json.dumps(config or self.config), encoding='utf-8')

    def test_builds_every_map_with_its_profile(self):
        self.write()
        fake = FakeDevtools(plan={'edits': 2, 'resize': {'maxZ': 1, 'offsetZ': -5}, 'unresolvedCount': 0})
        built = bs.build(self.root, 'storeys.json', '/byond/bin', run=fake, log=lambda _: None)
        self.assertEqual(built, ['maps/station.storeys.dmm', 'maps/fort.storeys.dmm'])
        self.assertEqual([c[0] for c in fake.calls], ['storeys', 'edit', 'resize', 'lint'] * 2)
        self.assertIn('--profile-file', fake.calls[0])
        self.assertIn('maps/station.profile.json', fake.calls[0])
        self.assertEqual(fake.calls[4][fake.calls[4].index('--below') + 1], '4,5')
        self.assertEqual(fake.calls[2][fake.calls[2].index('--offset-z') + 1], '-5')
        self.assertTrue((self.root / 'maps' / 'fort.storeys.dmm').exists())
        self.assertTrue((self.root / 'maps' / 'station.dmm').exists())

    def test_no_edit_step_when_nothing_folds_and_only_builds_one(self):
        self.write()
        fake = FakeDevtools(plan={'edits': 0, 'resize': {'maxZ': 1}, 'unresolvedCount': 0})
        bs.build(self.root, 'storeys.json', '/byond/bin', only='maps/fort.storeys.dmm', run=fake, log=lambda _: None)
        self.assertEqual([c[0] for c in fake.calls], ['storeys', 'resize', 'lint'])
        self.assertNotIn('--offset-z', fake.calls[1])

    def test_unreadable_types_and_lint_problems_fail_and_leave_no_output(self):
        self.write()
        for fake, message in ((FakeDevtools(plan={'edits': 1, 'resize': {'maxZ': 1}, 'unresolvedCount': 1, 'unresolved': ['/obj/x']}), '/obj/x'),
                              (FakeDevtools(lint={'problems': ['unknown type /obj/y'], 'parserDiagnostics': []}), '/obj/y')):
            with self.assertRaisesRegex(bs.BuildError, message):
                bs.build(self.root, 'storeys.json', '/byond/bin', run=fake, log=lambda _: None)
            self.assertFalse((self.root / 'maps' / 'station.storeys.dmm').exists())

    def test_refuses_bad_declarations(self):
        cases = [
            ({'devtools': 'main'}, 'full byond-devtools commit'),
            ({'dme': 'game'}, '.dme'),
            ({'maps': []}, 'at least one map'),
        ]
        for change, message in cases:
            self.write({**self.config, **change})
            with self.assertRaisesRegex(bs.BuildError, message):
                bs.load_config(self.root, 'storeys.json')
        bad_maps = [
            ({'profile': 'civ13'}, 'not both or neither'),
            ({'out': 'maps/station.dmm'}, 'must differ'),
            ({'out': 'maps/sub/../station.dmm'}, 'must differ'),
            ({'out': 'maps/fort.dmm'}, 'must differ'),
            ({'out': 'maps/fort.storeys.dmm'}, 'written twice'),
            ({'out': 'maps/sub/../fort.storeys.dmm'}, 'written twice'),
            ({'map': '../outside.dmm'}, 'inside the game root'),
            ({'out': '../outside.dmm'}, 'inside the game root'),
            ({'map': str(self.root / 'maps' / 'station.dmm')}, 'relative path'),
            ({'surface': 0}, 'level number'),
            ({'surface': True}, 'level number'),
            ({'levels': ['2']}, 'level numbers'),
            ({'levels': [False]}, 'level numbers'),
            ({'below': [True]}, 'level numbers'),
            ({'colour': 'red'}, 'unknown keys'),
        ]
        for change, message in bad_maps:
            first = {**self.config['maps'][0], **change}
            self.write({**self.config, 'maps': [first, self.config['maps'][1]]})
            with self.assertRaisesRegex(bs.BuildError, message):
                bs.load_config(self.root, 'storeys.json')
        self.write({**self.config, 'maps': [{**self.config['maps'][1], 'profile': 'tg'}]})
        with self.assertRaisesRegex(bs.BuildError, 'one of civ13, ps13'):
            bs.load_config(self.root, 'storeys.json')


if __name__ == '__main__':
    unittest.main()
