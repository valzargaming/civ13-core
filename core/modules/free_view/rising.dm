// Multi-storey climb/lift transitions and camera elevation tweening for 2.5D views.
//
// Keeps pictures, layers, and ground planes in smooth motion while mobs, pulled objects,
// or the viewer traverse stairs, ladders, or lifts between storeys. Games plug in their
// climb datum through fv_mob_climb_now() and fv_climb_* accessors so zero game climb
// types live in core.
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/rising.dm.

#define CORE_HAS_FREE_VIEW_RISING 1

// ---------------------------------------------------------------------------
// Virtual climb-datum adapter hooks (overridden by games with multi-storey climbs)

/// Returns the active climb datum on movable A, or null when not climbing.
/datum/free_view/proc/fv_mob_climb_now(atom/movable/A)
	return null

/// Returns the total duration (deciseconds) of climb datum C.
/datum/free_view/proc/fv_climb_time(datum/C)
	return 0

/// Returns the storey the climber is standing on in climb C.
/datum/free_view/proc/fv_climb_stands_on(datum/C)
	return 0

/// Returns the storey the camera views from during climb C.
/datum/free_view/proc/fv_climb_seen_from(datum/C)
	return 0

/// Returns remaining vertical pixel offset for the camera at later deciseconds into climb C.
/datum/free_view/proc/fv_climb_view_left(datum/C, later)
	return 0

/// Returns list(lag_x, lag_y, lag_up) (plus optional lift flat offsets) at later deciseconds.
/datum/free_view/proc/fv_climb_at(datum/C, later)
	return list(0, 0, 0)

/// Returns the first waypoint lag list(lag_x, lag_y) of climb C for screen-space slides.
/datum/free_view/proc/fv_climb_first_lag(datum/C)
	return list(0, 0)

/// Returns remaining step durations for climb C; pass include_end TRUE for final layer settle.
/datum/free_view/proc/fv_climb_steps(datum/C, include_end = FALSE)
	return list()

/// Returns the layer delta for climb C at elapsed deciseconds while turning.
/datum/free_view/proc/fv_climb_order_storey(datum/C, elapsed)
	return 0

/// Returns list(delta_first, delta_second, split_time) for stair climb ordering while still.
/datum/free_view/proc/fv_climb_order_ends(datum/C, along, east, north)
	return list(0, 0, 0)

/// Returns the starting turf of climb C, or null for vertical lifts staying on one tile.
/datum/free_view/proc/fv_climb_start_turf(datum/C)
	return null

/// Applies game-specific cross-storey fade animation to image I during climb C.
/datum/free_view/proc/fv_climb_apply_fade(image/I, datum/C)
	return

// ---------------------------------------------------------------------------
// Core /datum/free_view rising hook overrides

/datum/free_view/fv_atom_climbing(atom/A)
	return istype(A, /atom/movable) && !!fv_mob_climb_now(A)

/datum/free_view/fv_atom_climb(atom/movable/A)
	return fv_mob_climb_now(A)

/datum/free_view/fv_view_climb()
	return owner && owner.eye == owner.mob && ismob(owner.mob) && owner.view_squash != 1 ? fv_mob_climb_now(owner.mob) : null

/datum/free_view/fv_view_rise(datum/C, later)
	return fv_climb_view_left(C, later) + (max(0, fv_climb_stands_on(C)) - view_storey) * TILT_STOREY

/datum/free_view/fv_own_storey()
	var/datum/C = fv_view_climb()
	return max(0, C ? fv_climb_seen_from(C) : (owner && owner.mob ? fv_storey_of(owner.mob) : 0))

/datum/free_view/fv_climb_slide(datum/C)
	var/list/first = fv_climb_first_lag(C)
	return free_view_screen_offset(first[1], first[2], quarter) + list(fv_climb_started(C), fv_climb_time(C), C)

/datum/free_view/fv_climb_slide_off(datum/C, later)
	var/list/lag = fv_climb_at(C, later)
	return free_view_screen_offset(lag[1], lag[2], quarter)

/datum/free_view/fv_climb_slide_steps(datum/C)
	return fv_climb_steps(C, FALSE)

/datum/free_view/fv_view_climbs(datum/C)
	climb_drawn = C
	view_storey = max(0, fv_climb_seen_from(C))
	raised_from = null
	straight_angles = null
	straight_eye = straight_middle()
	var/list/angles = leg_angles(TRUE)
	run_planes(angles, leg_each(angles))
	straight_angles = null

/datum/free_view/fv_climb_along(atom/movable/A, list/angles, each)
	var/shape = way_drawn(A, TRUE) ? fv_solid_shape(A) : 0
	if (shape)
		var/list/fresh = list()
		var/list/gone = list()
		solid_look(A, shape, sides_seen(), solids, angles, each, list(), fresh, gone, FALSE)
		if (gone.len && owner)
			owner.images -= gone
		if (fresh.len && owner)
			owner.images += fresh
	else if (shown[A] && shown[A][FREE_PIC_STANDS])
		raise_picture(A, shown[A], angles, each, list())

/datum/free_view/fv_run_climbing(image/I, list/matrices, list/angles, each, datum/C)
	var/list/layers = null
	var/own = I.layer
	var/started = fv_climb_started(C)
	if (matrices.len == 1)
		each = fv_climb_steps(C, TRUE)
		layers = climb_layers(I, C, each)
	else
		layers = order_layers(I, angles, each)
		if (layers)
			own = layers[layers.len]
		if (I.plane == tilt_plane)
			if (!layers)
				layers = list()
				for (var/k = 1 to matrices.len)
					layers += I.layer
			for (var/k = 1 to layers.len)
				layers[k] += fv_climb_order_storey(C, world.time - started + free_view_step_at(each, k - 1))
	var/list/lags = list()
	for (var/k = 1 to (matrices.len == 1 ? length(each) + 1 : matrices.len))
		lags += list(fv_climb_at(C, free_view_step_at(each, k - 1)))
	free_view_run(I, risen_matrices(I, matrices, angles, lags), each, null, null, layers)
	if (I.layer != own)
		if (!climb_ends)
			climb_ends = list()
		climb_ends[I] = list(I.layer, own, C)
	fv_climb_fade(I, C)

/datum/free_view/fv_climb_end_take(image/I)
	if (!climb_ends)
		return
	var/list/end = climb_ends[I]
	climb_ends -= I
	if (!climb_ends.len)
		climb_ends = null
	if (end && I.layer == end[1])
		I.layer = end[2]

/datum/free_view/fv_climb_ends_sweep()
	if (!climb_ends)
		return
	for (var/image/I as anything in climb_ends.Copy())
		var/list/rec = climb_ends ? climb_ends[I] : null
		if (!rec)
			continue
		var/datum/C = rec[3]
		if (!C || world.time > fv_climb_started(C) + fv_climb_time(C))
			fv_climb_end_take(I)

/// Shifts picture matrices across each climb lag waypoint (straight-plane or rotated-plane).
/datum/free_view/proc/risen_matrices(image/I, list/matrices, list/angles, list/lags)
	var/list/grounds = straight_grounds(angles)
	var/on_straight = straight && I.plane == tilt_plane
	var/list/ends = on_straight ? straight_matrices(I, matrices, grounds, 0, null) : matrices
	. = list()
	for (var/k = 1 to lags.len)
		var/n = min(k, ends.len)
		var/list/lag = lags[k]
		var/matrix/G = grounds[n]
		var/up = lag[3] * tip_of(n)
		var/matrix/at = matrix(ends[n])
		if (on_straight)
			var/list/off = free_view_screen_offset(lag[1], lag[2], quarter)
			at.Translate((G.a - 1) * off[1] + G.b * off[2], G.d * off[1] + (G.e - 1) * off[2] + up)
			if (lag.len > 3)
				at.Translate(-G.b * lag[5], -lag[4] - (G.e - 1) * lag[5])
		else
			var/whole = G.a * G.e - G.b * G.d
			if (whole)
				at.Translate(-G.b * up / whole, G.a * up / whole - (lag.len > 3 ? lag[4] : 0))
		. += at

/// Computes per-step climb ordering layers for image I while the view is stationary.
/datum/free_view/proc/climb_layers(image/I, datum/C, list/steps)
	var/turf/T = map_turn_atom_turf(I.loc)
	if (I.plane != tilt_plane || !T)
		return null
	var/started = fv_climb_started(C)
	var/dur = fv_climb_time(C)
	var/turf/start_t = fv_climb_start_turf(C)
	if (!start_t)
		if (!fv_climb_order_storey(C, dur))
			return null
		. = list()
		for (var/k = 1 to steps.len + 1)
			var/moment = world.time - started + free_view_step_at(steps, k - 1)
			. += I.layer + (moment > dur + 0.01 ? 0 : fv_climb_order_storey(C, moment))
		return
	var/east = sin(depth_bearing)
	var/north = cos(depth_bearing)
	var/list/ends = fv_climb_order_ends(C, (T.x - start_t.x) * east + (T.y - start_t.y) * north, -east, -north)
	. = list()
	for (var/k = 1 to steps.len + 1)
		var/when = world.time - started + free_view_step_at(steps, k - 1)
		if (when > dur + 0.01)
			. += I.layer
		else
			. += I.layer + ends[when > ends[3] + 0.01 ? 2 : 1]

/datum/free_view/fv_climb_fade(image/I, datum/C)
	fv_climb_apply_fade(I, C)
