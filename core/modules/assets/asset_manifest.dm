// Asset manifest loader and validator (core/modules/assets/).
//
// Reads the JSON manifest written by tools/assets/build_packs.py, validates all URLs, pack ids,
// relative paths, and schema version atomically, and resolves content-hashed pack and UI URLs.
//
// Game-neutral: selector keys ("regions", "rulesets", "zones", "tech_levels", or custom keys)
// and pack ids belong to games. Registries are created lazily on first use.

var/global/asset_manifest_type = /datum/asset_manifest
var/global/datum/asset_manifest/asset_manifest_instance = null

/// Returns this world's asset manifest registry, made on first use.
/proc/asset_manifest()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/asset_manifest // checked by DreamChecker; nothing at compile time
#endif
	if (!asset_manifest_instance)
		asset_manifest_instance = new asset_manifest_type
	return asset_manifest_instance

/// TRUE for a valid pack or UI group id: 1 to 64 of A-Z, a-z, 0-9, _ and -.
/proc/asset_pack_id_valid(value)
	if (!istext(value) || !length(value) || length(value) > 64)
		return FALSE
	for (var/i = 1, i <= length(value), i++)
		var/c = text2ascii(value, i)
		if (!((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 95))
			return FALSE
	return TRUE

/// TRUE for a safe version token: 1 to 64 of A-Z, a-z, 0-9, ., _ and -.
/proc/asset_version_token_valid(value)
	if (!istext(value) || !length(value) || length(value) > 64)
		return FALSE
	for (var/i = 1, i <= length(value), i++)
		var/c = text2ascii(value, i)
		if (!((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95))
			return FALSE
	return TRUE

/// TRUE for a safe relative POSIX asset path (no leading slash, no backslashes, no "." or "..",
/// and only ASCII letters, digits, '.', '_' and '-' within each path segment).
/proc/asset_rel_path_valid(path)
	if (!istext(path) || !length(path) || length(path) > 256)
		return FALSE
	if (findtext(path, "\\"))
		return FALSE
	var/list/segments = splittext(path, "/")
	if (!length(segments))
		return FALSE
	for (var/seg in segments)
		if (!length(seg) || seg == "." || seg == "..")
			return FALSE
		for (var/i = 1, i <= length(seg), i++)
			var/c = text2ascii(seg, i)
			if (!((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95))
				return FALSE
	return TRUE

/// TRUE for an http:// or https:// base URL with a non-empty host and no query, fragment,
/// backslash, quotes, angle brackets, whitespace, or control characters.
/proc/asset_base_url_valid(url)
	if (!istext(url) || !length(url) || length(url) > 512)
		return FALSE
	var/scheme_end = 0
	if (lowertext(copytext(url, 1, 9)) == "https://")
		scheme_end = 9
	else if (lowertext(copytext(url, 1, 8)) == "http://")
		scheme_end = 8
	else
		return FALSE
	if (length(url) < scheme_end)
		return FALSE
	var/first_host_char = copytext(url, scheme_end, scheme_end + 1)
	if (first_host_char == "/" || first_host_char == ":")
		return FALSE
	for (var/i = 1, i <= length(url), i++)
		var/c = text2ascii(url, i)
		if (c <= 32 || c >= 127)
			return FALSE
		// Reject query, fragment, quotes, angle brackets, backslash.
		if (c == 34 || c == 35 || c == 39 || c == 60 || c == 62 || c == 63 || c == 92)
			return FALSE
	return TRUE

/// Validates url as an http(s):// base URL and strips trailing slashes, or returns null.
/proc/asset_normalize_base_url(url)
	if (!asset_base_url_valid(url))
		return null
	var/out = url
	while (length(out) > 8 && copytext(out, length(out)) == "/")
		out = copytext(out, 1, length(out))
	// Reject bare scheme after stripping trailing slashes (e.g. "https:///").
	if (lowertext(out) == "http://" || lowertext(out) == "https://")
		return null
	return out

/// Joins a validated http(s):// base_url with a validated relative asset path, or returns null.
/proc/asset_join_url(base_url, rel_path)
	var/norm = asset_normalize_base_url(base_url)
	if (!norm || !asset_rel_path_valid(rel_path))
		return null
	return "[norm]/[rel_path]"

/// Inserts ".<version>" before the filename extension (or appends it if there is no extension).
/proc/asset_versioned_name(name, version)
	if (!istext(name) || !length(name) || !istext(version) || !length(version))
		return name
	var/dot = findlasttext(name, ".")
	var/slash = findlasttext(name, "/")
	if (dot && dot > slash + 1)
		return "[copytext(name, 1, dot)].[version][copytext(name, dot)]"
	return "[name].[version]"

/// Normalizes a load_resource() keep_time in seconds (-1 = forever, 0 = BYOND default, >0 = seconds).
/proc/asset_keep_time_normalize(keep_time)
	if (!isnum(keep_time))
		return ASSET_PREFETCH_DEFAULT_KEEP
	if (keep_time < 0)
		return ASSET_PREFETCH_FOREVER
	if (keep_time == 0)
		return 0
	return max(1, round(keep_time))

/// TRUE when a relative path ends with ".zip" (case-insensitive) and has a non-empty stem.
/proc/asset_is_zip_path(path)
	if (!asset_rel_path_valid(path) || length(path) <= 4)
		return FALSE
	return lowertext(copytext(path, length(path) - 3)) == ".zip"

// ---------------------------------------------------------------------------
// Pack record datum

/datum/asset_pack
	var/id = null
	var/file = null
	var/sha256 = null
	var/sha8 = null
	var/size_bytes = 0
	var/file_count = 0
	var/priority = ASSET_PRIORITY_NORMAL
	var/keep_time = ASSET_PREFETCH_DEFAULT_KEEP
	// axis name -> list of allowed values (e.g. "regions" -> list("north")).
	var/list/selectors = null
	// Forward-slash paths relative to .dme root packed into this zip.
	var/list/entries = null

/// TRUE when this pack has at least one non-empty selector and every selector axis matches context.
/datum/asset_pack/proc/matches_context(list/context)
	if (!islist(selectors) || !length(selectors) || !islist(context) || !length(context))
		return FALSE
	for (var/axis in selectors)
		var/list/allowed = selectors[axis]
		if (!islist(allowed) || !length(allowed))
			continue
		var/ctx_val = _context_value_for_axis(context, axis)
		if (isnull(ctx_val))
			return FALSE
		if (islist(ctx_val))
			var/matched = FALSE
			for (var/item in ctx_val)
				if (istext(item) && (item in allowed))
					matched = TRUE
					break
			if (!matched)
				return FALSE
		else if (!istext(ctx_val) || !(ctx_val in allowed))
			return FALSE
	return TRUE

/// Maps standard plural selector keys ("regions", "rulesets", "zones", "tech_levels") to singular
/// context keys while also accepting exact key matches for game-specific axes.
/datum/asset_pack/proc/_context_value_for_axis(list/context, axis)
	if (axis in context)
		return context[axis]
	switch (axis)
		if ("regions")
			return context[ASSET_CTX_REGION]
		if ("rulesets")
			return context[ASSET_CTX_RULESET]
		if ("zones")
			return context[ASSET_CTX_ZONE]
		if ("tech_levels")
			return context[ASSET_CTX_TECH_LEVEL]
	return null

// ---------------------------------------------------------------------------
// Manifest registry datum

/datum/asset_manifest
	var/loaded = FALSE
	var/auto_loaded = FALSE
	var/schema = 0
	var/base_url = null
	var/starter_pack = null
	// pack id -> /datum/asset_pack (lazy).
	var/list/packs = null
	// ui group id -> list("version" = text/null, "files" = list(logical_name = rel_path)) (lazy).
	var/list/ui_groups = null
	var/last_error = null
	var/tmp/bad_cdn_logged = FALSE

/// Clears all loaded manifest state so the next lookup or load starts fresh.
/datum/asset_manifest/proc/reset()
	loaded = FALSE
	auto_loaded = FALSE
	schema = 0
	base_url = null
	starter_pack = null
	packs = null
	ui_groups = null
	last_error = null
	bad_cdn_logged = FALSE

/// Lazily loads the manifest file configured via core_hooks().asset_manifest_path() once.
/datum/asset_manifest/proc/ensure_loaded()
	if (loaded || auto_loaded)
		return loaded
	auto_loaded = TRUE
	var/path = core_hooks().asset_manifest_path()
	if (istext(path) && length(path))
		return load_file(path)
	return FALSE

/// Reads and parses a manifest JSON file from disk. Keeps any previously loaded manifest on error.
/datum/asset_manifest/proc/load_file(path)
	auto_loaded = TRUE
	if (!istext(path) || !length(path) || !fexists(path))
		last_error = "manifest file missing"
		return FALSE
	var/text = null
	try
		text = file2text(path)
	catch (var/exception/E)
		last_error = "manifest read failed: [E]"
		return FALSE
	return load_json(text)

/// Decodes and validates a manifest JSON string. Keeps any previously loaded manifest on error.
/datum/asset_manifest/proc/load_json(text)
	auto_loaded = TRUE
	if (!istext(text) || !length(text))
		last_error = "manifest JSON is empty"
		return FALSE
	var/list/decoded = null
	try
		decoded = json_decode(text)
	catch (var/exception/E)
		last_error = "manifest JSON decode failed: [E]"
		return FALSE
	return load_data(decoded)

/// Validates a decoded manifest list and commits it atomically. Returns TRUE on success.
/datum/asset_manifest/proc/load_data(list/data)
	auto_loaded = TRUE
	if (!islist(data))
		return _fail("manifest root must be a JSON object")
	if (data["schema"] != ASSET_MANIFEST_SCHEMA)
		return _fail("unsupported manifest schema version: [data["schema"]]")

	var/new_base_url = null
	if (!isnull(data["base_url"]) && data["base_url"] != "")
		new_base_url = asset_normalize_base_url(data["base_url"])
		if (!new_base_url)
			return _fail("invalid manifest base_url")

	var/list/new_packs = null
	if (!isnull(data["packs"]))
		if (!islist(data["packs"]))
			return _fail("manifest packs must be a JSON object")
		var/list/raw_packs = data["packs"]
		for (var/pid in raw_packs)
			if (!asset_pack_id_valid(pid))
				return _fail("invalid pack id: [pid]")
			var/list/entry = raw_packs[pid]
			if (!islist(entry))
				return _fail("pack [pid] must be a JSON object")
			if (!asset_is_zip_path(entry["file"]))
				return _fail("pack [pid] needs a safe relative .zip file path")
			var/datum/asset_pack/P = new
			P.id = pid
			P.file = entry["file"]
			if (!isnull(entry["sha256"]))
				if (!istext(entry["sha256"]) || !asset_version_token_valid(entry["sha256"]))
					return _fail("pack [pid] has an invalid sha256")
				P.sha256 = entry["sha256"]
			if (!isnull(entry["sha8"]))
				if (!istext(entry["sha8"]) || !asset_version_token_valid(entry["sha8"]))
					return _fail("pack [pid] has an invalid sha8")
				P.sha8 = entry["sha8"]
			if (!isnull(entry["size_bytes"]))
				if (!isnum(entry["size_bytes"]) || entry["size_bytes"] < 0)
					return _fail("pack [pid] has an invalid size_bytes")
				P.size_bytes = entry["size_bytes"]
			if (!isnull(entry["file_count"]))
				if (!isnum(entry["file_count"]) || entry["file_count"] < 0)
					return _fail("pack [pid] has an invalid file_count")
				P.file_count = entry["file_count"]
			if (!isnull(entry["priority"]))
				if (!isnum(entry["priority"]))
					return _fail("pack [pid] has an invalid priority")
				P.priority = entry["priority"]
			if (!isnull(entry["keep_time"]))
				if (!isnum(entry["keep_time"]) || entry["keep_time"] < -1)
					return _fail("pack [pid] has an invalid keep_time")
				P.keep_time = asset_keep_time_normalize(entry["keep_time"])
			if (!isnull(entry["selectors"]))
				if (!islist(entry["selectors"]))
					return _fail("pack [pid] selectors must be a JSON object")
				var/list/raw_sel = entry["selectors"]
				var/list/parsed_sel = null
				for (var/axis in raw_sel)
					if (!asset_pack_id_valid(axis))
						return _fail("pack [pid] has an invalid selector key: [axis]")
					var/raw_vals = raw_sel[axis]
					if (!islist(raw_vals))
						return _fail("pack [pid] selector [axis] must be a list")
					var/list/clean_vals = list()
					for (var/v in raw_vals)
						if (!istext(v) || !length(v))
							return _fail("pack [pid] selector [axis] values must be non-empty text")
						clean_vals |= v
					if (length(clean_vals))
						LAZYSET(parsed_sel, axis, clean_vals)
				P.selectors = parsed_sel
			if (!isnull(entry["entries"]))
				if (!islist(entry["entries"]))
					return _fail("pack [pid] entries must be a list")
				var/list/clean_entries = list()
				for (var/rel in entry["entries"])
					if (!asset_rel_path_valid(rel))
						return _fail("pack [pid] has an invalid entry path: [rel]")
					clean_entries += rel
				if (length(clean_entries))
					P.entries = clean_entries
			LAZYSET(new_packs, pid, P)

	var/new_starter = null
	if (!isnull(data["starter_pack"]) && data["starter_pack"] != "")
		if (!istext(data["starter_pack"]) || !new_packs || !(data["starter_pack"] in new_packs))
			return _fail("starter_pack must reference a pack defined in packs")
		new_starter = data["starter_pack"]

	var/list/new_ui_groups = null
	if (!isnull(data["ui_groups"]))
		if (!islist(data["ui_groups"]))
			return _fail("manifest ui_groups must be a JSON object")
		var/list/raw_groups = data["ui_groups"]
		for (var/gid in raw_groups)
			if (!asset_pack_id_valid(gid))
				return _fail("invalid ui_group id: [gid]")
			var/list/g = raw_groups[gid]
			if (!islist(g))
				return _fail("ui_group [gid] must be a JSON object")
			var/g_version = null
			if (!isnull(g["version"]) && g["version"] != "")
				if (!asset_version_token_valid(g["version"]))
					return _fail("ui_group [gid] has an invalid version")
				g_version = g["version"]
			if (!islist(g["files"]))
				return _fail("ui_group [gid] needs a files map")
			var/list/raw_files = g["files"]
			var/list/clean_files = list()
			for (var/logical in raw_files)
				if (!asset_rel_path_valid(logical))
					return _fail("ui_group [gid] has an invalid logical file key: [logical]")
				var/rel_out = raw_files[logical]
				if (!asset_rel_path_valid(rel_out))
					return _fail("ui_group [gid] file [logical] has an invalid output path")
				clean_files[logical] = rel_out
			LAZYSET(new_ui_groups, gid, list("version" = g_version, "files" = clean_files))

	schema = data["schema"]
	base_url = new_base_url
	starter_pack = new_starter
	packs = new_packs
	ui_groups = new_ui_groups
	loaded = TRUE
	last_error = null
	return TRUE

/datum/asset_manifest/proc/_fail(reason)
	last_error = reason
	core_hooks().log_core("Asset manifest: [reason].")
	return FALSE

/// Effective CDN base URL: core_hooks().asset_cdn_base_url() overrides manifest base_url.
/// Returning "" from the hook explicitly disables CDN delivery even when manifest sets base_url.
/datum/asset_manifest/proc/effective_base_url()
	ensure_loaded()
	var/hook_url = core_hooks().asset_cdn_base_url()
	if (!isnull(hook_url))
		if (hook_url == "")
			return null
		var/norm = asset_normalize_base_url(hook_url)
		if (!norm)
			if (!bad_cdn_logged)
				bad_cdn_logged = TRUE
				core_hooks().log_core("Asset manifest: ignoring invalid asset_cdn_base_url().")
			return null
		return norm
	return base_url

/// Returns /datum/asset_pack for id, or null.
/datum/asset_manifest/proc/pack(id)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/asset_pack // checked by DreamChecker; nothing at compile time
#endif
	ensure_loaded()
	return (packs && istext(id)) ? packs[id] : null

/// Returns the full content-hashed .zip URL for pack id, or null when unavailable.
/datum/asset_manifest/proc/pack_url(id)
	var/datum/asset_pack/P = pack(id)
	if (!P)
		return null
	var/base = effective_base_url()
	return base ? asset_join_url(base, P.file) : null

/// Returns the manifest's starter_pack id, or null.
/datum/asset_manifest/proc/starter_pack_id()
	ensure_loaded()
	return starter_pack

/// Returns the full content-hashed .zip URL for the starter pack, or null.
/datum/asset_manifest/proc/starter_pack_url()
	ensure_loaded()
	return starter_pack ? pack_url(starter_pack) : null

/// Returns the manifest UI group descriptor list("version", "files") for group_id, or null.
/datum/asset_manifest/proc/ui_group(group_id)
	ensure_loaded()
	return (ui_groups && istext(group_id)) ? ui_groups[group_id] : null

/// Returns the full CDN/webroot URL for logical_name in ui_group group_id, or null.
/datum/asset_manifest/proc/ui_file_url(group_id, logical_name)
	var/list/group = ui_group(group_id)
	if (!islist(group))
		return null
	var/list/files = group["files"]
	var/rel = (islist(files) && istext(logical_name)) ? files[logical_name] : null
	if (!rel)
		return null
	var/base = effective_base_url()
	return base ? asset_join_url(base, rel) : null

/// Returns matched pack ids for context, sorted by priority descending then pack id ascending.
/datum/asset_manifest/proc/match_packs(list/context)
	ensure_loaded()
	var/list/matched = list()
	if (!packs || !islist(context) || !length(context))
		return matched
	for (var/pid in packs)
		var/datum/asset_pack/P = packs[pid]
		if (!P.matches_context(context))
			continue
		var/at = matched.len + 1
		for (var/i in 1 to matched.len)
			var/datum/asset_pack/other = packs[matched[i]]
			if (P.priority > other.priority || (P.priority == other.priority && sorttextEx(P.id, other.id) > 0))
				at = i
				break
		matched.Insert(at, pid)
	return matched
