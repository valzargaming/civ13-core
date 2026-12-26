#!/usr/bin/env python3
"""Offline unit tests for tools/build/rigmesh_build_sync.py using a loopback mock RM01 server."""
from __future__ import annotations

import base64
import contextlib
import hashlib
import io
import json
import os
import socket
import struct
import sys
import tempfile
import threading
import unittest
from typing import Any, Callable

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.append(SCRIPT_DIR)

import rigmesh_build_sync as rbs  # noqa: E402

TEST_TOKEN = "a" * 64


def _recv_exact(conn: socket.socket, count: int) -> bytes:
    buf = bytearray()
    while len(buf) < count:
        chunk = conn.recv(count - len(buf))
        if not chunk:
            raise EOFError("client closed connection early")
        buf.extend(chunk)
    return bytes(buf)


class MockRm01Server:
    """Minimal loopback 127.0.0.1 RM01 server for offline tests."""

    def __init__(self, handler: Callable[[dict[str, Any], bytes], bytes | tuple[dict[str, Any], bytes]]) -> None:
        self._handler = handler
        self.received: list[tuple[dict[str, Any], bytes]] = []
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind(("127.0.0.1", 0))
        self.port: int = self._sock.getsockname()[1]
        self._sock.listen(8)
        self._sock.settimeout(0.2)
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._serve, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._thread.join(timeout=2.0)
        self._sock.close()

    def __enter__(self) -> MockRm01Server:
        self.start()
        return self

    def __exit__(self, *_: Any) -> None:
        self.stop()

    def _serve(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self._sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with conn:
                conn.settimeout(2.0)
                try:
                    prefix = _recv_exact(conn, rbs.RM01_PREFIX_BYTES)
                    if prefix[:4] != rbs.RM01_MAGIC:
                        continue
                    header_len, payload_len = struct.unpack(">II", prefix[4:12])
                    raw_header = _recv_exact(conn, header_len)
                    payload = _recv_exact(conn, payload_len) if payload_len else b""
                    header = json.loads(raw_header.decode("utf-8"))
                    self.received.append((header, payload))
                    result = self._handler(header, payload)
                    if isinstance(result, bytes):
                        conn.sendall(result)
                    else:
                        reply_header, reply_payload = result
                        conn.sendall(rbs.encode_frame(reply_header, reply_payload))
                except (EOFError, OSError, json.JSONDecodeError, ValueError):
                    continue


def _write_ipc_state(
    state_dir: str,
    port: int,
    *,
    token: str = TEST_TOKEN,
    host: str = "127.0.0.1",
    schema: str = rbs.IPC_SCHEMA,
    token_file: str = "ipc-token",
    pid: Any = 1234,
) -> None:
    os.makedirs(state_dir, exist_ok=True)
    info = {
        "schema": schema,
        "host": host,
        "port": port,
        "pid": pid,
        "php_version": "8.6.0",
        "started_unix": 1_700_000_000,
        "token_file": token_file,
    }
    with open(os.path.join(state_dir, "ipc.json"), "w", encoding="utf-8") as fh:
        json.dump(info, fh)
    if token_file == os.path.basename(token_file) and token_file not in {"", ".", ".."}:
        with open(os.path.join(state_dir, token_file), "w", encoding="utf-8") as fh:
            fh.write(token + "\n")


def _unused_loopback_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _run_cli(argv: list[str], module: Any = None) -> tuple[int, str, str]:
    target = rbs if module is None else module
    stdout = io.StringIO()
    stderr = io.StringIO()
    with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        code = target.main(argv)
    return code, stdout.getvalue(), stderr.getvalue()


def _artifact_payload_entry(rel_path: str, data: bytes, module: Any = None) -> dict[str, Any]:
    target = rbs if module is None else module
    return {
        "path": rel_path,
        "kind": target.classify_artifact_kind(rel_path),
        "bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "content_base64": base64.b64encode(data).decode("ascii"),
    }


class TestRigmeshBuildSync(unittest.TestCase):
    RBS_MODULE: Any = None
    TEMP_PREFIX: str = "civ13-rigmesh-test-"
    EXPECTED_PROJECT: str | None = None
    EXPECTED_STATUS_SCHEMA: str | None = None
    DELEGATE_TARGET: str = "smoke_v1.0-rc"
    CHECKED_IN_MANIFEST_PATH: str | None = None
    MANIFEST_WORKLOAD_DM: str = "core.build.dm"
    MANIFEST_WORKLOAD_DM_CI: str = "core.build.dm_ci"
    MANIFEST_WORKLOAD_ALT: str = "core.build.smoke"
    MANIFEST_WORKLOAD_ALT_ARGV: list[str] = ["py", "-3", "tools/ci/smoke.py"]
    MANIFEST_EXPECTED_WORKLOADS: dict[str, list[str] | None] | None = None

    @property
    def rbs(self) -> Any:
        return rbs if self.RBS_MODULE is None else self.RBS_MODULE

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix=self.TEMP_PREFIX)
        self.base = self._tmp.name
        self.state_dir = os.path.join(self.base, "state")
        self.root_dir = os.path.join(self.base, "workspace")
        os.makedirs(self.root_dir, exist_ok=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write_file(self, rel_path: str, content: bytes) -> str:
        full = os.path.join(self.root_dir, *rel_path.split("/"))
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as fh:
            fh.write(content)
        return full

    def _list_tmp_files(self, target_dir: str | None = None) -> list[str]:
        found: list[str] = []
        scan_root = self.root_dir if target_dir is None else target_dir
        for dirpath, _, filenames in os.walk(scan_root):
            for name in filenames:
                if name.endswith(".rigmesh.tmp"):
                    found.append(os.path.join(dirpath, name))
        return found

    def _resolve_manifest_path(self) -> str:
        if self.CHECKED_IN_MANIFEST_PATH is not None:
            return self.CHECKED_IN_MANIFEST_PATH
        sample_manifest = os.path.join(self.base, "jobs.manifest.json")
        if not os.path.exists(sample_manifest):
            payload = {
                "schema": self.rbs.JOBS_MANIFEST_SCHEMA,
                "workloads": [
                    {
                        "workload_id": self.MANIFEST_WORKLOAD_DM,
                        "argv": ["node", "tools/build/build.js", "dm"],
                        "strict_params": True,
                        "max_timeout_seconds": 900,
                        "artifact_manifest_key": "dmb",
                    },
                    {
                        "workload_id": self.MANIFEST_WORKLOAD_DM_CI,
                        "argv": ["node", "tools/build/build.js", "dm", "-DCIBUILDING"],
                        "strict_params": True,
                        "max_timeout_seconds": 900,
                        "artifact_manifest_key": "dmb",
                    },
                    {
                        "workload_id": self.MANIFEST_WORKLOAD_ALT,
                        "argv": list(self.MANIFEST_WORKLOAD_ALT_ARGV),
                        "strict_params": True,
                        "max_timeout_seconds": 600,
                    },
                ],
            }
            with open(sample_manifest, "w", encoding="utf-8") as fh:
                json.dump(payload, fh)
        return sample_manifest

    def test_delegate_success_and_validation(self) -> None:
        mod = self.rbs
        expected_project = mod.DEFAULT_PROJECT if self.EXPECTED_PROJECT is None else self.EXPECTED_PROJECT

        def handler(header: dict[str, Any], payload: bytes) -> tuple[dict[str, Any], bytes]:
            self.assertEqual(header["op"], "bsm.build.delegate")
            self.assertEqual(header["token"], TEST_TOKEN)
            self.assertEqual(header["schema"], "bsm.build.delegate.v1")
            self.assertEqual(header["project"], expected_project)
            self.assertEqual(header["artifacts_scope"], mod.ARTIFACTS_SCOPE)
            self.assertEqual(payload, b"")
            return ({"ok": True, "state": "queued"}, json.dumps({"ok": True, "job_id": "job-1", "token": TEST_TOKEN}).encode("utf-8"))

        with MockRm01Server(handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, out, err = _run_cli([
                "--state-dir", self.state_dir,
                "delegate",
                "--target", self.DELEGATE_TARGET,
                "--peer-id", "builder-01:main",
                "--commit", "13cce5b",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_OK, err)
            self.assertNotIn(TEST_TOKEN, out)
            parsed = json.loads(out)
            self.assertEqual(parsed["state"], "queued")
            self.assertEqual(parsed["reply"]["job_id"], "job-1")
            self.assertNotIn("token", parsed["reply"])

        bad_cases = [
            ["delegate", "--project", "other-game", "--target", "dm"],
            ["delegate", "--target=-DCIBUILDING"],
            ["delegate", "--target", "dm;id"],
            ["delegate", "--target", "../dm"],
            ["delegate", "--target", "a" * 65],
            ["delegate", "--target", "."],
            ["delegate", "--target", ".."],
            ["delegate", "--target", "dm", "--peer-id=-bad"],
            ["delegate", "--target", "dm", "--commit", "not-hex"],
        ]
        for argv in bad_cases:
            code, _, err = _run_cli(["--dry-run", *argv], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED, f"expected refusal for {argv}: {err}")

    def test_sync_plan_push_pull_roundtrip(self) -> None:
        mod = self.rbs
        dmb_bytes = b"\x01\x02DMB-BINARY\xff"
        rsc_bytes = b"\x03\x04RSC-ASSETS\x00\xfe"
        storey_bytes = b"//TGM map\n(1,1,1) = {\"a\"}\n"
        cfg_bytes = json.dumps({"map_name": "Fortress Storeys", "traits": [{"Surface": True}]}).encode("utf-8")

        self._write_file("tgstation.dmb", dmb_bytes)
        self._write_file("tgstation.rsc", rsc_bytes)
        self._write_file("_maps/map_files/Fortress/Fortress.storeys.dmm", storey_bytes)
        self._write_file("_maps/df_storeys.json", cfg_bytes)

        rel_paths = [
            "tgstation.dmb",
            "tgstation.rsc",
            "_maps/map_files/Fortress/Fortress.storeys.dmm",
            "_maps/df_storeys.json",
        ]
        stored: dict[str, dict[str, Any]] = {}

        def handler(header: dict[str, Any], payload: bytes) -> tuple[dict[str, Any], bytes]:
            self.assertEqual(header["op"], "bsm.storage.sync")
            self.assertEqual(header["token"], TEST_TOKEN)
            self.assertEqual(header["scope"], mod.ARTIFACTS_SCOPE)
            body = json.loads(payload.decode("utf-8"))
            direction = body["direction"]
            if direction == "plan":
                return ({"ok": True, "state": "planned"}, json.dumps({"ok": True, "needs_push": 3}).encode("utf-8"))
            if direction == "push":
                for art in body["artifacts"]:
                    stored[art["path"]] = art
                return (
                    {"ok": True, "state": "synced"},
                    json.dumps({"ok": True, "manifest_sha256": body["manifest_sha256"]}).encode("utf-8"),
                )
            if direction == "pull":
                arts = [stored[p] for p in body["paths"]]
                manifest = [
                    {"path": a["path"], "kind": a["kind"], "bytes": a["bytes"], "sha256": a["sha256"]}
                    for a in arts
                ]
                msha = mod.compute_manifest_sha256(manifest)
                return (
                    {"ok": True, "state": "synced"},
                    json.dumps({"ok": True, "manifest": manifest, "manifest_sha256": msha, "artifacts": arts}).encode("utf-8"),
                )
            raise AssertionError(f"unexpected direction {direction}")

        with MockRm01Server(handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)

            # Plan includes an absent file cleanly.
            code, out, err = _run_cli([
                "--state-dir", self.state_dir,
                "sync", "plan",
                "--root", self.root_dir,
                "--path", "tgstation.dmb",
                "--path", "missing.rsc",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_OK, err)
            plan_res = json.loads(out)
            self.assertTrue(plan_res["manifest"][0]["present"])
            self.assertFalse(plan_res["manifest"][1]["present"])

            # Push all 4 artifacts.
            push_args = ["--state-dir", self.state_dir, "sync", "push", "--root", self.root_dir]
            for p in rel_paths:
                push_args.extend(["--path", p])
            code, out, err = _run_cli(push_args, module=mod)
            self.assertEqual(code, mod.EXIT_OK, err)
            push_res = json.loads(out)
            manifest_sha = push_res["manifest_sha256"]
            self.assertEqual(len(stored), 4)

            # Pull into a separate fresh directory and verify atomic commit.
            pull_root = os.path.join(self.base, "pull-target")
            os.makedirs(pull_root, exist_ok=True)
            pull_args = [
                "--state-dir", self.state_dir,
                "sync", "pull",
                "--root", pull_root,
                "--expected-manifest-sha256", manifest_sha,
            ]
            for p in rel_paths:
                pull_args.extend(["--path", p])
            code, out, err = _run_cli(pull_args, module=mod)
            self.assertEqual(code, mod.EXIT_OK, err)
            pull_res = json.loads(out)
            self.assertEqual(pull_res["manifest_sha256"], manifest_sha)

            for rel, expected in [
                ("tgstation.dmb", dmb_bytes),
                ("tgstation.rsc", rsc_bytes),
                ("_maps/map_files/Fortress/Fortress.storeys.dmm", storey_bytes),
                ("_maps/df_storeys.json", cfg_bytes),
            ]:
                with open(os.path.join(pull_root, *rel.split("/")), "rb") as fh:
                    self.assertEqual(fh.read(), expected)
            self.assertEqual(self._list_tmp_files(pull_root), [])

    def test_pull_atomic_refusal_on_bad_digest_and_unexpected_path(self) -> None:
        mod = self.rbs
        original_dmb = b"ORIGINAL-DMB"
        self._write_file("tgstation.dmb", original_dmb)

        def bad_digest_handler(_header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            good = _artifact_payload_entry("tgstation.dmb", b"UPDATED-DMB", module=mod)
            bad = _artifact_payload_entry("tgstation.rsc", b"NEW-RSC", module=mod)
            bad["sha256"] = "0" * 64
            return ({"ok": True}, json.dumps({"ok": True, "artifacts": [good, bad]}).encode("utf-8"))

        with MockRm01Server(bad_digest_handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, err = _run_cli([
                "--state-dir", self.state_dir,
                "sync", "pull",
                "--root", self.root_dir,
                "--path", "tgstation.dmb",
                "--path", "tgstation.rsc",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED, err)
            with open(os.path.join(self.root_dir, "tgstation.dmb"), "rb") as fh:
                self.assertEqual(fh.read(), original_dmb)
            self.assertFalse(os.path.exists(os.path.join(self.root_dir, "tgstation.rsc")))
            self.assertEqual(self._list_tmp_files(), [])

        def unrequested_handler(_header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            good = _artifact_payload_entry("tgstation.dmb", b"UPDATED-DMB", module=mod)
            extra = _artifact_payload_entry("evil.rsc", b"EXTRA", module=mod)
            return ({"ok": True}, json.dumps({"ok": True, "artifacts": [good, extra]}).encode("utf-8"))

        with MockRm01Server(unrequested_handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, _ = _run_cli([
                "--state-dir", self.state_dir,
                "sync", "pull",
                "--root", self.root_dir,
                "--path", "tgstation.dmb",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED)
            with open(os.path.join(self.root_dir, "tgstation.dmb"), "rb") as fh:
                self.assertEqual(fh.read(), original_dmb)

        def missing_handler(_header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            return ({"ok": True}, json.dumps({"ok": True, "artifacts": []}).encode("utf-8"))

        with MockRm01Server(missing_handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, _ = _run_cli([
                "--state-dir", self.state_dir,
                "sync", "pull",
                "--root", self.root_dir,
                "--path", "tgstation.dmb",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_PROTOCOL)

    def test_push_digest_mismatch_refused(self) -> None:
        mod = self.rbs
        self._write_file("tgstation.dmb", b"DMB-DATA")

        def handler(_header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            return ({"ok": True}, json.dumps({"ok": True, "manifest_sha256": "f" * 64}).encode("utf-8"))

        with MockRm01Server(handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, _ = _run_cli([
                "--state-dir", self.state_dir,
                "sync", "push",
                "--root", self.root_dir,
                "--path", "tgstation.dmb",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED)

    def test_traversal_symlink_and_content_refusals(self) -> None:
        mod = self.rbs
        outside_file = os.path.join(self.base, "outside.dmb")
        with open(outside_file, "wb") as fh:
            fh.write(b"SECRET")

        symlinks_ok = True
        try:
            os.symlink(outside_file, os.path.join(self.root_dir, "link.dmb"))
            outside_dir = os.path.join(self.base, "outside_dir")
            os.makedirs(outside_dir, exist_ok=True)
            with open(os.path.join(outside_dir, "inner.dmb"), "wb") as fh:
                fh.write(b"SECRET")
            os.symlink(outside_dir, os.path.join(self.root_dir, "linkdir"))
        except (OSError, NotImplementedError):
            symlinks_ok = False

        self._write_file("bad.dmm", b"abc\x00def")
        self._write_file("bad_utf8.dmm", b"\xff\xfe")
        self._write_file("bad.json", b"{not json")
        self._write_file("dup.json", b'{"a":1,"a":2}')
        self._write_file("empty.dmb", b"")

        bad_paths = [
            "../outside.dmb",
            "/etc/passwd.json",
            "sub\\file.dmb",
            "C:foo.dmb",
            "a//b.dmb",
            "a/./b.dmb",
            "script.sh",
            "code.dm",
            "bad.dmm",
            "bad_utf8.dmm",
            "bad.json",
            "dup.json",
            "empty.dmb",
        ]
        if symlinks_ok:
            bad_paths.extend(["link.dmb", "linkdir/inner.dmb"])

        for bad_path in bad_paths:
            code, _, _ = _run_cli([
                "--dry-run",
                "sync", "push",
                "--root", self.root_dir,
                "--path", bad_path,
            ], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED, f"expected refusal for {bad_path}")

        if symlinks_ok:
            # Symlinked root dir refused.
            link_root = os.path.join(self.base, "root-link")
            os.symlink(self.root_dir, link_root)
            code, _, _ = _run_cli(["--dry-run", "sync", "plan", "--root", link_root, "--path", "tgstation.dmb"], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED)

            # Pull into symlink target refused without overwriting outside file.
            def handler(_header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
                art = _artifact_payload_entry("link.dmb", b"OVERWRITE", module=mod)
                return ({"ok": True}, json.dumps({"ok": True, "artifacts": [art]}).encode("utf-8"))

            with MockRm01Server(handler) as srv:
                _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
                code, _, _ = _run_cli([
                    "--state-dir", self.state_dir,
                    "sync", "pull",
                    "--root", self.root_dir,
                    "--path", "link.dmb",
                ], module=mod)
                self.assertEqual(code, mod.EXIT_REFUSED)
                with open(outside_file, "rb") as fh:
                    self.assertEqual(fh.read(), b"SECRET")

    def test_ipc_discovery_refusals(self) -> None:
        mod = self.rbs
        port = _unused_loopback_port()

        # Non-loopback host values.
        for bad_host in ["0.0.0.0", "localhost", "::1", "192.0.2.10", "127.0.0.2"]:
            d = os.path.join(self.base, f"bad-host-{bad_host.replace(':', '_')}")
            _write_ipc_state(d, port, host=bad_host, schema=mod.IPC_SCHEMA)
            with self.assertRaises(mod.ValidationRefusalError):
                mod.discover_ipc(d)

        # Bad schema, port, pid, token_file, token.
        cases: list[dict[str, Any]] = [
            {"schema": "rigmesh.ipc.v0"},
            {"port": 0},
            {"port": 70000},
            {"port": True},
            {"pid": 0},
            {"pid": True},
            {"token_file": "../ipc-token"},
            {"token_file": "sub/ipc-token"},
            {"token": "short"},
            {"token": "z" * 64},
            {"token": TEST_TOKEN + " "},
        ]
        for idx, kwargs in enumerate(cases):
            d = os.path.join(self.base, f"bad-meta-{idx}")
            case_kwargs = dict(kwargs)
            case_port = case_kwargs.pop("port", port)
            if "schema" not in case_kwargs:
                case_kwargs["schema"] = mod.IPC_SCHEMA
            _write_ipc_state(d, case_port, **case_kwargs)
            with self.assertRaises(mod.ValidationRefusalError, msg=f"case {kwargs}"):
                mod.discover_ipc(d)

        # Duplicate JSON key in ipc.json.
        dup_dir = os.path.join(self.base, "dup-ipc")
        os.makedirs(dup_dir)
        with open(os.path.join(dup_dir, "ipc.json"), "w", encoding="utf-8") as fh:
            fh.write('{"schema":"rigmesh.ipc.v1","host":"127.0.0.1","host":"127.0.0.1","port":1,"pid":1,"token_file":"ipc-token"}')
        with open(os.path.join(dup_dir, "ipc-token"), "w", encoding="utf-8") as fh:
            fh.write(TEST_TOKEN)
        with self.assertRaises(mod.ValidationRefusalError):
            mod.discover_ipc(dup_dir)

        # Oversized ipc.json and ipc-token.
        big_dir = os.path.join(self.base, "big-ipc")
        os.makedirs(big_dir)
        with open(os.path.join(big_dir, "ipc.json"), "wb") as fh:
            fh.write(b" " * (mod.MAX_INFO_FILE_BYTES + 1))
        with self.assertRaises(mod.ValidationRefusalError):
            mod.discover_ipc(big_dir)

        big_tok_dir = os.path.join(self.base, "big-tok")
        _write_ipc_state(big_tok_dir, port, schema=mod.IPC_SCHEMA)
        with open(os.path.join(big_tok_dir, "ipc-token"), "wb") as fh:
            fh.write(b"a" * (mod.MAX_TOKEN_FILE_BYTES + 1))
        with self.assertRaises(mod.ValidationRefusalError):
            mod.discover_ipc(big_tok_dir)

        # Symlinked state dir, ipc.json, and ipc-token.
        real_dir = os.path.join(self.base, "real-ipc")
        _write_ipc_state(real_dir, port, schema=mod.IPC_SCHEMA)
        try:
            sym_dir = os.path.join(self.base, "sym-ipc")
            os.symlink(real_dir, sym_dir)
            sym_info_dir = os.path.join(self.base, "sym-info")
            os.makedirs(sym_info_dir)
            os.symlink(os.path.join(real_dir, "ipc.json"), os.path.join(sym_info_dir, "ipc.json"))
            with open(os.path.join(sym_info_dir, "ipc-token"), "w", encoding="utf-8") as fh:
                fh.write(TEST_TOKEN)
            sym_tok_dir = os.path.join(self.base, "sym-tok")
            _write_ipc_state(sym_tok_dir, port, schema=mod.IPC_SCHEMA)
            os.unlink(os.path.join(sym_tok_dir, "ipc-token"))
            os.symlink(os.path.join(real_dir, "ipc-token"), os.path.join(sym_tok_dir, "ipc-token"))
        except (OSError, NotImplementedError):
            return

        with self.assertRaises(mod.ValidationRefusalError):
            mod.discover_ipc(sym_dir)
        with self.assertRaises(mod.ValidationRefusalError):
            mod.discover_ipc(sym_info_dir)
        with self.assertRaises(mod.ValidationRefusalError):
            mod.discover_ipc(sym_tok_dir)

    def test_status_sanitizes_sensitive_fields_and_prevents_header_override(self) -> None:
        mod = self.rbs
        expected_schema = mod.STATUS_SCHEMA if self.EXPECTED_STATUS_SCHEMA is None else self.EXPECTED_STATUS_SCHEMA

        def handler(header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            self.assertEqual(header["token"], TEST_TOKEN)
            if header["op"] == "bsm.hello":
                return (
                    {"ok": True, "token": TEST_TOKEN},
                    json.dumps({
                        "ok": True,
                        "node_role": "builder",
                        "api_key": "should-not-appear",
                        "note": f"leaked {TEST_TOKEN}",
                    }).encode("utf-8"),
                )
            if header["op"] == "bsm.metrics":
                return (
                    {"ok": True},
                    json.dumps({"ok": True, "queue_depth": 0, "secret_value": "hidden"}).encode("utf-8"),
                )
            raise AssertionError(f"unexpected op {header['op']}")

        with MockRm01Server(handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, out, err = _run_cli(["--state-dir", self.state_dir, "status"], module=mod)
            self.assertEqual(code, mod.EXIT_OK, err)
            self.assertNotIn(TEST_TOKEN, out)
            self.assertNotIn("should-not-appear", out)
            self.assertNotIn("hidden", out)
            parsed = json.loads(out)
            self.assertEqual(parsed["schema"], expected_schema)
            self.assertEqual(parsed["hello"]["node_role"], "builder")
            self.assertIn("[redacted-hex]", parsed["hello"]["note"])
            self.assertEqual(parsed["metrics"]["queue_depth"], 0)

            client = mod.RigmeshRm01Client.from_state_dir(self.state_dir)
            client.request("bsm.metrics", {"op": "evil.op", "token": "b" * 64})
            self.assertEqual(srv.received[-1][0]["op"], "bsm.metrics")
            self.assertEqual(srv.received[-1][0]["token"], TEST_TOKEN)

    def test_protocol_errors_and_bad_magic(self) -> None:
        mod = self.rbs
        with MockRm01Server(lambda _h, _p: b"HTTP/1.1 200") as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, _ = _run_cli(["--state-dir", self.state_dir, "status"], module=mod)
            self.assertEqual(code, mod.EXIT_PROTOCOL)

        with MockRm01Server(lambda _h, _p: ({"error": f"denied {TEST_TOKEN}"}, b"")) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, err = _run_cli(["--state-dir", self.state_dir, "status"], module=mod)
            self.assertEqual(code, mod.EXIT_PROTOCOL)
            self.assertNotIn(TEST_TOKEN, err)
            self.assertIn("[redacted-hex]", err)

    def test_dry_run_and_offline_node(self) -> None:
        mod = self.rbs
        self._write_file("tgstation.dmb", b"DRYRUN-DMB")

        code, out, err = _run_cli(["--dry-run", "delegate", "--target", "dm"], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        self.assertTrue(json.loads(out)["dry_run"])

        code, out, err = _run_cli([
            "--dry-run", "sync", "push", "--root", self.root_dir, "--path", "tgstation.dmb",
        ], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        self.assertEqual(json.loads(out)["manifest"][0]["sha256"], hashlib.sha256(b"DRYRUN-DMB").hexdigest())

        code, out, err = _run_cli([
            "--dry-run", "sync", "pull", "--root", self.root_dir, "--path", "new_dir/Fortress.storeys.dmm",
        ], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        self.assertFalse(os.path.exists(os.path.join(self.root_dir, "new_dir")))

        code, out, err = _run_cli(["--dry-run", "status"], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        self.assertEqual(json.loads(out)["ops"], ["bsm.hello", "bsm.metrics"])

        # Missing state dir -> offline exit 2.
        code, _, err = _run_cli(["--state-dir", os.path.join(self.base, "missing"), "status"], module=mod)
        self.assertEqual(code, mod.EXIT_OFFLINE, err)

        # Empty state dir -> offline exit 2.
        empty_dir = os.path.join(self.base, "empty-state")
        os.makedirs(empty_dir)
        code, _, err = _run_cli(["--state-dir", empty_dir, "status"], module=mod)
        self.assertEqual(code, mod.EXIT_OFFLINE, err)

        # Closed port -> offline exit 2.
        closed_dir = os.path.join(self.base, "closed-state")
        _write_ipc_state(closed_dir, _unused_loopback_port(), schema=mod.IPC_SCHEMA)
        code, _, err = _run_cli(["--state-dir", closed_dir, "--timeout", "1.0", "status"], module=mod)
        self.assertEqual(code, mod.EXIT_OFFLINE, err)

        # Invalid ipc.json -> refusal exit 3 (not offline).
        bad_dir = os.path.join(self.base, "bad-state")
        _write_ipc_state(bad_dir, _unused_loopback_port(), host="198.51.100.5", schema=mod.IPC_SCHEMA)
        code, _, _ = _run_cli(["--state-dir", bad_dir, "status"], module=mod)
        self.assertEqual(code, mod.EXIT_REFUSED)

    def test_strip_trailing_separators_and_drive_roots(self) -> None:
        from unittest import mock

        mod = self.rbs
        self.assertEqual(mod._strip_trailing_separators("/"), "")
        self.assertEqual(mod._strip_trailing_separators("///"), "")
        self.assertEqual(mod._strip_trailing_separators("/tmp/state/"), "/tmp/state")
        self.assertEqual(mod._strip_trailing_separators("C:\\"), "C:\\")
        self.assertEqual(mod._strip_trailing_separators("C:///"), "C:/")
        self.assertEqual(mod._strip_trailing_separators("c:/"), "c:/")
        self.assertEqual(mod._strip_trailing_separators("C:\\builds\\"), "C:\\builds")

        for root_dir in ["/", "C:\\", "C:/"]:
            with self.assertRaises(mod.ValidationRefusalError, msg=root_dir):
                mod.discover_ipc(root_dir)

        with (
            mock.patch.object(mod.os.path, "islink", return_value=False) as m_islink,
            mock.patch.object(mod.os.path, "isdir", return_value=True) as m_isdir,
            mock.patch.object(mod.os.path, "realpath", return_value="C:\\") as m_real,
        ):
            trimmed, real_root = mod.validate_root_dir("C:\\")
            self.assertEqual(trimmed, "C:\\")
            self.assertEqual(real_root, "C:\\")
            m_islink.assert_called_once_with("C:\\")
            m_isdir.assert_called_once_with("C:\\")
            m_real.assert_called_once_with("C:\\")

    def test_reply_duplicate_json_keys_refused(self) -> None:
        mod = self.rbs

        def dup_header_frame() -> bytes:
            raw_hdr = b'{"ok":true,"ok":false}'
            return mod.RM01_MAGIC + struct.pack(">II", len(raw_hdr), 0) + raw_hdr

        with MockRm01Server(lambda _h, _p: dup_header_frame()) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, err = _run_cli(["--state-dir", self.state_dir, "status"], module=mod)
            self.assertEqual(code, mod.EXIT_PROTOCOL, err)
            self.assertIn("Duplicate JSON key", err)

        def dup_payload_frame() -> bytes:
            raw_hdr = b'{"ok":true}'
            raw_body = b'{"ok":true,"ok":false}'
            return mod.RM01_MAGIC + struct.pack(">II", len(raw_hdr), len(raw_body)) + raw_hdr + raw_body

        with MockRm01Server(lambda _h, _p: dup_payload_frame()) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, _, err = _run_cli(["--state-dir", self.state_dir, "status"], module=mod)
            self.assertEqual(code, mod.EXIT_REFUSED, err)
            self.assertIn("Duplicate JSON key", err)

    def test_checked_in_jobs_manifest_and_allowlist(self) -> None:
        mod = self.rbs
        manifest_path = self._resolve_manifest_path()
        specs = mod.load_jobs_manifest(manifest_path)
        self.assertIn(self.MANIFEST_WORKLOAD_DM, specs)
        self.assertIn(self.MANIFEST_WORKLOAD_DM_CI, specs)
        self.assertIn(self.MANIFEST_WORKLOAD_ALT, specs)
        self.assertEqual(specs[self.MANIFEST_WORKLOAD_DM_CI]["argv"], ["node", "tools/build/build.js", "dm", "-DCIBUILDING"])
        self.assertEqual(specs[self.MANIFEST_WORKLOAD_ALT]["argv"], self.MANIFEST_WORKLOAD_ALT_ARGV)
        if self.MANIFEST_EXPECTED_WORKLOADS is not None:
            for wid, expected_argv in self.MANIFEST_EXPECTED_WORKLOADS.items():
                self.assertIn(wid, specs)
                if expected_argv is not None:
                    self.assertEqual(specs[wid]["argv"], expected_argv)

        # Dry-run resolves allowlisted argv without connecting.
        code, out, err = _run_cli(["--dry-run", "jobs", "--manifest", manifest_path, "--workload", self.MANIFEST_WORKLOAD_ALT, "--target-peer", "laptop"], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        parsed = json.loads(out)
        self.assertTrue(parsed["dry_run"])
        self.assertEqual(parsed["argv"], self.MANIFEST_WORKLOAD_ALT_ARGV)

        # Disallowed workload and bad params refused (exit 3).
        code, _, _ = _run_cli(["--dry-run", "jobs", "--manifest", manifest_path, "--workload", "shell.exec"], module=mod)
        self.assertEqual(code, mod.EXIT_REFUSED)
        code, _, _ = _run_cli(["--dry-run", "jobs", "--manifest", manifest_path, "--workload", self.MANIFEST_WORKLOAD_DM, "--params-json", '{"extra":"nope"}'], module=mod)
        self.assertEqual(code, mod.EXIT_REFUSED)

        # Injection / traversal / duplicate-key / symlink refusals on custom manifest.
        custom = os.path.join(self.base, "custom.manifest.json")
        with open(custom, "w", encoding="utf-8") as fh:
            json.dump({
                "schema": mod.JOBS_MANIFEST_SCHEMA,
                "workloads": [{
                    "workload_id": "demo.check",
                    "argv": ["node", "tools/build/build.js", "dm"],
                    "strict_params": True,
                    "allowed_params": {
                        "map": {"flag": "--map", "required": True, "pattern": "/^[a-z0-9_\\/]+\\.dmm$/D"},
                        "mode": {"flag": "--mode", "enum": ["fast", "full"]},
                    },
                }],
            }, fh)
        custom_specs = mod.load_jobs_manifest(custom)
        self.assertEqual(
            mod.build_workload_argv(custom_specs["demo.check"], {"map": "_maps/a.dmm", "mode": "fast"}),
            ["node", "tools/build/build.js", "dm", "--map", "_maps/a.dmm", "--mode", "fast"],
        )
        for bad_params in [{"map": "../x.dmm"}, {"map": "--flag.dmm"}, {"map": "a.dmm\n--bad"}, {"map": "a.dmm", "mode": "other"}]:
            with self.assertRaises(mod.ValidationRefusalError):
                mod.build_workload_argv(custom_specs["demo.check"], bad_params)

        link = os.path.join(self.base, "link.manifest.json")
        try:
            os.symlink(custom, link)
        except (OSError, NotImplementedError):
            pass
        else:
            with self.assertRaises(mod.ValidationRefusalError):
                mod.load_jobs_manifest(link)

    def test_jobs_remote_dispatch_failure_preservation_and_local_fallback(self) -> None:
        mod = self.rbs
        manifest_path = self._resolve_manifest_path()

        # 1. Remote success with logs and artifacts over real loopback RM01 server.
        calls: list[str] = []

        def ok_handler(header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            op = header["op"]
            calls.append(op)
            self.assertEqual(header["token"], TEST_TOKEN)
            if op == "job.submit":
                return ({"ok": True, "job": {"job_id": "job-j1", "state": "queued"}}, b"")
            if op == "job.status":
                return ({"ok": True, "job": {"job_id": "job-j1", "state": "succeeded", "exit_code": 0}}, b"")
            if op == "job.logs":
                return ({"ok": True, "lines": [{"level": "info", "message": "storeys ok"}]}, b"")
            if op == "job.artifacts":
                return ({"ok": True, "artifacts": [{"name": "Fortress.storeys.dmm", "bytes": 42}]}, b"")
            return ({"ok": False, "error": "unexpected op"}, b"")

        with MockRm01Server(ok_handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, out, err = _run_cli([
                "--state-dir", self.state_dir,
                "jobs",
                "--manifest", manifest_path,
                "--workload", self.MANIFEST_WORKLOAD_ALT,
                "--target-peer", "laptop",
                "--poll-interval", "0.01",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_OK, err)
            parsed = json.loads(out)
            self.assertEqual(parsed["mode"], "remote")
            self.assertEqual(parsed["state"], "succeeded")
            self.assertEqual(parsed["artifacts"][0]["name"], "Fortress.storeys.dmm")
            self.assertEqual(calls, ["job.submit", "job.status", "job.logs", "job.artifacts"])

        # 2. Remote terminal failure must NOT fall back to local runner.
        def fail_handler(header: dict[str, Any], _payload: bytes) -> tuple[dict[str, Any], bytes]:
            op = header["op"]
            if op == "job.submit":
                return ({"ok": True, "job": {"job_id": "job-j2", "state": "queued"}}, b"")
            if op == "job.status":
                return ({"ok": True, "job": {"job_id": "job-j2", "state": "failed", "exit_code": 2}}, b"")
            return ({"ok": True}, b"")

        with MockRm01Server(fail_handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            code, out, err = _run_cli([
                "--state-dir", self.state_dir,
                "jobs",
                "--manifest", manifest_path,
                "--workload", self.MANIFEST_WORKLOAD_DM,
                "--local-fallback",
                "--poll-interval", "0.01",
            ], module=mod)
            self.assertEqual(code, mod.EXIT_PROTOCOL, err)
            cli_fail = json.loads(out)
            self.assertEqual(cli_fail["mode"], "remote")
            self.assertEqual(cli_fail["state"], "failed")
            self.assertFalse(cli_fail["ok"])

        with MockRm01Server(fail_handler) as srv:
            _write_ipc_state(self.state_dir, srv.port, schema=mod.IPC_SCHEMA)
            client = mod.RigmeshRm01Client.from_state_dir(self.state_dir, timeout=2.0)
            ran_local = False

            def boom_runner(_argv: list[str], _spec: dict[str, Any], _t: int) -> dict[str, Any]:
                nonlocal ran_local
                ran_local = True
                return {"exit_code": 0}

            res = mod.run_job_dispatch(
                client=client,
                manifest_path=manifest_path,
                workload_id=self.MANIFEST_WORKLOAD_DM,
                local_fallback=True,
                local_runner=boom_runner,
                poll_interval=0.01,
            )
            self.assertFalse(ran_local)
            self.assertEqual(res["mode"], "remote")
            self.assertEqual(res["state"], "failed")
            self.assertFalse(res["ok"])

        # 3. Offline node triggers clean local-fallback when enabled, exit 2 otherwise.
        offline_client = mod.RigmeshRm01Client("127.0.0.1", _unused_loopback_port(), TEST_TOKEN, timeout=0.5)
        captured_argv: list[str] = []

        def fake_local(argv: list[str], _spec: dict[str, Any], _t: int) -> dict[str, Any]:
            captured_argv.extend(argv)
            return {"exit_code": 0, "timed_out": False, "stdout": "ok", "stderr": ""}

        fallback_res = mod.run_job_dispatch(
            client=offline_client,
            manifest_path=manifest_path,
            workload_id=self.MANIFEST_WORKLOAD_DM_CI,
            local_fallback=True,
            local_runner=fake_local,
        )
        self.assertEqual(fallback_res["mode"], "local-fallback")
        self.assertTrue(fallback_res["ok"])
        self.assertEqual(captured_argv, ["node", "tools/build/build.js", "dm", "-DCIBUILDING"])
        self.assertIsNotNone(fallback_res["fallback_reason"])

        with self.assertRaises(mod.MeshOfflineError):
            mod.run_job_dispatch(
                client=None,
                manifest_path=manifest_path,
                workload_id=self.MANIFEST_WORKLOAD_DM,
                local_fallback=False,
            )

        # 4. Connection loss after job.submit acceptance must NOT trigger local fallback.
        class DropAfterSubmitClient:
            def request(self, op: str, _extra: dict[str, Any]) -> Any:
                if op == "job.submit":
                    return mod.IpcFrame({"ok": True, "job": {"job_id": "accepted-99", "state": "queued"}})
                raise mod.MeshOfflineError("socket dropped during poll")

        ran_after_accept = False

        def never_run(_argv: list[str], _spec: dict[str, Any], _t: int) -> dict[str, Any]:
            nonlocal ran_after_accept
            ran_after_accept = True
            return {"exit_code": 0}

        with self.assertRaisesRegex(mod.ProtocolError, "accepted-99"):
            mod.run_job_dispatch(
                client=DropAfterSubmitClient(),  # type: ignore[arg-type]
                manifest_path=manifest_path,
                workload_id=self.MANIFEST_WORKLOAD_DM,
                local_fallback=True,
                local_runner=never_run,
                poll_interval=0.0,
            )
        self.assertFalse(ran_after_accept)

        # 5. Non-finite poll_interval and non-string param type produce ValidationRefusalError.
        with self.assertRaises(mod.ValidationRefusalError):
            mod.run_job_dispatch(
                client=None,
                manifest_path=manifest_path,
                workload_id=self.MANIFEST_WORKLOAD_DM,
                local_fallback=True,
                poll_interval=float("nan"),
            )
        bad_type_manifest = os.path.join(self.base, "bad_type.manifest.json")
        with open(bad_type_manifest, "w", encoding="utf-8") as fh:
            json.dump({
                "schema": mod.JOBS_MANIFEST_SCHEMA,
                "workloads": [{
                    "workload_id": "bad.type",
                    "argv": ["node", "-v"],
                    "allowed_params": {"flag": {"flag": "--flag", "type": []}},
                }],
            }, fh)
        with self.assertRaises(mod.ValidationRefusalError):
            mod.load_jobs_manifest(bad_type_manifest)

        # 6. Missing executable in _run_local_argv returns structured failure instead of raising OSError.
        missing_res = mod._run_local_argv(
            ["civ13-nonexistent-binary-xyz"],
            {"cwd": None, "env_overrides": {}},
            5,
        )
        self.assertEqual(missing_res["exit_code"], -1)
        self.assertFalse(missing_res["timed_out"])
        self.assertIn("local execution failed", missing_res["stderr"])

    def test_configure_project_parameterization(self) -> None:
        from unittest import mock

        mod = self.rbs
        saved = mod.get_project_config()

        def _restore() -> None:
            mod.configure_project(
                default_project=saved.default_project,
                allowed_projects=saved.allowed_projects,
                status_schema=saved.status_schema,
                state_dir_env_var=saved.state_dir_env_var,
                job_temp_prefix=saved.job_temp_prefix,
                default_jobs_manifest_path=saved.default_jobs_manifest_path,
                artifacts_scope=saved.artifacts_scope,
            )

        self.addCleanup(_restore)

        cfg = mod.configure_project(
            default_project="pocket-stronghold-13",
            allowed_projects=("pocket-stronghold-13",),
            status_schema="ps13.rigmesh.status.v1",
            state_dir_env_var="PS13_RIGMESH_STATE_DIR",
            job_temp_prefix="ps13-rigmesh-job-",
        )
        self.assertEqual(cfg.default_project, "pocket-stronghold-13")
        self.assertEqual(cfg.allowed_projects, frozenset({"pocket-stronghold-13"}))
        self.assertEqual(mod.STATUS_SCHEMA, "ps13.rigmesh.status.v1")
        self.assertEqual(mod.JOB_TEMP_PREFIX, "ps13-rigmesh-job-")

        code, out, err = _run_cli(["--dry-run", "delegate", "--target", "dm"], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        self.assertEqual(json.loads(out)["request"]["project"], "pocket-stronghold-13")

        code, _, _ = _run_cli(["--dry-run", "delegate", "--project", "kepler-station", "--target", "dm"], module=mod)
        self.assertEqual(code, mod.EXIT_REFUSED)

        code, out, err = _run_cli(["--dry-run", "status"], module=mod)
        self.assertEqual(code, mod.EXIT_OK, err)
        self.assertEqual(json.loads(out)["schema"], "ps13.rigmesh.status.v1")

        # Verify configured state_dir_env_var is picked up by _build_parser().
        with mock.patch.dict(os.environ, {"PS13_RIGMESH_STATE_DIR": self.state_dir}, clear=False):
            parser = mod._build_parser()
            ns = parser.parse_args(["status"])
            self.assertEqual(ns.state_dir, self.state_dir)

        # Invalid configuration values are refused cleanly.
        with self.assertRaises(mod.ValidationRefusalError):
            mod.configure_project(default_project="kepler-station", allowed_projects=("pocket-stronghold-13",))
        with self.assertRaises(mod.ValidationRefusalError):
            mod.configure_project(allowed_projects=())
        with self.assertRaises(mod.ValidationRefusalError):
            mod.configure_project(state_dir_env_var="1BAD-VAR")
        with self.assertRaises(mod.ValidationRefusalError):
            mod.configure_project(job_temp_prefix="../escape-")


if __name__ == "__main__":
    unittest.main()
