// Smooth camera tip tweening between flat top-down (0) and 2.5D tilted (1).
//
// While tipping, ground squash and raised heights interpolate smoothly while flat
// top-down cover sprites fade out over walls, roofs, and 3D furniture.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/tip.dm.

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _FV_TIP_UNDEF_PROC_REF 1
#endif

#define TIP_PIECE 0.7 // deciseconds between consecutive tip animation steps
#define TIP_PIECES 12 // max steps per tip tween
#define TIP_COVER 0.5 // tip fraction at which flat covers finish fading out
#define TIP_FADE 1.7 // speedup multiplier for upper storeys fading in
#define TIP_WAIT 20 // max ticks to wait for the grown diagonal view

/datum/free_view
	var/tip_from = 1 // starting tip fraction (0 flat, 1 tilted)
	var/tip_to = 1 // target tip fraction
	var/tip_start = 0 // world.time when tip began
	var/tip_time = 0 // duration in deciseconds
	var/tip_timer = null
	var/list/covers = null // list(list(piece, image, atom_or_null))

/// Tips this client's view to how_far (0 flat, 1 tilted) over time deciseconds.
/client/proc/free_view_tip(how_far, time = TIP_TIME, stay = FALSE)
	how_far = clamp(how_far, 0, 1)
	if (view_squash == 1)
		if (!how_far && !stay)
			return
		free_view_tilt(TRUE)
		if (view_squash == 1)
			return
		if (free_view)
			free_view.tip_put(0)
	if (free_view)
		free_view.tip_begin(how_far, time, stay)

/// Virtual hook returning a flat cover image for a roof on T during tipping, or null.
/datum/free_view/proc/fv_roof_cover(turf/T)
	return null

/// Virtual hook called when a tip tween reaches 0 with stay = FALSE.
/datum/free_view/proc/fv_on_tip_flat()
	if (owner)
		owner.free_view_tilt(FALSE)

/// Sets the view immediately to tip fraction how_far.
/datum/free_view/proc/tip_put(how_far)
	tip_end()
	tip_from = how_far
	tip_to = how_far
	cover_walls()
	draw()

/// Starts a tip tween to how_far once the grown view has reached the client.
/datum/free_view/proc/tip_begin(how_far, time, stay, waited = 0)
	if (tip_timer)
		deltimer(tip_timer)
		tip_timer = null
	var/datum/map_turn/T = fv_get_turner()
	if (T && T.view_pending() && waited < TIP_WAIT)
		tip_timer = addtimer(CALLBACK(src, PROC_REF(tip_begin), how_far, time, stay, waited + 1), world.tick_lag, TIMER_STOPPABLE)
		return
	if (!owner)
		return
	tip_from = tip_at(world.time)
	tip_to = how_far
	tip_start = world.time
	tip_time = max(time, world.tick_lag)
	cover_walls()
	tip_timer = addtimer(CALLBACK(src, PROC_REF(tip_done), stay), tip_time, TIMER_STOPPABLE)
	if (!leg_timer)
		start_leg(bearing_now())
	else
		draw()

/// Finishes the active tip tween.
/datum/free_view/proc/tip_done(stay)
	tip_timer = null
	tip_time = 0
	if (tip_to == 1)
		clear_covers()
	else if (!tip_to && !stay)
		fv_on_tip_flat()

/// Cancels any active tip tween and clears temporary covers.
/datum/free_view/proc/tip_end()
	if (tip_timer)
		deltimer(tip_timer)
		tip_timer = null
	tip_time = 0
	tip_from = 1
	tip_to = 1
	tips = null
	clear_covers()

/// Returns the eased tip fraction at timestamp when (fast start, soft settle).
/datum/free_view/proc/tip_at(when)
	if (tip_time <= 0)
		return tip_to
	var/left = 1 - clamp((when - tip_start) / tip_time, 0, 1)
	return tip_to + (tip_from - tip_to) * left * left

/// Returns remaining deciseconds in the active tip tween.
/datum/free_view/proc/tip_left()
	return tip_time > 0 ? max(0, tip_start + tip_time - world.time) : 0

/// Returns how many steps a leg with left deciseconds remaining needs for tipping.
/datum/free_view/proc/tip_pieces(left)
	return tip_left() ? min(TIP_PIECES, -round(-left / TIP_PIECE)) : 1

/// Samples tip_at() across pieces + 1 steps of the remaining leg.
/datum/free_view/proc/tip_samples(left, pieces)
	tips = null
	if (tip_to == 1 && !tip_left())
		return
	tips = list()
	for (var/k = 0 to pieces)
		tips += tip_at(world.time + (pieces ? left * k / pieces : 0))

/// Returns the tip fraction at step k of the leg in hand.
/datum/free_view/proc/tip_of(k)
	return tips ? tips[min(k, tips.len)] : 1

/// Returns the ground vertical squash factor at step k of the leg in hand.
/datum/free_view/proc/squash_at(k)
	var/sq = owner ? owner.view_squash : 1
	return tips ? 1 - (1 - sq) * tips[min(k, tips.len)] : sq

/// Returns per-step alpha values for upper storeys fading in during a tip tween.
/datum/free_view/proc/tip_fade()
	. = list()
	for (var/tip in tips)
		. += round(255 * min(1, tip * TIP_FADE))

/// Lays flat top-down cover sprites over raised walls, roofs, and 3D furniture while tipping.
/datum/free_view/proc/cover_walls()
	if (covers.len || !owner)
		return
	var/list/fresh = list()
	for (var/turf/T as anything in raised)
		var/atom/wall = null
		for (var/list/piece as anything in raised[T][2])
			if (piece[2] != "top" || !piece[7])
				continue
			var/image/under = piece[1]
			if (piece[5] == TILT_CREATURES)
				if (wall)
					var/image/wc = cover(piece, lying_picture(wall)[1], under.layer + TILT_PART / 5)
					if (wc)
						fresh += wc
				var/image/rc = cover(piece, fv_roof_cover(T), under.layer + TILT_PART / 4)
				if (rc)
					fresh += rc
			else if (!piece[6])
				wall = under.loc
				if (wall && wall.icon)
					var/image/tc = cover(piece, lying_picture(wall)[1], under.layer + TILT_PART / 4)
					if (tc)
						fresh += tc
	var/list/furniture = list()
	for (var/atom/A as anything in shown)
		if (fv_tilt_model(A))
			furniture += A
	for (var/atom/A as anything in furniture + solids)
		var/list/pieces = solids[A] ? solids[A][3] : null
		if (!A || QDELETED(A) || isturf(A) || !A.icon || (pieces && pieces.len && !pieces[1][8]))
			continue
		var/image/I = picture_of(A)
		I.dir = A.dir
		var/image/fc = cover(list(null, null, 0, 0, 0, fv_storey_of(A), null, null, tile_light(map_turn_atom_turf(A))), I, tilt_layer(A, fv_storey_of(A), TILT_THINGS) + TILT_PART * 0.9, A)
		if (fc)
			fresh += fc
	if (fresh.len)
		owner.images += fresh

/// Configures and registers flat cover image I on piece (or standing atom A).
/datum/free_view/proc/cover(list/piece, image/I, layer, atom/A = null)
	if (!I)
		return null
	I.override = FALSE
	I.plane = tilt_plane
	I.layer = layer
	I.appearance_flags |= KEEP_TOGETHER
	I.color = tilt_lit(I.color, piece[9])
	covers += list(list(piece, I, A))
	return I

/// Returns per-step alpha values for 3D furniture fading in while flat covers fade out.
/datum/free_view/proc/tip_shapes()
	. = list()
	for (var/tip in tips)
		. += round(255 * min(1, tip / TIP_COVER * 2))

/// Animates all flat tip covers through angles while fading them out.
/datum/free_view/proc/draw_covers(list/angles, each)
	if (!covers.len)
		return
	var/list/alphas = list()
	for (var/k = 1 to angles.len)
		alphas += round(255 * max(0, 1 - tip_of(k) / TIP_COVER))
	var/list/sets = list()
	var/list/upright = list()
	for (var/list/cover as anything in covers)
		var/atom/A = cover[3]
		if (A)
			run_upright(cover[2], angles, each, 0, A.transform, upright, lift_of(A), alphas)
			continue
		var/list/piece = cover[1]
		var/list/M = sets["[piece[3]]"]
		if (!M)
			M = list()
			for (var/k = 1 to angles.len)
				var/matrix/laid = matrix()
				laid.Turn(-quarter)
				M += laid * tilt_matrix("top", angles[k], squash_at(k), piece[3] * tip_of(k), 0)
			sets["[piece[3]]"] = M
		run_shown(cover[2], M, angles, each, alphas)

/// Removes all temporary flat tip covers from owner.images.
/datum/free_view/proc/clear_covers()
	if (!covers.len)
		return
	if (owner)
		var/list/gone = list()
		for (var/list/cover as anything in covers)
			gone += cover[2]
		owner.images -= gone
	covers = list()

#undef TIP_PIECE
#undef TIP_PIECES
#undef TIP_COVER
#undef TIP_FADE
#undef TIP_WAIT
#ifdef _FV_TIP_UNDEF_PROC_REF
#undef PROC_REF
#undef _FV_TIP_UNDEF_PROC_REF
#endif
