/* Civ13 stream save shim: the 32-bit library Dream Daemon loads with call_ext.
 *
 * It holds no save data. Each session spawns the 64-bit savestream_helper
 * and forwards framed requests to it, so the save tree, its index and its
 * validation state live in the helper's address space instead of dd.exe's.
 *
 * Classic call_ext interface: every export is  char *fn(int argc, char **argv)
 * and returns text that stays valid until the next call.
 *
 *   savestream_open(mode, file, helper)  -> "<id>" or "ERR:..."   mode = write|read
 *   savestream_write(id[, part...])      -> "OK" or "ERR:..."  (parts joined; one batch in flight)
 *   savestream_finish(id, force)         -> JSON summary from the helper
 *   savestream_abort(id)                 -> "OK"
 *   savestream_get(id, path)             -> wire token, "?" if absent
 *   savestream_dir(id, path)             -> L token of child names
 *   savestream_iter(id, "start;max")     -> "<next>;" then W records in path order
 *   savestream_text(id, base[\nfirst\nlast]) -> subtree as savefile text (see OP_TEXT)
 *   savestream_preflight(id, [opts])     -> JSON structural preflight summary (see OP_PREFLIGHT)
 *   savestream_seed_blobs(id, prev_file) -> JSON cross-save blob seed summary (see OP_SEED_BLOBS)
 *   savestream_stats(id)                 -> JSON
 *   savestream_close(id)                 -> "OK"
 *   savestream_version()                 -> identity string
 *
 * So a slow disk never stops the world, the game can ask whether a reply is
 * there before it reads one, and leave whole-file work to a thread:
 *
 *   savestream_waiting(id)               -> "1" while the helper still owes a reply, else "0"
 *   savestream_finish_begin(id, force)   -> "OK"; then savestream_finish_result(id) for the summary
 *   savestream_file_read(path, stamp)    -> "<job>": reads a text file unless its stamp is unchanged
 *   savestream_file_copy(from, to)       -> "<job>": copies a file, replacing the target
 *   savestream_file_result(job)          -> "WAIT", "SAME", "NONE" (no such file), "OK" (copied),
 *                                           "DATA<stamp>\n<text>" or "ERR:..."; ends the job unless WAIT
 *   savestream_file_reset()              -> "OK": drops the jobs of an earlier world in this process
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#define EXPORT __declspec(dllexport)
#else
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#define EXPORT __attribute__((visibility("default")))
#endif
#include "savestream_format.h"

#define SHIM_IDENTITY "civ13-savestream-shim;format=1;protocol=3;files=1;preflight=1;blobseed=1;native=1"
#define MAX_SESSIONS 8

typedef struct {
	int used;
	int pending; /* a write reply is still owed by the helper */
	int finishing; /* the summary of a finish is still owed by the helper */
	char pending_error[256];
#ifdef _WIN32
	HANDLE to_child, from_child, process;
#else
	int fd;
	pid_t pid;
#endif
} session_t;

static session_t sessions[MAX_SESSIONS];
static void resolve_path(const char *in, char *out, size_t outlen);
static char *ret; static size_t ret_cap;

static char *set_ret(const char *d, size_t n) {
	if (n + 1 > ret_cap) { size_t cap = ret_cap ? ret_cap : 256; while (cap < n + 1) cap *= 2; char *p = realloc(ret, cap); if (!p) return (char *)"ERR:out of memory"; ret = p; ret_cap = cap; }
	memcpy(ret, d, n); ret[n] = 0; return ret;
}
static char *ret_str(const char *s) { return set_ret(s, strlen(s)); }

/* A growing text buffer. */
typedef struct { char *p; size_t n, cap; int failed; } text_t;
static void text_put(text_t *b, const void *d, size_t n) {
	if (b->failed) return;
	if (b->n + n + 1 > b->cap) {
		size_t cap = b->cap ? b->cap : 65536;
		while (cap < b->n + n + 1) cap *= 2;
		char *p = realloc(b->p, cap);
		if (!p) { b->failed = 1; return; }
		b->p = p; b->cap = cap;
	}
	memcpy(b->p + b->n, d, n); b->n += n;
}
static void text_str(text_t *b, const char *s) { text_put(b, s, strlen(s)); }
static void text_head(text_t *b, char kind, size_t n, char stop) {
	char h[32]; int k = snprintf(h, sizeof h, "%c%lu%c", kind, (unsigned long)n, stop);
	text_put(b, h, (size_t)k);
}
/* Records the game's own values were written to, sent ahead of the session's next batch. */
static text_t waiting[MAX_SESSIONS];

/* ---------- process and pipe plumbing ---------- */

static int send_all(session_t *s, const void *d, size_t n) {
	const char *p = d;
	while (n) {
#ifdef _WIN32
		DWORD w = 0;
		if (!WriteFile(s->to_child, p, n > 0x40000000 ? 0x40000000 : (DWORD)n, &w, NULL) || !w) return 0;
#else
		ssize_t w = send(s->fd, p, n, MSG_NOSIGNAL);
		if (w < 0 && errno == EINTR) continue;
		if (w <= 0) return 0;
#endif
		p += w; n -= (size_t)w;
	}
	return 1;
}
static int recv_all(session_t *s, void *d, size_t n) {
	char *p = d;
	while (n) {
#ifdef _WIN32
		DWORD r = 0;
		if (!ReadFile(s->from_child, p, n > 0x40000000 ? 0x40000000 : (DWORD)n, &r, NULL) || !r) return 0;
#else
		ssize_t r = recv(s->fd, p, n, 0);
		if (r < 0 && errno == EINTR) continue;
		if (r <= 0) return 0;
#endif
		p += r; n -= (size_t)r;
	}
	return 1;
}
static int send_request(session_t *s, char op, const char *d, size_t n) {
	unsigned char h[5] = { (unsigned char)op, (unsigned char)n, (unsigned char)(n >> 8), (unsigned char)(n >> 16), (unsigned char)(n >> 24) };
	return send_all(s, h, 5) && send_all(s, d, n);
}
/* Read one reply into the return buffer. */
static char *read_reply(session_t *s) {
	unsigned char h[4];
	if (!recv_all(s, h, 4)) return NULL;
	size_t n = h[0] | (size_t)h[1] << 8 | (size_t)h[2] << 16 | (size_t)h[3] << 24;
	if (n + 1 > ret_cap) { size_t cap = ret_cap ? ret_cap : 256; while (cap < n + 1) cap *= 2; char *p = realloc(ret, cap); if (!p) return NULL; ret = p; ret_cap = cap; }
	if (n && !recv_all(s, ret, n)) return NULL;
	ret[n] = 0;
	return ret;
}

/* patience: milliseconds to wait for the helper to exit before ending it. */
static void close_session_within(session_t *s, int patience) {
#ifdef _WIN32
	if (s->to_child) CloseHandle(s->to_child);
	if (s->from_child) CloseHandle(s->from_child);
	if (s->process) { if (WaitForSingleObject(s->process, (DWORD)patience) != WAIT_OBJECT_0) TerminateProcess(s->process, 1); CloseHandle(s->process); }
#else
	if (s->fd > 0) close(s->fd);
	if (s->pid > 0) {
		int status; int waited = 0;
		for (int i = 0; i <= patience / 10 && !waited; i++) { if (waitpid(s->pid, &status, WNOHANG) == s->pid) waited = 1; else usleep(10000); }
		if (!waited) { kill(s->pid, SIGKILL); waitpid(s->pid, &status, 0); }
	}
#endif
	memset(s, 0, sizeof *s);
}

static void close_session(session_t *s) { close_session_within(s, 5000); }

/* TRUE when the helper's next reply can be read without waiting, or the helper
 * is gone and the read will say so. Gives it a few milliseconds first: most
 * replies arrive at once, and the caller sleeps a whole tick on a "no". */
static int reply_ready(session_t *s, int milliseconds) {
#ifdef _WIN32
	for (;;) {
		DWORD there = 0;
		if (!PeekNamedPipe(s->from_child, NULL, 0, NULL, &there, NULL) || there) return 1;
		if (milliseconds-- <= 0) return 0;
		Sleep(1);
	}
#else
	struct pollfd p = { .fd = s->fd, .events = POLLIN };
	return poll(&p, 1, milliseconds) != 0;
#endif
}

/* End a helper that is stuck, without waiting for it. */
static void kill_session(session_t *s) {
#ifdef _WIN32
	if (s->process) TerminateProcess(s->process, 1);
#else
	if (s->pid > 0) kill(s->pid, SIGKILL);
#endif
	close_session_within(s, 250);
}

static int spawn_helper(session_t *s, const char *helper, const char *mode, const char *file, char *err, size_t errlen) {
#ifdef _WIN32
	SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
	HANDLE child_in_r, child_in_w, child_out_r, child_out_w;
	if (!CreatePipe(&child_in_r, &child_in_w, &sa, 1 << 20)) { snprintf(err, errlen, "CreatePipe failed"); return 0; }
	if (!CreatePipe(&child_out_r, &child_out_w, &sa, 1 << 20)) { CloseHandle(child_in_r); CloseHandle(child_in_w); snprintf(err, errlen, "CreatePipe failed"); return 0; }
	SetHandleInformation(child_in_w, HANDLE_FLAG_INHERIT, 0);
	SetHandleInformation(child_out_r, HANDLE_FLAG_INHERIT, 0);
	HANDLE nul = CreateFileA("NUL", GENERIC_WRITE, FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
	STARTUPINFOA si; PROCESS_INFORMATION pi;
	memset(&si, 0, sizeof si); memset(&pi, 0, sizeof pi);
	si.cb = sizeof si; si.dwFlags = STARTF_USESTDHANDLES;
	si.hStdInput = child_in_r; si.hStdOutput = child_out_w; si.hStdError = nul;
	size_t cl = strlen(helper) + strlen(mode) + strlen(file) + 16;
	char *cmd = malloc(cl);
	if (!cmd) { snprintf(err, errlen, "out of memory"); return 0; }
	snprintf(cmd, cl, "\"%s\" %s \"%s\"", helper, mode, file);
	char workdir[1200];
	resolve_path(".", workdir, sizeof workdir);
	BOOL ok = CreateProcessA(helper, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, workdir, &si, &pi);
	free(cmd);
	CloseHandle(child_in_r); CloseHandle(child_out_w);
	if (nul != INVALID_HANDLE_VALUE) CloseHandle(nul);
	if (!ok) { CloseHandle(child_in_w); CloseHandle(child_out_r); snprintf(err, errlen, "cannot start helper %s (error %lu)", helper, (unsigned long)GetLastError()); return 0; }
	CloseHandle(pi.hThread);
	s->to_child = child_in_w; s->from_child = child_out_r; s->process = pi.hProcess;
	return 1;
#else
	int sv[2];
	if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sv) != 0) { snprintf(err, errlen, "socketpair: %s", strerror(errno)); return 0; }
	pid_t pid = fork();
	if (pid < 0) { close(sv[0]); close(sv[1]); snprintf(err, errlen, "fork: %s", strerror(errno)); return 0; }
	if (pid == 0) {
		dup2(sv[1], 0); dup2(sv[1], 1);
		execl(helper, helper, mode, file, (char *)NULL);
		_exit(127);
	}
	close(sv[1]);
	s->fd = sv[0]; s->pid = pid;
	return 1;
#endif
}

/* Relative helper and file paths resolve against the directory this library
 * was loaded from (the .dmb directory), not Dream Daemon's working directory,
 * which BYOND does not guarantee. */
static void resolve_path(const char *in, char *out, size_t outlen) {
	int absolute = in[0] == '/' || in[0] == '\\' || (in[0] && in[1] == ':');
	char dir[1024] = "";
#ifdef _WIN32
	HMODULE self = NULL;
	if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCSTR)&resolve_path, &self)) {
		DWORD n = GetModuleFileNameA(self, dir, sizeof dir);
		if (n && n < sizeof dir) { char *slash = strrchr(dir, '\\'); char *fwd = strrchr(dir, '/'); if (fwd > slash) slash = fwd; if (slash) slash[1] = 0; else dir[0] = 0; }
		else dir[0] = 0;
	}
#else
	Dl_info info;
	if (dladdr((void *)&resolve_path, &info) && info.dli_fname) {
		snprintf(dir, sizeof dir, "%s", info.dli_fname);
		char *slash = strrchr(dir, '/');
		if (slash) slash[1] = 0; else dir[0] = 0;
	}
#endif
	if (absolute || !dir[0]) snprintf(out, outlen, "%s", in);
	else snprintf(out, outlen, "%s%s", dir, in);
}

static session_t *session_arg(int argc, char **argv) {
	if (argc < 1) return NULL;
	int id = atoi(argv[0]);
	if (id < 1 || id > MAX_SESSIONS || !sessions[id - 1].used) return NULL;
	return &sessions[id - 1];
}
static char *helper_gone(session_t *s) { close_session(s); return ret_str("ERR:helper exited"); }

/* Collect the reply owed for the last asynchronous write. */
static int drain_pending(session_t *s) {
	if (!s->pending) return 1;
	s->pending = 0;
	char *r = read_reply(s);
	if (!r) { snprintf(s->pending_error, sizeof s->pending_error, "ERR:helper exited"); return 0; }
	if (strcmp(r, "OK") != 0) { snprintf(s->pending_error, sizeof s->pending_error, "%s", r); return 0; }
	return 1;
}

/* ---------- exports ---------- */

EXPORT char *savestream_version(int argc, char **argv) { (void)argc; (void)argv; return ret_str(SHIM_IDENTITY); }

EXPORT char *savestream_open(int argc, char **argv) {
	if (argc < 2) return ret_str("ERR:usage open(mode, file, helper)");
	const char *mode = argv[0];
	const char *helper_arg = argc > 2 && argv[2][0] ? argv[2] :
#ifdef _WIN32
		"savestream_helper.exe";
#else
		"savestream_helper";
#endif
	char helper[1200], file[1200];
	resolve_path(helper_arg, helper, sizeof helper);
	resolve_path(argv[1], file, sizeof file);
	if (strcmp(mode, "write") != 0 && strcmp(mode, "read") != 0) return ret_str("ERR:mode must be write or read");
	int slot = -1;
	for (int i = 0; i < MAX_SESSIONS; i++) if (!sessions[i].used) { slot = i; break; }
	if (slot < 0) return ret_str("ERR:too many sessions");
	session_t *s = &sessions[slot];
	memset(s, 0, sizeof *s);
	char err[256];
	if (!spawn_helper(s, helper, mode, file, err, sizeof err)) { char m[300]; snprintf(m, sizeof m, "ERR:%s", err); return ret_str(m); }
	s->used = 1;
	waiting[slot].n = 0; waiting[slot].failed = 0;
	/* Round trip once so a helper that failed to open its file is reported here. */
	if (!send_request(s, OP_STATS, "", 0)) return helper_gone(s);
	char *r = read_reply(s);
	if (!r) return helper_gone(s);
	if (strncmp(r, "ERR:", 4) == 0) { char m[300]; snprintf(m, sizeof m, "%s", r); close_session(s); return ret_str(m); }
	char id[16]; snprintf(id, sizeof id, "%d", slot + 1);
	return ret_str(id);
}

EXPORT char *savestream_write(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	text_t *first = s ? &waiting[s - sessions] : NULL;
	if (!s) return ret_str("ERR:bad session");
	if (s->pending_error[0]) return ret_str(s->pending_error);
	if (!drain_pending(s)) return ret_str(s->pending_error);
	/* The game passes a batch as several fragments (DM cannot join text that
	 * holds text macros without dropping them); join them here. */
	size_t total = first->n;
	for (int i = 1; i < argc; i++) total += strlen(argv[i]);
	if (!total) return ret_str("OK");
	char *payload = malloc(total + 1);
	if (!payload) return ret_str("ERR:out of memory");
	size_t at = first->n;
	if (at) memcpy(payload, first->p, at);
	first->n = 0;
	for (int i = 1; i < argc; i++) { size_t n = strlen(argv[i]); memcpy(payload + at, argv[i], n); at += n; }
	payload[at] = 0;
	int sent = send_request(s, OP_WRITE, payload, total);
	free(payload);
	if (!sent) return helper_gone(s);
	s->pending = 1;
	return ret_str("OK");
}

EXPORT char *savestream_finish(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("ERR:bad session");
	/* Records of the field exports that no write took along yet. */
	if (waiting[s - sessions].n) savestream_write(1, argv);
	if (!drain_pending(s) || s->pending_error[0]) {
		send_request(s, OP_ABORT, "", 0); read_reply(s);
		return ret_str(s->pending_error);
	}
	const char *force = argc > 1 && argv[1][0] == '1' ? "force" : "";
	if (!send_request(s, OP_FINISH, force, strlen(force))) return helper_gone(s);
	char *r = read_reply(s);
	return r ? r : helper_gone(s);
}

EXPORT char *savestream_waiting(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s || (!s->pending && !s->finishing)) return ret_str("0");
	return ret_str(reply_ready(s, 4) ? "0" : "1");
}

EXPORT char *savestream_finish_begin(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("ERR:bad session");
	if (!drain_pending(s) || s->pending_error[0]) {
		send_request(s, OP_ABORT, "", 0); read_reply(s);
		return ret_str(s->pending_error);
	}
	const char *force = argc > 1 && argv[1][0] == '1' ? "force" : "";
	if (!send_request(s, OP_FINISH, force, strlen(force))) return helper_gone(s);
	s->finishing = 1;
	return ret_str("OK");
}

EXPORT char *savestream_finish_result(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s || !s->finishing) return ret_str("ERR:nothing to finish");
	s->finishing = 0;
	char *r = read_reply(s);
	return r ? r : helper_gone(s);
}

EXPORT char *savestream_abort(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("ERR:bad session");
	/* A helper stuck on the disk would hold the world here until it is done. */
	if ((s->pending || s->finishing) && !reply_ready(s, 250)) { kill_session(s); return ret_str("OK"); }
	if (s->finishing) { s->finishing = 0; read_reply(s); }
	drain_pending(s);
	if (send_request(s, OP_ABORT, "", 0)) read_reply(s);
	return ret_str("OK");
}

static char *query(int argc, char **argv, char op) {
	session_t *s = session_arg(argc, argv);
	if (!s || argc < 2) return ret_str("ERR:bad session");
	/* A write-mode read must not take the reply owed to the last write. */
	if (!drain_pending(s)) return ret_str(s->pending_error);
	if (!send_request(s, op, argv[1], strlen(argv[1]))) return helper_gone(s);
	char *r = read_reply(s);
	return r ? r : helper_gone(s);
}
EXPORT char *savestream_get(int argc, char **argv) { return query(argc, argv, OP_GET); }
EXPORT char *savestream_dir(int argc, char **argv) { return query(argc, argv, OP_DIR); }
EXPORT char *savestream_iter(int argc, char **argv) { return query(argc, argv, OP_ITER); }
EXPORT char *savestream_seek(int argc, char **argv) { return query(argc, argv, OP_SEEK); }
EXPORT char *savestream_text(int argc, char **argv) { return query(argc, argv, OP_TEXT); }

EXPORT char *savestream_preflight(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("ERR:bad session");
	if (!drain_pending(s)) return ret_str(s->pending_error);
	const char *opts = argc > 1 ? argv[1] : "";
	if (!send_request(s, OP_PREFLIGHT, opts, strlen(opts))) return helper_gone(s);
	char *r = read_reply(s);
	return r ? r : helper_gone(s);
}

EXPORT char *savestream_seed_blobs(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s || argc < 2 || !argv[1][0]) return ret_str("ERR:usage seed_blobs(id, prev_file)");
	if (!drain_pending(s)) return ret_str(s->pending_error);
	char file[1200];
	resolve_path(argv[1], file, sizeof file);
	if (!send_request(s, OP_SEED_BLOBS, file, strlen(file))) return helper_gone(s);
	char *r = read_reply(s);
	return r ? r : helper_gone(s);
}

EXPORT char *savestream_stats(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("ERR:bad session");
	if (!drain_pending(s)) return ret_str(s->pending_error);
	if (!send_request(s, OP_STATS, "", 0)) return helper_gone(s);
	char *r = read_reply(s);
	return r ? r : helper_gone(s);
}

EXPORT char *savestream_close(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("OK");
	drain_pending(s);
	if (send_request(s, OP_QUIT, "", 0)) read_reply(s);
	close_session(s);
	return ret_str("OK");
}

/* ---------- fields read from the running world ----------
 *
 * The exports below are called with "byond:" and take the game's own values, so
 * a thing's fields go from the world into the batch without a DM loop over its
 * vars, a scratch savefile and that file's text. The engine's functions are
 * looked up in the engine that loaded this library; without them
 * savestream_native() answers 0 and the game keeps its own way.
 *
 *   savestream_native()                       -> 1 when the engine's functions are there
 *   savestream_table(names, defaults, flags)  -> number of a type's field table, 0 on failure
 *   savestream_tables_reset()                 -> drops every table (a new world in this process)
 *   savestream_flags(table, names, flags)     -> 1: sets the flags of the fields named
 *   savestream_changed(thing, table)          -> list: "name", then the fields that differ from their default;
 *                                                or null, then the changed fields whose flags the game has yet to set
 *   savestream_put_fields(id, thing, table, path, names)
 *                                             -> writes the type and every plain field named; returns a list of
 *                                                the names left to the game, null for none, 0 on failure
 *   savestream_put_value(id, path, value)     -> 1 when the value was written, 0 when the game has to
 *   savestream_put_scalars(id, path, list)    -> 1 when the list held only plain keys and values and was written
 *
 * What they write waits in the session and goes ahead of the next savestream_write. */

#ifdef _WIN32
typedef unsigned long u4c;
#else
typedef uint32_t u4c;
#endif
typedef _Bool byond_bool; /* the engine's C++ bool */
typedef struct { unsigned char type, junk[3]; union { u4c ref; float num; } data; } bval;
#define B_NULL 0x00
#define B_STR 0x06
#define B_LIST 0x0F
#define B_NUM 0x2A

static struct {
	int state; /* 0 not looked up, 1 there, -1 missing */
	byond_bool (*read_var)(const bval *, u4c, bval *);
	byond_bool (*read_list)(const bval *, bval *, u4c *);
	byond_bool (*read_assoc)(const bval *, bval *, u4c *);
	byond_bool (*new_list)(bval *);
	byond_bool (*write_list)(const bval *, const bval *, u4c);
	byond_bool (*to_text)(const bval *, char *, u4c *);
	u4c (*str_id)(const char *);
	void (*decref)(const bval *);
	void (*incref)(const bval *);
} eng;

static void *engine_symbol(const char *name) {
#ifdef _WIN32
	HMODULE m = GetModuleHandleA("byondcore.dll");
	return m ? (void *)GetProcAddress(m, name) : NULL;
#else
	static void *lib;
	void *p = dlsym(RTLD_DEFAULT, name);
	if (p) return p;
	if (!lib) lib = dlopen("libbyond.so", RTLD_NOW | RTLD_NOLOAD);
	return lib ? dlsym(lib, name) : NULL;
#endif
}
static int engine_ready(void) {
	if (eng.state) return eng.state > 0;
	eng.state = -1;
	struct { const char *name; void *to; } want[] = {
		{ "Byond_ReadVarByStrId", &eng.read_var }, { "Byond_ReadList", &eng.read_list },
		{ "Byond_ReadListAssoc", &eng.read_assoc }, { "Byond_CreateList", &eng.new_list },
		{ "Byond_WriteList", &eng.write_list }, { "Byond_ToString", &eng.to_text },
		{ "Byond_GetStrId", &eng.str_id },
		{ "ByondValue_DecRef", &eng.decref }, { "ByondValue_IncRef", &eng.incref },
	};
	for (size_t i = 0; i < sizeof want / sizeof *want; i++) {
		void *p = engine_symbol(want[i].name);
		if (!p) return 0;
		memcpy(want[i].to, &p, sizeof p);
	}
	eng.state = 1;
	return 1;
}
static void drop(const bval *v) { if (v->type != B_NUM && v->type != B_NULL) eng.decref(v); }
static bval num_value(float f) { bval v; memset(&v, 0, sizeof v); v.type = B_NUM; v.data.num = f; return v; }
static bval null_value(void) { bval v; memset(&v, 0, sizeof v); return v; }
/* The engine takes a returned value in EDX:EAX on Windows, as MSVC returns an
 * 8-byte struct. mingw would ask for a hidden pointer instead and crash the
 * server, so the exports return the same 8 bytes as an integer there. */
#ifdef _WIN32
typedef unsigned long long handed_value;
static handed_value hand_over(bval v) { handed_value h; memcpy(&h, &v, sizeof h); return h; }
typedef char bval_is_8_bytes[sizeof(bval) == sizeof(handed_value) ? 1 : -1];
#else
typedef bval handed_value;
static handed_value hand_over(bval v) { return v; }
#endif
#define NATIVE(name) \
	static bval name##_value(u4c n, bval v[]); \
	EXPORT handed_value name(u4c n, bval v[]) { return hand_over(name##_value(n, v)); } \
	static bval name##_value(u4c n, bval v[])
static int same_value(const bval *a, const bval *b) {
	if (a->type != b->type) return 0;
	if (a->type == B_NUM) return a->data.num == b->data.num;
	return a->type == B_NULL || a->data.ref == b->data.ref;
}
/* Type paths: mob, obj, turf, area and datum prototypes and the root types. */
static int path_type(int t) { return (t >= 0x08 && t <= 0x0B) || t == 0x20; }
static int plain_type(int t) { return t == B_NULL || t == B_NUM || t == B_STR || path_type(t); }

/* The value's own text, straight into the buffer: 0 when the engine has none. */
static char *grab; static size_t grab_cap;
static int value_text(const bval *v, size_t *n) {
	u4c len = (u4c)grab_cap;
	if (!grab_cap || !eng.to_text(v, grab, &len)) {
		if (grab_cap && !len) return 0;
		if (!grab_cap) { len = 0; eng.to_text(v, NULL, &len); if (!len) len = 256; }
		size_t cap = grab_cap ? grab_cap : 4096;
		while (cap < len) cap *= 2;
		char *p = realloc(grab, cap);
		if (!p) return 0;
		grab = p; grab_cap = cap; len = (u4c)cap;
		if (!eng.to_text(v, grab, &len)) return 0;
	}
	*n = strlen(grab);
	return 1;
}
/* One value as a wire token: 0 when it holds something only the game can write. */
static int put_plain(text_t *b, const bval *v) {
	size_t n;
	if (v->type == B_NULL) { text_put(b, "N", 1); return 1; }
	if (v->type == B_NUM) {
		float f = v->data.num;
		if (f != f) { text_str(b, "Fnan;"); return 1; }
		if (f - f != 0) { text_str(b, f > 0 ? "Finf;" : "F-inf;"); return 1; }
		char h[40]; int k = snprintf(h, sizeof h, "F%.9g;", (double)f);
		text_put(b, h, (size_t)k);
		return 1;
	}
	if (v->type != B_STR && !path_type(v->type)) return 0;
	if (!value_text(v, &n)) return 0;
	text_head(b, v->type == B_STR ? 'S' : 'P', n, ':');
	text_put(b, grab, n);
	return 1;
}
/* A list's items in one array, keys alone or key and value by turns. */
static bval *list_items(const bval *list, int pairs, u4c *count) {
	byond_bool (*read)(const bval *, bval *, u4c *) = pairs ? eng.read_assoc : eng.read_list;
	u4c len = 0;
	read(list, NULL, &len);
	bval *items = malloc((len + 1) * sizeof *items);
	if (!items) return NULL;
	if (len && !read(list, items, &len)) { free(items); return NULL; }
	*count = len;
	return items;
}
static void drop_items(bval *items, u4c n) { if (items) { for (u4c i = 0; i < n; i++) drop(&items[i]); free(items); } }

static int put_any(text_t *b, const bval *v, int depth) {
	if (v->type != B_LIST) return put_plain(b, v);
	if (depth > 8) return 0;
	u4c n = 0;
	bval *items = list_items(v, 1, &n);
	if (!items) return 0;
	int ok = 1;
	text_head(b, 'L', n / 2, ';');
	for (u4c i = 0; ok && i + 1 < n; i += 2) {
		const bval *key = &items[i], *value = &items[i + 1];
		ok = put_any(b, key, depth + 1);
		if (!ok) break;
		/* A number or null in a plain list has no value of its own. */
		if (value->type == B_NULL || key->type == B_NUM || key->type == B_NULL) text_put(b, ".", 1);
		else { text_put(b, "=", 1); ok = put_any(b, value, depth + 1); }
	}
	drop_items(items, n);
	return ok;
}

/* ---- field tables ---- */
#define FIELD_RUNTIME 1  /* never saved */
#define FIELD_ASK 2      /* the game decides for each thing */
#define FIELD_DEFAULT 4  /* left out at its default even when named */
#define FIELD_NO_NULL 8  /* left out when null */
#define FIELD_UNKNOWN 16 /* the game has not said yet which of these it is */
typedef struct { u4c name; bval initial; unsigned char flags; unsigned short text_len; char *text; } field_t;
typedef struct { field_t *f; u4c n; unsigned short *hash; u4c mask; } table_t;
static table_t *tables; static u4c table_count, table_cap;

static u4c hash_id(u4c id) { return (id * 2654435761u) >> 7; }
static field_t *find_field(table_t *t, u4c name) {
	for (u4c i = hash_id(name) & t->mask;; i = (i + 1) & t->mask) {
		if (!t->hash[i]) return NULL;
		field_t *f = &t->f[t->hash[i] - 1];
		if (f->name == name) return f;
	}
}

static session_t *session_value(const bval *v) {
	if (v->type != B_NUM) return NULL;
	int id = (int)v->data.num;
	return id < 1 || id > MAX_SESSIONS || !sessions[id - 1].used ? NULL : &sessions[id - 1];
}
static u4c name_name, name_type;

NATIVE(savestream_native) { (void)n; (void)v; return num_value(engine_ready()); }

NATIVE(savestream_tables_reset) {
	(void)n; (void)v;
	/* The strings belong to the world that ended: only the memory goes. */
	for (u4c i = 0; i < table_count; i++) { for (u4c k = 0; k < tables[i].n; k++) free(tables[i].f[k].text); free(tables[i].f); free(tables[i].hash); }
	table_count = 0;
	name_name = name_type = 0;
	for (int i = 0; i < MAX_SESSIONS; i++) waiting[i].n = 0;
	return num_value(1);
}

NATIVE(savestream_table) {
	if (n < 3 || !engine_ready()) return num_value(0);
	u4c names = 0, initials = 0, flags = 0;
	bval *a = list_items(&v[0], 0, &names), *b = list_items(&v[1], 0, &initials), *c = list_items(&v[2], 0, &flags);
	bval out = num_value(0);
	if (!a || !b || !c || names != initials || names != flags || !names || names > 60000) goto done;
	if (table_count == table_cap) {
		u4c cap = table_cap ? table_cap * 2 : 256;
		table_t *p = realloc(tables, cap * sizeof *p);
		if (!p) goto done;
		tables = p; table_cap = cap;
	}
	table_t t; memset(&t, 0, sizeof t);
	u4c size = 64; while (size < names * 2) size *= 2;
	t.f = calloc(names, sizeof *t.f); t.hash = calloc(size, sizeof *t.hash); t.mask = size - 1; t.n = names;
	if (!t.f || !t.hash) { free(t.f); free(t.hash); goto done; }
	for (u4c i = 0; i < names; i++) {
		field_t *f = &t.f[i];
		size_t len = 0;
		f->name = a[i].data.ref; f->initial = b[i]; f->flags = (unsigned char)c[i].data.num;
		if (a[i].type == B_STR && value_text(&a[i], &len)) f->text = malloc(len + 1);
		if (!f->text) { for (u4c k = 0; k < i; k++) free(t.f[k].text); free(t.f); free(t.hash); goto done; }
		memcpy(f->text, grab, len + 1); f->text_len = (unsigned short)len;
		u4c at = hash_id(f->name) & t.mask;
		while (t.hash[at]) at = (at + 1) & t.mask;
		t.hash[at] = (unsigned short)(i + 1);
	}
	/* Names and defaults stay referenced: they are compared for as long as the world runs. */
	for (u4c i = 0; i < names; i++) { eng.incref(&a[i]); if (b[i].type != B_NUM && b[i].type != B_NULL) eng.incref(&b[i]); }
	tables[table_count++] = t;
	out = num_value((float)table_count);
done:
	drop_items(a, names); drop_items(b, initials); drop_items(c, flags);
	return out;
}

static bval *found; static u4c found_cap;
static int room_for(u4c n) {
	if (n <= found_cap) return 1;
	u4c cap = found_cap ? found_cap : 256; while (cap < n) cap *= 2;
	bval *p = realloc(found, cap * sizeof *p);
	if (!p) return 0;
	found = p; found_cap = cap;
	return 1;
}
static table_t *table_value(const bval *v) {
	return v->type == B_NUM && v->data.num >= 1 && v->data.num <= table_count ? &tables[(u4c)v->data.num - 1] : NULL;
}
static bval name_value(u4c id) { bval v; memset(&v, 0, sizeof v); v.type = B_STR; v.data.ref = id; return v; }

NATIVE(savestream_flags) {
	table_t *t = n > 2 && engine_ready() ? table_value(&v[0]) : NULL;
	if (!t) return num_value(0);
	u4c names = 0, flags = 0;
	bval *a = list_items(&v[1], 0, &names), *b = list_items(&v[2], 0, &flags);
	int ok = a && b && names == flags;
	for (u4c i = 0; ok && i < names; i++) {
		field_t *f = a[i].type == B_STR ? find_field(t, a[i].data.ref) : NULL;
		if (f) f->flags = (unsigned char)b[i].data.num;
	}
	drop_items(a, names); drop_items(b, flags);
	return num_value((float)ok);
}

NATIVE(savestream_changed) {
	table_t *t = n > 1 && engine_ready() ? table_value(&v[1]) : NULL;
	if (!t || !room_for(t->n + 1)) return null_value();
	if (!name_name) name_name = eng.str_id("name");
	u4c count = 0, asks = 0;
	found[count++] = name_value(name_name);
	for (u4c i = 0; i < t->n; i++) {
		field_t *f = &t->f[i];
		if (f->flags & FIELD_RUNTIME || f->name == name_name) continue;
		bval x;
		if (!eng.read_var(&v[0], f->name, &x)) return null_value();
		int same = same_value(&x, &f->initial);
		drop(&x);
		if (same) continue;
		if (f->flags & FIELD_UNKNOWN) {
			if (!asks) { found[0] = null_value(); count = 1; }
			asks++;
		} else if (asks) continue;
		found[count++] = name_value(f->name);
	}
	bval out;
	if (!eng.new_list(&out)) return null_value();
	eng.write_list(&out, found, count);
	return out;
}

/* W<length>:<path>/<name> */
static void put_path(text_t *b, const char *path, size_t plen, const char *name, size_t nlen) {
	text_head(b, 'W', plen + 1 + nlen, ':');
	text_put(b, path, plen); text_put(b, "/", 1); text_put(b, name, nlen);
}

NATIVE(savestream_put_fields) {
	session_t *s = n > 4 && engine_ready() ? session_value(&v[0]) : NULL;
	table_t *t = s ? table_value(&v[2]) : NULL;
	size_t plen;
	if (!t || !value_text(&v[3], &plen) || plen >= 200) return num_value(0);
	char path[200]; memcpy(path, grab, plen + 1);
	u4c count = 0, left = 0;
	bval *names = list_items(&v[4], 0, &count);
	if (!names || !room_for(count + 1)) { drop_items(names, count); return num_value(0); }
	text_t *b = &waiting[s - sessions];
	size_t start = b->n;
	int ok = 1;
	bval x;
	if (!name_type) name_type = eng.str_id("type");
	ok = eng.read_var(&v[1], name_type, &x);
	if (ok) { put_path(b, path, plen, "type", 4); ok = put_plain(b, &x); drop(&x); }
	for (u4c i = 0; ok && i < count; i++) {
		field_t *f = names[i].type == B_STR ? find_field(t, names[i].data.ref) : NULL;
		if (f && f->flags & FIELD_RUNTIME) continue;
		if (!f || f->flags & (FIELD_ASK | FIELD_UNKNOWN) || !eng.read_var(&v[1], f->name, &x)) { found[left++] = names[i]; continue; }
		if (!plain_type(x.type)) found[left++] = names[i];
		else if (!(f->flags & FIELD_NO_NULL && x.type == B_NULL) && !(f->flags & FIELD_DEFAULT && same_value(&x, &f->initial))) {
			put_path(b, path, plen, f->text, f->text_len);
			ok = put_plain(b, &x);
		}
		drop(&x);
	}
	bval out = null_value();
	if (!ok || b->failed) { b->n = start; out = num_value(0); }
	else if (left && eng.new_list(&out)) eng.write_list(&out, found, left);
	drop_items(names, count);
	return out;
}

NATIVE(savestream_put_value) {
	session_t *s = n > 2 && engine_ready() ? session_value(&v[0]) : NULL;
	size_t plen;
	if (!s || !value_text(&v[1], &plen)) return num_value(0);
	text_t *b = &waiting[s - sessions];
	size_t start = b->n;
	text_head(b, 'W', plen, ':'); text_put(b, grab, plen);
	if (!put_any(b, &v[2], 0) || b->failed) { b->n = start; return num_value(0); }
	return num_value(1);
}

NATIVE(savestream_put_scalars) {
	session_t *s = n > 2 && engine_ready() ? session_value(&v[0]) : NULL;
	size_t plen;
	if (!s || v[2].type != B_LIST) return num_value(0);
	u4c count = 0;
	bval *items = list_items(&v[2], 1, &count);
	if (!items) return num_value(0);
	int ok = 1;
	for (u4c i = 0; ok && i < count; i++) ok = plain_type(items[i].type);
	text_t *b = &waiting[s - sessions];
	size_t start = b->n;
	if (ok && value_text(&v[1], &plen)) {
		char h[80];
		text_head(b, 'W', plen, ':'); text_put(b, grab, plen);
		int k = snprintf(h, sizeof h, "L4;S4:kind=S7:scalarsS6:length=F%lu;S4:keys=", (unsigned long)(count / 2));
		text_put(b, h, (size_t)k);
		for (int half = 0; ok && half < 2; half++) {
			if (half) text_str(b, "S6:values=");
			text_head(b, 'L', count / 2, ';');
			for (u4c i = 0; ok && i + 1 < count; i += 2) {
				int bare = items[i].type == B_NUM || items[i].type == B_NULL;
				if (half && bare) text_put(b, "N", 1); else ok = put_plain(b, &items[i + half]);
				text_put(b, ".", 1);
			}
		}
	} else ok = 0;
	drop_items(items, count);
	if (!ok || b->failed) { b->n = start; return num_value(0); }
	return num_value(1);
}

/* ---------- file jobs ----------
 *
 * One thread per job, so a stalled disk holds up that job and not the world.
 * A job belongs to its thread until `done` is set and to the game after that. */

#define MAX_JOBS 16
#define MAX_READ (64u << 20)

typedef struct {
	int used, copy;
	unsigned serial;
	int done;    /* set by the thread, last */
	int dropped; /* nobody will ask for the result: free it when done */
	char path[1200], other[1200];
	char stamp[96];
	char *data; size_t size;
	char error[200];
	int state;   /* one of the JOB_ values */
} job_t;
enum { JOB_ERROR, JOB_SAME, JOB_NONE, JOB_OK, JOB_DATA };

static job_t jobs[MAX_JOBS];
static unsigned job_serial;

static void job_fail(job_t *j, const char *what) {
#ifdef _WIN32
	snprintf(j->error, sizeof j->error, "ERR:%s (error %lu)", what, (unsigned long)GetLastError());
#else
	snprintf(j->error, sizeof j->error, "ERR:%s (%s)", what, strerror(errno));
#endif
	j->state = JOB_ERROR;
}

static void make_parents(const char *path) {
	char dir[1200];
	snprintf(dir, sizeof dir, "%s", path);
	for (char *p = dir + 1; *p; p++) {
		if (*p != '/' && *p != '\\') continue;
		char mark = *p; *p = 0;
#ifdef _WIN32
		CreateDirectoryA(dir, NULL);
#else
		mkdir(dir, 0777);
#endif
		*p = mark;
	}
}

static void job_read(job_t *j) {
	char stamp[96];
	size_t size, at = 0;
#ifdef _WIN32
	/* Shared for delete, so a writer can replace the file while it is read. */
	HANDLE f = CreateFileA(j->path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	if (f == INVALID_HANDLE_VALUE) {
		DWORD e = GetLastError();
		if (e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND) j->state = JOB_NONE; else job_fail(j, "cannot open the file");
		return;
	}
	BY_HANDLE_FILE_INFORMATION i;
	if (!GetFileInformationByHandle(f, &i)) { job_fail(j, "cannot read the file"); CloseHandle(f); return; }
	snprintf(stamp, sizeof stamp, "%lx.%lx-%lx.%lx-%lx.%lx", (unsigned long)i.ftLastWriteTime.dwHighDateTime, (unsigned long)i.ftLastWriteTime.dwLowDateTime,
		(unsigned long)i.nFileSizeHigh, (unsigned long)i.nFileSizeLow, (unsigned long)i.nFileIndexHigh, (unsigned long)i.nFileIndexLow);
	int fits = !i.nFileSizeHigh && i.nFileSizeLow <= MAX_READ;
	size = i.nFileSizeLow;
#else
	int f = open(j->path, O_RDONLY | O_CLOEXEC);
	if (f < 0) { if (errno == ENOENT || errno == ENOTDIR) j->state = JOB_NONE; else job_fail(j, "cannot open the file"); return; }
	struct stat i;
	if (fstat(f, &i) != 0) { job_fail(j, "cannot read the file"); close(f); return; }
	snprintf(stamp, sizeof stamp, "%lld.%ld-%lld-%llu", (long long)i.st_mtim.tv_sec, (long)i.st_mtim.tv_nsec, (long long)i.st_size, (unsigned long long)i.st_ino);
	int fits = i.st_size <= (off_t)MAX_READ;
	size = (size_t)i.st_size;
#endif
	if (strcmp(stamp, j->stamp) == 0) j->state = JOB_SAME;
	else if (!fits) snprintf(j->error, sizeof j->error, "ERR:the file is too large");
	else {
		size_t head = strlen(stamp) + 5;
		char *data = malloc(head + size + 1);
		if (!data) snprintf(j->error, sizeof j->error, "ERR:out of memory");
		else {
			int ok = 1;
			memcpy(data, "DATA", 4); memcpy(data + 4, stamp, head - 5); data[head - 1] = '\n';
			while (at < size) {
#ifdef _WIN32
				DWORD got = 0;
				if (!ReadFile(f, data + head + at, (DWORD)(size - at), &got, NULL)) { ok = 0; break; }
#else
				ssize_t got = read(f, data + head + at, size - at);
				if (got < 0 && errno == EINTR) continue;
				if (got < 0) { ok = 0; break; }
#endif
				if (!got) break;
				at += (size_t)got;
			}
			if (ok) { j->data = data; j->size = head + at; data[j->size] = 0; j->state = JOB_DATA; }
			else { job_fail(j, "cannot read the file"); free(data); }
		}
	}
#ifdef _WIN32
	CloseHandle(f);
#else
	close(f);
#endif
}

static void job_copy(job_t *j) {
	make_parents(j->other);
#ifdef _WIN32
	if (CopyFileA(j->path, j->other, FALSE)) j->state = JOB_OK; else job_fail(j, "cannot copy the file");
#else
	int in = open(j->path, O_RDONLY | O_CLOEXEC);
	if (in < 0) { job_fail(j, "cannot open the file"); return; }
	int out = open(j->other, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
	if (out < 0) { job_fail(j, "cannot write the copy"); close(in); return; }
	size_t cap = 1 << 18;
	char *chunk = malloc(cap);
	int ok = chunk != NULL;
	while (ok) {
		ssize_t got = read(in, chunk, cap);
		if (got < 0 && errno == EINTR) continue;
		if (got < 0) ok = 0;
		if (got <= 0) break;
		for (ssize_t at = 0; at < got;) {
			ssize_t w = write(out, chunk + at, (size_t)(got - at));
			if (w < 0 && errno == EINTR) continue;
			if (w <= 0) { ok = 0; break; }
			at += w;
		}
	}
	if (!ok) job_fail(j, "cannot copy the file");
	free(chunk);
	close(in);
	if (close(out) != 0 && ok) { ok = 0; job_fail(j, "cannot write the copy"); }
	if (ok) j->state = JOB_OK;
#endif
}

#ifdef _WIN32
static DWORD WINAPI job_main(LPVOID arg) {
#else
static void *job_main(void *arg) {
#endif
	job_t *j = arg;
	if (j->copy) job_copy(j); else job_read(j);
	__atomic_store_n(&j->done, 1, __ATOMIC_RELEASE);
	return 0;
}

static int job_done(job_t *j) { return __atomic_load_n(&j->done, __ATOMIC_ACQUIRE); }
static void job_free(job_t *j) { free(j->data); memset(j, 0, sizeof *j); }

/* A thread must never outlive the code it runs: keep this library loaded. */
static void keep_loaded(void) {
	static int kept;
	if (kept) return;
	kept = 1;
#ifdef _WIN32
	HMODULE self;
	GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN, (LPCSTR)&keep_loaded, &self);
#else
	Dl_info info;
	if (dladdr((void *)&keep_loaded, &info) && info.dli_fname) dlopen(info.dli_fname, RTLD_NOW | RTLD_NODELETE);
#endif
}

static char *job_start(int copy, const char *path, const char *other) {
	job_t *j = NULL;
	int slot;
	for (slot = 0; slot < MAX_JOBS; slot++) {
		if (jobs[slot].used && jobs[slot].dropped && job_done(&jobs[slot])) job_free(&jobs[slot]);
		if (!jobs[slot].used) { j = &jobs[slot]; break; }
	}
	if (!j) return ret_str("ERR:too many file jobs");
	keep_loaded();
	memset(j, 0, sizeof *j);
	j->used = 1;
	j->copy = copy;
	j->serial = ++job_serial;
	snprintf(j->error, sizeof j->error, "ERR:the job failed");
	resolve_path(path, j->path, sizeof j->path);
	if (copy) resolve_path(other, j->other, sizeof j->other);
	else snprintf(j->stamp, sizeof j->stamp, "%s", other);
	int started;
#ifdef _WIN32
	HANDLE t = CreateThread(NULL, 1 << 18, job_main, j, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
	started = t != NULL;
	if (t) CloseHandle(t);
#else
	pthread_t t;
	pthread_attr_t a;
	sigset_t all, old;
	pthread_attr_init(&a);
	pthread_attr_setstacksize(&a, 1 << 18);
	pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
	/* Signals are Dream Daemon's business, not this thread's. */
	sigfillset(&all);
	pthread_sigmask(SIG_SETMASK, &all, &old);
	started = pthread_create(&t, &a, job_main, j) == 0;
	pthread_sigmask(SIG_SETMASK, &old, NULL);
	pthread_attr_destroy(&a);
#endif
	if (!started) { job_free(j); return ret_str("ERR:cannot start a thread"); }
	char id[32];
	snprintf(id, sizeof id, "%u.%d", j->serial, slot);
	return ret_str(id);
}

EXPORT char *savestream_file_read(int argc, char **argv) {
	if (argc < 1 || !argv[0][0]) return ret_str("ERR:no file named");
	return job_start(0, argv[0], argc > 1 ? argv[1] : "");
}
EXPORT char *savestream_file_copy(int argc, char **argv) {
	if (argc < 2 || !argv[0][0] || !argv[1][0]) return ret_str("ERR:no file named");
	return job_start(1, argv[0], argv[1]);
}

EXPORT char *savestream_file_result(int argc, char **argv) {
	unsigned serial; int slot;
	if (argc < 1 || sscanf(argv[0], "%u.%d", &serial, &slot) != 2 || slot < 0 || slot >= MAX_JOBS) return ret_str("ERR:no such job");
	job_t *j = &jobs[slot];
	if (!j->used || j->dropped || j->serial != serial) return ret_str("ERR:no such job");
	if (!job_done(j)) return ret_str("WAIT");
	char *r = j->state == JOB_DATA ? set_ret(j->data, j->size)
		: ret_str(j->state == JOB_SAME ? "SAME" : j->state == JOB_NONE ? "NONE" : j->state == JOB_OK ? "OK" : j->error);
	job_free(j);
	return r;
}

EXPORT char *savestream_file_reset(int argc, char **argv) {
	(void)argc; (void)argv;
	for (int i = 0; i < MAX_JOBS; i++) {
		if (!jobs[i].used) continue;
		if (job_done(&jobs[i])) job_free(&jobs[i]); else jobs[i].dropped = 1;
	}
	return ret_str("OK");
}
