// Moving limbs on a turned map (limb_rig.dm). The client turns every picture with the map: to a player whose map is
// turned a quarter, somebody facing south shows their side. The pieces of a rig are cut and moved for one side of the
// body, so every quarter that some player near has turned to gets a second rig, made when that player first looks
// (seen_from). The game shows it to them from its render_target.
//
// A second rig never decides anything. Whatever moves the limbs asks rigs() for the first one and the others, and
// gives each the pose for its own facing.

/// Tenths of a second a side is kept after the last player looked from there.
#define LIMB_VIEW_KEPT 100

/obj/effect/limb_rig
	/// How far clockwise the map is turned for the players this rig is for, in degrees, and the rigs for those it is turned for.
	var/tmp/by = 0
	var/tmp/list/views = null // owned
	/// When a player last looked from this side, and when a view between two sides last went by it (limb_between.dm).
	var/tmp/looked = 0
	var/tmp/needed = 0
	/// Whether the rig hangs on its mob, for the players to have.
	var/tmp/hung = TRUE

/// Returns the rig for players whose map is turned by so many degrees, made now if need be. The game calls it for as long as one of them looks.
/obj/effect/limb_rig/proc/seen_from(degrees)
	if (!degrees || !owner)
		return src
	for (var/obj/effect/limb_rig/V in views)
		if (V.by == degrees)
			V.looked = world.time
			if (!V.hung)
				V.hang(TRUE)
				V.resume(src)
			return V
	var/datum/limb_state/state = core_hooks().limb_state(owner)
	if (!state)
		return src
	var/obj/effect/limb_rig/V = new type(null, owner, state, degrees)
	V.looked = world.time
	V.to_picture(TRUE)
	LAZYADD(views, V)
	V.follow(src)
	V.hem = hem
	V.wide = wide
	dress(state, V)
	V.join_in(src)
	return V

/// Returns this rig and those for turned maps, which are told what it is doing. One that nobody has looked at for a while goes.
/obj/effect/limb_rig/proc/rigs()
	. = list(src)
	for (var/obj/effect/limb_between/B in betweens?.Copy())
		B.keep()
	for (var/obj/effect/limb_rig/V in views?.Copy())
		if (world.time > max(V.looked, V.needed) + LIMB_VIEW_KEPT)
			views -= V
			qdel(V)
			continue
		V.follow(src)
		. += V

/// Has the players get this rig of a turned map or not.
/obj/effect/limb_rig/proc/hang(on)
	hung = on
	var/list/all = cut_up ? list(src) : hidden_pictures() + src
	if (on)
		owner.vis_contents |= all
	else
		owner.vis_contents -= hidden_pictures() + src

/// Puts the pieces, which nobody had and so were not moved, where they are in what the first rig is in the middle of.
/obj/effect/limb_rig/proc/resume(obj/effect/limb_rig/main)
	quiet = TRUE // the views between go on as they are
	var/list/going_on = move_now
	var/looping = loop_running
	settle()
	if (looping && mode == LIMBS_GAIT && gait)
		gait_loop(main.gait_phase(), main.gait_round, main.arms_busy())
	else
		catch_up()
		move_now = going_on
	quiet = FALSE

/// Draws this rig to a hidden picture of its own (render_target), or as a part of its mob again.
/obj/effect/limb_rig/proc/to_picture(hidden)
	render_target = hidden ? "*limb-rig-\ref[src]" : null
	// Without this the picture leaves out how the mob itself lies or leans.
	if (hidden)
		appearance_flags |= KEEP_APART
	else
		appearance_flags &= ~KEEP_APART

/// Takes over what the first rig is doing. A game's rig adds whatever its own poses go by.
/obj/effect/limb_rig/proc/follow(obj/effect/limb_rig/main)
	mode = main.mode
	grip = main.grip
	wrist = main.wrist
	gait = main.gait
	routine = main.routine
	rounds = main.rounds
	base_layer = main.base_layer

/// Puts the limbs where they are in what the first rig is in the middle of.
/obj/effect/limb_rig/proc/join_in(obj/effect/limb_rig/main)
	pose = main.pose
	var/list/main_move = main.move_now
	var/list/from = main_move?[1]
	var/way = turn(main.facing, by)
	if (mode == LIMBS_ROUTINE && routine && main.steps && main.step_now)
		steps = routine.round_for(src)
		for (var/i = 1 to main.step_now)
			var/list/move = steps[i]
			way = move[3] || way
			from = pose
			pose = move[4] || pose
		pixel_w = pose["x"]
		pixel_z = pose["y"]
	face(way)
	if (mode == LIMBS_GAIT && gait)
		gait_loop(main.gait_phase(), main.gait_round, main.arms_busy())
	else
		settle()
		if (main_move)
			move_now = list(from, pose, main_move[3], main_move[4], main_move[5]) // for a view that begins in the middle of it

#undef LIMB_VIEW_KEPT
