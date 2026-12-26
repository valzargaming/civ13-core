"""Black-box acceptance & regression tests for tools/storage/unloaded_store_gateway.py."""

import http.client
import json
import os
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

GATEWAY = Path(__file__).resolve().parent / "unloaded_store_gateway.py"
VALID_TOKEN = "0123456789abcdef0123456789abcdef"


def _free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def _detect_cli_flags(gateway_path=None):
    target = Path(gateway_path) if gateway_path is not None else GATEWAY
    proc = subprocess.run(
        [sys.executable, str(target), "--help"],
        capture_output=True,
        text=True,
        timeout=10,
    )
    help_text = (proc.stdout or "") + "\n" + (proc.stderr or "")
    db_flag = "--db"
    if "--db-path" in help_text and "--db " not in help_text and "--db," not in help_text:
        db_flag = "--db-path"
    return {"db": db_flag}


class GatewayProcess:
    def __init__(
        self,
        db_path,
        token=VALID_TOKEN,
        token_file=None,
        host="127.0.0.1",
        max_payload_bytes=131072,
        gateway_path=None,
    ):
        self.port = _free_port()
        self.db_path = Path(db_path)
        self.host = host
        target = Path(gateway_path) if gateway_path is not None else GATEWAY
        flags = _detect_cli_flags(target)
        cmd = [
            sys.executable,
            str(target),
            "--host",
            host,
            "--port",
            str(self.port),
            flags["db"],
            str(self.db_path),
            "--max-payload-bytes",
            str(max_payload_bytes),
        ]
        if token_file is not None:
            cmd.extend(["--token-file", str(token_file)])
        else:
            cmd.extend(["--token", token])
        self._stdout_file = tempfile.TemporaryFile(mode="w+t", encoding="utf-8")
        self._stderr_file = tempfile.TemporaryFile(mode="w+t", encoding="utf-8")
        self.proc = subprocess.Popen(
            cmd,
            stdout=self._stdout_file,
            stderr=self._stderr_file,
        )

    def wait_ready(self, timeout=10.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(
                    f"Gateway exited prematurely ({self.proc.returncode}): {self.logs()}"
                )
            try:
                conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=1.0)
                conn.request("GET", "/health")
                resp = conn.getresponse()
                body = resp.read()
                conn.close()
                if resp.status == 200:
                    return json.loads(body.decode("utf-8"))
            except OSError:
                time.sleep(0.05)
        raise TimeoutError(f"Gateway did not become ready on port {self.port}: {self.logs()}")

    def logs(self):
        self._stdout_file.seek(0)
        self._stderr_file.seek(0)
        return self._stdout_file.read() + "\n" + self._stderr_file.read()

    def close(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)
        logs = self.logs()
        self._stdout_file.close()
        self._stderr_file.close()
        return logs


class UnloadedStoreGatewayTests(unittest.TestCase):
    GATEWAY_PATH = None

    def _gateway_path(self):
        return Path(self.GATEWAY_PATH) if self.GATEWAY_PATH is not None else GATEWAY

    def _request(self, port, method, path, body=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5.0)
        try:
            conn.request(method, path, body=body, headers=headers or {})
            resp = conn.getresponse()
            raw = resp.read().decode("utf-8")
            return resp.status, json.loads(raw)
        finally:
            conn.close()

    def test_refuses_non_loopback_host_and_short_tokens(self):
        gateway_path = self._gateway_path()
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "store.sqlite3"
            flags = _detect_cli_flags(gateway_path)
            for bad_host in ("0.0.0.0", "192.168.1.50", "localhost.example"):
                res = subprocess.run(
                    [
                        sys.executable,
                        str(gateway_path),
                        "--host",
                        bad_host,
                        "--port",
                        str(_free_port()),
                        flags["db"],
                        str(db_path),
                        "--token",
                        VALID_TOKEN,
                    ],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertNotEqual(res.returncode, 0, f"Expected refusal for host {bad_host}")

            short_tok = "short_token"
            res_short = subprocess.run(
                [
                    sys.executable,
                    str(gateway_path),
                    "--host",
                    "127.0.0.1",
                    "--port",
                    str(_free_port()),
                    flags["db"],
                    str(db_path),
                    "--token",
                    short_tok,
                ],
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertNotEqual(res_short.returncode, 0, "Expected refusal for <32 char token")

            tok_file = Path(tmp) / "short.txt"
            tok_file.write_text(short_tok + "\n", encoding="utf-8")
            res_file = subprocess.run(
                [
                    sys.executable,
                    str(gateway_path),
                    "--host",
                    "127.0.0.1",
                    "--port",
                    str(_free_port()),
                    flags["db"],
                    str(db_path),
                    "--token-file",
                    str(tok_file),
                ],
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertNotEqual(res_file.returncode, 0, "Expected refusal for <32 char token-file")

    def test_symlink_refusal_for_db_and_token_file(self):
        gateway_path = self._gateway_path()
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            target = tmp_path / "real.txt"
            target.write_text(VALID_TOKEN, encoding="utf-8")
            link_tok = tmp_path / "link-token.txt"
            link_db = tmp_path / "link-store.sqlite3"
            real_db = tmp_path / "real.sqlite3"
            real_db.write_bytes(b"")
            try:
                os.symlink(target, link_tok)
                os.symlink(real_db, link_db)
            except (OSError, NotImplementedError) as exc:
                self.skipTest(f"Symlinks unavailable in test environment: {exc}")

            flags = _detect_cli_flags(gateway_path)
            res_tok = subprocess.run(
                [
                    sys.executable,
                    str(gateway_path),
                    "--host",
                    "127.0.0.1",
                    "--port",
                    str(_free_port()),
                    flags["db"],
                    str(real_db),
                    "--token-file",
                    str(link_tok),
                ],
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertNotEqual(res_tok.returncode, 0, "Symlink token-file must be refused")

            res_db = subprocess.run(
                [
                    sys.executable,
                    str(gateway_path),
                    "--host",
                    "127.0.0.1",
                    "--port",
                    str(_free_port()),
                    flags["db"],
                    str(link_db),
                    "--token",
                    VALID_TOKEN,
                ],
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertNotEqual(res_db.returncode, 0, "Symlink db path must be refused")

    def test_auth_keys_roundtrip_and_wal_persistence(self):
        gateway_path = self._gateway_path()
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            db_path = tmp_path / "unloaded.sqlite3"
            tok_path = tmp_path / "token.txt"
            tok_path.write_text(VALID_TOKEN + "\n", encoding="utf-8")

            gw = GatewayProcess(
                db_path,
                token_file=tok_path,
                max_payload_bytes=512,
                gateway_path=gateway_path,
            )
            try:
                health = gw.wait_ready()
                self.assertEqual(health, {"ok": True, "service": "unloaded_store_gateway"})

                # Missing / wrong X-Storage-Token -> 401
                for method in ("GET", "PUT", "DELETE"):
                    body = b'{"x":1}' if method == "PUT" else None
                    for bad_headers in ({}, {"X-Storage-Token": "wrong_" + "0" * 26}):
                        status, payload = self._request(
                            gw.port, method, "/objects/outpost%2Fsector_1.json", body=body, headers=bad_headers
                        )
                        self.assertEqual(status, 401)
                        self.assertEqual(payload, {"ok": False, "error": "unauthorized"})

                auth = {"X-Storage-Token": VALID_TOKEN, "Content-Type": "application/json"}

                # Invalid & traversal keys (including URL-encoded traversal) -> 400
                overlong = "k" * 129
                bad_paths = [
                    "/objects/",
                    "/objects/..%2Fsecret",
                    "/objects/outpost%2F..%2Fsecret.json",
                    "/objects/%2e%2e%2fsecret",
                    "/objects/%2Fabs",
                    "/objects/dir%5Cfile",
                    "/objects/UpperCase.json",
                    "/objects/with%20space.json",
                    f"/objects/{overlong}",
                ]
                for bad_path in bad_paths:
                    status, payload = self._request(gw.port, "GET", bad_path, headers=auth)
                    self.assertEqual(status, 400, f"Expected 400 for {bad_path}, got {status}: {payload}")
                    self.assertEqual(payload, {"ok": False, "error": "invalid_key"})

                # Oversized Content-Length rejected (413) BEFORE reading body
                with socket.create_connection(("127.0.0.1", gw.port), timeout=2.0) as raw_sock:
                    raw_sock.settimeout(2.0)
                    raw_sock.sendall(
                        (
                            "PUT /objects/outpost%2Foversized.json HTTP/1.1\r\n"
                            f"Host: 127.0.0.1:{gw.port}\r\n"
                            f"X-Storage-Token: {VALID_TOKEN}\r\n"
                            "Content-Type: application/json\r\n"
                            "Content-Length: 4096\r\n"
                            "Connection: close\r\n\r\n"
                        ).encode("ascii")
                    )
                    chunks = []
                    while True:
                        chunk = raw_sock.recv(4096)
                        if not chunk:
                            break
                        chunks.append(chunk)
                    raw_resp = b"".join(chunks).decode("utf-8")
                self.assertIn("413", raw_resp.splitlines()[0])
                self.assertEqual(json.loads(raw_resp.split("\r\n\r\n", 1)[1]), {"ok": False, "error": "payload_too_large"})

                # Missing/non-integer Content-Length and invalid JSON rejected with 400
                status, _ = self._request(gw.port, "PUT", "/objects/outpost%2Fbad.json", body=b"not json", headers=auth)
                self.assertEqual(status, 400)

                # PUT / GET / DELETE round-trip with URL-encoded key
                sample = '{"crate":"supply","qty":3}'
                status, put_res = self._request(
                    gw.port,
                    "PUT",
                    "/objects/outpost%2Fsector_1.json",
                    body=sample.encode("utf-8"),
                    headers=auth,
                )
                self.assertEqual(status, 200)
                self.assertEqual(put_res, {"ok": True, "key": "outpost/sector_1.json", "bytes": len(sample.encode("utf-8"))})

                status, get_res = self._request(gw.port, "GET", "/objects/outpost%2Fsector_1.json", headers=auth)
                self.assertEqual(status, 200)
                self.assertEqual(get_res, {"ok": True, "key": "outpost/sector_1.json", "payload_json": sample})

                # Persist a second key before restart
                persist_sample = '{"region":"orbital","tick":42}'
                status, _ = self._request(
                    gw.port,
                    "PUT",
                    "/objects/outpost%2Fpersist_1.json",
                    body=persist_sample.encode("utf-8"),
                    headers=auth,
                )
                self.assertEqual(status, 200)

                # DELETE existing and missing keys
                status, del_res = self._request(gw.port, "DELETE", "/objects/outpost%2Fsector_1.json", headers=auth)
                self.assertEqual(status, 200)
                self.assertEqual(del_res, {"ok": True, "deleted": True})

                status, del_miss = self._request(gw.port, "DELETE", "/objects/outpost%2Fsector_1.json", headers=auth)
                self.assertEqual(status, 200)
                self.assertEqual(del_miss, {"ok": True, "deleted": False})

                status, miss_res = self._request(gw.port, "GET", "/objects/outpost%2Fsector_1.json", headers=auth)
                self.assertEqual(status, 404)
                self.assertEqual(miss_res, {"ok": False, "error": "not_found"})
            finally:
                logs = gw.close()

            # Verify secrets & payloads were never written to logs
            self.assertNotIn(VALID_TOKEN, logs)
            self.assertNotIn("supply", logs)

            # Verify SQLite WAL mode on the persisted database
            conn = sqlite3.connect(str(db_path))
            try:
                mode = conn.execute("PRAGMA journal_mode;").fetchone()[0]
                self.assertEqual(str(mode).lower(), "wal")
            finally:
                conn.close()

            # Restart gateway against the same DB and verify persistence across restart
            gw2 = GatewayProcess(
                db_path,
                token_file=tok_path,
                max_payload_bytes=512,
                gateway_path=gateway_path,
            )
            try:
                gw2.wait_ready()
                auth = {"X-Storage-Token": VALID_TOKEN}
                status, persisted = self._request(gw2.port, "GET", "/objects/outpost%2Fpersist_1.json", headers=auth)
                self.assertEqual(status, 200)
                self.assertEqual(persisted, {"ok": True, "key": "outpost/persist_1.json", "payload_json": persist_sample})

                status, deleted = self._request(gw2.port, "GET", "/objects/outpost%2Fsector_1.json", headers=auth)
                self.assertEqual(status, 404)
                self.assertEqual(deleted, {"ok": False, "error": "not_found"})
            finally:
                gw2.close()


if __name__ == "__main__":
    unittest.main()
