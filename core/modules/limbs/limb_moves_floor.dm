// Resting on bare ground: six ways to sit, lounge or lie, getting down into them, shifting from one to another and
// getting up again (limb_moves.dm says how poses are written).
//
// A game keeps the name of the way somebody rests, calls settle_down(name) when they pick one and get_up() when they
// have had enough. Acts, stances and work go on over it with the arms, as in a chair. "gather" folds a skirt down on
// the ground, and whatever would hang below the ground is cut off (ground_line()).

/// The ways to rest on the ground, as name = what somebody does, for a menu or a line in the chat.
/proc/limb_floor_ways()
	var/static/list/ways = list(
		"cross-legged" = "sits down cross-legged",
		"legs out" = "sits down and stretches out their legs",
		"knees up" = "sits down and draws up their knees",
		"kneeling" = "kneels down",
		"lounging" = "lounges on one elbow",
		"on the back" = "lies down on their back, hands under the head")
	return ways

/// TRUE for the ways in which the trunk lies down too.
/proc/limb_floor_lies(name)
	return name == "lounging" || name == "on the back"

/// Returns the names of the small movements that somebody with nothing to do picks from. low is the way they rest on the ground, or null: whoever lies down leaves their arms where they are. breathing is for somebody who is seen to breathe all the while (limb_breath.dm), and needs no movement for it.
/proc/limb_idle_moves(low = null, breathing = FALSE)
	var/static/list/standing = list("shift weight", "look round", "scratch", "roll shoulders")
	var/static/list/up = list("breathe", "breathe", "shift weight", "shift weight", "look round", "look round", "scratch", "roll shoulders")
	var/static/list/lying = list("breathe", "breathe", "look round")
	if (limb_floor_lies(low))
		return lying
	return breathing ? standing : up

/// Returns the pose of a way to rest, or of a stage on the way there, for the way a body faces. J is the body's joints: short legs fold up less far. full is for hands that hold something, which are then not behind the back or the head. The list is shared: nobody may change it.
/proc/limb_floor_pose(name, facing, datum/limb_joints/J, full = FALSE)
	var/static/list/kept = list()
	if (full && (name == "legs out" || name == "on the back"))
		name += " full"
	var/key = "[name] [facing] [J?.type]"
	if (kept[key])
		return kept[key]
	var/list/P = list() // standing
	var/list/written = limb_floor_written(name)
	if (written)
		// The knees are written as they show from each side, unlike in the other movements.
		P = written[(facing & (EAST | WEST)) ? 1 : (facing == NORTH && written.len > 2 ? 3 : 2)]
		if (!(facing & (EAST | WEST)) && name != "lounging" && !findtext(name, "on the back"))
			// Upright on the ground the arms are worked out in the round, with the hands round the knees or in the lap.
			var/list/in_front = written[2]
			limb_arms_rounded(P, written[1], TRUE, FALSE, in_front.Copy(), name == "knees up" ? 4 : (name == "legs out full" ? 3 : 0))
		if (facing == WEST || facing == NORTH)
			for (var/k in list("lean", "head", "hip", "spin"))
				P[k] = -P[k]
		if (J)
			for (var/s in list("r", "l"))
				if (P["[s]_short"])
					P["[s]_short"] *= (J.hip_y - J.foot_y) / 11
				if (P["[s]_lift"])
					P["[s]_lift"] *= (J.hip_y - J.knee_y) / 5
	kept[key] = P
	return P

/// Returns a pose as written: list(side on, from the front) or list(side on, from the front, from behind).
/proc/limb_floor_written(name)
	switch (name)
		if ("cross-legged")
			return list(
				limb_pose(ra = 26, re = 44, la = 22, le = 48, rl = 84, rk = -168, ll = 76, lk = -160, lean = 3, hop = 3) + list("r_short" = 2, "l_short" = 1.5, "gather" = 0.6),
				limb_pose(ra = 22, re = -46, la = 22, le = -46, rl = 84, rk = -172, ll = 82, lk = -168, hop = 3, flare = 0.5) + list("r_ashort" = 1, "l_ashort" = 1, "gather" = 0.6))
		if ("legs out")
			// Leaning back on both hands.
			return list(
				limb_pose(ra = -34, re = -6, la = -42, le = -4, rl = 80, rk = 6, ll = 86, lk = 2, lean = -16, head = 8, hop = 2.5) + list("gather" = 0.55),
				limb_pose(ra = 28, re = 6, la = 28, le = 6, rl = 12, ll = 12, hop = 1.5, flare = 0.2) + list("r_short" = 4, "l_short" = 4, "r_lift" = 4, "l_lift" = 4, "gather" = 0.55))
		if ("legs out full")
			// Sitting up, the hands in the lap.
			return list(
				limb_pose(ra = 40, re = 34, la = 34, le = 40, rl = 80, rk = 6, ll = 86, lk = 2, lean = -4, head = 2, hop = 2.5) + list("gather" = 0.55),
				limb_pose(ra = 20, re = -58, la = 20, le = -58, rl = 12, ll = 12, hop = 1.5, flare = 0.2) + list("r_short" = 4, "l_short" = 4, "r_lift" = 4, "l_lift" = 4, "gather" = 0.55))
		if ("knees up")
			return list(
				limb_pose(ra = 62, re = 14, la = 54, le = 20, rl = 126, rk = -140, ll = 116, lk = -128, lean = 10, hop = 1) + list("gather" = 0.5),
				limb_pose(ra = 16, re = -84, la = 16, le = -84, rl = 6, ll = 6) + list("r_lift" = 7, "l_lift" = 7, "r_ashort" = 1, "l_ashort" = 1, "gather" = 0.35))
		if ("kneeling")
			// Sitting back on the heels: from the front no shins, from behind the soles.
			var/list/arms = limb_pose(ra = 16, re = -44, la = 16, le = -44, rl = 8, ll = 8, hop = 1) + list("r_ashort" = 1, "l_ashort" = 1)
			return list(
				limb_pose(ra = 20, re = 40, la = 18, le = 44, rl = 78, rk = -164, ll = 72, lk = -158, lean = 2, hop = 3) + list("gather" = 0.45),
				arms + list("r_short" = 10.4, "l_short" = 10.4, "r_lift" = -3.6, "l_lift" = -3.6, "gather" = 0.45),
				arms + list("r_short" = 4, "l_short" = 4, "r_lift" = 4, "l_lift" = 4, "gather" = 0.6))
		if ("lounging")
			return list(
				limb_pose(ra = 30, re = 20, la = -46, le = 30, rl = 86, rk = -4, ll = 112, lk = -84, lean = -38, head = 30, hop = 2.5) + list("gather" = 0.5),
				limb_pose(ra = 20, re = -10, la = -10, le = 100, rl = 16, rk = -10, ll = -14, lk = -6, lean = -26, head = -30, hop = 1, spin = 66) + list("gather" = 0.1))
		if ("on the back")
			return list(
				limb_pose(ra = 180, re = -60, la = 180, le = -60, rl = 2, ll = 44, lk = -84, head = 6, hop = 1, flare = -1, spin = -90),
				limb_pose(ra = 140, re = 100, la = 140, le = 100, rl = -3, ll = 6, lk = -14, hop = 2, spin = 90))
		if ("on the back full")
			// The hands on the belly.
			return list(
				limb_pose(ra = 16, re = 40, la = 12, le = 44, rl = 2, ll = 44, lk = -84, head = 6, hop = 1, flare = -1, spin = -90),
				limb_pose(ra = 16, re = -62, la = 16, le = -62, rl = -3, ll = 6, lk = -14, hop = 2, spin = 90))
		// On the way down and up.
		if ("squat")
			return list(
				limb_pose(ra = 40, re = 20, la = -8, le = 30, rl = 78, rk = -128, ll = 62, lk = -122, lean = 22, head = -12) + list("gather" = 0.3),
				limb_pose(ra = 30, re = -20, la = 34, le = -10, rl = 10, rk = -10, ll = 10, lk = -10, nod = 1.5) + list("r_lift" = 6, "l_lift" = 6, "gather" = 0.25))
		if ("hand down")
			return list(
				limb_pose(ra = 30, re = 30, la = -44, le = -6, rl = 88, rk = -96, ll = 80, lk = -90, lean = -8, head = 4, hop = 1) + list("gather" = 0.45),
				limb_pose(ra = 26, re = -30, la = 34, le = 6, rl = 10, rk = -10, ll = 10, lk = -10, lean = 5, head = -3, nod = 0.5) + list("r_lift" = 6, "l_lift" = 6, "r_short" = 2, "l_short" = 2, "gather" = 0.4))
		if ("one knee")
			return list(
				limb_pose(ra = 36, re = 30, le = 20, rl = 82, rk = -84, ll = 6, lk = -96, lean = 6) + list("gather" = 0.25),
				limb_pose(ra = 20, re = -40, la = 20, le = -20, rl = 8, rk = -8, ll = 6) + list("r_lift" = 6, "l_short" = 5.5, "l_lift" = -3, "gather" = 0.25))
	return null

/// Returns how somebody goes from one way to rest to another, as a list of list(time, easing, name of the pose). Null is standing.
/proc/limb_floor_route(from, goal)
	if (from == goal)
		return list(list(3, "out", goal))
	if (!from)
		if (goal == "kneeling")
			return list(list(3, "ease", "one knee"), list(3, "ease", goal))
		. = list(list(3, "ease", "squat"), list(2.5, "ease", "hand down"))
		if (limb_floor_lies(goal))
			. += list(list(3, "out", "legs out"), list(4, "ease", goal))
		else
			. += list(list(3, "ease", goal))
		return
	if (!goal)
		if (from == "kneeling")
			return list(list(3, "ease", "one knee"), list(3, "ease", null))
		. = list()
		if (limb_floor_lies(from))
			. += list(list(4, "ease", "legs out"))
		. += list(list(3, "ease", "hand down"), list(2.5, "ease", "squat"), list(3, "ease", null))
		return
	if (limb_floor_lies(from) != limb_floor_lies(goal) && from != "legs out" && goal != "legs out")
		return list(list(4, "ease", "legs out"), list(3.5, "ease", goal))
	return list(list(4, "ease", goal))

/// Returns a pose with the legs of somebody who sits or lies as in seat: only the arms, the trunk and the head are its own.
/proc/limb_over_seat(list/pose, list/seat)
	if (!seat)
		return pose
	var/static/list/upper = limb_upper_numbers()
	. = seat.Copy()
	for (var/k in upper)
		.[k] = pose[k]

// ---- The rig ----

/// Goes down to rest on the ground in the way of this name, or shifts to it from another. With a time in tenths of a second it goes straight there, and with 0 it is there at once, for somebody who rested there already. The game sees to it that the limbs are free, and calls it again when they turn.
/obj/effect/limb_rig/proc/settle_down(name, time = null)
	set waitfor = FALSE
	if (!limb_floor_ways()[name])
		return
	var/from = low
	if (mode != floor_mode())
		start(floor_mode())
	for (var/obj/effect/limb_rig/R in rigs())
		R.low = name
	var/way = limb_facing(owner.dir)
	if (facing != way)
		if (from == name)
			time = 0 // somebody who turns shows from the other side, and does not get up for it
		else
			face_all(way)
	var/full = hands_full()
	for (var/obj/effect/limb_rig/R in rigs())
		R.seat_pose = limb_floor_pose(name, turn(way, R.by), R.joints, full)
	ground_line(TRUE)
	if (isnull(time))
		floor_walk(limb_floor_route(from, name))
	else if (time > 0)
		floor_walk(list(list(time, "out", name)))
	else
		floor_run++
		for (var/obj/effect/limb_rig/R in rigs())
			R.face_due = null
			R.face(turn(way, R.by))
			R.pose = R.seat_pose
			R.pose_key = null
			R.pose_key_for = null
			R.settle()

/// Gets up from the ground, then lets the limbs rest.
/obj/effect/limb_rig/proc/get_up()
	set waitfor = FALSE
	if (!low)
		return
	var/list/route = limb_floor_route(low, null)
	for (var/obj/effect/limb_rig/R in rigs())
		R.low = null
	if (floor_walk(route))
		rest(1)

/// Forgets the ground at once, for whoever jumps up to do something else.
/obj/effect/limb_rig/proc/leave_floor()
	if (!low && !on_ground)
		return
	floor_run++
	for (var/obj/effect/limb_rig/R in rigs())
		R.low = null
		R.seat_pose = null
	ground_line(FALSE)

/// Goes through the stages of a route. Returns FALSE when something else moves the limbs before the end.
/obj/effect/limb_rig/proc/floor_walk(list/route)
	var/me = ++floor_run
	var/full = hands_full()
	for (var/list/stage in route)
		for (var/obj/effect/limb_rig/R in rigs())
			R.strike(limb_floor_pose(stage[3], R.facing, R.joints, full), stage[1], stage[2], arms_busy() ? "lower" : null)
		sleep(stage[1])
		if (!owner || floor_run != me || mode != floor_mode())
			return FALSE
	return TRUE

/// TRUE when either hand holds something.
/obj/effect/limb_rig/proc/hands_full()
	return held_images ? TRUE : FALSE

/// Puts the hands of somebody on the ground where they belong when something was taken up or put away.
/obj/effect/limb_rig/proc/hands_changed()
	var/full = hands_full()
	if (seat_pose == limb_floor_pose(low, facing, joints, full))
		return
	if (mode == floor_mode())
		settle_down(low, 3)
		return
	for (var/obj/effect/limb_rig/R in rigs())
		R.seat_pose = limb_floor_pose(low, R.facing, R.joints, full)

/// Lays the legs of somebody on the ground out for another way they face, while their arms are at something.
/obj/effect/limb_rig/proc/seat_to(new_dir)
	seat_pose = limb_floor_pose(low, new_dir, joints, hands_full())
	pose = limb_over_seat(pose, seat_pose)
	pose_key = null
	pose_key_for = null

/// The mode of a rig that rests on the ground.
/obj/effect/limb_rig/proc/floor_mode()
	return LIMBS_SITTING

/// Returns TRUE for a mode that whoever rests on the ground goes on resting through.
/obj/effect/limb_rig/proc/stays_on_ground(new_mode, datum/limb_routine/what)
	return new_mode == floor_mode() || new_mode == LIMBS_WORKING || what?.on_ground

/// Hides what hangs below the ground while the owner rests on it, such as the tails of a coat, or shows it again.
/obj/effect/limb_rig/proc/ground_line(on)
	for (var/obj/effect/limb_rig/R in rigs())
		R.on_ground = on
		R.filters = R.all_filters()
		if (R.direct_vis && length(R.filters))
			R.to_direct(FALSE)
	held_again()
	if (has_active_betweens())
		tell("dress")

/// Returns every filter of the rig: those of what is worn, and the ground's while the owner rests on it.
/obj/effect/limb_rig/proc/all_filters()
	if (!on_ground)
		return worn_filters
	. = list()
	if (worn_filters)
		. += worn_filters
	. += limb_ground_filter(mask_icon)

/// Returns the filter that hides everything below the feet of somebody standing.
/proc/limb_ground_filter(mask_icon)
	var/static/list/kept = list()
	var/key = "\ref[mask_icon]"
	if (!kept[key])
		var/icon/I = icon(mask_icon, "solid", SOUTH, 1)
		I.Scale(96, 96)
		I.DrawBox(null, 1, 33, 96, 96)
		kept[key] = filter(type = "alpha", icon = I, flags = MASK_INVERSE)
	return kept[key]
