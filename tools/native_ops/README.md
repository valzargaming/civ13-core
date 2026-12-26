# Native batch offload helper

Out-of-process 64-bit batch offload worker for BYOND Dream Daemon, following the
same 32-bit `call_ext` shim + 64-bit C99 helper split as `tools/savestream/`.

Offloads bulk work that is expensive or memory-heavy inside Dream Daemon's
32-bit process and RSC cache:

| Opcode | Name | Description |
| --- | --- | --- |
| `P` | `OP_PING` | Health check (`PONG`). |
| `V` | `OP_VERSION` | JSON version, protocol, zlib status, capability list, and helper peak RSS (`peak_rss_kb`). |
| `N` | `OP_NOISE_GRID` | Deterministic 2D value or gradient fBM noise over an entire `W x H` grid in one call (`hex`, `csv`, `b64`, or raw `quant8`). |
| `H` | `OP_HASH_BATCH` | Batch FNV-1a 64-bit and SHA-256 hashing over confined relative file paths. |
| `S` | `OP_DMI_STRIP_BATCH` | Batch PNG/DMI metadata stripping (`tEXt`/`iTXt`/`tIME` removed, `zTXt` DMI `Description` preserved, CRC32 verified) on confined file paths, `b64:` payloads, or raw single-PNG binary input. |
| `I` | `OP_DMI_INFO_BATCH` | Batch PNG/DMI `IHDR` dimensions, chunk summary, CRC32 verification, and (with `-DUSE_ZLIB`) inflated DMI `Description` state list. |
| `G` | `OP_PNG_GREYSCALE_BATCH` | Batch 8-bit PNG to RGBA greyscale preview baking (preserving alpha and DMI `zTXt` `Description`; requires `-DUSE_ZLIB`). |
| `Q` | `OP_QUIT` | Clean shutdown (`OK`). |

## Pieces

| Path | What |
| --- | --- |
| `src/native_ops_format.h` | Framed pipe protocol opcodes and shared safety bounds. |
| `src/native_ops_helper.c` | Pure C99 64-bit worker with optional `-DUSE_ZLIB -lz`. |
| `src/native_ops_shim.c` | 32-bit `call_ext` shim (`native_ops_version`, `native_ops_open`, `native_ops_call`, `native_ops_close`). |
| `build.sh` | Reproducible Linux (`i386` + `x86_64`) and Windows (`mingw-w64`) build script. |
| `tests/test_native_ops.py` | Offline `unittest` suite covering every opcode, path confinement, shim round-trips (when `-m32` or native cc is available), and throughput/RSS benchmarks. |
| `core/modules/host/native_ops.dm` | Opt-in game-neutral `/datum/native_ops` DM wrapper (`/proc/core_native_ops()`). |

## Protocol

All multi-byte integers are little-endian:

- Request: `u8 op, u32 len, payload[len]`
- Reply: `u32 len, payload[len]`

Both the shim and helper enforce `NATIVE_OPS_MAX_PAYLOAD_BYTES` (64 MiB) and
`NATIVE_OPS_MAX_REPLY_BYTES` (64 MiB) before writing or allocating. Relative
file paths in batch requests are confined to `root=` (or CWD when omitted) and
cannot contain `..`, leading separators, drive prefixes, control characters, or
symlinks/reparse points escaping the root.

## Building & Testing

```bash
bash tools/native_ops/build.sh linux      # bin/linux/libnative_ops.so (i386) + native_ops_helper (x86_64)
bash tools/native_ops/build.sh windows    # bin/windows/native_ops.dll (x86) + native_ops_helper.exe (x64)
python3 -m unittest discover -s tools/native_ops/tests -v
```

Compiled outputs under `tools/native_ops/bin/` are gitignored and not committed.
Set `WITH_ZLIB=0` to build without zlib support even when `zlib.h` is installed.
