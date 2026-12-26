// Opt-in 64-bit native batch offload wrapper for Dream Daemon.
//
// Pairs with tools/native_ops (a 32-bit call_ext shim + 64-bit C99 helper) to
// offload bulk operations outside Dream Daemon's 32-bit address space and RSC:
//   - noise_grid()          deterministic 2D value/gradient fBM grid in one call
//   - hash_files()          batch FNV-1a64 + SHA-256 over confined relative paths
//   - strip_dmi_batch()     strip tEXt/iTXt/tIME while preserving DMI zTXt
//   - dmi_info_batch()      PNG/DMI dimensions, chunks, and state list (with zlib)
//   - greyscale_png_batch() RGBA greyscale PNG preview baking (with zlib)
//
// Fails closed cleanly when the shim or helper binaries are absent or call_ext
// is unavailable. See tools/native_ops/README.md.

#define CORE_HAS_NATIVE_OPS 1

#define NATIVE_OPS_OP_PING "P"
#define NATIVE_OPS_OP_VERSION "V"
#define NATIVE_OPS_OP_NOISE_GRID "N"
#define NATIVE_OPS_OP_HASH_BATCH "H"
#define NATIVE_OPS_OP_DMI_STRIP_BATCH "S"
#define NATIVE_OPS_OP_DMI_INFO_BATCH "I"
#define NATIVE_OPS_OP_PNG_GREYSCALE_BATCH "G"

var/global/datum/native_ops/core_native_ops_instance = null

/// Returns the shared /datum/native_ops singleton, made on first use.
/proc/core_native_ops()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/native_ops
#endif
	if (!core_native_ops_instance)
		core_native_ops_instance = new /datum/native_ops
	return core_native_ops_instance

/// Returns TRUE when rel_path is a safe relative path (no leading slash, drive, "..", or control chars).
/proc/native_ops_path_valid(rel_path)
	if (!istext(rel_path))
		return FALSE
	var/n = length(rel_path)
	if (!n || n >= 4096)
		return FALSE
	var/first = copytext(rel_path, 1, 2)
	if (first == "/" || first == "\\")
		return FALSE
	if (n >= 2 && copytext(rel_path, 2, 3) == ":")
		var/drive = text2ascii(first)
		if ((drive >= 65 && drive <= 90) || (drive >= 97 && drive <= 122))
			return FALSE
	var/seg_start = 1
	for (var/i = 1, i <= n + 1, i++)
		var/ch = i <= n ? text2ascii(rel_path, i) : 47
		if (ch < 32 || ch == 127)
			return FALSE
		if (ch == 47 || ch == 92)
			var/seg_len = i - seg_start
			if (seg_len == 2 && copytext(rel_path, seg_start, i) == "..")
				return FALSE
			seg_start = i + 1
	return TRUE

/datum/native_ops
	var/lib
	var/helper
	var/id = null
	var/last_error = null
	var/list/capabilities = null

/datum/native_ops/New(lib_path, helper_path)
	..()
	lib = lib_path || (world.system_type == MS_WINDOWS ? "native_ops.dll" : "./libnative_ops.so")
	helper = helper_path || (world.system_type == MS_WINDOWS ? "native_ops_helper.exe" : "native_ops_helper")

/datum/native_ops/Destroy(force = FALSE)
	close()
	capabilities = null
	return ..()

/datum/native_ops/Del()
	if (id)
		lib_call("native_ops_close", list(id))
		id = null
	..()

/// TRUE when both the 32-bit shim library and 64-bit helper executable exist on disk.
/datum/native_ops/proc/available()
	if (!fexists(lib) || !fexists(helper))
		last_error = "native_ops library or helper is missing"
		return FALSE
	return TRUE

/// TRUE when the shim loads and answers native_ops_version().
/datum/native_ops/proc/probe()
	if (!available())
		return FALSE
	var/reply = lib_call("native_ops_version", list())
	if (failed(reply))
		return FALSE
	if (!length(reply))
		last_error = "native_ops library gave no version"
		return FALSE
	return TRUE

/datum/native_ops/proc/lib_call(fn, list/arguments)
	try
		return call_ext(lib, fn)(arglist(arguments))
	catch (var/exception/error)
		last_error = "call_ext [fn] failed: [error]"
		return "ERR:[last_error]"

/datum/native_ops/proc/failed(reply)
	if (!istext(reply) || copytext(reply, 1, 5) == "ERR:")
		last_error = istext(reply) ? copytext(reply, 5) : "no reply"
		return TRUE
	return FALSE

/// Opens the persistent 64-bit helper session if not already open.
/datum/native_ops/proc/open()
	if (id)
		return TRUE
	if (!available())
		return FALSE
	var/reply = lib_call("native_ops_open", list(helper))
	if (failed(reply))
		return FALSE
	id = reply
	return TRUE

/// Closes the helper session if open.
/datum/native_ops/proc/close()
	if (id)
		lib_call("native_ops_close", list(id))
		id = null
	return TRUE

/// Sends one raw opcode + text payload to the helper and returns the reply string, or null on error.
/datum/native_ops/proc/call_op(op, payload = "")
	last_error = null
	if (!open())
		return null
	var/reply = lib_call("native_ops_call", list(id, op, payload))
	if (failed(reply))
		if (findtext(last_error, "helper exited") || findtext(last_error, "bad session"))
			id = null
		return null
	return reply

/// Calls OP_PING and returns TRUE when the helper replies "PONG".
/datum/native_ops/proc/ping()
	return call_op(NATIVE_OPS_OP_PING, "") == "PONG"

/// Queries OP_VERSION, caches the decoded JSON in capabilities, and returns it (or null on failure).
/datum/native_ops/proc/version_info()
	var/reply = call_op(NATIVE_OPS_OP_VERSION, "")
	if (!istext(reply))
		return null
	var/list/decoded = decode_json(reply)
	if (islist(decoded))
		capabilities = decoded
	return decoded

/datum/native_ops/proc/decode_json(text)
	if (!istext(text) || !length(text))
		last_error = "empty JSON reply"
		return null
	try
		var/decoded = json_decode(text)
		if (islist(decoded))
			return decoded
		last_error = "unexpected JSON reply"
		return null
	catch (var/exception/error)
		last_error = "invalid JSON reply: [error]"
		return null

/datum/native_ops/proc/build_batch_payload(list/items, root = null, list/extra_opts = null, allow_b64 = FALSE)
	if (!islist(items) || !items.len)
		last_error = "empty batch"
		return null
	var/list/lines = list()
	var/cr = ascii2text(13)
	if (istext(root) && length(root))
		if (findtext(root, "\n") || findtext(root, cr))
			last_error = "invalid root path"
			return null
		lines += "root=[root]"
	if (islist(extra_opts))
		for (var/opt in extra_opts)
			if (!istext(opt) || findtext(opt, "\n") || findtext(opt, cr))
				last_error = "invalid batch option"
				return null
			lines += opt
	lines += "--"
	for (var/item in items)
		if (!istext(item) || !length(item) || findtext(item, "\n") || findtext(item, cr))
			last_error = "invalid batch entry"
			return null
		if (allow_b64 && copytext(item, 1, 5) == "b64:")
			lines += item
			continue
		var/rel = (allow_b64 && copytext(item, 1, 6) == "file:") ? copytext(item, 6) : item
		if (!native_ops_path_valid(rel))
			last_error = "rejected path: [rel]"
			return null
		lines += item
	return jointext(lines, "\n")

/// Generates a deterministic 2D noise grid (W x H) in a single helper call.
/// format may be "hex", "csv", or "b64" (DM call_ext returns NUL-terminated text).
/datum/native_ops/proc/noise_grid(w, h, seed = 0, scale = 0.1, octaves = 1, persistence = 0.5, lacunarity = 2, mode = "value", format = "hex", ox = 0, oy = 0)
	if (!isnum(w) || !isnum(h) || w < 1 || h < 1)
		last_error = "invalid grid dimensions"
		return null
	if (format != "hex" && format != "csv" && format != "b64")
		last_error = "unsupported DM noise format: [format]"
		return null
	var/list/lines = list(
		"w=[num2text(round(w), 12)]",
		"h=[num2text(round(h), 12)]",
		"seed=[num2text(round(seed), 12)]",
		"scale=[scale]",
		"octaves=[num2text(round(octaves), 12)]",
		"persistence=[persistence]",
		"lacunarity=[lacunarity]",
		"mode=[mode]",
		"format=[format]",
		"ox=[ox]",
		"oy=[oy]",
	)
	return call_op(NATIVE_OPS_OP_NOISE_GRID, jointext(lines, "\n"))

/// Batch-hashes relative file paths under root using FNV-1a64 and/or SHA-256.
/datum/native_ops/proc/hash_files(list/paths, root = null, algo = "both")
	if (algo != "both" && algo != "fnv1a64" && algo != "sha256")
		last_error = "invalid algo: [algo]"
		return null
	var/payload = build_batch_payload(paths, root, list("algo=[algo]"), FALSE)
	if (!payload)
		return null
	var/reply = call_op(NATIVE_OPS_OP_HASH_BATCH, payload)
	return istext(reply) ? decode_json(reply) : null

/// Strips tEXt/iTXt/tIME chunks while preserving DMI zTXt Description and verifying CRC32.
/// items may contain safe relative paths (or "file:<rel>") and "b64:<base64>" payloads.
/datum/native_ops/proc/strip_dmi_batch(list/items, root = null, in_place = FALSE, out_dir = null)
	var/list/opts = list()
	if (in_place)
		opts += "in_place=1"
	if (istext(out_dir) && length(out_dir))
		opts += "out_dir=[out_dir]"
	var/payload = build_batch_payload(items, root, opts, TRUE)
	if (!payload)
		return null
	var/reply = call_op(NATIVE_OPS_OP_DMI_STRIP_BATCH, payload)
	return istext(reply) ? decode_json(reply) : null

/// Reads PNG/DMI dimensions, chunk summary, CRC status, and (when built with zlib) DMI states.
/datum/native_ops/proc/dmi_info_batch(list/items, root = null)
	var/payload = build_batch_payload(items, root, null, TRUE)
	if (!payload)
		return null
	var/reply = call_op(NATIVE_OPS_OP_DMI_INFO_BATCH, payload)
	return istext(reply) ? decode_json(reply) : null

/// Converts a batch of 8-bit PNGs to uniform RGBA greyscale previews (requires zlib build).
/datum/native_ops/proc/greyscale_png_batch(list/items, root = null, out_dir = null)
	var/list/opts = list()
	if (istext(out_dir) && length(out_dir))
		opts += "out_dir=[out_dir]"
	var/payload = build_batch_payload(items, root, opts, TRUE)
	if (!payload)
		return null
	var/reply = call_op(NATIVE_OPS_OP_PNG_GREYSCALE_BATCH, payload)
	return istext(reply) ? decode_json(reply) : null
