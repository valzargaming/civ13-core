# Stream saves

Out-of-process 64-bit stream save serialization for BYOND Dream Daemon.

A level `/savefile` is materialized in Dream Daemon as an in-memory tree at
roughly 5 to 7 times the file size, and BYOND never returns that memory to the
OS. A stream save never builds that tree in Dream Daemon: DM hands each path
and value through a 32-bit `call_ext` shim to a 64-bit helper process, which
writes the indexed binary stream sequentially in its own address space.

## Pieces

| Path | What |
| --- | --- |
| `src/savestream_shim.c` | 32-bit library loaded with `call_ext` (classic string interface). Spawns the helper, forwards framed requests over a pipe, reports helper readiness (`savestream_waiting`), and runs threaded file read/copy jobs (`savestream_file_*`). |
| `src/savestream_helper.c` | 64-bit helper: `write` (stream writer, blob deduplication, structural validation), `read` (index lookups, directory listing, ordered iteration, `OP_TEXT` rendering), `dump`. |
| `src/savestream_format.h` | File format, wire tokens, and pipe protocol. |
| `build.sh` | Builds `bin/linux/{libsavestream.so,savestream_helper}` or `bin/windows/{savestream.dll,savestream_helper.exe}` (reproducible `--no-insert-timestamp` on mingw-w64). |
| `ram_scratch.py` | Opt-in `RIGMESH_RAM_DIR` scratch directory discovery for 64-bit helper/build tooling with symlink/junction/space/root confinement checks and tempdir fallback. |
| `tests/` | Offline unit tests for the 64-bit helper, Linux shim async file jobs, and `ram_scratch.py`. |
| `core/modules/persistence/save_stream.dm` | DM API: `/datum/save_stream` (`open_write`, `put`, `put_text`, `put_savefile_text`, `finish`, `open_read`, `get`, `dir`, `iterate`, `seek`, `subtree`, `import_text`). |
| `core/modules/host/async_files.dm` | DM API for background file reads, copies, and change-stamped file watches (`async_file_text`, `async_file_copy`, `/datum/async_file_watch`). |

## Building & Testing

```bash
bash tools/savestream/build.sh linux      # bin/linux/libsavestream.so (i386) + savestream_helper (x86_64)
bash tools/savestream/build.sh windows    # bin/windows/savestream.dll (x86) + savestream_helper.exe (x64)
python3 -m unittest discover -s tools/savestream/tests -v
```
