// Transform-riding flat pictures and in-place repainting for moving/rotating platforms.
//
// A flat picture on a leaning or swinging deck inherits its atom's own transform
// (leaving RESET_TRANSFORM cleared) so it rides smoothly without rebuilding per degree,
// and repaints in place across quarter crossings and vehicle turns so active swings
// never drop mid-animation.
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/lying.dm.
// Selective-include safe: zero game types, zero bare clients or cardinal globals.

#define CORE_HAS_FREE_VIEW_LYING 1

/datum/free_view
	var/list/ways_sent = null // lazy: "icon ref-state" = TRUE for precached 4-way looks

// ---------------------------------------------------------------------------
// Virtual hook for atoms whose 4-way sprites should be precached ahead of turns

/// Returns TRUE when movable A rotates with a vehicle and should precache all 4 facings.
/datum/free_view/proc/fv_atom_swings(atom/movable/A)
	return FALSE

// ---------------------------------------------------------------------------
// Pure riding / repaint helpers

/// Returns TRUE when a picture on an atom with transform T can inherit T and compose a quarter turn.
/proc/free_view_rides(matrix/T)
	return !T || (abs(T.a - T.e) < 0.001 && abs(T.b + T.d) < 0.001 && !T.c && !T.f)

/// Returns A's appearance stripped of transform and pixel_x/y so lean-only changes stay equal.
/proc/free_view_core(atom/A)
	var/mutable_appearance/M = new(A)
	M.transform = null
	M.pixel_x = 0
	M.pixel_y = 0
	return M.appearance

/// Repaints existing lying image old in place with newly generated pic, avoiding drop/re-add flicker.
/proc/free_view_repaint(image/free_view_picture/old, list/pic)
	var/image/free_view_picture/I = pic[FREE_PIC_IMAGE]
	old.appearance = I.appearance
	old.dir = I.dir
	old.override = TRUE
	old.core = I.core
	old.wheels_off = I.wheels_off
	old.turns = I.turns
	old.icon_dx = I.icon_dx
	old.icon_dy = I.icon_dy
	pic[FREE_PIC_IMAGE] = old

/// Notifies all active free_views that things in was_at just rotated with a vehicle.
/proc/free_view_swung(list/was_at, list/dirs, angle, time, steps, px, py)
	for (var/client/C in core_hooks().free_view_clients())
		if (C.free_view)
			C.free_view.fv_swing_rows(was_at, angle, time, steps, px, py)
			C.free_view.swung(was_at)
			C.free_view.fv_swing_solids(was_at, dirs, angle, time, steps)
			C.free_view.fv_swing_raised(was_at, angle, time, steps, px, py)
			C.free_view.fv_rows_look(was_at)

// ---------------------------------------------------------------------------
// /datum/free_view lying overrides

/datum/free_view/fv_rides(matrix/T)
	return free_view_rides(T)

/datum/free_view/fv_core_appearance(atom/A)
	return free_view_core(A)

/datum/free_view/fv_lying_same(atom/A, image/free_view_picture/I)
	return istype(I) && I.core && free_view_rides(A.transform) && I.wheels_off == fv_lying_wheels_off(A) && I.core == free_view_core(A)

/datum/free_view/fv_repaint_picture(image/old_img, list/pic)
	free_view_repaint(old_img, pic)

/// Repaints lying pictures in things whose dir changed during a vehicle turn.
/datum/free_view/proc/swung(list/things)
	if (!owner || !shown.len || (!quarter && owner.view_squash == 1))
		return
	for (var/atom/movable/A as anything in things)
		var/list/had = shown[A]
		if (!had || had[FREE_PIC_STANDS] || had[FREE_PIC_LOOK] == FREE_PIC_NONE)
			continue
		if (had[FREE_PIC_DIR] == A.dir || QDELETED(A))
			continue
		var/list/pic = lying_picture(A, TRUE)
		free_view_repaint(had[FREE_PIC_IMAGE], pic)
		shown[A] = pic

/datum/free_view/fv_turns_ahead(atom/movable/A)
	. = list()
	if (!fv_atom_swings(A))
		return
	. += ways_ahead(A.icon, A.icon_state)
	for (var/piece in A.overlays)
		var/mutable_appearance/P = piece
		if (istype(P))
			. += ways_ahead(P.icon, P.icon_state)

/// Returns 4-way cut appearances for icon/state once per viewer to avoid turn-time blanking.
/datum/free_view/proc/ways_ahead(from, state)
	. = list()
	if (!from)
		return
	if (!ways_sent)
		ways_sent = list()
	var/key = "\ref[from]-[state]"
	if (ways_sent[key])
		return
	ways_sent[key] = TRUE
	for (var/way in free_view_cardinals())
		var/image/I = image(free_view_cut_icon(from, state, way))
		. += I.appearance
