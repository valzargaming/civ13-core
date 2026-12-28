// Smooth cutaway storey fading for 2.5D tilted views.
//
// When turning or walking changes which storeys are cut away, pieces and mobs on
// those storeys fade in or out smoothly using parallel alpha animations while
// continuing to rotate with the rest of the scene.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/fade.dm.

#define FADE_TIME 5 // deciseconds a storey takes to fade in or out
#define FADE_FROM 1
#define FADE_TO 2
#define FADE_START 3
#define FADE_END 4
#define FADE_LEAVES 5 // TRUE when removed from owner.images once finished
#define FADE_BARED 6 // TRUE when override was cleared while another blank hides the atom

/datum/free_view
	var/list/cuts_were = null // where tiles were cut before this look
	var/list/cuts_known = null // where each tile was cut when it was last asked about
	var/climbed_from = null // the storey the viewer came up from in this look, or null
	var/list/fades = null // image = list(FADE_...)
	var/list/leaving = null // image = raised piece record no longer held by its tile

/// Returns TRUE when the viewer, who is on a higher storey than at the last look, came up to it by a step.
/// Floors that had nothing raised under them fade in then. A game that counts its storeys from the lowest in view has to tell climbs from recounts.
/datum/free_view/proc/fv_climbed()
	return FALSE

/// Returns TRUE when storey s of T was drawn last look and is cut now (way -1), or the reverse (way 1).
/datum/free_view/proc/storey_moved(turf/T, s, way)
	if (tips || !T)
		return FALSE
	var/was = cuts_were ? cuts_were[T] : null
	if (isnull(was))
		return FALSE
	var/cut = tilt_cut(T)
	return (cut - was) * way > 0 && s >= min(was, cut)

/// Returns TRUE when A on tile T fades with a storey cutaway (its own tile, or a wall it hangs on).
/datum/free_view/proc/moves_with_storey(atom/A, turf/T, way)
	if (!fv_has_reader() || !isturf(T))
		return FALSE
	var/s = max(0, fv_storey_of(A))
	if (storey_moved(T, s, way))
		return s || fv_wall_light(A) || fv_atom_hang(A) || walled(T, 0)
	return fv_wall_light(A) && storey_moved(get_step(T, A.dir), s, way)

/// Fades newly created image I up from alpha 0.
/datum/free_view/proc/fade_in(image/I)
	var/atom/movable/A = I.loc
	if (istype(A) && fv_atom_climbing(A))
		return
	fades[I] = list(0, I.alpha, world.time, world.time + FADE_TIME, FALSE, FALSE)
	I.alpha = 0
	tilt_gather(I)

/// Copies the active fade record of image other onto newly created image I.
/datum/free_view/proc/fade_along(image/I, image/other)
	var/list/src_f = fades[other]
	var/list/F = src_f.Copy()
	F[FADE_BARED] = FALSE
	fades[I] = F
	I.alpha = fade_now(F)

/// Fades existing image I to opacity, optionally removing it when complete.
/datum/free_view/proc/fade_to(image/I, opacity, leaves = FALSE)
	var/list/F = fades[I]
	var/bared = F ? F[FADE_BARED] : FALSE
	if (bared && !leaves)
		I.override = TRUE
		bared = FALSE
	tilt_gather(I)
	fades[I] = list(F ? fade_now(F) : I.alpha, opacity, world.time, world.time + FADE_TIME, leaves, bared)
	if (!run_later)
		fade_run(I)

/// Draws a multiplied-face raised piece as one composited group while semi-transparent.
/proc/tilt_gather(image/free_view_picture/I)
	if (istype(I) && I.faced)
		I.appearance_flags |= KEEP_TOGETHER

/// Restores ungrouped rendering once a multiplied-face piece finishes fading.
/proc/tilt_part(image/free_view_picture/I)
	if (istype(I) && I.faced)
		I.appearance_flags &= ~KEEP_TOGETHER

/// Returns the interpolated current alpha for fade record F.
/datum/free_view/proc/fade_now(list/F)
	return F[FADE_FROM] + (F[FADE_TO] - F[FADE_FROM]) * clamp((world.time - F[FADE_START]) / (F[FADE_END] - F[FADE_START]), 0, 1)

/// Starts or resumes the parallel alpha animation of image I.
/datum/free_view/proc/fade_run(image/I)
	var/list/F = fades[I]
	animate(I, alpha = F[FADE_TO], time = max(0, F[FADE_END] - world.time), flags = ANIMATION_PARALLEL)

/// Returns TRUE when image I is currently fading out to be removed.
/datum/free_view/proc/fades_out(image/I)
	var/list/F = fades[I]
	return !!(F && F[FADE_LEAVES])

/// Returns TRUE when mob M is still drawn while fading out with its storey.
/datum/free_view/proc/creature_leaves(mob/M)
	return creatures[M] && fades_out(creatures[M])

/// Returns all images this view currently shows for atom A.
/datum/free_view/proc/pictures_of(atom/A)
	. = list()
	var/list/srec = solids[A]
	if (srec)
		for (var/list/piece as anything in srec[3])
			. += piece[1]
	if (shown[A])
		. += shown[A][FREE_PIC_IMAGE]
	if (beams[A])
		. += beams[A][1]

/// Keeps A's pictures alive while fading out with a cut storey; returns FALSE if not fading.
/datum/free_view/proc/let_leave(atom/A, turf/T, list/kept, list/solid)
	var/list/pic = shown[A]
	if (pic ? !pic[FREE_PIC_STANDS] : !solids[A])
		return FALSE
	var/list/pictures = pictures_of(A)
	if (!pictures.len || !fades_out(pictures[1]))
		if (!moves_with_storey(A, T, -1))
			return FALSE
		for (var/image/I as anything in pictures)
			fade_to(I, 0, TRUE)
			if (others[A] && I.override)
				I.override = FALSE
				fades[I][FADE_BARED] = TRUE
	if (pic)
		kept[A] = pic
	if (solids[A])
		solid[A] = solids[A]
	return TRUE

/// Reverses any in-progress fade-out on A when its storey returns.
/datum/free_view/proc/let_stay(atom/A)
	for (var/image/I as anything in pictures_of(A))
		if (fades_out(I))
			fade_to(I, 255)

/// Fades mobs in or out as hall cutaway blanks change.
/datum/free_view/proc/fade_creatures(list/blanks)
	for (var/mob/M in creatures)
		var/image/I = creatures[M]
		if (!(blanks && blanks[M]))
			if (fades_out(I))
				fade_to(I, 255)
			else
				person_back(M)
		else if (!fades_out(I) && moves_with_storey(M, M.loc, -1))
			fade_to(I, 0, TRUE)
			person_replaced(M, I)
			if (I.vis_contents.len)
				aim_person(M, I)
		else
			person_out(M)

/// Diffs raised pieces on a tile when its cut level changes, fading storeys that enter or leave.
/datum/free_view/proc/swap_pieces(list/had, list/pieces, list/same, was, cut, list/gone)
	var/list/slots = list()
	var/list/hidden = list()
	for (var/list/piece as anything in pieces)
		var/image/P = piece[1]
		if (P.override)
			hidden[P.loc] = TRUE
		if (!piece[8] || (same && same[piece[1]]))
			continue
		slots[jointext(piece.Copy(2, 7), ",")] = TRUE
		if (piece_fades(piece, was, cut))
			fade_in(piece[1])
	for (var/list/piece as anything in had)
		var/image/I = piece[1]
		if (same && same[I])
			continue
		if (!piece[8] || slots[jointext(piece.Copy(2, 7), ",")])
			gone += I
			continue
		// Of the pictures that hide one thing a client draws only the newest: one that fades out leaves the hiding to it.
		if (I.override && hidden[I.loc])
			I.override = FALSE
		leaving[I] = piece
		fade_to(I, piece_fades(piece, was, cut) ? 0 : 255, TRUE)

/// Returns TRUE when a raised piece should fade when its tile's cut level moves from was to cut.
/datum/free_view/proc/piece_fades(list/piece, was, cut)
	return !tips && !isnull(was) && was != cut && piece[6] >= min(was, cut) && (piece.len > 9 || piece[2] == "top" || piece[2] == "laid" || piece[4] >= TILT_STOREY - TILT_DOOR || (floor_edge && piece[4] == floor_edge))

/// Removes finished fade-out images and restores ungrouped rendering on finished fade-ins.
/datum/free_view/proc/fades_sweep()
	if (!fades.len)
		return
	var/list/gone = list()
	for (var/image/I as anything in fades.Copy())
		var/list/F = fades[I]
		if (world.time < F[FADE_END])
			continue
		fades -= I
		if (!F[FADE_LEAVES])
			tilt_part(I)
			continue
		gone += I
		var/atom/A = I.loc
		if (leaving[I])
			leaving -= I
			continue
		if (!A)
			continue
		if (creatures[A] == I)
			creatures -= A
			person_sources -= A
			straight_at -= A
			lifts -= A
			if (owner)
				if (owner.creature_depth_shown)
					owner.creature_depth_shown -= A
				if (ismob(A) && !QDELETED(A))
					fv_person_left_between(A, owner.ckey)
		else if (shown[A] && shown[A][FREE_PIC_IMAGE] == I)
			shown -= A
		else
			solids -= A
		var/list/note = settled[A.loc]
		if (note)
			note -= A
	if (gone.len && owner)
		owner.images -= gone

/// Drops fades and leaving pieces not belonging to kept pictures or active creatures.
/datum/free_view/proc/fades_clear(list/kept)
	if (owner && leaving.len)
		var/list/gone = list()
		for (var/image/I as anything in leaving)
			gone += I
		owner.images -= gone
	leaving = list()
	for (var/image/I as anything in fades.Copy())
		var/atom/A = I.loc
		if (!A || !(creatures[A] == I || (kept[A] && kept[A][FREE_PIC_IMAGE] == I)))
			fades -= I

#undef FADE_TIME
#undef FADE_FROM
#undef FADE_TO
#undef FADE_START
#undef FADE_END
#undef FADE_LEAVES
#undef FADE_BARED
