// Ways of moving for limbs (limb_rig.dm): walking, jogging, sprinting, sneaking and crawling.
//
// The game tells the rig of every move it draws, with its pixels and time, through limbs_moved(). That sets how
// fast the legs go: one round of both legs covers a fixed stretch of ground, so feet do not skate. A gait is one
// looping animation, sent again only when the pace, the way faced or the gait changes.
//
// Walking, jogging and sprinting are steps (limb_step_pose()): a foot that has landed stays where it is on the ground
// while the body goes over it, and the hip swings the other leg forward meanwhile. The faster somebody goes, the
// shorter a foot is down. A foot lands and leaves on a key of the round, because the pieces go evenly between two keys.

/// Tenths of a second after the last move before the legs stop.
#define LIMB_GAIT_STOP 1.5
/// Most gait tracks kept before forgetting the older half.
#define LIMB_GAIT_TRACKS_MOST 1000
/// Share by which somebody may go faster or slower before the steps are worked out again.
#define LIMB_STEP_WAVER 0.1
/// Pixels from the ankle back to the heel and forward to the toes of a shoe side on.
#define LIMB_HEEL 2
#define LIMB_TOES 4

/// Gait = list(degrees a leg swings, pixels of ground one round covers, shortest round in tenths of a second).
var/global/list/limb_gait_sizes = null
/// Gait and all that shapes the poses = its keys, each a list of joint = transform.
var/global/list/limb_gait_tracks = null

/obj/effect/limb_rig
	/// The gait going on, its round in tenths of a second, when it began and when it ends unless another step comes.
	var/tmp/gait = null
	var/tmp/gait_round = 0
	var/tmp/gait_start = 0
	var/tmp/gait_until = 0
	/// Keys of the round a foot is on the ground, for a gait made of steps, and the speed they were worked out for.
	var/tmp/gait_down = 0
	var/tmp/gait_speed = 0

/// Returns a gait's sizes, or null for a gait there is none of. A game adds its own with core_hooks().limb_gaits().
/proc/limb_gait_size(gait)
	if (!limb_gait_sizes)
		limb_gait_sizes = list(
			"walk" = list(25, 22, 5),
			"jog" = list(36, 36, 4),
			"sprint" = list(48, 50, 3.2),
			"sneak" = list(20, 18, 8),
			"crawl" = list(30, 26, 6),
			"scramble" = list(26, 16, 8))
		var/list/more = core_hooks().limb_gaits()
		for (var/name in more)
			limb_gait_sizes[name] = more[name]
	return limb_gait_sizes[gait]

/// Swings the limbs for a move of dx, dy pixels drawn over time (tenths of a second), in one of the gaits above.
/// Returns TRUE when they swing: not while the rig is in the middle of something else, or without limbs.
/mob/proc/limbs_moved(gait, dx, dy, time)
	if ((!dx && !dy) || time <= 0 || !limb_gait_size(gait))
		return FALSE
	if (limb_rig && !limb_rig.can_step())
		return FALSE
	var/obj/effect/limb_rig/R = limbs()
	if (!R)
		return FALSE
	R.stepped(gait, sqrt(dx * dx + dy * dy) / time, time)
	return TRUE

/// TRUE when the legs may walk now, whatever else goes on.
/obj/effect/limb_rig/proc/can_step()
	return mode == LIMBS_IDLE || mode == LIMBS_GAIT

/// Goes on with a gait at a speed in pixels per tenth of a second, or starts it.
/obj/effect/limb_rig/proc/stepped(new_gait, speed, time)
	var/list/size = limb_gait_size(new_gait)
	var/length = min(16, max(size[3], round(size[2] / speed, 0.5)))
	var/list/step = joints && limb_step_size(new_gait)
	var/down = 0
	if (step)
		down = limb_step_keys(step, speed, joints.hip_y - joints.foot_y)
		length = limb_step_round(step, speed, joints.hip_y - joints.foot_y, down)
	var/way = limb_facing(owner.dir)
	gait_until = world.time + time + LIMB_GAIT_STOP
	// A pace that wavers a little does not start the animation again.
	if (mode == LIMBS_GAIT && gait == new_gait && facing == way && (step ? gait_down && abs(speed - gait_speed) <= gait_speed * LIMB_STEP_WAVER : abs(length - gait_round) <= gait_round * 0.2))
		return
	var/phase = 0
	if (mode == LIMBS_GAIT)
		phase = gait_phase()
	else
		walk_on(start(LIMBS_GAIT))
	if (facing != way)
		face_all(way, FALSE)
		turned_away()
	gait_round = length
	gait_speed = speed
	gait_start = world.time - phase * length / LIMB_KEYS
	for (var/obj/effect/limb_rig/R in rigs())
		R.gait = new_gait
		R.gait_down = down
		R.gait_loop(phase, length, arms_busy())

/// Runs the limbs round this gait from the key phase, or only the legs while the arms are busy. length is the time one round takes.
/obj/effect/limb_rig/proc/gait_loop(phase, length, busy)
	loop_all(gait_track(gait), phase, length / LIMB_KEYS, busy ? "lower" : null)
	if (shadow_shown)
		animate(shadow)
		shadow.alpha = 0
		sync_shadow(FALSE)
	if (pixel_w || pixel_z)
		animate(src, pixel_w = 0, pixel_z = 0, time = 1)
	var/list/arms = pose
	pose = gait_pose(gait, phase * 360 / LIMB_KEYS)
	if (busy)
		pose = half_pose(arms, "upper")
	pose_key = null
	pose_key_for = null

/// Returns the key of its round the gait is at.
/obj/effect/limb_rig/proc/gait_phase()
	if (gait_round <= 0)
		return 0
	return ((round(((world.time - gait_start) / gait_round) * LIMB_KEYS) % LIMB_KEYS) + LIMB_KEYS) % LIMB_KEYS

/// Runs every piece round LIMB_KEYS keys, each from pose_matrices(), for as long as it lasts from the key phase, or only the "upper" or "lower" half of the body. time is that between two keys.
/obj/effect/limb_rig/proc/loop_all(list/tracks, phase, time, only = null)
	// Before the loop's animates (limb_cuts.dm); half a body only when the other half stands still.
	if (!only || (!loop_running && world.time >= moving_until))
		show_due_cuts()
	loop_running = TRUE
	struck_exact = FALSE
	struck_pose = null
	move_now = null
	if (has_active_betweens())
		tell("loop", list(tracks, phase, time, only))
	if (!hung)
		return
	var/watching = !by && core_hooks().limb_tracks_watched()
	if (watching && direct_vis)
		to_direct(FALSE)
	var/only_upper = only == "upper"
	var/merged_head = cut_up && outfit?.headgear
	for (var/part in active_pieces)
		var/obj/effect/limb_piece/P = active_pieces[part]
		if (only && limb_upper(P.joint) != only_upper)
			continue
		if (!tracks[1][P.joint])
			continue
		if (limb_loop(P, tracks, P.joint, phase, time))
			struck[part] = null
			if (watching)
				on_piece_looped(part, tracks, P.joint, phase, time)
				if (part == "torso" && cut_up)
					on_piece_looped("fill", tracks, P.joint, phase, time)
				else if (part == "head" && merged_head)
					on_piece_looped("gear", tracks, P.joint, phase, time)
		else
			var/matrix/M = tracks[phase + 1][P.joint]
			struck[part] = M
			if (watching)
				on_piece_placed(part, M)
				if (part == "torso" && cut_up)
					on_piece_placed("fill", M)
				else if (part == "head" && merged_head)
					on_piece_placed("gear", M)
	if (!only_upper)
		if (limb_loop(body, tracks, "body", phase, time))
			struck["body"] = null
			if (watching)
				on_piece_looped("body", tracks, "body", phase, time)
		else
			var/matrix/BM = tracks[phase + 1]["body"]
			struck["body"] = BM
			if (watching)
				on_piece_placed("body", BM)

/// Runs one piece round its keys for as long as it lasts, from the key phase.
/obj/effect/limb_rig/proc/loop_piece(atom/movable/P, part, list/tracks, joint, phase, time)
	if (limb_loop(P, tracks, joint, phase, time))
		struck[part] = null // never where it was last sent
		if (!by && core_hooks().limb_tracks_watched())
			on_piece_looped(part, tracks, joint, phase, time)
	else
		var/matrix/M = tracks[phase + 1][joint]
		struck[part] = M
		if (!by && core_hooks().limb_tracks_watched())
			on_piece_placed(part, M)

/// Runs a piece round the transforms of its joint for as long as it lasts, from the key phase. Returns FALSE when the joint is constant across every key and only needed a snap.
/proc/limb_loop(atom/movable/P, list/tracks, joint, phase, time)
	var/tlen = tracks.len
	var/list/at = tracks[phase + 1]
	var/matrix/M0 = at[joint]
	var/same = TRUE
	for (var/i = 1 to tlen)
		var/list/frame = tracks[i]
		if (!limb_same_matrix(M0, frame[joint]))
			same = FALSE
			break
	animate(P)
	P.transform = M0
	if (same)
		return FALSE
	var/obj/effect/limb_piece/piece = P
	var/turning = istype(piece) ? piece.turning : 0
	for (var/i = 1 to tlen)
		at = tracks[(phase + i) % tlen + 1]
		if (i == 1)
			animate(P, transform = at[joint], time = time, loop = -1, flags = turning)
		else
			animate(transform = at[joint], time = time, flags = turning)
	return TRUE

/// Waits for the last step, then ends the walk.
/obj/effect/limb_rig/proc/walk_on(me)
	set waitfor = FALSE
	while (run == me)
		if (world.time >= gait_until)
			gait_over()
			return
		if (!can_show())
			qdel(src)
			return
		sleep(max(world.tick_lag, gait_until - world.time))

/// Returns the keys of a gait for the way this rig faces, worked out once for everybody who looks the same.
/obj/effect/limb_rig/proc/gait_track(which)
	var/key = pose_holder_key(null)
	if (key)
		key = "[which] [gait_down] [key]"
		. = limb_gait_tracks?[key]
		if (.)
			return
	. = list()
	for (var/i = 0 to LIMB_KEYS - 1)
		. += list(work_out_pose(gait_pose(which, i * 360 / LIMB_KEYS)))
	limb_keep_track(key, .)

/// Keeps the keys of a loop for everybody who looks the same. Nothing is kept without a key.
/proc/limb_keep_track(key, list/track)
	if (!key)
		return
	LAZYINITLIST(limb_gait_tracks)
	if (limb_gait_tracks.len > LIMB_GAIT_TRACKS_MOST)
		limb_gait_tracks.Cut(1, LIMB_GAIT_TRACKS_MOST / 2)
	limb_gait_tracks[key] = track

// ---- Steps ----

/// Returns the numbers of a gait made of steps, or null for any other. Pixels are for a leg of 11, and shorter legs take shorter steps:
///   ground       pixels the body goes over a foot while it is down
///   round        the round it is easiest in, in tenths of a second: how long a foot is down is chosen to come near it
///   least, most  keys of the round a foot is down
///   ahead        share of that ground a foot lands ahead of the hips
///   landing, loaded, leaving   degrees the knee is bent as the foot lands, more under the weight, and as it leaves
///   fold, lift, tuck   degrees the knee folds and the thigh rises on the way forward, and how much shorter the leg is then so that the toes clear the ground
///   arm, arm_middle, elbow, elbow_more   degrees an arm swings each way and about where, how far the elbow is bent and how much more in front
///   out          from the front, degrees the arms are held away from the body
///   lean, twist  degrees the trunk leans forward, and the shoulders turn against the hips
///   reach, rise, sway   from the front, pixels a foot goes up and down the screen, how high it is picked up, and how far the hips go over the foot on the ground
/// Those of a manner of its own (limb_ways.dm) can have more:
///   crouch       pixels the hips are lower; the knees bend as far as that takes
///   bad          the same numbers for a bad leg, the right one or with " l" the left: it is down two keys less, and lands a key late
/proc/limb_step_size(gait)
	var/static/list/sizes = null
	if (!sizes)
		sizes = list(
			"walk" = list("ground" = 15, "round" = 4, "least" = 3, "most" = 5, "ahead" = 0.47, "landing" = 5, "loaded" = 12, "leaving" = 26, "fold" = 46, "lift" = 5, "tuck" = 0.09,
				"arm" = 24, "arm_middle" = -3, "elbow" = 20, "elbow_more" = 9, "out" = 3, "lean" = 2, "twist" = 7, "reach" = 1.7, "rise" = 2, "sway" = 0.5),
			"jog" = list("ground" = 16, "round" = 3.8, "least" = 2, "most" = 3, "ahead" = 0.45, "landing" = 10, "loaded" = 16, "leaving" = 26, "fold" = 84, "lift" = 16, "tuck" = 0.05,
				"arm" = 32, "arm_middle" = -6, "elbow" = 74, "elbow_more" = 16, "out" = 9, "lean" = 6, "twist" = 10, "reach" = 2, "rise" = 3.8, "sway" = 0.4),
			"sprint" = list("ground" = 17.5, "round" = 3, "least" = 2, "most" = 2, "ahead" = 0.43, "landing" = 10, "loaded" = 14, "leaving" = 30, "fold" = 98, "lift" = 34, "tuck" = 0,
				"arm" = 44, "arm_middle" = -4, "elbow" = 84, "elbow_more" = 18, "out" = 12, "lean" = 11, "twist" = 13, "reach" = 2.2, "rise" = 5, "sway" = 0.4))
		var/list/more = limb_way_steps()
		for (var/name in more)
			sizes[name] = more[name]
		// What a game adds can go by those (limb_step_like()).
		more = core_hooks().limb_steps()
		for (var/name in more)
			sizes[name] = more[name]
	return sizes[gait]

/// Returns the numbers of a gait made of steps: those of another one, but for the ones named.
/proc/limb_step_like(gait, list/other)
	var/list/size = limb_step_size(gait)
	. = size.Copy()
	for (var/k in other)
		.[k] = other[k]

/// Returns how many keys of the round a foot is down for somebody with legs of leg pixels at a speed in pixels per tenth of a second: whatever brings the round nearest the easiest one.
/proc/limb_step_keys(list/step, speed, leg)
	var/best = null
	var/easy = step["round"] * sqrt(leg / 11) // shorter legs step quicker
	for (var/keys = step["least"] to step["most"])
		var/length = step["ground"] * leg / 11 * LIMB_KEYS / keys / speed
		var/off = max(length / easy, easy / length)
		if (isnull(best) || off < best)
			best = off
			. = keys

/// Returns the round of those steps, in tenths of a second: the body goes just as far as the foot on the ground stays behind.
/proc/limb_step_round(list/step, speed, leg, keys)
	return clamp(step["ground"] * leg / 11 * LIMB_KEYS / keys / speed, 2, 16)

/// Returns list(degrees of the thigh, degrees of the knee, how much longer) for a leg on the ground, part (0 to 1) of the way from landing to leaving.
/// The place of the shoe is given and the joints follow from it. There is no ankle, so the shoe rocks from the heel onto the toes. ground is what the body goes over it, for a leg of 11.
/proc/limb_step_stand(list/step, part, thigh, shin, ground)
	var/leg = thigh + shin
	var/shoe = sqrt(leg / 11)
	var/bend = step["landing"] + step["loaded"] * sin(180 * part) + (step["leaving"] - step["landing"]) * max(0, 2 * part - 1) ** 2
	var/bent_x = shin * sin(bend)
	var/bent_y = thigh + shin * cos(bend)
	var/bent = arctan(bent_y, bent_x)
	var/spot = ground * leg / 11 * (step["ahead"] - part)
	var/crouch = step["crouch"] * leg / 11
	var/x
	var/y
	var/hip
	var/tilt = 0
	for (var/i = 1 to 6)
		var/sole = tilt > 0 ? LIMB_HEEL * shoe : -LIMB_TOES * shoe
		x = spot - sole * (1 - cos(tilt))
		y = leg - crouch - sole * sin(tilt)
		if (crouch)
			bend = arccos(clamp((x * x + y * y - thigh * thigh - shin * shin) / (2 * thigh * shin), -1, 1))
			bent_x = shin * sin(bend)
			bent_y = thigh + shin * cos(bend)
			bent = arctan(bent_y, bent_x)
		hip = arctan(y, x) + bent
		tilt = hip - bend
	return list(hip, -bend, sqrt(x * x + y * y) / sqrt(bent_x * bent_x + bent_y * bent_y))

/// Returns the same for a leg at a key of the round, counted from when its foot lands. down is the keys it stays on the ground.
/proc/limb_step_leg(list/step, key, down, thigh, shin, ground = step["ground"])
	key = key %% LIMB_KEYS
	if (key <= down)
		return limb_step_stand(step, key / down, thigh, shin, ground)
	// Brought forward from the hip: the thigh leads, the knee folds under it and opens again before the foot comes down.
	var/list/off = limb_step_stand(step, 1, thigh, shin, ground)
	var/list/on = limb_step_stand(step, 0, thigh, shin, ground)
	var/part = (key - down) / (LIMB_KEYS - down)
	var/eased = part * part * (3 - 2 * part)
	var/folded = part < 0.4 ? part / 0.4 : (1 - part) / 0.6
	return list(
		off[1] + (on[1] - off[1]) * eased + step["lift"] * sin(180 * part ** 1.5),
		off[2] + (on[2] - off[2]) * eased - step["fold"] * sin(90 * folded) ** 1.3,
		1 + (off[3] - 1) * max(0, 1 - 2 * part) + (on[3] - 1) * max(0, 2 * part - 1) - step["tuck"] * sin(180 * part))

/// Returns the pose of a gait made of steps at an angle of its round, for a body with these joints. The right foot lands at 90 and the left at 270; down is the keys a foot stays on the ground.
/proc/limb_step_pose(gait, angle, facing, down, datum/limb_joints/J)
	var/list/step = limb_step_size(gait)
	var/bad = step["bad"] ? (copytext(gait, -2) == " l" ? "l" : "r") : null
	var/thigh = J.hip_y - J.knee_y
	var/shin = J.knee_y - J.foot_y
	var/leg = thigh + shin
	var/side = facing & (EAST | WEST)
	var/ahead = facing == EAST ? 1 : -1
	var/near = facing == SOUTH ? 1 : -1
	var/crouch = step["crouch"] * leg / 11
	var/list/P = list("steady" = 2)
	if (crouch)
		P["hop"] = -crouch
	for (var/s in list("r", "l"))
		var/turned = angle + (s == "r" ? 270 : 90) // from when this foot lands
		var/key = (turned %% 360) * LIMB_KEYS / 360
		var/list/legs = step
		var/keys = down
		if (s == bad)
			// It is stood on for a shorter time, in the middle of what the good leg leaves it.
			legs = step["bad"]
			keys = down - 2
			key = (key - 1) %% LIMB_KEYS
		var/share = keys / down
		// The arm goes against the leg of its side, the forearm a little after it.
		var/swing = -cos(turned)
		var/late = -cos(turned - 25)
		var/arm = step["arm_middle"] + step["arm"] * swing
		var/elbow = step["elbow"] + step["elbow_more"] * late
		if (side)
			var/list/at = limb_step_leg(legs, key, keys, thigh, shin, step["ground"] * share)
			P["[s]_leg"] = at[1]
			P["[s]_knee"] = at[2]
			P["[s]_short"] = (1 - at[3]) * leg
			P["[s]_arm"] = arm
			P["[s]_elbow"] = elbow
			continue
		// Towards or away from the viewer a step goes down and up the screen: evenly while the foot is down.
		var/away = step["reach"] * share * leg / 11
		if (key <= keys)
			P["[s]_short"] = -near * away * (1 - 2 * key / keys)
		else
			var/part = (key - keys) / (LIMB_KEYS - keys)
			var/up = legs["rise"] * leg / 11 * sin(180 * part ** 0.85)
			// The heel goes up behind, then the knee comes up in front.
			var/knee = near > 0 ? up * part : 0
			P["[s]_lift"] = knee
			P["[s]_short"] = up - knee + near * away * cos(180 * part)
		if (crouch)
			// Low on bent legs the knees are ahead and a little out.
			P["[s]_lift"] += crouch
			P["[s]_leg"] = 9
			P["[s]_knee"] = -18
		// The same arms, seen from the front.
		P["[s]_arm"] = step["out"]
		P["[s]_ahead"] = arm
		// From behind a hand that is brought up in front would show over the shoulder: it stays level with the elbow.
		P["[s]_bend"] = near > 0 ? elbow : clamp(72 - arm, 0, elbow)
	if (side)
		P["lean"] = step["lean"] * ahead
		P["head"] = step["lean"] * -0.7 * ahead
		P["twist"] = -step["twist"] * cos(angle + 270 - 12)
		P["swish"] = 2 * cos(angle + 270)
	else
		// The hips go over the foot on the ground, and the shoulders the other way.
		var/over = near * cos(angle + 270 - down * 180 / LIMB_KEYS)
		P["hip"] = -step["sway"] * over
		P["lean"] = 1.5 * over
		P["head"] = -1.5 * over
		P["swish"] = 6 * cos(angle + 270 - 40)
	return P

/// Returns the pose of a gait made of steps for this body as it walks now, or null for any other gait. A manner of walking goes on from there (limb_way_pose()).
/obj/effect/limb_rig/proc/step_pose(which, angle)
	if (!gait_down || !joints || !limb_step_size(which))
		return null
	return limb_step_pose(which, angle, facing, gait_down, joints)

// ---- Poses ----

/// Returns the pose of a gait that is not made of steps at an angle of its round, or the simple swing of one that is, for a game to build on. The right leg is forward at 90 and lifted at 0.
/proc/limb_gait_pose(which, angle, facing)
	var/s = sin(angle)
	var/c = cos(angle)
	var/r_up = max(0, c)
	var/l_up = max(0, -c)
	var/list/size = limb_gait_size(which)
	var/swing = size[1]
	if (which == "crawl" || which == "scramble")
		// Along the ground: an arm reaches past the head while the other knee draws up.
		var/list/P = limb_pose(ra = 112 + 46 * s, re = 44 - 44 * s, la = 112 - 46 * s, le = 44 + 44 * s,
			rl = 30 - 24 * s, rk = -44 + 34 * s, ll = 30 + 24 * s, lk = -44 - 34 * s, lean = 4 * s, head = -4 * s)
		if (which == "scramble")
			// On the back: pushed along by the heels and elbows, which are out to the sides from above and behind the back from the side.
			var/behind = (facing & (EAST | WEST)) ? -0.7 : 1
			P["r_arm"] = behind * (48 + 20 * s)
			P["l_arm"] = behind * (48 - 20 * s)
			P["r_elbow"] = behind < 0 ? 48 : -50
			P["l_elbow"] = P["r_elbow"]
		P["steady"] = 2
		return P
	if (facing & (EAST | WEST))
		var/ahead = facing == EAST ? 1 : -1
		switch (which)
			if ("sneak")
				return limb_pose(ra = 34 - 16 * s, re = 50, la = 34 + 16 * s, le = 50,
					rl = 34 + swing * s, rk = -58 - 22 * r_up, ll = 34 - swing * s, lk = -58 - 22 * l_up, lean = 16 * ahead, head = -10 * ahead)
			if ("walk")
				return limb_pose(ra = -20 * s, re = 10, la = 20 * s, le = 10,
					rl = swing * s, rk = -4 - 30 * r_up, ll = -swing * s, lk = -4 - 30 * l_up) + list("steady" = 1, "swish" = 2 * s)
		var/fast = which == "sprint"
		return limb_pose(ra = (fast ? -52 : -34) * s, re = fast ? 84 : 66, la = (fast ? 52 : 34) * s, le = fast ? 84 : 66,
			rl = (fast ? 14 : 6) + swing * s, rk = -10 - (fast ? 96 : 66) * r_up, ll = (fast ? 14 : 6) - swing * s, lk = -10 - (fast ? 96 : 66) * l_up,
			lean = (fast ? 14 : 6) * ahead, head = (fast ? -7 : -3) * ahead) + list("steady" = 1, "swish" = 3 * s)
	// Towards or away from the viewer a swing shows as a longer or shorter limb.
	var/near = facing == SOUTH ? 1 : -1
	var/lift = which == "sprint" ? 5 : (which == "jog" ? 4 : (which == "walk" ? 2.2 : 2))
	var/reach = which == "sprint" ? 1.4 : (which == "jog" ? 1.2 : 0.9)
	var/list/P = limb_pose(ra = 4, la = 4)
	switch (which)
		if ("jog")
			P = limb_pose(ra = 20, re = -34, la = 20, le = -34, hip = 0.4 * s)
		if ("sprint")
			P = limb_pose(ra = 26, re = -50, la = 26, le = -50, hip = 0.6 * s, nod = 1)
		if ("sneak")
			P = limb_pose(ra = 26, re = -30, la = 26, le = -30, rl = 20, rk = -38, ll = 20, lk = -38, nod = 1.5)
	P["r_short"] = max(-1, lift * r_up - reach * near * s)
	P["l_short"] = max(-1, lift * l_up + reach * near * s)
	var/arms = which == "walk" ? 1 : 1.8
	P["r_ashort"] = arms * (1 + near * s) * 0.8
	P["l_ashort"] = arms * (1 - near * s) * 0.8
	P["swish"] = (which == "walk" || which == "sneak" ? 6 : 9) * sin(angle - 40) // the hem swings after the step
	if (which != "sneak")
		P["steady"] = 1
	return P

#undef LIMB_GAIT_STOP
#undef LIMB_GAIT_TRACKS_MOST
#undef LIMB_STEP_WAVER
#undef LIMB_HEEL
#undef LIMB_TOES
