#!/usr/bin/env python3
"""Loopback-only HTTP/SQLite storage gateway for /datum/unloaded_store.

Runs out-of-process as an isolated storage subprocess bound strictly to
``127.0.0.1`` using Python 3.12+ standard library modules only. Enforces:

- Strict loopback bind (``127.0.0.1``) and per-request peer IP verification.
- Constant-time ``X-Storage-Token`` verification (>= 32 chars) on ``/objects/...``.
- URL-decoding before validating keys against ``^[a-z0-9_./-]{1,128}$`` with
  rejection of ``..``, leading ``/``, and ``\\``.
- Strict ``Content-Length`` validation before reading request bodies from sockets.
- Symlink refusal on database, WAL/SHM sidecars, and token file paths.
- Durable SQLite persistence (``journal_mode=WAL``, ``synchronous=FULL``,
  ``BEGIN IMMEDIATE``).
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import hmac
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import threading
import time
from typing import Any
from urllib.parse import unquote, urlsplit

LOOPBACK_HOST = "127.0.0.1"
DEFAULT_PORT = 8787
DEFAULT_MAX_PAYLOAD_BYTES = 131_072
HARD_MAX_PAYLOAD_BYTES = 4_194_304
MIN_TOKEN_LENGTH = 32
MAX_TOKEN_FILE_BYTES = 4_096
KEY_MAX_LENGTH = 128

KEY_RE = re.compile(r"[a-z0-9_./-]{1,128}")
CONTENT_LENGTH_RE = re.compile(r"[0-9]+")


class GatewayConfigError(ValueError):
    """Raised when startup configuration, token, or filesystem paths are invalid."""


def validate_store_key(store_key: str) -> bool:
    """Return True iff ``store_key`` matches unloaded_store_key_valid()."""
    if not isinstance(store_key, str):
        return False
    if not store_key or len(store_key) > KEY_MAX_LENGTH:
        return False
    if store_key.startswith("/"):
        return False
    if ".." in store_key or "\\" in store_key:
        return False
    return KEY_RE.fullmatch(store_key) is not None


def reject_symlinks(path: str | os.PathLike[str], *, check_wal_sidecars: bool = False) -> Path:
    """Refuse symlinks along ``path`` (and SQLite WAL/SHM sidecars when requested)."""
    raw = os.fspath(path)
    if not isinstance(raw, str) or not raw or "\x00" in raw:
        raise GatewayConfigError("Filesystem path must not be empty or contain NUL bytes.")
    if raw == ":memory:" or raw.startswith("file:"):
        raise GatewayConfigError("Database path must be a regular filesystem path.")

    candidate = Path(raw)
    cur = candidate
    while True:
        if os.path.islink(cur):
            raise GatewayConfigError(f"Refusing symlink path component: {cur}")
        parent = cur.parent
        if parent == cur:
            break
        cur = parent

    if check_wal_sidecars:
        for suffix in ("-wal", "-shm", "-journal"):
            sidecar = f"{raw}{suffix}"
            if os.path.islink(sidecar):
                raise GatewayConfigError(f"Refusing symlinked SQLite sidecar: {sidecar}")

    return candidate


def _read_token_file(token_path: Path) -> str:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_BINARY", 0)
    try:
        fd = os.open(os.fspath(token_path), flags)
    except OSError as exc:
        raise GatewayConfigError(f"Unable to open token file safely: {exc}") from exc

    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise GatewayConfigError("Token file must be a regular file.")
        if st.st_size > MAX_TOKEN_FILE_BYTES:
            raise GatewayConfigError("Token file exceeds maximum allowed size.")
        chunks: list[bytes] = []
        total = 0
        while True:
            chunk = os.read(fd, 4096)
            if not chunk:
                break
            total += len(chunk)
            if total > MAX_TOKEN_FILE_BYTES:
                raise GatewayConfigError("Token file exceeds maximum allowed size.")
            chunks.append(chunk)
    finally:
        os.close(fd)

    try:
        return b"".join(chunks).decode("utf-8")
    except UnicodeDecodeError as exc:
        raise GatewayConfigError("Token file must be valid UTF-8.") from exc


def load_token(
    token: str | None = None,
    token_file: str | os.PathLike[str] | None = None,
) -> str:
    """Load and validate a storage token (>= 32 chars, no control chars)."""
    if token is not None and token_file is not None:
        raise GatewayConfigError("Specify either token or token_file, not both.")
    if token is None and token_file is None:
        raise GatewayConfigError("Either token or token_file is required.")

    if token_file is not None:
        path = reject_symlinks(token_file)
        if not os.path.lexists(path):
            raise GatewayConfigError("Token file does not exist.")
        raw_token = _read_token_file(path)
    else:
        raw_token = token or ""

    cleaned = raw_token.strip()
    if len(cleaned) < MIN_TOKEN_LENGTH:
        raise GatewayConfigError(
            f"Storage token must be at least {MIN_TOKEN_LENGTH} characters."
        )
    if any(ch in cleaned for ch in ("\r", "\n", "\x00")):
        raise GatewayConfigError("Storage token must not contain control characters.")
    return cleaned


@dataclass(frozen=True, slots=True)
class GatewayConfig:
    db_path: Path
    token: str
    host: str = LOOPBACK_HOST
    port: int = DEFAULT_PORT
    max_payload_bytes: int = DEFAULT_MAX_PAYLOAD_BYTES

    def __post_init__(self) -> None:
        if self.host != LOOPBACK_HOST:
            raise GatewayConfigError(
                f"Refusing non-loopback host '{self.host}'; only {LOOPBACK_HOST} is allowed."
            )
        if not isinstance(self.port, int) or isinstance(self.port, bool) or not (0 <= self.port <= 65535):
            raise GatewayConfigError("Port must be an integer between 0 and 65535.")
        if (
            not isinstance(self.max_payload_bytes, int)
            or isinstance(self.max_payload_bytes, bool)
            or not (1 <= self.max_payload_bytes <= HARD_MAX_PAYLOAD_BYTES)
        ):
            raise GatewayConfigError(
                f"max_payload_bytes must be an integer between 1 and {HARD_MAX_PAYLOAD_BYTES}."
            )
        if not isinstance(self.token, str) or len(self.token) < MIN_TOKEN_LENGTH:
            raise GatewayConfigError(
                f"Storage token must be at least {MIN_TOKEN_LENGTH} characters."
            )
        reject_symlinks(self.db_path, check_wal_sidecars=True)
        if os.path.isdir(self.db_path):
            raise GatewayConfigError("Database path must not be a directory.")


class ObjectStoreDB:
    """Thread-safe SQLite store configured with WAL mode and FULL synchronous durability."""

    def __init__(self, db_path: Path) -> None:
        reject_symlinks(db_path, check_wal_sidecars=True)
        parent = db_path.parent
        if parent and str(parent) != ".":
            parent.mkdir(parents=True, exist_ok=True)
        reject_symlinks(db_path, check_wal_sidecars=True)
        if os.path.isdir(db_path):
            raise GatewayConfigError("Database path must not be a directory.")

        self._lock = threading.Lock()
        self._closed = False
        self._conn = sqlite3.connect(
            os.fspath(db_path),
            isolation_level=None,
            check_same_thread=False,
        )
        try:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute("PRAGMA synchronous=FULL;")
            self._conn.execute("PRAGMA busy_timeout=5000;")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS unloaded_objects (
                    store_key TEXT PRIMARY KEY NOT NULL,
                    payload_json TEXT NOT NULL,
                    payload_bytes INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                ) WITHOUT ROWID;
                """
            )
        except Exception:
            self._conn.close()
            raise

    def put_object(self, key: str, payload_json: str, payload_bytes: int) -> None:
        now_ns = time.time_ns()
        with self._lock:
            self._ensure_open()
            self._conn.execute("BEGIN IMMEDIATE;")
            try:
                self._conn.execute(
                    """
                    INSERT INTO unloaded_objects (store_key, payload_json, payload_bytes, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(store_key) DO UPDATE SET
                        payload_json = excluded.payload_json,
                        payload_bytes = excluded.payload_bytes,
                        updated_at = excluded.updated_at;
                    """,
                    (key, payload_json, payload_bytes, now_ns),
                )
                self._conn.execute("COMMIT;")
            except Exception:
                self._safe_rollback()
                raise

    def get_object(self, key: str) -> str | None:
        with self._lock:
            self._ensure_open()
            cur = self._conn.execute(
                "SELECT payload_json FROM unloaded_objects WHERE store_key = ?;",
                (key,),
            )
            row = cur.fetchone()
            return row[0] if row is not None else None

    def delete_object(self, key: str) -> bool:
        with self._lock:
            self._ensure_open()
            self._conn.execute("BEGIN IMMEDIATE;")
            try:
                cur = self._conn.execute(
                    "DELETE FROM unloaded_objects WHERE store_key = ?;",
                    (key,),
                )
                deleted = cur.rowcount > 0
                self._conn.execute("COMMIT;")
                return deleted
            except Exception:
                self._safe_rollback()
                raise

    def close(self) -> None:
        with self._lock:
            if not self._closed:
                self._closed = True
                self._conn.close()

    def _ensure_open(self) -> None:
        if self._closed:
            raise RuntimeError("ObjectStoreDB is closed.")

    def _safe_rollback(self) -> None:
        if self._conn.in_transaction:
            try:
                self._conn.execute("ROLLBACK;")
            except sqlite3.Error:
                pass


class UnloadedStoreRequestHandler(BaseHTTPRequestHandler):
    """HTTP handler implementing /health and /objects/<key> routes."""

    server_version = "UnloadedStoreGateway/1.0"
    sys_version = ""

    def log_message(self, format: str, *args: Any) -> None:
        # Never log request lines, headers, tokens, or payloads.
        return

    def do_GET(self) -> None:
        self._handle_request("GET")

    def do_PUT(self) -> None:
        self._handle_request("PUT")

    def do_DELETE(self) -> None:
        self._handle_request("DELETE")

    def do_POST(self) -> None:
        self._handle_request("POST")

    def do_PATCH(self) -> None:
        self._handle_request("PATCH")

    def do_HEAD(self) -> None:
        self._handle_request("HEAD")

    def _send_json(self, status: int, body: dict[str, Any], *, close: bool = False) -> None:
        encoded = json.dumps(body, separators=(",", ":")).encode("utf-8")
        if close:
            self.close_connection = True
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        if close:
            self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(encoded)

    def _check_loopback_peer(self) -> bool:
        peer_ip = self.client_address[0] if self.client_address else ""
        if peer_ip != LOOPBACK_HOST:
            self._send_json(
                HTTPStatus.FORBIDDEN,
                {"ok": False, "error": "forbidden"},
                close=True,
            )
            return False
        return True

    def _check_storage_token(self) -> bool:
        provided = self.headers.get("X-Storage-Token")
        if not isinstance(provided, str):
            self._send_json(
                HTTPStatus.UNAUTHORIZED,
                {"ok": False, "error": "unauthorized"},
                close=True,
            )
            return False
        expected = self.server.config.token
        if not hmac.compare_digest(provided.encode("utf-8"), expected.encode("utf-8")):
            self._send_json(
                HTTPStatus.UNAUTHORIZED,
                {"ok": False, "error": "unauthorized"},
                close=True,
            )
            return False
        return True

    def _extract_object_key(self) -> str | None:
        raw_suffix = self.path[len("/objects/"):]
        if "?" in raw_suffix or "#" in raw_suffix:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_key"},
                close=True,
            )
            return None
        decoded = unquote(raw_suffix)
        if not validate_store_key(decoded):
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_key"},
                close=True,
            )
            return None
        return decoded

    def _handle_request(self, method: str) -> None:
        if not self._check_loopback_peer():
            return

        parsed_path = urlsplit(self.path).path
        if parsed_path == "/health":
            if method != "GET":
                self._send_json(
                    HTTPStatus.METHOD_NOT_ALLOWED,
                    {"ok": False, "error": "method_not_allowed"},
                    close=True,
                )
                return
            self._send_json(
                HTTPStatus.OK,
                {"ok": True, "service": "unloaded_store_gateway"},
            )
            return

        if not self.path.startswith("/objects/"):
            self._send_json(
                HTTPStatus.NOT_FOUND,
                {"ok": False, "error": "not_found"},
                close=True,
            )
            return

        if not self._check_storage_token():
            return

        store_key = self._extract_object_key()
        if store_key is None:
            return

        if method == "GET":
            payload_json = self.server.store.get_object(store_key)
            if payload_json is None:
                self._send_json(
                    HTTPStatus.NOT_FOUND,
                    {"ok": False, "error": "not_found"},
                )
                return
            self._send_json(
                HTTPStatus.OK,
                {"ok": True, "key": store_key, "payload_json": payload_json},
            )
            return

        if method == "PUT":
            self._handle_put(store_key)
            return

        if method == "DELETE":
            deleted = self.server.store.delete_object(store_key)
            self._send_json(
                HTTPStatus.OK,
                {"ok": True, "deleted": deleted},
            )
            return

        self._send_json(
            HTTPStatus.METHOD_NOT_ALLOWED,
            {"ok": False, "error": "method_not_allowed"},
            close=True,
        )

    def _handle_put(self, store_key: str) -> None:
        raw_cl = self.headers.get("Content-Length")
        if raw_cl is None or not isinstance(raw_cl, str):
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_content_length"},
                close=True,
            )
            return

        stripped_cl = raw_cl.strip()
        if CONTENT_LENGTH_RE.fullmatch(stripped_cl) is None:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_content_length"},
                close=True,
            )
            return

        content_length = int(stripped_cl)
        if content_length > self.server.config.max_payload_bytes:
            self._send_json(
                HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                {"ok": False, "error": "payload_too_large"},
                close=True,
            )
            return

        if content_length == 0:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_json"},
                close=True,
            )
            return

        raw_body = self.rfile.read(content_length)
        if len(raw_body) != content_length:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "incomplete_body"},
                close=True,
            )
            return

        try:
            payload_text = raw_body.decode("utf-8")
        except UnicodeDecodeError:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_utf8"},
                close=True,
            )
            return

        try:
            json.loads(payload_text)
        except json.JSONDecodeError:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"ok": False, "error": "invalid_json"},
                close=True,
            )
            return

        self.server.store.put_object(store_key, payload_text, len(raw_body))
        self._send_json(
            HTTPStatus.OK,
            {"ok": True, "key": store_key, "bytes": len(raw_body)},
        )


class UnloadedStoreGatewayServer(ThreadingHTTPServer):
    """Loopback ThreadingHTTPServer paired with an ObjectStoreDB."""

    daemon_threads = True
    allow_reuse_address = os.name != "nt"

    def __init__(self, config: GatewayConfig, store: ObjectStoreDB) -> None:
        if config.host != LOOPBACK_HOST:
            raise GatewayConfigError(
                f"Refusing non-loopback host '{config.host}'; only {LOOPBACK_HOST} is allowed."
            )
        self.config = config
        self.store = store
        super().__init__((config.host, config.port), UnloadedStoreRequestHandler)

    def server_close(self) -> None:
        try:
            super().server_close()
        finally:
            self.store.close()


def create_gateway_server(
    db_path: str | os.PathLike[str],
    *,
    host: str = LOOPBACK_HOST,
    port: int = 0,
    token: str | None = None,
    token_file: str | os.PathLike[str] | None = None,
    max_payload_bytes: int = DEFAULT_MAX_PAYLOAD_BYTES,
) -> UnloadedStoreGatewayServer:
    """Validate configuration, initialize SQLite WAL storage, and bind loopback HTTP server."""
    if host != LOOPBACK_HOST:
        raise GatewayConfigError(
            f"Refusing non-loopback host '{host}'; only {LOOPBACK_HOST} is allowed."
        )
    validated_db = reject_symlinks(db_path, check_wal_sidecars=True)
    validated_token = load_token(token=token, token_file=token_file)
    config = GatewayConfig(
        db_path=validated_db,
        token=validated_token,
        host=host,
        port=port,
        max_payload_bytes=max_payload_bytes,
    )
    store = ObjectStoreDB(config.db_path)
    try:
        return UnloadedStoreGatewayServer(config, store)
    except Exception:
        store.close()
        raise


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Loopback-only HTTP/SQLite storage gateway for /datum/unloaded_store.",
    )
    parser.add_argument("--db", required=True, help="Path to SQLite database file.")
    parser.add_argument(
        "--host",
        default=LOOPBACK_HOST,
        help=f"Bind address (must be {LOOPBACK_HOST}).",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=DEFAULT_PORT,
        help=f"Loopback TCP port (0 for ephemeral, default {DEFAULT_PORT}).",
    )
    token_group = parser.add_mutually_exclusive_group(required=True)
    token_group.add_argument("--token-file", help="Path to UTF-8 file holding the storage token.")
    token_group.add_argument("--token", help="Storage token string (>= 32 chars).")
    parser.add_argument(
        "--max-payload-bytes",
        type=int,
        default=DEFAULT_MAX_PAYLOAD_BYTES,
        help=f"Maximum JSON payload size in bytes (1..{HARD_MAX_PAYLOAD_BYTES}, default {DEFAULT_MAX_PAYLOAD_BYTES}).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    try:
        server = create_gateway_server(
            args.db,
            host=args.host,
            port=args.port,
            token=args.token,
            token_file=args.token_file,
            max_payload_bytes=args.max_payload_bytes,
        )
    except GatewayConfigError as exc:
        print(json.dumps({"ok": False, "error": str(exc)}), file=sys.stderr, flush=True)
        return 2

    ready_msg = {
        "ok": True,
        "service": "unloaded_store_gateway",
        "host": server.config.host,
        "port": server.server_port,
    }
    print(json.dumps(ready_msg, separators=(",", ":")), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
