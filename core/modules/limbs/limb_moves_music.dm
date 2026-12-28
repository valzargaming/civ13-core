// Playing music, dancing the old dances and sitting (limb_moves.dm says how poses are written).
//
// Music: limb_music_poses() has the strokes for each kind of instrument, for a game that times them to its notes.
// limb_act("play strings") plays one round of them by itself.
// Dances: R.perform(new /datum/limb_routine/dance("jig"), beat) goes on until something else moves the limbs.
// Sitting: R.sit(/proc/limb_sit_pose).

/// How long one stroke of an instrument played as an act takes, in tenths of a second.
#define MUSIC_STROKE 2.5

/// Returns the strokes of a kind of music, played one for each note in turn: a list of poses.
/proc/limb_music_poses(kind, facing)
	var/static/list/kept = list()
	var/key = "[kind] [facing]"
	if (!(key in kept))
		var/list/strokes = limb_music_written(kind, facing)
		if (strokes && !(facing & (EAST | WEST)))
			// The hands stay on the instrument, and the elbows go where they are side on.
			var/list/side = limb_music_written(kind, EAST)
			for (var/i = 1 to strokes.len)
				limb_arms_rounded(strokes[i], side[i], facing == SOUTH, TRUE)
		kept[key] = strokes
	. = list()
	for (var/list/P in kept[key])
		. += list(P.Copy())
	if (!length(.))
		return null

/// Returns the strokes as they are written.
/proc/limb_music_written(kind, facing)
	var/side = facing & (EAST | WEST)
	var/f = facing == WEST ? -1 : 1
	switch (kind)
		if ("fiddle")
			// The neck in the left hand, the bow drawn across and back.
			if (side)
				return list(
					limb_pose(ra = 44, re = 84, la = 74, le = 26, head = 5 * f, lean = 2 * f),
					limb_pose(ra = 76, re = 34, la = 74, le = 26, head = 5 * f, lean = -1 * f))
			return list(
				limb_pose(ra = 30, re = -112, la = 82, le = 14, head = 7, lean = 2, hip = -0.5),
				limb_pose(ra = -16, re = -104, la = 82, le = 14, head = 7, lean = -1, hip = 0.5))
		if ("strings")
			// A strum down and up, the other hand moving along the neck.
			if (side)
				return list(
					limb_pose(ra = 26, re = 52, la = 56, le = 46, nod = 0.5),
					limb_pose(ra = 34, re = 70, la = 56, le = 46, nod = 0.5),
					limb_pose(ra = 26, re = 52, la = 64, le = 40, lean = -2 * f),
					limb_pose(ra = 34, re = 70, la = 64, le = 40, lean = -2 * f))
			return list(
				limb_pose(ra = 12, re = -62, la = 34, le = -160, head = 4, nod = 0.5),
				limb_pose(ra = 22, re = -92, la = 34, le = -160, head = 4, nod = 0.5),
				limb_pose(ra = 12, re = -62, la = 44, le = -176, hip = 1, head = 2),
				limb_pose(ra = 22, re = -92, la = 44, le = -176, hip = 1, head = 2))
		if ("harp")
			// The two hands pluck in turn from either side.
			if (side)
				return list(
					limb_pose(ra = 42, re = 56, la = 62, le = 30, lean = 2 * f),
					limb_pose(ra = 50, re = 34, la = 54, le = 58, lean = 2 * f),
					limb_pose(ra = 38, re = 72, la = 62, le = 30),
					limb_pose(ra = 50, re = 34, la = 50, le = 74))
			return list(
				limb_pose(ra = 26, re = -112, la = 40, le = -132, head = 3, nod = 0.5),
				limb_pose(ra = 38, re = -134, la = 30, le = -112, head = 3, nod = 0.5),
				limb_pose(ra = 22, re = -96, la = 40, le = -132, head = -2),
				limb_pose(ra = 38, re = -134, la = 26, le = -96, head = -2))
		if ("trumpet")
			if (side)
				return list(
					limb_pose(ra = 74, re = 38, la = 82, le = 20, lean = -4 * f),
					limb_pose(ra = 78, re = 42, la = 86, le = 22, lean = -6 * f, head = -2 * f))
			return list(
				limb_pose(ra = -28, re = -108, la = 32, le = -178, lean = -2),
				limb_pose(ra = -24, re = -116, la = 36, le = -182, lean = -3, head = -3))
		if ("fife")
			if (side)
				return list(
					limb_pose(ra = 66, re = 60, la = 72, le = 48),
					limb_pose(ra = 70, re = 62, la = 70, le = 54, nod = 0.5))
			return list(
				limb_pose(ra = 62, re = 104, la = -34, le = -112, head = -4),
				limb_pose(ra = 66, re = 108, la = -30, le = -116, head = -6, nod = 0.5))
		if ("pipe")
			if (side)
				return list(
					limb_pose(ra = 56, re = 50, la = 68, le = 28, nod = 0.5),
					limb_pose(ra = 60, re = 44, la = 64, le = 36, nod = 1, lean = 2 * f))
			return list(
				limb_pose(ra = -8, re = -100, la = -4, le = -80, nod = 0.5, hip = -0.5),
				limb_pose(ra = -4, re = -92, la = -8, le = -92, nod = 1, hip = 0.5))
		if ("horn")
			return list(side ? limb_pose(ra = 82, re = 46, la = -14, le = 20, lean = -8 * f, rl = 10, ll = -12) : limb_pose(ra = -28, re = -116, la = 24, le = -40, lean = -5, rl = 10, ll = 10))
		if ("whistle")
			return list(side ? limb_pose(ra = 58, re = 88, lean = -3 * f) : limb_pose(ra = 34, re = -186, la = 12, nod = -0.5))
		if ("drum")
			if (side)
				return list(
					limb_pose(ra = 42, re = 24, la = 48, le = 62, lean = -2 * f),
					limb_pose(ra = 48, re = 62, la = 42, le = 24, lean = -2 * f))
			return list(
				limb_pose(ra = 22, re = -52, la = 34, le = -118),
				limb_pose(ra = 34, re = -118, la = 22, le = -52))
		if ("kit")
			// One hand on the cymbals to the side, the other on the drums in front, then a reach for the crash.
			if (side)
				return list(
					limb_pose(ra = 62, re = 34, la = 40, le = 30, nod = 0.5),
					limb_pose(ra = 48, re = 12, la = 58, le = 52, lean = 3 * f),
					limb_pose(ra = 62, re = 34, la = 40, le = 30, nod = 0.5),
					limb_pose(ra = 96, re = 26, la = 52, le = 40, lean = -3 * f, head = -4 * f))
			return list(
				limb_pose(ra = 58, re = -34, la = 34, le = -58, nod = 0.5),
				limb_pose(ra = 44, re = -10, la = 48, le = -96, hip = 0.5),
				limb_pose(ra = 58, re = -34, la = 30, le = -40, nod = 0.5, head = 3),
				limb_pose(ra = 36, re = -70, la = 98, le = -20, lean = 3, head = -4))
		if ("frame drum")
			if (side)
				return list(
					limb_pose(ra = 60, re = 22, la = 62, le = 24),
					limb_pose(ra = 46, re = 74, la = 62, le = 24, lean = -2 * f))
			return list(
				limb_pose(ra = 0, re = -92, la = 26, le = -94, hip = 0.5),
				limb_pose(ra = 34, re = -70, la = 26, le = -94, hip = -0.5, head = 3))
		if ("keys")
			if (side)
				return list(
					limb_pose(ra = 56, re = 34, la = 64, le = 14, lean = 5 * f),
					limb_pose(ra = 62, re = 16, la = 58, le = 34, lean = 5 * f, nod = 0.5),
					limb_pose(ra = 48, re = 46, la = 64, le = 14, lean = 3 * f),
					limb_pose(ra = 62, re = 16, la = 50, le = 46, lean = 7 * f, nod = 0.5))
			return list(
				limb_pose(ra = 24, re = -72, la = 34, le = -104, nod = 0.5),
				limb_pose(ra = 34, re = -104, la = 24, le = -72, nod = 0.5, hip = 0.5),
				limb_pose(ra = 40, re = -60, la = 34, le = -104, lean = -3),
				limb_pose(ra = 34, re = -104, la = 40, le = -60, lean = 3))
	return null

/// Returns where an instrument is while it is played: list(joint it goes with, x, y, degrees its far end points anticlockwise from
/// the right, size), seen from the front or, when side is set, from its right side. Null for one that stays where it is.
/proc/limb_music_place(kind, side)
	switch (kind)
		if ("fiddle")
			return side ? list("torso", 6, 4, 8, 0.45) : list("torso", 7, 4, -4, 0.5)
		if ("strings")
			return side ? list("torso", 4, -2, 38, 0.55) : list("torso", 2, -2.5, 24, 0.62)
		if ("harp")
			return side ? list("torso", 5, 0, 0, 0.5) : list("torso", 1, -0.5, 0, 0.5)
		if ("trumpet")
			return side ? list("head", 11, 6.5, 6, 0.5) : list("head", 5, 5.5, -12, 0.5)
		if ("fife")
			return side ? list("head", 6, 6, 0, 0.35) : list("head", -6, 6, 176, 0.5)
		if ("pipe")
			return side ? list("head", 7, 3, -42, 0.45) : list("head", 0, 2, -90, 0.45)
		if ("horn")
			return side ? list("head", 10, 8, 14, 0.5) : list("head", 6, 7, 14, 0.5)
		if ("whistle")
			return side ? list("head", 6, 6.5, 0, 0.25) : list("head", 0, 5.5, 0, 0.25)
		if ("drum")
			return side ? list("torso", 6, -6, 0, 0.5) : list("torso", 0, -6.5, 0, 0.55)
		if ("frame drum")
			return side ? list("torso", 7, 0, 0, 0.45) : list("torso", 4, -0.5, 0, 0.5)
	return null

/// Returns what else a kind of music needs in the hands, as hand = list(length, degrees anticlockwise from the right, colour): a bow or drumsticks.
/proc/limb_music_sticks(kind, side)
	switch (kind)
		if ("fiddle")
			return list("r" = list(15, side ? 74 : 40, "#7a4a22"))
		if ("kit")
			return side ? list("r" = list(9, -18, "#caa468"), "l" = list(9, -18, "#caa468")) : list("r" = list(9, 214, "#caa468"), "l" = list(9, -34, "#caa468"))
		if ("drum")
			return side ? list("r" = list(7, -24, "#caa468"), "l" = list(7, -24, "#caa468")) : list("r" = list(7, -30, "#caa468"), "l" = list(7, 210, "#caa468"))
	return list()

/// Returns one round of playing an instrument as an act: "play strings", "play pipe".
/proc/limb_music_moves(act)
	if (findtext(act, "play ") != 1)
		return null
	var/kind = copytext(act, 6)
	var/list/side = limb_music_poses(kind, EAST)
	var/list/front = limb_music_poses(kind, SOUTH)
	. = list()
	for (var/i = 1 to min(length(side), length(front)))
		. += list(list(MUSIC_STROKE, "out", side[i], front[i]))

#undef MUSIC_STROKE

// ---- Dances ----

/// Returns these steps, then the same again with left and right swapped.
/proc/limb_sides(list/steps)
	. = steps.Copy()
	for (var/list/move in steps)
		var/way = move[3]
		if (way == EAST || way == WEST)
			way = turn(way, 180)
		var/list/other = list(move[1], move[2], way, move[4] ? limb_pose_mirrored(move[4]) : null)
		if (move.len > 4)
			other += move[5]
		. += list(other)

/// Returns these steps a number of times over.
/proc/limb_again(list/steps, times)
	. = list()
	for (var/i = 1 to times)
		. += steps

/// Returns the names of the dances /datum/limb_routine/dance knows.
/proc/limb_dance_names()
	return list("sway", "jig", "clap", "heel tap", "hornpipe", "highland", "polka", "cheer")

/// Returns one round of a dance, done facing the viewer, as limb_routine/round_for() wants it.
/proc/limb_dance_steps(dance)
	. = list()
	switch (dance)
		if ("sway")
			var/list/A = list("hip" = 2.5, "lean" = 5, "head" = -7, "r_arm" = 25, "r_elbow" = 35, "l_arm" = 12, "l_elbow" = -25)
			. += list(list(2, "ease", SOUTH, A))
			. += list(list(2, "ease", 0, limb_pose_mirrored(A)))
		if ("jig")
			// Hands on the hips, a hop on every beat, one foot flicked out.
			var/list/up = list("r_arm" = 38, "r_elbow" = -85, "l_arm" = 38, "l_elbow" = -85, "hop" = 3, "l_leg" = 48, "l_knee" = -12, "head" = 5)
			var/list/down = list("r_arm" = 34, "r_elbow" = -80, "l_arm" = 34, "l_elbow" = -80, "r_leg" = 10, "r_knee" = -20, "l_leg" = 14, "l_knee" = -34)
			for (var/i = 1 to 2)
				. += list(list(0.5, "out", SOUTH, up))
				. += list(list(0.5, "in", 0, down))
				. += list(list(0.5, "out", 0, limb_pose_mirrored(up)))
				. += list(list(0.5, "in", 0, limb_pose_mirrored(down)))
		if ("clap")
			var/list/open = limb_pose(ra = 72, re = -30, la = 72, le = -30, rl = 8, rk = -12, ll = 8, lk = -12)
			var/list/shut = limb_pose(ra = 36, re = -112, la = 36, le = -112, rl = 8, ll = 8, hop = 1)
			for (var/i = 1 to 4)
				. += list(list(0.2, "in", SOUTH, shut))
				. += list(list(0.8, "ease", 0, open))
		if ("heel tap")
			var/list/A = limb_pose(ra = 30, re = 34, la = 30, le = 34, rl = 34, rk = 4, ll = 6, lk = -14, hop = 1.5, lean = 3)
			var/list/M = limb_pose(ra = 40, re = 20, la = 40, le = 20, rl = 8, rk = -10, ll = 8, lk = -10)
			. += limb_again(limb_sides(list(list(0.25, "out", SOUTH, A), list(0.25, "in", 0, M))), 4)
		if ("hornpipe")
			// Arms folded, hopping, a heel out to each side.
			var/list/A = limb_pose(ra = 42, re = -118, la = 42, le = -118, rl = 40, rk = 6, ll = 4, lk = -6, hop = 3)
			var/list/M = limb_pose(ra = 42, re = -118, la = 42, le = -118, rl = 12, rk = -26, ll = 12, lk = -26)
			. += limb_again(limb_sides(list(list(0.25, "out", SOUTH, A), list(0.25, "in", 0, M))), 2)
			. += limb_sides(list(list(0.5, "out", SOUTH, limb_pose(ra = 150, re = 60, la = 42, le = -90, rl = 14, rk = -60, hop = 4)), list(0.5, "in", 0, M)))
		if ("highland")
			// One arm curved overhead, the free foot crossing the shin.
			var/list/A = limb_pose(ra = 138, re = 56, la = 38, le = -85, ll = 50, lk = -104, hop = 5, flare = 0.4)
			var/list/B = limb_pose(ra = 138, re = 56, la = 38, le = -85, ll = 60, lk = -20, hop = 1, flare = 0.6)
			. += limb_sides(list(list(0.5, "out", SOUTH, A), list(0.5, "in", 0, B), list(0.5, "out", 0, A), list(0.5, "in", 0, limb_pose(ra = 100, re = 40, la = 38, le = -85, rl = 6, ll = 6))))
		if ("polka")
			for (var/way in list(EAST, NORTH, WEST, SOUTH))
				. += list(list(0.5, "out", way, limb_pose(ra = 66, re = 20, la = 80, le = 14, rl = 30, rk = -40, ll = -6, hop = 4, flare = 1)))
				. += list(list(0.5, "in", 0, limb_pose(ra = 66, re = 20, la = 80, le = 14, rl = 10, rk = -14, ll = 10, lk = -14, flare = 0.5)))
		if ("cheer")
			var/list/down = limb_pose(ra = 60, re = 60, la = 60, le = 60, rl = 18, rk = -34, ll = 18, lk = -34)
			var/list/up = limb_pose(ra = 150, re = 6, la = 150, le = 6, rl = 24, ll = 24, hop = 9, flare = 0.6)
			for (var/i = 1 to 2)
				. += list(list(1, "ease", SOUTH, down), list(0.55, "out", 0, up), list(0.45, "in", 0, down))

/// A dance on the spot, facing the viewer.
/datum/limb_routine/dance
	wrist = 0.3
	/// Which dance: one of limb_dance_names().
	var/name = "jig"

/datum/limb_routine/dance/New(which)
	..()
	if (which)
		name = which

/datum/limb_routine/dance/round_for(obj/effect/limb_rig/R)
	return limb_dance_steps(name)

// ---- Sitting ----

/// Returns the pose of somebody who sits with the hands in the lap.
/proc/limb_sit_pose(facing)
	// "steady" 2 keeps the trunk where the standing picture has it, so the head stays where the seat's picture expects it.
	var/list/side = limb_pose(ra = 22, re = 52, la = 22, le = 52, rl = 74, rk = -72, ll = 74, lk = -72) + list("steady" = 2)
	if (facing & (EAST | WEST))
		return side
	return limb_arms_rounded(limb_pose(ra = 16, re = -52, la = 16, le = -52, rl = 10, ll = 10) + list("steady" = 2, "r_short" = 4, "l_short" = 4), side, TRUE, FALSE, inward = 2)
