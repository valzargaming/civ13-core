// Moving limbs on a turned map (limb_rig.dm). The client turns every picture with the map: to a player whose map is
// turned a quarter, somebody facing south shows their side. The pieces of a rig are cut and moved for one side of the
// body, so every quarter that some player near has turned to gets a second rig, made when that player first looks
// (seen_from). The game shows it to them from its render_target.
//
// A second rig never decides anything. Whatever moves the limbs asks rigs() for the first one and the others, and
// gives each the pose for its own facing.

/// Tenths of a second a side is kept cached after the last player looked from there, kept hung before unhanging, and kept hung for an unrequested depth-hidden main rig.
#define LIMB_VIEW_KEPT 200
#define LIMB_VIEW_UNHANG 15
#define LIMB_VIEW_MAIN_UNHANG 20
#define LIMB_VIEW_FALLBACK 15

/// Returns the cardinal direction corresponding to a quarter-turn angle (0=NORTH, 90=EAST, 180=SOUTH, 270=WEST).
/proc/limb_angle_dir(degrees)
	switch (((degrees % 360) + 360) % 360)
		if (90)
			return EAST
		if (180)
			return SOUTH
		if (270)
			return WEST
	return NORTH

/obj/effect/limb_rig
	/// How far clockwise the map is turned for the players this rig is for, in degrees, and the rigs for those it is turned for.
	var/tmp/by = 0
	/// Cached cardinal direction for by (NORTH/EAST/SOUTH/WEST).
	var/tmp/by_dir = NORTH
	var/tmp/list/views = null // owned
	/// When a player last looked from this side, and when a view between two sides last went by it (limb_between.dm).
	var/tmp/looked = 0
	var/tmp/needed = 0
	/// world.time until which this rig stays hung as a diagonal fallback even when its quarter is not in limb_active_quarters().
	var/tmp/fallback_until = 0
	/// Whether the rig is active for rendering (hung on owner.vis_contents or attached in direct_vis mode).
	var/tmp/hung = TRUE
	/// TRUE while a turned quarter rig is paused (skipped by rigs() and unhung) because no player currently views its quarter.
	var/tmp/paused = FALSE
	/// TRUE when the main rig re-dressed while this view rig was paused.
	var/tmp/needs_dress = FALSE

/// Returns the rig for players whose map is turned by so many degrees, made now if need be. The game calls it for as long as one of them looks.
/obj/effect/limb_rig/proc/seen_from(degrees, hang_now = TRUE, direct = FALSE)
	if (!owner)
		return src
	degrees = ((degrees % 360) + 360) % 360
	if (!degrees)
		if (direct && !cut_up)
			show_due_cuts(FALSE)
			if (!cut_up && outfit)
				if (!outfit.icon && !outfit.whole)
					outfit.want(TRUE)
				else if (outfit.is_ready() && (!hung || !loop_running))
					show_cuts_now(FALSE)
		if (hang_now && !hung)
			if (direct && can_direct())
				to_direct(TRUE)
			else if (!direct && direct_vis)
				direct_denied_at = world.time
				to_direct(FALSE)
			hang(TRUE)
			resume(src)
			if (direct && !direct_vis && can_direct())
				to_direct(TRUE)
		else if (direct && can_direct())
			to_direct(TRUE)
		else if (!direct && direct_vis)
			direct_denied_at = world.time
			to_direct(FALSE)
		if (hang_now)
			looked = world.time
			var/active = core_hooks().limb_active_quarters()
			fallback_until = (active && !(by_dir & active)) ? (world.time + LIMB_VIEW_FALLBACK) : 0
		else
			needed = world.time
		return src
	for (var/obj/effect/limb_rig/V as anything in views)
		if (V.by == degrees)
			if (hang_now)
				V.looked = world.time
				var/v_active = core_hooks().limb_active_quarters()
				V.fallback_until = (v_active && !(V.by_dir & v_active)) ? (world.time + LIMB_VIEW_FALLBACK) : 0
				if (V.needs_dress)
					V.needs_dress = FALSE
					var/datum/limb_state/vstate = core_hooks().limb_state(owner)
					if (vstate)
						V.quiet = TRUE
						dress(vstate, V)
						V.quiet = FALSE
				if (direct && !V.cut_up)
					V.show_due_cuts(FALSE)
					if (!V.cut_up && V.outfit)
						if (!V.outfit.icon && !V.outfit.whole)
							V.outfit.want(TRUE)
						else if (V.outfit.is_ready() && (!V.hung || !V.loop_running))
							V.show_cuts_now(FALSE)
				if (direct && V.can_direct())
					V.to_direct(TRUE)
				else if (!direct && V.direct_vis)
					V.direct_denied_at = world.time
					V.to_direct(FALSE)
				if (!V.hung)
					V.hang(TRUE)
					V.resume(src)
				else if (V.paused)
					V.unpause(src)
				if (direct && !V.direct_vis && V.can_direct())
					V.to_direct(TRUE)
			else
				V.needed = world.time
				if (V.paused)
					V.unpause(src)
				else if (V.face_dirty)
					V.note_holds(FALSE, FALSE)
			return V
	if (cut_up && outfit && outfit.is_ready() && !length(filters))
		var/obj/effect/limb_rig/V = new type(null, owner, null, degrees, hang_now)
		V.looked = hang_now ? world.time : -1000
		V.needed = hang_now ? 0 : world.time
		V.to_picture(TRUE)
		LAZYADD(views, V)
		V.follow(src)
		V.hem = hem
		V.wide = wide
		V.outfit = outfit
		if (!outfit.headgear)
			var/obj/effect/limb_piece/src_gear = pieces["gear"]
			var/obj/effect/limb_piece/dst_gear = V.pieces["gear"]
			dst_gear.overlays = src_gear.overlays
		var/obj/effect/limb_piece/src_r = pieces["r_held"]
		var/obj/effect/limb_piece/dst_r = V.pieces["r_held"]
		dst_r.overlays = src_r.overlays
		var/obj/effect/limb_piece/src_l = pieces["l_held"]
		var/obj/effect/limb_piece/dst_l = V.pieces["l_held"]
		dst_l.overlays = src_l.overlays
		V.held_images = held_images ? held_images.Copy() : null
		V.strapped = strapped ? strapped.Copy() : null
		V.show_cuts_now(FALSE)
		V.quiet = TRUE
		V.join_in(src)
		V.quiet = FALSE
		if (hang_now)
			var/new_active = core_hooks().limb_active_quarters()
			if (new_active && !(V.by_dir & new_active))
				V.fallback_until = world.time + LIMB_VIEW_FALLBACK
		if (direct && V.can_direct())
			V.to_direct(TRUE)
		else if (hang_now)
			owner.vis_contents |= V
		return V
	var/datum/limb_state/state = core_hooks().limb_state(owner)
	if (!state)
		return src
	var/obj/effect/limb_rig/V = new type(null, owner, state, degrees, hang_now)
	V.looked = hang_now ? world.time : -1000
	V.needed = hang_now ? 0 : world.time
	V.to_picture(TRUE)
	LAZYADD(views, V)
	V.follow(src)
	V.hem = hem
	V.wide = wide
	dress(state, V)
	if (direct && !V.cut_up && V.outfit && !V.outfit.icon && !V.outfit.whole)
		V.outfit.want(TRUE)
	V.quiet = TRUE
	V.join_in(src)
	V.quiet = FALSE
	if (hang_now)
		var/fb_active = core_hooks().limb_active_quarters()
		if (fb_active && !(V.by_dir & fb_active))
			V.fallback_until = world.time + LIMB_VIEW_FALLBACK
	if (direct && V.can_direct())
		V.to_direct(TRUE)
	else if (hang_now)
		owner.vis_contents |= V.cut_up ? list(V) : V.hidden_pictures() + V
	return V

/// Immediately unhangs and pauses any quarter rig (or depth-hidden main rig) that no player currently views.
/obj/effect/limb_rig/proc/sync_viewed_rigs()
	if (by || !owner)
		return
	var/active = core_hooks().limb_active_quarters()
	if (!active)
		return
	var/obj/effect/limb_rig/pin1 = null
	var/obj/effect/limb_rig/pin2 = null
	var/list/pinned = null
	if (betweens)
		if (betweens.len == 1)
			var/obj/effect/limb_between/B = betweens[1]
			if (!B.paused)
				pin1 = B.first
				pin2 = B.second
		else
			for (var/obj/effect/limb_between/B as anything in betweens)
				if (!B.paused)
					LAZYSET(pinned, B.first, TRUE)
					LAZYSET(pinned, B.second, TRUE)
	if (NORTH & active)
		fallback_until = 0
	var/main_pinned = pinned ? pinned[src] : (pin1 == src || pin2 == src)
	var/main_fallback = world.time <= fallback_until
	if (is_picture && ((!main_fallback && !(NORTH & active)) || (!direct_vis && (looked < 0 || world.time - looked > LIMB_VIEW_MAIN_UNHANG) && !main_pinned && !core_hooks().limb_tracks_watched())))
		if (direct_vis || !core_hooks().limb_view_watched(src))
			if (hung)
				hang(FALSE)
			if (looked >= world.time)
				looked = world.time - 1
	if (views)
		for (var/obj/effect/limb_rig/V as anything in views)
			if (V.by_dir & active)
				V.fallback_until = 0
				continue
			var/v_fallback = world.time <= V.fallback_until
			if (!v_fallback && (V.direct_vis || !core_hooks().limb_view_watched(V)))
				if (V.hung)
					V.hang(FALSE)
				if (V.looked >= world.time)
					V.looked = world.time - 1
				var/v_pinned = pinned ? pinned[V] : (pin1 == V || pin2 == V)
				if (!v_pinned)
					V.paused = TRUE

/// Returns this rig and those for turned maps, which are told what it is doing. Unviewed quarters pause, and old ones go.
/obj/effect/limb_rig/proc/rigs()
	. = list(src)
	var/obj/effect/limb_rig/pin1 = null
	var/obj/effect/limb_rig/pin2 = null
	var/list/pinned = null
	if (betweens)
		if (betweens.len == 1)
			var/obj/effect/limb_between/B = betweens[1]
			B.keep()
			if (!QDELETED(B) && !B.paused)
				pin1 = B.first
				pin2 = B.second
		else
			for (var/obj/effect/limb_between/B in betweens.Copy())
				B.keep()
				if (!QDELETED(B) && !B.paused)
					LAZYSET(pinned, B.first, TRUE)
					LAZYSET(pinned, B.second, TRUE)
	var/active = core_hooks().limb_active_quarters()
	if (active && (NORTH & active))
		fallback_until = 0
	if (active && is_picture && hung && world.time > looked)
		var/main_pinned = pinned ? pinned[src] : (pin1 == src || pin2 == src)
		var/main_fallback = world.time <= fallback_until
		if (((!main_fallback && !(NORTH & active)) || (!direct_vis && (looked < 0 || world.time - looked > LIMB_VIEW_MAIN_UNHANG) && !main_pinned && !core_hooks().limb_tracks_watched())) && (direct_vis || !core_hooks().limb_view_watched(src)))
			hang(FALSE)
	if (views?.len)
		var/list/dead = null
		for (var/obj/effect/limb_rig/V as anything in views)
			var/idle = world.time - max(V.looked, V.needed)
			if (idle > LIMB_VIEW_KEPT && (V.direct_vis || !core_hooks().limb_view_watched(V)))
				LAZYADD(dead, V)
				continue
			if (active && (V.by_dir & active))
				V.fallback_until = 0
			var/v_pinned = pinned ? pinned[V] : (pin1 == V || pin2 == V)
			var/v_fallback = world.time <= V.fallback_until
			if (active && !(V.by_dir & active) && !v_fallback && (V.paused || world.time > V.looked))
				if (V.direct_vis || !core_hooks().limb_view_watched(V))
					if (V.hung)
						V.hang(FALSE)
					if (!v_pinned)
						V.paused = TRUE
						continue
			if (V.hung && !V.direct_vis && idle > LIMB_VIEW_UNHANG && (!active || !(V.by_dir & active)) && !v_fallback && world.time > V.looked && !core_hooks().limb_view_watched(V))
				V.hang(FALSE)
			if (V.paused)
				V.unpause(src)
			else
				V.follow(src)
			. += V
		if (dead)
			for (var/obj/effect/limb_rig/V as anything in dead)
				if (betweens)
					for (var/obj/effect/limb_between/B in betweens.Copy())
						if (B.first == V || B.second == V)
							qdel(B)
				views -= V
				qdel(V)

/// Wakes a paused quarter rig safely (applying any deferred dress and re-syncing its routine steps/facing/pose without emitting unpaired tell() events).
/obj/effect/limb_rig/proc/unpause(obj/effect/limb_rig/main)
	quiet = TRUE
	if (needs_dress)
		needs_dress = FALSE
		var/datum/limb_state/state = core_hooks().limb_state(owner)
		if (state)
			main.dress(state, src)
	if (paused)
		paused = FALSE
		follow(main)
		join_in(main)
	else if (face_dirty)
		face(facing)
	quiet = FALSE

/// Has the players get this rig of a turned map or not.
/obj/effect/limb_rig/proc/hang(on)
	hung = on
	if (!on)
		struck_exact = FALSE
	if (!owner)
		return
	if (direct_vis)
		if (on && face_dirty)
			face(facing)
		return
	if (on)
		owner.vis_contents |= cut_up ? list(src) : hidden_pictures() + src
		if (face_dirty)
			face(facing)
	else
		owner.vis_contents -= hidden_pictures() + src

/// Puts the pieces, which nobody had and so were not moved, where they are in what the first rig is in the middle of.
/obj/effect/limb_rig/proc/resume(obj/effect/limb_rig/main)
	quiet = TRUE // the views between go on as they are
	if (needs_dress)
		needs_dress = FALSE
		var/datum/limb_state/state = core_hooks().limb_state(owner)
		if (state)
			main.dress(state, src)
	if (paused)
		paused = FALSE
		follow(main)
		join_in(main)
		quiet = FALSE
		return
	if (face_dirty)
		face(facing)
	var/list/going_on = move_now
	var/looping = loop_running
	if (looping && mode == LIMBS_GAIT && gait)
		unseen = FALSE
		if (main.arms_busy())
			settle()
		else
			show_due_cuts()
		gait_loop(main.gait_phase(), main.gait_round, main.arms_busy())
	else if (looping && breathing)
		unseen = FALSE
		breath_loop(main.breath_phase(), main.breath_round)
	else
		catch_up()
		move_now = going_on
	quiet = FALSE

/// Draws this rig to a hidden picture of its own (render_target), or as a part of its mob again.
/obj/effect/limb_rig/proc/to_picture(hidden)
	var/was_picture = is_picture
	is_picture = !!hidden
	if (!by && is_picture && !was_picture && looked <= 0)
		looked = -1
	if (!hidden)
		if (direct_vis)
			to_direct(FALSE, FALSE)
		else
			render_target = null
			appearance_flags &= ~KEEP_APART
			group_pieces()
		if (!by && !hung)
			hang(TRUE)
			resume(src)
		return
	if (direct_vis)
		return
	render_target = "*limb-rig-\ref[src]"
	// Without this the picture leaves out how the mob itself lies or leans.
	appearance_flags |= KEEP_APART
	group_pieces()

/// Takes over what the first rig is doing. A game's rig adds whatever its own poses go by.
/obj/effect/limb_rig/proc/follow(obj/effect/limb_rig/main)
	mode = main.mode
	grip = main.grip
	wrist = main.wrist
	gait = main.gait
	gait_down = main.gait_down
	breathing = main.breathing
	routine = main.routine
	rounds = main.rounds
	base_layer = main.base_layer
	low = main.low
	on_ground = main.on_ground
	if (low)
		seat_pose = limb_floor_pose(low, turn(main.facing, by), joints, main.hands_full())

/// Puts the limbs where they are in what the first rig is in the middle of.
/obj/effect/limb_rig/proc/join_in(obj/effect/limb_rig/main)
	pose = main.pose
	pose_key = main.pose_key
	pose_key_for = main.pose_key_for
	var/list/main_move = main.move_now
	var/list/from = main_move?[1]
	var/way = turn(main.facing, by)
	if (mode == LIMBS_ROUTINE && routine && main.steps && main.step_now)
		steps = routine.round_for(src)
		if (main.step_now == 1 && main_move)
			pose = main_move[1]
		for (var/i = 1 to min(main.step_now, length(steps)))
			var/list/move = steps[i]
			way = move[3] || way
			from = pose
			pose = move[4] || pose
		pose_key = null
		pose_key_for = null
	if (low)
		pose = seat_pose // drawn for the way this side shows
		from = pose
		pose_key = null
		pose_key_for = null
	if (mode != LIMBS_GAIT)
		pixel_w = pose["x"] || 0
		pixel_z = pose["y"] || 0
	face(way)
	if (mode == LIMBS_GAIT && gait)
		gait_loop(main.gait_phase(), main.gait_round, main.arms_busy())
	else if (breathing && main.loop_running)
		breath_loop(main.breath_phase(), main.breath_round)
	else
		settle()
		if (main_move)
			move_now = list(from, pose, main_move[3], main_move[4], main_move[5]) // for a view that begins in the middle of it

#undef LIMB_VIEW_KEPT
#undef LIMB_VIEW_UNHANG
#undef LIMB_VIEW_MAIN_UNHANG
#undef LIMB_VIEW_FALLBACK
