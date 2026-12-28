// More ways of walking than limb_gaits.dm has: hauling and towing a load, limping, wading, swimming, strolling and
// running in panic. " l" is for the left hand or leg. All but swimming are steps, so no foot slides: limb_way_steps() has
// their legs and limb_way_pose() adds the arms and the trunk.

/// Returns the sizes of these gaits, for a game that wants them: add them to what its own limb_gaits() hook returns.
/proc/limb_way_sizes()
	return list(
		"stroll" = list(22, 24, 6),
		"panic run" = list(44, 44, 3.2),
		"swim" = list(0, 40, 9), "wade" = list(16, 16, 8),
		"haul" = list(26, 18, 6), "haul l" = list(26, 18, 6),
		"tow" = list(25, 22, 5), "tow l" = list(25, 22, 5),
		"limp" = list(24, 20, 6), "limp l" = list(24, 20, 6))

/// Returns the numbers of the steps of these gaits and of sneaking (limb_step_size()).
/proc/limb_way_steps()
	var/list/haul = limb_step_like("walk", list("ground" = 12, "round" = 5.5, "least" = 5, "most" = 6, "ahead" = 0.32, "fold" = 34, "lift" = 8, "crouch" = 0.9, "arm" = 10, "lean" = 17, "twist" = 3))
	var/list/tow = limb_step_like("walk", list("ground" = 14, "round" = 4.5, "least" = 4, "arm" = 14, "lean" = 4, "twist" = 4))
	// The bad leg is hurried through and kept stiff, and the good one takes a quick step.
	var/list/limp = limb_step_like("walk", list("ground" = 13, "round" = 5, "least" = 5, "most" = 6, "arm" = 14, "twist" = 4))
	limp["bad"] = limb_step_like("walk", list("ahead" = 0.55, "landing" = 4, "loaded" = 4, "leaving" = 8, "fold" = 18, "lift" = 3, "tuck" = 0.06, "rise" = 0.9))
	return list(
		"sneak" = limb_step_like("walk", list("ground" = 11, "round" = 5.5, "least" = 4, "most" = 6, "ahead" = 0.5, "fold" = 24, "lift" = 10, "tuck" = 0.04, "crouch" = 1.6,
			"arm" = 14, "arm_middle" = 30, "elbow" = 54, "elbow_more" = 5, "out" = 9, "lean" = 14, "twist" = 5, "reach" = 1.3, "rise" = 1.8, "sway" = 0.6)),
		"stroll" = limb_step_like("walk", list("round" = 5.2, "least" = 4, "arm" = 27, "arm_middle" = -4, "elbow" = 18, "twist" = 9, "sway" = 1.2)),
		"panic run" = limb_step_size("sprint"),
		"wade" = limb_step_like("walk", list("ground" = 12, "round" = 6, "least" = 5, "most" = 6, "fold" = 52, "lift" = 18, "lean" = 8, "twist" = 9)),
		"haul" = haul, "haul l" = haul, "tow" = tow, "tow l" = tow, "limp" = limp, "limp l" = limp)

/// Returns the pose of any gait of the core at an angle of its round. level is the hand with a thing kept upright, such as a drink.
/// steps is the same moment of a gait made of steps as this body walks it (step_pose()); without it the legs only swing, for somebody who stays on the spot.
/proc/limb_way_pose(which, angle, facing, level, list/steps)
	if (which == "stroll" || which == "panic run")
		return limb_manner_pose(which, angle, facing, level, steps)
	if (which == "swim" || which == "wade")
		return limb_water_pose(which, angle, facing, steps)
	if (findtext(which, "haul") || findtext(which, "tow") || findtext(which, "limp"))
		return limb_burdened_pose(which, angle, facing, level, steps)
	return steps || limb_gait_pose(which, angle, facing)

/// Returns which way the weight goes in a pose of steps seen from the front or from behind, -1 to 1: onto the foot that is down. The shoulders of limb_step_pose() go 1.5 degrees the other way. s is for a gait without steps.
/proc/limb_step_onto(list/steps, s)
	return steps ? steps["lean"] / -1.5 : s

/// Returns the pose of somebody wading or swimming, at an angle of their round.
/proc/limb_water_pose(which, angle, facing, list/steps)
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/s = sin(angle)
	var/c = cos(angle)
	var/list/P
	if (which == "wade")
		// Pushing against the water, the arms held up out of it and out for balance.
		P = steps || limb_gait_pose("walk", angle, facing)
		limb_arm_held(P, "r", side, 44 - 20 * s, 48, 34)
		limb_arm_held(P, "l", side, 44 + 20 * s, 48, 34)
		if (side)
			P["lean"] = ahead * (8 + 2 * c)
		else
			P["lean"] = 3 * limb_step_onto(steps, s)
			P["head"] = -P["lean"]
		return P
	// A crawl: low in the water, one arm coming over as the other pulls back under it.
	if (side)
		P = limb_pose(ra = 180 - angle, re = 40 * max(0, -s), la = 360 - angle, le = 40 * max(0, s), rl = 14 * s, ll = -14 * s, lean = ahead * (46 + 3 * c), head = ahead * -30, hop = -5)
	else
		P = limb_pose(ra = 88 + 66 * s, re = facing == SOUTH ? -34 - 26 * c : 24, la = 88 - 66 * s, le = facing == SOUTH ? -34 + 26 * c : 24, lean = 5 * s, head = -5 * s, hop = -5, nod = facing == SOUTH ? 1 : 0)
	P["steady"] = 1
	return P

/// Returns the pose of a walk with a load behind or a bad leg, at an angle of its round. " l" is for the left hand or leg.
/proc/limb_burdened_pose(which, angle, facing, cup, list/steps)
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/near = facing == SOUTH ? 1 : -1
	var/s = sin(angle)
	var/hand = (copytext(which, -2) == " l") ? "l" : "r"
	var/list/P = steps || limb_gait_pose("walk", angle, facing)
	if (findtext(which, "limp"))
		// The good leg takes a full step, the bad one is hurried through and kept stiff, and the body dips over it.
		var/on_bad = max(0, (hand == "r" ? 1 : -1) * (steps ? sin(angle - 122) : s))
		if (side)
			if (!steps)
				P["[hand]_leg"] *= 0.45
				P["[hand]_knee"] = -4
			P["lean"] = ahead * (3 + 9 * on_bad)
			P["head"] = ahead * -4 * on_bad
		else
			if (!steps)
				P["[hand]_short"] = 0.4
			P["lean"] = (hand == "r" ? -near : near) * 7 * on_bad
			P["hip"] = (hand == "r" ? -near : near) * 0.9 * on_bad
			P["head"] = -P["lean"] * 0.6
		// The arm on that side is kept still.
		limb_arm_held(P, hand, side, 8, 14)
		P["nod"] = 0.8 * on_bad
		return limb_keep_level(P, cup, side)
	// One hand back on the load. A heavy one is leaned against, the knees bent.
	var/heavy = !!findtext(which, "haul")
	// From the front a hand far behind the back would show above the hip it is hidden by.
	limb_arm_held(P, hand, side, facing == SOUTH ? -16 : (heavy ? -52 : -34), 4, 13)
	if (heavy)
		if (side)
			P["lean"] = ahead * (17 + 3 * sin(angle * 2))
			P["head"] = ahead * -9
			if (!steps)
				P["r_knee"] -= 14
				P["l_knee"] -= 14
				P["steady"] = 0
		else
			P["nod"] = facing == SOUTH ? 1.6 : 0.4
			P["lean"] = 2.5 * limb_step_onto(steps, s)
			P["head"] = -P["lean"]
	return cup == hand ? P : limb_keep_level(P, cup, side)

/// Returns the pose of a walk with a manner of its own, at an angle of its round.
/proc/limb_manner_pose(which, angle, facing, cup, list/steps)
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/s = sin(angle)
	var/roll = sin(angle * 2)
	if (which == "panic run")
		// Both arms wave over the head, whatever the legs do.
		var/list/P = steps || limb_gait_pose("sprint", angle, facing)
		for (var/hand in list("r", "l"))
			var/wave = hand == "r" ? 1 : -1
			P["[hand]_arm"] = 150 + 18 * s * wave
			P["[hand]_elbow"] = 14 + 26 * roll * wave
			P["[hand]_ashort"] = 0
			P["[hand]_ahead"] = 0
			P["[hand]_bend"] = 0
		P["head"] = side ? ahead * -8 : 6 * s
		return P
	// Leaning back a little, loose in the arms, a roll of the shoulders and a nod on every step.
	var/list/P = steps || limb_gait_pose("walk", angle, facing)
	if (side)
		if (!steps)
			P["r_leg"] = 22 * s
			P["l_leg"] = -22 * s
			P["r_arm"] = -26 * s - 4
			P["l_arm"] = 26 * s - 4
			P["r_elbow"] = 20
			P["l_elbow"] = 20
		P["lean"] = ahead * (-4 + 2.5 * roll)
		P["head"] = ahead * (3 - 4 * roll)
	else
		if (!steps)
			P["r_arm"] = 12 + 5 * s
			P["l_arm"] = 12 - 5 * s
			P["hip"] = 1.4 * s
		P["lean"] = 3 * limb_step_onto(steps, s)
		P["head"] = -P["lean"]
	P["nod"] = 0.5 + 0.5 * roll
	return limb_keep_level(P, cup, side)
