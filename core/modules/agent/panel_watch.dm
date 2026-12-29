// Shared incremental live operator map view engine (core/modules/agent/).
//
// Reuses /datum/discord_appearance_table to stream incremental appearance/tile deltas
// around any mob, object, or turf (observe scope, no HUD) in character-safe chunks.
// Games may either opt into the built-in /datum/agent_action/panel_watch by defining
// CORE_OPTIN_PANEL_WATCH_ACTION or delegate from their own /datum/agent_action subtype
// to panel_watch_manager().handle(api, A, req).

#ifdef CORE_HAS_AGENT_API
#ifdef CORE_HAS_DISCORD_ACTIVITY

#define CORE_HAS_PANEL_WATCH 1

#define PANEL_WATCH_PART 24000
#define PANEL_WATCH_MAX_BYTES 4000000
#define PANEL_WATCH_IDLE 300
#define PANEL_WATCH_MAX_SESSIONS 8
#define PANEL_WATCH_MAX_THINGS 20000

var/global/panel_watch_manager_type = /datum/panel_watch_manager
var/global/datum/panel_watch_manager/panel_watch_manager_instance = null

/// Returns this world's panel watch session manager, made on first use.
/proc/panel_watch_manager()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/panel_watch_manager // checked by DreamChecker; nothing at compile time
#endif
	if (!panel_watch_manager_instance)
		panel_watch_manager_instance = new panel_watch_manager_type
	return panel_watch_manager_instance

/// Walks enclosing locs to return the turf containing A, or null if A is not on a map.
/proc/panel_watch_turf(atom/A)
	for (var/atom/at = A; at; at = at.loc)
		if (isturf(at))
			return at
	return null

/// Resolves the atom a live operator view should center on: a turf itself, the enclosing mob
/// for held movables, or the movable's turf.
/proc/panel_watch_center(datum/target)
	if (isturf(target))
		return target
	if (!istype(target, /atom) || isarea(target))
		agent_fail("bad_target", "a live view needs a mob, an object or a tile")
	var/atom/movable/M = target
	for (var/atom/at = M; at && !isturf(at); at = at.loc)
		if (ismob(at))
			return at
	var/turf/T = panel_watch_turf(M)
	if (!T)
		agent_fail("invalid_state", "that is not on the map")
	return T

// ---------------------------------------------------------------------------
// Per-session incremental delta state

/datum/panel_watch_session
	var/id = 0
	var/agent_name = null
	var/last_read = 0
	var/frame = 0
	var/text = null
	var/head = null
	var/list/cells = null
	var/list/things = null
	var/list/thing_refs = null
	var/datum/discord_appearance_table/dump = null
	var/last_audited = null

/// Resets appearance, icon, thing ID, and cell diff tables so the next frame sends a full snapshot.
/datum/panel_watch_session/proc/start_over()
	dump = discord_activity().new_appearance_table()
	things = list()
	thing_refs = list()
	head = null
	cells = list()

/// Returns the stable numeric id of movable A within this watch, assigning one if new.
/datum/panel_watch_session/proc/thing_id(atom/movable/A)
	var/key = "\ref[A]"
	. = things[key]
	if (!.)
		thing_refs += key
		. = thing_refs.len
		things[key] = .

/// Overridable filter controlling whether movable A appears in the live view.
/datum/panel_watch_session/proc/should_include_movable(atom/movable/A, atom/center, see_invis)
	return isturf(A.loc) && A.invisibility <= see_invis

/// Overridable appearance selector for movable A.
/datum/panel_watch_session/proc/movable_appearance(atom/movable/A)
	return A.appearance

/// Reads the tiles around center within radius into turf -> flat row list:
/// list(x, y, area_app, turf_app, (app, step_x, step_y, tid, 0)...).
/datum/panel_watch_session/proc/look(atom/center, radius)
	. = list()
	var/turf/here = panel_watch_turf(center)
	if (!here)
		agent_fail("invalid_state", "that is not on the map")
	var/mob/M = ismob(center) ? center : null
	var/see = M ? M.see_invisible : 0
	var/x1 = max(1, here.x - radius)
	var/y1 = max(1, here.y - radius)
	var/x2 = min(world.maxx, here.x + radius)
	var/y2 = min(world.maxy, here.y + radius)
	var/list/areas = list()
	for (var/turf/T in block(locate(x1, y1, here.z), locate(x2, y2, here.z)))
		var/area/place = T.loc
		var/area_app = place ? areas[place] : null
		if (place && !area_app)
			area_app = dump.app_index(place, place.appearance)
			areas[place] = area_app
		var/list/cell = list(T.x, T.y, area_app, dump.app_index(T, T.appearance))
		for (var/atom/movable/A as anything in T) // any storey: games filter via should_include_movable()
			if (A.loc != T || !should_include_movable(A, center, see))
				continue
			var/app = dump.app_index(A, movable_appearance(A))
			var/tid = things["\ref[A]"] || thing_id(A)
			cell += list(app, A.step_x, A.step_y, tid, 0)
		.[T] = cell

/// Builds the incremental JSON frame around center within radius, or returns null when nothing changed.
/datum/panel_watch_session/proc/next_frame(atom/center, radius)
	if (!dump || dump.needs_reset() || length(thing_refs) > PANEL_WATCH_MAX_THINGS)
		start_over()
	var/first = !dump.sent_appearances
	var/list/view = look(center, radius)
	var/turf/here = panel_watch_turf(center)
	var/mob/M = ismob(center) ? center : null
	var/see = M ? M.see_invisible : 0
	var/label = isturf(center) ? "[here.x], [here.y], [here.z]" : "[center]"
	var/list/out = list(
		"region" = list(max(1, here.x - radius), max(1, here.y - radius), min(world.maxx, here.x + radius), min(world.maxy, here.y + radius), here.z),
		"center" = list(here.x, here.y),
		"world_size" = list(world.maxx, world.maxy, world.maxz),
		"radius" = radius,
		"see_invisible" = see,
		"plane_masters" = list(),
		"name" = label,
		"me" = M ? thing_id(M) : 0,
	)
	var/now_head = json_encode(out)
	var/changed = first || now_head != head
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
	out["appearances"] = dump.unsent_appearances()
	out["icons"] = dump.unsent_icons()
	dump.mark_sent()
	return json_encode(out)

/// Returns one character-safe chunk of the current frame text and releases text after the last part.
/datum/panel_watch_session/proc/read_part(part)
	var/parts = max(1, -round(-length_char(text) / PANEL_WATCH_PART))
	if (part < 1 || part > parts)
		agent_fail("bad_request", "part must be from 1 to [parts]")
	var/start = (part - 1) * PANEL_WATCH_PART + 1
	. = list(
		"watch" = id,
		"frame" = frame,
		"part" = part,
		"parts" = parts,
		"text" = copytext_char(text, start, start + PANEL_WATCH_PART),
	)
	if (part == parts)
		text = null

// ---------------------------------------------------------------------------
// Session manager

/datum/panel_watch_manager
	var/tmp/list/watches = null
	var/tmp/next_watch_id = 0
	var/session_type = /datum/panel_watch_session

/// Drops sessions that have not been read within PANEL_WATCH_IDLE deciseconds.
/datum/panel_watch_manager/proc/reap_idle()
	if (!watches)
		return
	for (var/key in watches.Copy())
		var/datum/panel_watch_session/old = watches[key]
		if (!old || (world.time - old.last_read > PANEL_WATCH_IDLE))
			watches -= key

/// Handles one incremental panel_watch request (part 1 snapshots/diffs, part > 1 reads buffered chunks).
/datum/panel_watch_manager/proc/handle(datum/agent_api/api, datum/agent_identity/A, list/req)
	LAZYINITLIST(watches)
	reap_idle()
	var/req_watch = isnull(req["watch"]) ? 0 : round(text2num("[req["watch"]]") || 0)
	var/datum/panel_watch_session/W = req_watch > 0 ? watches["[req_watch]"] : null
	if (req_watch > 0 && (!W || W.agent_name != A.name))
		agent_fail("watch_gone", "That watch has ended.")
	var/part = round(text2num("[req["part"]]") || 1)
	if (part > 1)
		if (!W || !W.text || text2num("[req["frame"]]") != W.frame)
			agent_fail("watch_gone", "That frame was replaced.")
	else
		var/datum/target = api.resolve(req["target"])
		if (target == "global")
			agent_fail("bad_target", "a live view needs a mob, an object or a tile")
		var/radius = clamp(round(text2num("[req["radius"]]") || 7), 1, 7)
		var/atom/center = panel_watch_center(target)
		if (!W)
			if (watches.len >= PANEL_WATCH_MAX_SESSIONS)
				agent_fail("busy", "Too many live watches are open.")
			W = new session_type
			W.id = ++next_watch_id
			W.agent_name = A.name
			W.start_over()
			watches["[W.id]"] = W
			api.audit_read(A, "panel_watch", "started [center] ([agent_ref(center)]) radius [radius]")
			W.last_audited = isturf(center) ? "turf" : agent_ref(center)
		else if (!isturf(center) && W.last_audited != agent_ref(center))
			api.audit_read(A, "panel_watch", "jumped to [center] ([agent_ref(center)]) radius [radius]")
			W.last_audited = agent_ref(center)
		W.last_read = world.time
		W.frame++
		W.text = W.next_frame(center, radius)
		if (!W.text)
			return list("watch" = W.id, "same" = TRUE)
		if (length(W.text) > PANEL_WATCH_MAX_BYTES)
			watches -= "[W.id]"
			agent_fail("too_large", "That view is too large to send.")
	W.last_read = world.time
	return W.read_part(part)

#ifdef CORE_OPTIN_PANEL_WATCH_ACTION
/datum/agent_action/panel_watch
	name = "panel_watch"
	scope = "observe"
	reads_only = TRUE

/datum/agent_action/panel_watch/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	return panel_watch_manager().handle(api, A, req)
#endif

#undef PANEL_WATCH_PART
#undef PANEL_WATCH_MAX_BYTES
#undef PANEL_WATCH_IDLE
#undef PANEL_WATCH_MAX_SESSIONS
#undef PANEL_WATCH_MAX_THINGS

#endif
#endif
