// Poses for moving limbs (limb_rig.dm). A pose is a list of numbers, and a number left out is 0,
// which is how somebody stands still:
//   hip     pixels the hips swing to the right of the screen, feet planted
//   lean    degrees the trunk leans clockwise from the hips
//   head    degrees the head tilts clockwise; nod: pixels it drops
//   twist   degrees the shoulders are turned against the hips, the left one forward; minus the right one
//   r_arm, l_arm      degrees an arm is raised away from the body (forward, side on); 180 is straight up
//   r_elbow, l_elbow  degrees the forearm bends further the same way
//   r_ahead, l_ahead  from the front or from behind, degrees an arm is raised the way the body faces, which is r_arm of the same pose side on
//   r_bend, l_bend    then also the degrees the elbow bends that way, which is r_elbow side on; r_arm is how far out the arm is held (limb_arm_seen())
//   r_leg, l_leg      degrees a thigh is raised, the same way
//   r_knee, l_knee    degrees the shin bends further; minus folds it back under
//   hop     pixels off the ground; flare: how far a skirt spreads, 0 to 1; swish: degrees it swings
//   x, y    pixels the whole body stands from its spot
//   spin    degrees the whole body turns clockwise about the waist: 90 lies on its side, 180 stands on its head
//   squash  how much shorter the whole body is, 0 to 1
//   r_short, l_short, r_ashort, l_ashort   pixels a leg or an arm is drawn shorter, pointing at the viewer or away
//   r_lift, l_lift    from the front, pixels a knee comes up towards the viewer, with the shin hanging from it
//   r_slide, l_slide  pixels a pointed thing reaches farther out of the hand, which holds it nearer the end of its handle
//   gather  how far a skirt is folded down on the ground, 0 to 1 (limb_moves_floor.dm)
//   steady  1 keeps the trunk level however the legs bend, with the legs stretched to reach the ground; 2 only keeps it level
//   float   1 turns about the waist in mid-air instead of being set down on the ground
//   breath  how far the chest is filled, 0 to 1 (limb_breath.dm)
//   tip     degrees a thing that is kept level in the hand (level_hand) is tipped towards the mouth
//   r_aim, l_aim      1 points a held thing where the angle says instead of along the forearm (held_pointed, for games that have it)
//   r_angle, l_angle  where it points: 0 the way the body faces, 90 straight up side on or out to that hand's side from the front, minus the other way
// The body drops by itself when both legs bend, so the lowest foot stays on the ground.

/// Every number of a pose.
/proc/limb_pose_numbers()
	var/static/list/numbers = list("hip", "lean", "head", "nod", "r_arm", "r_elbow", "l_arm", "l_elbow", "r_leg", "r_knee", "l_leg", "l_knee",
		"hop", "flare", "x", "y", "spin", "squash", "r_short", "l_short", "r_ashort", "l_ashort", "r_lift", "l_lift", "steady", "swish", "float", "tip",
		"r_aim", "l_aim", "r_angle", "l_angle", "gather", "r_slide", "l_slide", "twist", "r_ahead", "l_ahead", "r_bend", "l_bend", "breath")
	return numbers

/// Returns a text that is the same for two poses that look the same.
/proc/limb_pose_key(list/P)
	var/static/empty_key = "                                        "
	if (!P || !P.len)
		return empty_key
	return "[P["hip"]] [P["lean"]] [P["head"]] [P["nod"]] [P["r_arm"]] [P["r_elbow"]] [P["l_arm"]] [P["l_elbow"]] [P["r_leg"]] [P["r_knee"]] [P["l_leg"]] [P["l_knee"]] [P["hop"]] [P["flare"]] [P["x"]] [P["y"]] [P["spin"]] [P["squash"]] [P["r_short"]] [P["l_short"]] [P["r_ashort"]] [P["l_ashort"]] [P["r_lift"]] [P["l_lift"]] [P["steady"]] [P["swish"]] [P["float"]] [P["tip"]] [P["r_aim"]] [P["l_aim"]] [P["r_angle"]] [P["l_angle"]] [P["gather"]] [P["r_slide"]] [P["l_slide"]] [P["twist"]] [P["r_ahead"]] [P["l_ahead"]] [P["r_bend"]] [P["l_bend"]] [P["breath"]]"

/// Returns TRUE for the joints of the trunk, the head and the arms, which can do one thing while the legs do another.
/proc/limb_upper(joint)
	var/static/list/lower = null
	if (!lower)
		lower = list("r_thigh" = TRUE, "l_thigh" = TRUE, "r_shin" = TRUE, "l_shin" = TRUE, "r_skirt" = TRUE, "l_skirt" = TRUE)
	return !lower[joint]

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
				.[k] = (k == "hip" || k == "lean" || k == "head" || k == "x" || k == "twist") ? -P[k] : P[k]

/// Returns a pose with only the arms swapped, for something held in the other hand side on.
/proc/limb_pose_other_hand(list/P)
	. = P.Copy()
	.["r_arm"] = P["l_arm"]
	.["l_arm"] = P["r_arm"]
	.["r_elbow"] = P["l_elbow"]
	.["l_elbow"] = P["r_elbow"]
	.["r_ashort"] = P["l_ashort"]
	.["l_ashort"] = P["r_ashort"]
	.["r_aim"] = P["l_aim"]
	.["l_aim"] = P["r_aim"]
	.["r_ahead"] = P["l_ahead"]
	.["l_ahead"] = P["r_ahead"]
	.["r_bend"] = P["l_bend"]
	.["l_bend"] = P["r_bend"]
	.["r_angle"] = P["l_angle"]
	.["l_angle"] = P["r_angle"]
	.["r_slide"] = P["l_slide"]
	.["l_slide"] = P["r_slide"]
	if (P["twist"])
		.["twist"] = -P["twist"]

/// Returns the way a four-way icon shows for a direction.
/proc/limb_facing(direction)
	if (direction & (EAST | WEST))
		return direction & (EAST | WEST)
	return direction || SOUTH

/// Returns how far along a move is, 0 to 1, for an even share of its time: "in" speeds up, "out" slows down, "line" is even, anything else eases both ways.
/// "whip" and "follow" go through the body one joint after the other (limb_pose_whipped()).
/proc/limb_ease(t, kind)
	switch (kind)
		if ("in")
			return t * t
		if ("out")
			return 1 - (1 - t) * (1 - t)
		if ("line")
			return t
	return (1 - cos(t * 180)) / 2

/// Returns the pose so far along a move in which every joint has a time of its own, at an even share t (0 to 1) of its time.
/// In a "whip" the hips and the trunk go first, then the upper arms, the forearms and last what the hands hold, and all of it
/// is fastest at the end. In a "follow" they come to rest in that order.
/proc/limb_pose_whipped(list/from, list/target, t, kind)
	var/static/list/late = null
	if (!late)
		late = list("r_arm" = 1, "l_arm" = 1, "r_ahead" = 1, "l_ahead" = 1, "r_ashort" = 2, "l_ashort" = 2, "r_elbow" = 2, "l_elbow" = 2, "r_bend" = 2, "l_bend" = 2, "r_slide" = 2, "l_slide" = 2, "r_angle" = 3, "l_angle" = 3)
	. = list()
	for (var/k in from | target)
		var/a = from[k]
		var/b = target[k]
		if (!a && !b)
			continue
		var/after = late[k]
		var/done
		if (kind == "whip")
			done = after ? max(0, t - 0.14 * after) / (1 - 0.14 * after) : min(1, t / 0.85)
			done = after ? done * done : (1 - cos(done * 180)) / 2
		else
			done = 1 - (1 - min(1, t / (0.55 + 0.15 * after))) ** 2
		.[k] = a + (b - a) * done

/// Returns how an arm that is raised ahead or bent forwards looks from the front, or from behind: list(degrees the upper arm shows away from
/// the body, degrees the forearm shows, how long each is drawn, as shares). An arm held out degrees from the body swings ahead about the shoulders.
/// The forearm turns a little across the body as the elbow bends, as a forearm does. What points at the viewer goes down the screen a little.
/proc/limb_arm_seen(out, turned, ahead, bend, from_front)
	var/down = from_front ? -0.35 : 0.35
	var/ahead_sin = sin(ahead)
	var/ahead_cos = cos(ahead)
	// The upper arm: to its own side, and up the screen.
	var/ux = sin(out)
	var/uy = -cos(out) * (ahead_cos - down * ahead_sin)
	// The forearm with the arm hanging down, then turned with the arm.
	var/across = -0.42 * sin(bend)
	var/ahead_by = 0.91 * sin(bend)
	var/turn_sin = sin(out + turned)
	var/turn_cos = cos(out + turned)
	var/fx = across * turn_cos + cos(bend) * turn_sin
	var/fy = across * turn_sin - cos(bend) * turn_cos
	fy = fy * (ahead_cos - down * ahead_sin) + ahead_by * (ahead_sin + down * ahead_cos)
	return list(arctan(-uy, ux), arctan(-fy, fx), max(0.45, sqrt(ux * ux + uy * uy)), max(0.6, sqrt(fx * fx + fy * fy)))

/// Raises an arm of a pose, "r" or "l": ahead and bend are what it has side on, and out how far it is held away from the body from the front and from behind.
/proc/limb_arm_held(list/P, s, side, ahead, bend, out = 5)
	P["[s]_arm"] = side ? ahead : out
	P["[s]_elbow"] = side ? bend : 0
	P["[s]_ahead"] = side ? 0 : ahead
	P["[s]_bend"] = side ? 0 : bend
	P["[s]_ashort"] = 0

/// Works out both arms of a pose seen from the front or from behind in the round, from the same moment side on, and returns the pose.
/// Written flat, an arm that reaches ahead has its elbow stuck out to the side and the forearm hanging from it. Here the pose side on says how
/// high and how far ahead the hand is, the flat one how far to the side and, within a little, how high; the elbow goes where the side view has it.
/// With kept both hands stay exactly where the flat pose has them, and inward brings them so many pixels nearer the middle.
/// flat is the pose the hands are taken from, when that is not P itself. An arm that is in the round already (r_ahead, r_bend) stays as it is.
/proc/limb_arms_rounded(list/P, list/side, from_front, kept, list/flat = P, inward = 0)
	for (var/s in list("r", "l"))
		if (P["[s]_ahead"] || P["[s]_bend"])
			continue
		if (flat["[s]_ahead"] || flat["[s]_bend"])
			for (var/k in list("arm", "elbow", "ahead", "bend", "ashort"))
				P["[s]_[k]"] = flat["[s]_[k]"]
			continue
		var/ahead = side["[s]_arm"]
		var/bend = side["[s]_elbow"]
		var/out = flat["[s]_arm"]
		var/turned = flat["[s]_elbow"]
		if (!ahead && !bend && !out && !turned)
			continue
		var/long = 1 - flat["[s]_ashort"] / 10.5
		var/list/arm = limb_arm_rounded(ahead, bend, out, turned, long, from_front, kept, -inward)
		// A hand that was written to stay on its own side of the body still does.
		var/most = min(long * (4 * sin(out) + 6.5 * sin(out + turned)), -5.5)
		if (!kept && !inward && arm[5] < most - 0.5)
			arm = limb_arm_rounded(ahead, bend, out, turned, long, from_front, kept, most - arm[5])
		limb_arm_put(P, side, s, arm)
	return P

/// Gives one arm of a pose what limb_arm_reached() returned.
/proc/limb_arm_put(list/P, list/side, s, list/arm)
	P["[s]_arm"] = arm[1]
	P["[s]_elbow"] = arm[2]
	P["[s]_ahead"] = arm[3]
	P["[s]_bend"] = arm[4]
	// How long it is drawn follows from where it points, but a blow may still reach out longer.
	P["[s]_ashort"] = min(0, side["[s]_ashort"])

/// Puts the hands of a pose seen from the front or from behind on something ahead whose width is known, a wheel, a ladder or a rope, and returns the pose.
/// Each is so many pixels from the middle of the body, to its own side, and as high and as far ahead as in side, the same moment side on. null leaves an arm alone.
/// With behind a hand that is no higher than the chin is drawn below the shoulder, where the back hides it: over the shoulder it looks like a wave.
/proc/limb_hands_apart(list/P, list/side, r_out, l_out, behind)
	for (var/s in list("r", "l"))
		var/out = s == "r" ? r_out : l_out
		if (isnull(out))
			continue
		var/ahead = side["[s]_arm"]
		var/bend = side["[s]_elbow"]
		var/y = -4 * cos(ahead) - 3.5 * cos(ahead + bend)
		var/z = 4 * sin(ahead) + 3.5 * sin(ahead + bend)
		if (behind && y < 3)
			y = min(y, -1.5 - 0.35 * z)
		limb_arm_put(P, side, s, limb_arm_reached(out - 6, y, z, ahead, bend, behind ? 0.35 : -0.35)) // a shoulder is 6 pixels from the middle
	return P

/// Returns how many pixels nearer the middle than a flat arm can reach the hands of a movement come: they meet, or are on one thing.
/proc/limb_hands_inward(act)
	switch (act)
		if ("pray", "kindle", "wash", "wring", "pull rope", "strike rope")
			return 4.4
		if ("churn", "haul")
			return 5
		if ("clap", "strike")
			return 3.6
		if ("milk", "gloves", "sew", "pump handle")
			return 3
		if ("treat", "tinker", "low", "cards", "cup hands", "slice")
			return 2
	return 0

/// Puts both hands of a pose seen from the front or from behind on what the right one holds, and returns the pose. side is the same moment side on, which
/// says how high and how far ahead the right hand is. across and up are where the thing points from the front and side on (r_angle). The hands go to the
/// side it points to, and the left one is hold pixels nearer its end.
/proc/limb_arms_gripped(list/P, list/side, across, up, from_front, hold)
	var/down = from_front ? -0.35 : 0.35
	var/ahead = side["r_arm"]
	var/bend = side["r_elbow"]
	// The fists from the middle of the shoulders, x to the right hand's side; a shoulder is 6 pixels from it.
	var/x = 1.2 + 3.5 * sin(across)
	var/y = -4 * cos(ahead) - 3.5 * cos(ahead + bend)
	var/z = 4 * sin(ahead) + 3.5 * sin(ahead + bend)
	var/dx = sin(across)
	var/dy = sin(up)
	var/dz = cos(up)
	var/size = hold / max(0.01, sqrt(dx * dx + dy * dy + dz * dz))
	dx *= size
	dy *= size
	dz *= size
	// On a thing that points down from the front both hands are before the chest: the upper one would hide the chin. Raised for a blow they stay where they are.
	var/over = from_front && dy < 0 ? y - dy + down * (z - dz) + 3 : 0
	if (over > 0 && over < 4)
		y -= over
	// What an arm can't reach comes nearer to it, with both hands on it.
	for (var/i = 1 to 3)
		for (var/shoulder in list(6, -6))
			var/off = shoulder < 0 ? 1 : 0
			var/ax = x - dx * off - shoulder
			var/ay = y - dy * off
			var/az = z - dz * off
			var/far = sqrt(ax * ax + ay * ay + az * az)
			if (far > 7.3)
				var/back = 1 - 7.3 / far
				x -= ax * back
				y -= ay * back
				z -= az * back
	limb_arm_put(P, side, "r", limb_arm_reached(x - 6, y, z, ahead, bend, down))
	limb_arm_put(P, side, "l", limb_arm_reached(dx - x - 6, y - dy, z - dz, side["l_arm"], side["l_elbow"], down))
	return P

/// Returns limb_arm_reached() for one arm of limb_arms_rounded(). more moves the hand out by so many pixels.
/proc/limb_arm_rounded(ahead, bend, out, turned, long, from_front, kept, more = 0)
	var/down = from_front ? -0.35 : 0.35
	// Where the fist is from the shoulder: x out to its own side, y up and z the way the body faces.
	var/x = long * (4 * sin(out) + 3.5 * sin(out + turned)) + more
	var/z = 4 * sin(ahead) + 3.5 * sin(ahead + bend)
	var/shown = -long * (4 * cos(out) + 3.5 * cos(out + turned))
	var/y = shown - down * z
	if (!kept)
		var/there = -4 * cos(ahead) - 3.5 * cos(ahead + bend)
		y = max(there - 2.5, min(there + 2.5, y))
	return limb_arm_reached(x, y, z, ahead, bend, down)

/// Returns list(out, turned, ahead, bend, how far out the end of the hand is), the numbers limb_arm_seen() takes, for an arm whose fist is at x, y, z from
/// the shoulder: out to its own side, up and ahead. The arm is 4 pixels to the elbow and 3.5 from there to the fist. ahead and bend are the arm of the
/// same moment side on, which the elbow keeps to, and down is what a pixel ahead shows as on the screen.
/proc/limb_arm_reached(x, y, z, ahead, bend, down)
	var/shown = y + down * z
	var/far = sqrt(x * x + y * y + z * z)
	if (far > 7.49)
		// Out of reach: the hand stays where it is seen and is less far ahead, or is nearer all round.
		var/a = 1 + down * down
		var/b = -2 * down * shown
		var/root = b * b - 4 * a * (x * x + shown * shown - 56.1)
		if (root >= 0)
			root = sqrt(root)
			var/one = (root - b) / (2 * a)
			var/other = (-root - b) / (2 * a)
			z = abs(one - z) < abs(other - z) ? one : other
			y = shown - down * z
			far = sqrt(x * x + y * y + z * z)
	var/fit = far > 7.49 ? 7.49 / far : (far < 1.2 ? 1.2 / max(far, 0.01) : 1)
	x *= fit
	y *= fit
	z *= fit
	far = max(0.01, far * fit)
	var/tx = x / far
	var/ty = y / far
	var/tz = z / far
	// The elbow is on a ring round the line from shoulder to fist. It starts on the side of it where the side view has the elbow, and a little out.
	var/along = (3.75 + far * far) / (2 * far)
	var/ring = sqrt(max(0, 16 - along * along))
	var/ex = 0.3
	var/ey = -cos(ahead)
	var/ez = sin(ahead)
	var/dot = ex * tx + ey * ty + ez * tz
	ex -= dot * tx
	ey -= dot * ty
	ez -= dot * tz
	var/size = sqrt(ex * ex + ey * ey + ez * ez)
	if (size < 0.05)
		ex = ty
		ey = -tx
		ez = 0
		size = max(0.01, sqrt(ex * ex + ey * ey))
	ex /= size
	ey /= size
	ez /= size
	var/nx = ty * ez - tz * ey
	var/ny = tz * ex - tx * ez
	var/nz = tx * ey - ty * ex
	var/least = 1000
	// From there it goes round only as far as it must for the elbow to bend the way elbows do.
	for (var/i = 0 to (ring > 0.4 ? 18 : 0))
		var/by = (i % 2 ? -10 : 10) * round((i + 1) / 2)
		if (abs(by) / 25 > least)
			break
		var/rc = ring * cos(by)
		var/rs = ring * sin(by)
		// Which way the upper arm and the forearm point.
		var/ux = (along * tx + rc * ex + rs * nx) / 4
		var/uy = (along * ty + rc * ey + rs * ny) / 4
		var/uz = (along * tz + rc * ez + rs * nz) / 4
		var/fx = (x - ux * 4) / 3.5
		var/fy = (y - uy * 4) / 3.5
		var/fz = (z - uz * 4) / 3.5
		var/up_out = arcsin(max(-1, min(1, ux)))
		var/up_ahead = arctan(-uy, uz)
		// An arm can come up ahead or out to the side and be in the same place: it goes the way it goes side on.
		for (var/way = 0 to 1)
			var/o = way ? 180 - up_out : up_out
			var/a = limb_nearest_turn(up_ahead + 180 * way, ahead)
			var/up_cos = cos(a)
			var/up_sin = sin(a)
			var/hang = fz * up_sin - fy * up_cos
			var/bent = arcsin(max(-1, min(1, (fy * up_sin + fz * up_cos) / 0.91)))
			for (var/other = 0 to 1)
				var/b = other ? 180 - bent : bent
				var/t = limb_nearest_turn(arctan(hang, fx) - arctan(cos(b), -0.42 * sin(b)) - o, 0)
				b = limb_nearest_turn(b, 60)
				var/cost = abs(by) / 25 + max(0, -4 - b) / 3 + max(0, abs(t) - 45) / 20 + max(0, -o - 15) / 10 + max(0, o - 60) / 25 + abs(a - ahead) / 40 + abs(b - bend) / 60 + max(0, b - 150) / 5
				if (cost < least)
					least = cost
					. = list(o, t, a, b, ux * 4 + fx * 6.5)

/// Returns the same turn counted so that it is as near as may be to another.
/proc/limb_nearest_turn(degrees, near)
	return degrees - 360 * round((degrees - near) / 360, 1)

/// Turns point x, y clockwise by degrees about 0, 0 and returns list(x, y).
/proc/limb_turned(x, y, degrees)
	return list(x * cos(degrees) + y * sin(degrees), y * cos(degrees) - x * sin(degrees))

/// Returns a transform that takes the joint at x, y to tx, ty, turned by degrees.
/proc/limb_joint_matrix_xy(x, y, tx, ty, degrees, scale_x = 1, scale_y = 1)
	if (!degrees)
		return matrix(scale_x, 0, tx - scale_x * x, 0, scale_y, ty - scale_y * y)
	var/c = cos(degrees)
	var/s = sin(degrees)
	var/a = c * scale_x
	var/b = s * scale_y
	var/d = -s * scale_x
	var/e = c * scale_y
	return matrix(a, b, tx - a * x - b * y, d, e, ty - d * x - e * y)

/// Returns a transform that takes the joint at x, y to the point target, turned by degrees.
/proc/limb_joint_matrix(x, y, list/target, degrees, scale_x = 1, scale_y = 1)
	return limb_joint_matrix_xy(x, y, target[1], target[2], degrees, scale_x, scale_y)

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
	/// A hem below this row is a long skirt, which hangs from the knees and is pushed by the feet.
	var/long_hem = 27
	var/list/hem_columns = list(15, 16)
	/// The first row from the top under the hands, for a skirt so wide that it covers them, and the columns of the hands.
	var/wide_row = 21
	var/list/hand_columns = list(9, 23)
	/// How many rows further down such a skirt still shows there. A sleeve with a glove on ends with the hand.
	var/wide_below = 4

/// The base's joints, made on first use.
var/global/datum/limb_joints/limb_joints_shared = null

/// Returns the numbers the play page needs to move a body by itself, for a dance shown before it is danced (public/moves.js).
/datum/limb_joints/proc/for_page()
	return list("neck" = neck_y, "shoulder" = shoulder_y, "elbow" = elbow_y, "waist" = waist_y, "hip" = hip_y, "hand" = hand_y, "fist" = fist_y, "knee" = knee_y,
		"foot" = foot_y, "crown" = crown_y, "middle" = middle, "shoulderOut" = shoulder_out, "elbowOut" = elbow_out, "hipOut" = hip_out,
		"shoulderBack" = shoulder_back, "hipBack" = hip_back, "fill" = fill_shift, "size" = icon_size)

/// Returns how far right of the middle hand s ("r" or "l") hangs for the way the body faces.
/datum/limb_joints/proc/hand_x(s, facing)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	if (facing & (EAST | WEST))
		return -shoulder_back * mirror
	return middle + (s == "r" ? -elbow_out : elbow_out) * mirror

/// The kind of rig that draws M: a game's own subtype of /obj/effect/limb_rig when it does more with limbs than the core.
/datum/core_hooks/proc/limb_rig_type(mob/M)
	return /obj/effect/limb_rig

/// A game's own gaits, as gait = list(degrees a leg swings, pixels of ground one round covers, shortest round in tenths
/// of a second), or null. Its rig's gait_pose() draws them. Asked once.
/datum/core_hooks/proc/limb_gaits()
	return null

/// The numbers of those of a game's own gaits that are made of steps, so that no foot slides: gait = limb_step_like("walk", list(...)), or null.
/// Its rig's gait_pose() gets them from step_pose() and adds the arms and the trunk. Asked once.
/datum/core_hooks/proc/limb_steps()
	return null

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

/// Bitmask of cardinal directions (NORTH, SOUTH, EAST, WEST) currently viewed directly by any player on a turned map,
/// LIMB_QUARTERS_NONE when tracked but no cardinal quarter is directly viewed (e.g. all viewers are on diagonal angles),
/// or 0 when the game does not track viewed quarters (keeping every viewed quarter active).
/datum/core_hooks/proc/limb_active_quarters()
	return 0

/// TRUE while an external observer (such as a browser page) is recording limb piece animations through
/// on_track_played(), on_piece_placed() and on_piece_looped().
/datum/core_hooks/proc/limb_tracks_watched()
	return FALSE

/// TRUE while any client is actively rendering from V's render_target (prevents pausing or unhanging V while watched).
/datum/core_hooks/proc/limb_view_watched(atom/movable/V)
	return FALSE
