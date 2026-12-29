"""Download and run the pinned SpacemanDMM dreamchecker with zero diagnostics.

    python3 tools/ci/dreamchecker.py --output .ci/dreamchecker
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PIN = Path(__file__).resolve().parent / "dreamchecker.json"
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
SUMMARY = re.compile(r"^Found (\d+) diagnostics?", re.MULTILINE)


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify(path: Path, binding: dict) -> None:
    size = path.stat().st_size
    if size != binding["bytes"]:
        raise ValueError(f"dreamchecker size {size} != pinned {binding['bytes']}")
    digest = sha256_of(path)
    if digest != binding["sha256"]:
        raise ValueError(f"dreamchecker sha256 {digest} != pinned {binding['sha256']}")


def ensure_binary(output: Path, platform_key: str) -> Path:
    pin = json.loads(PIN.read_text(encoding="utf-8"))
    binding = pin[platform_key]
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.is_file():
        try:
            verify(output, binding)
            return output
        except ValueError:
            output.unlink()
    with urllib.request.urlopen(binding["url"], timeout=60) as resp, output.open("wb") as handle:
        for chunk in iter(lambda: resp.read(1 << 20), b""):
            handle.write(chunk)
    verify(output, binding)
    if os.name != "nt":
        output.chmod(0o755)
    return output


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--binary", help="existing dreamchecker binary path")
    parser.add_argument("--output", default=str(ROOT / ".ci" / ("dreamchecker.exe" if os.name == "nt" else "dreamchecker")))
    parser.add_argument("--environment", default="core.dme")
    args = parser.parse_args(argv)

    platform_key = "windows" if os.name == "nt" else "linux"
    binary = Path(args.binary) if args.binary else ensure_binary(Path(args.output), platform_key)
    result = subprocess.run(
        [str(binary), "-e", args.environment],
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=300,
    )
    text = ANSI.sub("", result.stdout + ("\n" + result.stderr if result.stderr else ""))
    print(text, end="" if text.endswith("\n") else "\n")
    match = SUMMARY.search(text)
    count = int(match.group(1)) if match else None
    if result.returncode != 0 or count != 0:
        print(f"dreamchecker failed (exit={result.returncode}, diagnostics={count})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
