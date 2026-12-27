// Moving-vehicle cabin carryover and leaning walls/solids for 2.5D tilted views.
//
// Transfers cached raised walls, upper decks, and roofs between turfs when a vehicle
// steps, rebuilds cabin walls across turns, and rotates raised/solid faces smoothly
// when a ship or craft leans on its heading.
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/carried.dm.
// Selective-include safe: zero game vehicle types, zero bare clients, zero /datum/side_view.

#define CORE_HAS_FREE_VIEW_CARRIED 1

// ---------------------------------------------------------------------------
// Virtual vehicle-deck adapter hooks on /datum/free_view

/// Seam overlap multiplier for joined leaning cabin wall faces (default 1.06).
/datum/free_view/proc/fv_seam_scale()
	return 1.06

/// Called after raised/scanned tile records move along goes (old_turf = new_turf).
/datum/free_view/proc/fv_on_carried(list/goes)
	return

/// Called when swing_raised() clears cached building/site levels on a vehicle turn.
/datum/free_view/proc/fv_on_swing_raised()
	return

// ---------------------------------------------------------------------------
// Standalone world helpers

/// Moves entries of associative list L from old turfs to new turfs mapped by goes.
/proc/free_view_take_along(list/L, list/goes)
	. = list()
	for (var/turf/S as anything in goes)
		if (!isnull(L[S]))
			.[goes[S]] = L[S]
	L -= goes

/// Notifies all tilted clients that vehicle tiles moved from list from to list onto.
/proc/free_view_carried(list/from, list/onto)
	for (var/client/C in core_hooks().free_view_clients())
		if (C.free_view && C.view_squash != 1)
			C.free_view.carried(from, onto)

/// Notifies all tilted clients that things in moved (atom = old_turf) stepped together.
/proc/free_view_carried_things(list/moved)
	var/list/active = core_hooks().free_view_clients()
	for (var/client/C in active)
		if (!C.free_view || C.view_squash == 1)
			continue
		var/list/onto = list()
		for (var/atom/movable/M in moved)
			var/turf/S = moved[M]
			if (istype(S) && isturf(M.loc) && M.loc != S && !onto[S])
				onto[S] = M.loc
		var/list/goes = list()
		for (var/turf/S in onto)
			goes += onto[S]
		free_view_carried(onto, goes)
		for (var/client/V in active)
			if (V.free_view && !V.free_view.straight)
				V.free_view.fv_rows_look(moved)
		return

/// Refreshes leaning walls and solid furniture across all tilted clients.
/proc/free_view_leaned()
	for (var/client/C in core_hooks().free_view_clients())
		var/datum/free_view/V = C.free_view
		if (V && C.view_squash != 1 && (V.leaning_tiles.len || V.solids.len))
			var/list/angles = V.leg_angles()
			var/each = V.leg_each(angles)
			V.fv_swings_done()
			V.fv_leaning_look(angles, each)
			if (V.solids.len)
				V.solid_leaned(angles, each)

// ---------------------------------------------------------------------------
// /datum/free_view carried and leaning implementation

/// Transfers cached raised tile records from turfs in from to corresponding turfs in onto.
/datum/free_view/proc/carried(list/from, list/onto)
	if (!fv_has_reader() || !scanned.len)
		return
	var/list/goes = list()
	var/turf/first = null
	for (var/i = 1 to from.len)
		var/turf/S = from[i]
		var/turf/D = onto[i]
		if (S && D && S != D && centre && S.z == centre.z)
			goes[S] = D
			first = first || S
	if (!first)
		return
	var/turf/at = goes[first]
	var/dx = at.x - first.x
	var/dy = at.y - first.y
	var/list/pieces = free_view_take_along(raised, goes)
	var/list/times = free_view_take_along(scanned, goes)
	var/list/read = free_view_take_along(sites, goes)
	var/list/stamped = free_view_take_along(stamps, goes)
	var/list/marked = free_view_take_along(marks, goes)
	var/list/turning = free_view_take_along(swing_tiles, goes)
	var/list/leaning = free_view_take_along(leaning_tiles, goes)
	var/list/gone = list()
	for (var/turf/S as anything in goes)
		var/turf/D = goes[S]
		if (raised[D])
			for (var/list/piece as anything in raised[D][2])
				gone += piece[1]
			raised -= D
		scanned -= D
		sites -= D
		stamps -= D
		marks -= D
	if (gone.len && owner)
		owner.images -= gone
	for (var/turf/D as anything in times)
		scanned[D] = times[D]
	for (var/turf/D as anything in read)
		sites[D] = read[D]
	for (var/turf/D as anything in stamped)
		stamps[D] = stamped[D]
	for (var/turf/D as anything in marked)
		marks[D] = marked[D]
	for (var/turf/D as anything in turning)
		swing_tiles[D] = turning[D]
	for (var/turf/D as anything in leaning)
		leaning_tiles[D] = leaning[D]
	for (var/turf/D as anything in pieces)
		raised[D] = pieces[D]
		for (var/list/piece as anything in pieces[D][2])
			var/turf/lit_by = piece[8]
			if (!lit_by)
				continue
			var/image/I = piece[1]
			if (isturf(I.loc))
				I.loc = D
			I.layer = tilt_layer(D, piece[6], piece[5]) + (leaning_tiles[D] && istype(I.loc, /atom/movable) ? fv_lean_layers(I.loc) : 0)
			piece[8] = locate(lit_by.x + dx, lit_by.y + dy, lit_by.z) || D
			if (tile_light(piece[8]) != piece[9])
				carried_light[piece[8]] = TRUE
	fv_on_carried(goes)
	if (straight)
		var/list/angles = leg_angles()
		var/each = leg_each(angles)
		for (var/turf/D as anything in pieces)
			for (var/list/piece as anything in pieces[D][2])
				run_raised(piece, angles, each, list())
				var/image/I = piece[1]
				var/atom/movable/A = istype(I.loc, /atom/movable) ? I.loc : null
				if (A && straight_since)
					straight_since -= A

/datum/free_view/fv_swing_raised(list/was_at, angle, time, steps, px, py)
	if (!owner || owner.view_squash == 1 || !fv_has_reader() || !raised.len)
		return
	var/list/hers = list()
	var/list/left = list()
	for (var/atom/movable/A as anything in was_at)
		if (!QDELETED(A) && isturf(A.loc))
			hers[A.loc] = TRUE
			left[was_at[A]] = TRUE
	var/list/gone = list()
	var/found = FALSE
	for (var/turf/T as anything in hers | left)
		if (raised[T])
			found = TRUE
			for (var/list/piece as anything in raised[T][2])
				gone += piece[1]
			raised -= T
		scanned -= T
		sites -= T
		swing_tiles -= T
		leaning_tiles -= T
	fv_on_swing_raised()
	if (!found)
		return
	owner.images -= gone
	straight_hold()
	for (var/turf/T as anything in hers)
		swing_tiles[T] = list(world.time, time, steps, angle, T.x - px, T.y - py)
	raised_from = null
	look_over()

/datum/free_view/fv_raised_place(side, joined = FALSE)
	. = ..(side, FALSE)
	if (joined)
		var/scale = fv_seam_scale()
		for (var/k = 3 to length(.))
			.[k] *= scale

/datum/free_view/fv_lean_layers(atom/movable/A)
	if (depth_trig_for != depth_bearing)
		depth_trig_for = depth_bearing
		depth_sin = sin(depth_bearing)
		depth_cos = cos(depth_bearing)
	return -((A.pixel_x + A.step_x) * depth_sin + (A.pixel_y + A.step_y) * depth_cos) / 32 * TILT_ROW

/datum/free_view/fv_run_leaning(list/piece, lean, list/angles, each)
	var/image/I = piece[1]
	var/list/place = fv_place_turned(fv_raised_place(piece[2], TRUE), lean)
	var/list/M = list()
	var/list/clear = list()
	for (var/k = 1 to angles.len)
		var/tip = tip_of(k)
		M += tilt_face_matrix(place, angles[k], squash_at(k), piece[3] * tip, piece[4] * max(tip, 0.01))
		var/visible = place.len > 4 || place[3] * cos(angles[k]) - place[4] * sin(angles[k]) > 0
		clear += visible ? 255 : 0
	I.layer = tilt_layer(map_turn_atom_turf(I.loc), piece[6], piece[5]) + fv_lean_layers(I.loc)
	run_shown(I, M, angles, each, clear, null, TRUE)

/datum/free_view/fv_leaning_look(list/angles, each)
	for (var/turf/T as anything in leaning_tiles)
		var/list/had = raised[T]
		var/atom/A = had ? fv_carrier(T) : null
		if (!A || A == T)
			leaning_tiles -= T
			continue
		var/lean = fv_tilt_lean(A)
		if (lean == leaning_tiles[T] || swing_tiles[T])
			continue
		leaning_tiles[T] = lean
		for (var/list/piece as anything in had[2])
			run_raised(piece, angles, each, list())

/// Updates solid pieces on leaning decks whose lean angle changed.
/datum/free_view/proc/solid_leaned(list/angles, each)
	for (var/atom/A as anything in solids)
		if (QDELETED(A))
			continue
		var/lean = fv_tilt_lean(A)
		for (var/list/piece as anything in solids[A][3])
			if (piece.len < 12 || piece[11] == lean)
				continue
			var/list/base_place = piece[12]
			var/list/place = lean ? fv_place_turned(base_place, lean) : base_place.Copy()
			piece[10] = place
			var/key
			if (place.len == 4)
				key = "[place[1]],[place[2]],[place[3]],[place[4]],[piece[3]],[piece[4]]"
			else if (place.len == 6)
				key = "[place[1]],[place[2]],[place[3]],[place[4]],[place[5]],[place[6]],[piece[3]],[piece[4]]"
			else
				key = "[place[1]],[place[2]],[place[3]],[place[4]],[place[5]],[place[6]],[place[7]],[piece[3]],[piece[4]]"
			piece[2] = key
			piece[11] = lean
			if (istype(piece[1], /image/free_view_picture))
				var/image/free_view_picture/FPI = piece[1]
				FPI.tilt_key = key
			run_raised(piece, angles, each, list())
