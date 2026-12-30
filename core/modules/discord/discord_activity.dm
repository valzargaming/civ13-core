// Discord Activity: shared 15x15 live watch, play, sound, and appearance table engine.
//
// Provides:
// - /datum/discord_appearance_table: icon and appearance deduplication with /image + plane
//   preservation, depth-3 overlay/underlay recursion, base64 DMI export, and cap resets.
//   Reusable standalone for single-frame dumps as well as stateful delta frames.
// - /datum/discord_watch: per-watcher delta cell tracking, lively-tile pruning, 24 KB UTF-8 safe
//   frame chunking, thing ID registry with recent-frame grace window, ring-buffered chat lines,
//   sound/loop event serials, modal prompt ask/answer queue, virtual window registry (classic
//   HTML, modern/TGUI payloads, and asset pictures), and held-walk stepper.
// - Movements: show_flick(state, thing) plays an icon state once, in the game and on the page, and
//   whatever has particles gives them off on the page too.
// - /datum/discord_activity: singleton coordinator (/proc/discord_activity()) exposing direct
//   handle_watch(A, req) and handle_play(A, req) entrypoints plus virtual hooks for games.
// - /datum/agent_action/discord_watch and /datum/agent_action/discord_play, registered only when
//   both CORE_HAS_AGENT_API and CORE_DISCORD_ACTIVITY_ACTIONS are defined.

#define CORE_HAS_DISCORD_ACTIVITY 1
#define CORE_HAS_DISCORD_WINDOW_CALLS 1
#define CORE_HAS_DISCORD_RADIO_MUSIC 1
#define CORE_HAS_DISCORD_MOVEMENTS 1

#define DISCORD_ACTIVITY_RADIUS 7
#define DISCORD_ACTIVITY_WIDE 10
#define DISCORD_ACTIVITY_PANEL 5 // ds between two looks at the open side tab
#define DISCORD_ACTIVITY_PLACE 30 // ds between two looks at the place of a character who stands still
#define DISCORD_ACTIVITY_GROUND 8000 // tiles of the page's map that are remembered as told
#define DISCORD_ACTIVITY_GROUND_AGAIN 100 // ds between two looks at ground that the page has already
#define DISCORD_ACTIVITY_PART 24000
#define DISCORD_ACTIVITY_MAX_BYTES 4000000
#define DISCORD_ACTIVITY_MAX_PARTS 200
#define DISCORD_ACTIVITY_MAX_ICONS 400
#define DISCORD_ACTIVITY_MAX_APPEARANCES 6000
#define DISCORD_ACTIVITY_MAX_THINGS 20000
#define DISCORD_ACTIVITY_MAX_ICON_BYTES 120000
#define DISCORD_ACTIVITY_OVERLAY_DEPTH 3
#define DISCORD_ACTIVITY_RECENT 6
#define DISCORD_ACTIVITY_MENU_GRACE 1200
#define DISCORD_ACTIVITY_RATE 400
#define DISCORD_ACTIVITY_RATE_BUSY 200
#define DISCORD_ACTIVITY_IDLE 300
#define DISCORD_ACTIVITY_SWEEP 50
#define DISCORD_ACTIVITY_WHOLE 1.2
#define DISCORD_ACTIVITY_HOLD 12
/// The most steps of one typed walk.
#define DISCORD_ACTIVITY_STRIDE 30
/// How long a typed walk pushes at what is in its way, such as a door that opens.
#define DISCORD_ACTIVITY_STUCK 15
#define DISCORD_ACTIVITY_LINES 120
#define DISCORD_ACTIVITY_LINE_LEN 6000
#define DISCORD_ACTIVITY_SOUNDS 24
#define DISCORD_ACTIVITY_SOUND_AGE 15
#define DISCORD_ACTIVITY_FLICKS 40
#define DISCORD_ACTIVITY_FLICK_AGE 10
#define DISCORD_ACTIVITY_SAMPLES 24
#define DISCORD_ACTIVITY_MENU 40
#define DISCORD_ACTIVITY_ANSWER 1200
#define DISCORD_ACTIVITY_WINDOWS 6
#define DISCORD_ACTIVITY_HTML 1000000
#define DISCORD_ACTIVITY_INPUTS 12

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _DISCORD_ACTIVITY_UNDEF_PROC_REF 1
#endif

#define DISCORD_ACTIVITY_REF(thing) ("\ref[thing]")

#ifndef QDELETED
#define QDELETED(X) (!X)
#define _DISCORD_ACTIVITY_UNDEF_QDELETED 1
#endif

#ifndef LAZYINITLIST
#define LAZYINITLIST(L) if (!L) { L = list(); }
#define _DISCORD_ACTIVITY_UNDEF_LAZYINITLIST 1
#endif

var/global/discord_activity_type = /datum/discord_activity
var/global/datum/discord_activity/discord_activity_instance = null

/// Returns the Discord Activity service, made on first use.
/proc/discord_activity()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/discord_activity // checked by DreamChecker; nothing at compile time
#endif
	if (!discord_activity_instance)
		discord_activity_instance = new discord_activity_type
	return discord_activity_instance

/// Plays an icon state of thing once, as flick() does, and shows it to those who watch in a browser too.
/proc/show_flick(state, atom/movable/thing)
	flick(state, thing)
	discord_activity_instance?.note_flick(thing, state)

/// Exports a runtime or non-standard icon as base64 DMI bytes via savefile text export.
/proc/discord_icon_base64(icon/I, max_bytes = DISCORD_ACTIVITY_MAX_ICON_BYTES)
	if (!I)
		return null
	var/savefile/S = new
	S["i"] << I
	var/text = S.ExportText("i")
	var/open = findtext(text, "{\"")
	var/close = findlasttext(text, "\"}")
	if (!open || close <= open)
		return null
	var/b64 = replacetext(replacetext(copytext(text, open + 2, close), "\n", ""), ascii2text(13), "")
	if (max_bytes > 0 && length(b64) > max_bytes)
		return null
	return b64

/// Formats a client click/drag parameter string from an input row.
/proc/discord_activity_click_params(list/row)
	var/button = row["button"]
	if (!(button in list("left", "right", "middle")))
		button = "left"
	var/list/params = list(
		"icon-x=[clamp(round(text2num("[row["ix"]]") || 16), 1, 960)]",
		"icon-y=[clamp(round(text2num("[row["iy"]]") || 16), 1, 960)]",
		"[button]=1",
		"button=[button]",
	)
	for (var/key in list("shift", "ctrl", "alt"))
		if (row[key])
			params += "[key]=1"
	var/sx_raw = text2num("[row["sx"]]")
	var/sy_raw = text2num("[row["sy"]]")
	if (isnum(sx_raw) && isnum(sy_raw))
		var/sx = clamp(round(sx_raw), 0, (DISCORD_ACTIVITY_WIDE * 2 + 1) * 32 - 1)
		var/sy = clamp(round(sy_raw), 0, 479)
		params += "screen-loc=[round(sx / 32) + 1]:[sx % 32 + 1],[round(sy / 32) + 1]:[sy % 32 + 1]"
	return jointext(params, ";")

/// TRUE when an input is a left click with no key held.
/// "stay" on it says that the player has turned walking by a click off on the page.
/proc/discord_activity_plain_click(list/row)
	return !(row["button"] in list("right", "middle")) && !row["shift"] && !row["ctrl"] && !row["alt"] && !row["stay"]

/// Returns the terminal identifier segment of a verb procpath.
/proc/discord_activity_verb_id(P)
	if (!P)
		return null
	var/path = "[P]"
	return copytext(path, findlasttext(path, "/") + 1)

// ---------------------------------------------------------------------------
// Appearance & icon deduplication table

/datum/discord_appearance_table
	var/list/icon_rows = null
	var/list/icon_map = null
	var/list/app_rows = null
	var/list/app_by_appearance = null
	var/list/slide_free_apps = null
	var/list/app_by_key = null
	var/list/particle_rows = null
	/// What a particle set was like when last seen -> its number; and what it says -> its number.
	var/list/particles_by_set = null
	var/list/particles_by_key = null
	var/list/blocked_planes = null
	var/runtime_icons = 0
	var/skipped_icons = 0
	var/max_runtime_icons = DISCORD_ACTIVITY_MAX_ICONS
	var/max_icon_bytes = DISCORD_ACTIVITY_MAX_ICON_BYTES
	var/max_appearances = DISCORD_ACTIVITY_MAX_APPEARANCES
	var/overlay_depth = DISCORD_ACTIVITY_OVERLAY_DEPTH
	/// Optional prefix string (e.g. "icons/") or list of prefixes required for file-path icons to be emitted as source paths.
	var/standard_icon_prefix = null
	var/sent_icons = 0
	var/sent_appearances = 0
	var/sent_particles = 0

/datum/discord_appearance_table/New()
	..()
	reset()

/// Clears all recorded icons, appearances, and delta cursors.
/datum/discord_appearance_table/proc/reset()
	icon_rows = list()
	icon_map = alist()
	app_rows = list()
	app_by_appearance = alist()
	slide_free_apps = alist()
	app_by_key = alist()
	particle_rows = list()
	particles_by_set = alist()
	particles_by_key = alist()
	runtime_icons = 0
	skipped_icons = 0
	sent_icons = 0
	sent_appearances = 0
	sent_particles = 0

/// TRUE when runtime icon or appearance counts exceed configured caps and require a reset.
/datum/discord_appearance_table/proc/needs_reset()
	return (app_rows && app_rows.len > max_appearances) || (runtime_icons >= max_runtime_icons)

/// Encodes runtime icon I as base64 DMI bytes, or null if oversized/unexportable.
/datum/discord_appearance_table/proc/icon_bytes(icon/I)
	return discord_icon_base64(I, max_icon_bytes)

/// Copies list values and normalizes non-scalar values for JSON serialization.
/datum/discord_appearance_table/proc/clean_value(value)
	if (islist(value))
		var/list/L = value
		return L.Copy()
	if (isnull(value) || isnum(value) || istext(value))
		return value
	return "[value]"

/// Returns the 1-based icon table index for icon_ref, adding it when new, or null if empty.
/datum/discord_appearance_table/proc/icon_index(icon_ref)
	if (!icon_ref)
		return null
	var/named = isfile(icon_ref) && length("[icon_ref]")
	var/key = named ? "file:[icon_ref]" : "ref:[DISCORD_ACTIVITY_REF(icon_ref)]"
	if (key in icon_map)
		return icon_map[key]
	var/path_text = named ? replacetext("[icon_ref]", "\\", "/") : ""
	var/is_standard = FALSE
	if (named)
		if (!standard_icon_prefix)
			is_standard = TRUE
		else if (islist(standard_icon_prefix))
			for (var/prefix in standard_icon_prefix)
				if (istext(prefix) && length(prefix) && findtext(path_text, prefix) == 1)
					is_standard = TRUE
					break
		else if (findtext(path_text, standard_icon_prefix) == 1)
			is_standard = TRUE
	var/list/row
	if (is_standard)
		row = list("source" = path_text)
	else
		var/b64 = (runtime_icons < max_runtime_icons) ? icon_bytes(icon_ref) : null
		if (b64)
			runtime_icons++
			row = list("source" = null, "base64" = b64)
		else
			skipped_icons++
			row = list("source" = null)
	icon_rows += list(row)
	var/icon_id = icon_rows.len
	icon_map[key] = icon_id
	return icon_id

/// Returns the 1-based appearance table index for source (atom or appearance), or 0 when blocked/null.
/// Uses /image instead of /mutable_appearance so plane is preserved across codebases.
/datum/discord_appearance_table/proc/app_index(source, key = null, no_step_slide = FALSE, parent_icon = null, depth = 0)
	if (!source)
		return 0
	if (!isnull(key) && depth == 0)
		var/list/cache = no_step_slide ? slide_free_apps : app_by_appearance
		var/cached = cache[key]
		if (cached)
			return cached
	var/image/MA = new(source)
	var/atom/SA = istype(source, /atom) ? source : null
	var/eff_plane = SA ? SA.plane : MA.plane
	if (blocked_planes && (eff_plane in blocked_planes))
		return 0
	var/eff_icon = MA.icon || parent_icon
	var/icon_id = icon_index(eff_icon)
	var/list/over = list()
	var/list/under = list()
	if (depth < overlay_depth)
		for (var/O in MA.overlays)
			var/oid = app_index(O, null, FALSE, eff_icon, depth + 1)
			if (oid)
				over += oid
		for (var/U in MA.underlays)
			var/uid = app_index(U, null, FALSE, eff_icon, depth + 1)
			if (uid)
				under += uid
	var/col_val = clean_value(MA.color)
	var/col_key = islist(col_val) ? json_encode(col_val) : "[col_val]"
	var/matrix/T = MA.transform
	var/has_t = (T && (T.a != 1 || T.b != 0 || T.c != 0 || T.d != 0 || T.e != 1 || T.f != 0))
	var/t_key = has_t ? "[T.a],[T.b],[T.c],[T.d],[T.e],[T.f]" : ""
	var/over_key = over.len ? jointext(over, ",") : ""
	var/under_key = under.len ? jointext(under, ",") : ""
	var/pw = no_step_slide ? 0 : MA.pixel_w
	var/pz = no_step_slide ? 0 : MA.pixel_z
	var/filter_count = length(MA.filters)
	var/has_maptext = length(MA.maptext) ? 1 : 0
	var/dkey = "[icon_id]|[MA.icon_state]|[MA.dir]|[MA.layer]|[eff_plane]|[MA.pixel_x]|[MA.pixel_y]|[pw]|[pz]|[MA.alpha]|[MA.blend_mode]|[MA.appearance_flags]|[MA.invisibility]|[MA.mouse_opacity]|[col_key]|[t_key]|[MA.maptext]|[filter_count]|[over_key]|[under_key]"
	if (dkey in app_by_key)
		var/existing = app_by_key[dkey]
		if (!isnull(key) && depth == 0)
			var/list/cache = no_step_slide ? slide_free_apps : app_by_appearance
			cache[key] = existing
		return existing
	var/list/entry = list(
		"icon" = icon_id,
		"icon_state" = "[MA.icon_state]",
		"dir" = MA.dir || SOUTH,
		"layer" = MA.layer,
		"plane" = eff_plane,
		"pixel_x" = MA.pixel_x,
		"pixel_y" = MA.pixel_y,
		"pixel_w" = pw,
		"pixel_z" = pz,
		"color" = col_val,
		"alpha" = MA.alpha,
		"blend_mode" = MA.blend_mode,
		"appearance_flags" = MA.appearance_flags,
		"invisibility" = MA.invisibility,
		"filters" = filter_count,
		"maptext" = has_maptext,
		"mouse_opacity" = MA.mouse_opacity,
		"overlays" = over,
		"underlays" = under,
	)
	if (has_t)
		entry["transform"] = list(T.a, T.b, T.c, T.d, T.e, T.f)
	if (has_maptext)
		entry["maptext_text"] = "[MA.maptext]"
		entry["maptext_x"] = MA.maptext_x
		entry["maptext_y"] = MA.maptext_y
		entry["maptext_width"] = MA.maptext_width
		entry["maptext_height"] = MA.maptext_height
	app_rows += list(entry)
	var/app_id = app_rows.len
	app_by_key[dkey] = app_id
	if (!isnull(key) && depth == 0)
		var/list/cache = no_step_slide ? slide_free_apps : app_by_appearance
		cache[key] = app_id
	return app_id

/// One value of a particle set for the page: a number, a colour or a list of numbers as it is, and a generator
/// as list("of" = some of the values it gives), from which the page picks.
/datum/discord_appearance_table/proc/particle_value(value)
	if (istype(value, /generator))
		var/generator/G = value
		var/list/given = list()
		for (var/i in 1 to DISCORD_ACTIVITY_SAMPLES)
			given += list(particle_value(G.Rand()))
		return list("of" = given)
	if (istype(value, /vector))
		var/vector/V = value
		return list(round(V.x, 0.001), round(V.y, 0.001))
	if (islist(value))
		. = list()
		for (var/part in value)
			. += isnum(part) ? round(part, 0.001) : part
		return
	return isnum(value) ? round(value, 0.0001) : value

/// A weighted choice of a particle set, list(a = 3, b = 1), list(a, b) or just a, as list(list(a, 3), list(b, 1)).
/datum/discord_appearance_table/proc/particle_choice(value, icons = FALSE)
	. = list()
	for (var/one in islist(value) ? value : list(value))
		var/weight = islist(value) && !isnum(one) ? value[one] : null
		. += list(list(icons ? icon_index(one) : "[one]", isnum(weight) ? weight : 1))

/// Returns the 1-based number of particle set P, adding it when new. Sets that say the same share one.
/// Gradients, a transform of the whole set and the third dimension aren't told.
/datum/discord_appearance_table/proc/particle_index(particles/P)
	var/seen = "[DISCORD_ACTIVITY_REF(P)] [P.type] [P.spawning] [P.count] [P.lifespan] [isnum(P.color) ? null : P.color]"
	. = particles_by_set[seen]
	if (.)
		return
	var/list/row = list("count" = P.count, "spawning" = P.spawning)
	// What a generator gives differs each time, so two sets of a type are told apart by the rest.
	var/list/fixed = list("[P.type == /particles ? DISCORD_ACTIVITY_REF(P) : P.type]", P.count, P.spawning)
	var/list/told = list("lifespan" = P.lifespan, "fade" = P.fade, "fadein" = P.fadein, "gravity" = P.gravity,
		"position" = P.position, "velocity" = P.velocity, "drift" = P.drift, "friction" = P.friction, "scale" = P.scale,
		"grow" = P.grow, "rotation" = P.rotation, "spin" = P.spin, "color" = isnum(P.color) ? null : P.color,
		"bound1" = P.bound1, "bound2" = P.bound2)
	for (var/name in told)
		var/value = told[name]
		if (isnull(value))
			continue
		var/plain = particle_value(value)
		row[name] = plain
		fixed += list(name, istype(value, /generator) ? "any" : plain)
	if (P.icon)
		row["icons"] = particle_choice(P.icon, TRUE)
		row["states"] = particle_choice(P.icon_state)
		fixed += list(row["icons"], row["states"])
	var/key = json_encode(fixed)
	. = particles_by_key[key]
	if (!.)
		particle_rows += list(row)
		. = particle_rows.len
		particles_by_key[key] = .
	particles_by_set[seen] = .

/// Returns particle rows added since the last mark_sent().
/datum/discord_appearance_table/proc/unsent_particles()
	return particle_rows.Copy(sent_particles + 1)

/// Returns icon rows added since the last mark_sent().
/datum/discord_appearance_table/proc/unsent_icons()
	return icon_rows.Copy(sent_icons + 1)

/// Returns appearance rows added since the last mark_sent().
/datum/discord_appearance_table/proc/unsent_appearances()
	return app_rows.Copy(sent_appearances + 1)

/// Advances the delta cursors and drops transmitted row payloads to save memory while keeping 1-based IDs stable.
/datum/discord_appearance_table/proc/mark_sent()
	for (var/i in sent_icons + 1 to icon_rows.len)
		icon_rows[i] = null
	for (var/i in sent_appearances + 1 to app_rows.len)
		app_rows[i] = null
	sent_icons = icon_rows.len
	sent_appearances = app_rows.len
	sent_particles = particle_rows.len

// ---------------------------------------------------------------------------
// Per-watcher session state

/datum/discord_watch
	var/id = 0
	var/discord_id = null
	var/ckey = null
	var/owner = null
	var/device = null
	var/target_ref = null
	var/playing = FALSE
	var/last_seen = 0
	var/frame_seq = 0
	var/last_text = null
	var/tmp/list/last_chunks = null
	var/tmp/last_chunks_text = null
	var/tmp/last_chunks_size = 0
	var/ended = null
	var/busy = FALSE

	// Appearance & delta state
	var/datum/discord_appearance_table/dump = null
	var/list/cells = null
	var/whole = TRUE
	var/next_whole = 0
	var/turf/stood = null
	var/saw = 0
	var/list/mob_tiles = null
	var/last_head = null
	var/list/masters = null
	var/last_screen = null
	var/list/hud_things = null
	var/list/names_told = null
	var/list/new_names = null
	var/list/turf_names_told = null
	var/list/new_turf_names = null
	var/names_z = 0

	// Thing registry with recent-frame grace window
	var/list/thing_refs = null
	var/list/atom_to_id = null
	var/list/shown_at = null
	var/tmp/list/near = null
	var/tmp/list/near_hud = null

	/// What played once since the last frame: list(world.time, ref of the thing, state).
	var/list/flicks = null
	/// Who gives off which particles, as last told.
	var/giving_off_told = null

	// Incremental play state
	var/serial = 0
	var/told = 0
	var/told_state = null
	var/list/lines = null
	var/list/heard = null
	var/list/links = null
	var/list/loops = null
	var/area/last_area = null
	var/next_ambience = 0
	var/list/asks = null
	var/list/answers = null
	var/list/pages = null
	var/list/modern_uis = null
	var/list/pictures = null
	var/list/window_calls = null
	var/list/radio_music = null

	// The page with side tabs (public/frame.js); null while the page shows its plain layout.
	/// The tab that is open, "" for none.
	var/panel = null
	/// What the page was last told of its tabs and of the open one, as JSON.
	var/frame_told = null
	var/panel_told = null
	/// When the open tab is looked at again.
	var/panel_due = 0
	/// TRUE while the page shows more columns than rows.
	var/wide = FALSE
	/// What the page was last told of the place the character is in and of who is in sight, as JSON.
	var/place_told = null
	var/beings_told = null
	/// Where the character stood when the place was last looked at, and when it is looked at again.
	var/turf/place_seen_from = null
	var/place_due = 0
	/// Why the character shouldn't be left here, as the page was told, and when to look again.
	var/risk_told = null
	var/risk_due = 0
	/// What the character shares with somebody, such as a trade, and what the page was told of it, as JSON.
	var/tmp/datum/page_table/table = null // holder
	var/table_told = null
	/// What page_recap() told when play began, for the tab about leaving.
	var/list/recap = null
	/// The ground the page was told of for its map, tile -> what it is, all of one land and storey; and when all in sight is looked at again.
	var/tmp/list/ground_told = null
	var/ground_land = null
	var/turf/ground_seen_from = null
	var/ground_due = 0

	// Held-walk stepper & cooldowns
	var/walk_dir = 0
	var/walk_until = 0
	/// TRUE while the mob walks a route of the game's to a place somebody clicked (follow_route()).
	var/walk_routed = FALSE
	var/walking = FALSE
	/// Steps left of a walk that was typed ("north 3"), 0 while a key is held, and when the last of them moved the mob.
	var/stride = 0
	var/stride_moved = 0
	/// Typed commands the page waits for, counted so that it can tell which of them a frame knows of.
	var/orders = 0
	var/next_move = 0
	var/last_walk_delay = 0
	var/next_speech = 0
	var/next_bans = 0

	// Limits
	var/max_things = DISCORD_ACTIVITY_MAX_THINGS
	var/recent_window = DISCORD_ACTIVITY_RECENT
	var/menu_grace = DISCORD_ACTIVITY_MENU_GRACE
	var/max_lines = DISCORD_ACTIVITY_LINES
	var/max_line_len = DISCORD_ACTIVITY_LINE_LEN
	var/max_sounds = DISCORD_ACTIVITY_SOUNDS
	var/sound_age = DISCORD_ACTIVITY_SOUND_AGE
	var/answer_timeout = DISCORD_ACTIVITY_ANSWER
	var/max_windows = DISCORD_ACTIVITY_WINDOWS
	var/max_html = DISCORD_ACTIVITY_HTML
	var/max_window_calls = 32
	var/walk_hold = DISCORD_ACTIVITY_HOLD

/datum/discord_watch/New()
	..()
	start_over()

/// Resets delta caches and thing registry while keeping buffered chat lines, loops, prompts, and open windows, which aren't told again.
/datum/discord_watch/proc/start_over()
	if (!dump)
		dump = new
	else
		dump.reset()
	cells = alist()
	whole = TRUE
	next_whole = 0
	stood = null
	saw = 0
	mob_tiles = alist()
	last_head = null
	masters = null
	last_screen = null
	hud_things = list()
	names_told = alist()
	new_names = list()
	turf_names_told = alist()
	new_turf_names = list()
	names_z = 0
	busy = FALSE
	last_chunks = null
	last_chunks_text = null
	last_chunks_size = 0

	thing_refs = list()
	atom_to_id = alist()
	shown_at = list()
	near = null
	near_hud = null

	frame_told = null
	panel_told = null
	panel_due = 0
	place_told = null
	beings_told = null
	place_due = 0
	ground_told = null
	ground_land = null
	ground_due = 0

	flicks = list()
	giving_off_told = null

	told_state = null
	LAZYINITLIST(lines)
	LAZYINITLIST(heard)
	LAZYINITLIST(links)
	LAZYINITLIST(loops)
	LAZYINITLIST(asks)
	LAZYINITLIST(answers)
	LAZYINITLIST(pages)
	LAZYINITLIST(modern_uis)
	LAZYINITLIST(pictures)
	LAZYINITLIST(window_calls)

/// TRUE when appearance, runtime icon, or thing registry caps require a cache reset.
/datum/discord_watch/proc/needs_reset()
	return (dump && dump.needs_reset()) || (thing_refs && thing_refs.len > max_things)

/// Binds this watch to target mob M.
/datum/discord_watch/proc/set_target(mob/M)
	target_ref = M ? DISCORD_ACTIVITY_REF(M) : null

/// Resolves the watched mob if still alive/present, else null.
/datum/discord_watch/proc/target_mob()
	if (!istext(target_ref))
		return null
	var/mob/M = locate(target_ref)
	return (ismob(M) && !QDELETED(M)) ? M : null

/// Registers atom A in this watch's thing table and updates its last-shown frame.
/datum/discord_watch/proc/register_thing(atom/A)
	if (!A)
		return 0
	var/r = DISCORD_ACTIVITY_REF(A)
	var/tid = atom_to_id[r]
	if (tid)
		if (tid <= shown_at.len)
			shown_at[tid] = frame_seq
		return tid
	thing_refs += r
	shown_at += frame_seq
	tid = thing_refs.len
	atom_to_id[r] = tid
	return tid

/// Registers atom A with an extended grace window for items shown in menus or carried storage.
/datum/discord_watch/proc/menu_id(atom/A)
	. = register_thing(A)
	if (. && . <= shown_at.len)
		shown_at[.] = frame_seq + menu_grace

/// Resolves a numeric thing ID back to an atom if it was shown within the recent grace window.
/datum/discord_watch/proc/resolve_thing(tid)
	if (!isnum(tid) || tid != round(tid) || tid < 1 || tid > thing_refs.len)
		return null
	if (shown_at[tid] < frame_seq - recent_window)
		return null
	var/atom/A = locate(thing_refs[tid])
	return (istype(A, /atom) && !QDELETED(A)) ? A : null

/// Appends one HTML chat line to the ring buffer (120 lines max, UTF-8 safe truncation).
/datum/discord_watch/proc/push_line(html)
	if (!istext(html))
		html = "[html]"
	if (!length(trimtext(html)))
		return
	if (length_char(html) > max_line_len)
		html = copytext_char(html, 1, max_line_len)
	lines += list(list(++serial, html))
	if (lines.len > max_lines)
		lines.Cut(1, 2)

/// Records that thing plays state once. The frame after it looks at every tile, for what changed with it.
/datum/discord_watch/proc/note_flick(atom/movable/thing, state)
	flicks += list(list(world.time, DISCORD_ACTIVITY_REF(thing), state))
	if (flicks.len > DISCORD_ACTIVITY_FLICKS)
		flicks.Cut(1, 2)
	next_whole = 0

/// Records a sound effect or looping sound channel for the client.
/datum/discord_watch/proc/hear_file(sound/S, default_falloff = 7)
	if (!S)
		return
	var/file = "[S.file]"
	if (!length(file))
		return
	var/pitch = !S.frequency ? 1 : (S.frequency > 100 ? round(S.frequency / 44100, 0.01) : round(S.frequency, 0.01))
	if (S.repeat)
		hear_loop(S.channel || 1, file, round(S.volume))
		return
	var/near_range = (S.x || S.z) ? max(1, round(S.falloff || default_falloff)) : 0
	heard += list(list(++serial, world.time, list(file, round(S.volume), S.x, S.z, near_range, pitch)))
	if (heard.len > max_sounds)
		heard.Cut(1, 2)

/// Sets or clears (at volume <= 0 or null file) a looping or tracked sound channel.
/// When repeat is FALSE, offset (seconds) sets playback start; music flags optional music-bus routing.
/datum/discord_watch/proc/hear_loop(channel, file, volume, repeat = TRUE, offset = 0, music = FALSE)
	if (file && volume > 0)
		if (repeat && !offset && !music)
			loops["[channel]"] = list("[file]", volume)
		else
			loops["[channel]"] = list("[file]", volume, repeat ? 1 : 0, max(0, round(offset, 0.1)), music ? 1 : 0)
	else
		loops -= "[channel]"

/// Opens a web page beside the game for this player, as `client << link(url)` does. Only https addresses.
/datum/discord_watch/proc/open_link(url)
	if (!istext(url) || findtext(url, "https://") != 1 || length(url) > 2000)
		return FALSE
	links += list(list(++serial, world.time, url))
	if (links.len > 4)
		links.Cut(1, 2)
	busy = TRUE
	return TRUE

/// Returns the web pages asked for since since_serial, while they are as fresh as a sound must be.
/datum/discord_watch/proc/links_since(since_serial)
	. = list()
	for (var/list/row in links)
		if (row[1] > since_serial && world.time - row[2] <= sound_age)
			. += row[3]

/// Returns sound rows emitted since since_serial that have not aged past sound_age deciseconds.
/datum/discord_watch/proc/sounds_since(since_serial)
	. = list()
	for (var/list/row in heard)
		if (row[1] > since_serial && world.time - row[2] <= sound_age)
			. += list(row[3])

/// Queues a modal prompt for the web client and sleeps until answered, cancelled, or timed out.
/datum/discord_watch/proc/answer_prompt(message, title, default_val, kind, list/choices, can_cancel)
	var/mob/M = target_mob()
	if (!playing || !M || QDELETED(M) || (kind == "anything" && !length(choices)))
		return null
	var/key = "[++serial]"
	var/list/ask = list("title" = "[title]", "text" = "[message]", "kind" = kind, "cancel" = can_cancel ? 1 : 0)
	if (kind == "anything")
		var/list/names = list()
		for (var/choice in choices)
			names += "[choice]"
		ask["choices"] = names
		ask["default"] = isnull(default_val) ? null : "[default_val]"
	else if (!isnull(default_val))
		ask["default"] = default_val
	asks[key] = ask
	var/until = world.time + answer_timeout
	while (asks[key] && !answers[key] && world.time < until && playing && target_mob() == M && !QDELETED(M))
		sleep(1)
	asks -= key
	var/list/said = answers[key]
	answers -= key
	if (!said)
		return null
	var/answer = said[1]
	if (isnull(answer))
		return null
	switch (kind)
		if ("num")
			return isnum(answer) ? answer : text2num("[answer]")
		if ("color")
			var/static/regex/hex = regex(@"^#[0-9a-fA-F]{6}$")
			return hex.Find("[answer]") ? answer : null
		if ("anything")
			return (isnum(answer) && answer >= 1 && answer <= choices.len && answer == round(answer)) ? choices[answer] : null
	return copytext_char("[answer]", 1, kind == "message" ? 4000 : 400)

/// Records the web client's answer for prompt key. Returns TRUE if accepted.
/datum/discord_watch/proc/submit_answer(key, value)
	key = "[key]"
	if (asks[key] && !answers[key])
		answers[key] = list(value)
		return TRUE
	return FALSE

/// Opens or updates a virtual window entry (classic HTML or modern/TGUI shell).
/datum/discord_watch/proc/open_page(window_id, title, width, height, html, modern = FALSE, initial_data = null, owner_ref = null)
	if (!istext(window_id) || !length(window_id))
		return FALSE
	if (istext(html) && length(html) > max_html)
		return FALSE
	pages -= window_id
	var/open_ser = ++serial
	var/data_ser = isnull(initial_data) ? 0 : ++serial
	pages[window_id] = list(
		open_ser,
		title,
		width,
		height,
		html,
		modern ? TRUE : FALSE,
		initial_data,
		data_ser,
		istext(owner_ref) && length(owner_ref) ? owner_ref : null,
	)
	while (pages.len > max_windows)
		var/oldest = pages[1]
		pages -= oldest
		modern_uis -= oldest
	return TRUE

/// Sends an updated modern/TGUI payload for an already-open virtual window.
/datum/discord_watch/proc/update_page_data(window_id, data)
	var/list/page = istext(window_id) ? pages[window_id] : null
	if (!page)
		return FALSE
	page[7] = data
	page[8] = ++serial
	return TRUE

/// Closes a virtual window entry and detaches any associated modern UI object.
/datum/discord_watch/proc/close_page(window_id)
	if (!istext(window_id))
		return FALSE
	var/existed = (window_id in pages) || (window_id in modern_uis)
	pages -= window_id
	modern_uis -= window_id
	if (window_calls && window_calls.len)
		var/list/kept = list()
		for (var/list/call_row in window_calls)
			if (call_row[2] != window_id)
				kept += list(call_row)
		window_calls = kept
	if (existed)
		serial++
	return existed

/// Queues a JS function call (fn_name(payload)) to be dispatched into sandboxed iframe window_id.
/datum/discord_watch/proc/push_window_call(window_id, fn_name, payload = null)
	if (!istext(window_id) || !length(window_id) || !istext(fn_name) || !length(fn_name))
		return FALSE
	LAZYINITLIST(window_calls)
	window_calls += list(list(++serial, window_id, fn_name, payload))
	while (window_calls.len > max_window_calls)
		window_calls.Cut(1, 2)
	busy = TRUE
	return TRUE

/// Sets or clears the active radio_music lease dictionary emitted into play frames.
/datum/discord_watch/proc/set_radio_music(list/lease)
	if (!islist(lease) || !lease.len)
		if (radio_music)
			radio_music = null
			serial++
			busy = TRUE
		return TRUE
	var/list/copy = lease.Copy()
	if (!radio_music || json_encode(radio_music) != json_encode(copy))
		radio_music = copy
		serial++
		busy = TRUE
	return TRUE

/// Registers an asset picture used by a virtual window (file path + icon_state).
/datum/discord_watch/proc/show_picture(name, icon_file, state)
	if (!istext(name) || !length(name))
		return FALSE
	if (pictures[name])
		return TRUE
	var/file = "[icon_file]"
	if (!length(file) || !istext(state) || !length(state))
		return FALSE
	pictures[name] = list(++serial, file, state)
	return TRUE

/// Returns only turfs that had mobs on the previous or current view, or null when a full scan is required.
/datum/discord_watch/proc/lively_tiles(mob/M, turf/center, see, radius = DISCORD_ACTIVITY_RADIUS)
	if (!center || world.time >= next_whole || center != stood || see != saw || !cells.len)
		return null
	. = mob_tiles.Copy()
	for (var/mob/OM in view(radius, M))
		if (isturf(OM.loc) && cells[OM.loc])
			.[OM.loc] = TRUE
	follow_things(.)

/// Adds to tiles the ones that things went to since the page saw them on tiles: a cart that somebody pushes ahead.
/// A frame with only the tile it left takes it off the page until the next look at every tile.
/datum/discord_watch/proc/follow_things(list/tiles)
	var/list/went = list()
	for (var/turf/T as anything in tiles)
		var/list/row = cells[T]
		for (var/i = 8, i <= length(row), i += 5) // the number of each thing, after x, y, area and turf
			var/atom/movable/AM = row[i] ? locate(thing_refs[row[i]]) : null
			if (istype(AM) && AM.loc != T && isturf(AM.loc) && cells[AM.loc])
				went += AM.loc
	for (var/turf/T as anything in went)
		tiles[T] = TRUE

/// Splits multi-byte UTF-8 text into codepoint-aligned chunks each <= part_size bytes.
/datum/discord_watch/proc/_split_utf8_chunks(encoded_text, part_size)
	var/list/chunks = list()
	var/rem = encoded_text
	var/rem_chars = length_char(rem)
	var/floor_quarter = (part_size >= 4) ? round(part_size / 4) : 1
	while (length(rem))
		if (length(rem) <= part_size)
			chunks += rem
			break
		if (part_size < 4)
			var/first_char = copytext_char(rem, 1, 2)
			if (length(first_char) > part_size)
				chunks += first_char
				rem = copytext(rem, length(first_char) + 1)
				rem_chars--
				continue
		var/lo = min(rem_chars, max(1, floor_quarter))
		var/hi = min(rem_chars, max(1, part_size))
		while (lo < hi)
			var/mid = lo + round((hi - lo + 1) / 2)
			if (mid <= lo)
				mid = lo + 1
			var/cand = copytext_char(rem, 1, mid + 1)
			if (length(cand) <= part_size)
				lo = mid
			else
				hi = mid - 1
		var/piece = copytext_char(rem, 1, lo + 1)
		chunks += piece
		rem = copytext(rem, length(piece) + 1)
		rem_chars -= lo
	return chunks

/// Slices encoded_text into UTF-8 safe chunks bounded to part_size bytes and returns the chunked frame reply.
/datum/discord_watch/proc/chunk_frame(encoded_text, part = 1, part_size = DISCORD_ACTIVITY_PART, rate = DISCORD_ACTIVITY_RATE)
	if (!istext(encoded_text))
		return null
	part_size = max(1, round(part_size))
	var/total_bytes = length(encoded_text)
	if (total_bytes <= part_size)
		if (part != 1)
			return null
		last_text = null
		last_chunks = null
		last_chunks_text = null
		last_chunks_size = 0
		return list(
			"watch" = id,
			"frame" = frame_seq,
			"part" = 1,
			"parts" = 1,
			"text" = encoded_text,
			"rate" = rate,
		)
	var/total_chars = length_char(encoded_text)
	var/parts
	var/chunk
	if (total_bytes == total_chars)
		parts = max(1, -round(-total_chars / part_size))
		if (part < 1 || part > parts)
			return null
		var/start = (part - 1) * part_size + 1
		chunk = copytext(encoded_text, start, start + part_size)
	else
		if (!last_chunks || last_chunks_text != encoded_text || last_chunks_size != part_size)
			last_chunks = _split_utf8_chunks(encoded_text, part_size)
			last_chunks_text = encoded_text
			last_chunks_size = part_size
		parts = last_chunks.len
		if (part < 1 || part > parts)
			return null
		chunk = last_chunks[part]
	if (part == parts)
		last_text = null
		last_chunks = null
		last_chunks_text = null
		last_chunks_size = 0
	return list(
		"watch" = id,
		"frame" = frame_seq,
		"part" = part,
		"parts" = parts,
		"text" = chunk,
		"rate" = rate,
	)

/// Starts or updates the held-walk direction and spawns the stepper loop if idle.
/// With steps the mob goes that many tiles by itself, or until something is in the way.
/datum/discord_watch/proc/steer(d, datum/discord_activity/controller, steps = 0)
	walk_dir = (d in list(NORTH, SOUTH, EAST, WEST, NORTH | EAST, NORTH | WEST, SOUTH | EAST, SOUTH | WEST)) ? d : 0
	walk_until = world.time + walk_hold
	stride = (walk_dir && isnum(steps)) ? clamp(round(steps), 0, DISCORD_ACTIVITY_STRIDE) : 0
	stride_moved = world.time
	if (walk_dir && controller)
		end_route(controller)
		if (stride)
			controller.stride_begins(src, target_mob())
		keep_walking(controller)
	return TRUE

/// Walks the watched mob along the route the game has just planned for it (start_walk_to()), step by step as walk_to_next() tells.
/datum/discord_watch/proc/follow_route(datum/discord_activity/controller)
	if (!controller || !playing)
		return FALSE
	walk_dir = 0
	stride = 0
	walk_routed = TRUE
	keep_walking(controller)
	return TRUE

/// Ends a walk along a route, if there is one, and lets the game forget it.
/datum/discord_watch/proc/end_route(datum/discord_activity/controller)
	if (!walk_routed)
		return
	walk_routed = FALSE
	controller?.walk_to_end(src, target_mob())

/// Steps the watched mob continuously while walk_dir is held, or along its route, and the session stays active.
/datum/discord_watch/proc/keep_walking(datum/discord_activity/controller)
	set waitfor = FALSE
	if (walking || !controller)
		return
	walking = TRUE
	while (playing)
		var/d = (stride || world.time <= walk_until) ? walk_dir : 0
		if (!d && !walk_routed)
			break
		var/mob/M = target_mob()
		if (!M || QDELETED(M) || M.client)
			break
		if (world.time < next_move)
			sleep(world.tick_lag)
			continue
		var/on_route = !d
		if (on_route)
			d = controller.walk_to_next(src, M)
			if (!d)
				end_route(controller)
				continue
			if (d < 0)
				sleep(world.tick_lag)
				continue
		if (!controller.can_walk(src, M, d))
			break
		var/turf/from = get_step(M, 0)
		var/old_usr = usr
		usr = M
		var/moved = controller.walk_step(src, M, d)
		usr = old_usr
		if (on_route && walk_routed && !moved)
			controller.walk_to_blocked(src, M, d)
		if (stride && !on_route)
			if (get_step(M, 0) != from) // a step into a door that opens is taken again
				stride_moved = world.time
				stride--
			var/why = stride ? controller.stride_danger(src, M) : null
			if (why)
				push_line(why)
			if (!stride || why || world.time > stride_moved + DISCORD_ACTIVITY_STUCK)
				stride = 0
				walk_dir = 0
		sleep(world.tick_lag)
	walking = FALSE
	stride = 0
	end_route(controller)

// ---------------------------------------------------------------------------
// Discord Activity coordinator & virtual game hooks

/datum/discord_activity
	var/tmp/list/watches = null
	var/tmp/list/plays_on = null
	var/tmp/watch_seq = 0
	var/view_radius = DISCORD_ACTIVITY_RADIUS
	/// How far a wide view reaches to each side. It reaches view_radius up and down.
	var/wide_radius = DISCORD_ACTIVITY_WIDE
	var/part_chars = DISCORD_ACTIVITY_PART
	var/max_frame_bytes = DISCORD_ACTIVITY_MAX_BYTES
	var/idle_timeout = DISCORD_ACTIVITY_IDLE
	var/sweep_interval = DISCORD_ACTIVITY_SWEEP
	var/whole_interval = DISCORD_ACTIVITY_WHOLE
	var/rate_normal = DISCORD_ACTIVITY_RATE
	var/rate_busy = DISCORD_ACTIVITY_RATE_BUSY
	var/max_inputs = DISCORD_ACTIVITY_INPUTS
	var/list/blocked_planes = null
	var/standard_icon_prefix = null

// --- Error / Access / Resolution Hooks -------------------------------------

/// Raises a structured request error compatible with agent_api.dm or a game's own handler.
/datum/discord_activity/proc/fail(code, detail = "")
#ifdef CORE_HAS_AGENT_API
	agent_fail(code, detail)
#else
	var/exception/E = new("discord_activity_error")
	E.desc = "[code]:[detail]"
	throw E
#endif

/// Extracts and validates the caller's Discord user ID from req.
/datum/discord_activity/proc/extract_discord_id(list/req)
	var/discord_id = req["discord"]
	if (!istext(discord_id) || !length(discord_id))
		fail("bad_args", "discord user id is required")
	return discord_id

/// Returns an error string if watch access should be refused, or null when allowed.
/datum/discord_activity/proc/check_watch_access(datum/A, discord_id, list/req, datum/discord_watch/W)
	return null

/// Returns an error string if play access should be refused, or null when allowed.
/datum/discord_activity/proc/check_play_access(datum/A, datum/discord_watch/W, mob/M, list/req)
	return null

/// Resolves the Discord user's linked BYOND ckey, or null if unlinked.
/datum/discord_activity/proc/resolve_discord_ckey(discord_id)
#ifdef CORE_HAS_DISCORD_LINK
	return discord_link().ckey_for_discord_id(discord_id)
#else
	return null
#endif

/// Finds or creates the mob to watch for a new watch session. Games override this.
/datum/discord_activity/proc/resolve_watch_mob(datum/A, discord_id, list/req)
	return null

/// Validates that an existing watch still points to an allowed mob for this request.
/datum/discord_activity/proc/validate_watch_target(datum/discord_watch/W, list/req)
	var/mob/M = W?.target_mob()
	return M && !QDELETED(M)

// --- Factory & Lifecycle Hooks ---------------------------------------------

/// Creates an appearance table configured with this service's plane filter and icon prefix.
/datum/discord_activity/proc/new_appearance_table()
	var/datum/discord_appearance_table/T = new
	if (islist(blocked_planes))
		T.blocked_planes = blocked_planes.Copy()
	if (islist(standard_icon_prefix))
		var/list/prefixes = standard_icon_prefix
		T.standard_icon_prefix = prefixes.Copy()
	else
		T.standard_icon_prefix = standard_icon_prefix
	return T

/// Creates a new watch datum. Games with custom watch fields override this.
/datum/discord_activity/proc/new_watch()
	var/datum/discord_watch/W = new
	W.dump = new_appearance_table()
	return W

/// Called immediately after a new watch is created and registered.
/datum/discord_activity/proc/on_watch_created(datum/discord_watch/W, mob/M, list/req)
	return

/// Called when an idle or orphaned watch is reaped.
/datum/discord_activity/proc/on_watch_reaped(datum/discord_watch/W)
	W.walk_dir = 0
	close_all_windows(W)

/// TRUE when a watch reaped while playing should resume playing automatically on reconnect.
/// Off by default so games opt in explicitly.
/datum/discord_activity/proc/should_resume_playing(datum/discord_watch/W)
	return FALSE

/// Called before building a watch frame.
/datum/discord_activity/proc/on_before_frame(datum/discord_watch/W, mob/M, list/req)
	return

// --- Frame Serialization Hooks ---------------------------------------------

/// Optional lobby frame JSON text when W is in character setup without a world mob.
/datum/discord_activity/proc/build_lobby_frame(datum/discord_watch/W)
	return null

/// TRUE when a full-grid scan must be used instead of lively_tiles() (e.g. multi-storey sight).
/datum/discord_activity/proc/force_whole_scan(datum/discord_watch/W, mob/M, turf/center)
	return FALSE

/// Optional set (atom -> TRUE) of movable atoms hidden from M's sight on this frame.
/datum/discord_activity/proc/hidden_atoms(datum/discord_watch/W, mob/M, turf/center, see)
	return null

/// Called before reading A.appearance (e.g. COMPILE_OVERLAYS(A) in /tg/ codebases).
/datum/discord_activity/proc/prepare_atom(atom/A)
	return

/// TRUE when area appearance indices should be included in turf cells (the 3rd cell entry).
/datum/discord_activity/proc/include_area_appearance()
	return FALSE

/// TRUE when movable atom AM should be omitted from a tile cell.
/datum/discord_activity/proc/is_blocked_atom(atom/movable/AM, see, list/hidden)
	if (AM.invisibility > see || AM.alpha <= 0)
		return TRUE
	if (blocked_planes && (AM.plane in blocked_planes))
		return TRUE
	if (hidden && hidden[AM])
		return TRUE
	return FALSE

/// Glide duration in deciseconds for movable atom AM, or 0 for instant placement.
/datum/discord_activity/proc/atom_glide_ds(datum/discord_watch/W, atom/movable/AM, mob/M)
	if (AM == M && W.last_walk_delay > 0)
		return round(clamp(W.last_walk_delay, 0.5, 10), 0.1)
	if (AM.glide_size > 0)
		var/ds = (32 * world.tick_lag) / AM.glide_size
		return round(clamp(ds, 0.5, 10), 0.1)
	return 0

/// TRUE when AM's DreamSeeker walk slide (pixel_w/pixel_z) should be stripped for the web gliders.
/datum/discord_activity/proc/atom_step_slide(datum/discord_watch/W, atom/movable/AM)
	return FALSE

/// Returns plane master rows for the frame: list(list("type" = ..., "appearance" = ...), ...).
/datum/discord_activity/proc/plane_masters(datum/discord_watch/W, mob/M)
	return list()

/// The particle set AM gives off now, or null.
/datum/discord_activity/proc/atom_particles(atom/movable/AM)
	return AM.particles

/// How AM looks while it plays state once.
/datum/discord_activity/proc/flick_look(atom/movable/AM, state)
	var/image/look = new(AM)
	look.icon_state = state
	return look

/// Tells everybody who watches near thing that it plays state once. Games call show_flick(), which does this.
/datum/discord_activity/proc/note_flick(atom/movable/thing, state)
	if (!thing || !length(watches))
		return
	var/turf/T = get_step(thing, 0) // none for what only hangs on another thing: whoever sees it is told
	for (var/discord_id in watches)
		var/datum/discord_watch/W = watches[discord_id]
		var/mob/M = W?.target_mob()
		var/turf/center = M && get_step(M, 0)
		if (center && (!T || (T.z == center.z && max(abs(T.x - center.x), abs(T.y - center.y)) <= view_radius)))
			W.note_flick(thing, state)

/// Notes what AM gives off while a frame looks at every tile. giving: thing number -> number of the particles.
/datum/discord_activity/proc/note_particles(datum/discord_watch/W, atom/movable/AM, tid, list/giving)
	var/particles/P = atom_particles(AM)
	if (P && P.spawning > 0)
		giving["[tid]"] = W.dump.particle_index(P)

/// Adds what played once and what gives off particles to a frame, before its appearances and icons are taken.
/// giving: what note_particles() filled, or null when the frame didn't look at every tile. TRUE when there is news.
/datum/discord_activity/proc/add_movements(datum/discord_watch/W, list/out, list/giving)
	. = FALSE
	var/list/once = list()
	for (var/list/row in W.flicks)
		var/atom/movable/AM = world.time - row[1] <= DISCORD_ACTIVITY_FLICK_AGE ? W.resolve_thing(W.atom_to_id[row[2]]) : null
		if (!istype(AM))
			continue
		var/app = W.dump.app_index(flick_look(AM, row[3]), null, atom_step_slide(W, AM))
		if (app)
			once += list(list(W.atom_to_id[row[2]], app, world.time - row[1]))
	W.flicks.Cut()
	if (once.len)
		out["flicks"] = once
		. = TRUE
	if (!giving)
		return
	var/told = json_encode(giving)
	if (told == W.giving_off_told || (isnull(W.giving_off_told) && !giving.len))
		return
	W.giving_off_told = told
	out["giving_off"] = giving
	var/list/rows = W.dump.unsent_particles()
	if (rows.len)
		out["particles"] = rows
	return TRUE

/// Allows game subtypes to attach extra frame fields (e.g. wet/limbs/tilt) and return TRUE if changed.
/datum/discord_activity/proc/extra_frame_fields(datum/discord_watch/W, mob/M, list/out, list/new_cells)
	return FALSE

// --- Mob & Status Snapshot Hooks -------------------------------------------

/datum/discord_activity/proc/mob_display_name(mob/M)
	return M.name

/datum/discord_activity/proc/is_mob_asleep(mob/M)
	return 0

/datum/discord_activity/proc/mob_stat_value(mob/M)
	return 0

/datum/discord_activity/proc/is_mob_throwing(mob/M)
	return 0

/datum/discord_activity/proc/waking_seconds(datum/discord_watch/W, mob/M)
	return 0

/// Returns movable screen objects to display on M's virtual HUD.
/datum/discord_activity/proc/collect_hud_objects(datum/discord_watch/W, mob/M)
	return list()

/// Returns list of active toggle button names for M (e.g. intent, stance, run/walk).
/datum/discord_activity/proc/switched_on_keys(datum/discord_watch/W, mob/M)
	return list()

/// Returns the status drawer dictionary for M.
/datum/discord_activity/proc/status_snapshot(datum/discord_watch/W, mob/M)
	var/turf/T = get_step(M, 0)
	var/area/A = T && isarea(T.loc) ? T.loc : null
	return list(
		"name" = mob_display_name(M) || "",
		"stat" = mob_stat_value(M),
		"area" = A ? "[A.name]" : "",
		"asleep" = is_mob_asleep(M) ? 1 : 0,
	)

/// Returns optional stat panel lines for M.
/datum/discord_activity/proc/stat_lines_for(datum/discord_watch/W, mob/M)
	return list()

/// Returns saved hotkeymode action keybindings map for M.
/datum/discord_activity/proc/keybindings_for(datum/discord_watch/W, mob/M)
	return list()

// --- Play & Input Hooks ----------------------------------------------------

/// Optional pre-dispatch for stateless discord_play ops (e.g. account verification).
/// Return a response list if handled, or null to continue normal watch/play dispatch.
/datum/discord_activity/proc/handle_play_pre_op(datum/A, list/req)
	return null

/// Called when discord_play op="start" activates play for W.
/datum/discord_activity/proc/on_play_start(datum/A, datum/discord_watch/W, mob/M, list/req)
	return

/// Called when discord_play op="stop" ends play for W.
/datum/discord_activity/proc/on_play_stop(datum/A, datum/discord_watch/W, mob/M, list/req)
#ifdef CORE_HAS_DISCORD_VOICE
	discord_voice().detach_mob(M)
#endif
	close_all_windows(W)

/// Returns the voice roster ckey (1-30 lowercase alnum) for a web-client participant.
/// Games may override this to return the player's verified BYOND ckey so Dream Seeker and web
/// play share the same voice identity; defaults to "d<discord_id>".
/datum/discord_activity/proc/voice_account_ckey(datum/discord_watch/W, mob/M)
	return W && W.discord_id ? "d[W.discord_id]" : null

/// Handles game-specific discord_play ops (such as "setup", "join", etc.).
/// Return a response list if handled, or null to fail with invalid_args.
/datum/discord_activity/proc/on_play_op(datum/A, datum/discord_watch/W, mob/M, op, list/req)
	return null

/// TRUE when M can process world interactions (clicks, drags, speech).
/datum/discord_activity/proc/can_act(datum/discord_watch/W, mob/M)
	return M && !QDELETED(M)

/// Why M may not run the command in row now: null lets it run, TRUE refuses it quietly and a text is told to the player.
/datum/discord_activity/proc/command_refusal(datum/discord_watch/W, mob/M, list/row)
	return can_act(W, M) ? null : TRUE

/// The keys of handle_press() that do something in this game, or null for all. The page hides the buttons of the rest.
/datum/discord_activity/proc/offered_presses(datum/discord_watch/W, mob/M)
	return null

/// TRUE when M can continue stepping in direction d during held-walk.
/datum/discord_activity/proc/can_walk(datum/discord_watch/W, mob/M, d)
	return can_act(W, M)

/// Executes one step in direction d for held-walk.
/datum/discord_activity/proc/walk_step(datum/discord_watch/W, mob/M, d)
	var/delay = max(world.tick_lag, 1.5)
	if ((d & (NORTH | SOUTH)) && (d & (EAST | WEST)))
		delay *= 1.41421356
	W.last_walk_delay = delay
	W.next_move = world.time + delay
	var/moved = step(M, d)
	if (moved)
		W.busy = TRUE
	return moved

/// Plans a walk for M to A, a thing or tile the page shows, and starts it with W.follow_route(). Returns TRUE when it began. Games opt in.
/datum/discord_activity/proc/start_walk_to(datum/discord_watch/W, mob/M, atom/A)
	return FALSE

/// TRUE when a plain click by M on A means "walk there" rather than a use of A from afar.
/datum/discord_activity/proc/click_walks(datum/discord_watch/W, mob/M, atom/A)
	return FALSE

/// TRUE when the menu over A should offer to walk there.
/datum/discord_activity/proc/offers_walk_to(datum/discord_watch/W, mob/M, atom/A)
	return FALSE

/// The direction of the next step of M's route, 0 when it has ended, or -1 to wait a tick.
/datum/discord_activity/proc/walk_to_next(datum/discord_watch/W, mob/M)
	return 0

/// Called when the last step of the route, in direction d, did not move M.
/datum/discord_activity/proc/walk_to_blocked(datum/discord_watch/W, mob/M, d)
	return

/// Called when M sets off on a typed walk of some steps, so that a game can note how things stood.
/datum/discord_activity/proc/stride_begins(datum/discord_watch/W, mob/M)
	return

/// Why M should stop such a walk now, as a line for the player, or null to go on.
/datum/discord_activity/proc/stride_danger(datum/discord_watch/W, mob/M)
	return null

/// TRUE while M is busy with work that takes time. The page waits for it before the next of several typed commands.
/datum/discord_activity/proc/is_working(datum/discord_watch/W, mob/M)
	return FALSE

/// TRUE while something the player asked for still goes on.
/datum/discord_activity/proc/is_occupied(datum/discord_watch/W, mob/M)
	return (W.walk_routed || W.stride || is_working(W, M)) ? TRUE : FALSE

/// What M carries, for typed commands: list("hands" = numbers of what the active and the other hand hold, 0 for nothing,
/// "things" = rows of number, name and "hand", "worn" or "bag"). Null, the default, leaves typed commands to what lies around.
/datum/discord_activity/proc/page_carried(datum/discord_watch/W, mob/M)
	return null

/// Called when M's route is over, whether it arrived or something broke it off. M may be null.
/datum/discord_activity/proc/walk_to_end(datum/discord_watch/W, mob/M)
	return

/datum/discord_activity/proc/handle_say(datum/discord_watch/W, mob/M, text)
	return FALSE

/datum/discord_activity/proc/handle_emote(datum/discord_watch/W, mob/M, text)
	return FALSE

/datum/discord_activity/proc/handle_press(datum/discord_watch/W, mob/M, key)
	return FALSE

/datum/discord_activity/proc/handle_verb(datum/discord_watch/W, mob/M, list/row)
	var/vid = row["verb"]
	var/atom/target = row["own"] ? M : W.resolve_thing(text2num("[row["id"]]"))
	if (target && istext(vid) && islist(target.verbs))
		var/list/offered = verbs_of(W, M, target)
		if (offered[vid])
			for (var/V in target.verbs)
				if (discord_activity_verb_id(V) == vid)
					if (target == M)
						call(target, V)()
					else
						call(target, V)(M)
					return TRUE
	return FALSE

/datum/discord_activity/proc/handle_window_close(datum/discord_watch/W, mob/M, window_id)
	return W.close_page(window_id)

/datum/discord_activity/proc/handle_tgui_message(datum/discord_watch/W, mob/M, datum/ui_obj, msg_type, list/payload, list/params)
	return FALSE

/// Follows a window or chat link shown to the player via Topic().
/datum/discord_activity/proc/handle_window_link(datum/discord_watch/W, mob/M, window_id, href)
	if (!istext(href) || length(href) > 20000)
		return FALSE
	var/qpos = findtext(href, "?")
	var/qs = qpos ? copytext(href, qpos + 1) : href
	var/list/params = params2list(qs)
	if (params["tgui"] == "1")
		if (!istext(window_id) || !W.modern_uis)
			return FALSE
		var/datum/ui_obj = W.modern_uis[window_id]
		if (!ui_obj || QDELETED(ui_obj))
			return FALSE
		var/msg_type = params["type"]
		var/list/payload = list()
		if (params["payload"])
			try
				var/decoded = json_decode(params["payload"])
				if (islist(decoded))
					payload = decoded
			catch
				return FALSE
		var/old_usr = usr
		usr = M
		. = handle_tgui_message(W, M, ui_obj, msg_type, payload, params)
		usr = old_usr
		return .
	var/src_ref = istext(params["src"]) && length(params["src"]) ? params["src"] : null
	if (!src_ref)
		return FALSE
	var/shown = FALSE
	var/list/page = istext(window_id) ? W.pages[window_id] : null
	if (page)
		var/owner_ref = page.len >= 9 ? page[9] : null
		shown = (owner_ref && src_ref == owner_ref) || (istext(page[5]) && findtextEx(page[5], src_ref))
	else
		for (var/list/line in W.lines)
			if (findtextEx(line[2], src_ref))
				shown = TRUE
				break
	if (!shown)
		return FALSE
	var/datum/D = locate(src_ref)
	if (!istype(D) || QDELETED(D))
		return FALSE
	var/old_usr = usr
	usr = M
	. = D.Topic(qs, params)
	usr = old_usr
	return TRUE

// --- Menu & Command Hooks --------------------------------------------------

/datum/discord_activity/proc/is_safe_verb(mob/M, atom/A, P)
	if (!P || !P:name)
		return FALSE
	var/first_char = copytext(P:name, 1, 2)
	if (lowertext(first_char) == first_char)
		return FALSE
	return TRUE

/datum/discord_activity/proc/verb_reach(mob/M, atom/A)
	if (!M || !A)
		return FALSE
	var/carried = (A == M) || (!isturf(A) && !isturf(A.loc))
	return carried || get_dist(M, A) <= view_radius

/datum/discord_activity/proc/verbs_of(datum/discord_watch/W, mob/M, atom/A)
	. = list()
	if (!M || !A || !islist(A.verbs) || !verb_reach(M, A))
		return
	for (var/P in A.verbs)
		if (!is_safe_verb(M, A, P))
			continue
		var/id = discord_activity_verb_id(P)
		if (id)
			.[id] = P:name

/datum/discord_activity/proc/atom_menu_commands(datum/discord_watch/W, mob/M, atom/A)
	return list()

/datum/discord_activity/proc/session_commands(datum/discord_watch/W, mob/M)
	return list()

/datum/discord_activity/proc/carried_objects(mob/M)
	return list()

// --- Watch Lifecycle & Registry --------------------------------------------

/datum/discord_activity/proc/current_rate()
	return world.cpu > 80 ? rate_busy : rate_normal

/datum/discord_activity/proc/get_watch(discord_id, requested_id)
	if (!watches || !istext(discord_id) || !requested_id)
		return null
	var/datum/discord_watch/W = watches[discord_id]
	if (!W || W.id != requested_id)
		return null
	return W

/datum/discord_activity/proc/get_or_create_watch(discord_id, linked_ckey, mob/M, requested_id = 0, start_playing = FALSE, list/req = null)
	LAZYINITLIST(watches)
	var/datum/discord_watch/W = watches[discord_id]
	var/mob/cur = W?.target_mob()
	if (!W || !requested_id || W.id != requested_id || W.ckey != linked_ckey || cur != M)
		if (W)
			on_watch_reaped(W)
		W = new_watch()
		W.id = ++watch_seq
		W.discord_id = discord_id
		W.ckey = linked_ckey
		W.set_target(M)
		W.last_seen = world.time
		var/resumed = plays_on ? plays_on[discord_id] : FALSE
		if (resumed)
			LAZYREMOVE(plays_on, discord_id)
		W.playing = (start_playing || resumed) ? TRUE : FALSE
		watches[discord_id] = W
		on_watch_created(W, M, req)
	return W

/// Drops watches whose target is gone or whose last poll exceeded idle_timeout, and trims transient caches.
/datum/discord_activity/proc/reap_idle_watches()
	if (!watches)
		return
	for (var/did in watches.Copy())
		var/datum/discord_watch/W = watches[did]
		if (!W || (world.time - W.last_seen > idle_timeout))
			if (W)
				if (W.playing && should_resume_playing(W))
					LAZYSET(plays_on, W.discord_id, TRUE)
				on_watch_reaped(W)
			watches -= did
		else if (world.time - W.last_seen > sweep_interval)
			W.near = null
			W.near_hud = null

/// Returns the number of live, non-idle browser watches actively playing a clientless mob.
/datum/discord_activity/proc/playing_count()
	if (!watches)
		return 0
	var/count = 0
	for (var/did in watches)
		var/datum/discord_watch/W = watches[did]
		if (!W || !W.playing || world.time - W.last_seen > idle_timeout)
			continue
		var/mob/M = W.target_mob()
		if (M && !QDELETED(M) && !M.client)
			count++
	return count

/// Returns the active watch for a clientless mob, or null.
/datum/discord_activity/proc/watch_for_mob(mob/M)
	if (!M || M.client || !watches)
		return null
	for (var/did in watches)
		var/datum/discord_watch/W = watches[did]
		if (W && W.target_mob() == M)
			return W
	return null

/// TRUE when at least one watch is active.
/datum/discord_activity/proc/has_watchers()
	return watches && watches.len > 0

/// Ends play on watch W with an optional reason delivered on its next frame.
/datum/discord_activity/proc/close_watch(datum/discord_watch/W, reason = null)
	if (!W)
		return
	W.playing = FALSE
	W.walk_dir = 0
	W.ended = reason
	W.loops = list()
	W.last_area = null
	close_all_windows(W)

// --- Virtual Window Registry -----------------------------------------------

/// Opens a classic HTML window (parsing window= and size=WxH from options) for watch W.
/datum/discord_activity/proc/open_classic_window(datum/discord_watch/W, html, options = null, owner_ref = null)
	if (!W)
		return FALSE
	var/list/opts = params2list("[options]")
	var/window_id = opts["window"]
	if (!istext(window_id) || !length(window_id))
		window_id = "window"
	if (isnull(html))
		return W.close_page(window_id)
	html = "[html]"
	var/list/size = splittext("[opts["size"]]", "x")
	var/width = size.len >= 1 ? text2num(size[1]) : null
	var/height = size.len >= 2 ? text2num(size[2]) : null
	var/static/regex/title_rx = regex(@"<title>([\s\S]*?)</title>", "i")
	var/title = null
	if (title_rx.Find(html))
		var/static/regex/tags_rx = regex(@"<[^>]*>", "g")
		title = trimtext(html_decode(tags_rx.Replace(title_rx.group[1], "")))
	if (W.open_page(window_id, title, width, height, html, FALSE, null, owner_ref))
		W.busy = TRUE
		return TRUE
	return FALSE

/// Opens a modern/TGUI virtual window with initial JSON data payload for watch W.
/datum/discord_activity/proc/open_modern_window(datum/discord_watch/W, window_id, title, width, height, html, initial_data = null, datum/ui_obj = null, owner_ref = null)
	if (!W || !istext(window_id) || !length(window_id))
		return FALSE
	if (ui_obj)
		LAZYINITLIST(W.modern_uis)
		W.modern_uis[window_id] = ui_obj
	if (W.open_page(window_id, title, width, height, html, TRUE, initial_data, owner_ref))
		W.busy = TRUE
		return TRUE
	return FALSE

/// Pushes a new data payload to an open modern/TGUI virtual window.
/datum/discord_activity/proc/update_window_data(datum/discord_watch/W, window_id, data)
	if (!W)
		return FALSE
	if (W.update_page_data(window_id, data))
		W.busy = TRUE
		return TRUE
	return FALSE

/// Queues a JS function call (fn_name(payload)) for sandboxed iframe window_id on watch W.
/datum/discord_activity/proc/push_window_call(datum/discord_watch/W, window_id, fn_name, payload = null)
	if (!W)
		return FALSE
	return W.push_window_call(window_id, fn_name, payload)

/// Returns the active radio_music lease dictionary for W/M, or null when silent.
/datum/discord_activity/proc/radio_music_for(datum/discord_watch/W, mob/M)
	return (W && islist(W.radio_music)) ? W.radio_music : null

/// Closes a virtual window on watch W.
/datum/discord_activity/proc/close_window(datum/discord_watch/W, window_id)
	if (!W)
		return FALSE
	if (W.close_page(window_id))
		W.busy = TRUE
		return TRUE
	return FALSE

/// Closes all virtual windows held on watch W.
/datum/discord_activity/proc/close_all_windows(datum/discord_watch/W)
	if (!W)
		return
	if (W.modern_uis)
		W.modern_uis.Cut()
	if (W.pages && W.pages.len)
		W.pages.Cut()
		W.serial++

// --- The page with side tabs --------------------------------------------------

/// How the page with side tabs looks for M: list("tabs" = list(list("id" = "bag", "name" = "Bag", "icon" = list(icon file, state)))), and if the game wants
/// "theme" = list("--wood" = "#2a231b") and "channels" = list(list(name, list(classes of chat lines))). Null leaves the page with its own tabs.
/// While W.panel isn't null the tabs show what the character holds and wears, so collect_hud_objects() can leave that out.
/datum/discord_activity/proc/page_frame(datum/discord_watch/W, mob/M)
	return null

/// What tab panel shows of M, as a list of blocks that public/frame.js draws. Asked for only while that tab is open.
/// Pictures of things are the numbers of W.dump.app_index(), and W.menu_id() names them for clicks.
/datum/discord_activity/proc/page_panel(datum/discord_watch/W, mob/M, panel)
	return null

/// M chose value for part on a tab, such as where to aim or a slot to dress. Runs with usr = M.
/datum/discord_activity/proc/page_act(datum/discord_watch/W, mob/M, part, value)
	return FALSE

/// The dances M can choose: list("groups" = list(list(name, note, list(dances))), "joints" = numbers of /datum/limb_joints, "masks" = a mask set), or for one
/// of them list("steps" = list(list(beats, how it eases, way to face or 0, pose))). Null when there are none.
/datum/discord_activity/proc/page_dances(datum/discord_watch/W, mob/M, name)
	return null

/// The place M is in, in words, from what M can see: list("id" = what tells it from other places, "name" = "The mill", "text" = "...", "note" = "It is dark.",
/// "details" = list(names to look closer at), "ways" = list(list(key, "north oak door"))). A way that leads up or down says so in its name.
/// Null when there is nothing to say, and FALSE where one place goes over into the next, such as in a doorway, to stay with the last.
/// Asked for after each step, and every few seconds for one who stands still.
/datum/discord_activity/proc/page_place(datum/discord_watch/W, mob/M)
	return null

/// Starts M's walk to the way with this key. The page sends it, so the game looks it up among the place's ways now. Returns TRUE when it began.
/datum/discord_activity/proc/page_way(datum/discord_watch/W, mob/M, key)
	return FALSE

/// Reads M the detail of the place with this name. Returns TRUE when there is one.
/datum/discord_activity/proc/page_detail(datum/discord_watch/W, mob/M, name)
	return FALSE

/// The land M is in, for the page's map of the ground M has seen: list("id" = what tells it from every other land and from this one in another round, "storey" = 0,
/// "name" = "Gaia", "who" = what tells M from the player's other characters). The page keeps that map on the player's own device, so "who" must not
/// say who they are to others. Null where there is nothing to keep a map of, such as aboard something that moves.
/datum/discord_activity/proc/page_land(datum/discord_watch/W, mob/M)
	return null

/// The tiles M makes out now, without those too dark to see. known: tile -> what page_ground() said, for those the page has already.
/datum/discord_activity/proc/page_sight(datum/discord_watch/W, mob/M, list/known)
	. = list()
	for (var/turf/T in view(view_span(W), M))
		. += T

/// What tile T is for somebody who walks on M's storey: "." ground, "#" something in the way, "+" a door, "<" a way to another storey, or null to leave it off the map.
/datum/discord_activity/proc/page_ground(datum/discord_watch/W, mob/M, turf/T)
	return T.density ? "#" : "."

/// Starts M's walk to tile T on storey, on the way to a place far off. Returns TRUE when it began.
/datum/discord_activity/proc/walk_to_ground(datum/discord_watch/W, mob/M, turf/T, storey)
	return start_walk_to(W, M, T)

/// What happened to M since the player left, from what M can tell by looking at themselves and around: a list of plain sentences, or null when there is
/// nothing to say. Asked for once each time play begins, after on_play_start(). The story opens with them, and W.recap keeps them for a tab.
/datum/discord_activity/proc/page_recap(datum/discord_watch/W, mob/M)
	return null

/// Why M would come to harm if the player left now, as a plain sentence, or null where leaving is as safe as it usually is.
/// The page asks once more before it lets go of a character in danger, and doesn't ask at any other time.
/datum/discord_activity/proc/page_risk(datum/discord_watch/W, mob/M)
	return null

/// Tells W what happened to M while nobody played them.
/datum/discord_activity/proc/tell_recap(datum/discord_watch/W, mob/M)
	var/list/since = page_recap(W, M)
	if (!length(since))
		return
	W.recap = since
	for (var/line in since)
		W.push_line("<span class='notice'>[html_encode(line)]</span>")

/// Something two people do together, that the page shows beside the tabs while it goes on (core/modules/trade/trade_table.dm).
/datum/page_table

/// What M sees of it, or null when it is over for them. The page draws it with public/trade.js.
/datum/page_table/proc/page_view(datum/discord_activity/page, datum/discord_watch/W, mob/M)
	return null

/// Takes what M did there. Returns TRUE when it was done.
/datum/page_table/proc/page_input(datum/discord_watch/W, mob/M, list/row)
	return FALSE

/// A thing as the page's boxes take it: list(number, appearance, name, how many, held).
/datum/discord_activity/proc/page_item(datum/discord_watch/W, atom/movable/thing)
	return list(W.menu_id(thing), W.dump.app_index(thing, thing.appearance), thing.name, 1, 0)

/// Takes what the page's own controls send: the open tab, the width of the view and choices on a tab. Returns null for any other input.
/datum/discord_activity/proc/page_input(datum/discord_watch/W, mob/M, list/row)
	switch (row["do"])
		if ("panel")
			W.open_side_tab(row["panel"])
			return TRUE
		if ("trade")
			if (!W.table || QDELETED(W.table))
				return FALSE
			W.panel_due = 0
			W.busy = TRUE
			return W.table.page_input(W, M, row) ? TRUE : FALSE
		if ("wide")
			W.widen(text2num("[row["on"]]") ? TRUE : FALSE)
			return TRUE
		if ("set")
			var/part = row["part"]
			var/value = row["value"]
			if (!istext(part) || !length(part) || !(isnull(value) || istext(value) || isnum(value)) || !can_act(W, M))
				return FALSE
			var/old_usr = usr
			usr = M
			switch (part)
				if ("way")
					. = istext(value) && page_way(W, M, value) ? TRUE : FALSE
				if ("detail")
					. = istext(value) && page_detail(W, M, value) ? TRUE : FALSE
				else
					. = page_act(W, M, part, value) ? TRUE : FALSE
			usr = old_usr
			W.panel_due = 0
			W.busy = TRUE
			return .
	return null

/// Opens tab id, "" for none. Null is the page without side tabs.
/datum/discord_watch/proc/open_side_tab(id)
	var/was_plain = isnull(panel)
	panel = istext(id) ? copytext(id, 1, 33) : null
	if (was_plain != isnull(panel))
		busy = TRUE // the HUD changes with it
	frame_told = null
	panel_told = null
	panel_due = 0
	place_told = null
	beings_told = null
	place_due = 0
	ground_told = null
	ground_land = null
	ground_due = 0
	risk_told = null
	risk_due = 0
	table_told = null

/// Goes over to the wide view or back.
/datum/discord_watch/proc/widen(on)
	if (wide == on)
		return
	wide = on
	whole = TRUE
	next_whole = 0

/// How far W sees to each side.
/datum/discord_activity/proc/reach_across(datum/discord_watch/W)
	return W?.wide ? max(view_radius, wide_radius) : view_radius

/// What view() takes for all W shows.
/datum/discord_activity/proc/view_span(datum/discord_watch/W)
	var/across = reach_across(W)
	return across == view_radius ? view_radius : "[across * 2 + 1]x[view_radius * 2 + 1]"

/// Adds what is new of the side tabs to state. Returns TRUE when something was.
/datum/discord_activity/proc/add_page_news(datum/discord_watch/W, mob/M, list/state)
	if (isnull(W.panel) || world.time < W.panel_due)
		return FALSE
	W.panel_due = world.time + DISCORD_ACTIVITY_PANEL
	var/list/frame = page_frame(W, M) || list("tabs" = list())
	var/now = json_encode(frame)
	if (now != W.frame_told)
		W.frame_told = now
		state["frame"] = frame
		. = TRUE
	if (add_place_news(W, M, state))
		. = TRUE
	if (add_ground_news(W, M, state))
		. = TRUE
	if (world.time >= W.risk_due)
		W.risk_due = world.time + DISCORD_ACTIVITY_PLACE
		var/risk = page_risk(W, M) || ""
		if (risk != (W.risk_told || ""))
			W.risk_told = risk
			state["risk"] = risk
			. = TRUE
	if (W.table || W.table_told)
		var/list/view = W.table && !QDELETED(W.table) ? W.table.page_view(src, W, M) : null
		if (!view)
			W.table = null
		var/seen = view ? json_encode(view) : null
		if (seen != W.table_told)
			W.table_told = seen
			state["trade"] = view || list()
			. = TRUE
	if (!length(W.panel))
		return
	var/list/blocks = page_panel(W, M, W.panel)
	now = json_encode(blocks)
	if (now != W.panel_told)
		W.panel_told = now
		state["panel"] = list("id" = W.panel, "blocks" = blocks || list())
		. = TRUE

/// Adds the place M is in and who is in sight to state, where they are others than the page knows. Returns TRUE when something was.
/datum/discord_activity/proc/add_place_news(datum/discord_watch/W, mob/M, list/state)
	var/turf/here = get_step(M, 0)
	if (here != W.place_seen_from || world.time >= W.place_due)
		W.place_seen_from = here
		W.place_due = world.time + DISCORD_ACTIVITY_PLACE
		var/list/place = page_place(W, M)
		if (isnull(place) || islist(place))
			var/now = json_encode(place)
			if (now != W.place_told)
				W.place_told = now
				W.place_due = world.time + 5 // the ways on may come from things that the page is only now shown
				W.next_whole = 0 // somebody who opens their eyes or steps indoors sees all of it at once
				state["place"] = place || list()
				. = TRUE
	var/list/beings = list()
	for (var/mob/other in W.near) // only what the page is shown
		if (other != M && mob_stat_value(other) < 2)
			beings += W.near[other]
	var/told = json_encode(beings)
	if (told != W.beings_told)
		W.beings_told = told
		state["beings"] = beings
		. = TRUE

/// Adds the ground M sees that the page's map doesn't have yet to state. Returns TRUE when there was some.
/datum/discord_activity/proc/add_ground_news(datum/discord_watch/W, mob/M, list/state)
	var/turf/here = get_step(M, 0)
	var/again = world.time >= W.ground_due
	var/list/land = here ? page_land(W, M) : null
	var/land_now = land ? json_encode(land) : null
	if (here == W.ground_seen_from && land_now == W.ground_land && !again)
		return FALSE
	W.ground_seen_from = here
	if (land_now != W.ground_land || length(W.ground_told) > DISCORD_ACTIVITY_GROUND)
		if (land_now != W.ground_land)
			state["ground"] = land || list()
			. = TRUE
		W.ground_land = land_now
		W.ground_told = null
	if (!land)
		return
	if (again)
		W.ground_due = world.time + DISCORD_ACTIVITY_GROUND_AGAIN
	LAZYINITLIST(W.ground_told)
	var/list/told = W.ground_told
	var/list/new_ground = list()
	for (var/turf/T as anything in page_sight(W, M, told))
		if (told[T] && !again)
			continue
		var/kind = page_ground(W, M, T)
		if (!kind || told[T] == kind)
			continue
		told[T] = kind
		new_ground += "[T.x],[T.y][kind]"
	if (new_ground.len)
		land["seen"] = jointext(new_ground, "")
		state["ground"] = land
		. = TRUE

// --- Frame & News Builders -------------------------------------------------

/// Builds the incremental play news dictionary for W, or null when unchanged.
/datum/discord_activity/proc/build_play_news(datum/discord_watch/W, mob/M)
	if (!W.playing)
		return null
	var/list/open_out = list()
	for (var/wid in W.pages)
		open_out += wid
	var/list/music = radio_music_for(W, M)
	var/list/state = list(
		"stat" = mob_stat_value(M),
		"waking" = waking_seconds(W, M),
		"throwing" = is_mob_throwing(M) ? 1 : 0,
		"on" = switched_on_keys(W, M),
		"status" = status_snapshot(W, M),
		"stat_lines" = stat_lines_for(W, M),
		"keybindings" = keybindings_for(W, M),
		"loops" = W.loops,
		"asks" = W.asks,
		"open" = open_out,
		"doing" = list(W.orders, is_occupied(W, M) ? 1 : 0),
	)
	if (islist(music) && music.len)
		state["radio_music"] = music
	var/list/presses = offered_presses(W, M)
	if (islist(presses))
		state["presses"] = presses
	var/now = json_encode(state)
	if (!add_page_news(W, M, state) && W.told == W.serial && W.told_state == now)
		return null
	W.told_state = now
	if (W.told < W.serial)
		var/list/new_lines = list()
		for (var/list/line in W.lines)
			if (line[1] > W.told)
				new_lines += list(line[2])
		if (new_lines.len)
			state["lines"] = new_lines
		var/list/new_sounds = W.sounds_since(W.told)
		if (new_sounds.len)
			state["sounds"] = new_sounds
		var/list/new_links = W.links_since(W.told)
		if (new_links.len)
			state["links"] = new_links
		var/list/new_pages = list()
		var/list/new_data = list()
		for (var/wid in W.pages)
			var/list/page = W.pages[wid]
			if (page[1] > W.told)
				new_pages[wid] = list(
					"title" = page[2],
					"width" = page[3],
					"height" = page[4],
					"html" = page[5],
					"modern" = page[6],
				)
			if (page[8] > W.told && !isnull(page[7]))
				new_data[wid] = page[7]
		if (new_pages.len)
			state["pages"] = new_pages
		if (new_data.len)
			state["data"] = new_data
		if (W.window_calls && W.window_calls.len)
			var/list/new_calls = list()
			for (var/list/call_row in W.window_calls)
				if (call_row[1] > W.told)
					var/cwid = call_row[2]
					if (!new_calls[cwid])
						new_calls[cwid] = list()
					new_calls[cwid] += list(list(call_row[3], call_row[4]))
			if (new_calls.len)
				state["calls"] = new_calls
			W.window_calls.Cut()
		var/list/new_pictures = list()
		for (var/pname in W.pictures)
			var/list/pic = W.pictures[pname]
			if (pic[1] > W.told)
				new_pictures[pname] = list(pic[2], pic[3])
		if (new_pictures.len)
			state["pictures"] = new_pictures
		W.told = W.serial
	return state

/// Builds the next JSON delta frame for watch W, or returns null when nothing changed.
/datum/discord_activity/proc/build_watch_frame(datum/discord_watch/W)
	if (!W)
		return null
	if (W.needs_reset())
		W.start_over()
	var/mob/M = W.target_mob()
	if (!M)
		var/lobby = build_lobby_frame(W)
		if (istext(lobby))
			return lobby
		return null
	var/datum/discord_appearance_table/D = W.dump
	var/first = !D.sent_appearances
	if (W.busy)
		W.next_whole = 0
	var/turf/center = get_step(M, 0)
	var/cx = center ? center.x : 1
	var/cy = center ? center.y : 1
	var/across = reach_across(W)
	var/x1 = max(1, cx - across)
	var/y1 = max(1, cy - view_radius)
	var/x2 = min(world.maxx, cx + across)
	var/y2 = min(world.maxy, cy + view_radius)
	var/z = center ? center.z : 1
	var/see = M.see_invisible

	if (W.names_z != z || W.turf_names_told.len > 2000)
		W.turf_names_told = alist()
		W.new_turf_names = list()
		W.names_z = z

	var/me_id = W.register_thing(M)
	var/me_id_key = "[me_id]"
	var/me_name = "[M.name]"
	if (W.names_told[me_id_key] != me_name)
		W.names_told[me_id_key] = me_name
		W.new_names[me_id_key] = me_name

	var/list/hidden = center ? hidden_atoms(W, M, center, see) : null
	var/list/tiles = force_whole_scan(W, M, center) ? null : W.lively_tiles(M, center, see, view_span(W))
	W.whole = !tiles
	var/list/numbers = W.near || alist()
	var/list/next_near = W.whole ? alist() : numbers
	var/list/view_cells = alist()
	var/list/new_mob_tiles = alist()
	var/list/areas = alist()
	var/list/giving = W.whole ? alist() : null
	var/use_area = include_area_appearance()
	if (center)
		var/list/scan = tiles || block(locate(x1, y1, z), locate(x2, y2, z))
		for (var/turf/T as anything in scan)
			if (!isturf(T) || T.z != z)
				continue
			var/tkey = "[T.x],[T.y]"
			var/tname = "[T.name]"
			if (W.turf_names_told[tkey] != tname)
				W.turf_names_told[tkey] = tname
				W.new_turf_names[tkey] = tname
			prepare_atom(T)
			var/area_app = 0
			if (use_area && isarea(T.loc))
				var/area/AR = T.loc
				area_app = areas[AR]
				if (!area_app)
					area_app = D.app_index(AR, AR.appearance)
					areas[AR] = area_app
			var/t_app = D.app_index(T, T.appearance)
			var/list/row = list(T.x, T.y, area_app, t_app)
			for (var/atom/movable/AM as anything in T.contents) // any storey: filtered by is_blocked_atom() below
				if (is_blocked_atom(AM, see, hidden))
					continue
				prepare_atom(AM)
				var/no_slide = atom_step_slide(W, AM)
				var/obj_app = D.app_index(AM, AM.appearance, no_slide)
				if (!obj_app)
					continue
				var/tid = numbers[AM] || W.register_thing(AM)
				next_near[AM] = tid
				if (tid <= W.shown_at.len)
					W.shown_at[tid] = W.frame_seq
				var/id_key = "[tid]"
				var/aname = "[AM.name]"
				if (W.names_told[id_key] != aname)
					W.names_told[id_key] = aname
					W.new_names[id_key] = aname
				if (ismob(AM))
					new_mob_tiles[T] = TRUE
				if (giving)
					note_particles(W, AM, tid, giving)
				var/glide = atom_glide_ds(W, AM, M)
				row += list(obj_app, AM.step_x || 0, AM.step_y || 0, tid, glide)
			view_cells[T] = row
	W.near = next_near
	W.mob_tiles = new_mob_tiles
	if (W.whole)
		W.next_whole = world.time + whole_interval
		W.stood = center
		W.saw = see

	var/list/planes = plane_masters(W, M)
	var/new_masters = !(planes ~= W.masters)
	W.masters = planes

	var/list/out = list(
		"region" = list(x1, y1, x2, y2, z),
		"center" = list(cx, cy),
		"see_invisible" = see,
		"me" = me_id,
		"name" = mob_display_name(M),
		"in_game" = M.client ? 1 : 0,
		"asleep" = is_mob_asleep(M) ? 1 : 0,
		"playing" = W.playing ? 1 : 0,
	)
	if (W.wide)
		out["cols"] = across * 2 + 1
	var/head_json = json_encode(out)
	var/changed = first || new_masters || head_json != W.last_head
	W.last_head = head_json

	var/list/new_cells = list()
	var/list/old_cells = W.cells
	for (var/turf/T as anything in view_cells)
		if (!(view_cells[T] ~= old_cells[T]))
			new_cells += list(view_cells[T])
			if (W.whole && !new_mob_tiles[T])
				W.next_whole = 0
	var/list/gone = list()
	if (W.whole)
		W.cells = view_cells
		for (var/turf/T as anything in old_cells)
			if (!view_cells[T])
				gone += "[T.x],[T.y]"
	else
		for (var/turf/T as anything in view_cells)
			old_cells[T] = view_cells[T]
	if (new_cells.len || gone.len)
		changed = TRUE

	if (W.playing && !first && !W.busy && !W.whole)
		for (var/tid in W.hud_things)
			if (tid <= W.shown_at.len)
				W.shown_at[tid] = W.frame_seq
	else if (W.playing)
		W.busy = FALSE
		var/list/screen_rows = list()
		var/list/next_hud = alist()
		var/list/old_hud = W.near_hud || alist()
		W.hud_things = list()
		for (var/atom/movable/S as anything in collect_hud_objects(W, M))
			if (!S || !S.screen_loc || S.invisibility > see)
				continue
			prepare_atom(S)
			var/s_app = D.app_index(S, S.appearance)
			if (!s_app)
				continue
			var/sid = old_hud[S] || W.register_thing(S)
			next_hud[S] = sid
			if (sid <= W.shown_at.len)
				W.shown_at[sid] = W.frame_seq
			W.hud_things += sid
			screen_rows += list(list(s_app, "[S.screen_loc]", sid, "[S.name]"))
		W.near_hud = next_hud
		var/screen_json = json_encode(screen_rows)
		if (screen_json != W.last_screen)
			W.last_screen = screen_json
			changed = TRUE
			out["screen"] = screen_rows
	else
		W.last_screen = null
		W.near_hud = null
		W.busy = FALSE

	var/list/news = build_play_news(W, M)
	if (news)
		changed = TRUE
		out["play"] = news
	if (W.ended && !W.playing)
		changed = TRUE
		out["ended"] = W.ended
		W.ended = null
	if (W.new_names.len)
		changed = TRUE
		out["names"] = W.new_names
		W.new_names = list()
	if (W.new_turf_names.len)
		changed = TRUE
		out["turf_names"] = W.new_turf_names
		W.new_turf_names = list()
	if (extra_frame_fields(W, M, out, new_cells))
		changed = TRUE
	if (add_movements(W, out, giving))
		changed = TRUE

	if (!changed)
		return null

	out["plane_masters"] = planes
	out["cells"] = new_cells
	out["gone"] = gone
	out["delta"] = 1
	out["flat"] = 1
	out["icon_size"] = world.icon_size
	out["map_format"] = world.map_format
	out["reset"] = first ? 1 : 0
	out["appearances"] = D.unsent_appearances()
	out["icons"] = D.unsent_icons()
	D.mark_sent()
	return json_encode(out)

// --- Menus, Commands & Inputs ----------------------------------------------

/datum/discord_activity/proc/build_menu_things(datum/discord_watch/W, mob/M, list/req)
	var/list/things = list()
	var/atom/target = W.resolve_thing(text2num("[req["id"]]"))
	var/turf/T = target ? get_step(target, 0) : null
	var/nx = text2num("[req["x"]]")
	var/ny = text2num("[req["y"]]")
	if (!T && isnum(nx) && isnum(ny))
		var/turf/center = get_step(M, 0)
		if (center)
			T = locate(round(nx), round(ny), center.z)
	var/list/candidates = list()
	if (T && (!target || isturf(target) || isturf(target.loc)))
		if (target && !isturf(target))
			candidates += target
		for (var/atom/movable/AM in T.contents) // any storey: filtered by is_blocked_atom() below
			if (AM == target || is_blocked_atom(AM, M.see_invisible, null))
				continue
			candidates += AM
		candidates += T
	else if (target)
		candidates += target
	if (!(M in candidates) && (!target || get_step(M, 0) == T))
		candidates += M
	for (var/atom/A in candidates)
		if (things.len >= DISCORD_ACTIVITY_MENU)
			break
		if (ismovable(A))
			var/atom/movable/AM = A
			if (AM.screen_loc && !AM.loc) // a part of the HUD: what somebody holds or wears has a place on it too
				continue
		var/list/commands = atom_menu_commands(W, M, A)
		commands += verbs_of(W, M, A)
		var/list/entry = list(
			"id" = isturf(A) ? 0 : W.menu_id(A),
			"x" = A.x,
			"y" = A.y,
			"name" = (A == M) ? "[A.name] (you)" : "[A.name]",
			"commands" = commands,
		)
		if (A == target)
			entry["here"] = 1
		if (A == M)
			entry["me"] = 1
		things += list(entry)
	return things

/datum/discord_activity/proc/build_commands(datum/discord_watch/W, mob/M)
	var/list/tabs = session_commands(W, M)
	if (islist(M.verbs))
		for (var/P in M.verbs)
			if (!is_safe_verb(M, M, P))
				continue
			var/id = discord_activity_verb_id(P)
			if (!id)
				continue
			var/tab = P:category || "Commands"
			LAZYINITLIST(tabs[tab])
			tabs[tab][id] = P:name
	var/list/items = list()
	for (var/atom/I in carried_objects(M))
		var/list/offered = verbs_of(W, M, I)
		if (!offered.len)
			continue
		var/item_id = W.menu_id(I)
		for (var/vid in offered)
			items += list(list(
				"id" = item_id,
				"item" = "[I.name]",
				"verb" = vid,
				"name" = offered[vid],
				"label" = "[I.name]: [offered[vid]]",
			))
			if (items.len >= DISCORD_ACTIVITY_MENU * 2)
				return list("tabs" = tabs, "items" = items)
	return list("tabs" = tabs, "items" = items)

/datum/discord_activity/proc/resolve_input_target(datum/discord_watch/W, mob/M, tid, tx, ty)
	var/atom/A = W.resolve_thing(text2num("[tid]"))
	if (A)
		return A
	var/turf/center = get_step(M, 0)
	var/nx = text2num("[tx]")
	var/ny = text2num("[ty]")
	if (center && isnum(nx) && isnum(ny))
		var/turf/T = locate(round(nx), round(ny), center.z)
		if (T && get_dist(center, T) <= reach_across(W) + 1)
			return T
	return null

/// Does one input of the player, and answers at once where it takes time: a click that starts work must not hold
/// up the page's request, nor the step or click that would break the work off.
/datum/discord_activity/proc/start_play_input(datum/discord_watch/W, mob/M, list/row)
	set waitfor = FALSE
	. = TRUE
	. = apply_play_input(W, M, row)

/datum/discord_activity/proc/apply_play_input(datum/discord_watch/W, mob/M, list/row)
	if (!M || QDELETED(M))
		return FALSE
	. = page_input(W, M, row)
	if (!isnull(.))
		return
	. = FALSE
	var/verb_do = row["do"]
	switch (verb_do)
		if ("walk")
			var/d = text2num("[row["dir"]]") || 0
			if (d && !can_walk(W, M, d))
				W.walk_dir = 0
				return FALSE
			return W.steer(d, src, text2num("[row["steps"]]") || 0)
		if ("say")
			return handle_say(W, M, row["text"])
		if ("emote")
			return handle_emote(W, M, row["text"])
		if ("answer")
			return W.submit_answer(row["ask"], row["value"])
		if ("close")
			return handle_window_close(W, M, row["window"])
		if ("link")
			return handle_window_link(W, M, row["window"], row["href"])
		if ("click", "double")
			if (!can_act(W, M))
				return FALSE
			var/atom/A = resolve_input_target(W, M, row["id"], row["x"], row["y"])
			if (!A)
				return FALSE
			if (verb_do == "click" && discord_activity_plain_click(row) && click_walks(W, M, A))
				return start_walk_to(W, M, A)
			var/params = discord_activity_click_params(row)
			var/old_usr = usr
			usr = M
			if (verb_do == "click")
				A.Click(isturf(A) ? A : A.loc, "mapwindow.map", params)
			else
				A.DblClick(isturf(A) ? A : A.loc, "mapwindow.map", params)
			usr = old_usr
			W.busy = TRUE
			return TRUE
		if ("walkto")
			if (!can_act(W, M))
				return FALSE
			var/atom/goal = resolve_input_target(W, M, row["id"], row["x"], row["y"])
			if (isturf(goal) && isnum(row["storey"]))
				return walk_to_ground(W, M, goal, round(row["storey"]))
			return goal ? start_walk_to(W, M, goal) : FALSE
		if ("drag")
			if (!can_act(W, M))
				return FALSE
			var/atom/A = resolve_input_target(W, M, row["id"], row["x"], row["y"])
			var/atom/over = resolve_input_target(W, M, row["to"], row["tx"], row["ty"])
			if (!A || !over || A == over)
				return FALSE
			var/params = discord_activity_click_params(row)
			var/old_usr = usr
			usr = M
			A.MouseDrop(over, isturf(A) ? A : A.loc, isturf(over) ? over : over.loc, "mapwindow.map", "mapwindow.map", params)
			usr = old_usr
			W.busy = TRUE
			return TRUE
		if ("press")
			var/old_usr = usr
			usr = M
			. = handle_press(W, M, row["key"])
			usr = old_usr
			W.busy = TRUE
			return .
		if ("verb")
			var/refusal = command_refusal(W, M, row)
			if (refusal)
				if (istext(refusal))
					W.push_line(refusal)
				return FALSE
			var/old_usr = usr
			usr = M
			. = handle_verb(W, M, row)
			usr = old_usr
			W.busy = TRUE
			return .
	return FALSE

// --- Direct Entrypoints ----------------------------------------------------

/// Handles a discord_watch request directly without requiring /datum/agent_api.
/datum/discord_activity/proc/handle_watch(datum/A, list/req)
	reap_idle_watches()
	var/discord_id = extract_discord_id(req)
	var/has_watch = !isnull(req["watch"])
	var/watch_id = has_watch ? text2num("[req["watch"]]") : 0
	var/part = max(1, round(text2num("[req["part"]]") || 1))
	var/rate = current_rate()
	if (part > 1)
		if (!has_watch)
			fail("watch_gone", "That watch has ended.")
		var/datum/discord_watch/PW = get_watch(discord_id, watch_id)
		var/req_frame = text2num("[req["frame"]]")
		if (!PW || !PW.last_text || (req_frame && req_frame != PW.frame_seq))
			fail("watch_gone", "That frame was replaced.")
		PW.last_seen = world.time
		var/list/chunk = PW.chunk_frame(PW.last_text, part, part_chars, rate)
		if (!chunk)
			fail("bad_args", "frame part out of range")
		return chunk

	var/datum/discord_watch/W = has_watch ? get_watch(discord_id, watch_id) : null
	if (has_watch && !W)
		fail("watch_gone", "That watch has ended.")
	var/refused = check_watch_access(A, discord_id, req, W)
	if (refused)
		if (W)
			on_watch_reaped(W)
			watches -= discord_id
		fail("refused", refused)
	var/mob/M = null
	if (has_watch)
		if (!validate_watch_target(W, req))
			fail("watch_gone", "That watch has ended.")
		M = W.target_mob()
	else
		M = resolve_watch_mob(A, discord_id, req)
		var/linked_ckey = resolve_discord_ckey(discord_id)
		if (!linked_ckey && M)
			linked_ckey = M.ckey
		W = get_or_create_watch(discord_id, linked_ckey, M, 0, FALSE, req)
	W.last_seen = world.time
	W.frame_seq++
	on_before_frame(W, M, req)
	var/encoded = build_watch_frame(W)
	if (!encoded)
		return list("watch" = W.id, "same" = TRUE, "rate" = rate)
	if (length(encoded) > max_frame_bytes)
		W.start_over()
		W.told = 0 // what this frame told never arrived
		fail("too_large", "That view is too large to send.")
	W.last_text = encoded
	return W.chunk_frame(encoded, 1, part_chars, rate)

/// Handles a discord_play request directly without requiring /datum/agent_api.
/datum/discord_activity/proc/handle_play(datum/A, list/req)
	var/list/pre = handle_play_pre_op(A, req)
	if (islist(pre))
		return pre
	var/discord_id = extract_discord_id(req)
	var/watch_id = text2num("[req["watch"]]")
	var/op = req["op"]
	if (!watch_id)
		fail("watch_gone", "Watch session ended.")
	var/datum/discord_watch/W = get_watch(discord_id, watch_id)
	var/mob/M = W?.target_mob()
	if (!W || !M || QDELETED(M))
		fail("watch_gone", "Watch session ended.")
	if (M.client)
		W.playing = FALSE
		W.walk_dir = 0
		fail("refused", "You are currently connected in DreamSeeker with this character.")
	var/refused = check_play_access(A, W, M, req)
	if (refused)
		fail("refused", refused)
	W.last_seen = world.time

	switch (op)
		if ("start")
			W.playing = TRUE
			W.ended = null
			W.told = 0
			W.busy = TRUE
			W.last_screen = null
			on_play_start(A, W, M, req)
			tell_recap(W, W.target_mob() || M)
			return list("ok" = TRUE, "playing" = 1)
		if ("stop")
			W.playing = FALSE
			W.walk_dir = 0
			W.loops = list()
			W.last_area = null
			W.last_screen = null
			W.busy = TRUE
			on_play_stop(A, W, M, req)
			return list("ok" = TRUE, "playing" = 0)
		if ("voice_attach")
#ifdef CORE_HAS_DISCORD_VOICE
			if (!W.playing)
				fail("not_playing", "Press Play before attaching voice chat.")
			var/vkey = req["key"]
			var/vage = text2num("[req["age"]]") == 1 ? TRUE : FALSE
			if (!discord_voice().valid_key(vkey))
				fail("invalid_args", "Malformed voice key.")
			if (!vage)
				fail("refused", "Discord minimum age confirmation is required for voice chat.")
			var/vckey = voice_account_ckey(W, M)
			if (!discord_voice().attach_mob(M, vckey, vkey, TRUE))
				fail("refused", "Could not attach voice chat for this character.")
			return list("ok" = TRUE, "voice" = 1)
#else
			fail("unconfigured", "Voice chat is not enabled on this world.")
#endif
		if ("voice_detach")
#ifdef CORE_HAS_DISCORD_VOICE
			discord_voice().detach_mob(M)
#endif
			return list("ok" = TRUE, "voice" = 0)
		if ("commands")
			return build_commands(W, M)
		if ("carried")
			return page_carried(W, M) || list("hands" = list(0, 0), "things" = list())
		if ("dances")
			return page_dances(W, M, istext(req["name"]) ? req["name"] : null) || list("groups" = list())
		if ("menu")
			var/list/menu = list("things" = build_menu_things(W, M, req))
			var/atom/over = W.playing ? resolve_input_target(W, M, req["id"], req["x"], req["y"]) : null
			if (over && offers_walk_to(W, M, over))
				menu["walk"] = 1
			return menu
		if ("input")
			if (!W.playing)
				fail("refused", "Press Play before sending inputs.")
			var/list/inputs = req["inputs"]
			if (!islist(inputs) || !inputs.len || inputs.len > max_inputs)
				fail("bad_args", "inputs must be 1 to [max_inputs] items")
			var/applied = 0
			for (var/list/row in inputs)
				if (!islist(row))
					continue
#ifdef CORE_HAS_DISCORD_VOICE
				var/vdo = row["do"]
				if (vdo == "voice_talk" || vdo == "voice_team" || vdo == "voice_radio")
					var/vaction = vdo == "voice_talk" ? "talk" : (vdo == "voice_team" ? "team_talk" : "radio_talk")
					if (discord_voice().set_mob_holding(M, vaction, text2num("[row["held"]]") ? TRUE : FALSE))
						applied++
					continue
#endif
				if (start_play_input(W, M, row))
					applied++
			W.busy = TRUE
			W.panel_due = 0
			. = list("ok" = TRUE, "applied" = applied, "done" = inputs.len)
			if (req["wait"])
				.["order"] = ++W.orders
			return
	var/list/custom = on_play_op(A, W, M, op, req)
	if (islist(custom))
		return custom
	fail("invalid_args", "Unsupported discord_play op.")

// ---------------------------------------------------------------------------
// Agent API actions (opt-in only)

#ifdef CORE_HAS_AGENT_API
#ifdef CORE_DISCORD_ACTIVITY_ACTIONS
/datum/agent_action/discord_watch
	name = "discord_watch"
	scope = "discord_watch"
	reads_only = TRUE

/datum/agent_action/discord_watch/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	return discord_activity().handle_watch(A, req)

/datum/agent_action/discord_play
	name = "discord_play"
	scope = "discord_play"
	reads_only = FALSE

/datum/agent_action/discord_play/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	return discord_activity().handle_play(A, req)
#endif
#endif

#undef DISCORD_ACTIVITY_RADIUS
#undef DISCORD_ACTIVITY_WIDE
#undef DISCORD_ACTIVITY_PANEL
#undef DISCORD_ACTIVITY_PLACE
#undef DISCORD_ACTIVITY_PART
#undef DISCORD_ACTIVITY_MAX_BYTES
#undef DISCORD_ACTIVITY_MAX_PARTS
#undef DISCORD_ACTIVITY_MAX_ICONS
#undef DISCORD_ACTIVITY_MAX_APPEARANCES
#undef DISCORD_ACTIVITY_MAX_THINGS
#undef DISCORD_ACTIVITY_MAX_ICON_BYTES
#undef DISCORD_ACTIVITY_OVERLAY_DEPTH
#undef DISCORD_ACTIVITY_RECENT
#undef DISCORD_ACTIVITY_MENU_GRACE
#undef DISCORD_ACTIVITY_RATE
#undef DISCORD_ACTIVITY_RATE_BUSY
#undef DISCORD_ACTIVITY_IDLE
#undef DISCORD_ACTIVITY_SWEEP
#undef DISCORD_ACTIVITY_WHOLE
#undef DISCORD_ACTIVITY_FLICKS
#undef DISCORD_ACTIVITY_FLICK_AGE
#undef DISCORD_ACTIVITY_SAMPLES
#undef DISCORD_ACTIVITY_HOLD
#undef DISCORD_ACTIVITY_STRIDE
#undef DISCORD_ACTIVITY_STUCK
#undef DISCORD_ACTIVITY_LINES
#undef DISCORD_ACTIVITY_LINE_LEN
#undef DISCORD_ACTIVITY_SOUNDS
#undef DISCORD_ACTIVITY_SOUND_AGE
#undef DISCORD_ACTIVITY_MENU
#undef DISCORD_ACTIVITY_ANSWER
#undef DISCORD_ACTIVITY_WINDOWS
#undef DISCORD_ACTIVITY_HTML
#undef DISCORD_ACTIVITY_INPUTS
#undef DISCORD_ACTIVITY_REF
#ifdef _DISCORD_ACTIVITY_UNDEF_PROC_REF
#undef PROC_REF
#undef _DISCORD_ACTIVITY_UNDEF_PROC_REF
#endif
#ifdef _DISCORD_ACTIVITY_UNDEF_QDELETED
#undef QDELETED
#undef _DISCORD_ACTIVITY_UNDEF_QDELETED
#endif
#ifdef _DISCORD_ACTIVITY_UNDEF_LAZYINITLIST
#undef LAZYINITLIST
#undef _DISCORD_ACTIVITY_UNDEF_LAZYINITLIST
#endif
