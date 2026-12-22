// Poses for moving limbs (limb_rig.dm). A pose is a list of numbers, and a number left out is 0,
// which is how somebody stands still:
//   hip     pixels the hips swing to the right of the screen, feet planted
//   lean    degrees the trunk leans clockwise from the hips
//   head    degrees the head tilts clockwise; nod: pixels it drops
//   r_arm, l_arm      degrees an arm is raised away from the body (forward, side on); 180 is straight up
//   r_elbow, l_elbow  degrees the forearm bends further the same way
//   r_leg, l_leg      degrees a thigh is raised, the same way
//   r_knee, l_knee    degrees the shin bends further; minus folds it back under
//   hop     pixels off the ground; flare: how far a skirt spreads, 0 to 1; swish: degrees it swings
//   x, y    pixels the whole body stands from its spot
//   spin    degrees the whole body turns clockwise about the waist: 90 lies on its side, 180 stands on its head
//   squash  how much shorter the whole body is, 0 to 1
//   r_short, l_short, r_ashort, l_ashort   pixels a leg or an arm is drawn shorter, pointing at the viewer or away
//   steady  1 keeps the trunk level however the legs bend, with the legs stretched to reach the ground; 2 only keeps it level
// The body drops by itself when both legs bend, so the lowest foot stays on the ground.

/// Returns a pose from short names: right and left arm, elbow, leg and knee, then the trunk and the whole body.
/proc/limb_pose(ra, re, la, le, rl, rk, ll, lk, hip, lean, head, nod, hop, flare, x, y, spin, squash)
	return list("r_arm" = ra, "r_elbow" = re, "l_arm" = la, "l_elbow" = le, "r_leg" = rl, "r_knee" = rk, "l_leg" = ll, "l_knee" = lk,
		"hip" = hip, "lean" = lean, "head" = head, "nod" = nod, "hop" = hop, "flare" = flare, "x" = x, "y" = y, "spin" = spin, "squash" = squash)

/// Returns the same pose with left and right swapped.
/proc/limb_pose_mirrored(list/P)
	. = list()
	for (var/k in P)
		switch (copytext(k, 1, 3))
			if ("r_")
				.["l_" + copytext(k, 3)] = P[k]
			if ("l_")
				.["r_" + copytext(k, 3)] = P[k]
			else
				.[k] = (k in list("hip", "lean", "head", "x")) ? -P[k] : P[k]

/// Returns a pose with only the arms swapped, for something held in the other hand side on.
/proc/limb_pose_other_hand(list/P)
	. = P.Copy()
	for (var/k in list("arm", "elbow", "ashort"))
		.["r_[k]"] = P["l_[k]"]
		.["l_[k]"] = P["r_[k]"]

/// Returns the way a four-way icon shows for a direction.
/proc/limb_facing(direction)
	if (direction & (EAST | WEST))
		return direction & (EAST | WEST)
	return direction || SOUTH

/// Returns how far along a move is, 0 to 1, for an even share of its time: "in" speeds up, "out" slows down, "line" is even, anything else eases both ways.
/proc/limb_ease(t, kind)
	switch (kind)
		if ("in")
			return t * t
		if ("out")
			return 1 - (1 - t) * (1 - t)
		if ("line")
			return t
	return (1 - cos(t * 180)) / 2

/// Turns point x, y clockwise by degrees about 0, 0 and returns list(x, y).
/proc/limb_turned(x, y, degrees)
	return list(x * cos(degrees) + y * sin(degrees), y * cos(degrees) - x * sin(degrees))

/// Returns a transform that takes the joint at x, y to the point target, turned by degrees.
/proc/limb_joint_matrix(x, y, list/target, degrees, scale_x = 1, scale_y = 1)
	var/matrix/M = matrix()
	M.Translate(-x, -y)
	if (scale_x != 1 || scale_y != 1)
		M.Scale(scale_x, scale_y)
	M.Turn(degrees)
	M.Translate(target[1], target[2])
	return M

/// Where a body's joints are, in pixels from the middle of its icon, for somebody facing SOUTH. The base
/// suits the 32 by 32 human of SS13-family games. A game with other bodies makes a subtype and returns one
/// shared copy of it from core_hooks().limb_joints().
/datum/limb_joints
	var/crown_y = 14
	var/neck_y = 6.5
	var/shoulder_y = 3.5
	var/elbow_y = -0.5
	var/waist_y = -4
	var/hip_y = -5
	var/hand_y = -7
	/// The middle of the closed hand, where things are held.
	var/fist_y = -4
	var/knee_y = -10
	var/foot_y = -16
	/// The middle of the body seen from the front, and how far to each side the joints are.
	var/middle = -0.5
	var/shoulder_out = 6
	var/elbow_out = 6.5
	var/hip_out = 2.5
	/// Side on: how far behind the middle the shoulder and hip are.
	var/shoulder_back = 3
	var/hip_back = 0.5
	/// The icon's size, and how many pixels of trunk are moved in behind the near arm side on.
	var/icon_size = 32
	var/fill_shift = 4
	/// Rows from the top between which a gap between the legs tells trousers from a skirt, and the two columns looked at.
	var/hem_from = 23
	var/hem_to = 31
	var/list/hem_columns = list(15, 16)
	/// The first row from the top under the hands, for a skirt so wide that it covers them, and the columns of the hands.
	var/wide_row = 21
	var/list/hand_columns = list(9, 23)

/// The base's joints, made on first use.
var/global/datum/limb_joints/limb_joints_shared = null

/// Returns the transform of every joint for a pose, as joint name = matrix. facing is the way the body
/// faces; holds has "r" and "l" = list(x, y) of where a held thing is taken hold of; grip is how far it turns
/// with the forearm, or less than 0 to leave it with the trunk; strapped lists the arms with a shield on the
/// forearm, which never turns; wrist is how far a held thing turns back as an arm is raised to the side, seen from
/// the front or back, so that a blade stays off the face. null turns it by grip there too.
/datum/limb_joints/proc/matrices(list/P, facing, list/holds, grip = 1, list/strapped, wrist = null)
	var/side = facing & (EAST | WEST)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	var/mid = side ? 0 : middle
	// Clockwise raises the limb on the left of the screen, and a limb pointing west.
	var/list/sign = side ? list("r" = -mirror, "l" = -mirror) : list("r" = mirror, "l" = -mirror)
	var/list/out = list()
	var/sway = P["hip"]
	var/sway_turn = arcsin(max(-0.9, min(0.9, sway / (hip_y - foot_y))))
	var/list/legs = list()
	var/low = 1000
	var/spread = 0
	for (var/s in list("r", "l"))
		var/hip_x = side ? -hip_back * mirror : mid + (s == "r" ? -hip_out : hip_out) * mirror
		var/thigh = sign[s] * P["[s]_leg"] + sway_turn
		var/shin = thigh + sign[s] * P["[s]_knee"]
		var/length = 1 - P["[s]_short"] / (hip_y - foot_y)
		if (P["steady"] == 1)
			length *= min(1.12, 1 / max(0.8, cos(thigh)))
		var/list/knee = limb_turned(0, (knee_y - hip_y) * length, thigh)
		knee[1] += hip_x + sway
		knee[2] += hip_y
		var/list/foot = limb_turned(0, (foot_y - knee_y) * length, shin)
		low = min(low, knee[2] + foot[2])
		spread += thigh * sign[s]
		legs[s] = list(hip_x, thigh, shin, knee, list(knee[1] + foot[1], knee[2] + foot[2]), length)
	var/drop = P["steady"] ? 0 : foot_y - low
	// Every end of the body, to find what touches the ground in a spin.
	var/list/ends = list()
	for (var/s in legs)
		var/list/L = legs[s]
		var/list/knee = L[4]
		ends += list(list(L[5][1], L[5][2] + drop), list(knee[1], knee[2] + drop))
		out["[s]_thigh"] = limb_joint_matrix(L[1], hip_y, list(L[1] + sway, hip_y + drop), L[2], 1, L[6])
		out["[s]_shin"] = limb_joint_matrix(L[1], knee_y, list(knee[1], knee[2] + drop), L[3], 1, L[6])
	var/list/waist = list(mid + sway, waist_y + drop)
	var/lean = P["lean"]
	out["torso"] = limb_joint_matrix(mid, waist_y, waist, lean)
	out["fill"] = out["torso"]
	out["skirt"] = limb_joint_matrix(mid, waist_y, waist, sway_turn + lean * 0.3 + P["swish"], 1 + max(P["flare"] * 0.35, min(0.3, abs(spread) * 0.003)))
	var/list/neck = limb_turned(0, neck_y - waist_y, lean)
	var/list/crown = limb_turned(0, crown_y - neck_y, lean + P["head"])
	ends += list(list(neck[1] + waist[1] + crown[1], neck[2] + waist[2] + crown[2]))
	out["head"] = limb_joint_matrix(mid, neck_y, list(neck[1] + waist[1], neck[2] + waist[2] - P["nod"]), lean + P["head"])
	for (var/s in list("r", "l"))
		var/shoulder_x = side ? -shoulder_back * mirror : mid + (s == "r" ? -shoulder_out : shoulder_out) * mirror
		var/elbow_x = hand_x(s, facing)
		var/length = 1 - P["[s]_ashort"] / (shoulder_y - hand_y)
		var/upper = lean + sign[s] * P["[s]_arm"]
		var/fore = upper + sign[s] * P["[s]_elbow"]
		var/list/shoulder = limb_turned(shoulder_x - mid, shoulder_y - waist_y, lean)
		shoulder[1] += waist[1]
		shoulder[2] += waist[2]
		out["[s]_upper"] = limb_joint_matrix(shoulder_x, shoulder_y, shoulder, upper, 1, length)
		var/list/elbow = limb_turned(elbow_x - shoulder_x, (elbow_y - shoulder_y) * length, upper)
		elbow[1] += shoulder[1]
		elbow[2] += shoulder[2]
		out["[s]_fore"] = limb_joint_matrix(elbow_x, elbow_y, elbow, fore, 1, length)
		var/list/hand = limb_turned(0, (hand_y - elbow_y) * length, fore)
		hand[1] += elbow[1]
		hand[2] += elbow[2]
		if (grip < 0)
			out["[s]_held"] = out["torso"]
		else
			var/list/hold = (holds ? holds[s] : null) || list(elbow_x, fist_y)
			// At rest it hangs where the standing icon has it, and is in the hand once the arm has moved a little.
			var/apart = max(0, 1 - (abs(P["[s]_arm"]) + abs(P["[s]_elbow"])) / 40)
			if (s in strapped)
				var/list/strap = limb_turned((hold[1] - elbow_x) * apart, (fist_y - elbow_y) * (1 - apart) + (hold[2] - elbow_y) * apart, fore)
				out["[s]_held"] = limb_joint_matrix(hold[1], hold[2], list(elbow[1] + strap[1], elbow[2] + strap[2]), 0)
			else
				var/turn = fore * grip
				if (!side && !isnull(wrist))
					turn = -wrist * sign[s] * max(0, sign[s] * fore)
				var/list/fist = limb_turned(0, (fist_y - elbow_y) * length, fore)
				out["[s]_held"] = limb_joint_matrix(hold[1], hold[2], list(elbow[1] + fist[1] + (hold[1] - elbow_x) * apart, elbow[2] + fist[2] + (hold[2] - fist_y) * apart), turn)
		ends += list(shoulder, hand)
	// The whole body: turned about the waist, then set down so that whatever is lowest touches the ground.
	var/spin = P["spin"]
	var/ground = foot_y
	if (spin % 360)
		ground = 1000
		for (var/list/end in ends)
			var/list/at = limb_turned(end[1] - waist[1], end[2] - waist[2], spin)
			ground = min(ground, at[2] + waist[2])
	var/matrix/whole = matrix()
	whole.Translate(-waist[1], -waist[2])
	whole.Turn(spin)
	whole.Translate(waist[1], waist[2] - ground)
	whole.Scale(1 + P["squash"] * 0.6, 1 - P["squash"])
	whole.Translate(0, foot_y + P["hop"])
	out["body"] = whole
	return out

/// Returns how far right of the middle hand s ("r" or "l") hangs for the way the body faces.
/datum/limb_joints/proc/hand_x(s, facing)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	if (facing & (EAST | WEST))
		return -shoulder_back * mirror
	return middle + (s == "r" ? -elbow_out : elbow_out) * mirror

/// The icon with the masks that cut M into moving limbs (docs/limbs.md lists its states), or null when M has none.
/datum/core_hooks/proc/limb_mask_icon(mob/M)
	return null

/// Where M's joints are. A game with other bodies returns one shared copy of its own subtype for each kind.
/datum/core_hooks/proc/limb_joints(mob/M)
	if (!limb_joints_shared)
		limb_joints_shared = new
	return limb_joints_shared

/// What M wears and holds now, as a new /datum/limb_state, or null when its limbs can't be drawn (dead, hidden,
/// in a locker).
/datum/core_hooks/proc/limb_state(mob/M)
	return null
