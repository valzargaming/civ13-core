"""Shared game-neutral helpers for `local-ci/attested` receipt signing,
verification, `<!-- offline-ci-report v1 -->` PR reports, and fail-open hosted gates.

Zero external dependencies beyond the Python standard library; safe under
`python3 -I -B`.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
import urllib.error
import urllib.request

API = 'https://api.github.com'
CONTEXT = 'local-ci/attested'
MARKER = '<!-- local-ci-receipt v1 -->'
REPORT_MARKER = '<!-- offline-ci-report v1 -->'
ATTESTERS = 'tools/ci/local_attesters.json'
DESCRIPTION = re.compile(r'local-ci v1 sha256=([0-9a-f]{64})')
RECEIPT_BLOCK = re.compile(r'```json\n(.*?)\n```', re.S)
SHA = re.compile(r'[0-9a-f]{40}')
_REPO_RE = re.compile(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+')
_REMOTE_RE = re.compile(r'github\.com[:/]+([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?$')


def canonical(value):
    return json.dumps(value, sort_keys=True, indent=2)


def sha256_text(text):
    return hashlib.sha256(text.encode('utf-8')).hexdigest()


def resolve_repository(root=None, default=''):
    """Return `owner/name` from GITHUB_REPOSITORY, else git `origin` remote, else `default`."""
    name = os.environ.get('GITHUB_REPOSITORY', '').strip()
    if not name:
        try:
            url = subprocess.run(
                ['git', 'remote', 'get-url', 'origin'],
                cwd=root,
                capture_output=True,
                text=True,
                timeout=10,
            ).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            url = ''
        match = _REMOTE_RE.search(url)
        name = match.group(1) if match else ''
    return name if _REPO_RE.fullmatch(name) else default


def load_attesters(path):
    """Load trusted numeric GitHub user IDs from a base-commit `local_attesters.json`."""
    data = json.loads(Path(path).read_text(encoding='utf-8'))
    if not isinstance(data, dict) or data.get('schema') != 1 or not isinstance(data.get('attesters'), list):
        raise ValueError('Invalid attester list')
    ids = set()
    for row in data['attesters']:
        if (
            not isinstance(row, dict)
            or type(row.get('id')) is not int
            or row['id'] <= 0
            or not isinstance(row.get('login'), str)
        ):
            raise ValueError('Invalid attester entry')
        ids.add(row['id'])
    return ids


def verified_receipt(*, head, statuses, get_comment, attesters, repo=None):
    """Return `(receipt, [])` for the latest trusted `local-ci/attested` status on `head`,
    else `(None, reasons)`.

    Checks status context, newest-first state, trusted attester creator ID,
    receipt SHA-256 digest in status description, commit-comment target URL
    for `(repo, head)`, comment author match, commit match, marker header,
    and JSON digest equality.
    """
    repo_name = resolve_repository() if repo is None else repo
    if not repo_name or not _REPO_RE.fullmatch(repo_name):
        return None, ['Repository name is missing or invalid']
    if not isinstance(statuses, list):
        return None, ['No local-ci/attested status']
    mine = [s for s in statuses if isinstance(s, dict) and s.get('context') == CONTEXT]
    if not mine:
        return None, ['No local-ci/attested status']
    status = mine[0]  # GitHub lists newest first; only the latest counts.
    creator = (status.get('creator') or {}).get('id') if isinstance(status.get('creator'), dict) else None
    if status.get('state') != 'success':
        return None, ['Latest local-ci/attested status is not success']
    if type(creator) is not int or creator not in attesters:
        return None, ['Status creator is not a trusted attester']
    match = DESCRIPTION.fullmatch(status.get('description') or '')
    if not match:
        return None, ['Status description has no receipt digest']
    url = status.get('target_url') or ''
    link = re.fullmatch(re.escape(f'https://github.com/{repo_name}/commit/{head}') + r'#commitcomment-(\d+)', url)
    if not link:
        return None, ['Status does not link a commit comment on this head']
    comment = get_comment(int(link.group(1)))
    comment_user = (comment.get('user') or {}).get('id') if isinstance(comment, dict) and isinstance(comment.get('user'), dict) else None
    if not isinstance(comment, dict) or comment_user != creator:
        return None, ['Receipt comment missing or written by someone else']
    if comment.get('commit_id') != head:
        return None, ['Receipt comment is on another commit']
    body = (comment.get('body') or '').replace('\r\n', '\n')
    block = RECEIPT_BLOCK.search(body)
    if not body.startswith(MARKER) or not block:
        return None, ['Receipt comment has no receipt block']
    text = block.group(1)
    if sha256_text(text) != match.group(1):
        return None, ['Receipt differs from the digest in the status']
    try:
        receipt = json.loads(text)
    except (ValueError, TypeError):
        return None, ['Receipt comment JSON is invalid']
    if not isinstance(receipt, dict):
        return None, ['Receipt comment JSON is not an object']
    return receipt, []


def parse_offline_reports(text):
    """Extract all `<!-- offline-ci-report v1 -->` JSON payloads from Markdown text."""
    normalized = (text or '').replace('\r\n', '\n')
    reports = []
    if REPORT_MARKER not in normalized:
        return reports
    for chunk in normalized.split(REPORT_MARKER)[1:]:
        match = RECEIPT_BLOCK.search(chunk)
        if not match:
            continue
        try:
            payload = json.loads(match.group(1))
        except (ValueError, TypeError):
            continue
        if isinstance(payload, dict):
            reports.append(payload)
    return reports


def validate_pr_report(report, *, head, tree, require_baseline=False, require_compile=False):
    """Validate one parsed `offline-ci-report v1` payload against exact `head` and `tree`."""
    if not isinstance(report, dict):
        return False, 'Report is not a JSON object'
    if report.get('schema') != 1:
        return False, 'Report schema is not 1'
    kind = report.get('kind')
    if kind not in ('offline-ci', 'local-ci'):
        return False, f'Unknown report kind: {kind!r}'
    if report.get('head') != head or report.get('tree') != tree:
        return False, 'Report is for another commit or tree'
    if kind == 'offline-ci':
        if report.get('status') != 'passed':
            return False, 'Offline report did not pass'
        suites = report.get('suites')
        if not isinstance(suites, list):
            return False, 'Offline report has no suites list'
        return True, dict(
            source_kind=kind,
            status=report.get('status'),
            platform=report.get('platform'),
            counts=report.get('counts'),
            not_run=sorted(r.get('id') for r in suites if isinstance(r, dict) and r.get('status') in ('skipped', 'partial')),
        )
    if report.get('status') not in ('passed', 'hosted_required'):
        return False, 'Local CI report did not pass'
    if require_baseline or 'baseline' in report:
        baseline = report.get('baseline')
        if not isinstance(baseline, dict) or baseline.get('status') != 'passed':
            return False, 'Local CI report baseline did not pass'
    if require_compile or 'compile' in report:
        compile_row = report.get('compile')
        if not isinstance(compile_row, dict) or compile_row.get('status') not in ('passed', 'skipped'):
            return False, 'Local CI report compile did not pass'
    offline = report.get('offline')
    if not isinstance(offline, dict) or offline.get('status') != 'passed':
        return False, 'Local CI report offline suites did not pass'
    suites = offline.get('suites')
    if suites is None:
        suites = []
    elif not isinstance(suites, list):
        return False, 'Local CI report has no suites list'
    return True, dict(
        source_kind=kind,
        status=report.get('status'),
        platform=report.get('platform'),
        counts=offline.get('counts'),
        not_run=sorted(r.get('id') for r in suites if isinstance(r, dict) and r.get('status') in ('skipped', 'partial')),
    )


_validate_pr_report = validate_pr_report


def format_local_summary(receipt, *, include_baseline=None, include_compile=None):
    """Render a compact Markdown summary with an `offline-ci-report v1` block."""
    offline = receipt.get('offline') or {}
    suites = offline.get('suites') or []
    compact_suites = [
        {
            k: v for k, v in (
                ('id', r.get('id')),
                ('status', r.get('status')),
                ('os', r.get('os')),
                ('partial', r.get('partial')),
                ('reason', r.get('reason')),
            ) if v is not None
        }
        for r in suites if isinstance(r, dict)
    ]
    show_baseline = ('baseline' in receipt) if include_baseline is None else include_baseline
    show_compile = ('compile' in receipt) if include_compile is None else include_compile
    payload = dict(
        schema=1,
        kind='local-ci',
        status=receipt['status'],
        head=receipt['head'],
        tree=receipt['tree'],
        byond=receipt.get('byond'),
        platform=receipt.get('platform'),
        offline=dict(
            status=offline.get('status'),
            counts=offline.get('counts') or {},
            suites=compact_suites,
        ),
    )
    if show_baseline:
        base_row = receipt.get('baseline') or {}
        payload['baseline'] = dict(
            status=base_row.get('status'),
            suites_run=base_row.get('suites_run'),
            failed=base_row.get('failed') or [],
        )
    if show_compile:
        comp_row = receipt.get('compile') or {}
        payload['compile'] = dict(
            status=comp_row.get('status'),
            result=comp_row.get('result'),
        )
    lines = [
        REPORT_MARKER,
        f'Local CI **{receipt["status"]}** for `{receipt["head"][:12]}` ({receipt.get("platform", "")}, BYOND {receipt.get("byond", "")}).',
    ]
    if show_baseline:
        lines.append(f'- Baseline: `{payload["baseline"]["status"]}` ({payload["baseline"]["suites_run"]} suites)')
    if show_compile:
        comp_result = payload['compile']['result']
        lines.append(f'- Compile: `{payload["compile"]["status"]}`' + (f' ({comp_result})' if comp_result else ''))
    lines += [
        f'- Offline suites: `{offline.get("status")}` (' + ', '.join(f'{k} {v}' for k, v in (offline.get('counts') or {}).items()) + ')',
        '',
        '| Suite | Status | OS | Notes |',
        '| --- | --- | --- | --- |',
    ]
    for r in compact_suites:
        note = r.get('reason') or r.get('partial') or ''
        lines.append(f'| `{r["id"]}` | {r["status"]} | {r.get("os", "")} | {note} |')
    lines += ['', '```json', canonical(payload), '```', '']
    return '\n'.join(lines)


def readiness(*, head, tree, statuses, get_comment, attesters, pr_body=None, pr_comments=None,
              repo=None, require_baseline=False, require_compile=False):
    """Ready-gate verdict: did a trusted `local-ci/attested` receipt or exact-head PR report cover this head?"""
    verdict = dict(head=head, covered=False, source=None, reasons=[])
    receipt, reasons = verified_receipt(head=head, statuses=statuses, get_comment=get_comment,
                                        attesters=attesters, repo=repo)
    if receipt:
        verdict.update(attester=receipt.get('attester'), status=receipt.get('status'), platform=receipt.get('platform'))
        if receipt.get('kind') != 'local-ci' or receipt.get('head') != head or receipt.get('tree') != tree:
            verdict['reasons'] = ['Receipt is for another commit or tree']
        elif receipt.get('status') not in ('passed', 'hosted_required'):
            verdict['reasons'] = ['Local run did not pass']
        elif not isinstance(receipt.get('offline'), dict):
            verdict['reasons'] = ['Local run did not include offline workflow suites (run --all)']
        elif receipt['offline'].get('status') != 'passed':
            verdict['reasons'] = ['Offline workflow suites did not pass']
        else:
            rows = receipt['offline'].get('suites') or []
            verdict.update(
                covered=True,
                source='trusted-attestation',
                counts=receipt['offline'].get('counts'),
                not_run=sorted(r.get('id') for r in rows if isinstance(r, dict) and r.get('status') in ('skipped', 'partial')),
            )
            return verdict
    else:
        verdict['reasons'] = list(reasons)

    candidates = []
    if pr_comments:
        for comment in reversed(list(pr_comments)):
            body = (comment or {}).get('body') or ''
            for report in reversed(parse_offline_reports(body)):
                candidates.append(('pr-comment', report))
    if pr_body:
        for report in reversed(parse_offline_reports(pr_body)):
            candidates.append(('pr-body', report))
    report_reasons = []
    for source, report in candidates:
        ok, info = validate_pr_report(
            report,
            head=head,
            tree=tree,
            require_baseline=require_baseline,
            require_compile=require_compile,
        )
        if ok:
            verdict.update(covered=True, source=source, reasons=[], **info)
            return verdict
        report_reasons.append(f'{source}: {info}')
    if report_reasons:
        verdict['reasons'].extend(report_reasons[:5])
    return verdict


def suite_verdict(*, suite, head, tree, statuses, get_comment, attesters, os_name=None, repo=None):
    """Per-workflow attestation check: skips only when a full passed run covers this suite."""
    verdict = dict(head=head, suite=suite, skip=False, skip_linux=False, skip_windows=False, os=None, reasons=[])
    receipt, reasons = verified_receipt(head=head, statuses=statuses, get_comment=get_comment,
                                        attesters=attesters, repo=repo)
    if not receipt:
        verdict['reasons'] = reasons
        return verdict
    expect = dict(schema=1, kind='local-ci', status='passed', head=head, tree=tree)
    for key, value in expect.items():
        if receipt.get(key) != value:
            verdict['reasons'].append('Receipt ' + key + ' mismatch')
    offline = receipt.get('offline')
    if not isinstance(offline, dict) or offline.get('status') != 'passed':
        verdict['reasons'].append('Offline workflow suites did not pass')
    if verdict['reasons']:
        return verdict
    row = next((item for item in (offline.get('suites') or []) if isinstance(item, dict) and item.get('id') == suite), None)
    if not row:
        verdict['reasons'] = ['Receipt did not record suite ' + suite]
        return verdict
    if row.get('status') != 'passed' or row.get('partial'):
        verdict['reasons'] = ['Receipt suite ' + suite + ' is not a complete pass']
        return verdict
    matched_os = row.get('os')
    skip_linux = matched_os == 'linux'
    skip_windows = matched_os == 'windows'
    skip = True if os_name in (None, 'any') else (matched_os == os_name)
    return dict(
        head=head,
        suite=suite,
        skip=skip,
        skip_linux=skip_linux,
        skip_windows=skip_windows,
        os=matched_os,
        attester=receipt.get('attester'),
        reasons=[],
    )


def github_token():
    for name in ('GITHUB_TOKEN', 'GH_TOKEN'):
        if os.environ.get(name):
            return os.environ[name]
    gh = shutil.which('gh')
    if gh:
        result = subprocess.run([gh, 'auth', 'token'], capture_output=True, text=True, timeout=30)
        if result.returncode == 0 and result.stdout.strip():
            return result.stdout.strip()
    raise RuntimeError('No GitHub token: set GITHUB_TOKEN or run `gh auth login`')


def github_api(method, path, body=None, auth=None, user_agent='local-ci-attest', api_base=API):
    request = urllib.request.Request(
        api_base + path,
        method=method,
        data=json.dumps(body).encode('utf-8') if body is not None else None,
    )
    request.add_header('Accept', 'application/vnd.github+json')
    request.add_header('X-GitHub-Api-Version', '2022-11-28')
    request.add_header('User-Agent', user_agent)
    if auth:
        request.add_header('Authorization', 'Bearer ' + auth)
    if body is not None:
        request.add_header('Content-Type', 'application/json')
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode('utf-8') or 'null')


def github_paged(path, auth=None, limit=10, api_fn=github_api):
    rows = []
    for page in range(1, limit + 1):
        sep = '&' if '?' in path else '?'
        batch = api_fn('GET', f'{path}{sep}per_page=100&page={page}', auth=auth)
        rows.extend(batch)
        if len(batch) < 100:
            break
    return rows


def publish_receipt(receipt, *, repo=None, wait_seconds=0, auth=None, api_fn=github_api,
                    sleep_fn=time.sleep, log=None):
    """Publish a signed receipt commit comment and `local-ci/attested` commit status."""
    repo_name = resolve_repository() if repo is None else repo
    if not repo_name or not _REPO_RE.fullmatch(repo_name):
        raise RuntimeError('Repository name is missing or invalid')
    if not isinstance(receipt, dict) or receipt.get('status') not in ('passed', 'hosted_required') or receipt.get('kind') != 'local-ci':
        raise RuntimeError('Receipt did not pass')
    head = receipt.get('head')
    if not isinstance(head, str) or not SHA.fullmatch(head):
        raise RuntimeError('Receipt head is invalid')
    auth_token = github_token() if auth is None else auth
    me = api_fn('GET', '/user', auth=auth_token)
    login = me.get('login') if isinstance(me, dict) else None
    if not isinstance(login, str) or not login:
        raise RuntimeError('Could not determine GitHub login for attester')
    signed = dict(receipt, attester=login)
    text = canonical(signed)
    digest = sha256_text(text)
    what = (
        'Local CI pass'
        if signed['status'] == 'passed'
        else 'Local checks passed; hosted CI is still required (CI-control paths changed). Local run'
    )
    platform_label = signed.get('platform', '')
    body = f'{MARKER}\n{what} for `{head}` by @{login} on {platform_label}.\n\n```json\n{text}\n```\n'
    attempts = max(1, wait_seconds // 2)
    comment = None
    for attempt in range(attempts):
        try:
            comment = api_fn('POST', f'/repos/{repo_name}/commits/{head}/comments', dict(body=body), auth=auth_token)
            break
        except urllib.error.HTTPError as error:
            if error.code != 422 or attempt + 1 >= attempts:
                raise
            sleep_fn(2)
    target_url = comment['html_url']
    api_fn(
        'POST',
        f'/repos/{repo_name}/statuses/{head}',
        dict(
            state='success',
            context=CONTEXT,
            target_url=target_url,
            description=f'local-ci v1 sha256={digest}',
        ),
        auth=auth_token,
    )
    if log is not None:
        log(f'attested {head[:12]}: {target_url}')
    return dict(receipt=signed, comment=comment, sha256=digest, target_url=target_url)


def _git_tree(head, checkout):
    return subprocess.check_output(
        ['git', 'rev-parse', f'{head}^{{tree}}'],
        cwd=Path(checkout),
        stderr=subprocess.PIPE,
        timeout=120,
    ).decode('utf-8').strip()


def run_verify_suite(*, suite, head, checkout, attesters, os_name=None, output=None,
                     repo=None, auth=None, git_tree_fn=_git_tree, api_fn=github_api,
                     summary_path=None):
    """Fail-open hosted per-workflow gate. Always returns exit code 0."""
    verdict = dict(head=head, suite=suite, skip=False, skip_linux=False, skip_windows=False, os=None, reasons=[])
    try:
        repo_name = resolve_repository(checkout) if repo is None else repo
        if not SHA.fullmatch(head or ''):
            raise ValueError('Invalid head')
        tree = git_tree_fn(head, checkout)
        trusted_ids = load_attesters(attesters)
        auth_token = os.environ.get('GITHUB_TOKEN') if auth is None else auth
        statuses = api_fn('GET', f'/repos/{repo_name}/commits/{head}/statuses?per_page=100', auth=auth_token)

        def get_comment(number):
            try:
                return api_fn('GET', f'/repos/{repo_name}/comments/{number}', auth=auth_token)
            except urllib.error.HTTPError:
                return None

        verdict = suite_verdict(
            suite=suite,
            head=head,
            tree=tree,
            statuses=statuses,
            get_comment=get_comment,
            attesters=trusted_ids,
            os_name=os_name,
            repo=repo_name,
        )
    except Exception as error:  # Fail open: run hosted CI on any doubt.
        verdict['reasons'] = ['Gate error: ' + str(error)[:300]]
    remaining = [
        runner for key, runner in (('linux', 'ubuntu-latest'), ('windows', 'windows-latest'))
        if not verdict[f'skip_{key}']
    ]
    skip_all = len(remaining) == 0
    os_matrix = json.dumps(remaining if remaining else ['ubuntu-latest'], separators=(',', ':'))
    lines = [
        f'skip={str(bool(verdict["skip"])).lower()}',
        f'skip_linux={str(bool(verdict["skip_linux"])).lower()}',
        f'skip_windows={str(bool(verdict["skip_windows"])).lower()}',
        f'skip_all={str(skip_all).lower()}',
        f'os_matrix={os_matrix}',
    ]
    if output:
        with open(output, 'a', encoding='utf-8') as handle:
            handle.write('\n'.join(lines) + '\n')
    print('\n'.join(lines))
    summary = os.environ.get('GITHUB_STEP_SUMMARY') if summary_path is None else summary_path
    if summary:
        with open(summary, 'a', encoding='utf-8') as handle:
            if skip_all or (os_name and verdict['skip']):
                handle.write(f'Suite `{suite}` skipped: attested on `{verdict.get("os")}` by @{verdict.get("attester")}.\n')
            else:
                handle.write(f'Suite `{suite}` runs on `{os_matrix}`.\n')
    return 0


def run_ready_gate(*, head, checkout, attesters, pr=None, require=False,
                   repo=None, auth=None, git_tree_fn=_git_tree, api_fn=github_api,
                   paged_fn=github_paged, require_baseline=False, require_compile=False,
                   summary_path=None):
    """Hosted ready gate: verify trusted attestation or exact-head offline report."""
    verdict = dict(head=head, covered=False, source=None, reasons=[])
    try:
        repo_name = resolve_repository(checkout) if repo is None else repo
        if not SHA.fullmatch(head or ''):
            raise ValueError('Invalid head')
        tree = git_tree_fn(head, checkout)
        trusted_ids = load_attesters(attesters)
        auth_token = os.environ.get('GITHUB_TOKEN') if auth is None else auth
        statuses = api_fn('GET', f'/repos/{repo_name}/commits/{head}/statuses?per_page=100', auth=auth_token)

        def get_comment(number):
            try:
                return api_fn('GET', f'/repos/{repo_name}/comments/{number}', auth=auth_token)
            except urllib.error.HTTPError:
                return None

        verdict = readiness(
            head=head,
            tree=tree,
            statuses=statuses,
            get_comment=get_comment,
            attesters=trusted_ids,
            repo=repo_name,
            require_baseline=require_baseline,
            require_compile=require_compile,
        )
        if not verdict['covered'] and pr:
            try:
                pr_data = api_fn('GET', f'/repos/{repo_name}/pulls/{pr}', auth=auth_token)
                pr_body = (pr_data or {}).get('body') or ''
            except urllib.error.HTTPError:
                pr_body = ''
            try:
                pr_comments = paged_fn(f'/repos/{repo_name}/issues/{pr}/comments', auth=auth_token, api_fn=api_fn)
            except urllib.error.HTTPError:
                pr_comments = []
            verdict = readiness(
                head=head,
                tree=tree,
                statuses=statuses,
                get_comment=get_comment,
                attesters=trusted_ids,
                pr_body=pr_body,
                pr_comments=pr_comments,
                repo=repo_name,
                require_baseline=require_baseline,
                require_compile=require_compile,
            )
    except Exception as error:
        verdict['reasons'] = ['Gate error: ' + str(error)[:300]]

    if verdict['covered']:
        if verdict.get('source') == 'trusted-attestation':
            text = (
                f'Ready gate: a trusted `local_ci.py run --all` by @{verdict.get("attester")} on '
                f'{verdict.get("platform")} covers this head.'
            )
        else:
            where = 'PR body' if verdict.get('source') == 'pr-body' else 'PR comment'
            text = (
                f'Ready gate: an offline report (`{verdict.get("source_kind")}`) in the {where} on '
                f'{verdict.get("platform")} covers exact head `{head[:12]}`.'
            )
        if verdict.get('not_run'):
            text += ' Not run locally (hosted CI runs them): ' + ', '.join(verdict['not_run']) + '.'
        print(text)
        code = 0
    else:
        text = (
            'Ready gate: no trusted local run or exact-head offline report covers this head. '
            'Before review, run `py -3 scripts/local_ci.py run --all --push` (Linux: `python3 ...`), '
            'or run `py -3 scripts/offline_ci.py run` and paste `.ci/offline/summary.md` '
            '(or `.ci/local/summary.md`) into the PR description or a comment. '
            + ' '.join(verdict['reasons'])
        )
        level = 'error' if require else 'warning'
        print(f'::{level} title=Ready gate::' + text.replace('\n', ' '))
        code = 1 if require else 0

    summary = os.environ.get('GITHUB_STEP_SUMMARY') if summary_path is None else summary_path
    if summary:
        with open(summary, 'a', encoding='utf-8') as handle:
            handle.write(text + '\n')
    return code
