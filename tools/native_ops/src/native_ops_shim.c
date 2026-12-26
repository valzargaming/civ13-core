/* Civ13 native batch offload shim: 32-bit library Dream Daemon loads with call_ext.
 *
 * Mirrors tools/savestream/src/savestream_shim.c conventions. Spawns the
 * 64-bit native_ops_helper process and forwards framed requests over a pipe so
 * bulk noise generation, hashing, PNG/DMI stripping, DMI inspection, and
 * optional greyscale preview baking run outside Dream Daemon's 32-bit heap.
 *
 * Classic call_ext interface: every export is  char *fn(int argc, char **argv)
 * and returns text valid until the next call.
 *
 *   native_ops_version()             -> identity string
 *   native_ops_open([helper])        -> "<id>" or "ERR:..."
 *   native_ops_call(id, op, part...) -> reply string or "ERR:..."
 *   native_ops_close(id)             -> "OK"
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
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#define EXPORT __attribute__((visibility("default")))
#endif
#include "native_ops_format.h"

#define SHIM_IDENTITY "civ13-native-ops-shim;version=1;protocol=1"
#define MAX_SESSIONS 8

typedef struct {
	int used;
#ifdef _WIN32
	HANDLE to_child, from_child, process;
#else
	int fd;
	pid_t pid;
#endif
} session_t;

static session_t sessions[MAX_SESSIONS];
static char *ret;
static size_t ret_cap;

static void resolve_path(const char *in, char *out, size_t outlen);

static char *set_ret(const char *d, size_t n) {
	if (n + 1 > ret_cap) {
		size_t cap = ret_cap ? ret_cap : 256;
		while (cap < n + 1) cap *= 2;
		char *p = realloc(ret, cap);
		if (!p) return (char *)"ERR:out of memory";
		ret = p;
		ret_cap = cap;
	}
	if (n) memcpy(ret, d, n);
	ret[n] = '\0';
	return ret;
}

static char *ret_str(const char *s) {
	return set_ret(s, strlen(s));
}

/* ---------- process and pipe plumbing ---------- */

static int send_all(session_t *s, const void *d, size_t n) {
	const char *p = d;
	while (n) {
#ifdef _WIN32
		DWORD w = 0;
		DWORD chunk = n > 0x40000000u ? 0x40000000u : (DWORD)n;
		if (!WriteFile(s->to_child, p, chunk, &w, NULL) || !w) return 0;
#else
		ssize_t w = send(s->fd, p, n, MSG_NOSIGNAL);
		if (w < 0 && errno == EINTR) continue;
		if (w <= 0) return 0;
#endif
		p += w;
		n -= (size_t)w;
	}
	return 1;
}

static int recv_all(session_t *s, void *d, size_t n) {
	char *p = d;
	while (n) {
#ifdef _WIN32
		DWORD r = 0;
		DWORD chunk = n > 0x40000000u ? 0x40000000u : (DWORD)n;
		if (!ReadFile(s->from_child, p, chunk, &r, NULL) || !r) return 0;
#else
		ssize_t r = recv(s->fd, p, n, 0);
		if (r < 0 && errno == EINTR) continue;
		if (r <= 0) return 0;
#endif
		p += r;
		n -= (size_t)r;
	}
	return 1;
}

static int send_request_header(session_t *s, unsigned char op, size_t n) {
	unsigned char h[5] = {
		op,
		(unsigned char)n,
		(unsigned char)(n >> 8),
		(unsigned char)(n >> 16),
		(unsigned char)(n >> 24)
	};
	return send_all(s, h, 5);
}

static char *read_reply(session_t *s) {
	unsigned char h[4];
	if (!recv_all(s, h, 4)) return NULL;
	size_t n = (size_t)h[0] | ((size_t)h[1] << 8) | ((size_t)h[2] << 16) | ((size_t)h[3] << 24);
	if (n > NATIVE_OPS_MAX_REPLY_BYTES) return NULL;
	if (n + 1 > ret_cap) {
		size_t cap = ret_cap ? ret_cap : 256;
		while (cap < n + 1) cap *= 2;
		char *p = realloc(ret, cap);
		if (!p) return NULL;
		ret = p;
		ret_cap = cap;
	}
	if (n && !recv_all(s, ret, n)) return NULL;
	ret[n] = '\0';
	return ret;
}

static void close_session(session_t *s) {
#ifdef _WIN32
	if (s->to_child) CloseHandle(s->to_child);
	if (s->from_child) CloseHandle(s->from_child);
	if (s->process) {
		if (WaitForSingleObject(s->process, 3000) != WAIT_OBJECT_0) {
			TerminateProcess(s->process, 1);
		}
		CloseHandle(s->process);
	}
#else
	if (s->fd > 0) close(s->fd);
	if (s->pid > 0) {
		int status;
		int waited = 0;
		for (int i = 0; i <= 300 && !waited; i++) {
			if (waitpid(s->pid, &status, WNOHANG) == s->pid) waited = 1;
			else usleep(10000);
		}
		if (!waited) {
			kill(s->pid, SIGKILL);
			waitpid(s->pid, &status, 0);
		}
	}
#endif
	memset(s, 0, sizeof *s);
}

static char *helper_gone(session_t *s) {
	close_session(s);
	return ret_str("ERR:helper exited");
}

static int spawn_helper(session_t *s, const char *helper, char *err, size_t errlen) {
	if (!helper || !helper[0] || strlen(helper) >= 1200) {
		snprintf(err, errlen, "invalid helper path");
		return 0;
	}
#ifdef _WIN32
	SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
	HANDLE child_in_r, child_in_w, child_out_r, child_out_w;
	if (!CreatePipe(&child_in_r, &child_in_w, &sa, NATIVE_OPS_PIPE_BUFFER_BYTES)) {
		snprintf(err, errlen, "CreatePipe failed");
		return 0;
	}
	if (!CreatePipe(&child_out_r, &child_out_w, &sa, NATIVE_OPS_PIPE_BUFFER_BYTES)) {
		CloseHandle(child_in_r);
		CloseHandle(child_in_w);
		snprintf(err, errlen, "CreatePipe failed");
		return 0;
	}
	SetHandleInformation(child_in_w, HANDLE_FLAG_INHERIT, 0);
	SetHandleInformation(child_out_r, HANDLE_FLAG_INHERIT, 0);
	HANDLE nul = CreateFileA("NUL", GENERIC_WRITE, FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
	STARTUPINFOA si;
	PROCESS_INFORMATION pi;
	memset(&si, 0, sizeof si);
	memset(&pi, 0, sizeof pi);
	si.cb = sizeof si;
	si.dwFlags = STARTF_USESTDHANDLES;
	si.hStdInput = child_in_r;
	si.hStdOutput = child_out_w;
	si.hStdError = nul;
	size_t cl = strlen(helper) + 8;
	char *cmd = malloc(cl);
	if (!cmd) {
		CloseHandle(child_in_r); CloseHandle(child_in_w);
		CloseHandle(child_out_r); CloseHandle(child_out_w);
		if (nul != INVALID_HANDLE_VALUE) CloseHandle(nul);
		snprintf(err, errlen, "out of memory");
		return 0;
	}
	snprintf(cmd, cl, "\"%s\"", helper);
	char workdir[1200];
	resolve_path(".", workdir, sizeof workdir);
	BOOL ok = CreateProcessA(helper, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, workdir, &si, &pi);
	free(cmd);
	CloseHandle(child_in_r);
	CloseHandle(child_out_w);
	if (nul != INVALID_HANDLE_VALUE) CloseHandle(nul);
	if (!ok) {
		CloseHandle(child_in_w);
		CloseHandle(child_out_r);
		snprintf(err, errlen, "cannot start helper %s (error %lu)", helper, (unsigned long)GetLastError());
		return 0;
	}
	CloseHandle(pi.hThread);
	s->to_child = child_in_w;
	s->from_child = child_out_r;
	s->process = pi.hProcess;
	return 1;
#else
	signal(SIGPIPE, SIG_IGN);
	int sv[2];
	if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sv) != 0) {
		snprintf(err, errlen, "socketpair: %s", strerror(errno));
		return 0;
	}
	int buf_sz = (int)NATIVE_OPS_PIPE_BUFFER_BYTES;
	setsockopt(sv[0], SOL_SOCKET, SO_SNDBUF, &buf_sz, sizeof buf_sz);
	setsockopt(sv[0], SOL_SOCKET, SO_RCVBUF, &buf_sz, sizeof buf_sz);
	setsockopt(sv[1], SOL_SOCKET, SO_SNDBUF, &buf_sz, sizeof buf_sz);
	setsockopt(sv[1], SOL_SOCKET, SO_RCVBUF, &buf_sz, sizeof buf_sz);
	pid_t pid = fork();
	if (pid < 0) {
		close(sv[0]);
		close(sv[1]);
		snprintf(err, errlen, "fork: %s", strerror(errno));
		return 0;
	}
	if (pid == 0) {
		dup2(sv[1], 0);
		dup2(sv[1], 1);
		close(sv[0]);
		close(sv[1]);
		execl(helper, helper, (char *)NULL);
		_exit(127);
	}
	close(sv[1]);
	s->fd = sv[0];
	s->pid = pid;
	return 1;
#endif
}

static void resolve_path(const char *in, char *out, size_t outlen) {
	int absolute = in[0] == '/' || in[0] == '\\' || (in[0] && in[1] == ':');
	char dir[1024] = "";
#ifdef _WIN32
	HMODULE self = NULL;
	if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
	                       (LPCSTR)&resolve_path, &self)) {
		DWORD n = GetModuleFileNameA(self, dir, sizeof dir);
		if (n && n < sizeof dir) {
			char *slash = strrchr(dir, '\\');
			char *fwd = strrchr(dir, '/');
			if (fwd > slash) slash = fwd;
			if (slash) slash[1] = '\0';
			else dir[0] = '\0';
		} else {
			dir[0] = '\0';
		}
	}
#else
	Dl_info info;
	if (dladdr((void *)&resolve_path, &info) && info.dli_fname) {
		snprintf(dir, sizeof dir, "%s", info.dli_fname);
		char *slash = strrchr(dir, '/');
		if (slash) slash[1] = '\0';
		else dir[0] = '\0';
	}
#endif
	if (absolute || !dir[0]) snprintf(out, outlen, "%s", in);
	else snprintf(out, outlen, "%s%s", dir, in);
}

static session_t *session_arg(int argc, char **argv) {
	if (argc < 1 || !argv[0] || !argv[0][0]) return NULL;
	char *end = NULL;
	long id = strtol(argv[0], &end, 10);
	if (*end || id < 1 || id > MAX_SESSIONS || !sessions[id - 1].used) return NULL;
	return &sessions[id - 1];
}

static unsigned char parse_op(const char *s) {
	if (!s || !s[0]) return 0;
	if (!s[1]) return (unsigned char)s[0];
	if (strcmp(s, "PING") == 0) return OP_PING;
	if (strcmp(s, "VERSION") == 0) return OP_VERSION;
	if (strcmp(s, "NOISE_GRID") == 0) return OP_NOISE_GRID;
	if (strcmp(s, "HASH_BATCH") == 0) return OP_HASH_BATCH;
	if (strcmp(s, "DMI_STRIP_BATCH") == 0) return OP_DMI_STRIP_BATCH;
	if (strcmp(s, "DMI_INFO_BATCH") == 0) return OP_DMI_INFO_BATCH;
	if (strcmp(s, "PNG_GREYSCALE_BATCH") == 0) return OP_PNG_GREYSCALE_BATCH;
	if (strcmp(s, "QUIT") == 0) return OP_QUIT;
	return 0;
}

/* ---------- exports ---------- */

EXPORT char *native_ops_version(int argc, char **argv) {
	(void)argc;
	(void)argv;
	return ret_str(SHIM_IDENTITY);
}

EXPORT char *native_ops_open(int argc, char **argv) {
	const char *helper_arg = (argc > 0 && argv[0] && argv[0][0]) ? argv[0] :
#ifdef _WIN32
		"native_ops_helper.exe";
#else
		"native_ops_helper";
#endif
	if (strlen(helper_arg) >= 1024) return ret_str("ERR:helper path too long");
	char helper[1200];
	resolve_path(helper_arg, helper, sizeof helper);

	int slot = -1;
	for (int i = 0; i < MAX_SESSIONS; i++) {
		if (!sessions[i].used) { slot = i; break; }
	}
	if (slot < 0) return ret_str("ERR:too many sessions");
	session_t *s = &sessions[slot];
	memset(s, 0, sizeof *s);
	char err[256];
	if (!spawn_helper(s, helper, err, sizeof err)) {
		char m[320];
		snprintf(m, sizeof m, "ERR:%s", err);
		return ret_str(m);
	}
	s->used = 1;
	/* Round-trip OP_PING so missing/broken helper binaries fail immediately. */
	if (!send_request_header(s, OP_PING, 0)) return helper_gone(s);
	char *r = read_reply(s);
	if (!r || strcmp(r, "PONG") != 0) return helper_gone(s);
	char id[16];
	snprintf(id, sizeof id, "%d", slot + 1);
	return ret_str(id);
}

EXPORT char *native_ops_call(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s || argc < 2) return ret_str("ERR:bad session or usage call(id, op, payload...)");
	unsigned char op = parse_op(argv[1]);
	if (!op) return ret_str("ERR:unknown op");

	/* Reject oversized payloads before writing anything to the pipe. */
	size_t total = 0;
	for (int i = 2; i < argc; i++) {
		size_t n = argv[i] ? strlen(argv[i]) : 0;
		if (n > NATIVE_OPS_MAX_PAYLOAD_BYTES - total) {
			return ret_str("ERR:payload too large");
		}
		total += n;
	}

	/* Two-part header + fragment writes avoid doubling multi-MB buffers in 32-bit VA. */
	if (!send_request_header(s, op, total)) return helper_gone(s);
	for (int i = 2; i < argc; i++) {
		size_t n = argv[i] ? strlen(argv[i]) : 0;
		if (n && !send_all(s, argv[i], n)) return helper_gone(s);
	}
	char *r = read_reply(s);
	if (!r) return helper_gone(s);
	if (op == OP_QUIT) close_session(s);
	return r;
}

EXPORT char *native_ops_close(int argc, char **argv) {
	session_t *s = session_arg(argc, argv);
	if (!s) return ret_str("OK");
	if (send_request_header(s, OP_QUIT, 0)) read_reply(s);
	close_session(s);
	return ret_str("OK");
}
