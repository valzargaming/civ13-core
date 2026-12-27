// Gliding, mid-swing arc joining, and turning side crossfade helpers (core/modules/vehicles).
//
// Builds on turn_swing.dm and core_timers.dme with zero game-specific craft, hull,
// cover, client-list, LOS or plane assumptions. Extracted from Civ13's
// code/modules/craft/{glide.dm, swing_join.dm, swing_fade.dm}.

#define CORE_HAS_SWING_HELPERS 1

// ---------------------------------------------------------------------------
// Native glide management and pixel sliding

#ifndef CORE_GLIDE_EXTERNAL_VARS
/atom/movable
	/// The glide-hold record of the craft currently holding this mover's glide_size.
	var/tmp/list/craft_glide_was = null
#endif

/// The glide-hold record of the craft whose own step is moving things right now: those moves keep their held glide.
var/global/list/craft_glide_holder = null

/// Lazy global map: movable -> list(saved animate_movement, expiry world.time) for single-tick jump suppression.
var/global/list/glide_jumping = null

/// Returns TRUE when M is a plain tile-sized mover that the engine itself glides over a one-tile step.
/proc/craft_glides_natively(atom/movable/M)
	return !M.step_x && !M.step_y && !M.bound_x && !M.bound_y && M.bound_width == world.icon_size && M.bound_height == world.icon_size

/// Returns the glide_size that carries a mover one tile in time deciseconds.
/proc/craft_glide_size(time)
	return world.icon_size * world.tick_lag / max(time, world.tick_lag)

/// Holds M at native glide size for a craft, recording its prior value in was so it can be restored later.
/proc/glide_hold(list/was, atom/movable/M, size)
	if (!was || QDELETED(M))
		return
	if (M.craft_glide_was && M.craft_glide_was != was)
		craft_glide_release(M, M.craft_glide_was)
	var/list/held = was[M]
	if (!held)
		was[M] = list(M.glide_size, size)
	else
		if (M.glide_size != held[2])
			held[1] = M.glide_size
		held[2] = size
	M.glide_size = size
	M.craft_glide_was = was

/// Releases M's held glide when it was held by record was, restoring its previous glide_size if unchanged.
/proc/craft_glide_release(atom/movable/M, list/was)
	if (!M)
		return
	if (M.craft_glide_was == was)
		M.craft_glide_was = null
	if (!was)
		return
	var/list/held = was[M]
	if (!held)
		return
	was -= M
	if (!QDELETED(M) && M.glide_size == held[2])
		M.glide_size = held[1]

/// Gives back the held glide of everything in was that is no longer in aboard (or everything when aboard is null).
/proc/glide_give_back(list/was, list/aboard = null)
	if (!was || !was.len)
		return
	var/list/still = list()
	if (aboard)
		for (var/atom/movable/M in aboard)
			still[M] = TRUE
	for (var/atom/movable/M in was.Copy())
		if (still[M])
			continue
		craft_glide_release(M, was)

/// Releases this mover's held craft glide unless the owning craft is currently executing its own step.
/atom/movable/proc/craft_glide_drop()
	if (craft_glide_was && craft_glide_was != craft_glide_holder)
		craft_glide_release(src, craft_glide_was)

/// Suppresses native movement gliding on M for this tick (and hold deciseconds after), restoring animate_movement via timer.
/proc/glide_jump_once(atom/movable/M, hold = 0)
	if (QDELETED(M))
		return
	if (!glide_jumping)
		glide_jumping = list()
		addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(glide_jump_give_back)), world.tick_lag)
	var/list/was = glide_jumping[M]
	if (was)
		was[2] = max(was[2], world.time + hold)
	else
		glide_jumping[M] = list(M.animate_movement, world.time + hold)
	M.animate_movement = NO_STEPS

/// Restores animate_movement for movers suppressed by glide_jump_once().
/proc/glide_jump_give_back()
	var/list/jumped = glide_jumping
	glide_jumping = null
	for (var/atom/movable/M in jumped)
		if (QDELETED(M))
			continue
		var/list/was = jumped[M]
		if (was[2] > world.time - world.tick_lag / 2)
			if (!glide_jumping)
				glide_jumping = list()
				addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(glide_jump_give_back)), world.tick_lag)
			glide_jumping[M] = was
		else if (M.animate_movement == NO_STEPS)
			M.animate_movement = was[1]

/// Animates A sliding in from dx, dy tiles away over time deciseconds with easing, carrying a rider's camera along.
/proc/glide_slide(atom/A, dx, dy, time, easing = LINEAR_EASING)
	var/shift_x = dx * world.icon_size
	var/shift_y = dy * world.icon_size
	var/rest_x = A.pixel_x
	var/rest_y = A.pixel_y
	A.pixel_x = rest_x - shift_x
	A.pixel_y = rest_y - shift_y
	animate(A, pixel_x = rest_x, pixel_y = rest_y, time = time, easing = easing)
	craft_drawing_mob(A, time)
	if (ismob(A))
		var/mob/rider = A
		var/client/C = rider.client
		if (C && C.eye == rider)
			rest_x = C.pixel_x
			rest_y = C.pixel_y
			C.pixel_x = rest_x - shift_x
			C.pixel_y = rest_y - shift_y
			animate(C, pixel_x = rest_x, pixel_y = rest_y, time = time, easing = easing)

/// Shows M moving by dx, dy tiles over time using native glide when supported or a pixel slide otherwise.
/proc/glide_show(list/was, atom/movable/M, dx, dy, time)
	if (craft_glides_natively(M))
		glide_hold(was, M, craft_glide_size(time))
		return
	glide_slide(M, dx, dy, time)

/// Shows M moving by dx, dy tiles in a turn, gliding for single-tile steps and easing a slide for longer moves.
/proc/glide_swing(list/was, atom/movable/M, dx, dy, time)
	if (!dx && !dy)
		return
	if (abs(dx) <= 1 && abs(dy) <= 1)
		glide_show(was, M, dx, dy, time)
	else
		glide_slide(M, dx, dy, time, SINE_EASING)

/// Returns how long a docking slide of tiles takes in deciseconds.
/proc/glide_dock_time(tiles)
	return clamp(tiles * 3, 10, 40)

/// Returns the default turn duration in deciseconds.
/proc/glide_turn_time()
	return 5

// ---------------------------------------------------------------------------
// Mid-swing arc joining

/// Returns the current world-pixel pivot list(pivot_x, pivot_y) for an ongoing swing about tile pivot (px, py), adjusted for anchor drift since (anchor_x, anchor_y).
/proc/turn_swing_join_pivot(px, py, atom/movable/anchor, anchor_x, anchor_y)
	var/pivot_x = px * world.icon_size + anchor.x * world.icon_size + anchor.step_x - anchor_x
	var/pivot_y = py * world.icon_size + anchor.y * world.icon_size + anchor.step_y - anchor_y
	return list(pivot_x, pivot_y)

/// Joins mover A onto an already-running swing arc at progress P (from turn_swing_progress()), optionally turning its transform by spin degrees.
/proc/turn_swing_join_arc(atom/movable/A, list/arc, list/P, spin = 0)
	if (QDELETED(A) || !arc || !P)
		return FALSE
	var/steps = arc[3]
	var/matrix/rest = spin ? matrix(A.transform) : null
	var/list/at = turn_swing_arc_at(arc, P[1])
	A.pixel_x = at[1]
	A.pixel_y = at[2]
	if (spin)
		A.transform = matrix(rest).Turn(spin * (steps - P[1]) / steps)
	var/first = TRUE
	for (var/list/part in P[2])
		at = turn_swing_arc_at(arc, part[1])
		if (spin)
			var/matrix/T = matrix(rest).Turn(spin * (steps - part[1]) / steps)
			if (first)
				animate(A, pixel_x = at[1], pixel_y = at[2], transform = T, time = part[2], easing = part[3])
				first = FALSE
			else
				animate(pixel_x = at[1], pixel_y = at[2], transform = T, time = part[2], easing = part[3])
		else if (first)
			animate(A, pixel_x = at[1], pixel_y = at[2], time = part[2], easing = part[3])
			first = FALSE
		else
			animate(pixel_x = at[1], pixel_y = at[2], time = part[2], easing = part[3])
	return TRUE

// ---------------------------------------------------------------------------
// Turning side crossfade helpers

/// Lazy global map: side movable -> list of list(client, image) currently crossfading on clients.
var/global/list/swing_fades = null

/// Returns an image on A showing from's appearance facing facing, decoupled from A's transform/color/alpha.
/proc/swing_fade_picture(atom/movable/A, atom/movable/from, facing, plane = null)
	var/image/I = new
	I.appearance = from.appearance
	I.dir = facing
	I.loc = A
	I.pixel_x = 0
	I.pixel_y = 0
	I.layer = A.layer
	I.plane = isnull(plane) ? A.plane : plane
	I.appearance_flags |= RESET_TRANSFORM | RESET_COLOR | RESET_ALPHA
	I.mouse_opacity = 0
	return I

/// Animates image I turning through a swing of angle degrees over time in steps pieces, offset by more degrees throughout.
/proc/swing_fade_turn(image/I, matrix/rest, angle, more, time, steps, seam_scale = TURN_SWING_SEAM_SCALE)
	for (var/k = 0, k <= steps, k++)
		var/matrix/T = rest ? matrix(rest) : matrix()
		T.Scale(seam_scale)
		T.Turn(angle * (steps - k) / steps + more)
		if (!k)
			I.transform = T
			continue
		var/list/piece = turn_swing_piece(k, steps, time)
		if (k == 1)
			animate(I, transform = T, time = piece[1], easing = piece[2])
		else
			animate(transform = T, time = piece[1], easing = piece[2])

/// Crossfades A from its old appearance (was facing was_dir) to its new appearance over a swing for the explicit list of viewers.
/proc/swing_fade_crossfade(atom/movable/A, list/viewers, atom/movable/was, was_dir, angle, time, steps, matrix/rest, seam_scale = TURN_SWING_SEAM_SCALE, plane = null)
	swing_fade_end(A)
	var/quarter = round(angle, 90)
	if (!quarter || time <= 0 || !viewers || !viewers.len)
		return
	var/list/sent = list()
	for (var/client/C in viewers)
		var/image/now = swing_fade_picture(A, A, A.dir, plane)
		var/image/before = swing_fade_picture(A, was, was_dir, plane)
		now.override = TRUE
		before.layer += 0.001
		swing_fade_turn(now, rest, angle, 0, time, steps, seam_scale)
		swing_fade_turn(before, rest, angle, -quarter, time, steps, seam_scale)
		var/full = now.alpha
		now.alpha = 0
		animate(now, alpha = full, time = time / 2, flags = ANIMATION_PARALLEL)
		animate(before, alpha = before.alpha, time = time / 2, flags = ANIMATION_PARALLEL)
		animate(alpha = 0, time = time / 2)
		C.images += now
		C.images += before
		sent += list(list(C, now), list(C, before))
	if (!sent.len)
		return
	LAZYINITLIST(swing_fades)
	swing_fades[A] = sent
	addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(swing_fade_end), A, sent), time + world.tick_lag)

/// Removes active crossfade images for side A (matching sent when provided, or all active crossfades for A).
/proc/swing_fade_end(atom/movable/A, list/sent = null)
	var/list/there = swing_fades ? swing_fades[A] : null
	if (!there || (sent && sent != there))
		return
	for (var/list/pair in there)
		var/client/C = pair[1]
		if (C)
			C.images -= pair[2]
	LAZYREMOVE(swing_fades, A)
