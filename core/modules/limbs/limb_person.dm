// A rig that does what people do: strikes, throws and handles things over a walk (acts), keeps up a stance, works at
// something in rounds, and sits. The movements themselves are in limb_moves.dm and the files it names.
//
// A game returns this kind, or its own subtype, from limb_rig_type(), and answers held_shape(), seated() and the like.
// Then it calls act() for one movement, take_stance() for a pose kept up, work() and work_ended() around a timed action,
// and sit() for somebody in a seat. ready() tells whether the limbs are free for any of them.
//
// Standing, the whole body does an act; walking, the legs go on and only the trunk, the head and the arms do it.

/// Tenths of a second between two looks at whether a stance still holds.
#define STANCE_LOOK 1

/obj/effect/limb_rig/person
	/// Set while an act plays, and raised to end it. act_began is when the last one began.
	var/tmp/acting = FALSE
	var/tmp/act_run = 0
	var/tmp/act_began = 0
	/// Set after act() for a movement that means nothing, such as a deep breath: it ends when its owner walks off.
	var/tmp/act_idle = FALSE
	/// The stance kept up now, whether the left hand does it, and when it ends (0: when stance_ok() says so).
	var/tmp/stance = null
	var/tmp/stance_left = FALSE
	var/tmp/stance_until = 0
	/// Raised to end a stance, and what the arms were last put into for it.
	var/tmp/stance_run = 0
	var/tmp/stance_shown = null
	/// The kind of work going on, and whether the timed action it shows has ended.
	var/tmp/work_kind = null
	var/tmp/work_over = FALSE
	/// When the arms are down again after an act or a stance.
	var/tmp/lowered = 0

/obj/effect/limb_rig/person/Destroy(force = FALSE)
	act_run++
	stance_run++
	return ..()

/obj/effect/limb_rig/person/follow(obj/effect/limb_rig/main)
	..()
	var/obj/effect/limb_rig/person/P = main
	if (!istype(P))
		return
	acting = P.acting
	stance = P.stance
	stance_left = P.stance_left
	work_over = P.work_over
	lowered = P.lowered

// ---- What a game answers ----

/// What the thing in a hand ("r" or "l") is like: LIMB_HELD_ flags.
/obj/effect/limb_rig/person/proc/held_shape(s)
	return 0

/// TRUE while the owner sits, so that only the trunk, the head and the arms move.
/obj/effect/limb_rig/person/proc/seated()
	return mode == LIMBS_SITTING || !!low

/// TRUE while a stance still has its reason. The time it was given is looked at besides.
/obj/effect/limb_rig/person/proc/stance_ok()
	return TRUE

// ---- Acts ----

/// Returns TRUE when an act, a stance or work may start.
/obj/effect/limb_rig/person/proc/ready()
	switch (mode)
		if (LIMBS_IDLE, LIMBS_GAIT, LIMBS_SITTING)
			return TRUE
		if (LIMBS_ONCE)
			return acting || stance
		if (LIMBS_WORKING)
			return work_over
	return FALSE

/// Plays a named act with the right or left hand over whatever the legs do. hold is the grip on held things. Returns TRUE when it plays.
/obj/effect/limb_rig/person/proc/act(name, left = FALSE, hold = 1)
	if (!ready() || !limb_act_moves(name, facing, left))
		return FALSE
	play_act(name, left, hold)
	return TRUE

/obj/effect/limb_rig/person/proc/play_act(name, left, hold)
	set waitfor = FALSE
	var/me = ++act_run
	acting = TRUE
	act_idle = FALSE
	act_began = world.time
	if (mode == LIMBS_GAIT)
		if (!stance)
			var/p_angle = gait_phase() * 360 / LIMB_KEYS
			for (var/obj/effect/limb_rig/R in rigs())
				R.pose = R.gait_pose(gait, p_angle)
				R.pose_key = null
				R.pose_key_for = null
	else if (mode == LIMBS_SITTING)
		if (!stance)
			keep_seat()
		grip = 1
	else
		start(LIMBS_ONCE, hold)
		if (facing != limb_facing(owner.dir))
			face_all(limb_facing(owner.dir))
	held_again()
	var/list/moves = limb_act_moves(name, facing, left)
	for (var/i = 1 to moves.len)
		var/list/move = moves[i]
		for (var/obj/effect/limb_rig/R in rigs())
			var/list/seen = R == src ? moves : limb_act_moves(name, R.facing, left)
			seen = seen[i]
			R.strike(seen[3], move[1], move[2], mode == LIMBS_ONCE ? null : "upper")
		sleep(move[1])
		if (me != act_run || !owner)
			return
		if (mode != LIMBS_GAIT && mode != LIMBS_ONCE && mode != LIMBS_SITTING)
			acting = FALSE
			return
	acting = FALSE
	arms_free()

/// Puts the arms back to what they were at before an act: the stance, the walk, the seat or rest.
/obj/effect/limb_rig/person/proc/arms_free()
	if (stance)
		stance_shown = null
	else if (mode == LIMBS_GAIT)
		lowered = world.time + 2
		arms_walk_on()
	else if (mode == LIMBS_SITTING)
		lowered = world.time + 3
		for (var/obj/effect/limb_rig/person/R in rigs())
			R.strike(R.seat_pose, 3, "out", "upper")
		held_lowered()
	else if (mode == LIMBS_ONCE)
		lowered = world.time + 3
		rest(3)

/// Shows what a sitter holds the way it lies in a hand at rest again, once the arms are down.
/obj/effect/limb_rig/person/proc/held_lowered()
	set waitfor = FALSE
	sleep(3)
	if (owner && mode == LIMBS_SITTING && !arms_busy() && world.time >= lowered)
		held_again()

/// Lets the arms swing with the walk again after they did something else.
/obj/effect/limb_rig/person/proc/arms_walk_on()
	set waitfor = FALSE
	var/me = ++act_run
	var/p_angle = (gait_phase() + 2) * 360 / LIMB_KEYS
	for (var/obj/effect/limb_rig/R in rigs())
		R.strike(R.gait_pose(gait, p_angle), 2, "ease", "upper")
	sleep(2)
	if (me != act_run || mode != LIMBS_GAIT || arms_busy() || !gait || gait_round <= 0)
		return
	held_again()
	var/phase = gait_phase()
	var/step_time = gait_round / LIMB_KEYS
	for (var/obj/effect/limb_rig/R in rigs())
		R.loop_all(R.gait_track(gait), phase, step_time, "upper")

/obj/effect/limb_rig/person/arms_busy()
	return acting || stance

// Whoever sets off in the middle of an act or a stance walks at once, and the arms go on with it unless the body turns.
// Work ends there, but for somebody in a seat that moves. A movement of the whole body that a game plays with once(), such as a fall, goes first.
/obj/effect/limb_rig/person/can_step()
	return ..() || (mode == LIMBS_WORKING && !seated()) || (mode == LIMBS_ONCE && arms_busy())

/obj/effect/limb_rig/person/stepped(new_gait, speed, time)
	if (acting && act_idle && mode == LIMBS_ONCE)
		act_run++
		acting = FALSE
	..()

/obj/effect/limb_rig/person/gait_over()
	if (arms_busy())
		// Standing now; the arms finish what they are at.
		start(LIMBS_ONCE, grip, wrist)
		strike_all(list(), 2, "out", "lower")
		return
	..()

// An act for the old facing ends, and a stance is struck again.
/obj/effect/limb_rig/person/turned_away()
	if (acting)
		act_run++
		acting = FALSE
	held_again()
	stance_shown = null

/obj/effect/limb_rig/person/once(list/moves, hold = 1, new_wrist = null)
	act_run++
	acting = FALSE
	..()

/obj/effect/limb_rig/person/gait_pose(which, angle)
	return limb_way_pose(which, angle, facing, level_hand(), step_pose(which, angle))

// ---- Stances ----

/// Takes up the last pose of a named act and keeps it for time, or for as long as stance_ok() says when time is 0. Returns TRUE when it can.
/obj/effect/limb_rig/person/proc/take_stance(name, left = FALSE, time = 0)
	if (!ready() || !limb_act_moves(name, facing, left))
		return FALSE
	var/again = stance == name && stance_left == left
	stance_until = time ? world.time + time : 0
	if (again)
		return TRUE
	if (mode == LIMBS_SITTING && !stance && !acting)
		keep_seat()
	stance = name
	stance_left = left
	keep_stance()
	return TRUE

/// Lets go of a stance, or of any stance when none is named.
/obj/effect/limb_rig/person/proc/drop_stance(name = null)
	if (!stance || (name && stance != name))
		return
	stance_run++
	stance = null
	if (!acting)
		arms_free()

/obj/effect/limb_rig/person/proc/keep_stance()
	set waitfor = FALSE
	var/me = ++stance_run
	held_again()
	stance_shown = null
	while (me == stance_run && owner && (!stance_until || world.time < stance_until) && stance_ok())
		if (mode == LIMBS_IDLE)
			start(LIMBS_ONCE)
		if (mode == LIMBS_ROUTINE)
			break
		if (mode != LIMBS_ONCE && mode != LIMBS_GAIT && mode != LIMBS_SITTING)
			stance_shown = null // work comes first, then the stance again
			sleep(STANCE_LOOK)
			continue
		var/way = limb_facing(owner.dir)
		var/key = "[stance]-[way]-[stance_left]"
		if (!acting && stance_shown != key)
			if (mode == LIMBS_ONCE && facing != way)
				face_all(way)
			if (facing == way)
				if (mode == LIMBS_SITTING)
					grip = 1
				for (var/obj/effect/limb_rig/R in rigs())
					var/list/moves = limb_act_moves(stance, R.facing, stance_left)
					var/list/last = moves[moves.len]
					R.strike(last[3], 2, "out", mode == LIMBS_ONCE ? null : "upper")
				stance_shown = key
		sleep(STANCE_LOOK)
	if (me == stance_run && owner)
		drop_stance()

// ---- Work ----

/// Works away at target in the rounds of limb_work_strokes() until work_ended() or something else moves the limbs. Returns the run number for work_ended(), or 0 when the limbs are busy.
/obj/effect/limb_rig/person/proc/work(kind, atom/target, left = FALSE)
	if (!ready())
		return 0
	if (mode == LIMBS_SITTING && !acting && !stance)
		keep_seat()
	work_over = FALSE
	work_kind = kind
	. = start(LIMBS_WORKING)
	face_all(limb_facing(owner.dir))
	work_on(., target, left)

/// Rests a moment after the timed action with this run number, unless more of it begins at once: one stroke then goes on into the next.
/obj/effect/limb_rig/person/proc/work_ended(number)
	set waitfor = FALSE
	if (!number || run != number || mode != LIMBS_WORKING)
		return
	var/me = ++run
	work_over = TRUE
	sleep(world.tick_lag)
	if (run != me || mode != LIMBS_WORKING)
		return
	if (owner && seat_pose && seated())
		mode = LIMBS_SITTING
		arms_free()
	else
		lowered = world.time + 2
		rest(2)

/obj/effect/limb_rig/person/proc/work_on(me, atom/target, left)
	set waitfor = FALSE
	while (run == me)
		var/list/strokes = limb_kept_strokes(work_kind, facing)
		for (var/i = 1 to strokes.len)
			var/list/stroke = strokes[i]
			if (!owner || !can_show())
				qdel(src)
				return
			// Somebody turned them: the strokes are drawn for one way only.
			if (limb_facing(owner.dir) != facing)
				face_all(limb_facing(owner.dir))
				break
			var/sits = seated() // asked each stroke: the legs join in once they get up
			for (var/obj/effect/limb_rig/R in rigs())
				var/list/seen = R == src ? strokes : limb_kept_strokes(work_kind, R.facing)
				seen = seen[i]
				var/list/P = seen[3]
				if (left)
					// Side on only the arms change places; from the front the whole body does.
					P = (R.facing & (EAST | WEST)) ? limb_pose_other_hand(P) : limb_pose_mirrored(P)
				if (sits)
					P = P.Copy()
					P["r_leg"] = 0
					P["r_knee"] = 0
					P["l_leg"] = 0
					P["l_knee"] = 0
					P["hop"] = 0
				R.strike(P, stroke[1], stroke[2], sits && seat_pose ? "upper" : null)
			sleep(stroke[1])
			if (run != me)
				return
			if (stroke.len > 3 && stroke[4])
				work_landed(target, stroke[4])

/// A stroke landed on target: bits of the colour paint fly off it. A game adds a sound or a shake of its own.
/obj/effect/limb_rig/person/proc/work_landed(atom/target, paint)
	if (!owner)
		return
	var/atom/there = target
	while (there && !isturf(there))
		there = there.loc
	var/dx = there ? (there.x - owner.x) * 20 : 0
	var/dy = there ? (there.y - owner.y) * 20 : 0
	if (!dx && !dy)
		dx = facing == EAST ? 14 : (facing == WEST ? -14 : 0)
		dy = facing == NORTH ? 10 : -8
	for (var/obj/effect/limb_rig/person/R in rigs())
		var/list/at = limb_turned(dx, dy, -R.by)
		for (var/i = 1 to 3)
			R.speck(paint, at[1] + rand(-3, 3), at[2] - 4, rand(-9, 9), rand(4, 11), 4)

/// Throws one small speck from a spot on the body and lets it fall away. time is in tenths of a second.
/obj/effect/limb_rig/person/proc/speck(paint, from_x, from_y, by_x, by_y, time)
	set waitfor = FALSE
	var/obj/effect/limb_piece/P = new(null)
	P.vis_flags = VIS_INHERIT_PLANE
	P.mouse_opacity = 0
	P.layer = base_layer + 0.01
	P.icon = mask_icon
	P.icon_state = "solid"
	P.color = paint
	P.transform = matrix() * 0.06
	P.pixel_w = from_x
	P.pixel_z = from_y
	vis_contents += P
	animate(P, pixel_w = from_x + by_x, pixel_z = from_y + by_y, time = time * 0.4, easing = QUAD_EASING | EASE_OUT)
	animate(pixel_w = from_x + by_x * 1.6, pixel_z = -16, alpha = 0, time = time * 0.6, easing = QUAD_EASING | EASE_IN)
	sleep(time + 3)
	if (!gc_destroyed)
		vis_contents -= P
	qdel(P)

// ---- Sitting ----

/// Sits, or shifts to another way of sitting, in a pose kept for as long as the owner is seated. pose_for is a proc path that takes a facing and returns the pose for it.
/obj/effect/limb_rig/person/proc/sit(pose_for, time = 3)
	if (mode != LIMBS_SITTING)
		if (!ready())
			return FALSE
		start(LIMBS_SITTING)
	leave_floor()
	if (facing != limb_facing(owner.dir))
		face_all(limb_facing(owner.dir))
	for (var/obj/effect/limb_rig/person/R in rigs())
		R.seat_pose = call(pose_for)(R.facing)
		R.strike(R.seat_pose, time, "out", arms_busy() ? "lower" : null)
	return TRUE

/// Remembers how the sitter sits, for when the arms are done with something else.
/obj/effect/limb_rig/person/proc/keep_seat()
	if (low)
		return // settle_down() says how they rest, also while they are still on the way there
	for (var/obj/effect/limb_rig/person/R in rigs())
		R.seat_pose = R.pose

// ---- Held things ----

/// Returns TRUE while something moves the arms, until they are down again, and for whoever rests on the ground, whose body hides other parts of what is in a hand.
/obj/effect/limb_rig/person/proc/arms_moved()
	return owner && (acting || stance || on_ground || world.time < lowered || (mode == LIMBS_WORKING && !work_over))

/// Returns TRUE while something moves what is in a hand.
/obj/effect/limb_rig/person/proc/held_moving(s)
	return arms_moved() && !(s in strapped)

/obj/effect/limb_rig/person/held_rests(s)
	return !arms_moved()

// In-hand pictures are cut away where a standing body hides them: most of a sword seen from behind, the middle of a
// rifle in the far hand. A thing on the move shows the picture from the other side instead, turned over left to right.
// A bow is whole from the front only.
/obj/effect/limb_rig/person/held_look(s)
	if (!held_moving(s))
		return facing
	if (held_shape(s) & LIMB_HELD_BOW)
		return SOUTH
	if (facing == NORTH || facing == (s == "r" ? WEST : EAST))
		return turn(facing, 180)
	return facing

/obj/effect/limb_rig/person/held_over(s)
	if (!held_moving(s))
		return FALSE
	if (held_shape(s) & LIMB_HELD_BOW)
		return facing == NORTH || facing == (s == "r" ? EAST : WEST) // the string towards the archer
	return facing == NORTH || facing == (s == "r" ? WEST : EAST)

/obj/effect/limb_rig/person/held_turn(s, list/P, fore, sign)
	if (mode == LIMBS_ONCE && s != level_hand() && !(facing & (EAST | WEST)))
		// The wrist keeps a blade up and away from the face as the arm rises. A blow at the shield brings it across.
		return fore * -0.3
	return ..()

/// A held thing pointed at an angle, part of the way from the turn the arm gives it.
/obj/effect/limb_rig/person/held_pointed(s, list/hold, list/at, turn, amount, angle, sign, slide)
	var/image/I = owner && held_images ? held_images[s] : null
	if (!istype(I) || !holds[s])
		return ..()
	var/side = facing & (EAST | WEST)
	var/shape = held_shape(s)
	var/kind = (shape & LIMB_HELD_GUN) ? "gun" : ((shape & LIMB_HELD_HAFT) ? "haft" : null)
	var/over = held_over(s) ? -1 : 1
	var/list/read = limb_held_axis(I, held_look(s), list(over * hold[1], hold[2]), kind, joints.icon_size)
	var/axis = over * read[1]
	var/to_way
	// The side of the thing that comes first as the angle goes down, as it does in every stroke: 1 clockwise, -1 the other.
	var/first
	switch (facing)
		if (EAST)
			to_way = 90 - angle
			first = 1
		if (WEST)
			to_way = angle - 90
			first = -1
		if (NORTH)
			to_way = -sign * angle
			first = sign
		else
			to_way = 180 + sign * angle
			first = -sign
	var/want = to_way - axis
	while (want - turn > 180)
		want -= 360
	while (want - turn < -180)
		want += 360
	turn += (want - turn) * amount
	var/width = 1
	var/length = 1
	if ((shape & LIMB_HELD_EDGE) && read[2] * over == -first)
		width = 1 - 2 * amount // the wrist turns the edge into the stroke
	if (!side)
		// Pointed at or away from the viewer, a long thing is seen shorter, and a barrel nearly end on.
		length = 1 - ((shape & LIMB_HELD_LONG) ? 0.5 : 0.3) * amount * max(0, cos(angle))
		if (shape & LIMB_HELD_BOW)
			width = 1 - 0.4 * amount
	if (slide && read[3])
		length *= 1 + slide * amount / read[3] // drawn longer, so that no gap opens where the hand was
	if (width == 1 && length == 1)
		return limb_joint_matrix(hold[1], hold[2], at, turn)
	var/matrix/M = matrix()
	M.Translate(-hold[1], -hold[2])
	M.Turn(-axis)
	M.Scale(width, length)
	M.Turn(axis + turn)
	M.Translate(at[1], at[2])
	return M

/obj/effect/limb_rig/person/pose_holder_key(list/P, list/other)
	. = ..()
	if (!.)
		return
	if (holds["r"] && (P?["r_aim"] || other?["r_aim"]))
		var/image/RI = held_images["r"]
		if (!istype(RI) || !RI.icon)
			return null
		. += "r:[held_shape("r")] \ref[RI.icon] [RI.icon_state] [RI.pixel_x],[RI.pixel_y] "
	if (holds["l"] && (P?["l_aim"] || other?["l_aim"]))
		var/image/LI = held_images["l"]
		if (!istype(LI) || !LI.icon)
			return null
		. += "l:[held_shape("l")] \ref[LI.icon] [LI.icon_state] [LI.pixel_x],[LI.pixel_y] "
	// The instrument's piece stays on the rig once it has been played.
	if (pieces["tune"])
		var/datum/limb_routine/tune/T = tune()
		. += "tune[T?.kind][T?.lie] "

#undef STANCE_LOOK
