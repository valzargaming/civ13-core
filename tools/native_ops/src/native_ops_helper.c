/* Civ13 native batch offload helper (64-bit C99 process).
 *
 * Speaks the framed pipe protocol defined in native_ops_format.h on
 * stdin/stdout. Pure C99 with zero non-standard dependencies; compile with
 * -DUSE_ZLIB -lz to enable DMI zTXt Description inflation and batch RGBA
 * greyscale PNG preview baking (OP_PNG_GREYSCALE_BATCH).
 */
#define _FILE_OFFSET_BITS 64
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#include <psapi.h>
#else
#include <unistd.h>
#endif
#ifdef USE_ZLIB
#include <zlib.h>
#endif
#include "native_ops_format.h"

/* ---------- dynamic byte buffer ---------- */

typedef struct {
	unsigned char *p;
	size_t n;
	size_t cap;
} buf_t;

static void *xmalloc(size_t n) {
	void *p = malloc(n ? n : 1);
	if (!p) {
		fprintf(stderr, "native_ops_helper: out of memory\n");
		exit(3);
	}
	return p;
}

static void *xrealloc(void *q, size_t n) {
	void *p = realloc(q, n ? n : 1);
	if (!p) {
		fprintf(stderr, "native_ops_helper: out of memory\n");
		exit(3);
	}
	return p;
}

static void buf_free(buf_t *b) {
	free(b->p);
	b->p = NULL;
	b->n = 0;
	b->cap = 0;
}

static void buf_reserve(buf_t *b, size_t extra) {
	if (extra > SIZE_MAX - b->n) {
		fprintf(stderr, "native_ops_helper: buffer overflow\n");
		exit(3);
	}
	if (b->n + extra <= b->cap) return;
	size_t cap = b->cap ? b->cap : 256;
	while (cap < b->n + extra) {
		if (cap > SIZE_MAX / 2) {
			cap = b->n + extra;
			break;
		}
		cap *= 2;
	}
	b->p = xrealloc(b->p, cap);
	b->cap = cap;
}

static void buf_put(buf_t *b, const void *d, size_t n) {
	if (!n) return;
	buf_reserve(b, n);
	memcpy(b->p + b->n, d, n);
	b->n += n;
}

static void buf_byte(buf_t *b, int c) {
	unsigned char ch = (unsigned char)c;
	buf_put(b, &ch, 1);
}

static void buf_str(buf_t *b, const char *s) {
	buf_put(b, s, strlen(s));
}

static void buf_fmt(buf_t *b, const char *fmt, ...) {
	char tmp[1024];
	va_list ap;
	va_start(ap, fmt);
	int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
	va_end(ap);
	if (n > 0) {
		size_t take = (size_t)n < sizeof tmp ? (size_t)n : sizeof tmp - 1;
		buf_put(b, tmp, take);
	}
}

#ifdef USE_ZLIB
static void buf_u32_be(buf_t *b, uint32_t v) {
	unsigned char c[4] = {
		(unsigned char)(v >> 24),
		(unsigned char)(v >> 16),
		(unsigned char)(v >> 8),
		(unsigned char)v
	};
	buf_put(b, c, 4);
}
#endif

static void buf_json_str(buf_t *b, const char *s, size_t n) {
	buf_byte(b, '"');
	for (size_t i = 0; i < n; i++) {
		unsigned char c = (unsigned char)s[i];
		if (c == '"' || c == '\\') {
			buf_byte(b, '\\');
			buf_byte(b, c);
		} else if (c == '\n') {
			buf_str(b, "\\n");
		} else if (c == '\r') {
			buf_str(b, "\\r");
		} else if (c == '\t') {
			buf_str(b, "\\t");
		} else if (c < 0x20) {
			buf_fmt(b, "\\u%04x", (unsigned)c);
		} else {
			buf_byte(b, c);
		}
	}
	buf_byte(b, '"');
}

static void buf_json_cstr(buf_t *b, const char *s) {
	buf_json_str(b, s, strlen(s));
}

static void buf_err(buf_t *b, const char *fmt, ...) {
	char tmp[512];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(tmp, sizeof tmp, fmt, ap);
	va_end(ap);
	b->n = 0;
	buf_str(b, "ERR:");
	buf_str(b, tmp);
}

static uint32_t read_u32_be(const unsigned char *p) {
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
	       ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint32_t read_u32_le(const unsigned char *p) {
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void write_u32_le(unsigned char *p, uint32_t v) {
	p[0] = (unsigned char)v;
	p[1] = (unsigned char)(v >> 8);
	p[2] = (unsigned char)(v >> 16);
	p[3] = (unsigned char)(v >> 24);
}

/* ---------- peak RSS ---------- */

static long peak_rss_kb(void) {
#ifdef _WIN32
	PROCESS_MEMORY_COUNTERS pmc;
	if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof pmc)) {
		return (long)(pmc.PeakWorkingSetSize / 1024);
	}
	return -1;
#else
	/* VmHWM avoids inheriting parent Dream Daemon ru_maxrss across exec. */
	FILE *f = fopen("/proc/self/status", "r");
	if (!f) return -1;
	char line[256];
	long kb = -1;
	while (fgets(line, sizeof line, f)) {
		if (strncmp(line, "VmHWM:", 6) == 0) {
			kb = strtol(line + 6, NULL, 10);
			break;
		}
	}
	fclose(f);
	return kb;
#endif
}

/* ---------- CRC32 (IEEE 802.3 / PNG) ---------- */

static uint32_t crc32_table[256];
static int crc32_ready = 0;

static void crc32_init_table(void) {
	if (crc32_ready) return;
	for (uint32_t i = 0; i < 256; i++) {
		uint32_t c = i;
		for (int k = 0; k < 8; k++) {
			c = (c & 1u) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
		}
		crc32_table[i] = c;
	}
	crc32_ready = 1;
}

static uint32_t crc32_update(uint32_t crc, const unsigned char *buf, size_t len) {
	crc32_init_table();
	uint32_t c = crc ^ 0xFFFFFFFFu;
	for (size_t i = 0; i < len; i++) {
		c = crc32_table[(c ^ buf[i]) & 0xFFu] ^ (c >> 8);
	}
	return c ^ 0xFFFFFFFFu;
}

static uint32_t crc32_chunk(const unsigned char *type4, const unsigned char *data, size_t len) {
	uint32_t c = crc32_update(0, type4, 4);
	if (len) c = crc32_update(c, data, len);
	return c;
}

/* ---------- FNV-1a 64-bit ---------- */

static uint64_t fnv1a64_init(void) {
	return 14695981039346656037ULL;
}

static uint64_t fnv1a64_update(uint64_t h, const unsigned char *data, size_t len) {
	for (size_t i = 0; i < len; i++) {
		h ^= (uint64_t)data[i];
		h *= 1099511628211ULL;
	}
	return h;
}

/* ---------- SHA-256 (FIPS 180-4, pure C99) ---------- */

typedef struct {
	uint32_t state[8];
	uint64_t bitlen;
	unsigned char data[64];
	size_t datalen;
} sha256_ctx_t;

static const uint32_t sha256_k[64] = {
	0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
	0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
	0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
	0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
	0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
	0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
	0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
	0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

static uint32_t rotr32(uint32_t x, uint32_t n) {
	return (x >> n) | (x << (32u - n));
}

static void sha256_transform(sha256_ctx_t *ctx, const unsigned char data[64]) {
	uint32_t m[64];
	for (int i = 0, j = 0; i < 16; i++, j += 4) {
		m[i] = read_u32_be(data + j);
	}
	for (int i = 16; i < 64; i++) {
		uint32_t s0 = rotr32(m[i - 15], 7) ^ rotr32(m[i - 15], 18) ^ (m[i - 15] >> 3);
		uint32_t s1 = rotr32(m[i - 2], 17) ^ rotr32(m[i - 2], 19) ^ (m[i - 2] >> 10);
		m[i] = m[i - 16] + s0 + m[i - 7] + s1;
	}
	uint32_t a = ctx->state[0], b = ctx->state[1], c = ctx->state[2], d = ctx->state[3];
	uint32_t e = ctx->state[4], f = ctx->state[5], g = ctx->state[6], h = ctx->state[7];
	for (int i = 0; i < 64; i++) {
		uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
		uint32_t ch = (e & f) ^ ((~e) & g);
		uint32_t t1 = h + S1 + ch + sha256_k[i] + m[i];
		uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
		uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
		uint32_t t2 = S0 + maj;
		h = g; g = f; f = e; e = d + t1;
		d = c; c = b; b = a; a = t1 + t2;
	}
	ctx->state[0] += a; ctx->state[1] += b; ctx->state[2] += c; ctx->state[3] += d;
	ctx->state[4] += e; ctx->state[5] += f; ctx->state[6] += g; ctx->state[7] += h;
}

static void sha256_init(sha256_ctx_t *ctx) {
	ctx->datalen = 0;
	ctx->bitlen = 0;
	ctx->state[0] = 0x6a09e667u; ctx->state[1] = 0xbb67ae85u;
	ctx->state[2] = 0x3c6ef372u; ctx->state[3] = 0xa54ff53au;
	ctx->state[4] = 0x510e527fu; ctx->state[5] = 0x9b05688cu;
	ctx->state[6] = 0x1f83d9abu; ctx->state[7] = 0x5be0cd19u;
}

static void sha256_update(sha256_ctx_t *ctx, const unsigned char *data, size_t len) {
	for (size_t i = 0; i < len; i++) {
		ctx->data[ctx->datalen++] = data[i];
		if (ctx->datalen == 64) {
			sha256_transform(ctx, ctx->data);
			ctx->bitlen += 512;
			ctx->datalen = 0;
		}
	}
}

static void sha256_final(sha256_ctx_t *ctx, unsigned char hash[32]) {
	size_t i = ctx->datalen;
	ctx->data[i++] = 0x80;
	if (ctx->datalen < 56) {
		while (i < 56) ctx->data[i++] = 0;
	} else {
		while (i < 64) ctx->data[i++] = 0;
		sha256_transform(ctx, ctx->data);
		memset(ctx->data, 0, 56);
	}
	ctx->bitlen += (uint64_t)ctx->datalen * 8ULL;
	for (int k = 0; k < 8; k++) {
		ctx->data[56 + k] = (unsigned char)(ctx->bitlen >> (56 - 8 * k));
	}
	sha256_transform(ctx, ctx->data);
	for (int k = 0; k < 8; k++) {
		hash[k * 4 + 0] = (unsigned char)(ctx->state[k] >> 24);
		hash[k * 4 + 1] = (unsigned char)(ctx->state[k] >> 16);
		hash[k * 4 + 2] = (unsigned char)(ctx->state[k] >> 8);
		hash[k * 4 + 3] = (unsigned char)ctx->state[k];
	}
}

/* ---------- hex and base64 ---------- */

static void hex_encode_lower(const unsigned char *in, size_t len, char *out) {
	static const char digits[] = "0123456789abcdef";
	for (size_t i = 0; i < len; i++) {
		out[i * 2] = digits[in[i] >> 4];
		out[i * 2 + 1] = digits[in[i] & 0x0f];
	}
	out[len * 2] = 0;
}

static void b64_encode_buf(const unsigned char *in, size_t len, buf_t *out) {
	static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	size_t i = 0;
	buf_reserve(out, ((len + 2) / 3) * 4 + 1);
	while (i + 3 <= len) {
		uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i + 1] << 8) | in[i + 2];
		out->p[out->n++] = (unsigned char)tbl[(v >> 18) & 63];
		out->p[out->n++] = (unsigned char)tbl[(v >> 12) & 63];
		out->p[out->n++] = (unsigned char)tbl[(v >> 6) & 63];
		out->p[out->n++] = (unsigned char)tbl[v & 63];
		i += 3;
	}
	if (i < len) {
		uint32_t v = (uint32_t)in[i] << 16;
		if (i + 1 < len) v |= (uint32_t)in[i + 1] << 8;
		out->p[out->n++] = (unsigned char)tbl[(v >> 18) & 63];
		out->p[out->n++] = (unsigned char)tbl[(v >> 12) & 63];
		out->p[out->n++] = (unsigned char)(i + 1 < len ? tbl[(v >> 6) & 63] : '=');
		out->p[out->n++] = '=';
	}
}

static int b64_val(unsigned char c) {
	if (c >= 'A' && c <= 'Z') return c - 'A';
	if (c >= 'a' && c <= 'z') return c - 'a' + 26;
	if (c >= '0' && c <= '9') return c - '0' + 52;
	if (c == '+') return 62;
	if (c == '/') return 63;
	return -1;
}

static int b64_decode_buf(const char *in, size_t len, buf_t *out) {
	unsigned char quad[4];
	int qn = 0;
	int pad = 0;
	for (size_t i = 0; i < len; i++) {
		unsigned char c = (unsigned char)in[i];
		if (c == ' ' || c == '\t' || c == '\r' || c == '\n') continue;
		if (c == '=') {
			if (qn < 2) return 0;
			pad++;
			quad[qn++] = 0;
		} else {
			if (pad) return 0;
			int v = b64_val(c);
			if (v < 0) return 0;
			quad[qn++] = (unsigned char)v;
		}
		if (qn == 4) {
			if (pad > 2) return 0;
			uint32_t v = ((uint32_t)quad[0] << 18) | ((uint32_t)quad[1] << 12) |
			             ((uint32_t)quad[2] << 6) | quad[3];
			buf_byte(out, (int)((v >> 16) & 0xFF));
			if (pad < 2) buf_byte(out, (int)((v >> 8) & 0xFF));
			if (pad < 1) buf_byte(out, (int)(v & 0xFF));
			qn = 0;
			if (pad) {
				for (size_t j = i + 1; j < len; j++) {
					unsigned char r = (unsigned char)in[j];
					if (r != ' ' && r != '\t' && r != '\r' && r != '\n') return 0;
				}
				return 1;
			}
		}
	}
	return qn == 0;
}

/* ---------- path confinement and file I/O ---------- */

static int is_sep(char c) {
	return c == '/' || c == '\\';
}

static int rel_path_valid(const char *p) {
	size_t n = strlen(p);
	if (n == 0 || n >= NATIVE_OPS_MAX_PATH_BYTES) return 0;
	if (is_sep(p[0])) return 0;
	if (n >= 2 && isalpha((unsigned char)p[0]) && p[1] == ':') return 0;
	for (size_t i = 0; i < n; i++) {
		unsigned char c = (unsigned char)p[i];
		if (c < 0x20 || c == 0x7f) return 0;
#ifdef _WIN32
		if (c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|') return 0;
#endif
	}
	size_t seg_start = 0;
	for (size_t i = 0; i <= n; i++) {
		if (i == n || is_sep(p[i])) {
			size_t slen = i - seg_start;
			if (slen == 2 && p[seg_start] == '.' && p[seg_start + 1] == '.') return 0;
			seg_start = i + 1;
		}
	}
	return 1;
}

static int path_is_within(const char *root_real, const char *candidate_real) {
	size_t rl = strlen(root_real);
	if (rl == 0) return 0;
#ifdef _WIN32
	if (_strnicmp(root_real, candidate_real, rl) != 0) return 0;
#else
	if (strncmp(root_real, candidate_real, rl) != 0) return 0;
#endif
	if (is_sep(root_real[rl - 1])) return candidate_real[rl] != '\0';
	return is_sep(candidate_real[rl]);
}

static int resolve_root_dir(const char *raw, char *out, size_t out_cap) {
	const char *use = (raw && raw[0]) ? raw : ".";
	if (strlen(use) >= NATIVE_OPS_MAX_PATH_BYTES) return 0;
#ifdef _WIN32
	if (!_fullpath(out, use, out_cap)) return 0;
	DWORD attr = GetFileAttributesA(out);
	if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY)) return 0;
	return 1;
#else
	char resolved[PATH_MAX];
	if (!realpath(use, resolved)) return 0;
	if (strlen(resolved) >= out_cap) return 0;
	struct stat st;
	if (stat(resolved, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
	strcpy(out, resolved);
	return 1;
#endif
}

#ifdef _WIN32
static int has_reparse_in_subpath(const char *root_real, const char *full_path) {
	size_t rl = strlen(root_real);
	char tmp[NATIVE_OPS_MAX_PATH_BYTES];
	if (strlen(full_path) >= sizeof tmp) return 1;
	strcpy(tmp, full_path);
	for (size_t i = rl; tmp[i]; i++) {
		if (!is_sep(tmp[i])) continue;
		if (i == rl) continue;
		char saved = tmp[i];
		tmp[i] = '\0';
		DWORD attr = GetFileAttributesA(tmp);
		if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_REPARSE_POINT)) return 1;
		tmp[i] = saved;
	}
	DWORD attr = GetFileAttributesA(tmp);
	if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_REPARSE_POINT)) return 1;
	return 0;
}
#else
static void normalize_seps_posix(char *p) {
	for (; *p; p++) {
		if (*p == '\\') *p = '/';
	}
}
#endif

static int join_confined_read(const char *root_real, const char *rel, char *out, size_t out_cap) {
	if (!rel_path_valid(rel)) return 0;
	char joined[NATIVE_OPS_MAX_PATH_BYTES + 2];
	int n = snprintf(joined, sizeof joined, "%s/%s", root_real, rel);
	if (n < 0 || (size_t)n >= sizeof joined) return 0;
#ifdef _WIN32
	char full[NATIVE_OPS_MAX_PATH_BYTES];
	if (!_fullpath(full, joined, sizeof full)) return 0;
	if (!path_is_within(root_real, full)) return 0;
	if (has_reparse_in_subpath(root_real, full)) return 0;
	if (strlen(full) >= out_cap) return 0;
	strcpy(out, full);
	return 1;
#else
	normalize_seps_posix(joined);
	char resolved[PATH_MAX];
	if (!realpath(joined, resolved)) return 0;
	if (!path_is_within(root_real, resolved)) return 0;
	if (strlen(resolved) >= out_cap) return 0;
	strcpy(out, resolved);
	return 1;
#endif
}

static int ensure_parent_dirs(const char *root_real, const char *full_path) {
	char tmp[NATIVE_OPS_MAX_PATH_BYTES];
	size_t rl = strlen(root_real);
	if (strlen(full_path) >= sizeof tmp) return 0;
	strcpy(tmp, full_path);
	for (size_t i = rl + 1; tmp[i]; i++) {
		if (!is_sep(tmp[i])) continue;
		char saved = tmp[i];
		tmp[i] = '\0';
#ifdef _WIN32
		DWORD attr = GetFileAttributesA(tmp);
		if (attr != INVALID_FILE_ATTRIBUTES) {
			if ((attr & FILE_ATTRIBUTE_REPARSE_POINT) || !(attr & FILE_ATTRIBUTE_DIRECTORY)) return 0;
		} else if (_mkdir(tmp) != 0 && errno != EEXIST) {
			return 0;
		}
#else
		struct stat lst;
		if (lstat(tmp, &lst) == 0) {
			if (S_ISLNK(lst.st_mode) || !S_ISDIR(lst.st_mode)) return 0;
		} else if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
			return 0;
		}
#endif
		tmp[i] = saved;
	}
	return 1;
}

static int join_confined_write(const char *root_real, const char *rel, int create_parents, char *out, size_t out_cap) {
	if (!rel_path_valid(rel)) return 0;
	char joined[NATIVE_OPS_MAX_PATH_BYTES + 2];
	int n = snprintf(joined, sizeof joined, "%s/%s", root_real, rel);
	if (n < 0 || (size_t)n >= sizeof joined) return 0;
#ifdef _WIN32
	char full[NATIVE_OPS_MAX_PATH_BYTES];
	if (!_fullpath(full, joined, sizeof full)) return 0;
	if (!path_is_within(root_real, full)) return 0;
	if (has_reparse_in_subpath(root_real, full)) return 0;
	if (create_parents && !ensure_parent_dirs(root_real, full)) return 0;
	if (has_reparse_in_subpath(root_real, full)) return 0;
	if (strlen(full) >= out_cap) return 0;
	strcpy(out, full);
	return 1;
#else
	normalize_seps_posix(joined);
	if (create_parents) {
		char clean[NATIVE_OPS_MAX_PATH_BYTES + 2];
		strcpy(clean, joined);
		if (!ensure_parent_dirs(root_real, clean)) return 0;
	}
	/* Verify parent directory resolves inside root_real (or equals root_real) and target is not a symlink. */
	char parent[NATIVE_OPS_MAX_PATH_BYTES + 2];
	strcpy(parent, joined);
	char *slash = strrchr(parent, '/');
	if (!slash) return 0;
	const char *base = slash + 1;
	if (!base[0] || strcmp(base, ".") == 0 || strcmp(base, "..") == 0) return 0;
	*slash = '\0';
	char parent_real[PATH_MAX];
	if (!realpath(parent, parent_real)) return 0;
	if (strcmp(parent_real, root_real) != 0 && !path_is_within(root_real, parent_real)) return 0;
	int m = snprintf(out, out_cap, "%s/%s", parent_real, base);
	if (m < 0 || (size_t)m >= out_cap) return 0;
	struct stat lst;
	if (lstat(out, &lst) == 0 && S_ISLNK(lst.st_mode)) return 0;
	return 1;
#endif
}

static int read_file_bounded(const char *path, size_t max_bytes, unsigned char **out_data, size_t *out_len) {
	FILE *f = fopen(path, "rb");
	if (!f) return 0;
	struct stat st;
	if (fstat(fileno(f), &st) != 0 || !S_ISREG(st.st_mode)) {
		fclose(f);
		return 0;
	}
	if (st.st_size < 0 || (uint64_t)st.st_size > (uint64_t)max_bytes) {
		fclose(f);
		return -2;
	}
	size_t sz = (size_t)st.st_size;
	unsigned char *buf = xmalloc(sz ? sz : 1);
	size_t got = 0;
	while (got < sz) {
		size_t r = fread(buf + got, 1, sz - got, f);
		if (r == 0) break;
		got += r;
	}
	int err = ferror(f);
	fclose(f);
	if (err || got != sz) {
		free(buf);
		return 0;
	}
	*out_data = buf;
	*out_len = sz;
	return 1;
}

static int write_file_atomic(const char *path, const unsigned char *data, size_t len) {
	char tmp[NATIVE_OPS_MAX_PATH_BYTES + 64];
#ifdef _WIN32
	int n = snprintf(tmp, sizeof tmp, "%s.tmp.%lu", path, (unsigned long)GetCurrentProcessId());
#else
	int n = snprintf(tmp, sizeof tmp, "%s.tmp.%ld", path, (long)getpid());
#endif
	if (n < 0 || (size_t)n >= sizeof tmp) return 0;
	FILE *f = fopen(tmp, "wb");
	if (!f) return 0;
	int ok = 1;
	if (len && fwrite(data, 1, len, f) != len) ok = 0;
	if (ok && fflush(f) != 0) ok = 0;
#ifdef _WIN32
	if (ok && _commit(fileno(f)) != 0) ok = 0;
#else
	if (ok && fsync(fileno(f)) != 0) ok = 0;
#endif
	if (fclose(f) != 0) ok = 0;
	if (!ok) {
		remove(tmp);
		return 0;
	}
#ifdef _WIN32
	if (!MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
		remove(tmp);
		return 0;
	}
#else
	if (rename(tmp, path) != 0) {
		remove(tmp);
		return 0;
	}
#endif
	return 1;
}

/* ---------- line parsing helper ---------- */

static char *next_line(char **cursor) {
	char *p = *cursor;
	if (!p || !*p) return NULL;
	char *nl = strchr(p, '\n');
	if (nl) {
		*nl = '\0';
		if (nl > p && nl[-1] == '\r') nl[-1] = '\0';
		*cursor = nl + 1;
	} else {
		size_t l = strlen(p);
		if (l > 0 && p[l - 1] == '\r') p[l - 1] = '\0';
		*cursor = p + l;
	}
	return p;
}

/* ---------- OP_NOISE_GRID ---------- */

static uint32_t hash2d(int32_t x, int32_t y, uint32_t seed) {
	uint32_t h = seed;
	h ^= (uint32_t)x * 374761393u;
	h = (h << 13) | (h >> 19);
	h ^= (uint32_t)y * 668265263u;
	h *= 2246822519u;
	h ^= h >> 13;
	h *= 3266489917u;
	h ^= h >> 16;
	return h;
}

static double hash_unit(int32_t x, int32_t y, uint32_t seed) {
	return (double)(hash2d(x, y, seed) & 0x00FFFFFFu) / (double)0x01000000u;
}

static double fade_smooth(double t) {
	return t * t * (3.0 - 2.0 * t);
}

static double fade_quintic(double t) {
	return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

static double lerp_d(double a, double b, double t) {
	return a + (b - a) * t;
}

static double value_noise2d(double x, double y, uint32_t seed) {
	double fx_floor = floor(x);
	double fy_floor = floor(y);
	int32_t ix = (int32_t)fx_floor;
	int32_t iy = (int32_t)fy_floor;
	double tx = fade_smooth(x - fx_floor);
	double ty = fade_smooth(y - fy_floor);
	double n00 = hash_unit(ix, iy, seed);
	double n10 = hash_unit(ix + 1, iy, seed);
	double n01 = hash_unit(ix, iy + 1, seed);
	double n11 = hash_unit(ix + 1, iy + 1, seed);
	return lerp_d(lerp_d(n00, n10, tx), lerp_d(n01, n11, tx), ty);
}

static double grad_dot(int32_t ix, int32_t iy, double dx, double dy, uint32_t seed) {
	static const double gx[8] = { 1.0, -1.0, 0.0, 0.0, 0.7071067811865475, -0.7071067811865475, 0.7071067811865475, -0.7071067811865475 };
	static const double gy[8] = { 0.0, 0.0, 1.0, -1.0, 0.7071067811865475, 0.7071067811865475, -0.7071067811865475, -0.7071067811865475 };
	uint32_t h = hash2d(ix, iy, seed) & 7u;
	return gx[h] * dx + gy[h] * dy;
}

static double grad_noise2d(double x, double y, uint32_t seed) {
	double fx_floor = floor(x);
	double fy_floor = floor(y);
	int32_t ix = (int32_t)fx_floor;
	int32_t iy = (int32_t)fy_floor;
	double dx = x - fx_floor;
	double dy = y - fy_floor;
	double u = fade_quintic(dx);
	double v = fade_quintic(dy);
	double n00 = grad_dot(ix, iy, dx, dy, seed);
	double n10 = grad_dot(ix + 1, iy, dx - 1.0, dy, seed);
	double n01 = grad_dot(ix, iy + 1, dx, dy - 1.0, seed);
	double n11 = grad_dot(ix + 1, iy + 1, dx - 1.0, dy - 1.0, seed);
	double val = lerp_d(lerp_d(n00, n10, u), lerp_d(n01, n11, u), v);
	/* Map roughly [-0.707..0.707] / [-1..1] cleanly into [0, 1]. */
	val = val * 0.5 + 0.5;
	if (val < 0.0) val = 0.0;
	if (val > 1.0) val = 1.0;
	return val;
}

static void handle_noise_grid(char *payload, buf_t *out) {
	uint32_t w = 0, h = 0;
	uint32_t seed = 0;
	double scale = 0.1, persistence = 0.5, lacunarity = 2.0, ox = 0.0, oy = 0.0;
	int octaves = 1;
	int gradient = 0;
	int fmt = 0; /* 0=hex, 1=csv, 2=b64, 3=quant8 */

	char *cur = payload;
	char *line;
	while ((line = next_line(&cur)) != NULL) {
		if (!line[0]) continue;
		char *eq = strchr(line, '=');
		if (!eq) {
			buf_err(out, "invalid noise option line");
			return;
		}
		*eq = '\0';
		const char *k = line;
		const char *v = eq + 1;
		char *end = NULL;
		if (strcmp(k, "w") == 0) {
			unsigned long tmp = strtoul(v, &end, 10);
			if (!v[0] || *end || tmp == 0 || tmp > NATIVE_OPS_MAX_GRID_DIM) {
				buf_err(out, "invalid w");
				return;
			}
			w = (uint32_t)tmp;
		} else if (strcmp(k, "h") == 0) {
			unsigned long tmp = strtoul(v, &end, 10);
			if (!v[0] || *end || tmp == 0 || tmp > NATIVE_OPS_MAX_GRID_DIM) {
				buf_err(out, "invalid h");
				return;
			}
			h = (uint32_t)tmp;
		} else if (strcmp(k, "seed") == 0) {
			long long tmp = strtoll(v, &end, 10);
			if (!v[0] || *end) {
				buf_err(out, "invalid seed");
				return;
			}
			seed = (uint32_t)tmp;
		} else if (strcmp(k, "scale") == 0) {
			double tmp = strtod(v, &end);
			if (!v[0] || *end || !isfinite(tmp) || tmp <= 0.0) {
				buf_err(out, "invalid scale");
				return;
			}
			scale = tmp;
		} else if (strcmp(k, "octaves") == 0) {
			long tmp = strtol(v, &end, 10);
			if (!v[0] || *end || tmp < 1 || tmp > 8) {
				buf_err(out, "invalid octaves (1..8)");
				return;
			}
			octaves = (int)tmp;
		} else if (strcmp(k, "persistence") == 0) {
			double tmp = strtod(v, &end);
			if (!v[0] || *end || !isfinite(tmp) || tmp < 0.0 || tmp > 1.0) {
				buf_err(out, "invalid persistence");
				return;
			}
			persistence = tmp;
		} else if (strcmp(k, "lacunarity") == 0) {
			double tmp = strtod(v, &end);
			if (!v[0] || *end || !isfinite(tmp) || tmp <= 0.0 || tmp > 8.0) {
				buf_err(out, "invalid lacunarity");
				return;
			}
			lacunarity = tmp;
		} else if (strcmp(k, "ox") == 0) {
			double tmp = strtod(v, &end);
			if (!v[0] || *end || !isfinite(tmp)) {
				buf_err(out, "invalid ox");
				return;
			}
			ox = tmp;
		} else if (strcmp(k, "oy") == 0) {
			double tmp = strtod(v, &end);
			if (!v[0] || *end || !isfinite(tmp)) {
				buf_err(out, "invalid oy");
				return;
			}
			oy = tmp;
		} else if (strcmp(k, "mode") == 0) {
			if (strcmp(v, "value") == 0) gradient = 0;
			else if (strcmp(v, "gradient") == 0) gradient = 1;
			else { buf_err(out, "invalid mode (value|gradient)"); return; }
		} else if (strcmp(k, "format") == 0) {
			if (strcmp(v, "hex") == 0) fmt = 0;
			else if (strcmp(v, "csv") == 0) fmt = 1;
			else if (strcmp(v, "b64") == 0) fmt = 2;
			else if (strcmp(v, "quant8") == 0 || strcmp(v, "raw") == 0) fmt = 3;
			else { buf_err(out, "invalid format (hex|csv|b64|quant8)"); return; }
		} else {
			buf_err(out, "unknown noise option: %s", k);
			return;
		}
	}

	if (w == 0 || h == 0) {
		buf_err(out, "w and h are required");
		return;
	}
	uint64_t total64 = (uint64_t)w * (uint64_t)h;
	if (total64 > (uint64_t)NATIVE_OPS_MAX_GRID_CELLS) {
		buf_err(out, "grid too large");
		return;
	}
	size_t total = (size_t)total64;
	unsigned char *grid = xmalloc(total);

	for (uint32_t y = 0; y < h; y++) {
		double sy = ((double)y + oy) * scale;
		for (uint32_t x = 0; x < w; x++) {
			double sx = ((double)x + ox) * scale;
			double amp = 1.0, freq = 1.0, sum = 0.0, norm = 0.0;
			for (int o = 0; o < octaves; o++) {
				uint32_t oseed = seed ^ (uint32_t)(o * 1013904223u);
				double n = gradient ? grad_noise2d(sx * freq, sy * freq, oseed)
				                    : value_noise2d(sx * freq, sy * freq, oseed);
				sum += n * amp;
				norm += amp;
				amp *= persistence;
				freq *= lacunarity;
			}
			double val = norm > 0.0 ? sum / norm : 0.0;
			if (val < 0.0) val = 0.0;
			if (val > 1.0) val = 1.0;
			long q = lround(val * 255.0);
			if (q < 0) q = 0;
			if (q > 255) q = 255;
			grid[(size_t)y * w + x] = (unsigned char)q;
		}
	}

	if (fmt == 0) {
		static const char digits[] = "0123456789abcdef";
		buf_reserve(out, total * 2 + 1);
		for (size_t i = 0; i < total; i++) {
			unsigned char b = grid[i];
			out->p[out->n++] = (unsigned char)digits[b >> 4];
			out->p[out->n++] = (unsigned char)digits[b & 0x0f];
		}
	} else if (fmt == 1) {
		char num[8];
		buf_reserve(out, total * 4);
		for (uint32_t y = 0; y < h; y++) {
			if (y > 0) buf_byte(out, '\n');
			for (uint32_t x = 0; x < w; x++) {
				if (x > 0) buf_byte(out, ',');
				int len = snprintf(num, sizeof num, "%u", (unsigned)grid[(size_t)y * w + x]);
				buf_put(out, num, (size_t)len);
			}
		}
	} else if (fmt == 2) {
		b64_encode_buf(grid, total, out);
	} else {
		buf_put(out, grid, total);
	}
	free(grid);
}

/* ---------- OP_HASH_BATCH ---------- */

static void handle_hash_batch(char *payload, buf_t *out) {
	char root_raw[NATIVE_OPS_MAX_PATH_BYTES] = "";
	int do_fnv = 1, do_sha = 1;
	size_t count = 0, errors = 0;
	buf_t items = { 0 };
	unsigned char *io_buf = xmalloc(65536);

	/* First pass: collect options and paths. */
	char *cur = payload;
	char *line;
	char *paths[NATIVE_OPS_MAX_BATCH_FILES];
	size_t npaths = 0;
	int opts_done = 0;

	while ((line = next_line(&cur)) != NULL) {
		if (!line[0]) continue;
		if (!opts_done && npaths == 0) {
			if (strcmp(line, "--") == 0) {
				opts_done = 1;
				continue;
			}
			if (strncmp(line, "root=", 5) == 0) {
				if (strlen(line + 5) >= sizeof root_raw) {
					free(io_buf);
					buf_err(out, "root path too long");
					return;
				}
				strcpy(root_raw, line + 5);
				continue;
			}
			if (strncmp(line, "algo=", 5) == 0) {
				const char *a = line + 5;
				if (strcmp(a, "both") == 0) { do_fnv = 1; do_sha = 1; }
				else if (strcmp(a, "fnv1a64") == 0) { do_fnv = 1; do_sha = 0; }
				else if (strcmp(a, "sha256") == 0) { do_fnv = 0; do_sha = 1; }
				else {
					free(io_buf);
					buf_err(out, "invalid algo (both|fnv1a64|sha256)");
					return;
				}
				continue;
			}
		}
		if (npaths >= NATIVE_OPS_MAX_BATCH_FILES) {
			free(io_buf);
			buf_err(out, "too many files in batch");
			return;
		}
		paths[npaths++] = line;
	}

	char root_real[NATIVE_OPS_MAX_PATH_BYTES];
	if (!resolve_root_dir(root_raw, root_real, sizeof root_real)) {
		free(io_buf);
		buf_err(out, "invalid or missing root directory");
		return;
	}

	buf_byte(&items, '[');
	for (size_t i = 0; i < npaths; i++) {
		if (i > 0) buf_byte(&items, ',');
		const char *rel = paths[i];
		count++;
		buf_str(&items, "{\"path\":");
		buf_json_cstr(&items, rel);

		char resolved[NATIVE_OPS_MAX_PATH_BYTES];
		if (!join_confined_read(root_real, rel, resolved, sizeof resolved)) {
			errors++;
			buf_str(&items, ",\"error\":\"path rejected\"}");
			continue;
		}
		FILE *f = fopen(resolved, "rb");
		if (!f) {
			errors++;
			buf_str(&items, ",\"error\":\"cannot open\"}");
			continue;
		}
		struct stat st;
		if (fstat(fileno(f), &st) != 0 || !S_ISREG(st.st_mode)) {
			fclose(f);
			errors++;
			buf_str(&items, ",\"error\":\"not a regular file\"}");
			continue;
		}
		if (st.st_size < 0 || (uint64_t)st.st_size > (uint64_t)NATIVE_OPS_MAX_FILE_BYTES) {
			fclose(f);
			errors++;
			buf_str(&items, ",\"error\":\"file too large\"}");
			continue;
		}

		uint64_t fnv = fnv1a64_init();
		sha256_ctx_t sha;
		if (do_sha) sha256_init(&sha);
		uint64_t total = 0;
		size_t r;
		int io_err = 0;
		while ((r = fread(io_buf, 1, 65536, f)) > 0) {
			if (total + r > NATIVE_OPS_MAX_FILE_BYTES) { io_err = 1; break; }
			if (do_fnv) fnv = fnv1a64_update(fnv, io_buf, r);
			if (do_sha) sha256_update(&sha, io_buf, r);
			total += r;
		}
		if (ferror(f)) io_err = 1;
		fclose(f);
		if (io_err) {
			errors++;
			buf_str(&items, ",\"error\":\"read failed\"}");
			continue;
		}

		buf_fmt(&items, ",\"size\":%llu", (unsigned long long)total);
		if (do_fnv) {
			buf_fmt(&items, ",\"fnv1a64\":\"%016llx\"", (unsigned long long)fnv);
		}
		if (do_sha) {
			unsigned char digest[32];
			char hex[65];
			sha256_final(&sha, digest);
			hex_encode_lower(digest, 32, hex);
			buf_str(&items, ",\"sha256\":\"");
			buf_str(&items, hex);
			buf_byte(&items, '"');
		}
		buf_byte(&items, '}');
	}
	buf_byte(&items, ']');
	free(io_buf);

	buf_fmt(out, "{\"ok\":1,\"count\":%llu,\"errors\":%llu,\"files\":",
	        (unsigned long long)count, (unsigned long long)errors);
	buf_put(out, items.p, items.n);
	buf_byte(out, '}');
	buf_free(&items);
}

/* ---------- PNG / DMI helpers ---------- */

static const unsigned char PNG_SIG[8] = { 137, 80, 78, 71, 13, 10, 26, 10 };

static int is_png_signature(const unsigned char *d, size_t n) {
	return n >= 8 && memcmp(d, PNG_SIG, 8) == 0;
}

#ifdef USE_ZLIB
static void png_write_chunk(buf_t *out, const char type[4], const unsigned char *data, size_t len) {
	buf_u32_be(out, (uint32_t)len);
	buf_put(out, type, 4);
	if (len) buf_put(out, data, len);
	buf_u32_be(out, crc32_chunk((const unsigned char *)type, data, len));
}
#endif

static int ztxt_is_description(const unsigned char *data, size_t len, size_t *out_comp_off, size_t *out_comp_len) {
	const char *kw = "Description";
	size_t kwlen = 11;
	if (len < kwlen + 2) return 0;
	if (memcmp(data, kw, kwlen) != 0) return 0;
	if (data[kwlen] != 0) return 0;
	if (data[kwlen + 1] != 0) return 0; /* compression method 0 = deflate/zlib */
	*out_comp_off = kwlen + 2;
	*out_comp_len = len - (kwlen + 2);
	return 1;
}

#ifdef USE_ZLIB
static int zlib_inflate_bounded(const unsigned char *in, size_t in_len, size_t max_out, buf_t *out) {
	z_stream zs;
	memset(&zs, 0, sizeof zs);
	zs.next_in = (Bytef *)in;
	zs.avail_in = (uInt)(in_len > UINT_MAX ? UINT_MAX : in_len);
	if (in_len > UINT_MAX) return 0;
	if (inflateInit(&zs) != Z_OK) return 0;
	unsigned char tmp[16384];
	int ret;
	do {
		zs.next_out = tmp;
		zs.avail_out = sizeof tmp;
		ret = inflate(&zs, Z_NO_FLUSH);
		if (ret != Z_OK && ret != Z_STREAM_END) {
			inflateEnd(&zs);
			return 0;
		}
		size_t produced = sizeof tmp - zs.avail_out;
		if (out->n + produced > max_out) {
			inflateEnd(&zs);
			return 0;
		}
		if (produced) buf_put(out, tmp, produced);
	} while (ret != Z_STREAM_END);
	inflateEnd(&zs);
	return 1;
}
#endif

static int strip_png_bytes(const unsigned char *in, size_t len, buf_t *out,
                           char removed_names[64][5], int *removed_count,
                           int *kept_ztxt, int *has_dmi_ztxt, int *crc_ok) {
	*removed_count = 0;
	*kept_ztxt = 0;
	*has_dmi_ztxt = 0;
	*crc_ok = 1;
	if (!is_png_signature(in, len)) return 0;
	buf_put(out, PNG_SIG, 8);
	size_t off = 8;
	int saw_ihdr = 0, saw_iend = 0;
	while (off < len) {
		if (len - off < 12) return 0;
		uint32_t clen = read_u32_be(in + off);
		if (clen > len - off - 12) return 0;
		const unsigned char *ctype = in + off + 4;
		const unsigned char *cdata = in + off + 8;
		uint32_t stored_crc = read_u32_be(in + off + 8 + clen);
		uint32_t calc_crc = crc32_chunk(ctype, cdata, clen);
		if (stored_crc != calc_crc) {
			*crc_ok = 0;
			return -2;
		}
		int is_drop = (memcmp(ctype, "tEXt", 4) == 0 ||
		               memcmp(ctype, "iTXt", 4) == 0 ||
		               memcmp(ctype, "tIME", 4) == 0);
		if (memcmp(ctype, "IHDR", 4) == 0) saw_ihdr = 1;
		if (memcmp(ctype, "IEND", 4) == 0) saw_iend = 1;
		if (memcmp(ctype, "zTXt", 4) == 0) {
			(*kept_ztxt)++;
			size_t co = 0, cl = 0;
			if (ztxt_is_description(cdata, clen, &co, &cl)) *has_dmi_ztxt = 1;
		}
		if (is_drop) {
			if (*removed_count < 64) {
				memcpy(removed_names[*removed_count], ctype, 4);
				removed_names[*removed_count][4] = '\0';
			}
			(*removed_count)++;
		} else {
			buf_put(out, in + off, (size_t)clen + 12);
		}
		off += (size_t)clen + 12;
		if (saw_iend) break;
	}
	return (saw_ihdr && saw_iend) ? 1 : 0;
}

typedef struct {
	char type[5];
	uint32_t count;
} chunk_stat_t;

static void record_chunk_stat(chunk_stat_t *stats, int *nstats, const unsigned char *ctype) {
	for (int i = 0; i < *nstats; i++) {
		if (memcmp(stats[i].type, ctype, 4) == 0) {
			stats[i].count++;
			return;
		}
	}
	if (*nstats < 32) {
		memcpy(stats[*nstats].type, ctype, 4);
		stats[*nstats].type[4] = '\0';
		stats[*nstats].count = 1;
		(*nstats)++;
	}
}

#ifdef USE_ZLIB
static void append_dmi_meta_json(const char *desc, size_t len, buf_t *out) {
	int cell_w = 0, cell_h = 0;
	buf_t states = { 0 };
	int cur_dirs = 1, cur_frames = 1;
	int have_state = 0;
	char cur_name[256] = "";
	size_t state_count = 0;

	buf_byte(&states, '[');
	size_t pos = 0;
	while (pos < len) {
		size_t nl = pos;
		while (nl < len && desc[nl] != '\n') nl++;
		size_t line_len = nl - pos;
		if (line_len > 0 && desc[pos + line_len - 1] == '\r') line_len--;
		const char *lp = desc + pos;
		while (line_len > 0 && (*lp == ' ' || *lp == '\t')) { lp++; line_len--; }
		pos = nl + 1;

		if (line_len == 0) continue;
		char line[512];
		size_t copy = line_len < sizeof line - 1 ? line_len : sizeof line - 1;
		memcpy(line, lp, copy);
		line[copy] = '\0';

		char *eq = strchr(line, '=');
		if (!eq) continue;
		*eq = '\0';
		char *k = line;
		char *v = eq + 1;
		while (*k && isspace((unsigned char)k[strlen(k) - 1])) k[strlen(k) - 1] = '\0';
		while (*v && isspace((unsigned char)*v)) v++;

		if (strcmp(k, "width") == 0 && !have_state) {
			cell_w = atoi(v);
		} else if (strcmp(k, "height") == 0 && !have_state) {
			cell_h = atoi(v);
		} else if (strcmp(k, "state") == 0) {
			if (have_state) {
				if (state_count > 0) buf_byte(&states, ',');
				buf_str(&states, "{\"name\":");
				buf_json_cstr(&states, cur_name);
				buf_fmt(&states, ",\"dirs\":%d,\"frames\":%d}", cur_dirs, cur_frames);
				state_count++;
			}
			have_state = 1;
			cur_dirs = 1;
			cur_frames = 1;
			if (v[0] == '"') {
				v++;
				size_t vl = strlen(v);
				if (vl > 0 && v[vl - 1] == '"') v[vl - 1] = '\0';
			}
			snprintf(cur_name, sizeof cur_name, "%s", v);
		} else if (strcmp(k, "dirs") == 0 && have_state) {
			cur_dirs = atoi(v);
		} else if (strcmp(k, "frames") == 0 && have_state) {
			cur_frames = atoi(v);
		}
	}
	if (have_state) {
		if (state_count > 0) buf_byte(&states, ',');
		buf_str(&states, "{\"name\":");
		buf_json_cstr(&states, cur_name);
		buf_fmt(&states, ",\"dirs\":%d,\"frames\":%d}", cur_dirs, cur_frames);
		state_count++;
	}
	buf_byte(&states, ']');

	buf_fmt(out, ",\"dmi\":{\"cell_width\":%d,\"cell_height\":%d,\"state_count\":%llu,\"states\":",
	        cell_w, cell_h, (unsigned long long)state_count);
	buf_put(out, states.p, states.n);
	buf_byte(out, '}');
	buf_free(&states);
}
#endif

static int inspect_png_bytes(const unsigned char *in, size_t len, buf_t *out) {
	if (!is_png_signature(in, len)) return 0;
	uint32_t width = 0, height = 0;
	int bit_depth = 0, color_type = 0, compression = 0, filter = 0, interlace = 0;
	int saw_ihdr = 0, saw_iend = 0, crc_ok = 1;
	int has_dmi_ztxt = 0;
	size_t ztxt_comp_off = 0, ztxt_comp_len = 0;
	const unsigned char *ztxt_comp_ptr = NULL;
	chunk_stat_t stats[32];
	int nstats = 0;

	size_t off = 8;
	while (off < len) {
		if (len - off < 12) return 0;
		uint32_t clen = read_u32_be(in + off);
		if (clen > len - off - 12) return 0;
		const unsigned char *ctype = in + off + 4;
		const unsigned char *cdata = in + off + 8;
		uint32_t stored_crc = read_u32_be(in + off + 8 + clen);
		uint32_t calc_crc = crc32_chunk(ctype, cdata, clen);
		if (stored_crc != calc_crc) crc_ok = 0;
		record_chunk_stat(stats, &nstats, ctype);

		if (memcmp(ctype, "IHDR", 4) == 0) {
			if (clen != 13) return 0;
			width = read_u32_be(cdata);
			height = read_u32_be(cdata + 4);
			bit_depth = cdata[8];
			color_type = cdata[9];
			compression = cdata[10];
			filter = cdata[11];
			interlace = cdata[12];
			saw_ihdr = 1;
		} else if (memcmp(ctype, "zTXt", 4) == 0 && !has_dmi_ztxt) {
			if (ztxt_is_description(cdata, clen, &ztxt_comp_off, &ztxt_comp_len)) {
				has_dmi_ztxt = 1;
				ztxt_comp_ptr = cdata + ztxt_comp_off;
			}
		} else if (memcmp(ctype, "IEND", 4) == 0) {
			saw_iend = 1;
		}
		off += (size_t)clen + 12;
		if (saw_iend) break;
	}
	if (!saw_ihdr || !saw_iend) return 0;

	buf_fmt(out, ",\"bytes\":%llu,\"width\":%u,\"height\":%u,\"bit_depth\":%d,\"color_type\":%d,"
	        "\"compression\":%d,\"filter\":%d,\"interlace\":%d,\"crc_ok\":%d,\"has_dmi_ztxt\":%d",
	        (unsigned long long)len, width, height, bit_depth, color_type,
	        compression, filter, interlace, crc_ok, has_dmi_ztxt);
	if (has_dmi_ztxt) {
		buf_fmt(out, ",\"ztxt_compressed_bytes\":%llu", (unsigned long long)ztxt_comp_len);
	}
	buf_str(out, ",\"chunks\":{");
	for (int i = 0; i < nstats; i++) {
		if (i > 0) buf_byte(out, ',');
		buf_json_cstr(out, stats[i].type);
		buf_fmt(out, ":%u", stats[i].count);
	}
	buf_byte(out, '}');
#ifdef USE_ZLIB
	if (has_dmi_ztxt && crc_ok && ztxt_comp_ptr) {
		buf_t desc = { 0 };
		if (zlib_inflate_bounded(ztxt_comp_ptr, ztxt_comp_len, NATIVE_OPS_MAX_ZTXT_BYTES, &desc)) {
			append_dmi_meta_json((const char *)desc.p, desc.n, out);
		}
		buf_free(&desc);
	}
#else
	(void)ztxt_comp_ptr;
#endif
	return 1;
}

/* ---------- OP_DMI_STRIP_BATCH ---------- */

static void handle_dmi_strip_batch(unsigned char *raw_payload, size_t payload_len, buf_t *out) {
	/* Direct raw PNG binary mode: return stripped PNG bytes directly. */
	if (is_png_signature(raw_payload, payload_len)) {
		char removed[64][5];
		int rcount = 0, kept = 0, has_dmi = 0, crc_ok = 0;
		buf_t stripped = { 0 };
		int rc = strip_png_bytes(raw_payload, payload_len, &stripped, removed, &rcount, &kept, &has_dmi, &crc_ok);
		if (rc == -2) {
			buf_free(&stripped);
			buf_err(out, "CRC32 verification failed");
			return;
		}
		if (rc != 1) {
			buf_free(&stripped);
			buf_err(out, "invalid PNG data");
			return;
		}
		buf_put(out, stripped.p, stripped.n);
		buf_free(&stripped);
		return;
	}

	char root_raw[NATIVE_OPS_MAX_PATH_BYTES] = "";
	char out_dir_raw[NATIVE_OPS_MAX_PATH_BYTES] = "";
	int in_place = 0;
	char *entries[NATIVE_OPS_MAX_BATCH_FILES];
	size_t nentries = 0;
	int opts_done = 0;

	char *cur = (char *)raw_payload;
	char *line;
	while ((line = next_line(&cur)) != NULL) {
		if (!line[0]) continue;
		if (!opts_done && nentries == 0) {
			if (strcmp(line, "--") == 0) {
				opts_done = 1;
				continue;
			}
			if (strncmp(line, "root=", 5) == 0) {
				if (strlen(line + 5) >= sizeof root_raw) { buf_err(out, "root path too long"); return; }
				strcpy(root_raw, line + 5);
				continue;
			}
			if (strncmp(line, "out_dir=", 8) == 0) {
				if (strlen(line + 8) >= sizeof out_dir_raw) { buf_err(out, "out_dir path too long"); return; }
				strcpy(out_dir_raw, line + 8);
				continue;
			}
			if (strncmp(line, "in_place=", 9) == 0) {
				in_place = (line[9] == '1');
				continue;
			}
		}
		if (nentries >= NATIVE_OPS_MAX_BATCH_FILES) {
			buf_err(out, "too many items in batch");
			return;
		}
		entries[nentries++] = line;
	}

	char root_real[NATIVE_OPS_MAX_PATH_BYTES] = "";
	char out_real[NATIVE_OPS_MAX_PATH_BYTES] = "";
	int have_file = 0;
	for (size_t i = 0; i < nentries; i++) {
		if (strncmp(entries[i], "b64:", 4) != 0) { have_file = 1; break; }
	}
	if (have_file && !resolve_root_dir(root_raw, root_real, sizeof root_real)) {
		buf_err(out, "invalid or missing root directory");
		return;
	}
	if (out_dir_raw[0] && !resolve_root_dir(out_dir_raw, out_real, sizeof out_real)) {
		buf_err(out, "invalid out_dir directory");
		return;
	}

	size_t count = 0, errors = 0, total_removed = 0;
	int64_t total_saved = 0;
	buf_t items = { 0 };
	buf_byte(&items, '[');

	for (size_t i = 0; i < nentries; i++) {
		if (i > 0) buf_byte(&items, ',');
		count++;
		const char *entry = entries[i];
		int is_b64 = (strncmp(entry, "b64:", 4) == 0);
		const char *arg = is_b64 ? entry + 4 : (strncmp(entry, "file:", 5) == 0 ? entry + 5 : entry);

		buf_str(&items, "{\"input\":");
		buf_json_cstr(&items, is_b64 ? "b64" : arg);

		unsigned char *in_data = NULL;
		size_t in_len = 0;
		buf_t decoded = { 0 };
		char src_resolved[NATIVE_OPS_MAX_PATH_BYTES] = "";

		if (is_b64) {
			if (!b64_decode_buf(arg, strlen(arg), &decoded)) {
				buf_free(&decoded);
				errors++;
				buf_str(&items, ",\"error\":\"invalid base64\"}");
				continue;
			}
			in_data = decoded.p;
			in_len = decoded.n;
		} else {
			if (!join_confined_read(root_real, arg, src_resolved, sizeof src_resolved)) {
				errors++;
				buf_str(&items, ",\"error\":\"path rejected\"}");
				continue;
			}
			int rr = read_file_bounded(src_resolved, NATIVE_OPS_MAX_FILE_BYTES, &in_data, &in_len);
			if (rr <= 0) {
				errors++;
				buf_str(&items, rr == -2 ? ",\"error\":\"file too large\"}" : ",\"error\":\"read failed\"}");
				continue;
			}
		}

		char removed[64][5];
		int rcount = 0, kept_ztxt = 0, has_dmi = 0, crc_ok = 0;
		buf_t stripped = { 0 };
		int rc = strip_png_bytes(in_data, in_len, &stripped, removed, &rcount, &kept_ztxt, &has_dmi, &crc_ok);
		if (is_b64) buf_free(&decoded);
		else free(in_data);

		if (rc == -2) {
			buf_free(&stripped);
			errors++;
			buf_str(&items, ",\"crc_ok\":0,\"error\":\"CRC32 mismatch\"}");
			continue;
		}
		if (rc != 1) {
			buf_free(&stripped);
			errors++;
			buf_str(&items, ",\"error\":\"invalid PNG\"}");
			continue;
		}

		int wrote = 0;
		if (!is_b64 && (out_real[0] || in_place)) {
			char dst[NATIVE_OPS_MAX_PATH_BYTES];
			if (out_real[0]) {
				if (!join_confined_write(out_real, arg, 1, dst, sizeof dst)) {
					buf_free(&stripped);
					errors++;
					buf_str(&items, ",\"error\":\"output path rejected\"}");
					continue;
				}
			} else {
				if (!join_confined_write(root_real, arg, 0, dst, sizeof dst)) {
					buf_free(&stripped);
					errors++;
					buf_str(&items, ",\"error\":\"output path rejected\"}");
					continue;
				}
			}
			if (!write_file_atomic(dst, stripped.p, stripped.n)) {
				buf_free(&stripped);
				errors++;
				buf_str(&items, ",\"error\":\"write failed\"}");
				continue;
			}
			wrote = 1;
		}

		total_removed += (size_t)rcount;
		total_saved += (int64_t)in_len - (int64_t)stripped.n;
		buf_fmt(&items, ",\"bytes_in\":%llu,\"bytes_out\":%llu,\"kept_ztxt\":%d,\"has_dmi_ztxt\":%d,"
		        "\"crc_ok\":1,\"wrote\":%d,\"removed\":[",
		        (unsigned long long)in_len, (unsigned long long)stripped.n,
		        kept_ztxt, has_dmi, wrote);
		int limit = rcount < 64 ? rcount : 64;
		for (int k = 0; k < limit; k++) {
			if (k > 0) buf_byte(&items, ',');
			buf_json_cstr(&items, removed[k]);
		}
		buf_byte(&items, ']');
		if (is_b64) {
			buf_str(&items, ",\"b64\":\"");
			b64_encode_buf(stripped.p, stripped.n, &items);
			buf_byte(&items, '"');
		}
		buf_byte(&items, '}');
		buf_free(&stripped);
	}
	buf_byte(&items, ']');

	buf_fmt(out, "{\"ok\":1,\"count\":%llu,\"errors\":%llu,\"stripped_chunks\":%llu,\"bytes_saved\":%lld,\"items\":",
	        (unsigned long long)count, (unsigned long long)errors,
	        (unsigned long long)total_removed, (long long)total_saved);
	buf_put(out, items.p, items.n);
	buf_byte(out, '}');
	buf_free(&items);
}

/* ---------- OP_DMI_INFO_BATCH ---------- */

static void handle_dmi_info_batch(unsigned char *raw_payload, size_t payload_len, buf_t *out) {
	if (is_png_signature(raw_payload, payload_len)) {
		buf_str(out, "{\"ok\":1");
		if (!inspect_png_bytes(raw_payload, payload_len, out)) {
			buf_err(out, "invalid PNG data");
			return;
		}
		buf_byte(out, '}');
		return;
	}

	char root_raw[NATIVE_OPS_MAX_PATH_BYTES] = "";
	char *entries[NATIVE_OPS_MAX_BATCH_FILES];
	size_t nentries = 0;
	int opts_done = 0;

	char *cur = (char *)raw_payload;
	char *line;
	while ((line = next_line(&cur)) != NULL) {
		if (!line[0]) continue;
		if (!opts_done && nentries == 0) {
			if (strcmp(line, "--") == 0) {
				opts_done = 1;
				continue;
			}
			if (strncmp(line, "root=", 5) == 0) {
				if (strlen(line + 5) >= sizeof root_raw) { buf_err(out, "root path too long"); return; }
				strcpy(root_raw, line + 5);
				continue;
			}
		}
		if (nentries >= NATIVE_OPS_MAX_BATCH_FILES) {
			buf_err(out, "too many items in batch");
			return;
		}
		entries[nentries++] = line;
	}

	char root_real[NATIVE_OPS_MAX_PATH_BYTES] = "";
	int have_file = 0;
	for (size_t i = 0; i < nentries; i++) {
		if (strncmp(entries[i], "b64:", 4) != 0) { have_file = 1; break; }
	}
	if (have_file && !resolve_root_dir(root_raw, root_real, sizeof root_real)) {
		buf_err(out, "invalid or missing root directory");
		return;
	}

	size_t count = 0, errors = 0;
	buf_t items = { 0 };
	buf_byte(&items, '[');

	for (size_t i = 0; i < nentries; i++) {
		if (i > 0) buf_byte(&items, ',');
		count++;
		const char *entry = entries[i];
		int is_b64 = (strncmp(entry, "b64:", 4) == 0);
		const char *arg = is_b64 ? entry + 4 : (strncmp(entry, "file:", 5) == 0 ? entry + 5 : entry);

		buf_str(&items, "{\"input\":");
		buf_json_cstr(&items, is_b64 ? "b64" : arg);

		unsigned char *in_data = NULL;
		size_t in_len = 0;
		buf_t decoded = { 0 };

		if (is_b64) {
			if (!b64_decode_buf(arg, strlen(arg), &decoded)) {
				buf_free(&decoded);
				errors++;
				buf_str(&items, ",\"error\":\"invalid base64\"}");
				continue;
			}
			in_data = decoded.p;
			in_len = decoded.n;
		} else {
			char src_resolved[NATIVE_OPS_MAX_PATH_BYTES];
			if (!join_confined_read(root_real, arg, src_resolved, sizeof src_resolved)) {
				errors++;
				buf_str(&items, ",\"error\":\"path rejected\"}");
				continue;
			}
			int rr = read_file_bounded(src_resolved, NATIVE_OPS_MAX_FILE_BYTES, &in_data, &in_len);
			if (rr <= 0) {
				errors++;
				buf_str(&items, rr == -2 ? ",\"error\":\"file too large\"}" : ",\"error\":\"read failed\"}");
				continue;
			}
		}

		size_t mark = items.n;
		if (!inspect_png_bytes(in_data, in_len, &items)) {
			items.n = mark;
			errors++;
			buf_str(&items, ",\"error\":\"invalid PNG\"}");
		} else {
			buf_byte(&items, '}');
		}
		if (is_b64) buf_free(&decoded);
		else free(in_data);
	}
	buf_byte(&items, ']');

	buf_fmt(out, "{\"ok\":1,\"count\":%llu,\"errors\":%llu,\"items\":",
	        (unsigned long long)count, (unsigned long long)errors);
	buf_put(out, items.p, items.n);
	buf_byte(out, '}');
	buf_free(&items);
}

/* ---------- OP_PNG_GREYSCALE_BATCH (optional zlib) ---------- */

#ifdef USE_ZLIB
static int paeth_predictor(int a, int b, int c) {
	int p = a + b - c;
	int pa = abs(p - a);
	int pb = abs(p - b);
	int pc = abs(p - c);
	if (pa <= pb && pa <= pc) return a;
	if (pb <= pc) return b;
	return c;
}

static int greyscale_png_bytes(const unsigned char *in, size_t len, buf_t *out,
                               uint32_t *out_w, uint32_t *out_h, const char **err_msg) {
	*err_msg = "invalid PNG";
	if (!is_png_signature(in, len)) return 0;

	uint32_t w = 0, h = 0;
	int bit_depth = 0, color_type = 0, interlace = 0, saw_ihdr = 0, saw_iend = 0;
	const unsigned char *plte = NULL;
	size_t plte_len = 0;
	const unsigned char *trns = NULL;
	size_t trns_len = 0;
	buf_t idat = { 0 };
	buf_t kept_ztxt = { 0 };
	size_t off = 8;

	while (off < len) {
		if (len - off < 12) { buf_free(&idat); buf_free(&kept_ztxt); return 0; }
		uint32_t clen = read_u32_be(in + off);
		if (clen > len - off - 12) { buf_free(&idat); buf_free(&kept_ztxt); return 0; }
		const unsigned char *ctype = in + off + 4;
		const unsigned char *cdata = in + off + 8;
		uint32_t stored_crc = read_u32_be(in + off + 8 + clen);
		if (stored_crc != crc32_chunk(ctype, cdata, clen)) {
			buf_free(&idat);
			buf_free(&kept_ztxt);
			*err_msg = "CRC32 mismatch";
			return 0;
		}
		if (memcmp(ctype, "IHDR", 4) == 0) {
			if (clen != 13) { buf_free(&idat); buf_free(&kept_ztxt); return 0; }
			w = read_u32_be(cdata);
			h = read_u32_be(cdata + 4);
			bit_depth = cdata[8];
			color_type = cdata[9];
			interlace = cdata[12];
			saw_ihdr = 1;
		} else if (memcmp(ctype, "PLTE", 4) == 0) {
			plte = cdata;
			plte_len = clen;
		} else if (memcmp(ctype, "tRNS", 4) == 0) {
			trns = cdata;
			trns_len = clen;
		} else if (memcmp(ctype, "IDAT", 4) == 0) {
			buf_put(&idat, cdata, clen);
		} else if (memcmp(ctype, "zTXt", 4) == 0) {
			size_t co = 0, cl = 0;
			if (ztxt_is_description(cdata, clen, &co, &cl)) {
				buf_put(&kept_ztxt, in + off, (size_t)clen + 12);
			}
		} else if (memcmp(ctype, "IEND", 4) == 0) {
			saw_iend = 1;
		}
		off += (size_t)clen + 12;
		if (saw_iend) break;
	}

	if (!saw_ihdr || !saw_iend || idat.n == 0) {
		buf_free(&idat);
		buf_free(&kept_ztxt);
		return 0;
	}
	if (w == 0 || h == 0 || w > NATIVE_OPS_MAX_PNG_DIM || h > NATIVE_OPS_MAX_PNG_DIM ||
	    (uint64_t)w * (uint64_t)h > (uint64_t)NATIVE_OPS_MAX_PNG_PIXELS) {
		buf_free(&idat);
		buf_free(&kept_ztxt);
		*err_msg = "PNG dimensions out of bounds";
		return 0;
	}
	if (bit_depth != 8 || interlace != 0) {
		buf_free(&idat);
		buf_free(&kept_ztxt);
		*err_msg = "unsupported PNG bit depth or interlace";
		return 0;
	}

	size_t bpp = 0;
	if (color_type == 0) bpp = 1;
	else if (color_type == 2) bpp = 3;
	else if (color_type == 3) {
		if (!plte || plte_len < 3 || (plte_len % 3) != 0) {
			buf_free(&idat);
			buf_free(&kept_ztxt);
			*err_msg = "missing or invalid PLTE";
			return 0;
		}
		bpp = 1;
	} else if (color_type == 4) bpp = 2;
	else if (color_type == 6) bpp = 4;
	else {
		buf_free(&idat);
		buf_free(&kept_ztxt);
		*err_msg = "unsupported PNG color type";
		return 0;
	}

	size_t stride = (size_t)w * bpp;
	size_t raw_size = (size_t)h * (stride + 1);
	buf_t raw = { 0 };
	if (!zlib_inflate_bounded(idat.p, idat.n, raw_size, &raw) || raw.n != raw_size) {
		buf_free(&idat);
		buf_free(&kept_ztxt);
		buf_free(&raw);
		*err_msg = "IDAT inflate failed";
		return 0;
	}
	buf_free(&idat);

	/* Unfilter scanlines in place. */
	unsigned char *prev = xmalloc(stride);
	memset(prev, 0, stride);
	for (uint32_t y = 0; y < h; y++) {
		unsigned char *row = raw.p + (size_t)y * (stride + 1);
		unsigned char ftype = row[0];
		unsigned char *px = row + 1;
		if (ftype == 0) {
			/* None */
		} else if (ftype == 1) {
			for (size_t x = bpp; x < stride; x++) px[x] = (unsigned char)(px[x] + px[x - bpp]);
		} else if (ftype == 2) {
			for (size_t x = 0; x < stride; x++) px[x] = (unsigned char)(px[x] + prev[x]);
		} else if (ftype == 3) {
			for (size_t x = 0; x < stride; x++) {
				int a = x >= bpp ? px[x - bpp] : 0;
				int b = prev[x];
				px[x] = (unsigned char)(px[x] + ((a + b) >> 1));
			}
		} else if (ftype == 4) {
			for (size_t x = 0; x < stride; x++) {
				int a = x >= bpp ? px[x - bpp] : 0;
				int b = prev[x];
				int c = x >= bpp ? prev[x - bpp] : 0;
				px[x] = (unsigned char)(px[x] + paeth_predictor(a, b, c));
			}
		} else {
			free(prev);
			buf_free(&raw);
			buf_free(&kept_ztxt);
			*err_msg = "invalid scanline filter";
			return 0;
		}
		memcpy(prev, px, stride);
	}
	free(prev);

	/* Build uniform 8-bit RGBA greyscale scanlines (filter 0). */
	size_t out_stride = (size_t)w * 4;
	size_t out_raw_size = (size_t)h * (out_stride + 1);
	unsigned char *out_raw = xmalloc(out_raw_size);
	for (uint32_t y = 0; y < h; y++) {
		const unsigned char *src = raw.p + (size_t)y * (stride + 1) + 1;
		unsigned char *dst = out_raw + (size_t)y * (out_stride + 1);
		dst[0] = 0;
		dst++;
		for (uint32_t x = 0; x < w; x++) {
			unsigned char luma = 0, a = 255;
			if (color_type == 0) {
				luma = src[x];
			} else if (color_type == 2) {
				const unsigned char *p = src + (size_t)x * 3;
				luma = (unsigned char)((299u * p[0] + 587u * p[1] + 114u * p[2] + 500u) / 1000u);
			} else if (color_type == 3) {
				unsigned char idx = src[x];
				if ((size_t)idx * 3 + 2 < plte_len) {
					const unsigned char *p = plte + (size_t)idx * 3;
					luma = (unsigned char)((299u * p[0] + 587u * p[1] + 114u * p[2] + 500u) / 1000u);
				}
				if (trns && idx < trns_len) a = trns[idx];
			} else if (color_type == 4) {
				luma = src[(size_t)x * 2];
				a = src[(size_t)x * 2 + 1];
			} else if (color_type == 6) {
				const unsigned char *p = src + (size_t)x * 4;
				luma = (unsigned char)((299u * p[0] + 587u * p[1] + 114u * p[2] + 500u) / 1000u);
				a = p[3];
			}
			dst[(size_t)x * 4 + 0] = luma;
			dst[(size_t)x * 4 + 1] = luma;
			dst[(size_t)x * 4 + 2] = luma;
			dst[(size_t)x * 4 + 3] = a;
		}
	}
	buf_free(&raw);

	uLongf comp_cap = compressBound((uLong)out_raw_size);
	unsigned char *comp = xmalloc((size_t)comp_cap);
	if (compress2(comp, &comp_cap, out_raw, (uLong)out_raw_size, 1) != Z_OK) {
		free(out_raw);
		free(comp);
		buf_free(&kept_ztxt);
		*err_msg = "zlib compress failed";
		return 0;
	}
	free(out_raw);

	buf_put(out, PNG_SIG, 8);
	unsigned char ihdr[13];
	ihdr[0] = (unsigned char)(w >> 24); ihdr[1] = (unsigned char)(w >> 16);
	ihdr[2] = (unsigned char)(w >> 8);  ihdr[3] = (unsigned char)w;
	ihdr[4] = (unsigned char)(h >> 24); ihdr[5] = (unsigned char)(h >> 16);
	ihdr[6] = (unsigned char)(h >> 8);  ihdr[7] = (unsigned char)h;
	ihdr[8] = 8; /* bit depth */
	ihdr[9] = 6; /* RGBA */
	ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
	png_write_chunk(out, "IHDR", ihdr, 13);
	if (kept_ztxt.n) buf_put(out, kept_ztxt.p, kept_ztxt.n);
	png_write_chunk(out, "IDAT", comp, (size_t)comp_cap);
	png_write_chunk(out, "IEND", NULL, 0);
	free(comp);
	buf_free(&kept_ztxt);
	*out_w = w;
	*out_h = h;
	return 1;
}

static void handle_png_greyscale_batch(unsigned char *raw_payload, size_t payload_len, buf_t *out) {
	if (is_png_signature(raw_payload, payload_len)) {
		uint32_t w = 0, h = 0;
		const char *err = NULL;
		buf_t grey = { 0 };
		if (!greyscale_png_bytes(raw_payload, payload_len, &grey, &w, &h, &err)) {
			buf_free(&grey);
			buf_err(out, "%s", err);
			return;
		}
		buf_put(out, grey.p, grey.n);
		buf_free(&grey);
		return;
	}

	char root_raw[NATIVE_OPS_MAX_PATH_BYTES] = "";
	char out_dir_raw[NATIVE_OPS_MAX_PATH_BYTES] = "";
	char *entries[NATIVE_OPS_MAX_BATCH_FILES];
	size_t nentries = 0;
	int opts_done = 0;

	char *cur = (char *)raw_payload;
	char *line;
	while ((line = next_line(&cur)) != NULL) {
		if (!line[0]) continue;
		if (!opts_done && nentries == 0) {
			if (strcmp(line, "--") == 0) {
				opts_done = 1;
				continue;
			}
			if (strncmp(line, "root=", 5) == 0) {
				if (strlen(line + 5) >= sizeof root_raw) { buf_err(out, "root path too long"); return; }
				strcpy(root_raw, line + 5);
				continue;
			}
			if (strncmp(line, "out_dir=", 8) == 0) {
				if (strlen(line + 8) >= sizeof out_dir_raw) { buf_err(out, "out_dir path too long"); return; }
				strcpy(out_dir_raw, line + 8);
				continue;
			}
		}
		if (nentries >= NATIVE_OPS_MAX_BATCH_FILES) {
			buf_err(out, "too many items in batch");
			return;
		}
		entries[nentries++] = line;
	}

	char root_real[NATIVE_OPS_MAX_PATH_BYTES] = "";
	char out_real[NATIVE_OPS_MAX_PATH_BYTES] = "";
	int have_file = 0;
	for (size_t i = 0; i < nentries; i++) {
		if (strncmp(entries[i], "b64:", 4) != 0) { have_file = 1; break; }
	}
	if (have_file && !resolve_root_dir(root_raw, root_real, sizeof root_real)) {
		buf_err(out, "invalid or missing root directory");
		return;
	}
	if (out_dir_raw[0] && !resolve_root_dir(out_dir_raw, out_real, sizeof out_real)) {
		buf_err(out, "invalid out_dir directory");
		return;
	}

	size_t count = 0, errors = 0;
	buf_t items = { 0 };
	buf_byte(&items, '[');

	for (size_t i = 0; i < nentries; i++) {
		if (i > 0) buf_byte(&items, ',');
		count++;
		const char *entry = entries[i];
		int is_b64 = (strncmp(entry, "b64:", 4) == 0);
		const char *arg = is_b64 ? entry + 4 : (strncmp(entry, "file:", 5) == 0 ? entry + 5 : entry);

		buf_str(&items, "{\"input\":");
		buf_json_cstr(&items, is_b64 ? "b64" : arg);

		unsigned char *in_data = NULL;
		size_t in_len = 0;
		buf_t decoded = { 0 };
		if (is_b64) {
			if (!b64_decode_buf(arg, strlen(arg), &decoded)) {
				buf_free(&decoded);
				errors++;
				buf_str(&items, ",\"error\":\"invalid base64\"}");
				continue;
			}
			in_data = decoded.p;
			in_len = decoded.n;
		} else {
			char src_resolved[NATIVE_OPS_MAX_PATH_BYTES];
			if (!join_confined_read(root_real, arg, src_resolved, sizeof src_resolved)) {
				errors++;
				buf_str(&items, ",\"error\":\"path rejected\"}");
				continue;
			}
			int rr = read_file_bounded(src_resolved, NATIVE_OPS_MAX_FILE_BYTES, &in_data, &in_len);
			if (rr <= 0) {
				errors++;
				buf_str(&items, rr == -2 ? ",\"error\":\"file too large\"}" : ",\"error\":\"read failed\"}");
				continue;
			}
		}

		uint32_t w = 0, h = 0;
		const char *err = NULL;
		buf_t grey = { 0 };
		int ok = greyscale_png_bytes(in_data, in_len, &grey, &w, &h, &err);
		if (is_b64) buf_free(&decoded);
		else free(in_data);

		if (!ok) {
			buf_free(&grey);
			errors++;
			buf_str(&items, ",\"error\":");
			buf_json_cstr(&items, err);
			buf_byte(&items, '}');
			continue;
		}

		int wrote = 0;
		if (!is_b64 && out_real[0]) {
			char dst[NATIVE_OPS_MAX_PATH_BYTES];
			if (!join_confined_write(out_real, arg, 1, dst, sizeof dst) ||
			    !write_file_atomic(dst, grey.p, grey.n)) {
				buf_free(&grey);
				errors++;
				buf_str(&items, ",\"error\":\"write failed\"}");
				continue;
			}
			wrote = 1;
		}

		buf_fmt(&items, ",\"width\":%u,\"height\":%u,\"bytes_in\":%llu,\"bytes_out\":%llu,\"wrote\":%d",
		        w, h, (unsigned long long)in_len, (unsigned long long)grey.n, wrote);
		if (!wrote) {
			buf_str(&items, ",\"b64\":\"");
			b64_encode_buf(grey.p, grey.n, &items);
			buf_byte(&items, '"');
		}
		buf_byte(&items, '}');
		buf_free(&grey);
	}
	buf_byte(&items, ']');

	buf_fmt(out, "{\"ok\":1,\"count\":%llu,\"errors\":%llu,\"items\":",
	        (unsigned long long)count, (unsigned long long)errors);
	buf_put(out, items.p, items.n);
	buf_byte(out, '}');
	buf_free(&items);
}
#endif

/* ---------- OP_VERSION ---------- */

static void handle_version(buf_t *out) {
#ifdef USE_ZLIB
	const int has_zlib = 1;
	const char *caps = "[\"ping\",\"version\",\"noise_grid\",\"hash_batch\",\"dmi_strip_batch\",\"dmi_info_batch\",\"png_greyscale_batch\"]";
#else
	const int has_zlib = 0;
	const char *caps = "[\"ping\",\"version\",\"noise_grid\",\"hash_batch\",\"dmi_strip_batch\",\"dmi_info_batch\"]";
#endif
	buf_fmt(out, "{\"name\":\"civ13-native-ops-helper\",\"version\":%u,\"protocol\":%u,\"zlib\":%d,\"peak_rss_kb\":%ld,\"caps\":%s}",
	        NATIVE_OPS_VERSION, NATIVE_OPS_PROTOCOL, has_zlib, peak_rss_kb(), caps);
}

/* ---------- framed pipe loop ---------- */

static int read_exact(void *dst, size_t n) {
	unsigned char *p = dst;
	while (n) {
		size_t r = fread(p, 1, n, stdin);
		if (r == 0) return 0;
		p += r;
		n -= r;
	}
	return 1;
}

static int write_exact(const void *src, size_t n) {
	const unsigned char *p = src;
	while (n) {
		size_t w = fwrite(p, 1, n, stdout);
		if (w == 0) return 0;
		p += w;
		n -= w;
	}
	return 1;
}

static int send_reply(const unsigned char *data, size_t len) {
	if (len > NATIVE_OPS_MAX_REPLY_BYTES) {
		static const char err[] = "ERR:reply too large";
		unsigned char h[4];
		write_u32_le(h, (uint32_t)(sizeof err - 1));
		return write_exact(h, 4) && write_exact(err, sizeof err - 1) && fflush(stdout) == 0;
	}
	unsigned char h[4];
	write_u32_le(h, (uint32_t)len);
	return write_exact(h, 4) && (!len || write_exact(data, len)) && fflush(stdout) == 0;
}

int main(void) {
#ifdef _WIN32
	_setmode(_fileno(stdin), _O_BINARY);
	_setmode(_fileno(stdout), _O_BINARY);
#endif
	unsigned char hdr[5];
	buf_t reply = { 0 };

	while (read_exact(hdr, 5)) {
		unsigned char op = hdr[0];
		uint32_t len = read_u32_le(hdr + 1);
		if (len > NATIVE_OPS_MAX_PAYLOAD_BYTES) {
			buf_err(&reply, "payload too large");
			send_reply(reply.p, reply.n);
			break;
		}
		unsigned char *payload = xmalloc((size_t)len + 1);
		if (len && !read_exact(payload, len)) {
			free(payload);
			break;
		}
		payload[len] = '\0';

		reply.n = 0;
		switch (op) {
		case OP_PING:
			buf_str(&reply, "PONG");
			break;
		case OP_VERSION:
			handle_version(&reply);
			break;
		case OP_NOISE_GRID:
			handle_noise_grid((char *)payload, &reply);
			break;
		case OP_HASH_BATCH:
			handle_hash_batch((char *)payload, &reply);
			break;
		case OP_DMI_STRIP_BATCH:
			handle_dmi_strip_batch(payload, len, &reply);
			break;
		case OP_DMI_INFO_BATCH:
			handle_dmi_info_batch(payload, len, &reply);
			break;
		case OP_PNG_GREYSCALE_BATCH:
#ifdef USE_ZLIB
			handle_png_greyscale_batch(payload, len, &reply);
#else
			buf_err(&reply, "zlib not enabled in this build");
#endif
			break;
		case OP_QUIT:
			buf_str(&reply, "OK");
			send_reply(reply.p, reply.n);
			free(payload);
			buf_free(&reply);
			return 0;
		default:
			buf_err(&reply, "unknown op");
			break;
		}

		free(payload);
		if (!send_reply(reply.p, reply.n)) break;
	}

	buf_free(&reply);
	return 0;
}
