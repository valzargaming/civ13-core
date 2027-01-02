// Straight-plane rendering for TILT_PLANE on tilted 2.5D views.
//
// Keeping TILT_PLANE unrotated (translate-only) and pre-multiplying each picture's
// matrix by the ground transform eliminates double-resampling blur at intermediate
// angles while keeping per-step movement strictly O(1) via straight_gm_of() and
// straight_step().
//
// A game moves client.pixel_x and pixel_y over time (a look into the distance, a scope) with /client/proc/free_view_pan(),
// so that what stands stays on its ground. A sudden change of them is noticed by itself at the end of the tick.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/straight.dm.
// Uses /atom/movable planes (never /obj/screen), cached tilt_plane/fv_tiles_ic
// fields (zero core_hooks() inside per-image hot loops), and /mob/proc/free_view_step_slide()
// instead of game-specific /mob/living overrides.

#define STRAIGHT_FAR 384 // max pixel drift before re-anchoring straight_x/straight_y
#define STRAIGHT_PARTS 4 // linear subdivisions of ground rotation per straight picture step
#define STRAIGHT_REST 20 // deciseconds vehicles must rest before straight plane resumes

/datum/free_view
	var/straight = FALSE // TRUE while tilt_plane is translate-only
	var/straight_x = 0 // anchor point on map in pixels
	var/straight_y = 0
	var/straight_rebased = FALSE // TRUE when straight_x/straight_y changed on this draw()
	var/list/straight_eye = null // last screen middle in map pixels, without the client's pixel offset
	var/list/straight_pan = null // the client's pixel offset that tilt_plane was last moved for, as list(x, y)
	var/list/straight_panning = null // a move of that offset under way: list(from_x, from_y, to_x, to_y, begun, time, easing, set_x, set_y)
	var/straight_view = null // cached view string for straight_size
	var/list/straight_size = null // list(wide, high)
	var/straight_until = 0 // earliest world.time straight mode may resume
	var/list/straight_turns = null // cached ground matrices for straight_angles
	var/list/straight_angles = null
	var/list/straight_gm = null // lazy: matrices list ref = list(list(a,b,c,d,e,f,ga1,gb,gd,ge1), ...)
	var/list/straight_since = null // lazy: moved atom = position when drawn later in tick
	var/list/straight_at = null // mob or flying atom = last drawn map pixel position
	var/list/straight_raised_at = null // lazy: raised image = last drawn carrier position

/// Returns the map-pixel position of A as list(x, y).
/proc/free_view_place(atom/A)
	var/turf/T = map_turn_atom_turf(A)
	if (!T)
		return list(0, 0)
	var/x = T.x * 32
	var/y = T.y * 32
	if (istype(A, /atom/movable) && A.loc == T)
		var/atom/movable/M = A
		x += M.step_x
		y += M.step_y
	return list(x, y)

/// Returns the map-pixel center of owner's view as list(x, y).
/datum/free_view/proc/straight_middle()
	var/cur_view = fv_raw_view()
	if (straight_view != cur_view)
		straight_view = cur_view
		straight_size = map_turn_view_size(straight_view)
	. = free_view_place(owner.eye)
	var/list/map_size = list(world.maxx, world.maxy)
	for (var/k = 1 to 2)
		if (straight_size[k] > map_size[k])
			.[k] = (map_size[k] + 1) * 16
		else if (!(straight_size[k] % 2))
			.[k] -= 16

/// Returns where move, list(from_x, from_y, to_x, to_y, begun, time, easing), is at the time when, as list(x, y) in whole pixels.
/// It follows linear and sine easing as animate() does.
/proc/free_view_pan_at(list/move, when)
	var/done = clamp((when - move[5]) / move[6], 0, 1)
	if ((move[7] & ~(EASE_IN | EASE_OUT)) == SINE_EASING)
		switch (move[7] & (EASE_IN | EASE_OUT))
			if (EASE_IN)
				done = 1 - cos(90 * done)
			if (EASE_OUT)
				done = sin(90 * done)
			else
				done = (1 - cos(180 * done)) / 2
	return list(round(move[1] + (move[3] - move[1]) * done, 1), round(move[2] + (move[4] - move[2]) * done, 1))

/// Moves this client's view to x, y pixels beside its eye in time deciseconds. A turned view turns the ground about the
/// middle of the window, so what stands is moved along with it and stays on its ground.
/client/proc/free_view_pan(x, y, time = 3, easing = SINE_EASING)
	var/datum/free_view/V = free_view
	if (V)
		V.straight_panning = null
		if (V.straight && time > world.tick_lag)
			V.straight_panning = list(pixel_x, pixel_y, x, y, world.time, time, easing, pixel_x, pixel_y)
			V.straight_pan_step()
			if (eye && !V.fv_view_climb())
				var/list/angles = V.leg_angles()
				V.straight_go(angles, V.leg_each(angles), V.straight_slide_of(eye))
			return
	animate(src, pixel_x = x, pixel_y = y, time = time, easing = easing)

/// Takes a move of the client's pixel offset on by one tick; returns TRUE when the move is over. A client can take two or
/// three times as long over an animate() of its own offset as it was told, so it is told anew each tick, and so is tilt_plane.
/datum/free_view/proc/straight_pan_step()
	var/list/P = straight_panning
	if (owner.pixel_x != P[8] || owner.pixel_y != P[9] || world.time >= P[5] + P[6]) // set by something else, or there
		straight_panning = null
		return TRUE
	var/list/at = free_view_pan_at(P, world.time + world.tick_lag)
	if (at[1] == P[8] && at[2] == P[9])
		return FALSE
	P[8] = at[1]
	P[9] = at[2]
	animate(owner, pixel_x = at[1], pixel_y = at[2], time = world.tick_lag)
	return FALSE

/// Lets the client finish a move of its pixel offset by itself, as straight mode ends.
/datum/free_view/proc/straight_pan_end()
	var/list/P = straight_panning
	straight_panning = null
	if (P && owner && owner.pixel_x == P[8] && owner.pixel_y == P[9])
		animate(owner, pixel_x = P[3], pixel_y = P[4], time = max(0, P[5] + P[6] - world.time))

/// Moves tilt_plane to where the eye and the client's pixel offset are, along with a slide of the eye or a move of the offset.
/datum/free_view/proc/straight_go(list/angles, each, list/slide)
	var/list/grounds = straight_grounds(angles)
	var/turns = angles.len > 1
	var/time = slide ? slide[3] + slide[4] - world.time : world.tick_lag
	if (straight_panning && !turns)
		time = world.tick_lag // the rest of the slide follows with the next ticks
		each = time
		grounds = list(grounds[1], grounds[1])
	var/list/moves = straight_plane(grounds, each, slide)
	for (var/atom/movable/P in planes)
		if (P.plane != tilt_plane)
			continue
		if (turns)
			free_view_run(P, moves, each)
			continue
		if (slide)
			animate(P, transform = moves[1], time = 0)
			animate(transform = moves[moves.len], time = time)
		else
			animate(P, transform = moves[moves.len], time = time)

/// Returns TRUE when tilt_plane can run in unrotated straight mode.
/datum/free_view/proc/straight_fits()
	return owner && owner.view_squash != 1 && world.time >= straight_until && !swings.len && !swing_tiles.len && !swing

/// Temporarily disables straight mode while vehicles swing or lean.
/datum/free_view/proc/straight_hold()
	straight_until = world.time + STRAIGHT_REST
	if (straight)
		draw()

/// Restores plane flags and removes this view from the global straight-tick list.
/datum/free_view/proc/straight_end()
	straight = FALSE
	straight_pan_end()
	free_view_straight_gone(src)
	if (planes)
		for (var/atom/movable/P in planes)
			P.appearance_flags &= ~PIXEL_SCALE

/// Initializes straight-plane anchor state before running pictures for a leg.
/datum/free_view/proc/straight_begin(list/angles)
	straight = straight_fits()
	straight_angles = null
	straight_gm = null
	raised_sets_angles = null
	upright_sets_angles = null
	if (!straight)
		straight_pan_end()
		free_view_straight_gone(src)
		return
	var/old_sx = straight_x
	var/old_sy = straight_y
	straight_eye = straight_middle()
	straight_x = straight_eye[1]
	straight_y = straight_eye[2]
	straight_rebased = (straight_x != old_sx || straight_y != old_sy)
	straight_pan = list(owner.pixel_x, owner.pixel_y)
	if (!free_view_straights)
		free_view_straights = list()
	free_view_straights |= src

/// Returns cached ground matrices for each angle in angles.
/datum/free_view/proc/straight_grounds(list/angles)
	if (straight_angles != angles)
		straight_angles = angles
		straight_gm = null
		straight_turns = list()
		for (var/k = 1 to angles.len)
			straight_turns += fv_ground_matrix(angles[k], k)
	return straight_turns

/// Returns cached pre-multiplied G * M tuples plus (G.a - 1, G.b, G.d, G.e - 1) for matrices against grounds.
/datum/free_view/proc/straight_gm_of(list/matrices, list/grounds)
	if (straight_gm)
		var/list/cached = straight_gm[matrices]
		if (cached)
			return cached
	else
		straight_gm = list()
	var/list/out = list()
	for (var/k = 1 to matrices.len)
		var/matrix/M = matrices[k]
		var/matrix/G = grounds[k]
		out += list(list(G.a * M.a + G.b * M.d, G.a * M.b + G.b * M.e, G.a * M.c + G.b * M.f,\
			G.d * M.a + G.e * M.d, G.d * M.b + G.e * M.e, G.d * M.c + G.e * M.f,\
			G.a - 1, G.b, G.d, G.e - 1))
	straight_gm[matrices] = out
	return out

/// Animates all turned plane masters through the leg in hand.
/datum/free_view/proc/run_planes(list/angles, each)
	var/datum/climb = fv_view_climb()
	var/turns = angles.len > 1
	if (climb && !turns)
		each = fv_climb_slide_steps(climb)
	var/list/ground = list()
	for (var/k = 1 to (climb && !turns ? length(each) + 1 : angles.len))
		var/matrix/G = fv_ground_matrix(angles[min(k, angles.len)], k)
		if (climb)
			G.Translate(0, -fv_view_rise(climb, free_view_step_at(each, k - 1)) * tip_of(k))
		ground += G
	var/list/under = ground
	var/under_each = each
	if (straight && turns)
		under = free_view_between(ground, STRAIGHT_PARTS)
		if (islist(each))
			var/list/ue = list()
			for (var/k = 1 to ground.len - 1)
				var/dt = free_view_step_time(each, k) / STRAIGHT_PARTS
				for (var/p = 1 to STRAIGHT_PARTS)
					ue += dt
			under_each = ue
		else
			under_each = each / STRAIGHT_PARTS
	var/hard = fv_hard_pixels()
	var/tp = tilt_plane
	for (var/atom/movable/P in planes)
		if (hard || (straight && P.plane == tp))
			P.appearance_flags |= PIXEL_SCALE
		else
			P.appearance_flags &= ~PIXEL_SCALE
		if (P.plane != tp)
			free_view_run(P, under, under_each)
			continue
		free_view_run(P, straight ? straight_plane(ground, each, straight_slide_of(owner.eye)) : ground, each)

/// Linearly subdivides consecutive matrices into parts steps so ground rotation matches straight-plane pictures.
/proc/free_view_between(list/matrices, parts)
	. = list()
	for (var/k = 1 to matrices.len - 1)
		var/matrix/A = matrices[k]
		var/matrix/B = matrices[k + 1]
		for (var/n = 0 to parts - 1)
			. += A + (B - A) * (n / parts)
	. += matrices[matrices.len]

/// Returns the translate-only matrices moving tilt_plane in lockstep with grounds, an optional eye slide and the client's pixel offset.
/datum/free_view/proc/straight_plane(list/grounds, each = 0, list/slide = null)
	var/list/from = free_view_screen_offset(straight_x - straight_eye[1], straight_y - straight_eye[2], quarter)
	if (slide && grounds.len == 1)
		each = straight_slide_steps(slide)
		var/matrix/still = grounds[1]
		grounds = list()
		for (var/k = 0 to length(each))
			grounds += still
	. = list()
	straight_pan = list(owner.pixel_x, owner.pixel_y) // at the end of this tick
	var/list/pan = free_view_screen_offset(straight_pan[1], straight_pan[2], quarter)
	var/list/pan_now = pan
	if (straight_panning)
		pan_now = free_view_pan_at(straight_panning, world.time)
		pan_now = free_view_screen_offset(pan_now[1], pan_now[2], quarter)
	for (var/k = 1 to grounds.len)
		var/matrix/G = grounds[k]
		var/x = from[1]
		var/y = from[2]
		if (slide)
			var/list/off = straight_slide_off(slide, free_view_step_at(each, k - 1))
			x -= off[1]
			y -= off[2]
		var/list/beside = k == 1 ? pan_now : pan
		x -= beside[1]
		y -= beside[2]
		. += matrix(1, 0, (G.a - 1) * x + G.b * y + G.c, 0, 1, G.d * x + (G.e - 1) * y + G.f)

/// Applies matrices (and layers/fades) to image I, using the Wave 2 zero-allocation fast path on straight tilt_plane.
/datum/free_view/proc/run_shown(image/I, list/matrices, list/angles, each, list/alphas = null, list/states = null, placed = FALSE)
	if (climb_ends && climb_ends[I])
		fv_climb_end_take(I)
	var/atom/A = I.loc
	var/moving = istype(A, /atom/movable)
	var/tp = tilt_plane
	if (straight && I.plane == tp && A && !alphas)
		var/image/free_view_picture/P = istype(I, /image/free_view_picture) ? I : null
		var/atom/movable/AM = moving ? A : null
		if ((!P || !P.trip) && (!AM || (!fv_atom_climbing(AM) && AM.bound_width <= 32 && AM.bound_height <= 32)))
			var/mob/L = moving && ismob(A) ? A : null
			if (!L || (!fv_step_slide_pending(L) && (!L.straight_slide || world.time >= L.straight_slide[3] + L.straight_slide[4])))
				var/list/fade = fades.len ? fades[I] : null
				if (fade)
					I.alpha = fade_now(fade)
				if (!placed && order_shift)
					I.layer -= (A.x * order_shift[1] + A.y * order_shift[2] + order_shift[3]) * TILT_ROW
					if (moving && !L && fv_order_turns_in_tile(A))
						I.layer += (fv_order_in_tile(A, depth_bearing) - fv_order_in_tile(A, order_shift[4])) * TILT_ROW
					else if (L && isturf(A.loc) && (L.step_x || L.step_y))
						I.layer += order_inside(L, order_shift[1], order_shift[2])
				var/ax
				var/ay
				if (isturf(A))
					ax = A.x * 32
					ay = A.y * 32
				else if (moving && isturf(A.loc))
					ax = A.x * 32 + AM.step_x
					ay = A.y * 32 + AM.step_y
				else
					var/turf/T = map_turn_atom_turf(A)
					ax = T ? T.x * 32 : 0
					ay = T ? T.y * 32 : 0
				if (moving)
					if (straight_at[A])
						straight_at[A] = list(ax, ay)
					if (fv_has_vehicle_offset_riders() || AM.step_x || AM.step_y)
						if (!straight_raised_at)
							straight_raised_at = list()
						straight_raised_at[I] = list(ax, ay)
					if (free_view_moved && free_view_moved[A])
						if (!straight_since)
							straight_since = list()
						straight_since[A] = list(ax, ay)
				var/x = ax - straight_x + I.pixel_x
				var/y = ay - straight_y + I.pixel_y
				var/right = I.pixel_w
				var/up = I.pixel_z
				if (moving)
					x += AM.pixel_x
					y += AM.pixel_y
					right += AM.pixel_w
					up += AM.pixel_z
				if (P)
					if (isnull(P.icon_dx))
						if (P.icon && P.icon != fv_tiles_ic)
							var/list/psize = free_view_icon_size(P.icon)
							P.icon_dx = (psize[1] - 32) * 0.5
							P.icon_dy = (psize[2] - 32) * 0.5
						else
							P.icon_dx = 0
							P.icon_dy = 0
					right += P.icon_dx
					up += P.icon_dy
				else if (I.icon && I.icon != fv_tiles_ic)
					var/list/size = free_view_icon_size(I.icon)
					right += (size[1] - 32) * 0.5
					up += (size[2] - 32) * 0.5
				else if (L && L.icon && (I.pixel_w || I.pixel_z)) // a creature wider than its tile: creature_middle()
					var/list/size = free_view_icon_size(L.icon)
					right += (size[1] - 32) * 0.5
					up += (size[2] - 32) * 0.5
				var/fx
				var/fy
				switch (quarter)
					if (90)
						fx = -y + right
						fy = x + up
					if (180)
						fx = -x + right
						fy = -y + up
					if (270)
						fx = y + right
						fy = -x + up
					else
						fx = x + right
						fy = y + up
				var/list/gm = straight_angles == angles && straight_gm ? straight_gm[matrices] : null
				if (!gm)
					gm = straight_gm_of(matrices, straight_grounds(angles))
				var/n = gm.len
				var/list/T1 = gm[1]
				var/matrix/m1 = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy)
				if (states)
					if (n < 2)
						animate(I, transform = m1, icon_state = states[1], time = 0)
					else
						var/list/steps = order_angles == angles ? order_steps_row : order_through_row(angles)
						var/const_each = isnum(each)
						var/parts = (states.len - 1) / (n - 1)
						var/base_layer = I.layer
						var/dx = A.x - order_x
						var/dy = A.y - order_y
						var/layer = base_layer
						var/in_tile = steps && fv_order_turns_in_tile(A)
						if (steps)
							var/list/S1 = steps[1]
							layer = base_layer - (dx * S1[1] + dy * S1[2]) + (in_tile ? order_in_tile_step(A, 1) : 0)
							animate(I, transform = m1, icon_state = states[1], layer = layer, time = 0)
						else
							animate(I, transform = m1, icon_state = states[1], time = 0)
						var/matrix/begin = m1
						var/sn = 1
						for (var/k = 2 to n)
							var/list/Tk = gm[k]
							var/matrix/end = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy)
							var/layer_from = layer
							var/layer_to = layer
							if (steps)
								var/list/Sk = steps[k]
								layer_to = base_layer - (dx * Sk[1] + dy * Sk[2]) + (in_tile ? order_in_tile_step(A, k) : 0)
							var/step_t = (const_each ? each : free_view_step_time(each, k - 1)) / parts
							for (var/part = 1 to parts)
								var/done = part / parts
								var/matrix/M = end
								if (part < parts)
									M = matrix(begin.a + (end.a - begin.a) * done, begin.b + (end.b - begin.b) * done, begin.c + (end.c - begin.c) * done, begin.d + (end.d - begin.d) * done, begin.e + (end.e - begin.e) * done, begin.f + (end.f - begin.f) * done)
								layer = steps ? layer_from + (layer_to - layer_from) * done : layer_to
								sn++
								if (steps)
									animate(transform = M, icon_state = states[sn], layer = layer, time = step_t)
								else
									animate(transform = M, icon_state = states[sn], time = step_t)
							begin = end
					if (fade)
						fade_run(I)
					return
				if (n >= 2)
					var/list/steps = order_angles == angles ? order_steps_row : order_through_row(angles)
					var/const_each = isnum(each)
					var/first_t = const_each ? each : free_view_step_time(each, 1)
					var/snap_start = straight_rebased || !istype(I.transform, /matrix)
					if (steps)
						var/base_layer = I.layer
						var/dx = A.x - order_x
						var/dy = A.y - order_y
						var/in_tile = moving && !L && fv_order_turns_in_tile(A)
						var/has_inside = L && isturf(A.loc) && (L.step_x || L.step_y)
						var/list/S = steps[1]
						if (!in_tile && !has_inside)
							var/list/T2 = gm[2]
							if (snap_start)
								animate(I, transform = m1, layer = base_layer - (dx * S[1] + dy * S[2]), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
								S = steps[2]
								animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - (dx * S[1] + dy * S[2]), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
							else
								S = steps[2]
								animate(I, transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - (dx * S[1] + dy * S[2]), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
							for (var/k = 3 to n)
								var/list/Tk = gm[k]
								S = steps[k]
								animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), layer = base_layer - (dx * S[1] + dy * S[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
						else
							var/list/os = order_steps
							var/list/os1 = os[1]
							var/list/T2 = gm[2]
							var/list/os2 = os[2]
							if (snap_start)
								animate(I, transform = m1, layer = base_layer - (dx * S[1] + dy * S[2]) + (in_tile ? order_in_tile_step(A, 1) : 0) + (has_inside ? order_inside(L, os1[1], os1[2]) : 0), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
								S = steps[2]
								animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - (dx * S[1] + dy * S[2]) + (in_tile ? order_in_tile_step(A, 2) : 0) + (has_inside ? order_inside(L, os2[1], os2[2]) : 0), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
							else
								S = steps[2]
								animate(I, transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - (dx * S[1] + dy * S[2]) + (in_tile ? order_in_tile_step(A, 2) : 0) + (has_inside ? order_inside(L, os2[1], os2[2]) : 0), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
							for (var/k = 3 to n)
								var/list/Tk = gm[k]
								S = steps[k]
								var/list/osk = os[k]
								animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), layer = base_layer - (dx * S[1] + dy * S[2]) + (in_tile ? order_in_tile_step(A, k) : 0) + (has_inside ? order_inside(L, osk[1], osk[2]) : 0), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
					else
						var/list/T2 = gm[2]
						if (snap_start)
							animate(I, transform = m1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
							animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						else
							animate(I, transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						for (var/k = 3 to n)
							var/list/Tk = gm[k]
							animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
				else
					if (!istype(I.transform, /matrix))
						I.transform = m1
					else
						animate(I, transform = m1, time = 0)
				if (fade)
					fade_run(I)
				return
	if (!placed)
		order_bring(I)
	var/image/free_view_picture/P = I
	if (istype(P) && P.trip)
		fv_run_trip(P, matrices, angles, each)
		return
	var/list/layers = order_layers(I, angles, each)
	var/atom/movable/AM2 = moving ? A : null
	var/datum/climb = !AM2 || alphas || states ? null : fv_atom_climb(AM2)
	if (climb && owner.view_squash != 1)
		fv_run_climbing(I, matrices, angles, each, climb)
		return
	var/list/fade = alphas || !fades.len ? null : fades[I]
	if (fade)
		I.alpha = fade_now(fade)
	if (!straight || I.plane != tp)
		free_view_run(I, matrices, each, alphas, states, layers)
		if (fade)
			fade_run(I)
		else if (climb)
			fv_climb_fade(I, climb)
		return
	var/list/grounds = straight_grounds(angles)
	var/list/slide = ismob(A) ? straight_slide_of(A) : null
	if (slide && matrices.len == 1 && !alphas && !states)
		each = slide[3] + slide[4] - world.time
		matrices = list(matrices[1], matrices[1])
		grounds = list(grounds[1], grounds[1])
		var/nearer = order_slide_rows(A, depth_sin, depth_cos) * TILT_ROW
		if (nearer)
			var/left = order_slide_left(A)
			each = left + world.tick_lag < each ? list(left, world.tick_lag, each - left - world.tick_lag) : list(each, world.tick_lag)
			layers = list(I.layer + nearer, I.layer + nearer, I.layer)
			while (matrices.len <= length(each))
				matrices += matrices[1]
				grounds += grounds[1]
			if (matrices.len > layers.len)
				layers += I.layer
	free_view_run(I, straight_matrices(I, matrices, grounds, each, slide), each, alphas, states, layers)
	if (fade)
		fade_run(I)

/// Converts rotated-plane matrices of image I into straight-plane matrices against grounds.
/datum/free_view/proc/straight_matrices(image/I, list/matrices, list/grounds, each = 0, list/slide = null)
	var/atom/A = I.loc
	var/moving = istype(A, /atom/movable)
	var/list/at = free_view_place(A)
	if (straight_at[A])
		straight_at[A] = at
	if (moving)
		if (!straight_raised_at)
			straight_raised_at = list()
		straight_raised_at[I] = at
		if (free_view_moved && free_view_moved[A])
			if (!straight_since)
				straight_since = list()
			straight_since[A] = at
	var/x = at[1] - straight_x + I.pixel_x
	var/y = at[2] - straight_y + I.pixel_y
	var/right = I.pixel_w
	var/up = I.pixel_z
	if (moving)
		var/atom/movable/M = A
		if (quarter && (M.bound_width > 32 || M.bound_height > 32))
			var/list/hung = wide_corner(A)
			right += hung[1]
			up += hung[2]
		x += M.pixel_x
		y += M.pixel_y
		var/mob/walker = ismob(M) ? M : null
		if (!walker || !fv_step_slide_pending(walker))
			right += M.pixel_w
			up += M.pixel_z
	var/drawn = I.icon || (ismob(A) && (I.pixel_w || I.pixel_z) ? A.icon : null) // a creature wider than its tile: creature_middle()
	if (drawn && drawn != fv_tiles_ic)
		var/list/size = free_view_icon_size(drawn)
		right += (size[1] - 32) / 2
		up += (size[2] - 32) / 2
	var/fx
	var/fy
	if (quarter)
		var/list/from = free_view_screen_offset(x, y, quarter)
		fx = from[1] + right
		fy = from[2] + up
	else
		fx = x + right
		fy = y + up
	var/list/gm = straight_gm_of(matrices, grounds)
	. = list()
	for (var/k = 1 to gm.len)
		x = fx
		y = fy
		if (slide)
			var/list/off = straight_slide_off(slide, free_view_step_at(each, k - 1))
			x += off[1]
			y += off[2]
		var/list/T = gm[k]
		. += matrix(T[1], T[2], T[3] + T[7] * x + T[8] * y,\
			T[4], T[5], T[6] + T[9] * x + T[10] * y)

// ---------------------------------------------------------------------------
// Per-tick straight-plane movement tracking

var/global/list/free_view_straights = null // lazy: views running straight tilt_plane
var/global/list/free_view_moved = null // lazy: atom = old map-pixel place before it moved this tick
var/global/free_view_raised_dirty = FALSE // TRUE when direct step_x/step_y writes happened this tick

/mob/var/tmp/list/straight_slide = null // list(lag_x, lag_y, start_time, duration)

/// Records a step slide animation on this mob for any active straight-plane views.
/// Games call this from their step-lag / glide animation hook.
/mob/proc/free_view_step_slide(lag_x, lag_y, time)
	if (free_view_straights)
		straight_slide = list(lag_x, lag_y, world.time, time)

/// Notes that movable A is about to move from its current tile/step position.
/proc/free_view_note_moved(atom/movable/A)
	if (!free_view_straights || !A)
		return
	if (!free_view_moved)
		free_view_moved = list()
	if (!free_view_moved[A])
		free_view_moved[A] = free_view_place(A)

// Virtual hooks for climb slide interpolation (overridden by PR 3 rising.dm)
/datum/free_view/proc/fv_atom_climb(atom/movable/A)
	return null

/datum/free_view/proc/fv_climb_started(datum/climb)
	return 0

/datum/free_view/proc/fv_climb_is_lift(datum/climb)
	return FALSE

/datum/free_view/proc/fv_climb_slide(datum/climb)
	return null

/datum/free_view/proc/fv_climb_slide_off(datum/climb, later)
	return list(0, 0)

/datum/free_view/proc/fv_climb_slide_steps(datum/climb)
	return list()

/// Returns the active screen-space slide record for mob A, or null.
/datum/free_view/proc/straight_slide_of(atom/A)
	if (!ismob(A))
		return null
	var/mob/M = A
	var/datum/climb = fv_atom_climb(M)
	if (climb)
		return fv_climb_slide(climb)
	var/list/S = M.straight_slide
	if (!S || world.time >= S[3] + S[4])
		return null
	return free_view_screen_offset(S[1], S[2], quarter) + list(S[3], S[4])

/// Returns the screen-space slide offset in later deciseconds as list(right, up).
/datum/free_view/proc/straight_slide_off(list/slide, later = 0)
	if (slide.len > 4)
		return fv_climb_slide_off(slide[5], later)
	var/left = clamp(1 - (world.time + later - slide[3]) / slide[4], 0, 1)
	return list(slide[1] * left, slide[2] * left)

/// Returns the step durations of slide up to its end.
/datum/free_view/proc/straight_slide_steps(list/slide)
	if (slide.len > 4)
		return fv_climb_slide_steps(slide[5])
	return list(slide[3] + slide[4] - world.time)

/// Removes view V from the active straight-plane list.
/proc/free_view_straight_gone(datum/free_view/V)
	if (free_view_straights)
		free_view_straights -= V
		if (!free_view_straights.len)
			free_view_straights = null
	if (!free_view_straights)
		free_view_moved = null
		free_view_raised_dirty = FALSE

/// Advances every active straight-plane view at the end of a tick.
/proc/free_view_straight_tick()
	if (!free_view_straights)
		return
	var/list/moved = free_view_moved
	var/raised_dirty = free_view_raised_dirty
	free_view_moved = list()
	free_view_raised_dirty = FALSE
	for (var/datum/free_view/V as anything in free_view_straights)
		V.straight_step(moved, raised_dirty)

/// Returns TRUE when raised piece's carrier moved since its last straight-plane update.
/datum/free_view/proc/straight_raised_moved(list/piece, list/seen)
	var/image/I = piece[1]
	if (!I || !I.loc || I.plane != tilt_plane)
		return FALSE
	var/list/at = free_view_place(I.loc)
	seen[I] = at
	var/list/was = straight_raised_at ? straight_raised_at[I] : null
	return !was || was[1] != at[1] || was[2] != at[2]

/// Re-runs raised pieces and solids whose carrier moved by pixels this tick.
/datum/free_view/proc/straight_raised(list/angles, each)
	var/list/seen = list()
	var/list/moved = list()
	for (var/turf/T as anything in raised)
		for (var/list/piece as anything in raised[T][2])
			if (straight_raised_moved(piece, seen))
				moved += list(piece)
	for (var/atom/A as anything in solids)
		for (var/list/piece as anything in solids[A][3])
			if (straight_raised_moved(piece, seen))
				moved += list(piece)
	fv_straight_loads(seen, angles, each)
	straight_raised_at = seen
	for (var/list/piece as anything in moved)
		run_raised(piece, angles, each, list())

/// Per-tick straight-plane camera and actor update for this view.
/datum/free_view/proc/straight_step(list/moved, raised_dirty = TRUE)
	var/list/since = straight_since
	straight_since = null
	if (!straight || !owner || !owner.eye || !planes.len)
		return
	var/list/now = straight_middle()
	if (abs(now[1] - straight_x) > STRAIGHT_FAR || abs(now[2] - straight_y) > STRAIGHT_FAR)
		draw()
		return
	var/list/angles = leg_angles()
	var/each = leg_each(angles)
	var/list/slide = straight_slide_of(owner.eye)
	var/panned = straight_panning && straight_pan_step() // the slide goes on by itself from here
	var/datum/climb = fv_view_climb()
	if (climb && (climb != climb_drawn || (fv_climb_is_lift(climb) && (now[1] != straight_eye[1] || now[2] != straight_eye[2]))))
		fv_view_climbs(climb)
		angles = leg_angles()
		each = leg_each(angles)
	else if (climb && (now[1] != straight_eye[1] || now[2] != straight_eye[2]))
		draw()
		return
	else if (now[1] != straight_eye[1] || now[2] != straight_eye[2] || (slide && (panned || slide[3] == world.time)) || (!climb && (owner.pixel_x != straight_pan[1] || owner.pixel_y != straight_pan[2])))
		straight_eye = now
		straight_go(angles, each, slide)
	var/still = angles.len == 1
	for (var/atom/movable/A as anything in straight_at)
		var/list/sh = shown[A]
		var/image/I = creatures[A] || (sh ? sh[FREE_PIC_IMAGE] : null)
		if (!I || QDELETED(A))
			straight_at -= A
			continue
		var/list/was = straight_at[A]
		var/ax
		var/ay
		if (isturf(A.loc))
			ax = A.x * 32 + A.step_x
			ay = A.y * 32 + A.step_y
		else
			var/turf/T = map_turn_atom_turf(A)
			ax = T ? T.x * 32 : 0
			ay = T ? T.y * 32 : 0
		climb = fv_atom_climb(A)
		if (climb)
			if (fv_climb_started(climb) != world.time && ax == was[1] && ay == was[2])
				continue
			straight_at[A] = list(ax, ay)
			if (creatures[A])
				lifts[A] = lift_of(A)
				I.layer = tilt_layer(A, fv_storey_of(A), TILT_CREATURES)
				run_creature(A, I, angles, each, list())
			else
				run_upright(I, angles, each, sh[FREE_PIC_RISE], fv_stood(A), list(), lift_of(A))
			continue
		var/mob/L = ismob(A) ? A : null
		slide = L && (L.straight_slide || fv_atom_climbing(L)) ? straight_slide_of(L) : null
		if (ax != was[1] || ay != was[2] || (slide && slide[3] == world.time))
			straight_at[A] = list(ax, ay)
			if (!still && !creatures[A] && sh && sh[FREE_PIC_STANDS])
				run_picture(A, sh, angles, each, list())
			else
				straight_shift(I, ax - was[1], ay - was[2], slide, angles, each)
	if (moved)
		for (var/atom/movable/A as anything in moved)
			if (straight_at[A] || QDELETED(A))
				continue
			climb = fv_atom_climb(A)
			if (climb && fv_climb_started(climb) == world.time)
				fv_climb_along(A, angles, each)
				continue
			var/list/was = (since ? since[A] : null) || moved[A]
			now = free_view_place(A)
			if (now[1] == was[1] && now[2] == was[2])
				continue
			var/list/pic = shown[A]
			if (!still)
				if (pic && pic[FREE_PIC_STANDS])
					run_picture(A, pic, angles, each, list())
					if (straight_raised_at)
						straight_raised_at[pic[FREE_PIC_IMAGE]] = now
				if (beams[A])
					beam_run(A, beams[A][1], angles, each)
					if (straight_raised_at)
						straight_raised_at[beams[A][1]] = now
				if (solids[A])
					for (var/list/piece as anything in solids[A][3])
						if (piece[8])
							run_raised(piece, angles, each, list())
							if (straight_raised_at)
								straight_raised_at[piece[1]] = now
				continue
			var/list/pictures = list()
			if (pic)
				pictures += pic[FREE_PIC_IMAGE]
			if (beams[A])
				pictures += beams[A][1]
			if (solids[A])
				for (var/list/piece as anything in solids[A][3])
					var/image/P = piece[1]
					pictures += P
					P.layer = tilt_layer(A, piece[6], piece[5])
			fv_row_look(A)
			for (var/image/I as anything in pictures)
				straight_shift(I, now[1] - was[1], now[2] - was[2], null, angles, each)
				if (straight_raised_at)
					straight_raised_at[I] = now
	if (raised_dirty && (raised.len || solids.len || fv_has_vehicle_offset_riders()))
		straight_raised(angles, each)

/// Shifts straight-plane image I when its atom moved by (x, y) map pixels.
/datum/free_view/proc/straight_shift(image/I, x, y, list/slide, list/angles, each)
	if (I.plane != tilt_plane)
		return
	var/mob/M = I.loc
	var/walks = ismob(M) && creatures[M] == I
	var/layer = I.layer
	if (walks)
		layer = tilt_layer(M, fv_storey_of(M), TILT_CREATURES)
		I.layer = layer
	if (walks && angles.len > 1)
		run_creature(M, I, angles, each, list())
		return
	var/list/grounds = straight_grounds(angles)
	var/matrix/G = grounds[grounds.len]
	var/list/by = free_view_screen_offset(x, y, quarter)
	var/matrix/end = matrix(I.transform)
	var/up = 0
	if (walks && climbs.len)
		var/high = lift_of(M)
		up = (high - (lifts[M] || 0)) * tip_of(1)
		lifts[M] = high
	end.Translate((G.a - 1) * by[1] + G.b * by[2], G.d * by[1] + (G.e - 1) * by[2] + up)
	var/all = slide ? slide[3] + slide[4] - world.time : world.tick_lag
	var/edge = up && slide ? climb_edge(M, up, slide, all) : 0
	if (slide)
		var/list/off = straight_slide_off(slide)
		var/matrix/start = matrix(end)
		start.Translate((G.a - 1) * off[1] + G.b * off[2], G.d * off[1] + (G.e - 1) * off[2] - up)
		I.transform = start
	if (depth_trig_for != depth_bearing)
		depth_trig_for = depth_bearing
		depth_sin = sin(depth_bearing)
		depth_cos = cos(depth_bearing)
	var/nearer = walks && slide ? order_slide_rows(M, depth_sin, depth_cos) : 0
	if (nearer || edge)
		if (nearer)
			nearer = layer + nearer * TILT_ROW
			I.layer = nearer
		var/left = nearer ? order_slide_left(M) : 0
		var/list/moments = list(all)
		if (nearer && left + world.tick_lag < all)
			moments = list(left, left + world.tick_lag, all)
		else
			left = all
		if (edge)
			var/at_edge = abs(edge)
			var/k = 1
			while (moments[k] < at_edge)
				k++
			if (moments[k] != at_edge)
				moments.Insert(k, at_edge)
		var/last = 0
		for (var/k = 1 to moments.len)
			var/later = moments[k]
			var/matrix/at = end
			if (later < all)
				var/list/off = straight_slide_off(slide, later)
				at = matrix(end)
				at.Translate((G.a - 1) * off[1] + G.b * off[2], G.d * off[1] + (G.e - 1) * off[2] - up * climb_share(edge, later, all))
			var/on = nearer && later <= left ? nearer : layer
			if (k == 1)
				animate(I, transform = at, layer = on, time = later)
			else
				animate(transform = at, layer = on, time = later - last)
			last = later
		if (nearer && left == all)
			animate(layer = layer, time = world.tick_lag)
	else
		animate(I, transform = end, time = all)
	if (fades[I])
		fade_run(I)

/// Returns the decisecond of a slide of all deciseconds in which mob M, whose height changes by up in it, passes the foot of the steps or the edge of the deck: below 0 when it leaves them, 0 when it goes up or down all the way.
/datum/free_view/proc/climb_edge(mob/M, up, list/slide, all)
	var/list/S = M.straight_slide
	if (slide.len > 4 || !S || !isnull(ground_base))
		return 0
	var/on = fv_on_climb(M)
	if (on ? abs(up - on * tip_of(1)) > 1 : up > 0)
		return 0
	var/far = max(abs(S[1]), abs(S[2]))
	if (far <= 17)
		return 0
	return all * (1 - 16 / far) * (on ? 1 : -1)

/// Returns the share of the way up or down that is left in later deciseconds of a slide of all, with the edge from climb_edge().
/datum/free_view/proc/climb_share(edge, later, all)
	if (edge > 0)
		return later <= edge ? 1 : (all - later) / (all - edge)
	if (edge < 0)
		return later >= -edge ? 0 : 1 + later / edge
	return 1 - later / all

#undef STRAIGHT_FAR
#undef STRAIGHT_PARTS
#undef STRAIGHT_REST
