// Opt-in multi-storey spatial index primitives for games that stack storeys on a single turf.
//
// Provides:
// - /atom/movable/var/storey, /turf/var/tmp/list/storey_pieces, /atom/movable/var/tmp/storey_opaque
// - Per-turf storey index helpers: storey_pieces_on(), storey_index_add(), storey_index_remove()
// - Holder-chain storey lookup: storey_index_of() (and storey_of() when places.dm is not included)
// - Per-storey opacity toggle: storey_set_opacity()
// - Spawn inheritance from an off-ground creator: storey_index_made_by()

#define CORE_HAS_STOREY_INDEX 1

#ifndef STOREY_INDEX_MAX_HOLDER_DEPTH
#define STOREY_INDEX_MAX_HOLDER_DEPTH 32
#endif

/// Storey this movable stands on: 0 is the ground storey, positive above, negative below.
/atom/movable/var/storey = 0

/// Indexed pieces on this turf keyed by storey text (storey text -> list of pieces), null when empty.
/// Marked tmp so map/save loads rebuild runtime indices from initialized storey pieces.
/turf/var/tmp/list/storey_pieces = null

/// TRUE while this movable is off the ground storey and blocks sight on its own storey.
/// Its native opacity stays FALSE off the ground storey so it never blocks storey 0 sight or light.
/atom/movable/var/tmp/storey_opaque = FALSE

/// Returns the list of indexed pieces on turf T at storey s, or null when none exist.
/proc/storey_pieces_on(turf/T, s = 0)
	if (!isturf(T) || !T.storey_pieces || !isnum(s))
		return null
	return T.storey_pieces["[s]"]

/// Files movable P into turf T's storey_pieces index under storey s.
/// Returns TRUE if P was added, FALSE on invalid input or if already indexed there.
/proc/storey_index_add(atom/movable/P, turf/T, s = null)
	if (!istype(P, /atom/movable) || !isturf(T))
		return FALSE
	if (isnull(s))
		s = isnum(P.storey) ? P.storey : 0
	if (!isnum(s))
		return FALSE
	var/key = "[s]"
	if (!T.storey_pieces)
		T.storey_pieces = list()
	var/list/here = T.storey_pieces[key]
	if (!here)
		here = list()
		T.storey_pieces[key] = here
	if (P in here)
		return FALSE
	here += P
	return TRUE

/// Removes movable P from turf T's storey_pieces index under storey s.
/// Returns TRUE if P was removed, FALSE otherwise.
/proc/storey_index_remove(atom/movable/P, turf/T, s = null)
	if (!istype(P, /atom/movable) || !isturf(T) || !T.storey_pieces)
		return FALSE
	if (isnull(s))
		s = isnum(P.storey) ? P.storey : 0
	if (!isnum(s))
		return FALSE
	var/key = "[s]"
	var/list/here = T.storey_pieces[key]
	if (!here || !(P in here))
		return FALSE
	here -= P
	if (!length(here))
		T.storey_pieces -= key
	if (!length(T.storey_pieces))
		T.storey_pieces = null
	return TRUE

/// Returns the storey A is on by walking movable holders up to the outermost movable.
/// Guards against loc cycles and excessive nesting depth, returning 0 for non-movables or cycles.
/// Defers Floyd cycle tracking until depth > 4 since typical holder depth is 0-2.
/proc/storey_index_of(atom/A)
	if (!istype(A, /atom/movable))
		return 0
	var/atom/movable/M = A
	var/atom/movable/fast = null
	var/depth = 0
	while (istype(M.loc, /atom/movable))
		if (++depth > STOREY_INDEX_MAX_HOLDER_DEPTH)
			return 0
		M = M.loc
		if (depth <= 4)
			continue
		if (!fast)
			fast = M
			continue
		if (istype(fast.loc, /atom/movable))
			fast = fast.loc
			if (istype(fast.loc, /atom/movable))
				fast = fast.loc
				if (fast == M)
					return 0
	return isnum(M.storey) ? M.storey : 0

#ifndef CORE_HAS_PLACES
/// Returns the storey A is on when core/datums/places.dm is not included.
/proc/storey_of(atom/A)
	return storey_index_of(A)
#endif

/// Updates A's opacity for its current storey: off the ground storey (storey != 0), tracks
/// sight blocking in storey_opaque and keeps native opacity FALSE; on storey 0, clears
/// storey_opaque and applies new_opacity to native opacity.
/proc/storey_set_opacity(atom/movable/A, new_opacity)
	if (!istype(A, /atom/movable))
		return FALSE
	var/flag = !!new_opacity
	if (A.storey)
		A.storey_opaque = flag
		A.opacity = FALSE
	else
		A.storey_opaque = FALSE
		A.opacity = flag
	return flag

/// Inherits creator's off-ground storey onto newly created movable A when A is still on storey 0
/// and target_turf (or A's turf) is on the same z-level within 1 tile of creator.
/// Returns the inherited non-zero storey, or 0 if no inheritance occurred.
/proc/storey_index_made_by(atom/movable/A, atom/creator, turf/target_turf = null)
	if (!istype(A, /atom/movable) || !istype(creator, /atom/movable) || creator == A)
		return 0
	if (A.storey)
		return 0
	var/s = storey_index_of(creator)
	if (!s)
		return 0
	var/turf/here = isturf(target_turf) ? target_turf : get_step(A, 0)
	var/turf/at = get_step(creator, 0)
	if (!isturf(here) || !isturf(at) || at.z != here.z || get_dist(at, here) > 1)
		return 0
	A.storey = s
	if (A.opacity)
		storey_set_opacity(A, TRUE)
	return s

#undef STOREY_INDEX_MAX_HOLDER_DEPTH
