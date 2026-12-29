/* Civ13 native batch offload helper protocol, version 1.
 *
 * Out-of-process 64-bit worker paired with a 32-bit call_ext shim so bulk
 * noise generation, file hashing, PNG/DMI metadata stripping, DMI inspection,
 * and optional RGBA greyscale preview baking execute outside Dream Daemon's
 * 32-bit address space and RSC cache.
 *
 * Helper pipe protocol:
 *   Request  = u8 op, u32 len (little-endian), payload[len]
 *   Reply    = u32 len (little-endian), payload[len]
 * Every request produces exactly one reply.
 */
#ifndef NATIVE_OPS_FORMAT_H
#define NATIVE_OPS_FORMAT_H

#define NATIVE_OPS_VERSION 1u
#define NATIVE_OPS_PROTOCOL 1u

#define OP_PING                'P' /* payload: empty; reply: "PONG" */
#define OP_VERSION             'V' /* payload: empty; reply: JSON version/caps/peak_rss_kb */
#define OP_NOISE_GRID          'N' /* payload: key=value lines; reply: hex/csv/b64/quant8 grid */
#define OP_HASH_BATCH          'H' /* payload: optional root=/algo= + rel paths; reply: JSON */
#define OP_DMI_STRIP_BATCH     'S' /* payload: options + paths/b64 OR raw PNG; reply: JSON or PNG */
#define OP_DMI_INFO_BATCH      'I' /* payload: options + paths/b64 OR raw PNG; reply: JSON */
#define OP_PNG_GREYSCALE_BATCH 'G' /* payload: options + paths/b64 OR raw PNG; reply: JSON or PNG (requires zlib) */
#define OP_QUIT                'Q' /* payload: empty; reply: "OK" then exit */

/* Shared safety bounds enforced in both the 32-bit shim and 64-bit helper. */
#define NATIVE_OPS_MAX_PAYLOAD_BYTES   (64u << 20)
#define NATIVE_OPS_MAX_REPLY_BYTES     (64u << 20)
#define NATIVE_OPS_MAX_GRID_DIM        4096u
#define NATIVE_OPS_MAX_GRID_CELLS      (1u << 22)
#define NATIVE_OPS_MAX_BATCH_FILES     4096u
#define NATIVE_OPS_MAX_FILE_BYTES      (64u << 20)
#define NATIVE_OPS_MAX_PATH_BYTES      4096u
#define NATIVE_OPS_MAX_PNG_DIM         8192u
#define NATIVE_OPS_MAX_PNG_PIXELS      (1u << 24)
#define NATIVE_OPS_MAX_ZTXT_BYTES      (4u << 20)
#define NATIVE_OPS_PIPE_BUFFER_BYTES   (256u << 10)

#endif
