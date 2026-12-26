#!/usr/bin/env python3
"""Unit tests for tools/ci/local_ci_attest.py."""
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import urllib.error

sys.path.insert(0, str(Path(__file__).resolve().parent))
import local_ci_attest as lca  # noqa: E402

HEAD = 'a' * 40
TREE = 'b' * 40
OTHER = 'c' * 40
REPO = 'valzargaming/example-game'
VAL = 7202504
STRANGER = 999


def make_receipt(**changes):
    value = dict(
        schema=1,
        kind='local-ci',
        status='passed',
        head=HEAD,
        tree=TREE,
        byond='516.1694',
        platform='Windows 11',
        attester='valzargaming',
        offline=dict(
            status='passed',
            counts=dict(passed=1, partial=0, skipped=1, failed=0),
            suites=[
                dict(id='pages', status='passed', os='windows'),
                dict(id='tgui', status='skipped', os='windows'),
            ],
        ),
    )
    value.update(changes)
    return value


def published(value, *, repo=REPO, creator=VAL, commenter=None, commit=HEAD,
              digest=None, state='success', comment_id=42, body_override=None):
    text = lca.canonical(value)
    status = dict(
        context=lca.CONTEXT,
        state=state,
        creator=dict(id=creator),
        description='local-ci v1 sha256=' + (digest or lca.sha256_text(text)),
        target_url=f'https://github.com/{repo}/commit/{HEAD}#commitcomment-{comment_id}',
    )
    comment = dict(
        id=comment_id,
        user=dict(id=creator if commenter is None else commenter),
        commit_id=commit,
        body=body_override if body_override is not None else f'{lca.MARKER}\nLocal CI pass\n\n```json\n{text}\n```\n',
    )
    return [status], {comment_id: comment}


class CanonicalAndHashTests(unittest.TestCase):
    def test_canonical_sorts_keys_deterministically(self):
        a = {'z': 1, 'a': {'d': 4, 'b': 2}}
        b = {'a': {'b': 2, 'd': 4}, 'z': 1}
        self.assertEqual(lca.canonical(a), lca.canonical(b))
        self.assertEqual(lca.sha256_text(lca.canonical(a)), lca.sha256_text(lca.canonical(b)))

    def test_sha256_text_hashes_utf8(self):
        digest = lca.sha256_text('caf\u00e9')
        self.assertEqual(len(digest), 64)
        self.assertEqual(digest, '850f7dc43910ff890f8879c0ed26fe697c93a067ad93a7d50f466a7028a9bf4e')


class RepositoryAndAttestersTests(unittest.TestCase):
    def remote(self, url, default=''):
        done = subprocess.CompletedProcess([], 0, stdout=url + '\n', stderr='')
        with mock.patch.dict(os.environ, {'GITHUB_REPOSITORY': ''}), \
                mock.patch.object(lca.subprocess, 'run', return_value=done):
            return lca.resolve_repository(default=default)

    def test_resolve_repository_env_remotes_and_fallback(self):
        with mock.patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}):
            self.assertEqual(lca.resolve_repository(), 'owner/repo')
        with mock.patch.dict(os.environ, {'GITHUB_REPOSITORY': 'bad repo name'}):
            self.assertEqual(lca.resolve_repository(default='fallback/repo'), 'fallback/repo')

        self.assertEqual(self.remote('https://github.com/someone/game.git'), 'someone/game')
        self.assertEqual(self.remote('git@github.com:org/game.git'), 'org/game')
        self.assertEqual(self.remote('/srv/mirror/game', default='org/default'), 'org/default')
        self.assertEqual(self.remote(''), '')

    def test_load_attesters_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'attesters.json'
            path.write_text(json.dumps({
                'schema': 1,
                'attesters': [{'login': 'valzargaming', 'id': VAL}],
            }), encoding='utf-8')
            self.assertEqual(lca.load_attesters(path), {VAL})

            for bad in (
                {'schema': 2, 'attesters': []},
                {'schema': 1, 'attesters': 'nope'},
                {'schema': 1, 'attesters': [{'login': 'x', 'id': True}]},
                {'schema': 1, 'attesters': [{'login': 'x', 'id': 0}]},
                {'schema': 1, 'attesters': [{'login': 123, 'id': 1}]},
                {'schema': 1, 'attesters': ['not-a-dict']},
            ):
                path.write_text(json.dumps(bad), encoding='utf-8')
                with self.assertRaises(ValueError):
                    lca.load_attesters(path)


class VerifiedReceiptAndVerdictTests(unittest.TestCase):
    def test_valid_receipt_and_crlf_comment_body(self):
        receipt = make_receipt()
        text = lca.canonical(receipt)
        crlf_body = f'{lca.MARKER}\r\nLocal CI pass\r\n\r\n```json\r\n{text.replace(chr(10), chr(13) + chr(10))}\r\n```\r\n'
        statuses, comments = published(receipt, body_override=crlf_body)
        got, reasons = lca.verified_receipt(
            head=HEAD,
            statuses=statuses,
            get_comment=comments.get,
            attesters={VAL},
            repo=REPO,
        )
        self.assertEqual(reasons, [])
        self.assertEqual(got, receipt)

    def test_rejects_tampered_untrusted_and_mismatched_receipts(self):
        receipt = make_receipt()
        statuses, comments = published(receipt)
        good_text = lca.canonical(receipt)

        # Tampered receipt body (digest mismatch)
        tampered = dict(comments[42], body=comments[42]['body'].replace('"passed"', '"hacked"'))
        got, reasons = lca.verified_receipt(
            head=HEAD, statuses=statuses, get_comment={42: tampered}.get, attesters={VAL}, repo=REPO,
        )
        self.assertIsNone(got)
        self.assertIn('digest', reasons[0])

        # Untrusted attester (and bool True masquerading as int 1)
        for bad_id in (STRANGER, True):
            s_bad, c_bad = published(receipt, creator=bad_id)
            got, _ = lca.verified_receipt(
                head=HEAD, statuses=s_bad, get_comment=c_bad.get, attesters={VAL, 1}, repo=REPO,
            )
            self.assertIsNone(got)

        # Newest status failure overrides older success
        failed_status = dict(statuses[0], state='failure')
        got, _ = lca.verified_receipt(
            head=HEAD, statuses=[failed_status, statuses[0]], get_comment=comments.get, attesters={VAL}, repo=REPO,
        )
        self.assertIsNone(got)

        # Wrong commenter, wrong commit, wrong repo URL, missing marker, bad JSON
        cases = [
            published(receipt, commenter=STRANGER),
            published(receipt, commit=OTHER),
            published(receipt, repo='attacker/fork'),
            published(receipt, body_override=f'```json\n{good_text}\n```\n'),
            published(receipt, digest=lca.sha256_text('{bad'), body_override=f'{lca.MARKER}\n```json\n{{bad\n```\n'),
        ]
        for s_case, c_case in cases:
            got, _ = lca.verified_receipt(
                head=HEAD, statuses=s_case, get_comment=c_case.get, attesters={VAL}, repo=REPO,
            )
            self.assertIsNone(got)

        # Missing comment
        got, _ = lca.verified_receipt(
            head=HEAD, statuses=statuses, get_comment=lambda _n: None, attesters={VAL}, repo=REPO,
        )
        self.assertIsNone(got)

    def test_suite_verdict_wrong_tree_partial_and_os_matching(self):
        statuses, comments = published(make_receipt())
        win = lca.suite_verdict(
            suite='pages', head=HEAD, tree=TREE, statuses=statuses,
            get_comment=comments.get, attesters={VAL}, os_name='windows', repo=REPO,
        )
        self.assertTrue(win['skip'])
        self.assertTrue(win['skip_windows'])
        self.assertFalse(win['skip_linux'])

        any_os = lca.suite_verdict(
            suite='pages', head=HEAD, tree=TREE, statuses=statuses,
            get_comment=comments.get, attesters={VAL}, os_name='any', repo=REPO,
        )
        self.assertTrue(any_os['skip'])

        wrong_os = lca.suite_verdict(
            suite='pages', head=HEAD, tree=TREE, statuses=statuses,
            get_comment=comments.get, attesters={VAL}, os_name='linux', repo=REPO,
        )
        self.assertFalse(wrong_os['skip'])

        wrong_tree = lca.suite_verdict(
            suite='pages', head=HEAD, tree=OTHER, statuses=statuses,
            get_comment=comments.get, attesters={VAL}, os_name='any', repo=REPO,
        )
        self.assertFalse(wrong_tree['skip'])
        self.assertIn('Receipt tree mismatch', wrong_tree['reasons'])

        # Partial suite or hosted_required must never skip
        for receipt in (
            make_receipt(status='hosted_required'),
            make_receipt(offline={'status': 'passed', 'suites': [{'id': 'pages', 'status': 'passed', 'os': 'windows', 'partial': 'missing'}]}),
            make_receipt(offline={'status': 'passed', 'suites': [{'id': 'tgui', 'status': 'skipped', 'os': 'windows'}]}),
        ):
            s_bad, c_bad = published(receipt)
            v = lca.suite_verdict(
                suite='pages', head=HEAD, tree=TREE, statuses=s_bad,
                get_comment=c_bad.get, attesters={VAL}, os_name='any', repo=REPO,
            )
            self.assertFalse(v['skip'])


class OfflineReportAndReadinessTests(unittest.TestCase):
    def offline_report(self, *, head=HEAD, tree=TREE, status='passed', kind='offline-ci', **extra):
        payload = dict(
            schema=1,
            kind=kind,
            status=status,
            head=head,
            tree=tree,
            platform='Windows 11',
            counts={'passed': 1, 'partial': 0, 'skipped': 0, 'failed': 0},
            suites=[{'id': 'pages', 'status': 'passed', 'os': 'windows'}],
        )
        payload.update(extra)
        return f'{lca.REPORT_MARKER}\nSummary text.\n\n```json\n{json.dumps(payload, indent=2)}\n```\n'

    def test_parse_and_validate_pr_reports(self):
        md = self.offline_report(head=OTHER) + '\n' + self.offline_report()
        reports = lca.parse_offline_reports(md)
        self.assertEqual(len(reports), 2)
        ok_old, reason_old = lca.validate_pr_report(reports[0], head=HEAD, tree=TREE)
        self.assertFalse(ok_old)
        self.assertIn('another commit or tree', reason_old)

        ok_new, info = lca.validate_pr_report(reports[1], head=HEAD, tree=TREE)
        self.assertTrue(ok_new)
        self.assertEqual(info['source_kind'], 'offline-ci')

    def test_format_local_summary_round_trips_for_both_modes(self):
        plain = lca.format_local_summary(make_receipt(status='hosted_required'))
        parsed = lca.parse_offline_reports(plain)
        self.assertEqual(len(parsed), 1)
        ok, info = lca.validate_pr_report(parsed[0], head=HEAD, tree=TREE)
        self.assertTrue(ok)
        self.assertEqual(info['not_run'], ['tgui'])
        # With require_baseline=True, a summary lacking baseline is rejected
        ok_strict, _ = lca.validate_pr_report(parsed[0], head=HEAD, tree=TREE, require_baseline=True)
        self.assertFalse(ok_strict)

        full = lca.format_local_summary(make_receipt(
            status='hosted_required',
            baseline={'status': 'passed', 'suites_run': 4, 'failed': []},
            compile={'status': 'passed', 'result': '0 errors, 0 warnings'},
        ))
        parsed_full = lca.parse_offline_reports(full)
        ok_full, _ = lca.validate_pr_report(
            parsed_full[0], head=HEAD, tree=TREE, require_baseline=True, require_compile=True,
        )
        self.assertTrue(ok_full)

    def test_readiness_prefers_trusted_attestation_and_falls_back_to_pr_reports(self):
        for status_value in ('passed', 'hosted_required'):
            statuses, comments = published(make_receipt(status=status_value))
            verdict = lca.readiness(
                head=HEAD, tree=TREE, statuses=statuses,
                get_comment=comments.get, attesters={VAL}, repo=REPO,
            )
            self.assertTrue(verdict['covered'])
            self.assertEqual(verdict['source'], 'trusted-attestation')
            self.assertEqual(verdict['not_run'], ['tgui'])

        verdict_body = lca.readiness(
            head=HEAD, tree=TREE, statuses=[], get_comment=lambda _n: None,
            attesters={VAL}, pr_body=self.offline_report(), pr_comments=[], repo=REPO,
        )
        self.assertTrue(verdict_body['covered'])
        self.assertEqual(verdict_body['source'], 'pr-body')

        bad_report = self.offline_report(
            kind='local-ci',
            baseline={'status': 'failed'},
            compile={'status': 'passed'},
            offline={'status': 'passed', 'suites': []},
        )
        verdict_bad = lca.readiness(
            head=HEAD, tree=TREE, statuses=[], get_comment=lambda _n: None,
            attesters={VAL}, pr_body=bad_report, repo=REPO,
        )
        self.assertFalse(verdict_bad['covered'])


class PublishAndFailOpenGateTests(unittest.TestCase):
    def test_publish_receipt_signs_and_retries_422(self):
        calls = []
        sleeps = []

        def fake_api(method, path, body=None, auth=None):
            calls.append((method, path, body, auth))
            if method == 'GET' and path == '/user':
                return {'login': 'valzargaming'}
            if method == 'POST' and path.endswith('/comments'):
                if sum(1 for c in calls if c[1].endswith('/comments')) == 1:
                    raise urllib.error.HTTPError(path, 422, 'Unprocessable', {}, None)
                return {'html_url': f'https://github.com/{REPO}/commit/{HEAD}#commitcomment-99'}
            if method == 'POST' and '/statuses/' in path:
                return {'state': 'success'}
            raise AssertionError(f'Unexpected API call: {method} {path}')

        receipt = make_receipt()
        receipt.pop('attester', None)
        res = lca.publish_receipt(
            receipt,
            repo=REPO,
            wait_seconds=4,
            auth='tok',
            api_fn=fake_api,
            sleep_fn=sleeps.append,
        )
        self.assertEqual(sleeps, [2])
        self.assertEqual(res['receipt']['attester'], 'valzargaming')
        status_call = calls[-1][2]
        self.assertEqual(status_call['context'], lca.CONTEXT)
        self.assertEqual(status_call['description'], f'local-ci v1 sha256={res["sha256"]}')

        # Verify published payload passes verified_receipt
        statuses = [dict(
            context=lca.CONTEXT,
            state='success',
            creator={'id': VAL},
            description=status_call['description'],
            target_url=status_call['target_url'],
        )]
        comments = {99: {'id': 99, 'user': {'id': VAL}, 'commit_id': HEAD, 'body': calls[1][2]['body']}}
        got, reasons = lca.verified_receipt(
            head=HEAD, statuses=statuses, get_comment=comments.get, attesters={VAL}, repo=REPO,
        )
        self.assertEqual(reasons, [])
        self.assertEqual(got['attester'], 'valzargaming')

    def test_verify_suite_fails_open_on_api_or_receipt_doubt(self):
        with tempfile.TemporaryDirectory() as tmp:
            attesters_file = Path(tmp) / 'attesters.json'
            attesters_file.write_text(json.dumps({
                'schema': 1,
                'attesters': [{'login': 'valzargaming', 'id': VAL}],
            }), encoding='utf-8')
            out_file = Path(tmp) / 'github_output.txt'

            # 1. API error -> exit 0, skip=false
            def api_boom(*_a, **_k):
                raise urllib.error.URLError('network down')

            buf = io.StringIO()
            with mock.patch('sys.stdout', buf):
                code = lca.run_verify_suite(
                    suite='pages',
                    head=HEAD,
                    checkout=tmp,
                    attesters=attesters_file,
                    os_name='windows',
                    output=out_file,
                    repo=REPO,
                    auth='tok',
                    git_tree_fn=lambda _h, _c: TREE,
                    api_fn=api_boom,
                    summary_path='',
                )
            self.assertEqual(code, 0)
            written = out_file.read_text(encoding='utf-8')
            self.assertIn('skip=false\n', written)
            self.assertIn('skip_all=false\n', written)
            self.assertIn('os_matrix=["ubuntu-latest","windows-latest"]\n', written)

            # 2. Invalid head -> exit 0, skip=false
            out_file.unlink()
            with mock.patch('sys.stdout', io.StringIO()):
                code = lca.run_verify_suite(
                    suite='pages',
                    head='not-a-sha',
                    checkout=tmp,
                    attesters=attesters_file,
                    output=out_file,
                    repo=REPO,
                    summary_path='',
                )
            self.assertEqual(code, 0)
            self.assertIn('skip=false\n', out_file.read_text(encoding='utf-8'))

            # 3. Valid attested pass -> exit 0, skip=true
            out_file.unlink()
            statuses, comments = published(make_receipt())

            def api_ok(_m, path, **_k):
                if '/statuses' in path:
                    return statuses
                if '/comments/' in path:
                    return comments[42]
                return None

            with mock.patch('sys.stdout', io.StringIO()):
                code = lca.run_verify_suite(
                    suite='pages',
                    head=HEAD,
                    checkout=tmp,
                    attesters=attesters_file,
                    os_name='windows',
                    output=out_file,
                    repo=REPO,
                    auth='tok',
                    git_tree_fn=lambda _h, _c: TREE,
                    api_fn=api_ok,
                    summary_path='',
                )
            self.assertEqual(code, 0)
            written_ok = out_file.read_text(encoding='utf-8')
            self.assertIn('skip=true\n', written_ok)
            self.assertIn('skip_windows=true\n', written_ok)
            self.assertIn('skip_linux=false\n', written_ok)
            self.assertIn('os_matrix=["ubuntu-latest"]\n', written_ok)

    def test_ready_gate_require_and_fail_open_modes(self):
        with tempfile.TemporaryDirectory() as tmp:
            attesters_file = Path(tmp) / 'attesters.json'
            attesters_file.write_text(json.dumps({
                'schema': 1,
                'attesters': [{'login': 'valzargaming', 'id': VAL}],
            }), encoding='utf-8')

            with mock.patch('sys.stdout', io.StringIO()):
                code_warn = lca.run_ready_gate(
                    head=HEAD, checkout=tmp, attesters=attesters_file, pr=10, require=False,
                    repo=REPO, auth='tok', git_tree_fn=lambda _h, _c: (_ for _ in ()).throw(RuntimeError('boom')),
                    summary_path='',
                )
                code_req = lca.run_ready_gate(
                    head=HEAD, checkout=tmp, attesters=attesters_file, pr=10, require=True,
                    repo=REPO, auth='tok', git_tree_fn=lambda _h, _c: (_ for _ in ()).throw(RuntimeError('boom')),
                    summary_path='',
                )
            self.assertEqual(code_warn, 0)
            self.assertEqual(code_req, 1)

    def test_isolated_python_import_compatible(self):
        mod_dir = str(Path(__file__).resolve().parent)
        cmd = [
            sys.executable,
            '-I',
            '-B',
            '-c',
            (
                'import sys; '
                f'sys.path.insert(0, {mod_dir!r}); '
                'import local_ci_attest as m; '
                'assert m.sha256_text(m.canonical({"b": 1, "a": 2}))'
            ),
        ]
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 0, done.stderr)


if __name__ == '__main__':
    unittest.main()
