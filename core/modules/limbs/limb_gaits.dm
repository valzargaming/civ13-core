// Ways of moving for limbs (limb_rig.dm): walking, jogging, sprinting, sneaking and crawling.
//
// The game tells the rig of every move it draws, with its pixels and time, through limbs_moved(). That sets how
// fast the legs go: one round of both legs covers a fixed stretch of ground, so feet do not skate. A gait is one
// looping animation, sent again only when the pace, the way faced or the gait changes.

/// Tenths of a second after the last move before the legs stop.
#define LIMB_GAIT_STOP 1.5

/// Gait = list(degrees a leg swings, pixels of ground one round covers, shortest round in tenths of a second).
var/global/list/limb_gait_sizes = null
/// Body, gait and facing = its keys, each a list of joint = transform.
var/global/list/limb_gait_tracks = null

/obj/effect/limb_rig
	/// The gait going on, its round in tenths of a second, when it began and when it ends unless another step comes.
	var/tmp/gait = null
	var/tmp/gait_round = 0
	var/tmp/gait_start = 0
	var/tmp/gait_until = 0

/// Returns a gait's sizes, or null for a gait there is none of. A game adds its own to limb_gait_sizes after a first call.
/proc/limb_gait_size(gait)
	if (!limb_gait_sizes)
		limb_gait_sizes = list(
			"walk" = list(25, 22, 5),
			"jog" = list(36, 36, 4),
			"sprint" = list(48, 50, 3.2),
			"sneak" = list(20, 18, 8),
			"crawl" = list(30, 18, 7),
			"scramble" = list(26, 16, 8))
	return limb_gait_sizes[gait]

/// Swings the limbs for a move of dx, dy pixels drawn over time (tenths of a second), in one of the gaits above.
/// Returns TRUE when they swing: not while the rig is in the middle of something else, or without limbs.
/mob/proc/limbs_moved(gait, dx, dy, time)
	if ((!dx && !dy) || time <= 0 || !limb_gait_size(gait))
		return FALSE
	if (limb_rig && limb_rig.mode != LIMBS_IDLE && limb_rig.mode != LIMBS_GAIT)
		return FALSE
	var/obj/effect/limb_rig/R = limbs()
	if (!R)
		return FALSE
	R.stepped(gait, sqrt(dx * dx + dy * dy) / time, time)
	return TRUE

/// Goes on with a gait at a speed in pixels per tenth of a second, or starts it.
/obj/effect/limb_rig/proc/stepped(new_gait, speed, time)
	var/list/size = limb_gait_size(new_gait)
	var/length = min(16, max(size[3], round(size[2] / speed, 0.5)))
	var/way = limb_facing(owner.dir)
	gait_until = world.time + time + LIMB_GAIT_STOP
	// A pace that wavers a little does not start the animation again.
	if (mode == LIMBS_GAIT && gait == new_gait && facing == way && abs(length - gait_round) <= gait_round * 0.2)
		return
	var/phase = 0
	if (mode == LIMBS_GAIT)
		phase = round(((world.time - gait_start) / gait_round) * LIMB_KEYS) % LIMB_KEYS
	else
		walk_on(start(LIMBS_GAIT))
	if (facing != way)
		face(way)
	gait = new_gait
	gait_round = length
	gait_start = world.time - phase * length / LIMB_KEYS
	loop(gait_track(new_gait), length, phase)
	animate(shadow, alpha = 0, time = 1)
	animate(src, pixel_w = 0, pixel_z = 0, time = 1)
	pose = limb_gait_pose(new_gait, 0, facing)

/// Runs every piece round LIMB_KEYS keys, each from matrices(), in length tenths of a second for as long as it lasts, from the key phase.
/obj/effect/limb_rig/proc/loop(list/tracks, length, phase = 0)
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		limb_loop(P, tracks, P.joint, phase, length / LIMB_KEYS)
	limb_loop(body, tracks, "body", phase, length / LIMB_KEYS)

/// Runs one piece round its keys, time tenths of a second each.
/proc/limb_loop(atom/movable/P, list/tracks, joint, phase, time)
	var/list/at = tracks[phase + 1]
	animate(P)
	P.transform = at[joint]
	for (var/i = 1 to tracks.len)
		at = tracks[(phase + i) % tracks.len + 1]
		if (i == 1)
			animate(P, transform = at[joint], time = time, loop = -1)
		else
			animate(transform = at[joint], time = time)

/// Waits for the last step, then brings the limbs to rest.
/obj/effect/limb_rig/proc/walk_on(me)
	set waitfor = FALSE
	while (run == me)
		if (world.time >= gait_until)
			rest(2)
			return
		sleep(max(world.tick_lag, gait_until - world.time))

/// Returns the keys of a gait for the way this rig faces, worked out once for each.
/obj/effect/limb_rig/proc/gait_track(which)
	// A held thing hangs from its own handle, so whoever holds something else has other keys.
	var/key = "[joints.type]-[which]-[facing]"
	for (var/s in holds)
		var/list/hold = holds[s]
		if (hold)
			key += "-[s][hold[1]],[hold[2]],[s in strapped]"
	LAZYINITLIST(limb_gait_tracks)
	if (!limb_gait_tracks[key])
		var/list/tracks = list()
		for (var/i = 0 to LIMB_KEYS - 1)
			tracks += list(matrices(limb_gait_pose(which, i * 360 / LIMB_KEYS, facing)))
		limb_gait_tracks[key] = tracks
	return limb_gait_tracks[key]

/// Returns the pose of a gait at an angle of its round. The right leg is forward at 90 and lifted at 0.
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
			// On the back: pushed along by the heels and elbows.
			P["r_arm"] = 48 + 20 * s
			P["l_arm"] = 48 - 20 * s
			P["r_elbow"] = -50
			P["l_elbow"] = -50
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
	P["swish"] = 2 * s
	if (which != "sneak")
		P["steady"] = 1
	return P

#undef LIMB_GAIT_STOP
