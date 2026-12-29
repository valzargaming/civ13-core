/* Civ13 stream save format, version 1 (prototype).
 *
 * A stream file stores the same logical tree a BYOND /savefile level holds:
 * absolute paths ("/entries/0/17/name") mapped to values. It is written
 * sequentially by the 64-bit helper and indexed at the end, so neither the
 * writer nor the 32-bit game process ever holds the whole tree.
 *
 * Layout (all integers little endian, varints are unsigned LEB128):
 *   header   "C13STRM\0" u32 version(1) u32 flags(0)
 *   records  repeated:
 *              'V' value                           a node value (its path is in the index)
 *              'B' varint id varint params_len params varint size bytes
 *                                                  a deduplicated file blob
 *   index    varint node_count, then sorted by path, front coded:
 *              varint shared_prefix varint rest_len rest varint value_offset
 *            varint blob_count, then u64 record_offset per blob id
 *   A file without the trailer is incomplete and is never read.
 *   trailer  u64 index_offset u64 node_count "C13SIDX\0"
 *
 * Values:
 *   'n' null
 *   'f' f32                       number (BYOND numbers are float32)
 *   's' varint len bytes          text (UTF-8)
 *   'p' varint len bytes          type path
 *   'l' varint count, count x (value key, u8 has_assoc, [value assoc])
 *   'd' varint blob_id            file data (icons, sounds), deduplicated
 *   'x' varint len bytes          raw BYOND savefile text for values with no
 *                                 native form (appearances, saved objects)
 *   'y' varint blob_id            a one-node BYOND savefile holding the value at
 *                                 "v", for values whose text does not import
 *                                 back (mutable appearances)
 *
 * Wire tokens (text, between DM and the helper). Lengths are byte counts.
 *   N                 null
 *   F<number>;        number, printed with 9 significant digits or inf/-inf/nan
 *   S<len>:<bytes>    text
 *   P<len>:<bytes>    type path
 *   L<count>;         list, followed by count items: <key token> then
 *                     '=' <value token> for an associated value or '.'
 *   X<len>:<bytes>    BYOND savefile text of one value (". = " stripped),
 *                     optionally followed by its indented child lines
 *   Y<len>:<path>     a one-node savefile file ("v") holding the value; the
 *                     reader of the token deletes the file
 * A write batch is a sequence of  W<len>:<path> <value token>  records.
 *
 * Following an unfinished stream. A record  C<len>:<note>  in a write batch is a
 * checkpoint: everything written so far becomes readable by another process
 * through "<file>.live", which holds "C13LIVE\0" and then one chunk each:
 *   u32 length, u8 kind, varint node_count, node_count x (path front coded on
 *   the one before it in write order, varint value_offset), varint blob_count,
 *   blob_count x u64 record_offset, varint note_len, note
 * kind 'C' is a checkpoint, 'F' the finished save (the note is its summary),
 * 'X' an abandoned one. Without a checkpoint no .live file is made, and the
 * finished stream is the same with or without them. The next save of the same
 * file removes it.
 * Reading "<file>.live" serves GET, DIR, ITER, SEEK and TEXT from what was taken
 * in so far. GET "@next" takes in one more chunk and replies "W" (nothing new
 * yet) or kind, the number of paths whose earlier value it replaced, a newline,
 * those paths one a line, then the note.
 */
#ifndef SAVESTREAM_FORMAT_H
#define SAVESTREAM_FORMAT_H

#define SAVESTREAM_MAGIC "C13STRM"
#define SAVESTREAM_INDEX_MAGIC "C13SIDX"
#define SAVESTREAM_VERSION 1u
#define SAVESTREAM_LIVE_MAGIC "C13LIVE"
#define SAVESTREAM_LIVE_SUFFIX ".live"
#define SAVESTREAM_LIVE_NEXT "@next"
#define SAVESTREAM_LIVE_WAIT 'W'

/* Helper pipe protocol: request = u8 op, u32 len, payload.
 * Reply = u32 len, payload. Every request gets exactly one reply. */
#define OP_WRITE 'W'  /* payload: write batch; reply "OK" or "ERR:..." */
#define OP_FINISH 'F' /* reply: JSON summary; file is published on success */
#define OP_ABORT 'A'  /* discard the partial file */
#define OP_GET 'G'    /* payload: path; reply: wire token or "?" if absent. In write
                       * mode it reads the last value written to that path. */
#define OP_DIR 'D'    /* payload: path; reply: L token of child names */
#define OP_ITER 'I'   /* payload: "<start>;<max>"; reply: "<next>;" then W records in index order */
#define OP_SEEK 'K'   /* read: payload path; reply: decimal index of the first node at or after it */
#define OP_TEXT 'T'   /* read: payload "<base>" or "<base>\n<first>\n<last>" (numeric children
                       * of base); reply "<n>;", n x W<len>:<path> for nodes with no exact
                       * text form, then the rest as BYOND savefile text relative to base */
#define OP_STATS 'S'  /* reply: JSON */
#define OP_PREFLIGHT 'P' /* read: payload optional "generation=<expected>\ndeep=<0|1>";
                          * validates index order, value offsets, blob bounds, shard placement,
                          * /entries & /lists definitions, /map turf refs, entry/list/content
                          * reference closure, and optional generation match; reply: JSON.
                          * Payload "facts=<field,...>": what a loader must judge, each once,
                          * in lines of tab-separated parts: X <largest turf x y z>,
                          * T <1 when something holds one> <type>, A <x y z area>, Z <zone type>,
                          * L <level link>, F <field> <entry[=number or path],...> for each field
                          * asked for, E <type numbers of entries 1, 2..., n*times for a run>;
                          * or one line B <why> when the level is not in the format.
                          * Payload "parents=<entry,...>" after it: "<entry>,<holder>;"... for
                          * each and all that hold it, 0 for none.
                          * Payload "shelf=<shard>": the shard's entries for the library to
                          * put into things, described at their block in the helper */
#define OP_SEED_BLOBS 'B' /* write: payload "<prev_stream_path>"; seeds cross-save blob dedup
                           * table from a validated format-1 stream file so unchanged blobs
                           * are byte-verified and counted as reused; reply: JSON */
#define OP_QUIT 'Q'

/* Safety bounds shared by reader, preflight validator, and blob seeder. */
#define SAVESTREAM_MAX_PATH_BYTES (1u << 20)
#define SAVESTREAM_MAX_BLOB_PARAMS 65536u
#define SAVESTREAM_MAX_BLOB_BYTES (128u << 20)
#define SAVESTREAM_MAX_VALUE_DEPTH 128
#define SAVESTREAM_MAX_ID (1ULL << 26)
#define SAVESTREAM_MAX_LIVE_CHUNK (1u << 30)
#define SAVESTREAM_MAX_PIPE_MSG (256u << 20)

#endif
