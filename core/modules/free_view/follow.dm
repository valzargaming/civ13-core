// Vehicle-following camera rotation and swing-arc tracking for turned / 2.5D views.
//
// Keeps the heading of the ship or vehicle underfoot pinned to the top of the screen
// (plus any player-chosen offset), pivots the map around the rider's leaning screen
// position, and swings through multi-step arcs in lockstep with the vehicle.
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/follow.dm.
// Zero game vehicle/craft types, zero client_preference/verbs, selective-include safe.

#define CORE_HAS_FREE_VIEW_FOLLOW 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _FV_FOLLOW_UNDEF_PROC_REF 1
#endif

#define FREE_VIEW_FOLLOW_PIECES 20 // target straight segments per vehicle swing
#define FREE_VIEW_FOLLOW_LEAST 0.5 // minimum deciseconds per swing segment

var/global/free_view_following = 0 // count of active views following a vehicle

/datum/free_view
	var/follow_off = 0 // player's chosen angular offset off vehicle bow
	var/aboard = FALSE // TRUE once aligned with the vehicle underfoot
	var/pivot_x = 0 // rider screen pixel offset from tile middle (map rotation pivot)
	var/pivot_y = 0
	var/lean = 0 // current vehicle lean in degrees
	var/list/leaning = null // atoms currently drawn leaning with the vehicle
	var/list/swing_nodes = null // cumulative decisecond timestamps of swing segment ends

// ---------------------------------------------------------------------------
// Virtual vehicle-follow adapter hooks (overridden by games with vehicles/ships)

/// Returns the vehicle/craft currently underfoot for owner, or null when ashore.
/datum/free_view/proc/fv_follow_vehicle()
	return null

/// Returns the current heading bearing (degrees clockwise from north) of vehicle V, or null.
/datum/free_view/proc/fv_follow_vehicle_bearing(V)
	return null

/// Returns the current lean angle in degrees of vehicle V.
/datum/free_view/proc/fv_follow_vehicle_tilt(V)
	return 0

/// Returns the assoc list of atoms currently drawn leaning with vehicle V, or null.
/datum/free_view/proc/fv_follow_leaning_set(V)
	return null

/// Returns list(px_x, px_y) rider pivot offset on quarter_dir for vehicle V.
/datum/free_view/proc/fv_follow_rider_offset(V, quarter_dir)
	return list(0, 0)

/// Returns the deck lean angle in degrees affecting mob M, or 0.
/datum/free_view/proc/fv_follow_deck_lean(mob/M)
	return 0

/// Returns TRUE while the vehicle is mid-turn and follow_update() should defer until done.
/datum/free_view/proc/fv_follow_is_held()
	return FALSE

/// Returns and clears any pending swing-camera tuple list(time, ..., dx, dy, angle) for owner, or null.
/datum/free_view/proc/fv_take_swing_camera()
	return null

/// Returns the number of swing steps for a turn of angle over span.
/datum/free_view/proc/fv_turn_swing_steps(angle, span)
	return 1

/// Returns list(step_duration, ...) for step k of steps over total time.
/datum/free_view/proc/fv_turn_swing_piece(k, steps, time)
	return list(steps > 0 ? time / steps : time)

// ---------------------------------------------------------------------------
// /datum/free_view follow overrides

/datum/free_view/fv_on_follow_destroy()
	if (follow)
		follow = FALSE
		free_view_following = max(0, free_view_following - 1)

/// Enables or disables following the vehicle underfoot.
/datum/free_view/proc/set_follow(on)
	on = !!on
	if (follow == on)
		return
	follow = on
	free_view_following = max(0, free_view_following + (on ? 1 : -1))
	follow_off = 0
	aboard = FALSE
	own_turn = FALSE
	if (on)
		fv_follow_update()
	else if (owner)
		turn_by(0)

/datum/free_view/fv_follow_bearing()
	var/V = fv_follow_vehicle()
	return V ? fv_follow_vehicle_bearing(V) : null

/// Returns TRUE while a turn leg is currently animating.
/datum/free_view/proc/turning()
	return turn_time > 0 && world.time < turn_start + turn_time

/datum/free_view/fv_pivot_update()
	var/V = follow && aboard && owner ? fv_follow_vehicle() : null
	lean = V ? fv_follow_vehicle_tilt(V) : 0
	leaning = V ? fv_follow_leaning_set(V) : null
	var/list/at = V ? fv_follow_rider_offset(V, map_turn_angle2dir(quarter)) : list(0, 0)
	if (at[1] == pivot_x && at[2] == pivot_y)
		return FALSE
	pivot_x = at[1]
	pivot_y = at[2]
	return TRUE

/datum/free_view/fv_stood(atom/A)
	if (!lean || !leaning || !leaning[A] || !A.transform)
		return A.transform
	var/matrix/M = matrix(A.transform)
	M.Turn(-lean)
	return M

/datum/free_view/fv_stood_person(mob/M)
	var/leans = lean ? fv_follow_deck_lean(M) : 0
	if (!leans)
		return null
	var/matrix/T = matrix()
	T.Turn(-leans)
	return T

/datum/free_view/fv_follow_update()
	if (!follow || !owner || !owner.mob)
		return
	if (fv_follow_is_held())
		return
	if (held || turning())
		return
	var/bearing = fv_follow_bearing()
	if (isnull(bearing))
		if (aboard)
			aboard = FALSE
			own_turn = FALSE
			turn_by(0)
		return
	if (own_turn)
		own_turn = FALSE
		follow_off = map_turn_fold(turn_to - bearing)
	var/left = map_turn_fold(bearing + follow_off - turn_to)
	if (!aboard)
		aboard = TRUE
		turn_by(left)
		return
	if (abs(left) < 0.05 && !fv_pivot_update())
		return
	if (abs(left) > 20)
		turn_by(left)
		return
	goal = turn_to + left
	start_leg(goal)

/// Swings this view round with the vehicle underfoot through angle degrees over time.
/datum/free_view/proc/follow_swing(angle, time, span, apply = TRUE)
	if (!follow || !aboard || !angle || time <= 0 || fv_flat())
		return FALSE
	var/bearing = fv_follow_bearing()
	if (isnull(bearing))
		return FALSE
	if (leg_timer)
		deltimer(leg_timer)
		leg_timer = null
	var/now = bearing_now()
	var/end = now - angle
	if (!held && !own_turn)
		end += map_turn_fold(bearing + follow_off - end)
	turn_from = now
	turn_to = end
	goal = end
	turn_start = world.time
	turn_time = time
	var/steps = fv_turn_swing_steps(angle, span)
	var/list/S = fv_take_swing_camera()
	if (S && S[1] == world.time)
		swing = list(steps, S[6], S[7], S[8])
	else
		swing = list(steps, 0, 0, 0)
	swing_nodes = follow_swing_nodes(time, steps)
	var/next = free_view_quarter(end)
	if (next != quarter)
		cross(next)
	fv_pivot_update()
	draw()
	if (apply)
		fv_on_leg_drawn()
	leg_timer = addtimer(CALLBACK(src, PROC_REF(next_leg)), time, TIMER_STOPPABLE)
	return TRUE

/// Updates the active swing pivot arc after the rider steps mid-swing.
/datum/free_view/proc/follow_walked(list/arc)
	if (!swing || !turning() || turn_start != arc[1] || swing[1] != arc[3])
		return
	swing[2] = arc[6]
	swing[3] = arc[7]
	swing[4] = arc[8]
	draw()

/datum/free_view/fv_swing_share(elapsed)
	return fv_turn_swing_done(elapsed, turn_time, swing[1]) / swing[1]

/datum/free_view/fv_swing_angles()
	var/end = off_quarter(turn_to)
	var/gone = world.time - turn_start
	var/list/moments = list(gone)
	if (tip_left())
		var/left = turn_time - gone
		var/pieces = max(1, -round(-left / FREE_VIEW_FOLLOW_LEAST))
		tip_samples(left, pieces)
		for (var/k = 1 to pieces)
			moments += gone + left * k / pieces
	else
		tip_samples(0, 0)
		for (var/at in swing_nodes)
			if (at > gone + 0.01)
				moments += at
	. = list()
	swing_done = list()
	swing_each = list()
	for (var/k = 1 to moments.len)
		var/done = fv_turn_swing_done(moments[k], turn_time, swing[1])
		swing_done += done
		. += end - (turn_to - turn_from) * (1 - done / swing[1])
		if (k > 1)
			swing_each += moments[k] - moments[k - 1]
	swing_left = .

/// Computes cumulative decisecond endpoints of straight swing segments across time and steps.
/datum/free_view/proc/follow_swing_nodes(time, steps)
	. = list(0)
	var/most = max(time / FREE_VIEW_FOLLOW_PIECES, FREE_VIEW_FOLLOW_LEAST)
	var/begin = 0
	for (var/k = 1 to steps)
		var/list/part = fv_turn_swing_piece(k, steps, time)
		var/pieces = max(1, -round(-part[1] / most))
		for (var/n = 1 to pieces)
			. += begin + part[1] * n / pieces
		begin += part[1]
	.[length(.)] = time

/datum/free_view/fv_pivot_at(k)
	if (!swing || !swing_done)
		return list(pivot_x, pivot_y)
	var/done = swing_done[min(k, swing_done.len)]
	var/steps = swing[1]
	var/first = clamp(round(done), 0, steps)
	var/list/from = fv_turn_swing_offset(swing[2], swing[3], -swing[4] * (steps - first) / steps)
	var/list/to_at = fv_turn_swing_offset(swing[2], swing[3], -swing[4] * (steps - min(first + 1, steps)) / steps)
	var/part = done - first
	var/list/at = free_view_screen_offset((from[1] + (to_at[1] - from[1]) * part) * world.icon_size, (from[2] + (to_at[2] - from[2]) * part) * world.icon_size, quarter)
	return list(pivot_x + at[1], pivot_y + at[2])

#undef FREE_VIEW_FOLLOW_PIECES
#undef FREE_VIEW_FOLLOW_LEAST
#ifdef _FV_FOLLOW_UNDEF_PROC_REF
#undef PROC_REF
#undef _FV_FOLLOW_UNDEF_PROC_REF
#endif
