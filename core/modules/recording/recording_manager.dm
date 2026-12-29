// Gameplay recording, rolling ring-buffer anti-cheat evidence, Overwatch deathcams,
// optional player self-recording, and Rigmesh live-client capture dispatch.
//
// Reuses /datum/discord_appearance_table (when CORE_HAS_DISCORD_ACTIVITY is defined) to capture
// deduplicated tile/appearance/icon deltas around any target mob or fixed turf with zero Dream
// Seeker client overhead. Works in event-only telemetry mode when discord_activity is omitted.
//
// Modes:
// - "staff":    On-demand moderation recording following a target mob/ckey or fixed turf.
// - "ring":     In-memory rolling ring buffer (last N seconds) with periodic keyframes; call
//               clip_ring() retroactively when a cheat report, ahelp, or anomaly fires.
// - "deathcam": Overwatch-style killer/victim lookback clip (see_invisible = 0) triggered on
//               death when core_hooks().recording_deathcam_enabled() is TRUE, with one-click
//               report_deathcam() attaching the tamper-evident bundle to a Discord ticket.
// - "player":   Opt-in player self-recording (gated by core_hooks().recording_player_allowed(),
//               strict quotas/cooldowns, see_invisible = 0 so invisible staff never leak).
// - "rigmesh":  Dispatches a rigmesh.byond.live_capture.v1 job spec for pixel-exact live
//               Dream Seeker ddagrab capture via core_hooks().recording_dispatch_rigmesh().

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _REC_MGR_UNDEF_PROC_REF 1
#endif

#ifndef LAZYINITLIST
#define LAZYINITLIST(L) if (!L) { L = list(); }
#define _REC_MGR_UNDEF_LAZYINITLIST 1
#endif

#ifndef TIMER_IDLE_NEXT_FIRE
#define TIMER_IDLE_NEXT_FIRE 1e30
#endif

var/global/gameplay_recorder_type = /datum/gameplay_recorder
var/global/datum/gameplay_recorder/gameplay_recorder_instance = null

/// Returns the shared gameplay recorder singleton, made on first use.
/proc/gameplay_recorder()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/gameplay_recorder
#endif
	if (!gameplay_recorder_instance)
		gameplay_recorder_instance = new gameplay_recorder_type
	return gameplay_recorder_instance

/// Resolves the enclosing turf of atom A, or null.
/proc/recording_turf_of(atom/A)
	for (var/atom/at = A; at; at = at.loc)
		if (isturf(at))
			return at
	return null

/// Returns TRUE when event category is one of the recognized telemetry categories.
/proc/recording_valid_event_category(category)
	return category in list("move", "click", "action", "chat", "combat", "transfer", "connect", "disconnect", "anomaly", "marker", "staff", "custom")

// ---------------------------------------------------------------------------
// Recording session (streaming staff/player OR rolling in-memory ring buffer)

/datum/recording_session
	var/id = null
	var/mode = RECORDING_MODE_STAFF
	var/started_by = "system"
	var/reason = ""
	var/target_ckey = null
	var/target_name = ""
	var/datum/weakref/target_ref = null
	var/turf/fixed_turf = null
	var/radius = RECORDING_DEFAULT_RADIUS
	var/interval_ds = RECORDING_DEFAULT_INTERVAL_DS
	var/started_world_time = 0
	var/started_realtime = 0
	var/next_sample_at = 0
	var/max_duration_ds = 0 // 0 = unbounded until stopped
	var/active = TRUE
	var/ticket_id = null
	// Anomaly tracking (last observed tile position of target mob)
	var/last_x = 0
	var/last_y = 0
	var/last_z = 0
	var/last_pos_time = 0
	var/anomaly_tiles_per_tick = RECORDING_DEFAULT_ANOMALY_TILES
	// Direct disk bundle for staff / player modes
	var/datum/recording_bundle/bundle = null
	// Rolling ring buffer state for mode == RECORDING_MODE_RING
	var/ring_seconds = RECORDING_RING_DEFAULT_SECONDS
	var/keyframe_interval_ds = RECORDING_RING_KEYFRAME_DS
	var/last_keyframe_at = 0
	var/list/ring_entries = null // ordered list of list("kind", "world_time", "realtime", "keyframe", "payload")
	// Incremental appearance / cell diff state (when CORE_HAS_DISCORD_ACTIVITY is defined)
	var/tmp/datum/dump = null
	var/tmp/list/cells = null
	var/tmp/list/things = null
	var/tmp/list/thing_refs = null
	var/tmp/head = null
	var/frames_sampled = 0
	var/events_recorded = 0

/datum/recording_session/proc/resolve_center()
	if (fixed_turf)
		return fixed_turf
	var/atom/A = target_ref ? target_ref.resolve() : null
	if (istype(A) && !QDELETED(A))
		return A
	return null

/datum/recording_session/proc/reset_visual_state()
#ifdef CORE_HAS_DISCORD_ACTIVITY
	dump = discord_activity().new_appearance_table()
#else
	dump = null
#endif
	cells = list()
	things = list()
	thing_refs = list()
	head = null

/datum/recording_session/proc/thing_id(atom/movable/A)
	var/key = "\ref[A]"
	. = things[key]
	if (!.)
		thing_refs += key
		. = thing_refs.len
		things[key] = .

/// Captures one incremental visual frame around center, returning null if nothing changed
/// (unless force_keyframe is TRUE). Returns a JSON-ready frame payload list.
/datum/recording_session/proc/capture_frame(force_keyframe = FALSE)
	var/atom/center = resolve_center()
	if (!center)
		return null
	var/turf/here = recording_turf_of(center)
	if (!here)
		return null
	check_position_anomaly(here)
#ifndef CORE_HAS_DISCORD_ACTIVITY
	return list(
		"center" = list(here.x, here.y, here.z),
		"radius" = radius,
		"name" = isturf(center) ? "[here.x], [here.y], [here.z]" : "[center]",
		"visual" = FALSE,
		"reset" = force_keyframe ? 1 : 0,
	)
#else
	var/datum/discord_appearance_table/table = dump
	if (force_keyframe || !table || table.needs_reset() || length(thing_refs) > RECORDING_MAX_THINGS)
		reset_visual_state()
		table = dump
	var/first = !table.sent_appearances
	var/mob/M = ismob(center) ? center : null
	var/see = (mode == RECORDING_MODE_PLAYER || mode == RECORDING_MODE_DEATHCAM) ? 0 : (M ? M.see_invisible : 0)
	var/x1 = max(1, here.x - radius)
	var/y1 = max(1, here.y - radius)
	var/x2 = min(world.maxx, here.x + radius)
	var/y2 = min(world.maxy, here.y + radius)
	var/list/view = list()
	var/list/areas = list()
	for (var/turf/T in block(locate(x1, y1, here.z), locate(x2, y2, here.z)))
		var/area/place = T.loc
		var/area_app = place ? areas[place] : null
		if (place && !area_app)
			area_app = table.app_index(place, place.appearance)
			areas[place] = area_app
		var/list/cell = list(T.x, T.y, area_app, table.app_index(T, T.appearance))
		for (var/atom/movable/A as anything in T)
			if (A.loc != T || !core_hooks().recording_should_include_movable(A, center, see, mode))
				continue
			var/app = table.app_index(A, A.appearance)
			var/tid = things["\ref[A]"] || thing_id(A)
			cell += list(app, A.step_x, A.step_y, tid, 0)
		view[T] = cell
	var/label = isturf(center) ? "[here.x], [here.y], [here.z]" : "[center]"
	var/list/out = list(
		"region" = list(x1, y1, x2, y2, here.z),
		"center" = list(here.x, here.y),
		"world_size" = list(world.maxx, world.maxy, world.maxz),
		"radius" = radius,
		"see_invisible" = see,
		"plane_masters" = list(),
		"name" = label,
		"me" = M ? thing_id(M) : 0,
	)
	var/now_head = json_encode(out)
	var/changed = first || force_keyframe || now_head != head
	head = now_head
	var/list/new_cells = list()
	var/list/old_cells = cells
	cells = view
	for (var/turf/T as anything in view)
		if (!(view[T] ~= old_cells[T]))
			new_cells += list(view[T])
	var/list/gone = list()
	for (var/turf/T as anything in old_cells)
		if (!view[T])
			gone += "[T.x],[T.y]"
	if (new_cells.len || gone.len)
		changed = TRUE
	if (!changed)
		return null
	out["cells"] = new_cells
	out["gone"] = gone
	out["delta"] = 1
	out["flat"] = 1
	out["icon_size"] = world.icon_size
	out["map_format"] = world.map_format
	out["reset"] = first ? 1 : 0
	out["appearances"] = table.unsent_appearances()
	out["icons"] = table.unsent_icons()
	table.mark_sent()
	return out
#endif

/// Detects sudden impossible same-z tile jumps on a tracked mob and logs an anomaly event.
/datum/recording_session/proc/check_position_anomaly(turf/here)
	if (fixed_turf || !here)
		return
	if (last_z == here.z && last_pos_time > 0)
		var/dt = max(1, world.time - last_pos_time)
		var/dist = max(abs(here.x - last_x), abs(here.y - last_y))
		var/limit = max(anomaly_tiles_per_tick, round(anomaly_tiles_per_tick * (dt / max(1, interval_ds))))
		if (dist > limit)
			push_event("anomaly", target_ckey ? target_ckey : target_name, list(
				"kind" = "movement_jump",
				"from" = list(last_x, last_y, last_z),
				"to" = list(here.x, here.y, here.z),
				"tiles" = dist,
				"dt_ds" = dt,
			))
	last_x = here.x
	last_y = here.y
	last_z = here.z
	last_pos_time = world.time

/// Samples one frame and appends it either to the rolling ring buffer or to disk bundle.
/datum/recording_session/proc/sample_now(force_keyframe = FALSE)
	if (!active)
		return FALSE
	if (max_duration_ds > 0 && (world.time - started_world_time) >= max_duration_ds)
		return FALSE
	var/want_kf = force_keyframe
	if (mode == RECORDING_MODE_RING && (!last_keyframe_at || (world.time - last_keyframe_at) >= keyframe_interval_ds))
		want_kf = TRUE
	var/list/frame = capture_frame(want_kf)
	next_sample_at = world.time + max(1, interval_ds)
	if (!frame)
		return FALSE
	frames_sampled++
	if (mode == RECORDING_MODE_RING)
		if (frame["reset"])
			last_keyframe_at = world.time
		_ring_push("frame", frame, frame["reset"] ? TRUE : FALSE)
		return TRUE
	if (bundle)
		bundle.append_record("frame", frame)
		return TRUE
	return FALSE

/// Appends an authoritative event record to this session.
/datum/recording_session/proc/push_event(category, actor, list/data = null)
	if (!active)
		return FALSE
	if (!recording_valid_event_category(category))
		category = "custom"
	var/list/payload = list(
		"category" = category,
		"actor" = recording_clean_text(actor, 64),
		"data" = islist(data) ? data : list(),
	)
	events_recorded++
	if (mode == RECORDING_MODE_RING)
		_ring_push("event", payload, FALSE)
		return TRUE
	if (bundle)
		bundle.append_record("event", payload)
		return TRUE
	return FALSE

/datum/recording_session/proc/_ring_push(kind, list/payload, is_keyframe)
	LAZYINITLIST(ring_entries)
	ring_entries += list(list(
		"kind" = kind,
		"world_time" = world.time,
		"realtime" = world.realtime,
		"keyframe" = is_keyframe ? TRUE : FALSE,
		"payload" = payload,
	))
	var/cutoff = world.time - (ring_seconds * 10)
	var/drop = 0
	var/total = length(ring_entries)
	while (drop < total - 1)
		var/list/head_entry = ring_entries[drop + 1]
		var/too_old = head_entry["world_time"] < cutoff
		var/too_many = (total - drop) > RECORDING_RING_MAX_ENTRIES
		if (!too_old && !too_many)
			break
		drop++
	if (drop > 0)
		ring_entries.Cut(1, drop + 1)

/datum/recording_session/proc/summary()
	var/turf/T = recording_turf_of(resolve_center())
	return list(
		"id" = id,
		"mode" = mode,
		"active" = active ? TRUE : FALSE,
		"target_ckey" = target_ckey,
		"target_name" = target_name,
		"started_by" = started_by,
		"reason" = reason,
		"radius" = radius,
		"interval_ds" = interval_ds,
		"started_world_time" = started_world_time,
		"frames_sampled" = frames_sampled,
		"events_recorded" = events_recorded,
		"ring_entries" = ring_entries ? length(ring_entries) : 0,
		"ticket_id" = ticket_id,
		"location" = T ? list(T.x, T.y, T.z) : null,
		"manifest_path" = bundle ? bundle.manifest_path : null,
	)

// ---------------------------------------------------------------------------
// Recorder coordinator singleton

/datum/gameplay_recorder
	var/tmp/list/sessions = null // id -> /datum/recording_session
	var/tmp/list/ring_by_ckey = null // ckey -> /datum/recording_session
	var/tmp/list/player_cooldowns = null // ckey -> world.time
	var/tmp/list/recent_manifests = null // id -> manifest list (bounded to 64)
	var/tmp/list/deathcam_owners = null // clip_id -> victim_ckey
	var/tmp/next_id = 0
	var/tmp/storage_dir_override = null

/datum/gameplay_recorder/proc/new_id(prefix = "rec")
	next_id++
	var/wid = recording_clean_id(core_hooks().world_id(), 16)
	return "[prefix]_[wid]_[world.time]_[next_id]"

/datum/gameplay_recorder/proc/storage_dir()
	return istext(storage_dir_override) && length(storage_dir_override) ? storage_dir_override : core_hooks().recording_storage_dir()

/datum/gameplay_recorder/proc/_wake_subsystem()
#ifdef CORE_HAS_SCHEDULER
	var/datum/subsystem/recording/S = scheduler().get(/datum/subsystem/recording)
	if (S)
		S.sync_next_fire()
#endif
	return

/datum/gameplay_recorder/proc/active_count(filter_mode = null)
	if (!sessions)
		return 0
	. = 0
	for (var/sid in sessions)
		var/datum/recording_session/S = sessions[sid]
		if (S && S.active && (!filter_mode || S.mode == filter_mode))
			.++

/// Starts an on-demand staff moderation recording on target (mob or turf).
/datum/gameplay_recorder/proc/start_staff(atom/target, actor = "staff", reason = "", radius = RECORDING_DEFAULT_RADIUS, interval_ds = RECORDING_DEFAULT_INTERVAL_DS, ticket_id = null)
	if (!istype(target) || isarea(target))
		return null
	if (active_count() >= RECORDING_MAX_SESSIONS)
		return null
	var/datum/recording_session/S = _create_session(RECORDING_MODE_STAFF, target, actor, reason, radius, interval_ds, 0, ticket_id)
	if (!S)
		return null
	S.sample_now(TRUE)
	_wake_subsystem()
	return S

/// Starts a rolling in-memory ring buffer for target mob/ckey (retroactive evidence clip source).
/datum/gameplay_recorder/proc/start_ring(mob/target, seconds = RECORDING_RING_DEFAULT_SECONDS, actor = "system", radius = RECORDING_DEFAULT_RADIUS, interval_ds = RECORDING_RING_DEFAULT_INTERVAL_DS)
	if (!ismob(target))
		return null
	var/key = ckey(target.ckey)
	if (length(key) && ring_by_ckey && ring_by_ckey[key])
		var/datum/recording_session/existing = ring_by_ckey[key]
		if (existing && existing.active)
			return existing
	if (active_count() >= RECORDING_MAX_SESSIONS)
		return null
	var/datum/recording_session/S = _create_session(RECORDING_MODE_RING, target, actor, "rolling_ring", radius, interval_ds, 0, null)
	if (!S)
		return null
	S.ring_seconds = clamp(round(seconds || RECORDING_RING_DEFAULT_SECONDS), 10, RECORDING_RING_MAX_SECONDS)
	if (length(key))
		LAZYSET(ring_by_ckey, key, S)
	S.sample_now(TRUE)
	_wake_subsystem()
	return S

/// Starts an opt-in player self-recording session (respects core_hooks().recording_player_allowed()).
/// Enforces see_invisible = 0, duration caps, and cooldowns.
/datum/gameplay_recorder/proc/start_player(mob/target, duration_ds = RECORDING_PLAYER_MAX_DURATION_DS, radius = RECORDING_DEFAULT_RADIUS)
	if (!ismob(target))
		return null
	var/key = ckey(target.ckey)
	if (!length(key) || !core_hooks().recording_player_allowed(key, target))
		return null
	if (active_count(RECORDING_MODE_PLAYER) >= RECORDING_MAX_PLAYER_SESSIONS)
		return null
	var/last = player_cooldowns ? player_cooldowns[key] : null
	if (isnum(last) && (world.time - last) < RECORDING_PLAYER_COOLDOWN_DS)
		return null
	var/cap_ds = clamp(round(duration_ds || RECORDING_PLAYER_MAX_DURATION_DS), 50, RECORDING_PLAYER_MAX_DURATION_DS)
	var/datum/recording_session/S = _create_session(RECORDING_MODE_PLAYER, target, key, "player_opt_in", radius, RECORDING_DEFAULT_INTERVAL_DS, cap_ds, null)
	if (!S)
		return null
	LAZYSET(player_cooldowns, key, world.time)
	S.sample_now(TRUE)
	_wake_subsystem()
	return S

/datum/gameplay_recorder/proc/_create_session(mode, atom/target, actor, reason, radius, interval_ds, max_duration_ds, ticket_id)
	var/datum/recording_session/S = new
	S.id = new_id(mode == RECORDING_MODE_RING ? "ring" : (mode == RECORDING_MODE_PLAYER ? "ply" : "rec"))
	S.mode = mode
	S.started_by = recording_clean_text(actor, 64)
	S.reason = recording_clean_text(reason, 256)
	S.radius = clamp(round(radius || RECORDING_DEFAULT_RADIUS), RECORDING_MIN_RADIUS, RECORDING_MAX_RADIUS)
	S.interval_ds = clamp(round(interval_ds || RECORDING_DEFAULT_INTERVAL_DS), 1, 50)
	S.started_world_time = world.time
	S.started_realtime = world.realtime
	S.next_sample_at = world.time
	S.max_duration_ds = max(0, round(max_duration_ds || 0))
	S.ticket_id = istext(ticket_id) && length(ticket_id) ? recording_clean_id(ticket_id, 80) : null
	if (isturf(target))
		S.fixed_turf = target
		S.target_name = "[target.x],[target.y],[target.z]"
	else
		S.target_ref = WEAKREF(target)
		S.target_name = recording_clean_text("[target]", 64)
		if (ismob(target))
			var/mob/M = target
			S.target_ckey = length(M.ckey) ? ckey(M.ckey) : null
	if (mode != RECORDING_MODE_RING)
		S.bundle = new /datum/recording_bundle(S.id, storage_dir(), list(
			"mode" = mode,
			"target_ckey" = S.target_ckey,
			"target_name" = S.target_name,
			"started_by" = S.started_by,
			"reason" = S.reason,
			"radius" = S.radius,
			"interval_ds" = S.interval_ds,
			"start_world_time" = world.time,
			"started_realtime" = world.realtime,
			"ticket_id" = S.ticket_id,
		))
		S.bundle.add_audit("start", S.started_by, S.reason)
	LAZYSET(sessions, S.id, S)
	return S

/// Stops a recording session and finalizes its evidence bundle (if disk-backed). Returns manifest or summary.
/datum/gameplay_recorder/proc/stop(session_id, actor = "system", reason = "stopped")
	if (!sessions || !sessions[session_id])
		return null
	var/datum/recording_session/S = sessions[session_id]
	S.active = FALSE
	sessions -= session_id
	if (S.mode == RECORDING_MODE_RING && S.target_ckey && ring_by_ckey?[S.target_ckey] == S)
		ring_by_ckey -= S.target_ckey
	var/list/manifest = null
	if (S.bundle)
		manifest = S.bundle.finalize(actor, reason)
		_remember_manifest(manifest)
		core_hooks().recording_on_evidence_saved(manifest)
	_wake_subsystem()
	return manifest ? manifest : S.summary()

/// Retroactively freezes and writes the last lookback_seconds from a ring buffer into a
/// tamper-evident evidence bundle on disk. Returns the finalized manifest list, or null.
/datum/gameplay_recorder/proc/clip_ring(target_or_id, lookback_seconds = 0, actor = "staff", reason = "ring_clip", ticket_id = null, clip_mode = RECORDING_MODE_RING, list/extra_meta = null)
	var/datum/recording_session/S = _find_ring(target_or_id)
	if (!S || !S.active)
		return null
	var/clip_id = new_id(clip_mode == RECORDING_MODE_DEATHCAM ? "dcam" : "clip")
	var/list/meta = list(
		"mode" = clip_mode,
		"source_ring_id" = S.id,
		"target_ckey" = S.target_ckey,
		"target_name" = S.target_name,
		"started_by" = recording_clean_text(actor, 64),
		"reason" = recording_clean_text(reason, 256),
		"radius" = S.radius,
		"interval_ds" = S.interval_ds,
		"start_world_time" = world.time,
		"started_realtime" = world.realtime,
		"ticket_id" = istext(ticket_id) && length(ticket_id) ? recording_clean_id(ticket_id, 80) : null,
	)
	if (islist(extra_meta))
		for (var/k in extra_meta)
			meta[k] = extra_meta[k]
	var/datum/recording_bundle/B = new(clip_id, storage_dir(), meta)
	B.add_audit("clip", actor, reason)

	var/list/entries = S.ring_entries
	var/total = length(entries)
	var/start_idx = 1
	if (total > 0)
		var/cutoff = (isnum(lookback_seconds) && lookback_seconds > 0) ? (world.time - round(lookback_seconds * 10)) : 0
		// Start from the latest keyframe at or before cutoff, or earliest keyframe in window.
		var/kf_before = 0
		var/kf_in = 0
		for (var/i in 1 to total)
			var/list/E = entries[i]
			if (E["keyframe"])
				if (E["world_time"] <= cutoff)
					kf_before = i
				else if (!kf_in)
					kf_in = i
		if (kf_before > 0)
			start_idx = kf_before
		else if (kf_in > 0)
			start_idx = kf_in
		else
			start_idx = 1
		var/list/first_entry = entries[start_idx]
		B.meta["start_world_time"] = first_entry["world_time"]
		B.meta["started_realtime"] = first_entry["realtime"]
		for (var/i in start_idx to total)
			var/list/E = entries[i]
			// Enforce see_invisible = 0 semantics if this is a player-viewed deathcam clip.
			B.append_record(E["kind"], E["payload"], E["world_time"], E["realtime"])
	else
		// Empty ring fallback: take one immediate keyframe snapshot.
		var/list/snap = S.capture_frame(TRUE)
		if (snap)
			B.append_record("frame", snap)

	var/list/manifest = B.finalize(actor, reason)
	_remember_manifest(manifest)
	core_hooks().recording_on_evidence_saved(manifest)
	return manifest

/// Triggers an Overwatch-style deathcam clip when victim dies (killer POV preferred, falls back
/// to victim ring). Gated by core_hooks().recording_deathcam_enabled(victim, killer) unless force=TRUE.
/datum/gameplay_recorder/proc/trigger_deathcam(mob/victim, mob/killer = null, seconds = 0, force = FALSE)
	if (!ismob(victim))
		return null
	if (!force && !core_hooks().recording_deathcam_enabled(victim, killer))
		return null
	var/v_ckey = length(victim.ckey) ? ckey(victim.ckey) : null
	var/k_ckey = (ismob(killer) && length(killer.ckey)) ? ckey(killer.ckey) : null
	var/lookback = isnum(seconds) && seconds > 0 ? seconds : core_hooks().recording_deathcam_seconds(victim, killer)
	lookback = clamp(round(lookback || RECORDING_DEATHCAM_DEFAULT_SECONDS), 3, RECORDING_DEATHCAM_MAX_SECONDS)
	var/datum/recording_session/src_ring = k_ckey ? _find_ring(k_ckey) : null
	if (!src_ring && v_ckey)
		src_ring = _find_ring(v_ckey)
	if (!src_ring)
		return null
	var/list/manifest = clip_ring(
		src_ring.id,
		lookback,
		v_ckey ? v_ckey : "deathcam",
		"deathcam",
		null,
		RECORDING_MODE_DEATHCAM,
		list(
			"victim_ckey" = v_ckey,
			"killer_ckey" = k_ckey,
			"pov" = (k_ckey && src_ring.target_ckey == k_ckey) ? "killer" : "victim",
			"lookback_seconds" = lookback,
		),
	)
	if (!manifest)
		return null
	if (v_ckey)
		LAZYSET(deathcam_owners, manifest["id"], v_ckey)
		core_hooks().recording_on_deathcam_ready(v_ckey, manifest)
	return manifest

/// Player Overwatch report from a deathcam clip: verifies clip ownership, attaches the
/// tamper-evident clip descriptor to a Discord moderation ticket, and logs the report.
/datum/gameplay_recorder/proc/report_deathcam(victim_ckey, clip_id, reason = "Suspected cheating", attach_ticket = TRUE)
	victim_ckey = ckey(victim_ckey)
	clip_id = recording_clean_id(clip_id, 64)
	if (!length(victim_ckey) || !length(clip_id))
		return FALSE
	if (!deathcam_owners || deathcam_owners[clip_id] != victim_ckey)
		return FALSE
	var/list/manifest = recent_manifests ? recent_manifests[clip_id] : null
	if (!islist(manifest))
		return FALSE
	var/clean_reason = recording_clean_text(reason, 256)
	var/list/audit = manifest["audit"]
	if (islist(audit))
		audit += list(list(
			"action" = "overwatch_report",
			"actor" = victim_ckey,
			"detail" = clean_reason,
			"world_time" = world.time,
			"realtime" = world.realtime,
		))
	if (istext(manifest["manifest_path"]) && length(manifest["manifest_path"]))
		if (fexists(manifest["manifest_path"]))
			fdel(manifest["manifest_path"])
		text2file(json_encode(manifest), manifest["manifest_path"])
	if (attach_ticket)
		var/list/att = evidence_uploader().format_attachment(
			"[clip_id]-manifest.json",
			"deathcam",
			null,
			manifest["manifest_path"],
			manifest["head_hash"],
			manifest["bytes_written"],
			"application/json",
		)
		if (att)
			evidence_uploader().attach_to_discord_ticket(
				victim_ckey,
				victim_ckey,
				list(att),
				"Deathcam report (clip [clip_id], suspect: [manifest["killer_ckey"] ? manifest["killer_ckey"] : "unknown"]): [clean_reason]",
				FALSE,
				TRUE,
			)
	core_hooks().log_core("Recording: overwatch deathcam report clip=[clip_id] by=[victim_ckey] suspect=[manifest["killer_ckey"]] reason=[clean_reason]")
	return TRUE

/// Clips and saves a deathcam for victim_ckey.
/// - Discord-linked players: queues delivery to a private thread in #mail pinging the member.
/// - Unlinked players: stays strictly in-game (web viewer URL / DreamSeeker browse UI only).
/datum/gameplay_recorder/proc/save_deathcam(victim_ckey, clip_id, video_url = null, deliver_discord = TRUE)
	victim_ckey = ckey(victim_ckey)
	clip_id = recording_clean_id(clip_id, 64)
	if (!length(victim_ckey) || !length(clip_id))
		return null
	if (!deathcam_owners || deathcam_owners[clip_id] != victim_ckey)
		return null
	var/list/manifest = recent_manifests ? recent_manifests[clip_id] : null
	if (!islist(manifest))
		return null
	manifest["saved"] = TRUE
	var/list/audit = manifest["audit"]
	if (islist(audit))
		audit += list(list(
			"action" = "deathcam_save",
			"actor" = victim_ckey,
			"detail" = "player saved deathcam clip",
			"world_time" = world.time,
			"realtime" = world.realtime,
		))
	if (istext(manifest["manifest_path"]) && length(manifest["manifest_path"]))
		if (fexists(manifest["manifest_path"]))
			fdel(manifest["manifest_path"])
		text2file(json_encode(manifest), manifest["manifest_path"])
	var/discord_id = null
#ifdef CORE_HAS_DISCORD_LINK
	var/linked = discord_link().linked_id(victim_ckey)
	if (is_discord_id(linked))
		discord_id = linked
#endif
	var/delivery = "ingame_only"
	var/queued = FALSE
	if (deliver_discord && discord_id)
		queued = evidence_uploader().deliver_to_discord_mail(victim_ckey, discord_id, clip_id, manifest, video_url) ? TRUE : FALSE
		if (queued)
			delivery = "discord_mail"
	var/list/res = list(
		"ok" = TRUE,
		"delivery" = delivery,
		"discord_linked" = discord_id ? TRUE : FALSE,
		"discord_id" = discord_id,
		"discord_queued" = queued,
		"clip_id" = clip_id,
		"manifest_path" = manifest["manifest_path"],
		"stream_path" = manifest["stream_path"],
		"viewer_url" = core_hooks().recording_viewer_url(clip_id),
		"head_hash" = manifest["head_hash"],
	)
	core_hooks().recording_on_deathcam_saved(victim_ckey, res)
	return res

/// Dispatches an optional Rigmesh live Dream Seeker capture job (rigmesh.byond.live_capture.v1)
/// and spools the job spec alongside the evidence directory for pickup by a Rigmesh worker.
/datum/gameplay_recorder/proc/request_rigmesh_capture(target_ckey, duration_s = 30, actor = "staff", reason = "", ticket_id = null, fps = 30, codec = "libx264")
	var/clean_ckey = ckey(target_ckey)
	if (!length(clean_ckey))
		return null
	var/job_id = new_id("rig")
	var/list/spec = list(
		"schema" = RECORDING_RIGMESH_SCHEMA,
		"job_id" = job_id,
		"world_id" = core_hooks().world_id(),
		"target_ckey" = clean_ckey,
		"duration_s" = clamp(round(duration_s || 30), 5, 600),
		"fps" = clamp(round(fps || 30), 10, 60),
		"codec" = (codec == "h264_nvenc") ? "h264_nvenc" : "libx264",
		"requested_by" = recording_clean_text(actor, 64),
		"reason" = recording_clean_text(reason, 256),
		"ticket_id" = istext(ticket_id) && length(ticket_id) ? recording_clean_id(ticket_id, 80) : null,
		"requested_world_time" = world.time,
		"requested_realtime" = world.realtime,
	)
	var/dispatched = core_hooks().recording_dispatch_rigmesh(spec) ? TRUE : FALSE
	spec["dispatched"] = dispatched
	var/spool_path = "[storage_dir()][job_id]/rigmesh_job.json"
	text2file(json_encode(spec), spool_path)
	spec["spool_path"] = spool_path
	return spec

/// Records an authoritative gameplay/moderation event onto all active sessions watching actor or where.
/datum/gameplay_recorder/proc/record_event(category, actor, list/data = null, atom/where = null)
	if (!sessions || !length(sessions))
		return 0
	var/actor_key = ismob(actor) ? ckey(actor:ckey) : (istext(actor) ? ckey(actor) : null)
	var/actor_label = ismob(actor) ? (length(actor_key) ? actor_key : "[actor]") : "[actor]"
	var/turf/ev_turf = where ? recording_turf_of(where) : (ismob(actor) ? recording_turf_of(actor) : null)
	. = 0
	for (var/sid in sessions)
		var/datum/recording_session/S = sessions[sid]
		if (!S || !S.active)
			continue
		var/matched = FALSE
		if (length(actor_key) && S.target_ckey == actor_key)
			matched = TRUE
		else if (ev_turf)
			var/turf/ct = recording_turf_of(S.resolve_center())
			if (ct && ct.z == ev_turf.z && abs(ct.x - ev_turf.x) <= S.radius && abs(ct.y - ev_turf.y) <= S.radius)
				matched = TRUE
		if (matched && S.push_event(category, actor_label, data))
			.++

/// Steps all due active recording sessions once (called by SSrecording or manually in tests).
/datum/gameplay_recorder/proc/step_sessions()
	if (!sessions || !length(sessions))
		return 0
	. = 0
	var/list/expired = null
	for (var/sid in sessions.Copy())
		var/datum/recording_session/S = sessions[sid]
		if (!S || !S.active)
			sessions -= sid
			continue
		if (S.max_duration_ds > 0 && (world.time - S.started_world_time) >= S.max_duration_ds)
			LAZYADD(expired, sid)
			continue
		if (world.time >= S.next_sample_at)
			if (S.sample_now(FALSE))
				.++
	if (expired)
		for (var/sid in expired)
			stop(sid, "system", "duration_limit")

/datum/gameplay_recorder/proc/_find_ring(target_or_id)
	if (ismob(target_or_id))
		var/mob/M = target_or_id
		target_or_id = ckey(M.ckey)
	if (!istext(target_or_id) || !length(target_or_id))
		return null
	if (sessions && sessions[target_or_id])
		var/datum/recording_session/S = sessions[target_or_id]
		if (S && S.mode == RECORDING_MODE_RING)
			return S
	var/key = ckey(target_or_id)
	if (length(key) && ring_by_ckey && ring_by_ckey[key])
		return ring_by_ckey[key]
	return null

/datum/gameplay_recorder/proc/_remember_manifest(list/manifest)
	if (!islist(manifest) || !istext(manifest["id"]))
		return
	LAZYSET(recent_manifests, manifest["id"], manifest)
	while (length(recent_manifests) > 64)
		var/oldest = recent_manifests[1]
		recent_manifests -= oldest
		if (deathcam_owners)
			deathcam_owners -= oldest

/datum/gameplay_recorder/proc/list_sessions()
	. = list()
	if (!sessions)
		return
	for (var/sid in sessions)
		var/datum/recording_session/S = sessions[sid]
		if (S)
			. += list(S.summary())

/datum/gameplay_recorder/proc/get_manifest(recording_id)
	return recent_manifests ? recent_manifests[recording_id] : null

// ---------------------------------------------------------------------------
// Demand-driven scheduler subsystem (zero idle overhead when no sessions are active)

#ifdef CORE_HAS_SCHEDULER
/datum/subsystem/recording
	name = "Gameplay Recording"
	wait = 2
	priority = 20
	flags = SS_NO_INIT

/datum/subsystem/recording/New()
	..()
	next_fire = TIMER_IDLE_NEXT_FIRE

/datum/subsystem/recording/on_scheduler_ready()
	sync_next_fire()

/datum/subsystem/recording/schedule_next_fire()
	sync_next_fire()

/datum/subsystem/recording/proc/sync_next_fire()
	if (!gameplay_recorder_instance || !gameplay_recorder_instance.active_count())
		next_fire = TIMER_IDLE_NEXT_FIRE
		return
	var/earliest = TIMER_IDLE_NEXT_FIRE
	for (var/sid in gameplay_recorder_instance.sessions)
		var/datum/recording_session/S = gameplay_recorder_instance.sessions[sid]
		if (S && S.active && S.next_sample_at < earliest)
			earliest = S.next_sample_at
	next_fire = earliest < TIMER_IDLE_NEXT_FIRE ? max(world.time + world.tick_lag, earliest) : TIMER_IDLE_NEXT_FIRE

/datum/subsystem/recording/fire()
	if (gameplay_recorder_instance)
		gameplay_recorder_instance.step_sessions()
	sync_next_fire()
#endif

// ---------------------------------------------------------------------------
// Authenticated agent_api actions (opt-in via CORE_OPTIN_RECORDING_ACTIONS or core.dme)

#ifdef CORE_HAS_AGENT_API
/datum/agent_action/recording_start
	name = "recording_start"
	scope = "observe"
	reads_only = FALSE

/datum/agent_action/recording_start/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/mode = istext(req["mode"]) ? lowertext(req["mode"]) : RECORDING_MODE_STAFF
	var/datum/target = api.resolve(req["target"])
	if (!istype(target, /atom) || isarea(target))
		agent_fail("bad_target", "recording requires a mob, object, or turf target")
	var/radius = text2num("[req["radius"]]") || RECORDING_DEFAULT_RADIUS
	var/interval = text2num("[req["interval_ds"]]") || (mode == RECORDING_MODE_RING ? RECORDING_RING_DEFAULT_INTERVAL_DS : RECORDING_DEFAULT_INTERVAL_DS)
	var/actor = api.current_actor ? api.current_actor : A.name
	var/reason = istext(req["reason"]) ? req["reason"] : ""
	var/ticket_id = istext(req["ticket_id"]) ? req["ticket_id"] : null
	var/datum/recording_session/S
	if (mode == RECORDING_MODE_RING)
		if (!ismob(target))
			agent_fail("bad_target", "ring buffer requires a mob target")
		var/seconds = text2num("[req["seconds"]]") || RECORDING_RING_DEFAULT_SECONDS
		S = gameplay_recorder().start_ring(target, seconds, actor, radius, interval)
	else
		S = gameplay_recorder().start_staff(target, actor, reason, radius, interval, ticket_id)
	if (!S)
		agent_fail("busy", "could not start recording session")
	return S.summary()

/datum/agent_action/recording_stop
	name = "recording_stop"
	scope = "observe"
	reads_only = FALSE

/datum/agent_action/recording_stop/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/sid = istext(req["id"]) ? req["id"] : null
	if (!sid)
		agent_fail("bad_request", "id is required")
	var/actor = api.current_actor ? api.current_actor : A.name
	var/reason = istext(req["reason"]) ? req["reason"] : "stopped"
	var/list/res = gameplay_recorder().stop(sid, actor, reason)
	if (!res)
		agent_fail("not_found", "no active recording with that id")
	return res

/datum/agent_action/recording_clip
	name = "recording_clip"
	scope = "observe"
	reads_only = FALSE

/datum/agent_action/recording_clip/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/target = istext(req["target"]) ? req["target"] : (istext(req["id"]) ? req["id"] : null)
	if (!target)
		agent_fail("bad_request", "target ckey or ring id is required")
	var/seconds = text2num("[req["seconds"]]") || 0
	var/actor = api.current_actor ? api.current_actor : A.name
	var/reason = istext(req["reason"]) ? req["reason"] : "ring_clip"
	var/ticket_id = istext(req["ticket_id"]) ? req["ticket_id"] : null
	var/list/manifest = gameplay_recorder().clip_ring(target, seconds, actor, reason, ticket_id)
	if (!manifest)
		agent_fail("not_found", "no active ring buffer for target")
	return manifest

/datum/agent_action/recording_list
	name = "recording_list"
	scope = "observe"
	reads_only = TRUE

/datum/agent_action/recording_list/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	return list("sessions" = gameplay_recorder().list_sessions())

/datum/agent_action/recording_attach
	name = "recording_attach"
	scope = "observe"
	reads_only = FALSE

/datum/agent_action/recording_attach/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/rec_id = istext(req["id"]) ? req["id"] : null
	var/target_ckey = istext(req["ckey"]) ? req["ckey"] : null
	if (!rec_id || !target_ckey)
		agent_fail("bad_request", "id and ckey are required")
	var/list/manifest = gameplay_recorder().get_manifest(rec_id)
	if (!islist(manifest))
		agent_fail("not_found", "recording manifest not found")
	var/actor = api.current_actor ? api.current_actor : A.name
	var/url = istext(req["url"]) ? req["url"] : null
	var/list/att = evidence_uploader().format_attachment(
		"[rec_id]-manifest.json",
		"recording",
		url,
		manifest["manifest_path"],
		manifest["head_hash"],
		manifest["bytes_written"],
		"application/json",
	)
	if (!att)
		agent_fail("bad_request", "could not build attachment descriptor")
	var/msg = istext(req["message"]) ? req["message"] : "Attached gameplay recording [rec_id]"
	var/ok = evidence_uploader().attach_to_discord_ticket(target_ckey, actor, list(att), msg, TRUE, req["open"] ? TRUE : FALSE)
	return list("attached" = ok ? TRUE : FALSE, "attachment" = att)

/datum/agent_action/recording_rigmesh
	name = "recording_rigmesh"
	scope = "observe"
	reads_only = FALSE

/datum/agent_action/recording_rigmesh/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/target_ckey = istext(req["ckey"]) ? req["ckey"] : null
	if (!target_ckey)
		agent_fail("bad_request", "ckey is required")
	var/duration_s = text2num("[req["duration_s"]]") || 30
	var/fps = text2num("[req["fps"]]") || 30
	var/codec = istext(req["codec"]) ? req["codec"] : "libx264"
	var/actor = api.current_actor ? api.current_actor : A.name
	var/reason = istext(req["reason"]) ? req["reason"] : "live_capture"
	var/ticket_id = istext(req["ticket_id"]) ? req["ticket_id"] : null
	var/list/spec = gameplay_recorder().request_rigmesh_capture(target_ckey, duration_s, actor, reason, ticket_id, fps, codec)
	if (!spec)
		agent_fail("bad_request", "invalid target ckey")
	return spec
#endif

#ifdef _REC_MGR_UNDEF_PROC_REF
#undef PROC_REF
#undef _REC_MGR_UNDEF_PROC_REF
#endif
#ifdef _REC_MGR_UNDEF_LAZYINITLIST
#undef LAZYINITLIST
#undef _REC_MGR_UNDEF_LAZYINITLIST
#endif
