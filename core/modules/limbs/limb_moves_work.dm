// Work in rounds: chopping, mining, digging, hammering, sawing, stirring and the like, played by limb_person.dm for as
// long as the work lasts. Unlike the other movements a round of work is written out for each way of facing.

/// Kind of work and facing = its strokes, worked out once each.
var/global/list/limb_strokes_kept = null

/// Returns one round of a kind of work for a facing, as limb_work_strokes() does, worked out once. The list is shared: nobody may change it.
/proc/limb_kept_strokes(kind, facing)
	var/key = "[kind] [facing]"
	LAZYINITLIST(limb_strokes_kept)
	return limb_strokes_kept[key] || (limb_strokes_kept[key] = limb_work_strokes(kind, facing))

/// Returns one round of a kind of work as a list of list(time, easing, pose, colour of the bits that fly when it lands).
/proc/limb_work_strokes(kind, facing)
	. = limb_work_motions(kind, facing)
	var/side = facing & (EAST | WEST)
	var/list/angles = limb_tool_angles(kind, facing)
	// The arms from the front and behind are worked out in the round, as in limb_faced_round(). Those on a long handle are written for it (limb_haft()).
	var/list/beside = side ? null : limb_work_motions(kind, EAST)
	var/list/before = side ? null : limb_work_motions(kind, SOUTH)
	var/list/across = side ? null : limb_tool_angles(kind, SOUTH)
	var/list/up = side ? null : limb_tool_angles(kind, EAST)
	var/hold = limb_tool_hold(kind)
	// A blow of a tool goes from the hips to the hand, and comes to rest in that order.
	var/blow = kind == "hammer" || kind == "chisel" || kind == "till" || kind == "reap"
	for (var/i = 1 to length(.))
		var/list/stroke = .[i]
		if (blow && stroke[2] == "in")
			stroke[2] = "whip"
			if (i < length(.))
				var/list/after = .[i + 1]
				after[2] = "follow"
		if (!side)
			var/list/P = stroke[3]
			var/list/one = beside[i]
			var/list/other = before[i]
			if (hold)
				limb_arms_gripped(P, one[3], across[i], up[i], facing == SOUTH, hold)
			else if (!P["r_slide"])
				limb_arms_rounded(P, one[3], TRUE, FALSE, other[3], limb_hands_inward(kind))
		if (angles)
			// What is held up over the shoulder points down the back, which from behind is up the screen.
			limb_point(stroke[3], facing == NORTH && kind != "sweep" ? min(angles[i], 180 - angles[i]) : angles[i])
		if (!side)
			limb_knees_ahead(stroke[3])

/// Returns where a tool points in each stroke of a kind of work, as limb_point() counts it, or null for work that turns nothing about in the hand.
/proc/limb_tool_angles(kind, facing)
	var/side = facing & (EAST | WEST)
	switch (kind)
		if ("chop")
			return side ? list(74, 150, 158, 121, 12, 24) : (facing == NORTH ? list(35, 50, 54, 25, -15, 0) : list(60, 140, 146, 80, -5, 15))
		if ("mine")
			return side ? list(71, 168, 174, 124, -24, 6) : (facing == NORTH ? list(4, 8, 10, 4, 0, 4) : list(60, 168, 172, 80, 0, 20))
		if ("dig")
			return side ? list(-48, -22, 58, -28) : list(0, 14, facing == NORTH ? 60 : 66, 20)
		if ("hammer")
			return side ? list(125, 0, 45) : list(120, 5, 55)
		if ("saw")
			return side ? list(-12, -12) : list(5, 5)
		if ("wrench")
			return side ? list(62, -36, 12) : list(70, -10, 35)
		if ("pry")
			return side ? list(-24, 48, 10) : list(0, 50, 25)
		if ("weld")
			return side ? list(-20, -28) : list(0, 6)
		if ("sweep")
			return side ? list(-50, -98) : (facing == NORTH ? list(155, 200) : list(24, -24))
		if ("till")
			return side ? list(125, -36, -58) : list(150, 0, 18)
		if ("reap")
			return side ? list(-95, -22, -60) : list(78, -38, 20)
		if ("butcher")
			return side ? list(-34, -20) : list(0, 15)
		if ("fish")
			return side ? list(32, 46) : list(135, 150)

/// Returns how many pixels apart both hands are on the tool of a kind of work, or 0 when one hand has it.
/proc/limb_tool_hold(kind)
	switch (kind)
		if ("pry", "fish")
			return 3.5
		if ("sweep", "till", "reap")
			return 5
	return 0

/// Returns the rest of a pose with both hands on a long handle, seen from the front or behind: how much shorter the right and the left arm are drawn so that the hands meet, and how far the thing reaches out of the right one.
/proc/limb_haft(right, left, reach)
	return list("r_ashort" = right, "l_ashort" = left, "r_slide" = reach)

/// Returns the motions limb_work_strokes() finishes.
/proc/limb_work_motions(kind, facing)
	var/side = facing & (EAST | WEST)
	var/f = facing == WEST ? -1 : 1
	// Down on one knee, or crouched when seen from the front or back.
	var/list/kneel = side ? list("r_leg" = 78, "r_knee" = -82, "l_leg" = -4, "l_knee" = -84) : list("r_leg" = 54, "r_knee" = -96, "l_leg" = 54, "l_knee" = -96)
	var/list/brace = side ? list("r_leg" = 22, "r_knee" = -14, "l_leg" = -20, "l_knee" = -8) : list("r_leg" = 14, "r_knee" = -14, "l_leg" = 14, "l_knee" = -14)
	switch (kind)
		if ("chop")
			// Round from the shoulder and in, both hands on the haft.
			if (side)
				return list(
					list(1.6, "in", limb_pose(ra = 100, re = 22, la = 91, le = 27, lean = 2 * f) + brace),
					list(2.4, "out", limb_pose(ra = 150, re = 34, la = 138, le = 40, lean = -9 * f) + brace),
					list(1, "line", limb_pose(ra = 154, re = 34, la = 142, le = 40, lean = -10 * f) + brace),
					list(0.8, "in", limb_pose(ra = 134, re = 28, la = 124, le = 34, lean = -4 * f) + brace),
					list(0.8, "line", limb_pose(ra = 74, re = 8, la = 68, le = 14, lean = 13 * f) + brace, "#a87a48"),
					list(2.4, "out", limb_pose(ra = 66, re = 14, la = 60, le = 18, lean = 9 * f) + brace))
			if (facing == NORTH)
				return list(
					list(1.6, "in", limb_pose(ra = 170, re = 30, la = 240, le = 16, lean = -4, hip = 0.5) + limb_haft(2.5, -3, 4) + brace),
					list(2.4, "out", limb_pose(ra = 126, re = 36, la = 244, le = 16, lean = -9, hip = 1.5) + limb_haft(2, -5.5, 4) + brace),
					list(1, "line", limb_pose(ra = 128, re = 36, la = 244, le = 16, lean = -10, hip = 1.5) + limb_haft(2, -5.5, 4) + brace),
					list(0.8, "in", limb_pose(ra = 168, re = 30, la = 234, le = 22, lean = -3, hip = 0.5) + limb_haft(1.5, -3, 4) + brace),
					list(0.8, "line", limb_pose(ra = 210, re = 20, la = 214, le = 40, lean = 6, hip = -1.5, nod = 1.5) + limb_haft(0.5, 2, 5) + brace, "#a87a48"),
					list(2.4, "out", limb_pose(ra = 202, re = 20, la = 232, le = 24, lean = 3, hip = -1) + limb_haft(3, 0.5, 4) + brace))
			return list(
				list(1.6, "in", limb_pose(ra = 44, re = -60, la = 258, le = 18, lean = 4, hip = -0.5) + limb_haft(2, -2.5, 3) + brace),
				list(2.4, "out", limb_pose(ra = 122, re = 36, la = 246, le = 16, lean = 9, hip = -1.5) + limb_haft(2.5, -5.5, 3) + brace),
				list(1, "line", limb_pose(ra = 124, re = 36, la = 246, le = 16, lean = 10, hip = -1.5) + limb_haft(2.5, -5.5, 3) + brace),
				list(0.8, "in", limb_pose(ra = 200, re = 60, la = 252, le = 20, lean = 3, hip = -0.5) + limb_haft(5, -2, 3) + brace),
				list(0.8, "line", limb_pose(ra = 288, re = 28, la = 262, le = 40, lean = -6, hip = 1.5, nod = 1) + limb_haft(2, 2, 3) + brace, "#a87a48"),
				list(2.4, "out", limb_pose(ra = 288, re = 56, la = 272, le = 20, lean = -3, hip = 1) + limb_haft(3.5, 0, 3) + brace))
		if ("mine")
			// Straight up overhead, then down with the whole back.
			if (side)
				return list(
					list(1.6, "in", limb_pose(ra = 105, re = 19, la = 98, le = 21, lean = 4 * f, head = -2 * f) + brace),
					list(2.4, "out", limb_pose(ra = 172, re = 24, la = 164, le = 26, lean = -10 * f, head = -4 * f) + brace),
					list(1, "line", limb_pose(ra = 176, re = 26, la = 168, le = 28, lean = -11 * f, head = -4 * f) + brace),
					list(0.8, "in", limb_pose(ra = 145, re = 21, la = 137, le = 23, lean = -2 * f, head = -2 * f) + brace),
					list(0.8, "line", limb_pose(ra = 52, re = 6, la = 46, le = 10, lean = 24 * f, head = 4 * f) + brace, "#a8a49c"),
					list(2.4, "out", limb_pose(ra = 60, re = 16, la = 54, le = 18, lean = 14 * f) + brace))
			if (facing == NORTH)
				// The head hides the hands as they come down, and the pick bites into what is in front, above it on the screen.
				return list(
					list(1.6, "in", limb_pose(ra = 200, re = 30, la = 206, le = 30) + limb_haft(-3, -1, 5) + brace),
					list(2.4, "out", limb_pose(ra = 172, re = 60, la = 180, le = 62, nod = -1) + limb_haft(-8, -6, 7) + brace),
					list(1, "line", limb_pose(ra = 172, re = 58, la = 180, le = 60, nod = -1) + limb_haft(-8.6, -6.4, 7) + brace),
					list(0.8, "in", limb_pose(ra = 200, re = 30, la = 206, le = 30, nod = 1) + limb_haft(-3, -1, 5) + brace),
					list(0.8, "line", limb_pose(ra = 216, re = 8, la = 226, le = 8, nod = 3, squash = 0.06) + limb_haft(0.5, 2, 4) + brace, "#a8a49c"),
					list(2.4, "out", limb_pose(ra = 210, re = 12, la = 220, le = 12, nod = 1) + limb_haft(-0.5, 1, 4) + brace))
			return list(
				list(1.6, "in", limb_pose(ra = 230, re = 8, la = 246, le = 8) + limb_haft(2, 2.5, 4) + brace),
				list(2.4, "out", limb_pose(ra = 164, re = 66, la = 166, le = 76, nod = -1) + limb_haft(-9, -8, 5) + brace),
				list(1, "line", limb_pose(ra = 164, re = 64, la = 166, le = 74, nod = -1) + limb_haft(-9.4, -8.4, 5) + brace),
				list(0.8, "in", limb_pose(ra = 222, re = 8, la = 236, le = 8, nod = 1) + limb_haft(1.5, 2, 4) + brace),
				list(0.8, "line", limb_pose(ra = 304, re = 8, la = 288, le = 8, nod = 3, squash = 0.06) + limb_haft(0.5, 2, 4) + brace, "#a8a49c"),
				list(2.4, "out", limb_pose(ra = 286, re = 8, la = 266, le = 8, nod = 1) + limb_haft(2.5, 3, 4) + brace))
		if ("dig")
			// Push the blade in, lever it, throw the earth over the shoulder.
			if (side)
				return list(
					list(2.5, "in", limb_pose(ra = 34, re = 6, la = 54, le = 6, lean = 22 * f) + brace, "#6b4c30"),
					list(2, "ease", limb_pose(ra = 24, re = 30, la = 50, le = 20, lean = 26 * f) + brace),
					list(3, "out", limb_pose(ra = 74, re = 40, la = 96, le = 30, lean = -10 * f) + brace),
					list(2.5, "ease", limb_pose(ra = 50, re = 10, la = 66, le = 10, lean = 6 * f) + brace))
			var/away = facing == NORTH ? -1 : 1
			return list(
				list(2.5, "in", limb_pose(ra = 302, re = 32, la = 284, le = 20, nod = 3, squash = 0.05) + limb_haft(-0.5, 1.5, 4) + brace, "#6b4c30"),
				list(2, "ease", limb_pose(ra = 314, re = 20, la = 286, le = 32, nod = 3, lean = -3 * away) + limb_haft(-1, 0.5, 4) + brace),
				list(3, "out", limb_pose(ra = 70, re = 8, la = 266, le = 20, lean = 9 * away, hip = -2 * away) + limb_haft(4, -3, 4) + brace),
				list(2.5, "ease", limb_pose(ra = 306, re = 36, la = 274, le = 36, lean = 2 * away) + limb_haft(4, 0, 4) + brace))
		if ("hammer")
			if (side)
				return list(
					list(3, "ease", limb_pose(ra = 112, re = 62, la = 52, le = 18, lean = -3 * f) + brace),
					list(1.2, "in", limb_pose(ra = 52, re = 10, la = 50, le = 14, lean = 9 * f) + brace, "#ffcf70"),
					list(1.8, "out", limb_pose(ra = 60, re = 30, la = 50, le = 14, lean = 6 * f) + brace))
			return list(
				list(3, "ease", limb_pose(ra = 98, re = 74, la = 30, le = -74, lean = 3) + brace),
				list(1.2, "in", limb_pose(ra = 34, re = -80, la = 30, le = -74, lean = -4, nod = 1.5) + brace, "#ffcf70"),
				list(1.8, "out", limb_pose(ra = 48, re = -50, la = 30, le = -74, nod = 1) + brace))
		if ("chisel")
			return list(
				list(1.6, "ease", (side ? limb_pose(ra = 78, re = 56, la = 58, le = 14, lean = 8 * f) : limb_pose(ra = 74, re = 40, la = 32, le = -88, nod = 2)) + brace),
				list(0.9, "in", (side ? limb_pose(ra = 62, re = 26, la = 58, le = 14, lean = 10 * f) : limb_pose(ra = 40, re = -84, la = 32, le = -88, nod = 2)) + brace, "#c8c4bc"))
		if ("saw")
			if (side)
				return list(
					list(2.5, "ease", limb_pose(ra = 82, re = 2, la = 58, le = 10, lean = 18 * f) + brace),
					list(2.5, "ease", limb_pose(ra = -18, re = 92, la = 58, le = 10, lean = 10 * f) + brace, "#d8b888"))
			return list(
				list(2.5, "ease", limb_pose(ra = 30, re = -40, la = 34, le = -80, lean = -5, nod = 2) + brace),
				list(2.5, "ease", limb_pose(ra = 62, re = -84, la = 34, le = -80, lean = 4, nod = 1) + brace, "#d8b888"))
		if ("wrench")
			if (side)
				return list(
					list(3, "ease", limb_pose(ra = 96, re = 20, la = 62, le = 14, lean = 6 * f) + brace),
					list(3, "in", limb_pose(ra = 40, re = 26, la = 62, le = 14, lean = 15 * f) + brace),
					list(2, "out", limb_pose(ra = 66, re = 40, la = 62, le = 14, lean = 8 * f) + brace))
			return list(
				list(3, "ease", limb_pose(ra = 78, re = -20, la = 34, le = -84, lean = 5) + brace),
				list(3, "in", limb_pose(ra = 34, re = -56, la = 34, le = -84, lean = -5, nod = 1) + brace),
				list(2, "out", limb_pose(ra = 54, re = -60, la = 34, le = -84) + brace))
		if ("pry")
			return list(
				list(4, "ease", (side ? limb_pose(ra = 74, re = 4, la = 66, le = 6, lean = 16 * f) : limb_pose(ra = 26, re = -56, la = 26, le = -56, nod = 2)) + brace),
				list(5, "in", (side ? limb_pose(ra = 60, re = 40, la = 52, le = 44, lean = -14 * f) : limb_pose(ra = 40, re = -98, la = 40, le = -98, lean = 5, hip = -2)) + brace),
				list(1.5, "out", (side ? limb_pose(ra = 66, re = 30, la = 58, le = 32, lean = -4 * f) : limb_pose(ra = 34, re = -80, la = 34, le = -80)) + brace))
		if ("weld")
			return list(
				list(3, "ease", (side ? limb_pose(ra = 62, re = 20, la = 74, le = 50, lean = 12 * f, head = 8 * f) : limb_pose(ra = 34, re = -76, la = 64, le = 74, nod = 2, head = 5)) + kneel, "#9fe0ff"),
				list(3, "ease", (side ? limb_pose(ra = 56, re = 26, la = 74, le = 50, lean = 12 * f, head = 8 * f) : limb_pose(ra = 28, re = -84, la = 64, le = 74, nod = 2, head = 5)) + kneel, "#ffd27a"))
		if ("crank")
			. = list()
			for (var/i = 0 to 7)
				var/s = sin(i * 45)
				var/c = cos(i * 45)
				. += list(list(1.2, "line", (side ? limb_pose(ra = 62 + 24 * s, re = 30 - 30 * c, la = 62 + 24 * s, le = 34 - 30 * c, lean = (8 + 6 * c) * f) : limb_pose(ra = 40 + 16 * s, re = -80 + 22 * c, la = 40 - 16 * s, le = -80 - 22 * c, lean = 4 * s, nod = 1 + c)) + brace))
			return
		if ("grind", "stir")
			. = list()
			for (var/i = 0 to 7)
				var/s = sin(i * 45)
				var/c = cos(i * 45)
				. += list(list(1.4, "line", side ? limb_pose(ra = 50 + 10 * s, re = 26 + 14 * c, la = kind == "grind" ? 50 + 10 * s : 20, le = 26, lean = (kind == "grind" ? 12 + 4 * c : 5) * f) + brace : limb_pose(ra = 30 + 9 * s, re = -72 + 14 * c, la = 30 - (kind == "grind" ? 9 * s : 0), le = -76, nod = kind == "grind" ? 2 : 1, lean = 2 * s) + brace))
			return
		if ("churn")
			return list(
				list(3, "ease", (side ? limb_pose(ra = 92, re = 40, la = 86, le = 44, lean = -2 * f) : limb_pose(ra = 60, re = -128, la = 60, le = -128)) + brace),
				list(2.5, "in", (side ? limb_pose(ra = 42, re = 30, la = 38, le = 34, lean = 12 * f) : limb_pose(ra = 26, re = -60, la = 26, le = -60, nod = 2, squash = 0.04)) + brace))
		if ("haul")
			// Hand over hand, weight thrown back.
			var/list/A = side ? limb_pose(ra = 96, re = 0, la = 30, le = 84, lean = -10 * f) : limb_pose(ra = 40, re = -118, la = 28, le = -60, lean = 4, nod = 1)
			var/list/B = side ? limb_pose(ra = 30, re = 84, la = 96, le = 0, lean = -16 * f) : limb_pose(ra = 28, re = -60, la = 40, le = -118, lean = -4, nod = 1)
			return list(list(4, "ease", A + brace), list(4, "ease", B + brace))
		if ("climb")
			var/list/A = side ? limb_pose(ra = 158, re = 10, la = 96, le = 50, rl = 26, rk = -40, ll = 74, lk = -92) : limb_pose(ra = 156, re = 10, la = 84, le = 74, rl = 14, rk = -10, ll = 48, lk = -78)
			var/list/B = side ? limb_pose(ra = 96, re = 50, la = 158, le = 10, rl = 74, rk = -92, ll = 26, lk = -40) : limb_pose_mirrored(A)
			A["steady"] = 2
			B["steady"] = 2
			// 0 and not null: strike() takes a change from null to 0 for a move of the whole body, which would end a climb the game draws itself.
			A["x"] = 0
			A["y"] = 0
			B["x"] = 0
			B["y"] = 0
			return list(list(5, "ease", A), list(5, "ease", B))
		if ("scrub")
			return list(
				list(2, "ease", (side ? limb_pose(ra = 88, re = 4, la = 40, le = 20, lean = 14 * f) : limb_pose(ra = 40, re = -60, la = 30, le = -80, lean = -5, nod = 2)) + brace),
				list(2, "ease", (side ? limb_pose(ra = 50, re = 44, la = 40, le = 20, lean = 8 * f) : limb_pose(ra = 40, re = -112, la = 30, le = -80, lean = 5, nod = 2)) + brace))
		if ("sweep")
			return list(
				list(3.5, "ease", (side ? limb_pose(ra = 60, re = 4, la = 40, le = 34, lean = 12 * f) : limb_pose(ra = 44, re = -36, la = 30, le = -104, lean = 6, nod = 1)) + brace),
				list(3.5, "ease", (side ? limb_pose(ra = 14, re = 40, la = 8, le = 74, lean = 4 * f) : limb_pose(ra = 30, re = -104, la = 44, le = -36, lean = -6, nod = 1)) + brace))
		if ("till")
			return list(
				list(3.5, "ease", (side ? limb_pose(ra = 120, re = 20, la = 108, le = 26, lean = -4 * f) : limb_pose(ra = 134, re = 34, la = 120, le = 40)) + brace),
				list(2, "in", (side ? limb_pose(ra = 60, re = 2, la = 52, le = 6, lean = 22 * f) : limb_pose(ra = 26, re = -56, la = 26, le = -56, nod = 3)) + brace, "#6b4c30"),
				list(3.5, "ease", (side ? limb_pose(ra = 30, re = 44, la = 22, le = 48, lean = 12 * f) : limb_pose(ra = 34, re = -92, la = 34, le = -92, nod = 2)) + brace))
		if ("reap")
			return list(
				list(4, "ease", (side ? limb_pose(ra = 20, re = 20, la = 30, le = 50, lean = 6 * f) : limb_pose(ra = 74, re = -4, la = -30, le = -40, lean = -9, hip = -2)) + brace),
				list(2, "in", (side ? limb_pose(ra = 84, re = 4, la = 78, le = 10, lean = 15 * f) : limb_pose(ra = -30, re = -40, la = 74, le = -4, lean = 9, hip = 2)) + brace, "#8fb04a"),
				list(3, "ease", (side ? limb_pose(ra = 56, re = 14, la = 54, le = 30, lean = 10 * f) : limb_pose(ra = 20, re = -30, la = 34, le = -30)) + brace))
		if ("scoop")
			return list(
				list(3, "ease", (side ? limb_pose(ra = 40, re = 4, la = 36, le = 6, lean = 30 * f) : limb_pose(ra = 24, re = -50, la = 24, le = -50, nod = 3)) + kneel),
				list(2.5, "out", (side ? limb_pose(ra = 100, re = 20, la = 94, le = 22, lean = -6 * f) : limb_pose(ra = 40, re = -110, la = 96, le = 10, lean = 8)) + brace, "#7fb6d8"),
				list(2, "ease", (side ? limb_pose(ra = 60, re = 10, la = 56, le = 12, lean = 8 * f) : limb_pose(ra = 34, re = -80, la = 40, le = -60)) + brace))
		if ("sew")
			return list(
				list(3, "ease", side ? limb_pose(ra = 52, re = 50, la = 46, le = 54, lean = 7 * f, head = 8 * f) : limb_pose(ra = 34, re = -104, la = 32, le = -104, nod = 2)),
				list(3, "out", side ? limb_pose(ra = 84, re = 62, la = 46, le = 54, lean = 5 * f, head = 4 * f) : limb_pose(ra = 74, re = 50, la = 32, le = -104, nod = 1, head = -4)))
		if ("treat", "tinker", "low", "butcher", "milk", "gather", "search")
			var/list/stand = kind == "tinker" ? brace : kneel
			var/low = kind == "tinker" ? 0 : 1
			var/list/A = side ? limb_pose(ra = 60 - low * 12, re = 26, la = 50 - low * 8, le = 40, lean = (6 + low * 12) * f, head = 6 * f) : limb_pose(ra = 34, re = -76, la = 30, le = -92, nod = 2)
			var/list/B = side ? limb_pose(ra = 48 - low * 12, re = 50, la = 62 - low * 8, le = 18, lean = (8 + low * 12) * f, head = 8 * f) : limb_pose(ra = 30, re = -94, la = 34, le = -74, nod = 2, head = 3)
			switch (kind)
				if ("milk")
					// One hand down as the other comes up.
					return list(list(2, "ease", A + stand), list(2, "ease", B + stand))
				if ("gather")
					var/list/C = side ? limb_pose(ra = 30, re = 100, la = 40, le = 40, lean = 10 * f) : limb_pose(ra = 40, re = -126, la = 30, le = -90, nod = 1, lean = 3)
					var/list/D = side ? limb_pose(ra = 70, la = 40, le = 40, lean = 26 * f) : limb_pose(ra = 40, re = -24, la = 30, le = -90, nod = 3, lean = -6)
					return list(list(3, "ease", D + stand), list(3, "ease", C + stand), list(1.5, "line", C + stand))
				if ("search")
					var/list/C = side ? limb_pose(ra = 82, re = 0, la = 30, le = 30, lean = 24 * f) : limb_pose(ra = 60, re = -30, la = 30, le = -70, nod = 2, lean = 5)
					var/list/D = side ? limb_pose(ra = 40, re = 20, la = 80, le = 0, lean = 24 * f, head = 8 * f) : limb_pose_mirrored(C)
					return list(list(3, "ease", C + stand), list(3, "ease", D + stand))
				if ("butcher")
					var/list/C = side ? limb_pose(ra = 66, re = 0, la = 40, le = 20, lean = 24 * f) : limb_pose(ra = 40, re = -44, la = 30, le = -70, nod = 3)
					return list(list(3, "ease", C + stand), list(3, "ease", A + stand))
			return list(list(3.5, "ease", A + stand), list(1.5, "line", A + stand), list(3, "ease", B + stand), list(1, "line", B + stand))
		if ("press")
			// Straight arms, pushing from the shoulders, a hundred times a minute.
			return list(
				list(3, "in", (side ? limb_pose(ra = 38, la = 36, lean = 38 * f) : limb_pose(ra = 24, re = -46, la = 24, le = -46, nod = 3.5, squash = 0.05)) + kneel),
				list(3, "out", (side ? limb_pose(ra = 44, la = 42, lean = 28 * f) : limb_pose(ra = 26, re = -52, la = 26, le = -52, nod = 2)) + kneel))
		if ("load")
			return list(
				list(3, "ease", (side ? limb_pose(ra = 52, re = 40, la = 14, le = 30, lean = 3 * f, head = 6 * f) : limb_pose(ra = 34, re = -86, la = 24, le = 10, nod = 1.5, head = 4))),
				list(3, "out", (side ? limb_pose(ra = 52, re = 40, la = 60, le = 52, lean = 4 * f, head = 8 * f) : limb_pose(ra = 34, re = -86, la = 34, le = -108, nod = 2))),
				list(1, "in", (side ? limb_pose(ra = 56, re = 44, la = 64, le = 60, lean = 2 * f, head = 8 * f) : limb_pose(ra = 38, re = -92, la = 38, le = -120, nod = 2))))
		if ("drink", "eat")
			// Hand to the mouth, as in the acts "eat" and "sip"; a drinker leans back and takes longer over it.
			var/drinks = kind == "drink"
			var/list/up = side ? limb_pose(ra = 56, re = 116, la = 6, lean = (drinks ? -5 : 2) * f, head = (drinks ? -12 : 0) * f) : limb_pose(ra = -62, re = -116, la = 6, nod = drinks ? -0.6 : 0.6)
			var/list/down = side ? limb_pose(ra = 34, re = 72, la = 6) : limb_pose(ra = 4, re = -110, la = 6)
			if (drinks)
				up["tip"] = 50
			return list(list(3, "ease", up), list(drinks ? 7 : 3, "line", up), list(3, "ease", down), list(drinks ? 2 : 4, "line", down))
		if ("feed", "dress")
			return list(
				list(4, "ease", side ? limb_pose(ra = 88, re = 10, la = 80, le = 6, lean = 6 * f) : limb_pose(ra = 40, re = -100, la = 40, le = -84)),
				list(4, "ease", side ? limb_pose(ra = 66, re = 24, la = 90, le = 10, lean = 9 * f) : limb_pose(ra = 40, re = -84, la = 44, le = -112, nod = 1)))
		if ("pour")
			return list(
				list(4, "ease", side ? limb_pose(ra = 78, re = 24, la = 40, le = 30, lean = 5 * f) : limb_pose(ra = 60, re = -70, la = 28, le = -60, lean = -3, nod = 1)),
				list(8, "line", side ? limb_pose(ra = 82, la = 40, le = 30, lean = 8 * f) : limb_pose(ra = 74, re = -104, la = 28, le = -60, lean = -5, nod = 2)))
		if ("read")
			var/list/held = side ? limb_pose(ra = 40, re = 68, la = 38, le = 70, head = 10 * f) : limb_pose(ra = 26, re = -100, la = 26, le = -100, nod = 1.5)
			var/list/leaf = side ? limb_pose(ra = 40, re = 68, la = 56, le = 80, head = 10 * f) : limb_pose(ra = 26, re = -100, la = 40, le = -134, nod = 1.5)
			return list(list(3, "ease", held), list(16, "line", held), list(3, "ease", leaf))
		if ("write")
			return list(
				list(1.6, "ease", side ? limb_pose(ra = 54, re = 36, la = 40, le = 40, lean = 7 * f, head = 10 * f) : limb_pose(ra = 34, re = -84, la = 28, le = -88, nod = 2)),
				list(1.6, "ease", side ? limb_pose(ra = 62, re = 30, la = 40, le = 40, lean = 7 * f, head = 10 * f) : limb_pose(ra = 32, re = -100, la = 28, le = -88, nod = 2)))
		if ("kindle")
			return list(
				list(1.4, "in", (side ? limb_pose(ra = 40, re = 30, la = 52, le = 26, lean = 20 * f, head = 8 * f) : limb_pose(ra = 30, re = -66, la = 30, le = -84, nod = 3)) + kneel, "#ffb347"),
				list(1.8, "ease", (side ? limb_pose(ra = 56, re = 46, la = 52, le = 26, lean = 18 * f, head = 8 * f) : limb_pose(ra = 38, re = -112, la = 30, le = -84, nod = 3)) + kneel))
		if ("fish")
			return list(
				list(8, "ease", side ? limb_pose(ra = 70, re = 10, la = 56, le = 26, lean = -2 * f) : limb_pose(ra = 34, re = -76, la = 30, le = -88)),
				list(6, "ease", side ? limb_pose(ra = 78, re = 14, la = 60, le = 30, lean = -5 * f) : limb_pose(ra = 40, re = -90, la = 32, le = -92, nod = -0.5)))
		if ("pray")
			var/list/still = (side ? limb_pose(ra = 58, re = 74, la = 58, le = 74, lean = 6 * f, head = 14 * f) : limb_pose(ra = 34, re = -130, la = 34, le = -130, nod = 2.5)) + kneel
			var/list/lower = (side ? limb_pose(ra = 64, re = 60, la = 64, le = 60, lean = 24 * f, head = 16 * f) : limb_pose(ra = 32, re = -120, la = 32, le = -120, nod = 4, squash = 0.05)) + kneel
			return list(list(6, "ease", still), list(8, "line", still), list(6, "ease", lower))
		if ("lift")
			return list(
				list(4, "ease", (side ? limb_pose(ra = 34, re = 6, la = 32, le = 8, lean = 34 * f) : limb_pose(ra = 20, re = -36, la = 20, le = -36, nod = 3)) + kneel),
				list(4.5, "out", (side ? limb_pose(ra = 74, re = 30, la = 70, le = 34, lean = -8 * f) : limb_pose(ra = 34, re = -88, la = 34, le = -88)) + brace),
				list(2, "line", (side ? limb_pose(ra = 74, re = 30, la = 70, le = 34, lean = -8 * f) : limb_pose(ra = 34, re = -88, la = 34, le = -88)) + brace))
		if ("push")
			return list(
				list(4, "ease", (side ? limb_pose(ra = 84, re = 6, la = 78, le = 10, lean = 22 * f) : limb_pose(ra = 40, re = -100, la = 40, le = -100, nod = 2)) + brace),
				list(3, "ease", (side ? limb_pose(ra = 80, re = 26, la = 74, le = 30, lean = 14 * f) : limb_pose(ra = 34, re = -118, la = 34, le = -118, nod = 1)) + brace))
		if ("struggle")
			return list(
				list(2, "ease", (side ? limb_pose(ra = -20, re = 40, la = -26, le = 44, lean = 10 * f, head = -8 * f) : limb_pose(ra = 30, re = -40, la = 14, le = -30, lean = 9, hip = -2, head = -8)) + brace),
				list(2, "ease", (side ? limb_pose(ra = -34, re = 20, la = -30, le = 24, lean = -8 * f, head = 10 * f) : limb_pose(ra = 14, re = -30, la = 30, le = -40, lean = -9, hip = 2, head = 8)) + brace))
	return limb_act_moves(kind, facing, FALSE) || limb_work_motions("tinker", facing)
