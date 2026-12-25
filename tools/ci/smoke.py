"""Build core.dme with the boot smoke test and run it in DreamDaemon.

python3 tools/ci/smoke.py --byond-bin <BYOND bin>
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def compiled_clean(text, code):
    return code == 0 and re.search(r'\b0 errors?, 0 warnings?', text) is not None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--byond-bin', required=True, type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix='core-smoke-') as tmp:
        work = Path(tmp)
        shutil.copy2(root / 'core.dme', work / 'smoke.dme')
        for name in ('core_timers.dme', 'core_base.dme'):
            shutil.copy2(root / name, work)
        shutil.copytree(root / 'core', work / 'core')
        shutil.copytree(root / 'tests', work / 'tests')
        with open(work / 'smoke.dme', 'a', encoding='utf-8') as dme:
            dme.write('#include "tests\\smoke\\smoke.dm"\n')

        compiler = args.byond_bin / ('dm.exe' if os.name == 'nt' else 'DreamMaker')
        daemon = args.byond_bin / ('dd.exe' if os.name == 'nt' else 'DreamDaemon')
        build = subprocess.run([str(compiler), '-max_errors', '0', 'smoke.dme'], cwd=work,
                               capture_output=True, text=True, timeout=300)
        print(build.stdout + build.stderr, flush=True)
        if not compiled_clean(build.stdout + build.stderr, build.returncode):
            raise SystemExit('Smoke build failed')
        command = [str(daemon), 'smoke.dmb', '-trusted', '-log', 'runtime.log']
        if os.name == 'nt':
            command += ['-invisible', '-close']
        subprocess.run(command, cwd=work, capture_output=True, text=True, timeout=120)
        result = (work / 'smoke_result.txt').read_text(encoding='utf-8') if (work / 'smoke_result.txt').exists() else 'FAIL: no result'
        print(result, flush=True)
        if not result.startswith('PASS'):
            runtime_log = work / 'runtime.log'
            if runtime_log.exists():
                print(runtime_log.read_text(encoding='utf-8', errors='replace'), flush=True)
            raise SystemExit('Smoke test failed')


if __name__ == '__main__':
    main()
