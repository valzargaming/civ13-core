// Light beams and upright vis_contents emitters on turned and tilted screens.
//
// An upright lamp stays upright while its projected beam lies on the floor and turns
// with the map, anchored at the lamp's emitter point. Games supply beam pairs through
// /datum/free_view virtual hooks so zero game types or .dmi literals live in core.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/beams.dm.

/datum/free_view
	var/list/beams = null // atom = list(beam_image, override_blank_image, spare_atom, hidden_flag)
	var/list/lamps_due = null // atoms whose picture was refreshed since the last beams_update()

/// Returns list(world_beam_atom, spare_beam_atom) for atom A, or null.
/datum/free_view/proc/fv_atom_beam(atom/A)
	return null

/// Returns emitter offset list(right_px, up_px) from tile middle when seen from direction shown.
/datum/free_view/proc/fv_atom_beam_start(atom/A, shown)
	return list(0, 0)

/// Returns TRUE when A's beam vis_contents stands upright over its tile rather than lying on the floor.
/datum/free_view/proc/fv_atom_beam_stands(atom/A)
	return FALSE

/// Reconciles projected beam images with currently shown emitter atoms.
/datum/free_view/proc/beams_update()
	if (!owner)
		return
	var/list/kept = list()
	var/list/gone = list()
	for (var/atom/A as anything in beams)
		var/list/pair = shown[A] ? fv_atom_beam(A) : null
		if (pair && pair[2] == beams[A][3] && (beam_hidden(A) == beams[A][4] || fades_out(beams[A][1])))
			kept[A] = beams[A]
			if (fv_atom_beam_stands(A))
				beam_order(A, beams[A][1])
		else
			gone += beams[A][1]
			gone += beams[A][2]
			lamps_due |= A
	beams = kept
	if (gone.len)
		owner.images -= gone
	for (var/atom/A as anything in lamps_due)
		if (shown[A] && !beams[A])
			take_beam(A)
	lamps_due.Cut()

/// Creates the per-viewer beam wrapper and world-beam override for emitter A.
/datum/free_view/proc/take_beam(atom/A)
	var/list/pair = fv_atom_beam(A)
	if (!pair)
		return
	var/image/I = image(fv_tiles_ic, A, "")
	I.appearance_flags = RESET_TRANSFORM | RESET_COLOR | RESET_ALPHA
	var/hidden = beam_hidden(A)
	if (!hidden)
		I.vis_contents += pair[2]
	if (fv_atom_beam_stands(A))
		beam_order(A, I)
	var/image/none = image(null, pair[1])
	none.override = TRUE
	beams[A] = list(I, none, pair[2], hidden)
	if (shown[A] && fades[shown[A][FREE_PIC_IMAGE]])
		if (fades_out(shown[A][FREE_PIC_IMAGE]))
			fade_along(I, shown[A][FREE_PIC_IMAGE])
		else
			fade_in(I)
	var/list/angles = leg_angles()
	beam_run(A, I, angles, leg_each(angles))
	owner.images += I
	owner.images += none

/// Returns TRUE when A's beam originates behind an upper floor drawn for this viewer, or A itself is left out with its wall/ceiling.
/datum/free_view/proc/beam_hidden(atom/A)
	if (shown[A] && shown[A][FREE_PIC_LOOK] == FREE_PIC_NONE)
		return TRUE
	return owner.view_squash != 1 && fv_has_reader() && floor_hides(A, map_turn_atom_turf(A))

/// Orders an upright beam image among standing things in the lighting of its tile.
/datum/free_view/proc/beam_order(atom/A, image/I)
	if (owner.view_squash == 1)
		I.plane = A.plane
		I.layer = A.layer
		I.color = A.color
		return
	I.plane = tilt_plane
	I.layer = tilt_layer(A, fv_storey_of(A), TILT_THINGS)
	I.color = tilt_lit(A.color, tile_light(map_turn_atom_turf(A)))

/// Animates all active beams through angles.
/datum/free_view/proc/beams_draw(list/angles, each)
	for (var/atom/A as anything in beams)
		beam_run(A, beams[A][1], angles, each)

/// Animates beam image I of emitter A through angles.
/datum/free_view/proc/beam_run(atom/A, image/I, list/angles, each)
	var/list/at = fv_atom_beam_start(A, turn(A.dir, quarter))
	var/rise = shown[A] ? shown[A][FREE_PIC_RISE] : 0
	var/lift = lift_of(A)
	var/list/M = list()
	if (fv_atom_beam_stands(A))
		for (var/k = 1 to angles.len)
			M += free_view_upright(angles[k], 0, null, squash_at(k), lift * tip_of(k))
		run_shown(I, M, angles, each)
		return
	lift -= fv_hill_lift(A)
	for (var/k = 1 to angles.len)
		M += free_view_beam(quarter, angles[k], at, rise, squash_at(k), lift * tip_of(k))
	run_shown(I, M, angles, each)

/// Returns the transform laying a floor beam on a turned/squashed map anchored at upright emitter point at.
/proc/free_view_beam(quarter, off, list/at, rise = 0, squash = 1, lift = 0)
	var/matrix/lamp = free_view_upright(off, rise, null, squash, lift)
	var/x = at[1]
	var/y = at[2] - rise
	var/matrix/M = matrix()
	M.Turn(-quarter)
	M.Translate(lamp.a * x + lamp.b * y + lamp.c, lamp.d * x + lamp.e * y + lamp.f + rise)
	return M
