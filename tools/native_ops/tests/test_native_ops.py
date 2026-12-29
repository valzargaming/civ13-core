"""Offline tests and benchmarks for tools/native_ops (64-bit helper + 32-bit shim).

Compiles native_ops_helper with the host C compiler (enabling -DUSE_ZLIB -lz when
zlib.h is available) and exercises every opcode, invalid inputs, path traversal
rejection, CRC32 verification, DMI zTXt preservation, RGBA greyscale conversion,
and the 32-bit/native call_ext shim when available.

    python3 -m unittest discover -s tools/native_ops/tests -v
"""
from __future__ import annotations

import base64
import ctypes
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import time
import unittest
import zlib

HERE = Path(__file__).resolve().parent
SRC = HERE.parent / "src"
HELPER_SRC = SRC / "native_ops_helper.c"
SHIM_SRC = SRC / "native_ops_shim.c"
PNG_SIG = b"\x89PNG\r\n\x1a\n"


def find_c_compiler() -> str | None:
    return shutil.which(os.environ.get("CC", "cc")) or shutil.which("gcc")


def has_zlib(cc: str) -> bool:
    proc = subprocess.run(
        [cc, "-E", "-x", "c", "-"],
        input=b"#include <zlib.h>\n",
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return proc.returncode == 0


def can_compile_m32(cc: str) -> bool:
    if os.name == "nt":
        return False
    with tempfile.TemporaryDirectory() as td:
        out = Path(td) / "probe"
        proc = subprocess.run(
            [cc, "-m32", "-x", "c", "-", "-o", str(out)],
            input=b"int main(void){return 0;}\n",
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return proc.returncode == 0


def fnv1a64(data: bytes) -> str:
    h = 14695981039346656037
    for b in data:
        h ^= b
        h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


def png_chunk(ctype: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)


def make_test_dmi(
    width: int = 32,
    height: int = 32,
    *,
    with_metadata: bool = True,
    with_dmi_ztxt: bool = True,
    color_rgba: tuple[int, int, int, int] = (200, 100, 50, 180),
) -> bytes:
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    r, g, b, a = color_rgba
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # Filter None
        for x in range(width):
            raw.extend(((r + x) & 255, (g + y) & 255, b, a))
    idat = zlib.compress(bytes(raw), level=6)
    parts = [PNG_SIG, png_chunk(b"IHDR", ihdr)]
    if with_metadata:
        parts.append(png_chunk(b"tEXt", b"Software\x00TestTool 1.0"))
        parts.append(png_chunk(b"iTXt", b"Comment\x00\x00\x00\x00\x00UTF-8 note"))
        parts.append(png_chunk(b"tIME", struct.pack(">HBBBBB", 2026, 12, 26, 12, 0, 0)))
    if with_dmi_ztxt:
        desc = (
            "# BEGIN DMI\n"
            "version = 4.0\n"
            f"\twidth = {min(width, 32)}\n"
            f"\theight = {min(height, 32)}\n"
            'state = "idle"\n'
            "\tdirs = 4\n"
            "\tframes = 2\n"
            'state = "walk"\n'
            "\tdirs = 4\n"
            "\tframes = 1\n"
            "# END DMI\n"
        ).encode("utf-8")
        parts.append(png_chunk(b"zTXt", b"Description\x00\x00" + zlib.compress(desc)))
    parts.append(png_chunk(b"IDAT", idat))
    parts.append(png_chunk(b"IEND", b""))
    return b"".join(parts)


def parse_png_chunks(data: bytes) -> list[tuple[bytes, bytes, int]]:
    assert data.startswith(PNG_SIG)
    off = 8
    out = []
    while off < len(data):
        (clen,) = struct.unpack(">I", data[off:off + 4])
        ctype = data[off + 4:off + 8]
        cdata = data[off + 8:off + 8 + clen]
        (crc,) = struct.unpack(">I", data[off + 8 + clen:off + 12 + clen])
        assert (zlib.crc32(ctype + cdata) & 0xFFFFFFFF) == crc
        out.append((ctype, cdata, crc))
        off += 12 + clen
        if ctype == b"IEND":
            break
    return out


class HelperClient:
    def __init__(self, exe: Path):
        self.proc = subprocess.Popen(
            [str(exe)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
        )

    def request(self, op: str, payload: str | bytes = b"") -> bytes:
        if isinstance(payload, str):
            payload = payload.encode("utf-8")
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(op.encode("ascii") + struct.pack("<I", len(payload)) + payload)
        self.proc.stdin.flush()
        head = self.proc.stdout.read(4)
        if len(head) < 4:
            raise RuntimeError("helper exited unexpectedly")
        (n,) = struct.unpack("<I", head)
        data = self.proc.stdout.read(n)
        if len(data) != n:
            raise RuntimeError("truncated helper reply")
        return data

    def close(self) -> None:
        try:
            self.request("Q")
        except (RuntimeError, BrokenPipeError):
            pass
        self.proc.wait(timeout=10)
        for stream in (self.proc.stdin, self.proc.stdout):
            if stream:
                stream.close()


@unittest.skipUnless(find_c_compiler(), "C compiler required to build native_ops_helper")
class TestNativeOpsHelper(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cc = find_c_compiler()
        assert cls.cc is not None
        cls.zlib_enabled = has_zlib(cls.cc)
        cls.tmpdir = tempfile.TemporaryDirectory(prefix="native-ops-test-")
        cls.addClassCleanup(cls.tmpdir.cleanup)
        cls.tmp = Path(cls.tmpdir.name)
        exe_name = "native_ops_helper.exe" if os.name == "nt" else "native_ops_helper"
        cls.helper_exe = cls.tmp / exe_name
        cmd = [
            cls.cc, "-O2", "-Wall", "-Wextra", "-Werror", "-std=c99",
            "-D_DEFAULT_SOURCE", "-D_GNU_SOURCE",
            "-o", str(cls.helper_exe), str(HELPER_SRC),
        ]
        if cls.zlib_enabled:
            cmd.extend(["-DUSE_ZLIB", "-lz"])
        if os.name == "nt":
            cmd.extend(["-lm", "-lpsapi"])
        else:
            cmd.append("-lm")
        subprocess.run(cmd, check=True)
        cls.client = HelperClient(cls.helper_exe)
        cls.addClassCleanup(cls.client.close)

    def test_ping_version_and_unknown_op(self):
        self.assertEqual(self.client.request("P"), b"PONG")
        ver = json.loads(self.client.request("V").decode("utf-8"))
        self.assertEqual(ver["name"], "civ13-native-ops-helper")
        self.assertEqual(ver["version"], 1)
        self.assertEqual(ver["protocol"], 1)
        self.assertEqual(ver["zlib"], 1 if self.zlib_enabled else 0)
        self.assertIn("noise_grid", ver["caps"])
        self.assertIn("hash_batch", ver["caps"])
        self.assertIn("dmi_strip_batch", ver["caps"])
        self.assertIn("dmi_info_batch", ver["caps"])
        if self.zlib_enabled:
            self.assertIn("png_greyscale_batch", ver["caps"])
        else:
            self.assertNotIn("png_greyscale_batch", ver["caps"])
        if os.name != "nt":
            self.assertGreater(ver["peak_rss_kb"], 0)
        self.assertTrue(self.client.request("Z").startswith(b"ERR:"))

    def test_noise_grid_determinism_and_formats(self):
        opts = "w=16\nh=12\nseed=42\nscale=0.15\noctaves=3\nmode=value\n"
        h1 = self.client.request("N", opts + "format=hex").decode("ascii")
        h2 = self.client.request("N", opts + "format=hex").decode("ascii")
        self.assertEqual(h1, h2)
        self.assertEqual(len(h1), 16 * 12 * 2)
        raw = self.client.request("N", opts + "format=quant8")
        self.assertEqual(raw.hex(), h1)
        b64 = self.client.request("N", opts + "format=b64").decode("ascii")
        self.assertEqual(base64.b64decode(b64), raw)
        csv_text = self.client.request("N", opts + "format=csv").decode("ascii")
        rows = csv_text.split("\n")
        self.assertEqual(len(rows), 12)
        parsed = [int(x) for row in rows for x in row.split(",")]
        self.assertEqual(bytes(parsed), raw)
        # Gradient mode differs from value mode and is deterministic.
        g1 = self.client.request("N", "w=16\nh=12\nseed=42\nscale=0.15\noctaves=2\nmode=gradient\nformat=quant8")
        g2 = self.client.request("N", "w=16\nh=12\nseed=42\nscale=0.15\noctaves=2\nmode=gradient\nformat=quant8")
        self.assertEqual(g1, g2)
        self.assertNotEqual(g1, raw)
        # Invalid inputs fail cleanly.
        self.assertTrue(self.client.request("N", "w=0\nh=10").startswith(b"ERR:"))
        self.assertTrue(self.client.request("N", "w=10\nh=10\nscale=-1").startswith(b"ERR:"))
        self.assertTrue(self.client.request("N", "w=10\nh=10\noctaves=9").startswith(b"ERR:"))
        self.assertTrue(self.client.request("N", "w=10\nh=10\nformat=bogus").startswith(b"ERR:"))
        self.assertTrue(self.client.request("N", "w=10\nh=10\nmode=bogus").startswith(b"ERR:"))

    def test_hash_batch_and_path_confinement(self):
        root = self.tmp / "hash_root"
        sub = root / "sub"
        sub.mkdir(parents=True, exist_ok=True)
        outside = self.tmp / "secret.txt"
        outside.write_bytes(b"top-secret")
        samples = {
            "empty.bin": b"",
            "hello.txt": b"hello world\n",
            "sub/large.bin": os.urandom(150_000),
        }
        for rel, content in samples.items():
            (root / rel).write_bytes(content)

        # Symlink escape check on POSIX.
        symlink_name = None
        if os.name != "nt":
            symlink_name = "escape.txt"
            (root / symlink_name).symlink_to(outside)

        req_lines = [
            f"root={root}",
            "empty.bin",
            "hello.txt",
            "sub/large.bin",
            "missing.txt",
            "../secret.txt",
            "sub/../../secret.txt",
            "/etc/passwd",
        ]
        if symlink_name:
            req_lines.append(symlink_name)

        res = json.loads(self.client.request("H", "\n".join(req_lines)).decode("utf-8"))
        self.assertEqual(res["ok"], 1)
        by_path = {item["path"]: item for item in res["files"]}
        for rel, content in samples.items():
            item = by_path[rel]
            self.assertEqual(item["size"], len(content))
            self.assertEqual(item["fnv1a64"], fnv1a64(content))
            self.assertEqual(item["sha256"], hashlib.sha256(content).hexdigest())
        self.assertIn("error", by_path["missing.txt"])
        self.assertEqual(by_path["../secret.txt"]["error"], "path rejected")
        self.assertEqual(by_path["sub/../../secret.txt"]["error"], "path rejected")
        self.assertEqual(by_path["/etc/passwd"]["error"], "path rejected")
        if symlink_name:
            self.assertEqual(by_path[symlink_name]["error"], "path rejected")

    def test_batch_option_terminator_and_backslash_write(self):
        root = self.tmp / "opt_term_root"
        out_dir = self.tmp / "opt_term_out"
        sub = root / "sub"
        sub.mkdir(parents=True, exist_ok=True)
        out_dir.mkdir(parents=True, exist_ok=True)
        dmi = make_test_dmi(16, 16, with_metadata=True, with_dmi_ztxt=True)
        (sub / "nested.dmi").write_bytes(dmi)

        # After '--', strings matching option syntax must be treated as entries, not options.
        hres = json.loads(self.client.request(
            "H",
            f"root={root}\n--\nroot=/etc\nalgo=fnv1a64",
        ).decode("utf-8"))
        self.assertEqual(hres["count"], 2)
        self.assertEqual(hres["errors"], 2)
        self.assertEqual(hres["files"][0]["path"], "root=/etc")
        self.assertEqual(hres["files"][0]["error"], "path rejected")
        self.assertEqual(hres["files"][1]["path"], "algo=fnv1a64")

        # Backslash relative path must normalize cleanly on POSIX and write inside out_dir/sub/.
        sres = json.loads(self.client.request(
            "S",
            f"root={root}\nout_dir={out_dir}\n--\nroot=/etc\nsub\\nested.dmi",
        ).decode("utf-8"))
        self.assertEqual(sres["count"], 2)
        self.assertEqual(sres["errors"], 1)
        self.assertEqual(sres["items"][0]["input"], "root=/etc")
        self.assertEqual(sres["items"][0]["error"], "path rejected")
        self.assertEqual(sres["items"][1]["wrote"], 1)
        self.assertTrue((out_dir / "sub" / "nested.dmi").is_file())
        if os.name != "nt":
            self.assertFalse((out_dir / "sub\\nested.dmi").exists())

        ires = json.loads(self.client.request(
            "I",
            f"root={root}\n--\nroot=/etc",
        ).decode("utf-8"))
        self.assertEqual(ires["count"], 1)
        self.assertEqual(ires["errors"], 1)
        self.assertEqual(ires["items"][0]["input"], "root=/etc")
        self.assertEqual(ires["items"][0]["error"], "path rejected")

        if self.zlib_enabled:
            gres = json.loads(self.client.request(
                "G",
                f"root={root}\nout_dir={out_dir}\n--\nroot=/etc",
            ).decode("utf-8"))
            self.assertEqual(gres["count"], 1)
            self.assertEqual(gres["errors"], 1)
            self.assertEqual(gres["items"][0]["input"], "root=/etc")
            self.assertEqual(gres["items"][0]["error"], "path rejected")

    def test_dmi_strip_batch_preserves_ztxt_and_verifies_crc(self):
        root = self.tmp / "dmi_strip_root"
        out_dir = self.tmp / "dmi_strip_out"
        root.mkdir(parents=True, exist_ok=True)
        out_dir.mkdir(parents=True, exist_ok=True)
        dmi = make_test_dmi(32, 32, with_metadata=True, with_dmi_ztxt=True)
        (root / "sprite.dmi").write_bytes(dmi)

        # Bad CRC file must be rejected without crashing.
        bad = bytearray(dmi)
        bad[16] ^= 0xFF
        (root / "corrupt.dmi").write_bytes(bytes(bad))

        # Batch file mode writing to out_dir.
        res = json.loads(self.client.request(
            "S",
            f"root={root}\nout_dir={out_dir}\nsprite.dmi\ncorrupt.dmi\n../escape.dmi",
        ).decode("utf-8"))
        self.assertEqual(res["ok"], 1)
        self.assertEqual(res["errors"], 2)
        self.assertEqual(res["items"][0]["crc_ok"], 1)
        self.assertEqual(res["items"][0]["kept_ztxt"], 1)
        self.assertEqual(res["items"][0]["has_dmi_ztxt"], 1)
        self.assertEqual(res["items"][0]["wrote"], 1)
        self.assertEqual(sorted(res["items"][0]["removed"]), ["iTXt", "tEXt", "tIME"])
        stripped_bytes = (out_dir / "sprite.dmi").read_bytes()
        chunk_types = [c[0] for c in parse_png_chunks(stripped_bytes)]
        self.assertIn(b"zTXt", chunk_types)
        self.assertNotIn(b"tEXt", chunk_types)
        self.assertNotIn(b"iTXt", chunk_types)
        self.assertNotIn(b"tIME", chunk_types)
        self.assertEqual(res["items"][1]["crc_ok"], 0)
        self.assertEqual(res["items"][2]["error"], "path rejected")

        # Base64 mode.
        b64_in = base64.b64encode(dmi).decode("ascii")
        b64_res = json.loads(self.client.request("S", f"b64:{b64_in}").decode("utf-8"))
        self.assertEqual(b64_res["errors"], 0)
        b64_out = base64.b64decode(b64_res["items"][0]["b64"])
        self.assertEqual(b64_out, stripped_bytes)

        # Raw PNG binary mode.
        raw_out = self.client.request("S", dmi)
        self.assertEqual(raw_out, stripped_bytes)
        self.assertTrue(self.client.request("S", bytes(bad)).startswith(b"ERR:"))

    def test_dmi_info_and_greyscale_batch(self):
        dmi = make_test_dmi(64, 32, with_metadata=True, with_dmi_ztxt=True, color_rgba=(200, 100, 50, 180))
        b64_in = base64.b64encode(dmi).decode("ascii")
        info = json.loads(self.client.request("I", f"b64:{b64_in}").decode("utf-8"))
        self.assertEqual(info["errors"], 0)
        item = info["items"][0]
        self.assertEqual(item["width"], 64)
        self.assertEqual(item["height"], 32)
        self.assertEqual(item["color_type"], 6)
        self.assertEqual(item["crc_ok"], 1)
        self.assertEqual(item["has_dmi_ztxt"], 1)
        self.assertEqual(item["chunks"]["IHDR"], 1)
        self.assertEqual(item["chunks"]["tEXt"], 1)
        if self.zlib_enabled:
            self.assertEqual(item["dmi"]["cell_width"], 32)
            self.assertEqual(item["dmi"]["cell_height"], 32)
            self.assertEqual(item["dmi"]["state_count"], 2)
            self.assertEqual([s["name"] for s in item["dmi"]["states"]], ["idle", "walk"])

            # Greyscale batch (b64 mode).
            gs_res = json.loads(self.client.request("G", f"b64:{b64_in}").decode("utf-8"))
            self.assertEqual(gs_res["errors"], 0)
            gs_png = base64.b64decode(gs_res["items"][0]["b64"])
            chunks = parse_png_chunks(gs_png)
            ctypes_list = [c[0] for c in chunks]
            self.assertIn(b"zTXt", ctypes_list)
            idat_raw = zlib.decompress(b"".join(c[1] for c in chunks if c[0] == b"IDAT"))
            # First pixel at (0, 0) had RGBA (200, 100, 50, 180)
            expected_luma = (299 * 200 + 587 * 100 + 114 * 50 + 500) // 1000
            self.assertEqual(idat_raw[0], 0)  # Filter None
            self.assertEqual(list(idat_raw[1:5]), [expected_luma, expected_luma, expected_luma, 180])

            # Greyscale raw binary mode matches.
            self.assertEqual(self.client.request("G", dmi), gs_png)
        else:
            self.assertTrue(self.client.request("G", f"b64:{b64_in}").startswith(b"ERR:"))

    def test_shim_round_trip_if_available(self):
        if os.name == "nt":
            self.skipTest("Linux shared-library shim test")
        shim_flags = ["-O2", "-Wall", "-Wextra", "-Werror", "-std=c99", "-D_DEFAULT_SOURCE",
                      "-D_GNU_SOURCE", "-shared", "-fPIC", "-fvisibility=hidden"]
        helper_exe = self.helper_exe
        if can_compile_m32(self.cc):
            # Also validate that the exact 32-bit shim compiles warning-free.
            m32_so = self.tmp / "libnative_ops_m32.so"
            subprocess.run(
                [self.cc, *shim_flags, "-m32", "-o", str(m32_so), str(SHIM_SRC), "-ldl"],
                check=True,
            )
            self.assertTrue(m32_so.is_file())
        # Load a host-arch build in Python ctypes to exercise every exported function.
        host_so = self.tmp / "libnative_ops_host.so"
        subprocess.run(
            [self.cc, *shim_flags, "-o", str(host_so), str(SHIM_SRC), "-ldl"],
            check=True,
        )
        lib = ctypes.CDLL(str(host_so))

        def call(name: str, *args: str) -> str:
            fn = getattr(lib, "native_ops_" + name)
            fn.restype = ctypes.c_char_p
            vals = [a.encode("utf-8") for a in args]
            arr = (ctypes.c_char_p * (len(vals) + 1))(*vals)
            return fn(len(vals), arr).decode("utf-8")

        self.assertIn("civ13-native-ops-shim", call("version"))
        sid = call("open", str(helper_exe))
        self.assertFalse(sid.startswith("ERR:"), sid)
        try:
            self.assertEqual(call("call", sid, "PING"), "PONG")
            grid = call("call", sid, "NOISE_GRID", "w=4\nh=4\nseed=7\nformat=hex")
            self.assertEqual(len(grid), 32)
            self.assertTrue(call("call", sid, "BOGUS").startswith("ERR:"))
        finally:
            self.assertEqual(call("close", sid), "OK")
        self.assertTrue(call("call", sid, "PING").startswith("ERR:"))

    def test_benchmark_summary(self):
        # 1) 255x255 noise grid (matches a full 255x255 Civ13 map)
        t0 = time.perf_counter()
        grid = self.client.request(
            "N",
            "w=255\nh=255\nseed=1337\nscale=0.05\noctaves=4\nmode=value\nformat=hex",
        )
        noise_ms = (time.perf_counter() - t0) * 1000.0
        self.assertEqual(len(grid), 255 * 255 * 2)

        # 2) 100-file hash batch (4 KiB each = 400 KiB total)
        bench_dir = self.tmp / "bench_files"
        bench_dir.mkdir(parents=True, exist_ok=True)
        rels = []
        payload_bytes = b"civ13-asset-payload-" * 205
        for i in range(100):
            name = f"asset_{i:03d}.bin"
            (bench_dir / name).write_bytes(payload_bytes + str(i).encode())
            rels.append(name)
        t0 = time.perf_counter()
        hres = json.loads(self.client.request("H", f"root={bench_dir}\n" + "\n".join(rels)).decode("utf-8"))
        hash_ms = (time.perf_counter() - t0) * 1000.0
        self.assertEqual(hres["count"], 100)
        self.assertEqual(hres["errors"], 0)

        # 3) DMI strip + optional greyscale batch (25 sprites, 64x64 RGBA)
        dmi_dir = self.tmp / "bench_dmi"
        dmi_out = self.tmp / "bench_dmi_out"
        dmi_dir.mkdir(parents=True, exist_ok=True)
        dmi_out.mkdir(parents=True, exist_ok=True)
        dmi_bytes = make_test_dmi(64, 64, with_metadata=True, with_dmi_ztxt=True)
        dmi_rels = []
        for i in range(25):
            name = f"sprite_{i:02d}.dmi"
            (dmi_dir / name).write_bytes(dmi_bytes)
            dmi_rels.append(name)
        t0 = time.perf_counter()
        sres = json.loads(self.client.request(
            "S",
            f"root={dmi_dir}\nout_dir={dmi_out}\n" + "\n".join(dmi_rels),
        ).decode("utf-8"))
        strip_ms = (time.perf_counter() - t0) * 1000.0
        self.assertEqual(sres["count"], 25)
        self.assertEqual(sres["errors"], 0)

        grey_ms = None
        if self.zlib_enabled:
            gs_out = self.tmp / "bench_gs_out"
            gs_out.mkdir(parents=True, exist_ok=True)
            t0 = time.perf_counter()
            gres = json.loads(self.client.request(
                "G",
                f"root={dmi_dir}\nout_dir={gs_out}\n" + "\n".join(dmi_rels),
            ).decode("utf-8"))
            grey_ms = (time.perf_counter() - t0) * 1000.0
            self.assertEqual(gres["count"], 25)
            self.assertEqual(gres["errors"], 0)

        ver = json.loads(self.client.request("V").decode("utf-8"))
        print(
            f"\n[native_ops bench] zlib={int(self.zlib_enabled)} "
            f"noise_255x255_4oct={noise_ms:.2f}ms "
            f"hash_100x4k={hash_ms:.2f}ms "
            f"dmi_strip_25x64={strip_ms:.2f}ms "
            + (f"greyscale_25x64={grey_ms:.2f}ms " if grey_ms is not None else "greyscale=disabled ")
            + f"peak_rss_kb={ver['peak_rss_kb']}"
        )


if __name__ == "__main__":
    unittest.main()
