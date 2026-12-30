// Places across storeys and z-levels: where a thing is in three dimensions, what is above and below
// it, and whether something on one floor can reach or affect something on another.
//
// A place is a turf and a storey on it. Storeys stack inside a turf (storey_range(T), with a floor
// between two of them wherever storey_floor_between() says so); z-levels stack turfs (level_above()
// and level_below(), open where open_to_level_above() says so). Walking up from the top storey of a
// turf reaches the lowest storey of the turf above it, and down from the lowest storey the top one
// of the turf below, so one set of helpers covers storey maps, z-level maps and maps with both.
//
// A turf is the ground of every storey on it, so reach and connection checks pass for turfs; the
// game's building rules decide those. Connectors (stairs, ladders) belong to both their ends.
// The game answers the storey_* and level_* hooks on /datum/core_hooks. Ported from Civ13's storey
// connectors (code/modules/multiz/loft_storeys.dm) and generalised to z-levels.

#define PLACES_MAX_STEPS 32 // the most floors a vertical walk crosses
#define CORE_HAS_PLACES 1

/datum/place
	var/turf/turf = null
	var/storey = 0

/datum/place/New(turf/T, storey = 0)
	..()
	turf = T
	src.storey = storey

/// TRUE when other is the same storey of the same turf.
/datum/place/proc/equals(datum/place/other)
	return other && other.turf == turf && other.storey == storey

/// TRUE when other is on the same storey of the same z-level (any x and y).
/datum/place/proc/same_level(datum/place/other)
	return other && other.turf && turf && other.turf.z == turf.z && other.storey == storey

/// The turf A is on, or A when it is a turf; null when it is nowhere on the map.
/proc/turf_of(atom/A)
	return isarea(A) ? null : get_step(A, 0) // a held or stored thing counts at any depth

/// The thing A is held or stored by that stands on a turf (A itself when it does).
/proc/outermost_holder(atom/A)
	if (!istype(A, /atom/movable))
		return A
	var/atom/movable/M = A
	while (istype(M.loc, /atom/movable))
		M = M.loc
	return M

/// The storey A is on: a held or stored thing is on its holder's storey; a turf is storey 0.
/proc/storey_of(atom/A)
	var/atom/movable/M = outermost_holder(A)
	if (!istype(M) || !isturf(M.loc))
		return 0
	return core_hooks().storey_of(M)

/// Where A is, or null when it is nowhere on the map.
/proc/place_of(atom/A)
	var/turf/T = turf_of(A)
	if (!T)
		return null
	return new /datum/place(T, isturf(A) ? 0 : storey_of(A))

/// TRUE when A and B are on the same storey of the same z-level.
/proc/same_storey(atom/A, atom/B)
	var/turf/TA = turf_of(A)
	var/turf/TB = turf_of(B)
	if (!TA || !TB || TA.z != TB.z)
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.storeys_in_use())
		return TRUE
	var/atom/movable/MA = outermost_holder(A)
	var/sa = (istype(MA) && isturf(MA.loc)) ? hooks.storey_of(MA) : 0
	var/atom/movable/MB = outermost_holder(B)
	var/sb = (istype(MB) && isturf(MB.loc)) ? hooks.storey_of(MB) : 0
	return sa == sb

// Tile lookups on one storey. locate() and for-in over a turf see every storey on it, so a bed in
// the loft above or a body in the cellar below would answer for the tile beside someone. These ask
// about one storey; tools/storeys/check_storey_lookups.py flags lookups that don't. While
// storeys_in_use() is FALSE they cost the same as the plain lookup.

/// TRUE while anything may be off the ground storey. A game whose world can be flat for a whole
/// round overrides it with a cheap test (it has made no storey pieces yet), so lookups stay free.
/datum/core_hooks/proc/storeys_in_use()
	return TRUE

/// TRUE while anything in this world may be off the ground storey.
/proc/storeys_in_use()
	return core_hooks().storeys_in_use()

/// TRUE when T has more than the ground storey.
/proc/turf_has_storeys(turf/T)
	if (!T)
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.storeys_in_use())
		return FALSE
	var/list/range = hooks.storey_range(T)
	return length(range) == 2 && (range[1] || range[2])

/// The first thing of type on T on who's storey (storey_of(who)), or null.
/proc/storey_locate(type, turf/T, atom/who)
	if (!T)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.storeys_in_use())
		return locate(type) in T // any storey: there is only the ground
	var/atom/movable/M = outermost_holder(who)
	return storey_locate_at(type, T, (istype(M) && isturf(M.loc)) ? hooks.storey_of(M) : 0)

/// The first thing of type on T on storey (0: the ground storey), or null.
/proc/storey_locate_at(type, turf/T, storey = 0)
	if (!T)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	if (!isturf(T) || !hooks.storeys_in_use())
		return locate(type) in T // any storey: there is only the ground
	for (var/atom/movable/A in T) // any storey: the storey is checked below
		if (istype(A, type) && !QDELETED(A) && hooks.storey_of(A) == storey)
			return A
	return null

/// What stands on T on who's storey, for a for-in loop over a tile (T itself while no storeys are in use).
/proc/storey_contents(turf/T, atom/who)
	if (!T)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.storeys_in_use())
		return T
	var/atom/movable/M = outermost_holder(who)
	return storey_contents_at(T, (istype(M) && isturf(M.loc)) ? hooks.storey_of(M) : 0)

/// What stands on T on storey (0: the ground storey), T itself while no storeys are in use. T's own
/// storey_range() doesn't matter: from a loft the open ground beside it is empty, and what flies
/// over a one-storey tile isn't on its ground.
/proc/storey_contents_at(turf/T, storey = 0)
	if (!isturf(T))
		return T
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.storeys_in_use())
		return T
	. = list()
	for (var/atom/movable/A in T) // any storey: the storey is checked below
		if (hooks.storey_of(A) == storey)
			. += A

/// The turf stacked above T on the level above, or null.
/proc/turf_above(turf/T)
	var/z = T ? core_hooks().level_above(T.z) : null
	return z ? locate(T.x, T.y, z) : null

/// The turf stacked below T on the level below, or null.
/proc/turf_below(turf/T)
	var/z = T ? core_hooks().level_below(T.z) : null
	return z ? locate(T.x, T.y, z) : null

// ---------------------------------------------------------------------------
// Storeys within one turf

/// TRUE when nothing separates storey from storey + 1 on T.
/proc/storey_open_above(turf/T, storey = 0)
	return T && !core_hooks().storey_floor_between(T, storey)

/// TRUE when nothing separates storey from storey - 1 on T.
/proc/storey_open_below(turf/T, storey = 0)
	return storey_open_above(T, storey - 1)

/// TRUE when every floor between storeys low and high is open on T.
/proc/storey_column_open(turf/T, low, high)
	if (!T)
		return low >= high
	var/datum/core_hooks/hooks = core_hooks()
	for (var/s = low; s < high; s++)
		if (hooks.storey_floor_between(T, s))
			return FALSE
	return TRUE

// ---------------------------------------------------------------------------
// Walking up and down through storeys and levels

/// The place directly above storey on T: the next storey up, or the lowest storey of the turf above
/// once T has none higher. Null at the top of the world. Ignores floors; see place_open_above().
/proc/place_above(turf/T, storey = 0)
	if (!T)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	var/list/range = hooks.storey_range(T)
	if (storey < range[2])
		return new /datum/place(T, storey + 1)
	var/z = hooks.level_above(T.z)
	var/turf/up = z ? locate(T.x, T.y, z) : null
	if (!up)
		return null
	return new /datum/place(up, hooks.storey_range(up)[1])

/// The place directly below storey on T, or null at the bottom of the world.
/proc/place_below(turf/T, storey = 0)
	if (!T)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	var/list/range = hooks.storey_range(T)
	if (storey > range[1])
		return new /datum/place(T, storey - 1)
	var/z = hooks.level_below(T.z)
	var/turf/down = z ? locate(T.x, T.y, z) : null
	if (!down)
		return null
	return new /datum/place(down, hooks.storey_range(down)[2])

/// TRUE when things can pass from storey on T to the place above it.
/proc/place_open_above(turf/T, storey = 0)
	if (!T)
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	var/list/range = hooks.storey_range(T)
	if (storey < range[2])
		return !hooks.storey_floor_between(T, storey)
	var/z = hooks.level_above(T.z)
	return z && locate(T.x, T.y, z) && hooks.open_to_level_above(T)

/// TRUE when things can pass from storey on T to the place below it.
/proc/place_open_below(turf/T, storey = 0)
	if (!T)
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	var/list/range = hooks.storey_range(T)
	if (storey > range[1])
		return !hooks.storey_floor_between(T, storey - 1)
	var/dz = hooks.level_below(T.z)
	var/turf/down = dz ? locate(T.x, T.y, dz) : null
	if (!down)
		return FALSE
	var/uz = hooks.level_above(down.z)
	return uz && locate(down.x, down.y, uz) && hooks.open_to_level_above(down)

/// The open places above (steps > 0) or below (steps < 0) storey on T, nearest first, stopping at
/// the first floor. For things that rise or fall: smoke, a blast, a dropped stone, a climber's view.
/proc/vertical_path(turf/T, storey, steps)
	. = list()
	if (!T)
		return
	var/up = steps > 0
	steps = min(abs(steps), PLACES_MAX_STEPS)
	var/datum/core_hooks/hooks = core_hooks()
	for (var/i in 1 to steps)
		var/list/range = hooks.storey_range(T)
		if (up)
			if (storey < range[2])
				if (hooks.storey_floor_between(T, storey))
					break
				storey++
			else
				var/uz = hooks.level_above(T.z)
				var/turf/next_t = uz ? locate(T.x, T.y, uz) : null
				if (!next_t || !hooks.open_to_level_above(T))
					break
				T = next_t
				storey = hooks.storey_range(T)[1]
		else
			if (storey > range[1])
				if (hooks.storey_floor_between(T, storey - 1))
					break
				storey--
			else
				var/dz = hooks.level_below(T.z)
				var/turf/next_t = dz ? locate(T.x, T.y, dz) : null
				if (!next_t)
					break
				var/uz = hooks.level_above(next_t.z)
				if (!uz || !locate(next_t.x, next_t.y, uz) || !hooks.open_to_level_above(next_t))
					break
				T = next_t
				storey = hooks.storey_range(T)[2]
		. += new /datum/place(T, storey)

// ---------------------------------------------------------------------------
// Reach and effects between floors

/// TRUE when A or B belongs to the floors on both of its ends as far as the other is concerned. The
/// game's storey_connector() is also given the other thing, for one that only someone in the right
/// place reaches from its far side (a trapdoor, from the stairs under it).
/proc/joins_storeys(atom/A, atom/B)
	var/datum/core_hooks/hooks = core_hooks()
	return hooks.storey_connector(A, B) || hooks.storey_connector(B, A)

/// TRUE when A and B are on different floors (storeys or z-levels) and neither belongs to both, so
/// neither can reach the other. Turfs are the ground of every storey.
/proc/storey_out_of_reach(atom/A, atom/B)
	if (A == B || !istype(A, /atom) || !istype(B, /atom) || isturf(A) || isturf(B) || isarea(A) || isarea(B))
		return FALSE
	return !same_storey(A, B) && !joins_storeys(A, B)

/// TRUE when A can reach B: within one tile on the same z-level and on a floor it can reach.
/proc/in_reach(atom/A, atom/B)
	var/turf/TA = turf_of(A)
	var/turf/TB = turf_of(B)
	if (!TA || !TB || TA.z != TB.z || get_dist(TA, TB) > 1)
		return FALSE
	return !storey_out_of_reach(A, B)

/// Scalar vertical-column reach check: avoids transient /datum/place and list allocations.
/proc/_column_reaches_at(turf/origin_t, origin_s, target_z, target_s, datum/core_hooks/hooks)
	if (!origin_t || !hooks)
		return FALSE
	var/turf/T = origin_t
	var/s = origin_s
	for (var/i in 1 to PLACES_MAX_STEPS)
		var/list/range = hooks.storey_range(T)
		if (s < range[2])
			if (hooks.storey_floor_between(T, s))
				break
			s++
		else
			var/uz = hooks.level_above(T.z)
			var/turf/next_t = uz ? locate(T.x, T.y, uz) : null
			if (!next_t || !hooks.open_to_level_above(T))
				break
			T = next_t
			s = hooks.storey_range(T)[1]
		if (T.z == target_z && s == target_s)
			return TRUE
	T = origin_t
	s = origin_s
	for (var/i in 1 to PLACES_MAX_STEPS)
		var/list/range = hooks.storey_range(T)
		if (s > range[1])
			if (hooks.storey_floor_between(T, s - 1))
				break
			s--
		else
			var/dz = hooks.level_below(T.z)
			var/turf/next_t = dz ? locate(T.x, T.y, dz) : null
			if (!next_t)
				break
			var/uz = hooks.level_above(next_t.z)
			if (!uz || !locate(next_t.x, next_t.y, uz) || !hooks.open_to_level_above(next_t))
				break
			T = next_t
			s = hooks.storey_range(T)[2]
		if (T.z == target_z && s == target_s)
			return TRUE
	return FALSE

/// TRUE when A and B are connected like neighbouring floors: the same floor, either is a connector,
/// or every floor between them is open where A or B stands (across storeys and stacked z-levels).
/// Distance is left to the caller.
/proc/places_connected(atom/A, atom/B)
	if (A == B || !istype(A, /atom) || !istype(B, /atom) || isarea(A) || isarea(B) || isturf(A) || isturf(B))
		return TRUE
	var/datum/core_hooks/hooks = core_hooks()
	if (hooks.storey_connector(A, B) || hooks.storey_connector(B, A))
		return TRUE
	var/turf/TA = turf_of(A)
	var/turf/TB = turf_of(B)
	if (!TA || !TB)
		return FALSE
	var/atom/movable/MA = outermost_holder(A)
	var/SA = (istype(MA) && isturf(MA.loc)) ? hooks.storey_of(MA) : 0
	var/atom/movable/MB = outermost_holder(B)
	var/SB = (istype(MB) && isturf(MB.loc)) ? hooks.storey_of(MB) : 0
	if (TA.z == TB.z && SA == SB)
		return TRUE
	// On one z-level only the floors between the two storeys matter, whether or not either tile has
	// storeys of its own: open air beside a loft joins the ground there to the loft.
	if (TA.z == TB.z)
		var/low = min(SA, SB)
		var/high = max(SA, SB)
		var/open_a = TRUE
		for (var/s = low; s < high; s++)
			if (hooks.storey_floor_between(TA, s))
				open_a = FALSE
				break
		if (open_a)
			return TRUE
		var/open_b = TRUE
		for (var/s = low; s < high; s++)
			if (hooks.storey_floor_between(TB, s))
				open_b = FALSE
				break
		if (open_b)
			return TRUE
	return _column_reaches_at(TA, SA, TB.z, SB, hooks) || _column_reaches_at(TB, SB, TA.z, SA, hooks)

/// TRUE when a floor stands between A and B with no connector: the inverse of places_connected().
/proc/places_blocked(atom/A, atom/B)
	return !places_connected(A, B)

/// TRUE when an open column at origin's x and y reaches target's floor.
/proc/column_reaches(datum/place/origin, datum/place/target)
	if (!origin || !target || !target.turf)
		return FALSE
	return _column_reaches_at(origin.turf, origin.storey, target.turf.z, target.storey, core_hooks())

/// Movables directly on turfs within range tiles of center on its own floor, plus those on the
/// floors within vertical steps above and below that are open to it at center's column: what an
/// effect there (a blast, a shout, a gas) can touch. Held and stored things are excluded.
/proc/places_in_range(atom/center, range, vertical = 0)
	. = list()
	var/turf/origin_t = turf_of(center)
	if (!origin_t)
		return
	var/datum/core_hooks/hooks = core_hooks()
	var/atom/movable/MC = outermost_holder(center)
	var/origin_s = (istype(MC) && isturf(MC.loc)) ? hooks.storey_of(MC) : 0
	for (var/atom/movable/M in range(range, origin_t)) // any storey: filtered by hooks.storey_of below
		if (isturf(M.loc) && hooks.storey_of(M) == origin_s)
			. += M
	if (!vertical)
		return
	var/list/floors = vertical_path(origin_t, origin_s, vertical)
	floors += vertical_path(origin_t, origin_s, -vertical)
	for (var/datum/place/P in floors)
		for (var/atom/movable/M in range(range, P.turf)) // any storey: filtered by hooks.storey_of below
			if (isturf(M.loc) && hooks.storey_of(M) == P.storey)
				. += M

#undef PLACES_MAX_STEPS
