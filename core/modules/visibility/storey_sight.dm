// Game-neutral multi-storey invisibility band mapping and per-client blanking helpers.
//
// Storeys stacked inside one turf separate their rendering using BYOND's
// invisibility bands (30..99, skipping 60 for observers). A viewer on an upper
// or underground storey sees up to their own band, so lower storeys and ground
// atoms are hidden per client with empty override images (mouse_opacity = 0).

#define CORE_HAS_STOREY_SIGHT 1

#ifndef STOREY_FIRST_LEVEL
#define STOREY_FIRST_LEVEL 30
#endif
#ifndef STOREY_OBSERVER_LEVEL
#define STOREY_OBSERVER_LEVEL 60
#endif
#ifndef STOREY_LAST_LEVEL
#define STOREY_LAST_LEVEL 99
#endif

/// Returns the invisibility band for storey (0 for ground or out-of-range storeys).
/// Storeys 1..5 use 30..34, storeys -1..-2 use 35..36, higher/deeper storeys alternate from 37 up, skipping 60.
/proc/storey_hide_level(storey)
	if (!isnum(storey) || storey != round(storey) || !storey)
		return 0
	var/level
	if (storey > 0 && storey <= 5)
		level = STOREY_FIRST_LEVEL + storey - 1
	else if (storey < 0 && storey >= -2)
		level = 34 - storey
	else if (storey > 0)
		level = 37 + 2 * (storey - 6)
	else
		level = 38 + 2 * (-storey - 3)
	if (level >= STOREY_OBSERVER_LEVEL)
		level++
	return level <= STOREY_LAST_LEVEL ? level : 0

/// Returns the storey mapped to invisibility band level, or 0 if level is not a storey band.
/proc/storey_from_hide_level(level)
	if (!isnum(level) || level != round(level) || level < STOREY_FIRST_LEVEL || level > STOREY_LAST_LEVEL || level == STOREY_OBSERVER_LEVEL)
		return 0
	if (level > STOREY_OBSERVER_LEVEL)
		level--
	if (level <= 34)
		return level - STOREY_FIRST_LEVEL + 1
	if (level <= 36)
		return 34 - level
	if ((level - 37) % 2 == 0)
		return 6 + (level - 37) / 2
	return -(3 + (level - 38) / 2)

/// Returns an empty, non-clickable override image that blanks atom A for one client.
/proc/storey_sight_blank(atom/A)
	var/image/blank = image(null, A)
	blank.override = TRUE
	blank.mouse_opacity = 0
	blank.appearance_flags = RESET_COLOR | RESET_ALPHA | RESET_TRANSFORM
	return blank

/// Syncs client C's blank images (atom -> image) to match hidden (atom -> truthy) in batched removals/additions.
/// Prunes hard-deleted or QDELETED keys and returns the updated blanks list, or null when empty.
/proc/storey_sight_apply_blanks(client/C, list/blanks, list/hidden)
	if (!C)
		return blanks
	if (!blanks)
		blanks = list()
	var/list/gone = null
	var/list/fresh = null
	for (var/atom/A as anything in blanks)
		if (!A || QDELETED(A) || !(hidden && hidden[A]))
			LAZYADD(gone, blanks[A])
			blanks -= A
	if (hidden)
		for (var/atom/A as anything in hidden)
			if (!A || QDELETED(A) || blanks[A])
				continue
			var/image/blank = storey_sight_blank(A)
			blanks[A] = blank
			LAZYADD(fresh, blank)
	if (gone)
		C.images -= gone
	if (fresh)
		C.images += fresh
	return blanks.len ? blanks : null

/// Strips every blank image in blanks from client C cleanly.
/proc/storey_sight_clear_blanks(client/C, list/blanks)
	if (!blanks)
		return null
	if (C)
		var/list/gone = null
		for (var/atom/A as anything in blanks)
			var/image/I = blanks[A]
			if (I)
				LAZYADD(gone, I)
		if (gone)
			C.images -= gone
	return null

#ifdef CORE_HAS_PLACES
/// Returns the highest storey in 1..view_storey on turf T with a floor below it (using core_hooks().storey_floor_between()), or 0 when open down to ground.
/proc/storey_sight_top_floor(turf/T, view_storey)
	if (!T || view_storey <= 0)
		return 0
	var/datum/core_hooks/H = core_hooks()
	for (var/s = view_storey, s >= 1, s--)
		if (H.storey_floor_between(T, s - 1))
			return s
	return 0

/// Returns an associative set (atom -> TRUE) of movables within radius of centre that a viewer watching view_storey should not see.
/// earth_bound hides ground atoms except on turfs listed in through; exempt atoms are never hidden.
/proc/storey_sight_filter_atoms(atom/viewer, turf/centre, view_storey, earth_bound, radius, see_level, list/exempt = null, list/through = null)
	. = list()
	if (!centre)
		return
	var/view_level = storey_hide_level(view_storey)
	var/list/covered = view_storey > 0 ? list() : null
	for (var/atom/movable/A in range(radius, centre))
		if (A == viewer || A.invisibility > see_level || !(isobj(A) || ismob(A)))
			continue
		if (exempt && exempt[A])
			continue
		if (view_level && A.invisibility == view_level)
			continue
		var/top = view_storey
		if (view_storey > 0 && isturf(A.loc))
			if (isnull(covered[A.loc]))
				covered[A.loc] = storey_sight_top_floor(A.loc, view_storey)
			top = covered[A.loc]
		var/level = storey_from_hide_level(A.invisibility)
		if (level)
			if (level != view_storey && level != top)
				.[A] = TRUE
			continue
		if (!view_storey || !isturf(A.loc))
			continue
		if (ismob(A))
			var/ms = storey_of(A)
			if (ms == view_storey || (view_storey > 0 && ms == top))
				continue
		if (earth_bound)
			if (!through || !through[A.loc])
				.[A] = TRUE
			continue
		if (view_storey > 0 && top > 0)
			.[A] = TRUE
#endif
