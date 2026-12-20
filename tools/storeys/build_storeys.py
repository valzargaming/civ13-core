#!/usr/bin/env python3
"""Build a game's storey maps from its z-level maps.

Mappers draw buildings, decks and caves as z-levels; the game runs them as storeys of one
level. This folds each authored map into a runtime storey map with byond-devtools' `storeys`
converter, the same way on every machine: CI, a developer's PC and the host's update step.

The game declares its maps in a JSON file (default `storeys.json` at its root):

    {
      "devtools": "<byond-devtools commit>",
      "dme": "civ13.dme",
      "maps": [
        {"map": "maps/station.dmm", "out": "maps/station.storeys.dmm", "surface": 1,
         "profile_file": "maps/station.storeys-profile.json"},
        {"map": "maps/fort.dmm", "out": "maps/fort.storeys.dmm", "surface": 6, "profile": "ps13"}
      ]
    }

Each map takes "profile" (a built-in: civ13, ps13) or "profile_file" (the game's own, see
byond-devtools `storeys --profile-file`), and optionally "levels" and "below". The output is
written fresh (keep it gitignored); the authored map is never touched. The build fails when the
converter cannot read a type, or when the storey map names a type or var the code lacks.

byond-devtools (github.com/Civ13/byond-devtools) is fetched at the pinned commit into
`.cache/byond-devtools-<commit>` under the game root; it is not vendored. Needs git and Node.

    python3 core/tools/storeys/build_storeys.py --byond-bin <BYOND bin> [--root .] [--config storeys.json] [--only OUT]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

DEVTOOLS_REPO = 'https://github.com/Civ13/byond-devtools.git'
BUILT_IN_PROFILES = ('civ13', 'ps13')


class BuildError(Exception):
    pass


def load_config(root, config_path):
    """Reads and checks the game's storey map declarations."""
    path = root / config_path
    try:
        config = json.loads(path.read_text(encoding='utf-8-sig'))
    except (OSError, ValueError) as error:
        raise BuildError(f'{config_path}: {error}') from error
    commit = config.get('devtools')
    if not isinstance(commit, str) or len(commit) != 40 or any(c not in '0123456789abcdef' for c in commit):
        raise BuildError(f'{config_path}: "devtools" must pin a full byond-devtools commit id')
    if not isinstance(config.get('dme'), str) or not config['dme'].endswith('.dme'):
        raise BuildError(f'{config_path}: "dme" must name the game\'s .dme')
    maps = config.get('maps')
    if not isinstance(maps, list) or not maps:
        raise BuildError(f'{config_path}: "maps" must list at least one map')
    outs = set()
    for i, entry in enumerate(maps):
        where = f'{config_path}: maps[{i}]'
        if not isinstance(entry, dict):
            raise BuildError(f'{where} must be an object')
        unknown = set(entry) - {'map', 'out', 'surface', 'profile', 'profile_file', 'levels', 'below'}
        if unknown:
            raise BuildError(f'{where}: unknown keys {sorted(unknown)}')
        for key in ('map', 'out'):
            if not isinstance(entry.get(key), str) or not entry[key].endswith('.dmm'):
                raise BuildError(f'{where}: "{key}" must name a .dmm file')
        if entry['map'] == entry['out']:
            raise BuildError(f'{where}: "out" must differ from the authored map')
        if entry['out'] in outs:
            raise BuildError(f'{where}: "out" {entry["out"]} is written twice')
        outs.add(entry['out'])
        if not isinstance(entry.get('surface'), int) or entry['surface'] < 1:
            raise BuildError(f'{where}: "surface" must be a level number')
        if ('profile' in entry) == ('profile_file' in entry):
            raise BuildError(f'{where}: give "profile" or "profile_file", not both or neither')
        if 'profile' in entry and entry['profile'] not in BUILT_IN_PROFILES:
            raise BuildError(f'{where}: "profile" must be one of {", ".join(BUILT_IN_PROFILES)}')
        for key in ('levels', 'below'):
            if key in entry and (not isinstance(entry[key], list) or not all(isinstance(z, int) and z >= 1 for z in entry[key])):
                raise BuildError(f'{where}: "{key}" must list level numbers')
    return config


def storeys_args(entry, dme, byond_bin, patch):
    """The devtools `storeys` arguments for one map, run on its fresh copy."""
    args = ['storeys', '--root', '.', '--map', entry['out'], '--dme', dme, '--byond', str(byond_bin),
            '--surface', str(entry['surface'])]
    if 'profile_file' in entry:
        args += ['--profile-file', entry['profile_file']]
    else:
        args += ['--profile', entry['profile']]
    for key in ('levels', 'below'):
        if key in entry:
            args += [f'--{key}', ','.join(str(z) for z in entry[key])]
    return args + ['--out', str(patch)]


def fetch_devtools(root, commit, run):
    """The pinned byond-devtools checkout, fetched once into the game's .cache."""
    target = root / '.cache' / f'byond-devtools-{commit}'
    if (target / 'src' / 'cli.js').exists():
        return target
    staging = target.with_name(target.name + '.tmp')
    shutil.rmtree(staging, ignore_errors=True)
    staging.mkdir(parents=True)
    run(['git', 'init', '-q'], cwd=staging)
    run(['git', 'fetch', '-q', '--depth', '1', DEVTOOLS_REPO, commit], cwd=staging)
    run(['git', '-c', 'advice.detachedHead=false', 'checkout', '-q', 'FETCH_HEAD'], cwd=staging)
    staging.rename(target)
    return target


def default_run(command, cwd=None):
    result = subprocess.run(command, cwd=cwd, capture_output=True, text=True)
    if result.returncode != 0:
        raise BuildError(f'{" ".join(map(str, command[:3]))} failed: {(result.stderr or result.stdout)[-2000:]}')
    return result.stdout


def build(root, config_path, byond_bin, only=None, run=default_run, log=print):
    """Builds every declared storey map (or only the one whose output is `only`)."""
    config = load_config(root, config_path)
    maps = [m for m in config['maps'] if only is None or m['out'] == only]
    if not maps:
        raise BuildError(f'No storey map writes {only}')
    devtools = fetch_devtools(root, config['devtools'], run)
    cli = [os.environ.get('NODE', 'node'), str(devtools / 'src' / 'cli.js')]

    def call(args):
        return json.loads(run(cli + args, cwd=root))['data']

    built = []
    with tempfile.TemporaryDirectory(prefix='storeys-') as tmp:
        for entry in maps:
            out = root / entry['out']
            try:
                out.unlink(missing_ok=True)
                shutil.copyfile(root / entry['map'], out)
                patch = Path(tmp) / (Path(entry['out']).name + '.json')
                plan = call(storeys_args(entry, config['dme'], byond_bin, patch))
                if plan.get('unresolvedCount'):
                    raise BuildError(f'{entry["map"]}: types the converter could not read: {", ".join(plan["unresolved"])}')
                common = ['--root', '.', '--map', entry['out']]
                if plan.get('edits'):
                    call(['edit', *common, '--patch', str(patch), '--apply'])
                resize = ['--max-z', str(plan['resize']['maxZ'])]
                if plan['resize'].get('offsetZ'):
                    resize += ['--offset-z', str(plan['resize']['offsetZ'])]
                call(['resize', *common, *resize, '--apply'])
                lint = call(['lint', *common, '--dme', config['dme'], '--byond', str(byond_bin)])
                problems = lint.get('problems', []) + lint.get('parserDiagnostics', [])
                if problems:
                    raise BuildError(f'{entry["out"]}: {json.dumps(problems[:20])}')
            except Exception:
                out.unlink(missing_ok=True)
                raise
            log(f'{entry["out"]}: surface {entry["surface"]}, {plan.get("edits", 0)} tiles with storey pieces, '
                f'{plan.get("leftBehindCount", 0)} things left behind')
            built.append(entry['out'])
    return built


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--byond-bin', required=True, type=Path)
    parser.add_argument('--root', default='.', type=Path)
    parser.add_argument('--config', default='storeys.json')
    parser.add_argument('--only', help='build only the map whose output is this path')
    args = parser.parse_args()
    try:
        build(args.root.resolve(), args.config, args.byond_bin, args.only)
    except BuildError as error:
        sys.exit(f'Storey maps: {error}')


if __name__ == '__main__':
    main()
