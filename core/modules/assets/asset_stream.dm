// World icon and sound streaming (core/modules/assets/).
//
// Manages two complementary BYOND 516 mechanisms without touching compiled .dmi/.ogg literals:
// 1. client.preload_rsc policy (0 / 1 / 2) and dynamic content-hashed HTTP(S) .zip pack URLs,
//    switching packs across region, ruleset, zone, and tech-level transitions while guarding
//    against oscillation churn (Dream Seeker caches each .zip URL permanently by filename).
// 2. Deduplicated, priority-ordered, per-client and global-throttled predictive prefetching via
//    `client << load_resource(file, keep_time)`, upgrading finite keep times when requested and
//    re-allowing warm-ups after a finite keep window expires.
//
// BYOND 516 note: asset streaming reduces client join latency, server egress bandwidth, and
// client memory residency; it does NOT reduce 32-bit DreamDaemon heap for .dmi files. Keep .dmi
// and sound assets compiled as `'...'` literals; never supply fcopy_rsc() or icon(file(...)) here.
//
// Game-neutral: context and compiled resource refs come from /datum/core_hooks or explicit calls.
// Registries are created lazily; background pumping idles at O(0) CPU when no client has work.

var/global/asset_streamer_type = /datum/asset_streamer
var/global/datum/asset_streamer/asset_streamer_instance = null
#ifdef CORE_HAS_SCHEDULER
var/global/datum/subsystem/asset_prefetch/SSasset_prefetch
#endif
// Lazy runtime sound file cache: normalized relative path -> file(path) resource handle.
var/global/list/core_sound_file_cache = null
var/global/core_sound_cache_hits = 0
var/global/core_sound_cache_loads = 0

/// Resolves a runtime sound file path via fexists()/file() and caches the handle on first use.
/// Allows games to keep large ambient or music .ogg/.wav tracks out of the compiled .rsc bundle
/// without repeating fexists()/file() disk probes on playback. Passed non-text resources return as-is.
/proc/core_sound_file(path)
	if (!istext(path))
		return path
	var/clean = replacetext(path, "\\", "/")
	while (copytext(clean, 1, 3) == "./")
		clean = copytext(clean, 3)
	if (!length(clean) || findtext(clean, "..") || copytext(clean, 1, 2) == "/" || findtext(clean, ":"))
		return path
	if (core_sound_file_cache && (clean in core_sound_file_cache))
		core_sound_cache_hits++
		return core_sound_file_cache[clean]
	if (!fexists(clean))
		return path
	var/resolved = file(clean)
	if (!resolved)
		return path
	LAZYSET(core_sound_file_cache, clean, resolved)
	core_sound_cache_loads++
	return resolved

/// Clears cached runtime sound file handles and returns the number of entries cleared.
/proc/core_sound_cache_clear()
	var/n = length(core_sound_file_cache)
	core_sound_file_cache = null
	return n

/// Returns this world's asset streamer service, made on first use.
/proc/asset_streamer()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/asset_streamer // checked by DreamChecker; nothing at compile time
#endif
	if (!asset_streamer_instance)
		asset_streamer_instance = new asset_streamer_type
	return asset_streamer_instance

/// Normalizes a BYOND client.preload_rsc numeric policy to 0, 1, or 2 (defaults to 1).
/proc/asset_preload_policy_normalize(policy)
	if (isnum(policy) && (policy == ASSET_PRELOAD_NONE || policy == ASSET_PRELOAD_COMPILED || policy == ASSET_PRELOAD_ALL))
		return policy
	return ASSET_PRELOAD_COMPILED

/// TRUE when requested keep_time (seconds; 0 = default, -1 = forever) strictly exceeds existing.
/proc/asset_keep_time_stronger(requested, existing)
	var/req = asset_keep_time_normalize(requested)
	var/cur = asset_keep_time_normalize(existing)
	if (cur == ASSET_PREFETCH_FOREVER)
		return FALSE
	if (req == ASSET_PREFETCH_FOREVER)
		return TRUE
	var/req_s = req == 0 ? ASSET_PREFETCH_DEFAULT_KEEP : req
	var/cur_s = cur == 0 ? ASSET_PREFETCH_DEFAULT_KEEP : cur
	return req_s > cur_s

// ---------------------------------------------------------------------------
// Per-client streaming state

/datum/asset_client_state
	var/client_ref = null
	// Exact last value applied to client.preload_rsc (0, 1, 2, or a validated .zip URL).
	var/last_preload_rsc = null
	// URL -> TRUE for pack URLs already applied to this client (prevents oscillation churn).
	var/list/applied_preload_urls = null
	// Active streaming context (e.g. "region", "ruleset", "zone", "tech_level").
	var/list/context = null
	// Ordered list of active pack ids from the last sync.
	var/list/active_packs = null
	// resource_key -> last keep_time sent (seconds; -1 = forever).
	var/list/sent_keep = null
	// resource_key -> world.time when last sent.
	var/list/sent_at = null
	// Pending prefetch entries, priority descending: list(file_ref, keep_time, priority, key).
	var/list/queue = null
	// resource_key -> entry list currently in queue (O(1) dedup and upgrade).
	var/list/queued_keys = null
	var/last_send_time = 0
	var/sent_count = 0
	var/dedup_skipped = 0
	var/dropped_count = 0

/datum/asset_client_state/Destroy(force = FALSE)
	client_ref = null
	applied_preload_urls = null
	context = null
	active_packs = null
	sent_keep = null
	sent_at = null
	queue = null
	queued_keys = null
	return ..()

// ---------------------------------------------------------------------------
// Asset streamer service

/datum/asset_streamer
	// Per-client and global throttling configuration.
	var/per_tick_client = ASSET_PREFETCH_PER_TICK_CLIENT
	var/per_tick_global = ASSET_PREFETCH_PER_TICK_GLOBAL
	var/min_interval_ds = ASSET_PREFETCH_MIN_INTERVAL_DS
	var/queue_max = ASSET_PREFETCH_QUEUE_MAX
	var/tracked_max = ASSET_PREFETCH_TRACKED_MAX
	// client_key -> /datum/asset_client_state (lazy).
	var/list/clients = null
	// Ordered client_keys with non-empty queues for round-robin pumping (lazy).
	var/list/queued_clients = null
	// Aggregate telemetry.
	var/tmp/total_sent = 0
	var/tmp/total_dedup_skipped = 0
	var/tmp/total_dropped = 0
	var/tmp/total_preload_switches = 0

/// Resolves a client or mob to the target client/mock object.
/datum/asset_streamer/proc/resolve_client(target)
	if (!target)
		return null
	if (ismob(target))
		var/mob/M = target
		return M.client
	return target

/// Stable key for per-client tracking tables.
/datum/asset_streamer/proc/client_key(C)
	return C ? REF(C) : null

/// TRUE when C is still live (not null or qdeleted).
/datum/asset_streamer/proc/client_alive(C)
	if (!C)
		return FALSE
	if (istype(C, /datum))
		var/datum/D = C
		if (QDELETED(D))
			return FALSE
	return TRUE

/// Stable dedup key for a compiled resource ref.
/datum/asset_streamer/proc/resource_key(file_ref)
	if (!file_ref)
		return null
	return "[file_ref]"

/// Applies client.preload_rsc. Games or tests may override this hook.
/datum/asset_streamer/proc/apply_preload_rsc(C, value)
	if (!istype(C, /client))
		return FALSE
	var/client/CL = C
	CL.preload_rsc = value
	return TRUE

/// Emits client << load_resource(file_ref, keep_time). Games or tests may override this hook.
/datum/asset_streamer/proc/send_load_resource(C, file_ref, keep_time = ASSET_PREFETCH_DEFAULT_KEEP)
	if (!istype(C, /client) || !file_ref)
		return FALSE
	var/client/CL = C
	CL << load_resource(file_ref, keep_time)
	return TRUE

/// Returns or creates /datum/asset_client_state for target.
/datum/asset_streamer/proc/state_for(target, create = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/asset_client_state // checked by DreamChecker; nothing at compile time
#endif
	var/C = resolve_client(target)
	if (!client_alive(C))
		return null
	var/ck = client_key(C)
	if (!ck)
		return null
	var/datum/asset_client_state/S = clients ? clients[ck] : null
	if (!S && create)
		S = new
		S.client_ref = C
		LAZYSET(clients, ck, S)
	else if (S)
		S.client_ref = C
	return S

/// Resolves the next client.preload_rsc value (a content-hashed .zip URL or numeric policy), or
/// null when no change should be applied.
/datum/asset_streamer/proc/resolve_preload_target(C, datum/asset_client_state/S, list/pack_ids, force_preload = FALSE)
	var/datum/asset_manifest/M = asset_manifest()
	var/starter_id = M.starter_pack_id()
	var/starter_url = starter_id ? M.pack_url(starter_id) : null
	var/first_sync = isnull(S.last_preload_rsc)

	// On initial join, prefer the small starter/base pack first to avoid pop-in without blocking join.
	if (first_sync && starter_url)
		if (force_preload || !S.applied_preload_urls || !S.applied_preload_urls[starter_url])
			return starter_url

	// Pick the highest-priority matching context pack whose .zip URL has not been applied yet.
	if (islist(pack_ids))
		for (var/pid in pack_ids)
			var/url = M.pack_url(pid)
			if (!url)
				continue
			if (force_preload)
				return url
			if (!S.applied_preload_urls || !S.applied_preload_urls[url])
				return url

	// If starter pack wasn't applied yet (for example manifest loaded after initial connect), use it.
	if (starter_url && (force_preload || !S.applied_preload_urls || !S.applied_preload_urls[starter_url]))
		return starter_url

	// Only fall back to numeric policy on initial sync (or forced reset) so active CDN clients are
	// never bounced back to preload_rsc = 1 (which would trigger a full .rsc download from DreamDaemon).
	if (first_sync || force_preload)
		return asset_preload_policy_normalize(core_hooks().asset_preload_policy())
	return null

/// Synchronizes client.preload_rsc and queues predictive load_resource() warm-ups for target's
/// current context. Safe to call in client/New() and on any region/ruleset/zone/tech transition.
/datum/asset_streamer/proc/sync_client(target, list/context = null, force_preload = FALSE)
	var/C = resolve_client(target)
	var/datum/asset_client_state/S = state_for(C, TRUE)
	if (!S)
		return null

	// Merge hook context with explicit context (explicit keys take precedence).
	var/list/merged = S.context ? S.context.Copy() : list()
	var/list/hook_ctx = core_hooks().asset_client_context(C)
	if (islist(hook_ctx))
		for (var/k in hook_ctx)
			if (isnull(hook_ctx[k]))
				merged -= k
			else
				merged[k] = hook_ctx[k]
	if (islist(context))
		for (var/k in context)
			if (isnull(context[k]))
				merged -= k
			else
				merged[k] = context[k]
	S.context = length(merged) ? merged : null

	var/datum/asset_manifest/M = asset_manifest()
	var/list/pack_ids = core_hooks().asset_pack_ids_for_context(C, S.context)
	if (!islist(pack_ids))
		pack_ids = M.match_packs(S.context)

	var/first_sync = isnull(S.last_preload_rsc)
	var/next_preload = resolve_preload_target(C, S, pack_ids, force_preload)
	var/preload_changed = FALSE
	if (!isnull(next_preload) && (force_preload || S.last_preload_rsc != next_preload))
		if (apply_preload_rsc(C, next_preload))
			S.last_preload_rsc = next_preload
			preload_changed = TRUE
			total_preload_switches++
			if (istext(next_preload))
				LAZYSET(S.applied_preload_urls, next_preload, TRUE)

	// Queue predictive load_resource() warm-ups for starter pack (on join) and active context packs.
	var/list/warm_packs = list()
	var/starter_id = M.starter_pack_id()
	if (first_sync && starter_id)
		warm_packs |= starter_id
	if (islist(pack_ids))
		for (var/pid in pack_ids)
			warm_packs |= pid

	var/queued = 0
	for (var/pid in warm_packs)
		var/list/files = core_hooks().asset_files_for_pack(pid)
		if (!islist(files) || !length(files))
			continue
		var/datum/asset_pack/P = M.pack(pid)
		var/keep_t = P ? P.keep_time : ASSET_PREFETCH_DEFAULT_KEEP
		var/prio = P ? P.priority : ASSET_PRIORITY_NORMAL
		queued += prefetch_files(C, files, keep_t, prio)

	S.active_packs = length(pack_ids) ? pack_ids.Copy() : null
	return list(
		"preload_rsc" = S.last_preload_rsc,
		"preload_changed" = preload_changed,
		"packs" = S.active_packs ? S.active_packs.Copy() : list(),
		"queued" = queued,
	)

/// Updates one context slot (for example "region", "ruleset", "zone", "tech_level") and re-syncs.
/datum/asset_streamer/proc/on_context_change(target, kind, value, list/extra = null, force_preload = FALSE)
	if (!istext(kind) || !length(kind))
		return null
	var/list/patch = list()
	patch[kind] = value
	if (islist(extra))
		for (var/k in extra)
			patch[k] = extra[k]
	return sync_client(target, patch, force_preload)

/// Convenience context hooks for core systems.
/datum/asset_streamer/proc/on_region_change(target, region_id, list/extra = null)
	return on_context_change(target, ASSET_CTX_REGION, region_id, extra)

/datum/asset_streamer/proc/on_ruleset_change(target, ruleset_id, list/extra = null)
	return on_context_change(target, ASSET_CTX_RULESET, ruleset_id, extra)

/datum/asset_streamer/proc/on_zone_change(target, zone_id, list/extra = null)
	return on_context_change(target, ASSET_CTX_ZONE, zone_id, extra)

/datum/asset_streamer/proc/on_tech_level_change(target, tech_level_id, list/extra = null)
	return on_context_change(target, ASSET_CTX_TECH_LEVEL, tech_level_id, extra)

/// Applies a context change to every target in targets (e.g. round ruleset start or global tech bump).
/datum/asset_streamer/proc/broadcast_context_change(list/targets, kind, value, list/extra = null)
	var/updated = 0
	if (!islist(targets))
		return 0
	for (var/T in targets)
		if (on_context_change(T, kind, value, extra))
			updated++
	return updated

/// TRUE when resource key is still within its active keep_time window on client state S.
/datum/asset_streamer/proc/_sent_still_active(datum/asset_client_state/S, key)
	if (!S.sent_keep || !(key in S.sent_keep))
		return FALSE
	var/cur_keep = S.sent_keep[key]
	if (cur_keep == ASSET_PREFETCH_FOREVER)
		return TRUE
	var/cur_s = cur_keep == 0 ? ASSET_PREFETCH_DEFAULT_KEEP : cur_keep
	var/sent_time = S.sent_at ? S.sent_at[key] : 0
	if (world.time - sent_time >= cur_s * 10)
		S.sent_keep -= key
		if (S.sent_at)
			S.sent_at -= key
		return FALSE
	return TRUE

/// Enqueues a single compiled resource ref for deduplicated, throttled load_resource() delivery.
/// Returns TRUE when newly enqueued, FALSE when deduplicated, invalid, or dropped due to queue cap.
/datum/asset_streamer/proc/prefetch_file(target, file_ref, keep_time = ASSET_PREFETCH_DEFAULT_KEEP, priority = ASSET_PRIORITY_NORMAL)
	var/C = resolve_client(target)
	if (!client_alive(C) || !file_ref)
		return FALSE
	var/key = resource_key(file_ref)
	if (!istext(key) || !length(key))
		return FALSE
	var/datum/asset_client_state/S = state_for(C, TRUE)
	if (!S)
		return FALSE
	var/norm_keep = asset_keep_time_normalize(keep_time)
	var/norm_prio = isnum(priority) ? priority : ASSET_PRIORITY_NORMAL

	// Skip if already sent and still active with an equal or stronger keep_time.
	if (_sent_still_active(S, key) && !asset_keep_time_stronger(norm_keep, S.sent_keep[key]))
		S.dedup_skipped++
		total_dedup_skipped++
		return FALSE

	// If already queued, upgrade keep_time and/or priority in place without duplicating.
	if (S.queued_keys && (key in S.queued_keys))
		var/list/existing = S.queued_keys[key]
		if (asset_keep_time_stronger(norm_keep, existing[2]))
			existing[2] = norm_keep
		if (norm_prio > existing[3])
			existing[3] = norm_prio
			S.queue -= list(existing)
			_insert_queue_entry(S, existing)
		S.dedup_skipped++
		total_dedup_skipped++
		return FALSE

	// Enforce per-client queue cap; only displace lowest-priority tail when strictly higher priority.
	if (S.queue && length(S.queue) >= queue_max)
		var/list/tail = S.queue[length(S.queue)]
		if (norm_prio <= tail[3])
			S.dropped_count++
			total_dropped++
			return FALSE
		S.queue.Cut(length(S.queue))
		if (S.queued_keys)
			S.queued_keys -= tail[4]
		S.dropped_count++
		total_dropped++

	var/list/entry = list(file_ref, norm_keep, norm_prio, key)
	_insert_queue_entry(S, entry)
	LAZYSET(S.queued_keys, key, entry)

	var/ck = client_key(C)
	if (ck && (!queued_clients || !(ck in queued_clients)))
		LAZYADD(queued_clients, ck)
#ifdef CORE_HAS_SCHEDULER
	if (SSasset_prefetch && !QDELETED(SSasset_prefetch))
		SSasset_prefetch.wake()
	else if (scheduler_instance && scheduler_instance.subsystems)
		var/datum/subsystem/asset_prefetch/found = scheduler_instance.get(/datum/subsystem/asset_prefetch)
		if (found && !QDELETED(found))
			SSasset_prefetch = found
			SSasset_prefetch.wake()
#endif
	return TRUE

/datum/asset_streamer/proc/_insert_queue_entry(datum/asset_client_state/S, list/entry)
	LAZYINITLIST(S.queue)
	var/prio = entry[3]
	var/at = S.queue.len + 1
	for (var/i in 1 to S.queue.len)
		var/list/other = S.queue[i]
		if (prio > other[3])
			at = i
			break
	S.queue.Insert(at, list(entry))

/// Enqueues a list of compiled resource refs. Returns the count newly queued.
/datum/asset_streamer/proc/prefetch_files(target, list/files, keep_time = ASSET_PREFETCH_DEFAULT_KEEP, priority = ASSET_PRIORITY_NORMAL)
	var/queued = 0
	if (!islist(files) || !length(files))
		return 0
	for (var/file_ref in files)
		if (prefetch_file(target, file_ref, keep_time, priority))
			queued++
	return queued

/// Pumps up to min(max_budget, per_tick_client) queued prefetches for the next client in round-robin
/// order. Returns the number of load_resource() sends emitted.
/datum/asset_streamer/proc/pump_next_client(max_budget = per_tick_global)
	if (!length(queued_clients) || max_budget <= 0)
		return 0
	var/ck = queued_clients[1]
	queued_clients.Cut(1, 2)
	if (!length(queued_clients))
		queued_clients = null

	var/datum/asset_client_state/S = clients ? clients[ck] : null
	if (!S || !client_alive(S.client_ref))
		_clear_client_key(ck)
		return 0
	if (!length(S.queue))
		return 0

	// Respect per-client minimum burst interval without starving other clients.
	if (min_interval_ds > 0 && S.last_send_time && (world.time - S.last_send_time) < min_interval_ds)
		LAZYADD(queued_clients, ck)
		return 0

	var/limit = min(max_budget, max(1, per_tick_client))
	var/emitted = 0
	while (emitted < limit && length(S.queue))
		var/list/entry = S.queue[1]
		S.queue.Cut(1, 2)
		var/key = entry[4]
		if (S.queued_keys)
			S.queued_keys -= key
			if (!length(S.queued_keys))
				S.queued_keys = null
		if (send_load_resource(S.client_ref, entry[1], entry[2]))
			_record_sent(S, key, entry[2])
			emitted++
	if (!length(S.queue))
		S.queue = null
	else
		LAZYADD(queued_clients, ck)
	if (emitted)
		S.last_send_time = world.time
	return emitted

/datum/asset_streamer/proc/_record_sent(datum/asset_client_state/S, key, keep_time)
	LAZYINITLIST(S.sent_keep)
	LAZYINITLIST(S.sent_at)
	if (!(key in S.sent_keep) && length(S.sent_keep) >= tracked_max)
		var/oldest_key = S.sent_keep[1]
		S.sent_keep -= oldest_key
		S.sent_at -= oldest_key
	S.sent_keep[key] = keep_time
	S.sent_at[key] = world.time
	S.sent_count++
	total_sent++

/// Pumps queued prefetches across all queued clients up to max_global sends.
/// Call this directly in games that do not include the core scheduler.
/datum/asset_streamer/proc/process_queue(max_global = per_tick_global)
	if (!length(queued_clients) || max_global <= 0)
		return 0
	var/budget = max_global
	var/remaining = length(queued_clients)
	var/sent_total = 0
	while (budget > 0 && remaining > 0 && length(queued_clients))
		var/sent = pump_next_client(budget)
		sent_total += sent
		budget -= sent
		remaining--
	return sent_total

/datum/asset_streamer/proc/_clear_client_key(ck)
	if (!ck)
		return
	LAZYREMOVE(queued_clients, ck)
	if (clients && (ck in clients))
		var/datum/asset_client_state/S = clients[ck]
		LAZYREMOVE(clients, ck)
		if (S)
			qdel(S)

/// Releases per-client streaming state (and UI browse_rsc tracking) on client disconnect.
/datum/asset_streamer/proc/clear_client(target)
	var/C = resolve_client(target)
	var/ck = client_key(C)
	_clear_client_key(ck)
#ifdef CORE_HAS_ASSET_UI
	if (asset_ui_instance && C)
		asset_ui_instance.clear_client(C)
#endif

/// Lightweight telemetry snapshot for diagnostics and operator APIs.
/datum/asset_streamer/proc/stats()
	var/pending = 0
	if (clients)
		for (var/ck in clients)
			var/datum/asset_client_state/S = clients[ck]
			if (S && S.queue)
				pending += length(S.queue)
	return list(
		"clients" = length(clients),
		"queued_clients" = length(queued_clients),
		"pending" = pending,
		"total_sent" = total_sent,
		"total_dedup_skipped" = total_dedup_skipped,
		"total_dropped" = total_dropped,
		"total_preload_switches" = total_preload_switches,
	)

/// Bounded operator telemetry for asset streaming and UI offload without eagerly allocating singletons.
/proc/asset_telemetry()
	var/list/stream_stats = asset_streamer_instance ? asset_streamer_instance.stats() : list(
		"clients" = 0,
		"queued_clients" = 0,
		"pending" = 0,
		"total_sent" = 0,
		"total_dedup_skipped" = 0,
		"total_dropped" = 0,
		"total_preload_switches" = 0,
	)
	var/list/ui_stats = null
	var/ui_active = FALSE
#ifdef CORE_HAS_ASSET_UI
	ui_active = asset_ui_instance ? TRUE : FALSE
	ui_stats = list(
		"browse_sent_count" = asset_ui_instance ? asset_ui_instance.browse_sent_count : 0,
		"browse_dedup_count" = asset_ui_instance ? asset_ui_instance.browse_dedup_count : 0,
		"webroot_resolved_count" = asset_ui_instance ? asset_ui_instance.webroot_resolved_count : 0,
		"default_mode" = asset_ui_instance ? asset_ui_instance.default_mode : ASSET_UI_MODE_AUTO,
	)
#endif
	var/manifest_loaded = asset_manifest_instance ? (asset_manifest_instance.loaded ? TRUE : FALSE) : FALSE
	var/sound_cached = length(core_sound_file_cache)
	var/active = (asset_streamer_instance || manifest_loaded || ui_active || sound_cached > 0) ? TRUE : FALSE
	return list(
		"active" = active,
		"manifest_loaded" = manifest_loaded,
		"streamer" = stream_stats,
		"ui" = ui_stats,
		"sound_cache" = list(
			"entries" = sound_cached,
			"loads" = core_sound_cache_loads,
			"hits" = core_sound_cache_hits,
		),
	)

#ifdef CORE_HAS_SCHEDULER
/datum/subsystem/asset_prefetch
	name = "Asset prefetch"
	wait = 5
	priority = 15
	flags = SS_NO_INIT | SS_BACKGROUND

/datum/subsystem/asset_prefetch/New()
	..()
	SSasset_prefetch = src
	next_fire = SS_IDLE_NEXT_FIRE

/datum/subsystem/asset_prefetch/on_scheduler_ready()
	SSasset_prefetch = src
	sync_next_fire()

/datum/subsystem/asset_prefetch/schedule_next_fire()
	sync_next_fire()

/datum/subsystem/asset_prefetch/proc/sync_next_fire()
	if (asset_streamer_instance && length(asset_streamer_instance.queued_clients))
		next_fire = max(round_started + wait, world.time)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/datum/subsystem/asset_prefetch/fire(resumed)
	if (!asset_streamer_instance || !length(asset_streamer_instance.queued_clients))
		return
	var/datum/asset_streamer/S = asset_streamer_instance
	var/budget = S.per_tick_global
	var/remaining = length(S.queued_clients)
	while (budget > 0 && remaining > 0 && length(S.queued_clients))
		var/sent = S.pump_next_client(budget)
		budget -= sent
		remaining--
		if (MC_TICK_CHECK)
			return
#endif
