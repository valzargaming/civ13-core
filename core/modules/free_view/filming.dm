// Ramped cinematic circle-camera controller for arbitrary-angle / 2.5D views.
//
// Rotates a client's view smoothly through a configurable arc with ramp-in, steady cruise,
// and ramp-out speed segments while optionally hiding the HUD plane and lifting edge masks
// over it.
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/filming.dm.
// Zero admin verbs, zero /obj/screen, zero SET_LAZY (uses WEAKREF), selective-include safe.

#define CORE_HAS_FREE_VIEW_FILMING 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _FV_FILM_UNDEF_PROC_REF 1
#endif

#define FILM_RAMP_PARTS 4 // speed ramp steps at shot start and end

/// Returns the HUD plane master atom to hide during cinematic filming for client C, or null.
/datum/core_hooks/proc/film_camera_hud_plane(client/C)
	return null

/client/var/tmp/datum/film_camera/film_camera = null // owned

/datum/free_view/fv_film_camera()
	return !!(owner && owner.film_camera)

/// One ramped circling camera shot on a client's free_view.
/datum/film_camera
	var/client/owner = null
	var/degrees = 90 // clockwise when positive
	var/seconds = 8
	var/begin = 0 // starting bearing in degrees clockwise from north
	var/wait = 4 // seconds held still before and after the turn
	var/ramp = 1 // seconds spent ramping up and down
	var/clear = TRUE // hides HUD plane master while filming
	var/list/parts = null // remaining list(list(degrees, deg_per_ds), ...)
	var/timer = null
	var/datum/weakref/hidden_plane_ref = null // WEAKREF to hidden HUD plane master
	var/hid_buttons = FALSE // TRUE while edge masks were lifted over hidden HUD plane

/datum/film_camera/New(client/C)
	..()
	owner = C

/datum/film_camera/Destroy()
	if (timer)
		deltimer(timer)
		timer = null
	show_buttons()
	if (owner && owner.film_camera == src)
		owner.film_camera = null
	owner = null
	return ..()

/// Splits a turn of degrees over seconds with ramp seconds of acceleration/deceleration
/// into list(list(segment_degrees, deg_per_ds), ...).
/proc/film_turn_parts(degrees, seconds, ramp)
	ramp = clamp(ramp, 0, seconds / 2)
	var/rate = abs(degrees) / max(1, (seconds - ramp) * 10)
	var/way = map_turn_sign(degrees)
	var/list/up = list()
	var/list/down = list()
	if (ramp)
		for (var/k = 1 to FILM_RAMP_PARTS)
			var/part_rate = rate * (k - 0.5) / FILM_RAMP_PARTS
			var/list/part = list(list(way * part_rate * ramp * 10 / FILM_RAMP_PARTS, part_rate))
			up += part
			down = part + down
	return up + list(list(way * rate * (seconds - ramp * 2) * 10, rate)) + down

/// Begins the cinematic shot. Returns FALSE when the client's view cannot turn.
/datum/film_camera/proc/start()
	var/datum/free_view/V = owner ? owner.free_view_get() : null
	if (!V)
		return FALSE
	V.held = 0
	V.turn_to(begin, 45)
	if (clear)
		hide_buttons()
	parts = film_turn_parts(degrees, seconds, ramp)
	timer = addtimer(CALLBACK(src, PROC_REF(next_part)), max(1, wait) * 10, TIMER_STOPPABLE)
	return TRUE

/// Advances to the next speed segment or schedules finish() after the final hold.
/datum/film_camera/proc/next_part()
	timer = null
	var/datum/free_view/V = owner ? owner.free_view_get() : null
	if (!V)
		qdel(src)
		return
	if (!parts || !parts.len)
		timer = addtimer(CALLBACK(src, PROC_REF(finish)), wait * 10, TIMER_STOPPABLE)
		return
	var/list/part = parts[1]
	parts.Cut(1, 2)
	var/turn = part[1]
	if (!parts.len)
		turn = map_turn_fold(begin + degrees - V.bearing_now())
	var/time = part[2] ? abs(part[1]) / part[2] : 0
	if (time)
		V.turn_by(turn, abs(turn) / time)
	timer = addtimer(CALLBACK(src, PROC_REF(next_part)), max(world.tick_lag, time), TIMER_STOPPABLE)

/// Ends the shot and restores any hidden HUD plane.
/datum/film_camera/proc/finish()
	timer = null
	qdel(src)

/// Hides the HUD plane master returned by core_hooks().film_camera_hud_plane() and lifts edge masks above it.
/datum/film_camera/proc/hide_buttons()
	if (!owner)
		return
	var/atom/movable/P = core_hooks().film_camera_hud_plane(owner)
	if (!istype(P) || !P.alpha)
		return
	hidden_plane_ref = WEAKREF(P)
	hid_buttons = TRUE
	P.alpha = 0
	cover_plane(core_hooks().free_view_hud_plane() + 1)

/// Restores the previously hidden HUD plane master and returns edge masks to their own plane.
/datum/film_camera/proc/show_buttons()
	var/atom/movable/P = hidden_plane_ref ? hidden_plane_ref.resolve() : null
	hidden_plane_ref = null
	if (istype(P) && !QDELETED(P))
		P.alpha = 255
	if (hid_buttons)
		hid_buttons = FALSE
		cover_plane(core_hooks().free_view_edge_plane())

/// Moves the active /datum/map_turn/free_view edge masks to plane number.
/datum/film_camera/proc/cover_plane(number)
	var/datum/free_view/V = owner ? owner.free_view : null
	var/datum/map_turn/free_view/T = V ? V.fv_get_turner() : null
	if (!istype(T))
		return
	T.edge_plane = number
	if (T.edges)
		for (var/atom/movable/free_view_edge/E in T.edges)
			E.plane = number

/// Starts a ramped circling camera shot on this client. Returns FALSE if the view cannot turn.
/client/proc/free_view_film_circle(degrees, seconds, begin = 0, clear = TRUE, wait = 4, ramp = 1)
	if (film_camera)
		qdel(film_camera)
	var/datum/film_camera/F = new(src)
	F.degrees = clamp(degrees, -3600, 3600)
	F.seconds = clamp(seconds, 1, 600)
	F.begin = map_turn_angle_norm(begin)
	F.clear = clear
	F.wait = clamp(wait, 0, 60)
	F.ramp = max(0, ramp)
	film_camera = F
	if (!F.start())
		qdel(F)
		return FALSE
	return TRUE

#undef FILM_RAMP_PARTS
#ifdef _FV_FILM_UNDEF_PROC_REF
#undef PROC_REF
#undef _FV_FILM_UNDEF_PROC_REF
#endif
