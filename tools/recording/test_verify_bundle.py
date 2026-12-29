import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_bundle as vb


def _make_bundle(root: Path, alg: str = "sha256") -> Path:
    bdir = root / "rec_w_10_1"
    bdir.mkdir(parents=True, exist_ok=True)
    genesis = "0" * (64 if alg == "sha256" else 32)
    prev = genesis
    records = [
        ("frame", 10, 1000, {"center": [5, 5], "region": [1, 1, 9, 9, 1], "radius": 4, "cells": [[5, 5, 1, 2]], "gone": [], "reset": 1}),
        ("event", 12, 1002, {"category": "combat", "actor": "suspect1", "data": {"damage": 25}}),
        ("event", 15, 1005, {"category": "anomaly", "actor": "suspect1", "data": {"kind": "movement_jump", "tiles": 9}}),
    ]
    lines = []
    for seq, (kind, wt, rt, payload) in enumerate(records, start=1):
        payload_json = json.dumps(payload, separators=(",", ":"))
        canonical = f"{seq}|{kind}|{wt}|{rt}|{prev}|{payload_json}"
        h = (hashlib.sha256 if alg == "sha256" else hashlib.md5)(canonical.encode("utf-8")).hexdigest()
        rec = {"seq": seq, "kind": kind, "world_time": wt, "realtime": rt, "prev_hash": prev, "hash": h, "payload": payload}
        lines.append(json.dumps(rec, separators=(",", ":")))
        prev = h
    (bdir / "stream.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")
    manifest = {
        "schema": vb.EXPECTED_SCHEMA,
        "id": "rec_w_10_1",
        "mode": "staff",
        "target_ckey": "suspect1",
        "stream_file": "stream.jsonl",
        "hash_algorithm": alg,
        "genesis_hash": genesis,
        "head_hash": prev,
        "seq": 3,
        "frame_count": 1,
        "event_count": 2,
        "anomaly_count": 1,
        "finalized": True,
    }
    (bdir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
    return bdir


class VerifyBundleTest(unittest.TestCase):
    def test_valid_sha256_and_md5_bundles_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            for alg in ("sha256", "md5"):
                bdir = _make_bundle(Path(tmp) / alg, alg=alg)
                res = vb.verify_bundle(bdir)
                self.assertTrue(res["verified"], res)
                self.assertEqual(res["frames"], 1)
                self.assertEqual(res["events"], 2)
                self.assertEqual(len(res["anomalies"]), 1)

    def test_tampered_payload_fails_verification(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bdir = _make_bundle(Path(tmp), alg="sha256")
            stream = bdir / "stream.jsonl"
            text = stream.read_text(encoding="utf-8").replace('"damage":25', '"damage":99')
            stream.write_text(text, encoding="utf-8")
            res = vb.verify_bundle(bdir)
            self.assertFalse(res["verified"])
            self.assertTrue(any("hash mismatch" in e for e in res["errors"]))

    def test_deleted_record_breaks_head_hash_and_counts(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bdir = _make_bundle(Path(tmp), alg="sha256")
            stream = bdir / "stream.jsonl"
            lines = stream.read_text(encoding="utf-8").splitlines()
            stream.write_text("\n".join(lines[:-1]) + "\n", encoding="utf-8")
            res = vb.verify_bundle(bdir)
            self.assertFalse(res["verified"])
            self.assertTrue(any("head_hash mismatch" in e for e in res["errors"]))


if __name__ == "__main__":
    unittest.main()
