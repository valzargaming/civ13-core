// More ways of walking than limb_gaits.dm has: hauling and towing a load, limping, wading, swimming, strolling and
// running in panic. " l" is for the left hand or leg.

/// Returns the sizes of these gaits, for a game that wants them: add them to what its own limb_gaits() hook returns.
/proc/limb_way_sizes()
	return list(
		"stroll" = list(22, 24, 6),
		"panic run" = list(44, 44, 3.2),
		"swim" = list(0, 40, 9), "wade" = list(16, 16, 8),
		"haul" = list(26, 18, 6), "haul l" = list(26, 18, 6),
		"tow" = list(25, 22, 5), "tow l" = list(25, 22, 5),
		"limp" = list(24, 20, 6), "limp l" = list(24, 20, 6))

/// Returns the pose of any gait of the core at an angle of its round. level is the hand with a thing kept upright, such as a drink.
/proc/limb_way_pose(which, angle, facing, level)
	if (which == "stroll" || which == "panic run")
		return limb_manner_pose(which, angle, facing, level)
	if (which == "swim" || which == "wade")
		return limb_water_pose(which, angle, facing)
	if (findtext(which, "haul") || findtext(which, "tow") || findtext(which, "limp"))
		return limb_burdened_pose(which, angle, facing, level)
	return limb_gait_pose(which, angle, facing)

/// Returns the pose of somebody wading or swimming, at an angle of their round.
/proc/limb_water_pose(which, angle, facing)
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/s = sin(angle)
	var/c = cos(angle)
	var/list/P
	if (which == "wade")
		// Pushing against the water, the arms held up out of it and out for balance.
		P = limb_gait_pose("walk", angle, facing)
		P["r_arm"] = side ? 44 - 20 * s : 48 + 8 * s
		P["l_arm"] = side ? 44 + 20 * s : 48 - 8 * s
		P["r_elbow"] = side ? 48 : 22
		P["l_elbow"] = side ? 48 : 22
		P["lean"] = side ? ahead * (8 + 2 * c) : 3 * s
		return P
	// A crawl: low in the water, one arm coming over as the other pulls back under it.
	if (side)
		P = limb_pose(ra = 180 - angle, re = 40 * max(0, -s), la = 360 - angle, le = 40 * max(0, s), rl = 14 * s, ll = -14 * s, lean = ahead * (46 + 3 * c), head = ahead * -30, hop = -5)
	else
		P = limb_pose(ra = 88 + 66 * s, re = facing == SOUTH ? -34 - 26 * c : 24, la = 88 - 66 * s, le = facing == SOUTH ? -34 + 26 * c : 24, lean = 5 * s, head = -5 * s, hop = -5, nod = facing == SOUTH ? 1 : 0)
	P["steady"] = 1
	return P

/// Returns the pose of a walk with a load behind or a bad leg, at an angle of its round. " l" is for the left hand or leg.
/proc/limb_burdened_pose(which, angle, facing, cup)
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/near = facing == SOUTH ? 1 : -1
	var/s = sin(angle)
	var/hand = (copytext(which, -2) == " l") ? "l" : "r"
	var/list/P = limb_gait_pose("walk", angle, facing)
	if (findtext(which, "limp"))
		// The good leg takes a full step, the bad one is hurried through and kept stiff, and the body dips over it.
		var/on_bad = max(0, (hand == "r" ? 1 : -1) * s)
		if (side)
			P["[hand]_leg"] *= 0.45
			P["[hand]_knee"] = -4
			P["lean"] = ahead * (3 + 9 * on_bad)
			P["head"] = ahead * -4 * on_bad
			P["[hand]_arm"] = 8
			P["[hand]_elbow"] = 14
		else
			P["[hand]_short"] = 0.4
			P["lean"] = (hand == "r" ? -near : near) * 7 * on_bad
			P["hip"] = (hand == "r" ? -near : near) * 0.9 * on_bad
			P["head"] = -P["lean"] * 0.6
		P["nod"] = 0.8 * on_bad
		return limb_keep_level(P, cup, side)
	// One hand back on the load. A heavy one is leaned against, the knees bent.
	var/heavy = !!findtext(which, "haul")
	if (side)
		P["[hand]_arm"] = heavy ? -52 : -34
		P["[hand]_elbow"] = 4
		if (heavy)
			P["lean"] = ahead * (17 + 3 * sin(angle * 2))
			P["head"] = ahead * -9
			P["r_knee"] -= 14
			P["l_knee"] -= 14
			P["steady"] = 0
	else
		P["[hand]_arm"] = 16
		P["[hand]_elbow"] = -6
		P["[hand]_ashort"] = 2.2 * near
		if (heavy)
			P["nod"] = facing == SOUTH ? 1.6 : 0.4
			P["lean"] = 2.5 * s
	return cup == hand ? P : limb_keep_level(P, cup, side)

/// Returns the pose of a walk with a manner of its own, at an angle of its round.
/proc/limb_manner_pose(which, angle, facing, cup)
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/s = sin(angle)
	var/roll = sin(angle * 2)
	if (which == "panic run")
		// Both arms wave over the head, whatever the legs do.
		var/list/P = limb_gait_pose("sprint", angle, facing)
		P["r_arm"] = 150 + 18 * s
		P["l_arm"] = 150 - 18 * s
		P["r_elbow"] = 14 + 26 * roll
		P["l_elbow"] = 14 - 26 * roll
		P["r_ashort"] = 0
		P["l_ashort"] = 0
		P["head"] = side ? ahead * -8 : 6 * s
		return P
	// Leaning back a little, loose in the arms, a roll of the shoulders and a nod on every step.
	var/list/P = limb_gait_pose("walk", angle, facing)
	if (side)
		P["r_leg"] = 22 * s
		P["l_leg"] = -22 * s
		P["r_arm"] = -26 * s - 4
		P["l_arm"] = 26 * s - 4
		P["r_elbow"] = 20
		P["l_elbow"] = 20
		P["lean"] = ahead * (-4 + 2.5 * roll)
		P["head"] = ahead * (3 - 4 * roll)
	else
		P["r_arm"] = 12 + 5 * s
		P["l_arm"] = 12 - 5 * s
		P["hip"] = 1.4 * s
		P["lean"] = 3 * s
		P["head"] = -5 * s
	P["nod"] = 0.5 + 0.5 * roll
	return limb_keep_level(P, cup, side)
