#!/usr/bin/env python3
"""Verify tamper-evident civ13-core gameplay recording evidence bundles.

Checks manifest.json schema, stream.jsonl hash-chain continuity (SHA-256 or MD5),
monotonic sequence numbers and world_time, exact frame/event/anomaly counts, and
reports a structured JSON verdict.

Usage:
    python3 tools/recording/verify_bundle.py <bundle_dir>
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
from typing import Any

EXPECTED_SCHEMA = "civ13.core.recording.v1"
SUPPORTED_ALGS = ("sha256", "md5")


def _extract_raw_json_field(line: str, key: str) -> str | None:
    """Extract the exact raw JSON value substring for top-level key in a JSON object line.

    This preserves BYOND's exact json_encode(payload) serialization (float formatting,
    key order, escaping) so hash verification matches byte-for-byte across DM and Python.
    """
    n = len(line)
    i = 0
    while i < n and line[i].isspace():
        i += 1
    if i >= n or line[i] != "{":
        return None
    i += 1
    while i < n:
        while i < n and (line[i].isspace() or line[i] == ","):
            i += 1
        if i >= n or line[i] == "}":
            return None
        if line[i] != '"':
            return None
        # Parse key string
        k_start = i + 1
        i += 1
        while i < n:
            ch = line[i]
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                break
            i += 1
        if i >= n:
            return None
        k_val = json.loads(line[k_start - 1 : i + 1])
        i += 1
        while i < n and line[i].isspace():
            i += 1
        if i >= n or line[i] != ":":
            return None
        i += 1
        while i < n and line[i].isspace():
            i += 1
        v_start = i
        if i >= n:
            return None
        ch = line[i]
        if ch in "{[":
            depth = 0
            in_str = False
            while i < n:
                c = line[i]
                if in_str:
                    if c == "\\":
                        i += 2
                        continue
                    if c == '"':
                        in_str = False
                else:
                    if c == '"':
                        in_str = True
                    elif c in "{[":
                        depth += 1
                    elif c in "}]":
                        depth -= 1
                        if depth == 0:
                            i += 1
                            break
                i += 1
        elif ch == '"':
            i += 1
            while i < n:
                c = line[i]
                if c == "\\":
                    i += 2
                    continue
                if c == '"':
                    i += 1
                    break
                i += 1
        else:
            while i < n and line[i] not in ",}":
                i += 1
            while i > v_start and line[i - 1].isspace():
                i -= 1
        if k_val == key:
            return line[v_start:i]
    return None


def _hash_text(alg: str, text: str) -> str:
    h = hashlib.sha256() if alg == "sha256" else hashlib.md5()
    h.update(text.encode("utf-8"))
    return h.hexdigest()


def verify_bundle(bundle_dir: Path) -> dict[str, Any]:
    errors: list[str] = []
    anomalies: list[dict[str, Any]] = []
    manifest_path = bundle_dir / "manifest.json"
    if not manifest_path.is_file():
        return {"ok": False, "verified": False, "errors": [f"missing manifest.json in {bundle_dir}"]}

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return {"ok": False, "verified": False, "errors": [f"invalid manifest.json: {exc}"]}

    if not isinstance(manifest, dict):
        return {"ok": False, "verified": False, "errors": ["manifest.json root must be an object"]}

    if manifest.get("schema") != EXPECTED_SCHEMA:
        errors.append(f"unexpected schema: {manifest.get('schema')!r}")

    alg = manifest.get("hash_algorithm")
    if alg not in SUPPORTED_ALGS:
        errors.append(f"unsupported hash_algorithm: {alg!r}")
        alg = "sha256"

    stream_name = manifest.get("stream_file") or "stream.jsonl"
    stream_path = bundle_dir / stream_name
    if not stream_path.is_file():
        errors.append(f"missing stream file: {stream_name}")
        return {
            "ok": False,
            "verified": False,
            "id": manifest.get("id"),
            "algorithm": alg,
            "errors": errors,
        }

    expected_prev = str(manifest.get("genesis_hash") or "")
    expected_seq = 0
    last_wt: float | None = None
    frames = 0
    events = 0

    for lineno, raw_line in enumerate(stream_path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw_line.strip()
        if not line:
            continue
        try:
            rec = json.loads(line)
        except json.JSONDecodeError as exc:
            errors.append(f"line {lineno}: invalid JSON ({exc})")
            continue
        if not isinstance(rec, dict):
            errors.append(f"line {lineno}: record must be an object")
            continue

        expected_seq += 1
        seq = rec.get("seq")
        kind = rec.get("kind")
        wt = rec.get("world_time")
        rt = rec.get("realtime")
        prev_hash = rec.get("prev_hash")
        rec_hash = rec.get("hash")

        if seq != expected_seq:
            errors.append(f"line {lineno}: expected seq {expected_seq}, got {seq}")
        if prev_hash != expected_prev:
            errors.append(f"line {lineno}: prev_hash mismatch (expected {expected_prev}, got {prev_hash})")
        if isinstance(wt, (int, float)):
            if last_wt is not None and wt < last_wt:
                errors.append(f"line {lineno}: non-monotonic world_time ({wt} < {last_wt})")
            last_wt = wt
        else:
            errors.append(f"line {lineno}: missing numeric world_time")

        raw_payload = _extract_raw_json_field(line, "payload")
        if raw_payload is None:
            raw_payload = json.dumps(rec.get("payload", {}), separators=(",", ":"))
        wt_str = str(wt) if not isinstance(wt, float) or not wt.is_integer() else str(int(wt))
        rt_str = str(rt) if not isinstance(rt, float) or not rt.is_integer() else str(int(rt))
        canonical = f"{seq}|{kind}|{wt_str}|{rt_str}|{prev_hash}|{raw_payload}"
        computed = _hash_text(alg, canonical)
        if computed != rec_hash:
            errors.append(f"line {lineno}: hash mismatch (computed {computed}, recorded {rec_hash})")
        expected_prev = str(rec_hash or "")

        if kind == "frame":
            frames += 1
        elif kind == "event":
            events += 1
            payload = rec.get("payload")
            if isinstance(payload, dict) and payload.get("category") == "anomaly":
                anomalies.append({
                    "seq": seq,
                    "world_time": wt,
                    "actor": payload.get("actor"),
                    "data": payload.get("data"),
                })

    if expected_prev != manifest.get("head_hash"):
        errors.append(f"head_hash mismatch: stream ended at {expected_prev!r}, manifest says {manifest.get('head_hash')!r}")
    if manifest.get("seq") != expected_seq:
        errors.append(f"seq count mismatch: stream has {expected_seq}, manifest says {manifest.get('seq')}")
    if manifest.get("frame_count") != frames:
        errors.append(f"frame_count mismatch: stream has {frames}, manifest says {manifest.get('frame_count')}")
    if manifest.get("event_count") != events:
        errors.append(f"event_count mismatch: stream has {events}, manifest says {manifest.get('event_count')}")
    if manifest.get("anomaly_count") != len(anomalies):
        errors.append(f"anomaly_count mismatch: stream has {len(anomalies)}, manifest says {manifest.get('anomaly_count')}")

    return {
        "ok": len(errors) == 0,
        "verified": len(errors) == 0,
        "id": manifest.get("id"),
        "mode": manifest.get("mode"),
        "target_ckey": manifest.get("target_ckey"),
        "algorithm": alg,
        "seq": expected_seq,
        "frames": frames,
        "events": events,
        "anomalies": anomalies,
        "head_hash": expected_prev,
        "errors": errors,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify a civ13-core gameplay recording evidence bundle.")
    parser.add_argument("bundle_dir", type=Path, help="Path to recording bundle directory containing manifest.json and stream.jsonl")
    args = parser.parse_args(argv)
    result = verify_bundle(args.bundle_dir)
    print(json.dumps(result, indent=2))
    return 0 if result["verified"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
