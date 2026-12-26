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


STOREY_PROBE_DM = """// Dedicated opt-in smoke probe for core/modules/storeys/storey_index.dm
/world
	maxx = 4
	maxy = 4
	maxz = 2
	turf = /turf

/obj/smoke_storey_obj
/obj/smoke_storey_box
/mob/smoke_storey_mob

var/global/smoke_storey_failed = FALSE

/proc/storey_probe_check(condition, message)
	if (!condition && !smoke_storey_failed)
		smoke_storey_failed = TRUE
		text2file("FAIL: [message]\\n", "smoke_storey_result.txt")

/world/Error(exception/e, datum/e_src)
	storey_probe_check(FALSE, "runtime [e] on [e.file]:[e.line]")

/world/New()
	..()
	spawn(0)
		storey_probe_run()
		if (!smoke_storey_failed)
			text2file("PASS\\n", "smoke_storey_result.txt")
		del(world)

/proc/storey_probe_run()
#ifndef CORE_HAS_STOREY_INDEX
	storey_probe_check(FALSE, "CORE_HAS_STOREY_INDEX must be defined when CORE_OPTIN_STOREY_INDEX is set")
	return
#endif
	var/turf/T1 = locate(1, 1, 1)
	var/turf/T2 = locate(2, 1, 1)
	var/turf/T_far = locate(4, 4, 2)
	var/obj/smoke_storey_obj/A = new(T1)
	storey_probe_check(A.storey == 0 && !A.storey_opaque && isnull(storey_pieces_on(T1, 0)), "storey_index initializes clean defaults")
	storey_probe_check(storey_index_add(A, T1) && !storey_index_add(A, T1), "storey_index_add indexes once per turf/storey")
	var/list/on0 = storey_pieces_on(T1, 0)
	storey_probe_check(on0 && (A in on0), "storey_pieces_on returns indexed pieces")
	storey_probe_check(storey_index_remove(A, T1, 0) && !storey_index_remove(A, T1, 0) && isnull(T1.storey_pieces), "storey_index_remove prunes empty storey lists")
	A.storey = 1
	storey_probe_check(storey_index_add(A, T1) && (A in storey_pieces_on(T1, 1)) && storey_index_of(A) == 1, "storey_index_of reflects movable storey")
	var/obj/smoke_storey_box/B = new(T1)
	B.storey = 2
	A.loc = B
	storey_probe_check(storey_index_of(A) == 2, "storey_index_of walks outermost holder")
	A.loc = T1
	storey_set_opacity(A, TRUE)
	storey_probe_check(A.storey_opaque && !A.opacity, "storey_set_opacity keeps native opacity FALSE off storey 0")
	A.storey = 0
	storey_set_opacity(A, TRUE)
	storey_probe_check(!A.storey_opaque && A.opacity, "storey_set_opacity applies native opacity on storey 0")
	var/mob/smoke_storey_mob/creator = new(T1)
	creator.storey = 1
	var/obj/smoke_storey_obj/child = new(T2)
	storey_probe_check(storey_index_made_by(child, creator) == 1 && child.storey == 1, "storey_index_made_by inherits creator storey within 1 tile")
	var/obj/smoke_storey_obj/far_child = new(T_far)
	storey_probe_check(storey_index_made_by(far_child, creator) == 0 && far_child.storey == 0, "storey_index_made_by ignores distant turfs")
	storey_probe_check(storey_index_remove(A, T1, 1) && isnull(T1.storey_pieces), "storey_index_remove clears remaining storey 1 entry")
	// Holder depth fast-path (deferred Floyd tracking until depth > 4) and max-depth cap (32).
	var/obj/smoke_storey_box/chain_root = new(T1)
	chain_root.storey = 3
	var/atom/movable/chain_tip = chain_root
	for (var/d in 1 to 32)
		var/obj/smoke_storey_box/link = new(chain_tip)
		chain_tip = link
		if (d == 1 || d == 2 || d == 4 || d == 5 || d == 6 || d == 10 || d == 32)
			storey_probe_check(storey_index_of(chain_tip) == 3, "storey_index_of handles holder depth [d]")
	var/obj/smoke_storey_box/too_deep = new(chain_tip)
	storey_probe_check(storey_index_of(too_deep) == 0, "storey_index_of returns 0 past max holder depth 32")
"""


def compiled_clean(text, code):
    return code == 0 and re.search(r'\b0 errors?, 0 warnings?', text) is not None


def run_compile(work, compiler, dme_name, label):
    build = subprocess.run([str(compiler), '-max_errors', '0', dme_name], cwd=work,
                           capture_output=True, text=True, timeout=300)
    print(build.stdout + build.stderr, flush=True)
    if not compiled_clean(build.stdout + build.stderr, build.returncode):
        raise SystemExit(f'{label} build failed')


def run_build_and_boot(work, compiler, daemon, dme_name, dmb_name, result_name, log_name, label):
    run_compile(work, compiler, dme_name, label)
    command = [str(daemon), dmb_name, '-trusted', '-log', log_name]
    if os.name == 'nt':
        command += ['-invisible', '-close']
    subprocess.run(command, cwd=work, capture_output=True, text=True, timeout=120)
    result_path = work / result_name
    result = result_path.read_text(encoding='utf-8') if result_path.exists() else 'FAIL: no result'
    print(f'{label}: {result.strip()}', flush=True)
    if not result.startswith('PASS'):
        runtime_log = work / log_name
        if runtime_log.exists():
            print(runtime_log.read_text(encoding='utf-8', errors='replace'), flush=True)
        raise SystemExit(f'{label} failed')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--byond-bin', required=True, type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix='core-smoke-') as tmp:
        work = Path(tmp)
        core_dme = (root / 'core.dme').read_text(encoding='utf-8')
        (work / 'smoke.dme').write_text(core_dme + '\n#include "tests\\smoke\\smoke.dm"\n', encoding='utf-8')
        (work / 'smoke_storey_probe.dm').write_text(STOREY_PROBE_DM, encoding='utf-8')
        (work / 'smoke_storey.dme').write_text(
            '#define CORE_OPTIN_STOREY_INDEX 1\n' + core_dme + '\n#include "smoke_storey_probe.dm"\n',
            encoding='utf-8',
        )
        for name in ('core_timers.dme', 'core_base.dme'):
            shutil.copy2(root / name, work)
        shutil.copytree(root / 'core', work / 'core')
        shutil.copytree(root / 'tests', work / 'tests')

        compiler = args.byond_bin / ('dm.exe' if os.name == 'nt' else 'DreamMaker')
        daemon = args.byond_bin / ('dd.exe' if os.name == 'nt' else 'DreamDaemon')
        run_compile(work, compiler, 'core_base.dme', 'core_base.dme')
        run_compile(work, compiler, 'core_timers.dme', 'core_timers.dme')
        run_build_and_boot(work, compiler, daemon, 'smoke.dme', 'smoke.dmb', 'smoke_result.txt', 'runtime.log', 'Smoke test')
        run_build_and_boot(
            work, compiler, daemon, 'smoke_storey.dme', 'smoke_storey.dmb',
            'smoke_storey_result.txt', 'runtime_storey.log', 'Storey index opt-in smoke test',
        )


if __name__ == '__main__':
    main()
