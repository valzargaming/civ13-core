// Solid and cabin face rotation during vehicle turns on 2.5D tilted views.
//
// While a vehicle swings through a quarter turn, upright solid faces and cabin walls
// rotate about their foot while staying upright in screen space.
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/swinging.dm.
// Selective-include safe: relies only on free_view.dm, tilt.dm, solid.dm, order.dm, and built-ins.

#define CORE_HAS_FREE_VIEW_SWINGING 1

// ---------------------------------------------------------------------------
// Pure face rotation and lean extraction helpers

/// Rotates a solid/raised face placement list clockwise by degrees about the tile middle.
/proc/tilt_place_turned(list/place, degrees)
	var/c = cos(degrees)
	var/s = sin(degrees)
	. = place.Copy()
	.[1] = place[1] * c + place[2] * s
	.[2] = place[2] * c - place[1] * s
	if (place.len == 4)
		.[3] = place[3] * c + place[4] * s
		.[4] = place[4] * c - place[3] * s
		return
	.[3] = place[3] * c + place[5] * s
	.[4] = place[4] * c + place[6] * s
	.[5] = place[5] * c - place[3] * s
	.[6] = place[6] * c - place[4] * s

/// Returns TRUE when a face placement faces toward the viewer on ground turned off by off degrees.
/proc/tilt_faces_viewer(list/place, off)
	return place.len > 4 || place[3] * cos(off) - place[4] * sin(off) > 0

/// Returns the clockwise lean angle in degrees of movable A's rotation transform, or 0.
/proc/tilt_lean(atom/A)
	var/matrix/T = istype(A, /atom/movable) ? A.transform : null
	if (!T || (!T.b && !T.d))
		return 0
	if (abs(T.a - T.e) >= 0.001 || abs(T.b + T.d) >= 0.001 || T.c || T.f)
		return 0
	return arctan(T.a, T.b)

// ---------------------------------------------------------------------------
// /datum/free_view swinging overrides

/datum/free_view/fv_place_turned(list/place, lean)
	return tilt_place_turned(place, lean)

/datum/free_view/fv_tilt_lean(atom/A)
	return tilt_lean(A)

/// Starts swing animations on all solid pieces in things whose facing rotated.
/datum/free_view/fv_swing_solids(list/things, list/dirs, angle, time, steps)
	if (!owner || owner.view_squash == 1 || !solids.len || !dirs || !dirs.len)
		return
	var/list/matched = null
	for (var/atom/movable/A as anything in things)
		if (QDELETED(A) || !solids[A] || !dirs[A] || dirs[A] == A.dir)
			continue
		if (!matched)
			matched = list()
		matched += A
	if (!matched)
		return
	straight_hold()
	var/list/fresh = list()
	var/list/gone = list()
	var/list/angles = leg_angles()
	var/each = leg_each(angles)
	var/seen = sides_seen()
	for (var/atom/movable/A as anything in matched)
		swings[A] = list(world.time, time, steps, angle)
		solid_look(A, fv_solid_shape(A), seen, solids, angles, each, list(), fresh, gone, FALSE)
	if (gone.len)
		owner.images -= gone
	if (fresh.len)
		owner.images += fresh

/datum/free_view/fv_swings_done()
	var/now = world.time
	var/list/done_tiles = null
	for (var/turf/T as anything in swing_tiles)
		var/list/turned = swing_tiles[T]
		if (now >= turned[1] + turned[2])
			if (!done_tiles)
				done_tiles = list()
			done_tiles += T
	if (done_tiles)
		swing_tiles -= done_tiles
	var/list/done_swings = null
	for (var/atom/A as anything in swings)
		var/list/turned = swings[A]
		if (QDELETED(A) || now >= turned[1] + turned[2])
			if (!done_swings)
				done_swings = list()
			done_swings += A
	if (done_swings)
		swings -= done_swings

/datum/free_view/fv_run_swinging(list/piece, list/angles, each)
	var/image/I = piece[1]
	var/list/place
	var/list/turned
	var/base = null
	if (piece.len > 9)
		turned = swings[I.loc]
		place = piece[10]
	else
		var/turf/T = map_turn_atom_turf(I.loc)
		turned = T ? swing_tiles[T] : null
		if (turned)
			place = fv_raised_place(piece[2], TRUE)
			base = tilt_layer(T, piece[6], piece[5])
	if (!turned || tips || !owner)
		return FALSE
	var/elapsed = world.time - turned[1]
	var/left = turned[2] - elapsed
	if (left <= 0)
		return FALSE
	if (isnull(base))
		order_bring(I)
	var/list/moments = list(0)
	for (var/k = 1 to TILT_SWING_PARTS)
		moments += left * k / TILT_SWING_PARTS
	for (var/k = 1 to angles.len - 1)
		var/step_at = free_view_step_at(each, k)
		if (step_at > left)
			moments += step_at
	var/before = 0
	var/sq = owner.view_squash
	var/single_angle = angles.len == 1
	for (var/at in moments)
		if (at && at <= before)
			continue
		var/part = 0
		while (part < angles.len - 1 && free_view_step_at(each, part + 1) <= at)
			part++
		if (part < angles.len - 1)
			var/t0 = free_view_step_at(each, part)
			var/span = free_view_step_at(each, part + 1) - t0
			if (span > 0)
				part += (at - t0) / span
		var/k = min(round(part) + 1, angles.len)
		var/off = angles[k]
		if (k < angles.len)
			off += (angles[k + 1] - off) * (part - k + 1)
		var/back = turned[3] > 0 ? turned[4] * (1 - fv_turn_swing_done(elapsed + at, turned[2], turned[3]) / turned[3]) : 0
		var/list/now = tilt_place_turned(place, back)
		var/matrix/M = tilt_face_matrix(now, off, sq, piece[3], piece[4])
		if (!isnull(base))
			var/clear = tilt_faces_viewer(now, off) ? 255 : 0
			var/list/from = fv_turn_swing_offset(turned[5], turned[6], -back)
			var/high = base - (from[1] * (single_angle ? depth_sin : sin(quarter + off)) + from[2] * (single_angle ? depth_cos : cos(quarter + off))) * TILT_ROW
			if (!at)
				I.transform = M
				I.alpha = clear
				I.layer = high
			else if (!before)
				animate(I, transform = M, alpha = clear, layer = high, time = at)
			else
				animate(transform = M, alpha = clear, layer = high, time = at - before)
		else if (!at)
			I.transform = M
		else if (!before)
			animate(I, transform = M, time = at)
		else
			animate(transform = M, time = at - before)
		before = at
	return TRUE
