// Continuous per-leg layer ordering for tilted 2.5D turns.
//
// Nearer things draw over farther ones by a layer keyed to the screen's bearing.
// Animating layer along with transform through every step of a turn leg avoids
// mid-turn floor/table clipping without flooding the client with discrete updates.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/order.dm.

/datum/free_view
	var/list/leg_nodes = null // angles draw() laid the leg in hand out in
	var/leg_nodes_at = 0 // world.time when leg_nodes was recorded
	var/leg_nodes_each = 0 // deciseconds between consecutive leg_nodes
	var/list/leg_left = null // remainder returned by leg_rest()
	var/leg_left_first = 0 // time to the first step of leg_left
	var/looked_sides = null // leg_sides() at the last look
	var/look_bearing = 0 // bearing at the last look
	var/order_x = 0 // reference tile x for the leg in hand
	var/order_y = 0 // reference tile y for the leg in hand
	var/list/order_leg = null // angles the leg was laid out in
	var/depth_sin = 0 // cached sin(depth_bearing)
	var/depth_cos = 1 // cached cos(depth_bearing)
	var/depth_trig_for = null // depth_bearing that depth_sin/depth_cos match
	var/list/order_angles = null // angles order_steps was built for
	var/list/order_steps = null // list(list(dsin, dcos), ...) relative to depth_bearing
	var/list/order_steps_row = null // order_steps pre-multiplied by TILT_ROW
	var/list/order_shift = null // temporary per-draw delta list(dsin, dcos, dzero, was_bearing)

/// Returns the remaining angles of leg_nodes from now so mid-leg pictures stay in lockstep.
/datum/free_view/proc/leg_rest()
	if (!leg_nodes || leg_nodes.len < 2 || leg_nodes_each <= 0)
		return list(off_quarter(turn_to))
	var/gone = max(0, (world.time - leg_nodes_at) / leg_nodes_each)
	var/k = min(round(gone), leg_nodes.len - 2)
	var/part = clamp(gone - k, 0, 1)
	leg_left_first = (1 - part) * leg_nodes_each
	. = list(leg_nodes[k + 1] + (leg_nodes[k + 2] - leg_nodes[k + 1]) * part)
	for (var/n = k + 2 to leg_nodes.len)
		. += leg_nodes[n]
	leg_left = .
	tips = null

/// Returns the step duration for angles: a number, or a list whose last element repeats.
/datum/free_view/proc/leg_each(list/angles)
	if (angles == leg_left)
		return list(leg_left_first, leg_nodes_each)
	if (angles == swing_left && angles.len > 1)
		return swing_each
	return angles.len > 1 ? (turn_start + turn_time - world.time) / (angles.len - 1) : 0

/// Returns elapsed deciseconds up to step k for a scalar or list each.
/proc/free_view_step_at(each, k)
	if (!islist(each))
		return each * k
	. = 0
	var/list/L = each
	for (var/n = 1 to min(k, L.len))
		. += L[n]
	if (k > L.len)
		. += (k - L.len) * L[L.len]

/// Returns the duration of step k for a scalar or list each.
/proc/free_view_step_time(each, k)
	if (!islist(each))
		return each
	var/list/L = each
	return L.len ? L[min(k, L.len)] : 0

/// Converts unordered decisecond timestamps into sorted step durations.
/proc/free_view_steps(list/moments)
	. = list()
	var/list/left = moments.Copy()
	var/last = 0
	while (left.len)
		var/next = min(left)
		left -= next
		if (next > last + 0.001)
			. += next - last
			last = next

/// Advances the reference depth order to the end of the leg in hand before running TILT_PLANE pictures.
/datum/free_view/proc/order_begin(list/angles)
	order_angles = null
	order_steps = null
	order_steps_row = null
	order_leg = null
	order_shift = null
	if (!owner || owner.view_squash == 1 || !centre)
		return
	var/was = depth_bearing
	var/was_zero = depth_zero
	var/ordered = raised_for == order_key()
	depth_bearing = map_turn_angle_norm(quarter + angles[angles.len])
	depth_trig_for = depth_bearing
	depth_sin = sin(depth_bearing)
	depth_cos = cos(depth_bearing)
	depth_zero = free_view_depth_key(centre, depth_bearing)
	order_x = centre.x
	order_y = centre.y
	if (angles.len > 1 && !swing)
		order_leg = angles
	if (was != depth_bearing || was_zero != depth_zero)
		order_shift = list(depth_sin - sin(was), depth_cos - cos(was), depth_zero - was_zero, was)
	if (ordered)
		raised_for = order_key()

/// Returns a signature key for the current depth ordering.
/datum/free_view/proc/order_key()
	return "[depth_bearing],[depth_zero]"

/// Returns per-step (dsin, dcos) deltas relative to depth_bearing for angles, or null if constant.
/datum/free_view/proc/order_through(list/angles)
	if (depth_trig_for != depth_bearing)
		depth_trig_for = depth_bearing
		depth_sin = sin(depth_bearing)
		depth_cos = cos(depth_bearing)
	if (order_angles == angles)
		return order_steps
	order_angles = angles
	order_steps = null
	order_steps_row = null
	var/s = depth_sin
	var/c = depth_cos
	var/list/steps = list()
	var/list/steps_row = list()
	var/turns = FALSE
	for (var/off in angles)
		var/list/at = order_direction(off)
		var/ds = at[1] - s
		var/dc = at[2] - c
		if (abs(ds) > 0.0001 || abs(dc) > 0.0001)
			turns = TRUE
			steps += list(list(ds, dc))
			steps_row += list(list(ds * TILT_ROW, dc * TILT_ROW))
		else
			steps += list(list(0, 0))
			steps_row += list(list(0, 0))
	if (turns)
		order_steps = steps
		order_steps_row = steps_row
	return order_steps

/// Returns order_steps pre-multiplied by TILT_ROW for angles, or null when layers stay constant.
/datum/free_view/proc/order_through_row(list/angles)
	if (order_angles != angles)
		order_through(angles)
	return order_steps_row

/// Returns the piecewise-linear (sin, cos) matching animated pictures at offset off.
/datum/free_view/proc/order_direction(off)
	if (order_leg)
		var/parts = order_leg.len - 1
		var/whole = order_leg[parts + 1] - order_leg[1]
		var/at = whole ? (off - order_leg[1]) / whole * parts : -1
		if (at >= 0 && at < parts)
			var/k = round(at)
			var/first = quarter + order_leg[k + 1]
			var/next = quarter + order_leg[k + 2]
			var/part = at - k
			return list(sin(first) + (sin(next) - sin(first)) * part, cos(first) + (cos(next) - cos(first)) * part)
	return list(sin(quarter + off), cos(quarter + off))

/// Updates image I's base layer for the order shift adopted by draw().
/datum/free_view/proc/order_bring(image/I)
	if (!order_shift || I.plane != tilt_plane || !I.loc)
		return
	var/atom/A = I.loc
	I.layer -= (A.x * order_shift[1] + A.y * order_shift[2] + order_shift[3]) * TILT_ROW
	if (order_is_wide(A))
		I.layer += (order_wide_rows(A, depth_sin, depth_cos) - order_wide_rows(A, depth_sin - order_shift[1], depth_cos - order_shift[2])) * TILT_ROW
	if (fv_order_turns_in_tile(A))
		I.layer += (fv_order_in_tile(A, depth_bearing) - fv_order_in_tile(A, order_shift[4])) * TILT_ROW
	I.layer += order_inside(A, order_shift[1], order_shift[2])

/// Returns sub-tile depth layer offset for a mob stepping inside its tile.
/proc/order_inside(atom/A, s, c)
	if (!ismob(A) || !isturf(A.loc))
		return 0
	var/mob/M = A
	return -clamp((M.step_x * s + M.step_y * c) / 32, -1, 1) * TILT_PART * 0.1

/// Returns how many layers nearer than at the end of the leg A goes at step k of order_steps.
/datum/free_view/proc/order_in_tile_step(atom/A, k)
	var/list/step = order_steps[k]
	return (fv_order_in_tile(A, arctan(depth_cos + step[2], depth_sin + step[1])) - fv_order_in_tile(A, depth_bearing)) * TILT_ROW

/// Returns TRUE when A covers more than one 32x32 tile.
/proc/order_is_wide(atom/A)
	if (!istype(A, /atom/movable))
		return FALSE
	var/atom/movable/AM = A
	return AM.bound_width > 32 || AM.bound_height > 32

/// Returns how many rows nearer than A's origin tile its nearest bounding tile lies.
/proc/order_wide_rows(atom/A, s, c)
	if (!order_is_wide(A))
		return 0
	var/atom/movable/AM = A
	return max(0, (1 - AM.bound_width / 32) * s) + max(0, (1 - AM.bound_height / 32) * c)

/// Returns how many rows nearer than its own tile the tile is that a mob in slide S has just left, or 0 when it lies farther. s and c are the sine and cosine of the bearing.
/proc/order_rows_left(list/S, s, c)
	var/east = -S[1] * s
	var/north = -S[2] * c
	// Less than a whole tile is what was left of the step before when this one began. It never sets the mob back: it stands on the tile it leaves, and that tile's raised floor would be drawn over its legs.
	if (abs(S[1]) < 31 && east < 0)
		east = 0
	if (abs(S[2]) < 31 && north < 0)
		north = 0
	return max(0, (east + north) / 32)

/// Returns how many rows nearer the previous tile of a sliding mob lies so raised floors/car sills do not clip its legs.
/datum/free_view/proc/order_slide_rows(atom/A, s, c, later = 0)
	if (!ismob(A))
		return 0
	var/mob/M = A
	var/list/S = M.straight_slide
	if (!S || world.time + later >= S[3] + S[4])
		return 0
	var/list/sill = order_sill(M)
	if (!sill)
		return fv_car_over(M.loc) ? 0 : order_rows_left(S, s, c)
	if (world.time + later >= sill[3])
		return 0
	. = -(sill[1] * s + sill[2] * c)
	if (. < 0 && fv_car_over(M.loc))
		return 0

/// Returns how many deciseconds from now order_slide_rows() holds for sliding mob M.
/datum/free_view/proc/order_slide_left(mob/M)
	var/list/S = M.straight_slide
	if (!S)
		return 0
	var/list/sill = order_sill(M)
	return max(0, (sill ? sill[3] : S[3] + S[4]) - world.time)

/// Returns list(tiles_east, tiles_north, moment) when sliding mob M crosses a car sill boundary, or null.
/datum/free_view/proc/order_sill(mob/M)
	var/list/S = M.straight_slide
	var/turf/T = M.loc
	if (!isturf(T))
		return null
	var/from_x = round((M.step_x + S[1]) / 32, 1)
	var/from_y = round((M.step_y + S[2]) / 32, 1)
	var/inside = !!fv_car_over(T)
	for (var/n = 1 to max(abs(from_x), abs(from_y)))
		var/east = clamp(from_x, -n, n)
		var/north = clamp(from_y, -n, n)
		if (!!fv_car_over(locate(T.x + east, T.y + north, T.z)) == inside)
			continue
		var/across = abs(S[1]) > abs(S[2])
		var/off = abs(across ? M.step_x + S[1] : M.step_y + S[2]) - (n * 32 - 16)
		return list(east, north, S[3] + S[4] * clamp(off / max(1, abs(across ? S[1] : S[2])), 0, 1))
	return null

/// Returns picture I's layer at each of angles, or null when layers stay constant.
/datum/free_view/proc/order_layers(image/I, list/angles, each = 0)
	var/atom/A = I.loc
	if (!owner || owner.view_squash == 1 || I.plane != tilt_plane || !A)
		return null
	var/list/steps = order_through(angles)
	if (!steps)
		return null
	var/list/slide = ismob(A) ? straight_slide_of(A) : null
	var/wide = order_is_wide(A)
	var/in_tile = fv_order_turns_in_tile(A)
	. = list()
	for (var/k = 1 to steps.len)
		var/list/step = steps[k]
		var/layer = I.layer - ((A.x - order_x) * step[1] + (A.y - order_y) * step[2]) * TILT_ROW
		if (wide)
			layer += (order_wide_rows(A, depth_sin + step[1], depth_cos + step[2]) - order_wide_rows(A, depth_sin, depth_cos)) * TILT_ROW
		if (in_tile)
			layer += order_in_tile_step(A, k)
		if (slide)
			layer += order_slide_rows(A, depth_sin + step[1], depth_cos + step[2], free_view_step_at(each, k - 2)) * TILT_ROW
		layer += order_inside(A, step[1], step[2])
		. += layer
