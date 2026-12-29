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
| `src/savestream_things.h` | Part of the shim: writes whole tiles and the things on them from the running world. |
| `build.sh` | Builds `bin/linux/{libsavestream.so,savestream_helper}` or `bin/windows/{savestream.dll,savestream_helper.exe}` (reproducible `--no-insert-timestamp` on mingw-w64). |
| `ram_scratch.py` | Opt-in `RIGMESH_RAM_DIR` scratch directory discovery for 64-bit helper/build tooling with symlink/junction/space/root confinement checks and tempdir fallback. |
| `tests/` | Offline unit tests for the 64-bit helper, Linux shim async file jobs, and `ram_scratch.py`. |
| `core/modules/persistence/save_stream.dm` | DM API: `/datum/save_stream` (`open_write`, `put`, `put_text`, `put_savefile_text`, `finish`, `open_read`, `get`, `dir`, `iterate`, `seek`, `subtree`, `import_text`). |
| `core/modules/host/async_files.dm` | DM API for background file reads, copies, and change-stamped file watches (`async_file_text`, `async_file_copy`, `/datum/async_file_watch`). |

## Following a save while it is written

A second process can read a stream before it is finished, so a new world can
start loading while the old one still saves. The writer adds a checkpoint
record (`C<len>:<note>`) to a batch; the helper flushes the stream and appends
the new paths, their offsets and the note to `<file>.live`. Opening
`<file>.live` for reading serves everything up to the last checkpoint taken in,
and `savestream_get(id, "@next")` takes in the next one. Both ends use the
existing library calls. `savestream_format.h` describes the file and replies.

The finished stream is the same with or without checkpoints, and a save without
any makes no `.live` file. Readers must not trust the data as a whole until the
last chunk says the save finished: validate the finished file before using the
world.

## Reading fields from the engine

The shim also has `byond:` exports (`load_ext(library, "byond:savestream_...")`,
listed at their block in `savestream_shim.c`). `savestream_changed` compares a
thing's fields with its type's defaults and `savestream_put_fields` writes the
plain ones, without the game turning each value into text first. The game says
once per type which fields it skips or decides itself, and gets back the names
of the fields only it can write. An engine without those functions answers 0 to
`savestream_native`, and the game then writes everything as before.

The engine keeps every reference it hands out (516.1674 and later) until
`ByondValue_DecRef`, and on Windows it takes a returned value in registers:
wrap a new export in `NATIVE()`, which sees to that. Try a changed shim on the
Windows server too (under Wine if need be); a wrong return crashes it.

On a read stream, `savestream_entry` names an entry's type and saved fields, and
`savestream_restore` puts those fields into the thing the game made for it, in
the order they were saved. It stops at each field the game has to put itself
(links to things not loaded yet, contents, appearances) and goes on from there
at the next call. It puts links to datums in itself, except to
types for which the game's global proc `savestream_look_again(type)` says TRUE.
`savestream_list` (`lists=1` in the version) reads
one list the same way. The shim gets 512 entries at a time with
`savestream_preflight`'s `shelf=<number>`, described in `savestream_helper.c`.
The game needs a global proc `savestream_type(name)` that returns
`text2path(name)`; without it, or with an older helper, `savestream_entry`
answers null and the game reads the entry itself.

## Writing whole things

`savestream_export` writes a tile (or anything else) with all it holds and all
its fields lead to in one call, with the entry and list numbers the game would
have given them, and hands back what it numbered. It knows nothing of the game:
the first time it meets a type it writes nothing and answers with a question,
which the game settles with `savestream_type` or `savestream_flags` before it
asks again. Fields only the game can write come back by name. A thing the
library should not touch gets the answer 0 and goes the game's own way.

Before it writes a movable thing it calls its `before_save_context()`, which has
to return TRUE: the engine doesn't tell a library of an exception, so anything
else counts as one and fails the save.

`savestream_ground` goes along a row of tiles and passes over those that hold
only ground, by the numbers the game gave their like (`savestream_template`).
Both are described at the top of `src/savestream_things.h`. A library with them
has `things=1` in its `savestream_version`.

## Judging a level before loading it

`savestream_preflight(id, "facts=<fields>")` lists, in one pass inside the
helper, what a loader has to check in a level: every type, the entries in
order, the areas, zones and level links it names, the furthest turf, and which
entries hold the asked fields. A level that breaks the format gets a `B` line
that says why instead. `savestream_preflight(id, "parents=<entries>")` names
the holder of each entry, up to the ground. The replies are described at their
block in `savestream_helper.c`. The game decides from them, and can still walk
the level itself when the answer is not a clear yes.

## Building & Testing

```bash
bash tools/savestream/build.sh linux      # bin/linux/libsavestream.so (i386) + savestream_helper (x86_64)
bash tools/savestream/build.sh windows    # bin/windows/savestream.dll (x86) + savestream_helper.exe (x64)
python3 -m unittest discover -s tools/savestream/tests -v
```
