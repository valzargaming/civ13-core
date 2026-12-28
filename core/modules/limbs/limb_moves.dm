// The movements people of any SS13-family game make: how a movement is written, and the table they are looked up in.
// Blows, blocks and hits taken are in limb_moves_fight.dm, bows and guns in limb_moves_shoot.dm, gestures and handling
// things in limb_moves_everyday.dm, furniture in limb_moves_furniture.dm, work in limb_moves_work.dm and more ways of
// walking in limb_ways.dm. What plays them is limb_person.dm.
//
// A movement is written once: for the right hand, facing east for side on and south for the front. Turning to face west
// mirrors the lean, the head and a step aside, and the left hand swaps the arms. A move is list(time, easing, pose side
// on, pose from the front, pose from behind when that differs).

/// Act, facing and hand = its moves, worked out once each.
var/global/list/limb_act_cache = null

/// A game's own movement by name, written as above, or null when it has none of that name.
/datum/core_hooks/proc/limb_act_moves(act)
	return null

/// Returns the moves of a named act for a facing, or null when there is no such act.
/proc/limb_act_moves(act, way, left)
	var/key = "[act]-[way]-[!!left]"
	LAZYINITLIST(limb_act_cache)
	if (isnull(limb_act_cache[key]))
		var/list/written = core_hooks().limb_act_moves(act) || limb_fight_moves(act) || limb_shoot_moves(act) || limb_gesture_moves(act) || limb_handling_moves(act) || limb_furniture_moves(act) || limb_music_moves(act)
		var/list/moves = list()
		var/hold = findtext(act, " both") ? (findtext(act, "pistol") ? 0.6 : 3.2) : 0
		for (var/list/move in written)
			moves += list(list(move[1], move[2], limb_faced_round(move[3], move[4], move.len > 4 ? move[5] : null, way, left, hold, limb_hands_inward(act))))
		limb_act_cache[key] = moves
	var/list/found = limb_act_cache[key]
	return found.len ? found : null

/// Turns the bent legs of a pose seen from the front or back so that the knees point at the viewer, not out to the sides: a short thigh with the shin upright under it.
/proc/limb_knees_ahead(list/P)
	for (var/s in list("r", "l"))
		var/thigh = P["[s]_leg"]
		var/shin = thigh + P["[s]_knee"]
		if (thigh < 4 || P["[s]_knee"] > -18 || P["[s]_lift"])
			continue
		P["[s]_lift"] = round(5 * (1 - cos(thigh)) + 6 * (1 - cos(shin)) + thigh * 0.05, 0.5)
		P["[s]_leg"] = 10
		P["[s]_knee"] = -10

/// Returns whichever pose suits a facing, for the hand that acts, with the arms from the front and from behind worked out in the round (limb_arms_rounded()).
/// hold is for a thing held in both hands: how many pixels apart they are on it (limb_arms_gripped()). inward is limb_hands_inward().
/proc/limb_faced_round(list/side, list/front, list/behind, way, left, hold, inward)
	if (way == SOUTH || way == NORTH)
		var/from_front = way == SOUTH
		var/list/P = from_front || !behind ? front.Copy() : behind.Copy()
		if (hold && P["r_aim"])
			limb_arms_gripped(P, side, front["r_angle"], side["r_angle"], from_front, hold)
		else if (front["x"] || front["y"])
			// Somebody who stands off their spot to reach something has the hands where they are written.
			limb_arms_rounded(P, side, from_front, TRUE)
		else
			// From behind they are the same arms as from the front, seen from the other side.
			limb_arms_rounded(P, side, TRUE, FALSE, front, inward)
		if (from_front)
			front = P
		else
			behind = P
	return limb_faced(side, front, behind, way, left)

/// Returns whichever pose suits a facing, for the hand that acts.
/proc/limb_faced(list/side, list/front, list/behind, way, left)
	var/list/P
	if (way & (EAST | WEST))
		P = side.Copy()
		if (way == WEST)
			P["lean"] = -P["lean"]
			P["head"] = -P["head"]
			P["spin"] = -P["spin"]
			P["x"] = -P["x"]
			P["hip"] = -P["hip"]
		return left ? limb_pose_other_hand(P) : P
	P = way == NORTH && behind ? behind : front
	P = P.Copy()
	limb_knees_ahead(P)
	if (way == NORTH)
		// Seen from behind, left and right of the screen change places; limbs are told by side, leans by the screen.
		for (var/k in list("lean", "head", "hip", "x"))
			P[k] = -P[k]
	return left ? limb_pose_mirrored(P) : P

/// Returns a pose with the thing in the right hand pointed at an angle, and that in the left at another.
/proc/limb_point(list/P, angle, other_angle)
	P["r_aim"] = 1
	P["r_angle"] = angle
	if (!isnull(other_angle))
		P["l_aim"] = 1
		P["l_angle"] = other_angle
	return P

/// Returns moves that go back and forth between two poses, each a list(side on, front) or list(side on, front, behind).
/proc/limb_swings(list/one, list/other, times, time, kind = "ease")
	. = list()
	for (var/i = 1 to times)
		. += list(list(time, kind) + one)
		. += list(list(time, kind) + other)

/// Bends the arm with a drink so the drink is held up in front of the chest, and returns the pose.
/proc/limb_keep_level(list/P, cup, side)
	if (cup)
		P["[cup]_arm"] = side ? 34 : 30
		P["[cup]_elbow"] = side ? 62 : -112
		P["[cup]_ashort"] = 0
		P["[cup]_ahead"] = 0
		P["[cup]_bend"] = 0
	return P
