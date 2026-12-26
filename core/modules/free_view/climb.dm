// 3D stairs, ramps, ladders, and raised floor decks for 2.5D tilted views.
//
// Builds multi-tread stairs, sloped ramp wedges, upright ladders, and raised floor
// platforms from each structure's own sprite, and lifts actors/objects standing on
// them via fv_on_climb().
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/climb.dm.
// Zero game types, zero hardcoded .dmi literals, selective-include safe.

#define CORE_HAS_FREE_VIEW_CLIMB 1

#define CLIMB_TREADS 6 // stair steps sliced per tile
#define CLIMB_LOW 12 // rise in pixels for stairs not leading to an upper floor
#define CLIMB_LADDER_OVER 5 // pixels a ladder extends above the upper floor
#define CLIMB_TRIM 2 // pixels of front trim laid over a raised deck edge
#define CLIMB_RUN 8 // max tiles scanned along one continuous stair/ramp flight

// ---------------------------------------------------------------------------
// Pure climb sprite-slicing helpers

/// Normalizes any direction to one of the four cardinals (defaults SOUTH).
/proc/tilt_way(dir)
	return dir & (dir - 1) ? dir & (NORTH | SOUTH) : (dir || SOUTH)

/// Returns TRUE when atom A's icon_state indicates drawn steps/ramps rather than rungs.
/proc/tilt_steps_drawn(atom/A)
	var/static/list/drawn = null
	if (!drawn)
		drawn = list()
	. = drawn[A.icon_state]
	if (isnull(.))
		. = (findtext(A.icon_state, "stairs") || findtext(A.icon_state, "ramp")) ? TRUE : FALSE
		drawn[A.icon_state] = .

var/global/list/tilt_climb_cache = null // lazy: sliced stair/ramp/wedge icons

/// Extracts rows first..last of state facing way (falling back to SOUTH) scaled to 32x32.
/proc/tilt_climb_art(from, state, first = 1, last = 32, way = NORTH)
	if (!tilt_climb_cache)
		tilt_climb_cache = list()
	var/key = "\ref[from]|[state]|[first]|[last]|[way]"
	. = tilt_climb_cache[key]
	if (.)
		return
	var/icon/I = icon(from, state, tilt_art(from, state, way) ? way : SOUTH, 1)
	if (first != 1 || last != 32)
		I.Crop(1, first, 32, last)
		I.Scale(32, 32)
	tilt_climb_cache[key] = I
	return I

/// Returns a lower-right triangular wedge icon (from tiles_ic "white") for ramp sides.
/proc/tilt_wedge(tiles_ic = null)
	if (!tiles_ic)
		tiles_ic = core_hooks().free_view_tiles_icon()
	if (!tiles_ic)
		return null
	if (!tilt_climb_cache)
		tilt_climb_cache = list()
	var/key = "wedge|\ref[tiles_ic]"
	. = tilt_climb_cache[key]
	if (.)
		return
	var/icon/I = icon(tiles_ic, "white")
	for (var/x = 1 to 31)
		I.DrawBox(null, x, x + 1, x, 32)
	tilt_climb_cache[key] = I
	return I

// ---------------------------------------------------------------------------
// Virtual game hooks for stairs/ramps/decks on /datum/free_view

/// Returns TRUE when turf T holds another segment belonging to the same flight as A.
/datum/free_view/proc/fv_climb_flight_match(turf/T, atom/A)
	if (!T)
		return FALSE
	var/a_storey = fv_storey_of(A)
	for (var/obj/O in T) // any storey
		if (O.loc == T && O.type == A.type && O.dir == A.dir && fv_storey_of(O) == a_storey)
			return TRUE
	return FALSE

/// Returns TRUE when the flight containing A leads up to an upper floor/z-level on turf beyond.
/datum/free_view/proc/fv_climb_leads_up(atom/A, turf/beyond)
	return FALSE

/// Returns TRUE when neighbor atom O can join side-by-side with climb atom A.
/datum/free_view/proc/fv_climb_join_match(atom/O, atom/A)
	return O.type == A.type

/// Returns the flat top board icon_state of a CLIMB_FLOOR raised deck A.
/datum/free_view/proc/fv_climb_deck_top(atom/A)
	return A.icon_state

/// Returns the front-edge trim row height (0 if none) of a CLIMB_FLOOR raised deck A.
/datum/free_view/proc/fv_climb_deck_front(atom/A)
	return 0

// ---------------------------------------------------------------------------
// Core climb geometry and /datum/free_view overrides

/// Computes the climb record list(CLIMB_KIND, from, to, way, is_last) for a multi-tile flight.
/datum/free_view/proc/tilt_flight(atom/A, kind, sections = 0)
	var/way = tilt_way(A.dir)
	var/below = 0
	var/turf/T = get_step(A, turn(way, 180))
	while (below < CLIMB_RUN && fv_climb_flight_match(T, A))
		below++
		T = get_step(T, turn(way, 180))
	var/above = 0
	T = get_step(A, way)
	while (above < CLIMB_RUN && fv_climb_flight_match(T, A))
		above++
		T = get_step(T, way)
	var/tiles = max(sections, below + above + 1)
	var/rise = fv_climb_leads_up(A, T) ? TILT_STOREY : (sections ? TILT_STOREY * min(1, (below + above + 1) / sections) : CLIMB_LOW)
	if (sections && below + above + 1 < sections)
		rise = TILT_STOREY
	return list(kind, rise * below / tiles, rise * (below + 1) / tiles, way, !above)

/datum/free_view/fv_on_climb(atom/A)
	if (!climbs.len || !istype(A, /atom/movable))
		return 0
	var/atom/movable/M = A
	var/atom/S = climbs[M.loc]
	if (!S || S == M || S.loc != M.loc || fv_storey_of(S) != fv_storey_of(M))
		return 0
	var/list/climb = fv_tilt_climb(S)
	if (!climb || climb[CLIMB_KIND] == CLIMB_LADDER)
		return 0
	if (climb[CLIMB_KIND] == CLIMB_FLOOR)
		return climb[CLIMB_FROM]
	var/way = climb[CLIMB_WAY]
	var/along = way == NORTH ? M.step_y : way == SOUTH ? -M.step_y : way == EAST ? M.step_x : -M.step_x
	return round(climb[CLIMB_FROM] + (climb[CLIMB_TO] - climb[CLIMB_FROM]) * clamp(0.5 + along / 32, 0, 1), 1)

/datum/free_view/fv_climb_key(atom/A)
	var/list/climb = fv_tilt_climb(A)
	. = ",[climb ? jointext(climb, ",") : ""]"
	for (var/way in free_view_cardinals())
		. += climb_joined(A, climb, way) ? "1" : "0"

/// Returns TRUE when the tile in direction way continues climb at the same height.
/datum/free_view/proc/climb_joined(atom/A, list/climb, way)
	if (!climb)
		return FALSE
	var/turf/N = get_step(A, way)
	if (!N)
		return FALSE
	var/a_storey = fv_storey_of(A)
	for (var/obj/O in N) // any storey
		if (O == A || O.loc != N || !fv_climb_join_match(O, A) || fv_storey_of(O) != a_storey)
			continue
		var/list/other = fv_tilt_climb(O)
		if (other && other[CLIMB_KIND] == climb[CLIMB_KIND] && other[CLIMB_WAY] == climb[CLIMB_WAY] && (other[CLIMB_FROM] == climb[CLIMB_FROM] || way == climb[CLIMB_WAY] || way == turn(climb[CLIMB_WAY], 180)))
			return TRUE
	return FALSE

/datum/free_view/fv_climb_pieces(atom/A, list/climb, seen, lift, storey)
	. = list()
	if (!climb)
		return
	var/kind = climb[CLIMB_KIND]
	var/low = climb[CLIMB_FROM]
	var/high = climb[CLIMB_TO]
	var/list/dirs = free_view_cardinals()
	if (kind == CLIMB_FLOOR)
		var/boards = fv_climb_deck_top(A) || A.icon_state
		. += list(solid_piece(A, free_view_cut_icon(A.icon, boards, A.dir), "", null, flat_place(0, 0), lift + high, 0, storey, -1, 0, TRUE))
		var/plain = free_view_avg_colour(A, boards)
		var/deck_front = fv_climb_deck_front(A)
		for (var/side in dirs)
			if (climb_joined(A, climb, side))
				continue
			var/front = side == SOUTH ? deck_front : 0
			if (front)
				. += list(solid_piece(A, tilt_climb_art(A.icon, A.icon_state, front, front, SOUTH), "", null, flat_place(0, CLIMB_TRIM / 2 - 16, 1, CLIMB_TRIM / 32), lift + high, 0, storey, -0.9))
			if (!(seen & side))
				continue
			if (front)
				. += list(solid_piece(A, tilt_climb_art(A.icon, A.icon_state, front - high + 1, front, SOUTH), "", null, upright_place(0, -16, 1, 0), lift, high, storey, 0.09))
			else
				. += list(solid_white(A, plain, side, lift, high, storey, side & (EAST | WEST) ? 0.45 : 0.3))
		return
	var/way = climb[CLIMB_WAY]
	var/fx = way == EAST ? 1 : way == WEST ? -1 : 0
	var/fy = way == NORTH ? 1 : way == SOUTH ? -1 : 0
	var/rx = fy
	var/ry = -fx
	if (kind == CLIMB_LADDER)
		var/list/art = tilt_art(A.icon, A.icon_state, SOUTH)
		var/turned = seen & turn(way, 180) ? 1 : -1
		. += list(solid_piece(A, tilt_climb_art(A.icon, A.icon_state, art ? art[3] : 1, art ? art[4] : 32, SOUTH), "", null, upright_place(0, 0, rx * turned, ry * turned), lift, high + CLIMB_LADDER_OVER, storey, 0, 0, TRUE))
		return
	var/plain = free_view_avg_colour(A)
	var/back = turn(way, 180)
	var/list/sides = list()
	for (var/hand in list(1, -1))
		var/side = turn(way, -90 * hand)
		if ((seen & side) && !climb_joined(A, climb, side))
			sides += hand
	var/list/right = free_view_screen_offset(rx, ry, quarter)
	var/tic = fv_tiles_ic
	if (kind == CLIMB_SLOPE)
		var/list/far = free_view_screen_offset(fx, fy, quarter)
		. += list(solid_piece(A, tilt_climb_art(A.icon, A.icon_state), "", null, list(0, 0, right[1], far[1], right[2], far[2], TRUE), lift + (low + high) / 2, high - low, storey, 0, 0, TRUE))
		var/icon/wedge = tilt_wedge(tic)
		var/side_col = free_view_blend_rgb(plain, "#000000", 0.4)
		for (var/hand in sides)
			var/x = rx * 16 * hand
			var/y = ry * 16 * hand
			if (low)
				. += list(solid_piece(A, tic, "white", side_col, upright_place(x, y, fx, fy), lift, low, storey, 0.01))
			if (wedge)
				. += list(solid_piece(A, wedge, "", side_col, upright_place(x, y, fx, fy), lift + low, high - low, storey, 0.01))
	else
		var/deep = 32 / CLIMB_TREADS
		var/rows = 32 / CLIMB_TREADS
		var/side_col = free_view_blend_rgb(plain, "#000000", 0.4)
		for (var/i = 1 to CLIMB_TREADS)
			var/up = low + (high - low) * i / CLIMB_TREADS
			var/under = low + (high - low) * (i - 1) / CLIMB_TREADS
			var/mid = -16 + (i - 0.5) * deep
			var/icon/art = tilt_climb_art(A.icon, A.icon_state, round((i - 1) * rows, 1) + 1, round(i * rows, 1))
			var/list/far = free_view_screen_offset(fx * deep / 32, fy * deep / 32, quarter)
			var/order = ((seen & back) ? CLIMB_TREADS - i : i) * 0.02
			var/before = (seen & way) && i > CLIMB_TREADS / 2 ? 0.3 : 0
			. += list(solid_piece(A, art, "", null, free_view_screen_offset(fx * mid, fy * mid, quarter) + list(right[1], far[1], right[2], far[2]), lift + up, 0, storey, order, before, i == 1))
			if (seen & back)
				. += list(solid_piece(A, art, "", "#8c8c8c", upright_place(fx * (mid - deep / 2), fy * (mid - deep / 2), rx, ry), lift + under, up - under, storey, order + 0.005))
			for (var/hand in sides)
				. += list(solid_piece(A, tic, "white", side_col, upright_place(rx * 16 * hand + fx * mid, ry * 16 * hand + fy * mid, fx * deep / 32, fy * deep / 32), lift, up, storey, order + 0.01, before))
	if ((seen & way) && climb[CLIMB_LAST])
		. += list(solid_white(A, plain, way, lift, high, storey, 0.3, 0.3))

/// Builds a darkened solid white face along one side of tile A.
/datum/free_view/proc/solid_white(atom/A, colour, side, up, tall, storey, dark, rows = 0)
	var/x = side == EAST ? 1 : side == WEST ? -1 : 0
	var/y = side == NORTH ? 1 : side == SOUTH ? -1 : 0
	return solid_piece(A, fv_tiles_ic, "white", tilt_darken(colour, dark), upright_place(x * 16, y * 16, -y, x), up, tall, storey, 0.09, rows)

#undef CLIMB_TREADS
#undef CLIMB_LOW
#undef CLIMB_LADDER_OVER
#undef CLIMB_TRIM
#undef CLIMB_RUN
