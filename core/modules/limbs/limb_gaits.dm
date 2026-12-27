// Ways of moving for limbs (limb_rig.dm): walking, jogging, sprinting, sneaking and crawling.
//
// The game tells the rig of every move it draws, with its pixels and time, through limbs_moved(). That sets how
// fast the legs go: one round of both legs covers a fixed stretch of ground, so feet do not skate. A gait is one
// looping animation, sent again only when the pace, the way faced or the gait changes.

/// Tenths of a second after the last move before the legs stop.
#define LIMB_GAIT_STOP 1.5
/// Most gait tracks kept before forgetting the older half.
#define LIMB_GAIT_TRACKS_MOST 1000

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

/// Returns a gait's sizes, or null for a gait there is none of. A game adds its own with core_hooks().limb_gaits().
/proc/limb_gait_size(gait)
	if (!limb_gait_sizes)
		limb_gait_sizes = list(
			"walk" = list(25, 22, 5),
			"jog" = list(36, 36, 4),
			"sprint" = list(48, 50, 3.2),
			"sneak" = list(20, 18, 8),
			"crawl" = list(30, 18, 7),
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
	var/way = limb_facing(owner.dir)
	gait_until = world.time + time + LIMB_GAIT_STOP
	// A pace that wavers a little does not start the animation again.
	if (mode == LIMBS_GAIT && gait == new_gait && facing == way && abs(length - gait_round) <= gait_round * 0.2)
		return
	var/phase = 0
	if (mode == LIMBS_GAIT)
		phase = gait_phase()
	else
		walk_on(start(LIMBS_GAIT))
	if (facing != way)
		face_all(way, FALSE)
		turned_away()
	gait = new_gait
	gait_round = length
	gait_start = world.time - phase * length / LIMB_KEYS
	for (var/obj/effect/limb_rig/R in rigs())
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
	for (var/i = 1 to tlen)
		at = tracks[(phase + i) % tlen + 1]
		if (i == 1)
			animate(P, transform = at[joint], time = time, loop = -1)
		else
			animate(transform = at[joint], time = time)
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
	var/holder = pose_holder_key(null)
	var/key = null
	if (holder)
		key = "[which] [holder]"
		LAZYINITLIST(limb_gait_tracks)
		if (limb_gait_tracks[key])
			return limb_gait_tracks[key]
	. = list()
	for (var/i = 0 to LIMB_KEYS - 1)
		. += list(work_out_pose(gait_pose(which, i * 360 / LIMB_KEYS)))
	if (holder)
		if (limb_gait_tracks.len > LIMB_GAIT_TRACKS_MOST)
			limb_gait_tracks.Cut(1, LIMB_GAIT_TRACKS_MOST / 2)
		limb_gait_tracks[key] = .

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
	P["swish"] = (which == "walk" || which == "sneak" ? 6 : 9) * sin(angle - 40) // the hem swings after the step
	if (which != "sneak")
		P["steady"] = 1
	return P

#undef LIMB_GAIT_STOP
#undef LIMB_GAIT_TRACKS_MOST
