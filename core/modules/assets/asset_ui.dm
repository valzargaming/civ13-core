// UI and browser asset delivery (core/modules/assets/).
//
// Offloads UI/browser assets (TGUI bundles, CSS/JS, fonts, designer spritesheets) from
// DreamDaemon's browse_rsc() queue via pluggable delivery modes:
// - ASSET_UI_MODE_WEBROOT: browsers load immutable content-hashed URLs directly from CDN/webroot
//   (0 browse_rsc() calls on DreamDaemon).
// - ASSET_UI_MODE_BROWSE_RSC: lazy, deduplicated per-client browse_rsc() with optional versioned
//   filenames to avoid stale browser caches across server updates, without legacy sleep(1) Topic()
//   verify loops.
//
// Game-neutral: games declare /datum/asset_ui_group subtypes or register groups at runtime.
// Registries are created lazily on first use.

#define CORE_HAS_ASSET_UI 1

var/global/asset_ui_type = /datum/asset_ui_registry
var/global/datum/asset_ui_registry/asset_ui_instance = null

/// Returns this world's UI asset registry, made on first use.
/proc/asset_ui()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/asset_ui_registry // checked by DreamChecker; nothing at compile time
#endif
	if (!asset_ui_instance)
		asset_ui_instance = new asset_ui_type
	return asset_ui_instance

// ---------------------------------------------------------------------------
// UI asset group definition

/datum/asset_ui_group
	// Unique group id; a group without one is abstract.
	var/id = null
	// Optional explicit content version; computed lazily from files when null.
	var/version = null
	// logical filename -> compiled resource ref (used in browse_rsc mode).
	var/list/files = null
	// When TRUE and version is set, browse_rsc() sends files under "<stem>.<version>.<ext>".
	var/versioned_browse_names = TRUE
	var/tmp/registered = FALSE

/// Populates files and computes a deterministic content digest when version is unset.
/// Subtypes may override this to populate files lazily before calling ..().
/datum/asset_ui_group/proc/register(datum/asset_ui_registry/registry)
	registered = TRUE
	if (!version && islist(files) && length(files))
		version = compute_version()

/// Computes a 12-char MD5 version tag across sorted logical names and their resource digests.
/datum/asset_ui_group/proc/compute_version()
	if (!islist(files) || !length(files))
		return null
	var/list/names = list()
	for (var/name in files)
		var/at = names.len + 1
		for (var/i in 1 to names.len)
			if (sorttextEx(name, names[i]) > 0)
				at = i
				break
		names.Insert(at, name)
	var/digests = ""
	for (var/name in names)
		var/ref = files[name]
		digests += "[name]=[ref ? md5(ref) : ""];"
	return copytext(md5(digests), 1, 13)

/// Filename used when delivering logical_name over browse_rsc().
/datum/asset_ui_group/proc/browse_name(logical_name)
	if (versioned_browse_names && istext(version) && length(version))
		return asset_versioned_name(logical_name, version)
	return logical_name

// ---------------------------------------------------------------------------
// UI asset registry

/datum/asset_ui_registry
	var/default_mode = ASSET_UI_MODE_AUTO
	// group id -> /datum/asset_ui_group (lazy).
	var/list/groups = null
	// group typepath -> /datum/asset_ui_group (lazy).
	var/list/groups_by_type = null
	var/tmp/subtypes_scanned = FALSE
	// client_key -> assoc list(sent_name = TRUE) (lazy).
	var/list/client_sent = null
	// Telemetry counters.
	var/tmp/browse_sent_count = 0
	var/tmp/browse_dedup_count = 0
	var/tmp/webroot_resolved_count = 0

/// Resolves a client or mob to the target client/mock object.
/datum/asset_ui_registry/proc/resolve_client(target)
	if (!target)
		return null
	if (ismob(target))
		var/mob/M = target
		return M.client
	return target

/// Stable key for per-client tracking tables.
/datum/asset_ui_registry/proc/client_key(C)
	return C ? REF(C) : null

/// Delivers one asset file to client C via browse_rsc(). Games or tests may override this hook.
/datum/asset_ui_registry/proc/send_browse_rsc(C, file_ref, filename)
	if (!istype(C, /client) || !file_ref || !istext(filename) || !length(filename))
		return FALSE
	var/client/CL = C
	CL << browse_rsc(file_ref, filename)
	return TRUE

/// Registers a /datum/asset_ui_group instance by id and type.
/datum/asset_ui_registry/proc/register_group(datum/asset_ui_group/G)
	if (!istype(G) || !asset_pack_id_valid(G.id))
		return null
	if (!G.registered)
		G.register(src)
	LAZYSET(groups, G.id, G)
	if (G.type != /datum/asset_ui_group)
		LAZYSET(groups_by_type, G.type, G)
	return G

/// Convenience helper to register an ad-hoc group from a logical_name -> resource map.
/datum/asset_ui_registry/proc/register_files(group_id, list/files, version = null, versioned_browse_names = TRUE)
	if (!asset_pack_id_valid(group_id) || !islist(files))
		return null
	var/datum/asset_ui_group/G = new
	G.id = group_id
	G.files = files.Copy()
	G.version = version
	G.versioned_browse_names = versioned_browse_names
	return register_group(G)

/// Lazily instantiates declared /datum/asset_ui_group subtypes on first lookup.
/datum/asset_ui_registry/proc/_scan_subtypes()
	if (subtypes_scanned)
		return
	subtypes_scanned = TRUE
	for (var/path in typesof(/datum/asset_ui_group) - /datum/asset_ui_group)
		if (groups_by_type && (path in groups_by_type))
			continue
		var/datum/asset_ui_group/G = new path
		if (!G.id)
			continue
		if (groups && (G.id in groups))
			continue
		register_group(G)

/// Looks up a registered UI group by id, typepath, or instance, scanning subtypes lazily.
/datum/asset_ui_registry/proc/group(key)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/asset_ui_group // checked by DreamChecker; nothing at compile time
#endif
	if (istype(key, /datum/asset_ui_group))
		var/datum/asset_ui_group/G = key
		if (!G.registered)
			G.register(src)
		return G
	if (ispath(key))
		if (groups_by_type && (key in groups_by_type))
			return groups_by_type[key]
		_scan_subtypes()
		return groups_by_type ? groups_by_type[key] : null
	if (istext(key))
		if (groups && (key in groups))
			return groups[key]
		_scan_subtypes()
		return groups ? groups[key] : null
	return null

/// Resolves group_id from a group id text, typepath, or /datum/asset_ui_group instance.
/datum/asset_ui_registry/proc/group_id_of(key)
	if (istext(key))
		return key
	var/datum/asset_ui_group/G = group(key)
	return G ? G.id : null

/// Effective UI delivery mode for client C and group_id: ASSET_UI_MODE_WEBROOT or ASSET_UI_MODE_BROWSE_RSC.
/// Automatically degrades to ASSET_UI_MODE_BROWSE_RSC if no CDN base URL or manifest ui_group is present.
/datum/asset_ui_registry/proc/delivery_mode(target, group_key)
	var/C = resolve_client(target)
	var/gid = group_id_of(group_key)
	var/wanted = gid ? core_hooks().asset_ui_mode(C, gid) : null
	if (!istext(wanted) || !length(wanted) || wanted == ASSET_UI_MODE_AUTO)
		wanted = default_mode
	if (wanted == ASSET_UI_MODE_BROWSE_RSC)
		return ASSET_UI_MODE_BROWSE_RSC
	var/datum/asset_manifest/M = asset_manifest()
	if (gid && M.effective_base_url() && M.ui_group(gid))
		return ASSET_UI_MODE_WEBROOT
	return ASSET_UI_MODE_BROWSE_RSC

/// Returns the URL (webroot mode) or cached browse_rsc filename (browse_rsc mode) for one UI file.
/datum/asset_ui_registry/proc/url_for(target, group_key, logical_name)
	if (!istext(logical_name) || !length(logical_name))
		return null
	var/gid = group_id_of(group_key)
	if (!gid)
		return null
	if (delivery_mode(target, gid) == ASSET_UI_MODE_WEBROOT)
		var/url = asset_manifest().ui_file_url(gid, logical_name)
		if (url)
			webroot_resolved_count++
			return url
	var/datum/asset_ui_group/G = group(group_key)
	if (!G || !islist(G.files) || !(logical_name in G.files))
		return null
	return G.browse_name(logical_name)

/// Returns an assoc list of logical_name -> URL or browse_rsc filename for every file in group_key.
/datum/asset_ui_registry/proc/urls_for_group(target, group_key)
	var/list/out = list()
	var/gid = group_id_of(group_key)
	if (!gid)
		return out
	if (delivery_mode(target, gid) == ASSET_UI_MODE_WEBROOT)
		var/list/mg = asset_manifest().ui_group(gid)
		var/list/mfiles = islist(mg) ? mg["files"] : null
		if (islist(mfiles))
			for (var/logical in mfiles)
				var/url = asset_manifest().ui_file_url(gid, logical)
				if (url)
					webroot_resolved_count++
					out[logical] = url
			return out
	var/datum/asset_ui_group/G = group(group_key)
	if (G && islist(G.files))
		for (var/logical in G.files)
			out[logical] = G.browse_name(logical)
	return out

/// Returns the active version tag for group_key (from manifest in webroot mode, else from group).
/datum/asset_ui_registry/proc/version_of(target, group_key)
	var/gid = group_id_of(group_key)
	if (!gid)
		return null
	if (delivery_mode(target, gid) == ASSET_UI_MODE_WEBROOT)
		var/list/mg = asset_manifest().ui_group(gid)
		if (islist(mg) && istext(mg["version"]))
			return mg["version"]
	var/datum/asset_ui_group/G = group(group_key)
	return G ? G.version : null

/// Ensures every file in group_key is available to target.
/// Sends 0 browse_rsc() calls in webroot mode; sends only unsent files in browse_rsc mode.
/// Returns the number of browse_rsc() transfers emitted.
/datum/asset_ui_registry/proc/ensure_group(target, group_key)
	var/C = resolve_client(target)
	if (!C)
		return 0
	var/gid = group_id_of(group_key)
	if (!gid)
		return 0
	if (delivery_mode(C, gid) == ASSET_UI_MODE_WEBROOT)
		return 0
	var/datum/asset_ui_group/G = group(group_key)
	if (!G || !islist(G.files) || !length(G.files))
		return 0
	var/ck = client_key(C)
	if (!ck)
		return 0
	var/list/sent = client_sent ? client_sent[ck] : null
	var/emitted = 0
	for (var/logical in G.files)
		var/send_name = G.browse_name(logical)
		if (sent && sent[send_name])
			browse_dedup_count++
			continue
		if (send_browse_rsc(C, G.files[logical], send_name))
			if (!sent)
				sent = list()
				LAZYSET(client_sent, ck, sent)
			sent[send_name] = TRUE
			browse_sent_count++
			emitted++
	return emitted

/// Alias for ensure_group().
/datum/asset_ui_registry/proc/send_group(target, group_key)
	return ensure_group(target, group_key)

/// Ensures one file in group_key is available to target. Returns TRUE if browse_rsc() was emitted.
/datum/asset_ui_registry/proc/ensure_file(target, group_key, logical_name)
	var/C = resolve_client(target)
	if (!C || !istext(logical_name) || !length(logical_name))
		return FALSE
	var/gid = group_id_of(group_key)
	if (!gid || delivery_mode(C, gid) == ASSET_UI_MODE_WEBROOT)
		return FALSE
	var/datum/asset_ui_group/G = group(group_key)
	if (!G || !islist(G.files) || !(logical_name in G.files))
		return FALSE
	var/ck = client_key(C)
	if (!ck)
		return FALSE
	var/send_name = G.browse_name(logical_name)
	var/list/sent = client_sent ? client_sent[ck] : null
	if (sent && sent[send_name])
		browse_dedup_count++
		return FALSE
	if (!send_browse_rsc(C, G.files[logical_name], send_name))
		return FALSE
	if (!sent)
		sent = list()
		LAZYSET(client_sent, ck, sent)
	sent[send_name] = TRUE
	browse_sent_count++
	return TRUE

/// TRUE when send_name has already been delivered to target via browse_rsc().
/datum/asset_ui_registry/proc/has_sent(target, send_name)
	var/C = resolve_client(target)
	var/ck = client_key(C)
	var/list/sent = (ck && client_sent) ? client_sent[ck] : null
	return (sent && sent[send_name]) ? TRUE : FALSE

/// Releases per-client tracking state on disconnect.
/datum/asset_ui_registry/proc/clear_client(target)
	var/C = resolve_client(target)
	var/ck = client_key(C)
	if (ck && client_sent)
		LAZYREMOVE(client_sent, ck)
