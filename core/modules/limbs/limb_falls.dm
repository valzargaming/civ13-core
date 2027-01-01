// Falls: how somebody goes down who is struck down or gives out, and how they lie afterwards.
//
// The game says what it knows as plain numbers in a /datum/limb_fall: which way they were struck, how hard, with what and
// where, which way and how fast they were moving, and how the ground slopes. plan() then works out one fall, with some
// chance in it: where the head goes, whether they land on their back, face or side, a few poses on the way, and the pose
// they are left in. Nothing goes on afterwards. The game plays the poses on a rig and turns the body (fall_keys());
// limb_lay.dm draws the last pose as still pictures.
//
// Ways are degrees clockwise from north, as on the screen of a player whose map isn't turned. This is no physics: the
// blow and the momentum are added up as two arrows, and the sum says which way and how far.

/// The least and the most a body on the ground is turned from standing, in degrees: any nearer to upright and it looks as if it stood.
#define LIMB_FALL_LEAST 62
#define LIMB_FALL_MOST 118
/// The most pixels a body ends up from the middle of its tile.
#define LIMB_FALL_FARTHEST 14
/// The degrees a body lies turned for each level the ground drops over a tile, and the most it does.
#define LIMB_FALL_SLOPE 9
#define LIMB_FALL_SLOPE_MOST 24

/// One fall: what is known of it, and once plan() has run how it goes.
/datum/limb_fall
	// ---- What the game knows ----
	/// The way they faced: NORTH, SOUTH, EAST or WEST.
	var/facing = SOUTH
	/// What struck them: "shot", "cut", "blunt", "thrown", "blast", "ram" or "drop", or null for somebody who just gives out.
	var/kind = null
	/// The way the blow went, or null when it had none.
	var/blow = null
	/// How hard it was: 1 floors somebody, 2 knocks them off their feet, 3 throws them.
	var/force = 0
	/// What was hit: "head", "chest", "belly", "r_arm", "l_arm", "r_leg", "l_leg", or null.
	var/part = null
	/// The way they were moving, or null, and how fast: 0.5 walking, 1 running, 2 sprinting.
	var/moving = null
	var/speed = 0
	/// How far down they were already: 0 standing, 1 crouching or on the knees, 2 sitting, 3 lying.
	var/low = 0
	/// The way the ground goes down, or null where it is level, and how many levels it drops over one tile.
	var/downhill = null
	var/grade = 0
	/// The ways something solid is in the way, each as text of 0, 45, 90 and so on.
	var/list/blocked = null

	// ---- How it goes ----
	/// Its name: "thrown back", "pitched forward", "spun", "folded", "leg gone", "dropped", "crumpled", "tumbled", "blown" or "slumped".
	var/name = null
	/// The side of the picture that shows once they are down: SOUTH on the back, NORTH on the face, EAST or WEST on a side.
	var/shown = SOUTH
	/// Degrees the body is turned clockwise from standing at the end. 90 has the head to the right.
	var/angle = 90
	/// Pixels it ends up from where it stood.
	var/x = 0
	var/y = 0
	/// The pose it is left in.
	var/list/rest = null
	/// The poses on the way, as list(time, easing, pose), and how many of them pass before the body shows its other side.
	var/list/moves = null
	var/turn_after = 1
	/// How the whole body goes, as list(share of the turn, share of the way, pixels off the ground, time, easing).
	var/list/keys = null

/// Returns list(x, y) of an arrow of a length that goes a way.
/proc/limb_fall_arrow(way, length)
	return isnull(way) ? list(0, 0) : list(sin(way) * length, cos(way) * length)

/// Returns degrees as -180 to 180.
/proc/limb_fall_fold(degrees)
	degrees = degrees % 360
	return degrees > 180 ? degrees - 360 : (degrees <= -180 ? degrees + 360 : degrees)

/// Returns a number between low and high with one decimal, either way round.
/proc/limb_fall_roll(low, high)
	return low + (high - low) * rand(0, 1000) / 1000

/// Works out how the fall goes. Call it once.
/datum/limb_fall/proc/plan()
	var/list/push = limb_fall_arrow(blow, force)
	var/list/run = limb_fall_arrow(moving, speed)
	var/list/hill = limb_fall_arrow(downhill, min(2, grade) * 0.6)
	var/fx = push[1] + run[1] + hill[1]
	var/fy = push[2] + run[2] + hill[2]
	var/hard = sqrt(fx * fx + fy * fy)
	var/way = hard > 0.2 ? arctan(fy, fx) : (prob(50) ? 0 : 180) + limb_angle_of(facing)
	way = limb_fall_fold(way + limb_fall_roll(-22, 22))
	name = pick_name(way, hard)
	// Legs struck from under somebody go with the blow, and the head goes the other way.
	var/swept = name == "leg gone" && force >= 1.5 && kind != "shot"
	var/head_way = limb_fall_fold(swept ? way + 180 : way)
	var/against = limb_fall_fold(head_way - limb_angle_of(facing))
	lie_down(against)
	turn_to(head_way)
	how_far(way, hard)
	pose_rest(against)
	pose_moves(against, hard)
	return src

/// Returns the degrees of a direction, 0 for north.
/proc/limb_angle_of(direction)
	switch (limb_facing(direction))
		if (EAST)
			return 90
		if (SOUTH)
			return 180
		if (WEST)
			return 270
	return 0

/// Picks the kind of fall for somebody who goes down a way with a force.
/datum/limb_fall/proc/pick_name(way, hard)
	if (low >= 3)
		return "slumped"
	if (kind == "blast" && force >= 1)
		return "blown"
	if (low == 2 && (!kind || force < 1.2))
		// They sat: with something to lean on they stay up, or else they sink over.
		return is_blocked(limb_angle_of(facing) + 180) ? "slumped" : "crumpled"
	if (speed >= 1.5 || (speed >= 1 && grade >= 1.5) || kind == "ram")
		if (prob(kind == "ram" ? 80 : 45))
			return "tumbled"
	if (!kind || force < 0.6)
		return speed >= 1 ? "pitched forward" : "crumpled"
	var/backwards = abs(limb_fall_fold(way - limb_angle_of(facing))) > 110
	if (is_blocked(way) && backwards && prob(75))
		return "slumped"
	switch (part)
		if ("head")
			if (kind != "blunt" && prob(65))
				return "dropped"
		if ("belly")
			if (prob(75))
				return "folded"
		if ("r_arm", "l_arm")
			if (force >= 1 && prob(70))
				return "spun"
		if ("r_leg", "l_leg")
			if (prob(85))
				return "leg gone"
	if (force < 1.2 && prob(35))
		return "crumpled"
	return backwards ? "thrown back" : "pitched forward"

/// Returns TRUE when something solid stands the way they fall.
/datum/limb_fall/proc/is_blocked(way)
	return !!(blocked && blocked["[(round(way, 45) + 360) % 360]"])

/// Decides which side of the body shows, from the way it goes against the way it faced.
/datum/limb_fall/proc/lie_down(against)
	var/turned = abs(against)
	switch (name)
		if ("folded")
			shown = pick(EAST, WEST)
			return
		if ("spun")
			shown = pick(NORTH, NORTH, SOUTH, EAST, WEST)
			return
		if ("tumbled", "blown")
			shown = pick(NORTH, SOUTH, SOUTH, EAST, WEST)
			return
		if ("crumpled", "dropped")
			shown = pick(NORTH, SOUTH, EAST, WEST)
			return
		if ("slumped")
			shown = low >= 3 ? lay_shown : limb_facing(facing)
			return
	if (turned > 125)
		shown = prob(85) ? SOUTH : pick(EAST, WEST)
	else if (turned < 55)
		shown = prob(80) ? NORTH : pick(EAST, WEST)
	else
		shown = pick(EAST, WEST, prob(50) ? NORTH : SOUTH)

/// Decides how the body lies: the head goes where it falls, never so near to straight up or down that it would look as if it stood.
/datum/limb_fall/proc/turn_to(head_way)
	if (name == "slumped" && low < 3)
		// Sitting against what is behind, to one side.
		angle = limb_fall_roll(4, 14) * pick(-1, 1)
		return
	if (low >= 3)
		// They lay there already and only go limp.
		angle = lay_angle + limb_fall_roll(-10, 10)
		return
	var/side = head_way > 0 ? 1 : (head_way < 0 ? -1 : pick(-1, 1))
	if (abs(head_way) < 12 || abs(head_way) > 168)
		side = pick(-1, 1)
	angle = side * clamp(abs(head_way), LIMB_FALL_LEAST, LIMB_FALL_MOST)
	if (name == "crumpled" || name == "folded")
		angle = side * limb_fall_roll(76, 104)
	if (!isnull(downhill) && grade)
		// Along the hillside: where the ground drops to the right the whole body lies turned clockwise, whichever way its head is.
		angle += clamp(sin(downhill) * grade * LIMB_FALL_SLOPE, -LIMB_FALL_SLOPE_MOST, LIMB_FALL_SLOPE_MOST)

/// Decides how far from where they stood they end up.
/datum/limb_fall/proc/how_far(way, hard)
	if (name == "slumped" || is_blocked(way))
		// Whatever is in the way holds them.
		x = name == "slumped" ? 0 : sin(way) * 2
		y = name == "slumped" ? 0 : cos(way) * 2
		return
	var/far = 3 + hard * 4
	switch (name)
		if ("crumpled", "dropped", "folded")
			far = min(far, 4)
		if ("blown", "tumbled")
			far += 4
	x = sin(way) * far
	y = cos(way) * far
	if (!isnull(downhill) && grade >= 0.5)
		var/slid = min(8, grade * (name == "crumpled" ? 2 : 4))
		x += sin(downhill) * slid
		y += cos(downhill) * slid
	var/reach = sqrt(x * x + y * y)
	if (reach > LIMB_FALL_FARTHEST)
		x *= LIMB_FALL_FARTHEST / reach
		y *= LIMB_FALL_FARTHEST / reach
	x = round(x, 0.5)
	y = round(y, 0.5)

/// Returns an angle of an arm moved towards the lower side of a slope. sign is 1 when more raises it clockwise on the picture.
/datum/limb_fall/proc/hang_down(raised, sign)
	if (isnull(downhill) || grade < 0.5)
		return raised
	// Hanging from the shoulders of a turned body, an arm points this way on the screen.
	var/points = angle + 180 + sign * raised
	var/off = limb_fall_fold(downhill - points)
	return raised + sign * clamp(off * 0.35, -28, 28) * min(1, grade / 1.5)

/// Works out the pose they are left in.
/datum/limb_fall/proc/pose_rest(against)
	var/list/P
	if (name == "slumped" && low < 3)
		P = pose_slumped()
	else if (shown & (EAST | WEST))
		P = pose_on_side()
	else
		P = pose_flat()
	P["steady"] = (name == "slumped" && low < 3) ? 0 : 2
	for (var/k in P)
		P[k] = round(P[k], 0.5)
	rest = P

/// Returns the pose of somebody on their back or on their face, arms and legs wherever they fell.
/datum/limb_fall/proc/pose_flat()
	var/list/P = list()
	var/face_down = shown == NORTH
	var/sign = face_down ? -1 : 1
	// What the arms did last: flung over the head, out to the sides, or left beside the body.
	var/list/arms
	switch (name)
		if ("thrown back", "blown", "tumbled")
			arms = list(pick("over", "out", "out", "bent"), pick("over", "out", "out", "bent", "beside"))
		if ("pitched forward")
			arms = list(pick("over", "bent", "bent", "beside"), pick("over", "bent", "beside", "under"))
		if ("dropped", "crumpled")
			arms = list(pick("beside", "beside", "bent", "under"), pick("beside", "out", "bent"))
		else
			arms = list(pick("over", "out", "bent", "beside"), pick("out", "bent", "beside", "under"))
	if (prob(50))
		arms.Swap(1, 2)
	for (var/i = 1 to 2)
		var/s = i == 1 ? "r" : "l"
		var/raised
		var/bent
		switch (arms[i])
			if ("over")
				raised = limb_fall_roll(118, 162)
				bent = limb_fall_roll(-12, 48)
			if ("out")
				raised = limb_fall_roll(58, 104)
				bent = limb_fall_roll(-22, 34)
			if ("bent")
				raised = limb_fall_roll(48, 88)
				bent = limb_fall_roll(56, 104)
			if ("under")
				raised = limb_fall_roll(10, 24)
				bent = limb_fall_roll(-88, -56)
			else
				raised = limb_fall_roll(10, 40)
				bent = limb_fall_roll(-14, 14)
		P["[s]_arm"] = clamp(hang_down(raised, s == "r" ? sign : -sign), 6, 168)
		P["[s]_elbow"] = bent
	// One leg is drawn up more than the other.
	var/drawn = part == "r_leg" ? "r" : (part == "l_leg" ? "l" : pick("r", "l"))
	var/other = drawn == "r" ? "l" : "r"
	var/up = (name == "crumpled" || name == "leg gone" || prob(45))
	P["[drawn]_leg"] = up ? limb_fall_roll(28, 48) : limb_fall_roll(8, 24)
	P["[drawn]_knee"] = up ? limb_fall_roll(-92, -52) : limb_fall_roll(-22, 0)
	P["[other]_leg"] = limb_fall_roll(3, 22)
	P["[other]_knee"] = limb_fall_roll(-24, 2)
	P["lean"] = limb_fall_roll(-7, 7)
	P["head"] = limb_fall_roll(8, 26) * pick(-1, 1)
	P["nod"] = limb_fall_roll(0, 1)
	return P

/// Returns the pose of somebody who lies on their side: more or less curled up.
/datum/limb_fall/proc/pose_on_side()
	var/list/P = list()
	var/curled = name == "folded" ? limb_fall_roll(0.7, 1) : (name == "crumpled" ? limb_fall_roll(0.35, 0.8) : limb_fall_roll(0.05, 0.55))
	var/sign = shown == WEST ? -1 : 1 // forward is clockwise for somebody whose picture faces left
	for (var/s in list("r", "l"))
		var/raised = name == "folded" ? limb_fall_roll(22, 48) : limb_fall_roll(18, 118)
		P["[s]_arm"] = clamp(hang_down(raised, -sign), -30, 150)
		P["[s]_elbow"] = name == "folded" ? limb_fall_roll(62, 104) : limb_fall_roll(6, 70)
		P["[s]_leg"] = 8 + curled * limb_fall_roll(58, 86)
		P["[s]_knee"] = -12 - curled * limb_fall_roll(68, 108)
	if (name == "leg gone" || prob(35))
		// The one below stays out straight.
		var/s = part == "l_leg" ? "r" : "l"
		P["[s]_leg"] = limb_fall_roll(-12, 12)
		P["[s]_knee"] = limb_fall_roll(-30, -6)
	P["lean"] = sign * (curled * 24 + limb_fall_roll(-5, 5))
	P["head"] = sign * limb_fall_roll(-12, 24)
	return P

/// Returns the pose of somebody who sat down against what was behind them.
/datum/limb_fall/proc/pose_slumped()
	var/side = shown & (EAST | WEST)
	var/list/P = limb_floor_pose("legs out", shown, null)
	P = P.Copy()
	var/sign = (shown == WEST) ? -1 : 1
	for (var/s in list("r", "l"))
		P["[s]_arm"] = side ? limb_fall_roll(-22, 34) : limb_fall_roll(8, 34)
		P["[s]_elbow"] = side ? limb_fall_roll(0, 26) : limb_fall_roll(-16, 8)
		P["[s]_ahead"] = 0
		P["[s]_bend"] = 0
		P["[s]_leg"] += limb_fall_roll(-7, 9)
	P["head"] = side ? sign * limb_fall_roll(18, 34) : limb_fall_roll(10, 24) * pick(-1, 1)
	P["nod"] = limb_fall_roll(1, 2)
	return P

/// Works out what the limbs and the whole body do on the way down.
/datum/limb_fall/proc/pose_moves(against, hard)
	var/list/struck = list("steady" = 2)
	var/side = facing & (EAST | WEST)
	var/sign = (limb_facing(facing) == WEST || limb_facing(facing) == NORTH) ? -1 : 1
	var/backwards = abs(against) > 90
	var/fast = clamp(1 - hard * 0.12, 0.7, 1)
	// The blow itself: what was hit goes with it, the rest is left behind.
	switch (name)
		if ("crumpled", "dropped", "slumped", "folded", "leg gone")
			var/fold = name == "folded" ? 34 : (name == "dropped" ? 6 : 14)
			for (var/s in list("r", "l"))
				struck["[s]_arm"] = name == "folded" ? limb_fall_roll(34, 48) : limb_fall_roll(6, 22)
				struck["[s]_elbow"] = name == "folded" ? limb_fall_roll(60, 90) * (side ? 1 : -1) : limb_fall_roll(4, 24)
				struck["[s]_leg"] = side ? limb_fall_roll(34, 52) : limb_fall_roll(12, 22)
				struck["[s]_knee"] = side ? limb_fall_roll(-92, -66) : limb_fall_roll(-40, -20)
			if (name == "leg gone")
				var/good = part == "r_leg" ? "l" : "r"
				struck["[good]_leg"] = -8
				struck["[good]_knee"] = -10
			struck["lean"] = side ? sign * fold : limb_fall_roll(-6, 6)
			struck["head"] = sign * (part == "head" ? (backwards ? -26 : 26) : 12)
			struck["nod"] = name == "folded" ? 2 : 1
			struck["steady"] = 0 // the hips go down as the knees give
		if ("spun")
			var/hit = part == "l_arm" ? "l" : "r"
			var/other = hit == "l" ? "r" : "l"
			struck["[hit]_arm"] = side ? -58 : 82
			struck["[hit]_elbow"] = 30
			struck["[other]_arm"] = side ? 64 : 30
			struck["[other]_elbow"] = side ? 40 : -40
			struck["twist"] = hit == "l" ? -40 : 40
			struck["r_leg"] = 18
			struck["r_knee"] = -30
			struck["l_leg"] = 6
			struck["head"] = sign * 18
		else
			// Thrown one way, the arms and legs trail the other.
			var/trail = backwards ? 1 : -1
			for (var/s in list("r", "l"))
				struck["[s]_arm"] = side ? trail * limb_fall_roll(48, 82) : limb_fall_roll(52, 96)
				struck["[s]_elbow"] = limb_fall_roll(4, 34)
				struck["[s]_leg"] = side ? trail * limb_fall_roll(10, 34) : limb_fall_roll(6, 20)
				struck["[s]_knee"] = limb_fall_roll(-40, -8)
			struck["lean"] = side ? sign * trail * -10 : 0
			struck["head"] = side ? sign * trail * 20 : limb_fall_roll(-16, 16)
	// Landing: arms and legs go on for a moment after the body has stopped, then lie still.
	var/list/land = rest.Copy()
	for (var/s in list("r", "l"))
		land["[s]_arm"] = clamp(rest["[s]_arm"] + limb_fall_roll(10, 26), -40, 172)
		land["[s]_elbow"] = rest["[s]_elbow"] * 0.6
		land["[s]_leg"] = rest["[s]_leg"] * 0.8 + limb_fall_roll(4, 14)
		land["[s]_knee"] = rest["[s]_knee"] * 0.8 - limb_fall_roll(4, 14)
	land["head"] = rest["head"] * -0.4
	var/down = 3
	var/hop = 0
	switch (name)
		if ("crumpled")
			down = 4
		if ("blown")
			hop = clamp(4 + force * 4, 6, 16)
			down = 4
		if ("tumbled")
			hop = 4
			down = 4
		if ("thrown back")
			hop = force >= 2 ? 3 : 0
	var/first = name == "crumpled" ? 3 : (name == "folded" ? 2.5 : 1.5)
	down *= fast
	moves = list(
		list(first, "out", struck),
		list(down, "in", land),
		list(2, "out", limb_pose_between(land, rest, 0.6)),
		list(4, "ease", rest))
	turn_after = 1
	// The body gives a little with the blow, goes over about its feet, touches down, and slides on for a bit.
	var/whole = (name == "tumbled" || (name == "blown" && force >= 2 && prob(45))) ? 1 : 0
	var/give = (name == "crumpled" || name == "dropped" || name == "slumped") ? 0.04 : 0.16
	if (whole)
		// Right over: in steps, because a client goes from one turn to the next the shortest way.
		over = angle < 0 ? -360 : 360
		give *= 90 / (abs(angle) + 360)
		moves[2][1] = 8
	keys = list(
		list(give, 0.1, hop * 0.5, first, SINE_EASING | EASE_OUT))
	if (whole)
		for (var/i = 1 to 8)
			var/share = i / 8
			keys += list(list(give + (1 - give) * share, 0.1 + 0.7 * share, hop * (i <= 3 ? 1 : (8 - i) / 5), 1, LINEAR_EASING))
	else
		keys += list(list(0.55, 0.45, hop, down * 0.55, LINEAR_EASING))
		keys += list(list(1, 0.8, 0, down * 0.45, QUAD_EASING | EASE_IN))
	if (name != "crumpled" && name != "slumped" && hard >= 0.8)
		keys += list(list(1, 0.92, hop ? 2 : 1, 1, SINE_EASING | EASE_OUT))
	keys += list(list(1, 1, 0, 2, SINE_EASING | EASE_IN))

/datum/limb_fall
	/// The side that showed and the degrees the body was turned for somebody who lay already (low 3).
	var/lay_shown = SOUTH
	var/lay_angle = 90
	/// Degrees it turns further than it has to on the way: a whole turn for somebody who goes head over heels.
	var/over = 0

/// Says that they lay already, with which side showing and turned how far.
/datum/limb_fall/proc/lie_as(shown_now, angle_now)
	low = 3
	lay_shown = shown_now
	lay_angle = angle_now

/// Returns how long the limbs move, in tenths of a second.
/datum/limb_fall/proc/moving_time()
	. = 0
	for (var/list/move in moves)
		. += move[1]

/// Returns how long the whole body moves, in tenths of a second.
/datum/limb_fall/proc/time()
	. = 0
	for (var/list/key in keys)
		. += key[4]

/// Returns the transform of the body at rest. base is what the game does to it standing up (its size), sink how many pixels lower a body on the ground is drawn.
/datum/limb_fall/proc/rest_matrix(matrix/base = null, sink = 6)
	return limb_lying_matrix(angle, x, y, base, sink)

/// Returns the transform of a body that lies turned by angle, x and y pixels from where it stood.
/proc/limb_lying_matrix(angle, x, y, matrix/base = null, sink = 6)
	var/matrix/M = base ? matrix(base) : matrix()
	M.Turn(angle)
	// Sitting against something it stays up; lying it comes down to where the feet were.
	M.Translate(x, y - sink * abs(sin(angle)))
	return M

/// Returns the way down as a list of list(transform, time, easing) that ends in rest_matrix(). It turns about the feet first and about the middle at the end, as somebody who topples does.
/datum/limb_fall/proc/fall_keys(matrix/base = null, sink = 6, feet = 16)
	. = list()
	for (var/list/key in keys)
		var/share = key[1]
		var/turned = (angle + over) * share
		if (share >= 1)
			turned = angle
		var/matrix/M = base ? matrix(base) : matrix()
		var/arm = feet * (1 - share) // how far below the middle it turns about
		M.Translate(0, arm)
		M.Turn(turned)
		M.Translate(0, -arm)
		M.Translate(x * key[2], y * key[2] - sink * abs(sin(angle)) * share + key[3])
		. += list(list(M, key[4], key[5]))

/// Returns the fall as short text for a save: what the body needs to be drawn as it lies.
/datum/limb_fall/proc/written()
	var/list/numbers = list()
	for (var/k in rest)
		if (rest[k])
			numbers += "[k]=[rest[k]]"
	return "1;[shown];[round(angle, 0.5)];[x];[y];[jointext(numbers, ",")]"

/// Returns list(shown, angle, x, y, pose) from what written() made, or null when it can't be read.
/proc/limb_fall_read(text)
	if (!istext(text) || length(text) > 600)
		return null
	var/list/parts = splittext(text, ";")
	if (parts.len != 6 || parts[1] != "1")
		return null
	var/shown = text2num(parts[2])
	var/angle = text2num(parts[3])
	var/x = text2num(parts[4])
	var/y = text2num(parts[5])
	if (!(shown in list(NORTH, SOUTH, EAST, WEST)) || !isnum(angle) || !isnum(x) || !isnum(y))
		return null
	var/list/pose = list()
	var/list/known = limb_pose_numbers()
	for (var/one in splittext(parts[6], ","))
		var/list/pair = splittext(one, "=")
		var/number = pair.len == 2 ? text2num(pair[2]) : null
		if (!isnum(number) || !(pair[1] in known))
			continue
		pose[pair[1]] = clamp(number, -360, 360)
	return list(shown, clamp(angle, -180, 180), clamp(x, -LIMB_FALL_FARTHEST, LIMB_FALL_FARTHEST), clamp(y, -LIMB_FALL_FARTHEST, LIMB_FALL_FARTHEST), pose)

#undef LIMB_FALL_LEAST
#undef LIMB_FALL_MOST
#undef LIMB_FALL_FARTHEST
#undef LIMB_FALL_SLOPE
#undef LIMB_FALL_SLOPE_MOST
