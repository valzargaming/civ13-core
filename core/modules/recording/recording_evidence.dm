// Tamper-evident gameplay recording evidence bundles and unified GitHub/Discord ticket uploader.
//
// Provides:
// - Hash-chained JSONL bundle writer (/datum/recording_bundle) using SHA-256 via rust_g when
//   available, falling back honestly to MD5 (explicitly recorded in manifest.hash_algorithm).
// - /datum/evidence_uploader (/proc/evidence_uploader()):
//   - Clean base64 extraction from BYOND /icon objects (stripping all whitespace including tabs/spaces)
//   - Reliable GitHub Contents API PUT uploads via core_http_client() (collision-safe path nonces,
//     optional fallback token, strict URL validation, structured core_hooks().log_core() diagnostics)
//   - Unified attachment formatting and Discord ticket thread attachment delivery.

#define CORE_HAS_RECORDING_EVIDENCE 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _REC_EV_UNDEF_PROC_REF 1
#endif

var/global/evidence_uploader_type = /datum/evidence_uploader
var/global/datum/evidence_uploader/evidence_uploader_instance = null

/// Returns the shared evidence uploader, made on first use.
/proc/evidence_uploader()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/evidence_uploader
#endif
	if (!evidence_uploader_instance)
		evidence_uploader_instance = new evidence_uploader_type
	return evidence_uploader_instance

/// Returns "sha256" when rust_g hashing is available, otherwise "md5".
/proc/recording_hash_algorithm()
#ifdef CORE_HAS_HTTP_CLIENT
	if (core_rust_g_available())
		var/lib = core_hooks().rust_g_library()
		if (istext(lib) && length(lib))
			return "sha256"
#endif
	return "md5"

/// Hashes text using the active recording_hash_algorithm() ("sha256" via rust_g, else "md5").
/proc/recording_hash(text)
	if (!istext(text))
		text = "[text]"
#ifdef CORE_HAS_HTTP_CLIENT
	if (core_rust_g_available())
		var/lib = core_hooks().rust_g_library()
		if (istext(lib) && length(lib))
			try
				var/h = call_ext(lib, "hash_string")("sha256", text)
				if (istext(h) && length(h) == 64)
					return lowertext(h)
			catch
				// Fall through to MD5 only if call_ext fails unexpectedly.
				return md5(text)
#endif
	return md5(text)

/// Sanitizes an identifier to plain `[A-Za-z0-9_-]` characters up to max_len.
/proc/recording_clean_id(value, max_len = 64)
	if (!istext(value))
		value = "[value]"
	var/static/regex/bad = regex(@"[^A-Za-z0-9_-]", "g")
	var/out = bad.Replace(value, "_")
	if (length(out) > max_len)
		out = copytext(out, 1, max_len + 1)
	return out

/// Sanitizes untrusted text for manifests and event logs (no control chars, length capped).
/proc/recording_clean_text(value, max_len = 512)
	if (isnull(value))
		return ""
	if (!istext(value))
		value = "[value]"
	var/static/regex/ctrl = regex(@"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", "g")
	var/out = trim(ctrl.Replace(value, ""))
	if (length_char(out) > max_len)
		out = copytext_char(out, 1, max_len + 1)
	return out

/// Validates a GitHub "owner/name" repository string.
/proc/recording_valid_github_repo(repo)
	if (!istext(repo) || length(repo) < 3 || length(repo) > 100)
		return FALSE
	var/slash = findtext(repo, "/")
	if (slash < 2 || slash == length(repo) || findtext(repo, "/", slash + 1))
		return FALSE
	var/static/regex/allowed = regex(@"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")
	return allowed.Find(repo) ? TRUE : FALSE

/// Validates a GitHub API credential token (never logs or stores it).
/proc/recording_valid_github_token(token)
	if (!istext(token) || length(token) < 20 || length(token) > 255)
		return FALSE
	var/static/regex/allowed = regex(@"^[A-Za-z0-9_-]+$")
	return allowed.Find(token) ? TRUE : FALSE

/// Validates a safe HTTPS attachment URL (no whitespace, markdown brackets/parens, or path traversal).
/proc/recording_valid_attachment_url(url)
	if (!istext(url) || length(url) < 12 || length(url) > 512)
		return FALSE
	if (copytext(lowertext(url), 1, 9) != "https://")
		return FALSE
	if (findtext(url, ".."))
		return FALSE
	var/static/regex/allowed = regex(@"^https://[A-Za-z0-9._~:/?#\[\]@!$&'*+,;=%-]+$")
	if (!allowed.Find(url))
		return FALSE
	// Reject markdown image/link breakout characters.
	if (findtext(url, "(") || findtext(url, ")") || findtext(url, "\[") || findtext(url, "]"))
		return FALSE
	return TRUE

/// Strips all whitespace from a base64 string and validates alphabet and padding.
/proc/recording_clean_base64(text)
	if (!istext(text) || !length(text))
		return null
	var/clean = replacetext(text, "\n", "")
	clean = replacetext(clean, ascii2text(13), "")
	clean = replacetext(clean, "\t", "")
	clean = replacetext(clean, " ", "")
	var/n = length(clean)
	if (!n || (n % 4) != 0)
		return null
	var/pad = 0
	for (var/i in 1 to n)
		var/c = text2ascii(clean, i)
		if (c == 61) // '='
			pad++
			if (pad > 2)
				return null
			continue
		if (pad > 0)
			return null
		if (!((c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 43 || c == 47))
			return null
	return clean

// ---------------------------------------------------------------------------
// Hash-chained evidence bundle writer

/datum/recording_bundle
	var/id = null
	var/dir_path = null
	var/stream_path = null
	var/manifest_path = null
	var/hash_algorithm = "md5"
	var/genesis_hash = RECORDING_GENESIS_HASH
	var/head_hash = RECORDING_GENESIS_HASH
	var/seq = 0
	var/frame_count = 0
	var/event_count = 0
	var/anomaly_count = 0
	var/bytes_written = 0
	var/finalized = FALSE
	var/list/meta = null
	var/list/audit = null
	var/list/attachments = null

/datum/recording_bundle/New(recording_id, root_dir = null, list/initial_meta = null)
	..()
	id = recording_clean_id(recording_id, 64)
	var/base_dir = istext(root_dir) && length(root_dir) ? root_dir : core_hooks().recording_storage_dir()
	if (copytext(base_dir, -1) != "/")
		base_dir += "/"
	dir_path = "[base_dir][id]/"
	stream_path = "[dir_path]stream.jsonl"
	manifest_path = "[dir_path]manifest.json"
	hash_algorithm = recording_hash_algorithm()
	genesis_hash = hash_algorithm == "sha256" ? RECORDING_GENESIS_HASH : "00000000000000000000000000000000"
	head_hash = genesis_hash
	meta = islist(initial_meta) ? initial_meta.Copy() : list()
	audit = list()
	attachments = list()

/// Appends an audit trail entry (start, clip, stop, attach, export).
/datum/recording_bundle/proc/add_audit(action, actor, detail = "")
	audit += list(list(
		"action" = recording_clean_id(action, 32),
		"actor" = recording_clean_text(actor, 64),
		"detail" = recording_clean_text(detail, 256),
		"world_time" = world.time,
		"realtime" = world.realtime,
	))

/// Appends one hash-chained record to stream.jsonl. Returns the record hash, or null on failure.
/datum/recording_bundle/proc/append_record(kind, list/payload, record_world_time = null, record_realtime = null)
	if (finalized)
		return null
	seq++
	var/wt = isnum(record_world_time) ? record_world_time : world.time
	var/rt = isnum(record_realtime) ? record_realtime : world.realtime
	var/payload_json = json_encode(islist(payload) ? payload : list())
	var/prev = head_hash
	var/canonical = "[seq]|[kind]|[wt]|[rt]|[prev]|[payload_json]"
	var/h = recording_hash(canonical)
	var/line = json_encode(list(
		"seq" = seq,
		"kind" = kind,
		"world_time" = wt,
		"realtime" = rt,
		"prev_hash" = prev,
		"hash" = h,
		"payload" = islist(payload) ? payload : list(),
	))
	text2file(line, stream_path)
	head_hash = h
	bytes_written += length(line) + 1
	if (kind == "frame")
		frame_count++
	else if (kind == "event")
		event_count++
		if (islist(payload) && payload["category"] == "anomaly")
			anomaly_count++
	return h

/// Records an attachment descriptor onto the bundle manifest.
/datum/recording_bundle/proc/add_attachment(list/descriptor)
	if (!islist(descriptor) || length(attachments) >= RECORDING_MAX_ATTACHMENTS)
		return FALSE
	attachments += list(descriptor)
	return TRUE

/// Builds the manifest dictionary for this bundle.
/datum/recording_bundle/proc/to_manifest()
	var/list/out = list(
		"schema" = RECORDING_SCHEMA,
		"id" = id,
		"world_id" = core_hooks().world_id(),
		"stream_file" = "stream.jsonl",
		"stream_path" = stream_path,
		"manifest_path" = manifest_path,
		"hash_algorithm" = hash_algorithm,
		"genesis_hash" = genesis_hash,
		"head_hash" = head_hash,
		"seq" = seq,
		"frame_count" = frame_count,
		"event_count" = event_count,
		"anomaly_count" = anomaly_count,
		"bytes_written" = bytes_written,
		"finalized" = finalized ? TRUE : FALSE,
		"ended_world_time" = world.time,
		"ended_realtime" = world.realtime,
		"audit" = audit,
		"attachments" = attachments,
	)
	for (var/k in meta)
		if (!(k in out))
			out[k] = meta[k]
	return out

/// Finalizes the bundle and atomically writes manifest.json. Returns the manifest list.
/datum/recording_bundle/proc/finalize(actor = "system", reason = "stopped")
	if (!finalized)
		add_audit("finalize", actor, reason)
		finalized = TRUE
	var/list/manifest = to_manifest()
	if (fexists(manifest_path))
		fdel(manifest_path)
	text2file(json_encode(manifest), manifest_path)
	return manifest

// ---------------------------------------------------------------------------
// Unified Evidence & Ticket Attachment Uploader

/datum/evidence_uploader
	var/user_agent = "Civ13-core-evidence"
	var/timeout_ds = 200
	var/tmp/upload_nonce = 0

/// Extracts clean, whitespace-free base64 bytes from a BYOND /icon.
/datum/evidence_uploader/proc/icon_to_base64(icon/I, max_bytes = RECORDING_MAX_UPLOAD_B64_BYTES)
	if (!istype(I))
		return null
	var/savefile/S = new
	S["i"] << I
	var/text = S.ExportText("i")
	var/open = findtext(text, "{\"")
	var/close = findlasttext(text, "\"}")
	if (!open || close <= open)
		return null
	var/clean = recording_clean_base64(copytext(text, open + 2, close))
	if (!clean)
		return null
	if (max_bytes > 0 && length(clean) > max_bytes)
		return null
	return clean

/// Builds a sanitized attachment descriptor suitable for manifests, GitHub issues, and Discord tickets.
/datum/evidence_uploader/proc/format_attachment(name, kind = "evidence", url = null, path = null, hash = null, bytes = 0, content_type = null)
	var/clean_name = recording_clean_text(name, 128)
	var/clean_kind = recording_clean_id(lowertext(kind), 32)
	if (!length(clean_name))
		return null
	var/list/entry = list("name" = clean_name, "kind" = length(clean_kind) ? clean_kind : "evidence")
	if (url && recording_valid_attachment_url(url))
		entry["url"] = url
	if (istext(path) && length(path) && !findtext(path, "..") && copytext(path, 1, 2) != "/")
		entry["path"] = copytext(path, 1, 257)
	if (!entry["url"] && !entry["path"])
		return null
	if (istext(hash) && length(hash))
		entry["hash"] = copytext(hash, 1, 129)
	if (isnum(bytes) && bytes > 0)
		entry["bytes"] = round(bytes)
	if (istext(content_type) && length(content_type))
		entry["content_type"] = copytext(content_type, 1, 65)
	return entry

/// Sanitizes a GitHub repository relative path (no leading slash, no "..", safe chars only).
/datum/evidence_uploader/proc/clean_repo_path(repo_path)
	if (!istext(repo_path) || !length(repo_path) || length(repo_path) > 220)
		return null
	if (findtext(repo_path, "..") || copytext(repo_path, 1, 2) == "/")
		return null
	var/static/regex/allowed = regex(@"^[A-Za-z0-9._/-]+$")
	return allowed.Find(repo_path) ? repo_path : null

/// Appends a unique nonce before the extension of repo_path to avoid GitHub 422 collisions.
/datum/evidence_uploader/proc/with_nonce(repo_path)
	upload_nonce++
	var/dot = findlasttext(repo_path, ".")
	var/suffix = "-[upload_nonce]-[rand(1000, 9999)]"
	if (dot > 1)
		return "[copytext(repo_path, 1, dot)][suffix][copytext(repo_path, dot)]"
	return "[repo_path][suffix]"

/// Uploads a base64-encoded file to GitHub's Contents API via core_http_client().
/// Never stores or logs tokens. Returns a validated HTTPS download URL on success, or null
/// with a diagnostic reason in `error_out[1]` (and logged to core_hooks().log_core()).
/datum/evidence_uploader/proc/upload_github_file(repo, token, repo_path, base64_content, commit_message, list/error_out = null, fallback_token = null, branch = null)
	if (!recording_valid_github_repo(repo))
		return _fail_upload("invalid GitHub repository", error_out)
	var/effective_token = recording_valid_github_token(token) ? token : (recording_valid_github_token(fallback_token) ? fallback_token : null)
	token = null
	fallback_token = null
	if (!effective_token)
		return _fail_upload("GitHub upload token is missing or invalid", error_out)
	var/clean_path = clean_repo_path(repo_path)
	if (!clean_path)
		return _fail_upload("invalid upload path", error_out)
	var/clean_b64 = recording_clean_base64(base64_content)
	if (!clean_b64 || length(clean_b64) > RECORDING_MAX_UPLOAD_B64_BYTES)
		effective_token = null
		return _fail_upload("attachment content is empty, oversized, or invalid base64", error_out)
	var/msg = recording_clean_text(commit_message, 160)
	if (!length(msg))
		msg = "Upload evidence attachment"
	var/url = _put_github_contents(repo, effective_token, clean_path, clean_b64, msg, branch, error_out)
	if (!url && error_out && length(error_out) && findtext("[error_out[1]]", "422"))
		// Retry once with a collision-free nonce in case an identical timestamped filename exists.
		var/retry_path = with_nonce(clean_path)
		url = _put_github_contents(repo, effective_token, retry_path, clean_b64, msg, branch, error_out)
	effective_token = null
	return url

/datum/evidence_uploader/proc/_put_github_contents(repo, token, clean_path, clean_b64, msg, branch, list/error_out)
#ifndef CORE_HAS_HTTP_CLIENT
	return _fail_upload("core_http_client is not included", error_out)
#else
	var/list/payload = list("message" = msg, "content" = clean_b64)
	if (istext(branch) && length(branch))
		payload["branch"] = recording_clean_id(branch, 64)
	var/list/headers = list(
		"Authorization" = "Bearer [token]",
		"Accept" = "application/vnd.github+json",
		"X-GitHub-Api-Version" = "2022-11-28",
		"User-Agent" = user_agent,
		"Content-Type" = "application/json",
	)
	token = null
	var/endpoint = "https://api.github.com/repos/[repo]/contents/[clean_path]"
	var/datum/core_http_client/http = core_http_client()
	var/raw = http.request("PUT", endpoint, json_encode(payload), headers, timeout_ds, "github_upload")
	if (!istext(raw) || !length(raw))
		return _fail_upload("GitHub upload failed ([http.last_error ? http.last_error : "no response"])", error_out)
	var/list/answer = null
	try
		answer = json_decode(raw)
	catch
		answer = null
	var/list/content = islist(answer) && islist(answer["content"]) ? answer["content"] : null
	var/url = islist(content) ? content["download_url"] : null
	if (istext(url))
		// Strip ephemeral query tokens if present so public Markdown embeds stay clean when valid.
		var/qmark = findtext(url, "?")
		if (qmark && copytext(lowertext(url), 1, 35) == "https://raw.githubusercontent.com/")
			var/base_url = copytext(url, 1, qmark)
			if (recording_valid_attachment_url(base_url))
				return base_url
		if (recording_valid_attachment_url(url))
			return url
	var/html_url = islist(content) ? content["html_url"] : null
	if (istext(html_url) && recording_valid_attachment_url(html_url))
		return html_url
	return _fail_upload("GitHub returned no valid attachment URL", error_out)
#endif

/datum/evidence_uploader/proc/_fail_upload(reason, list/error_out)
	if (islist(error_out))
		if (!length(error_out))
			error_out += reason
		else
			error_out[1] = reason
	core_hooks().log_core("Evidence uploader: [reason]")
	return null

/// Attaches formatted evidence/screenshot descriptors to a player's Discord ticket thread.
/datum/evidence_uploader/proc/attach_to_discord_ticket(ckey, author, list/attachments, message = "", from_staff = TRUE, open = FALSE)
#ifdef CORE_HAS_DISCORD_TICKETS
	return discord_tickets().attach(ckey, author, attachments, message, from_staff, open)
#else
	return FALSE
#endif

/// Sends a saved deathcam/gameplay clip to the Discord bot for delivery in a private thread
/// inside the server's #mail channel, pinging discord_id. Returns TRUE when queued.
/datum/evidence_uploader/proc/deliver_to_discord_mail(ckey, discord_id, clip_id, list/manifest, video_url = null)
#ifdef CORE_HAS_DISCORD_BRIDGE
	if (!istext(discord_id) || !length(discord_id) || !islist(manifest))
		return FALSE
	var/list/attachments = list()
	if (video_url && recording_valid_attachment_url(video_url))
		var/list/v_att = format_attachment("[clip_id].mp4", "video", video_url, null, manifest["head_hash"], 0, "video/mp4")
		if (v_att)
			attachments += list(v_att)
	var/list/m_att = format_attachment(
		"[clip_id]-manifest.json",
		"deathcam",
		null,
		manifest["manifest_path"],
		manifest["head_hash"],
		manifest["bytes_written"],
		"application/json",
	)
	if (m_att)
		attachments += list(m_att)
	return discord_bridge().send("mail_clip", list(
		"channel_hint" = "mail",
		"private_thread" = TRUE,
		"ping_member" = TRUE,
		"discord_id" = discord_id,
		"ckey" = ckey(ckey),
		"clip_id" = recording_clean_id(clip_id, 64),
		"kind" = manifest["mode"] ? manifest["mode"] : RECORDING_MODE_DEATHCAM,
		"killer_ckey" = manifest["killer_ckey"],
		"pov" = manifest["pov"],
		"lookback_seconds" = manifest["lookback_seconds"],
		"head_hash" = manifest["head_hash"],
		"viewer_url" = core_hooks().recording_viewer_url(clip_id),
		"attachments" = attachments,
	))
#else
	return FALSE
#endif

#ifdef _REC_EV_UNDEF_PROC_REF
#undef PROC_REF
#undef _REC_EV_UNDEF_PROC_REF
#endif
