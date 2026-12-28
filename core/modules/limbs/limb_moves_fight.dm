// Blows, blocks and hits taken, with the arm or leg that does it (limb_moves.dm says how they are written).

/// Returns the moves of a blow, a block or a hit taken.
/proc/limb_fight_moves(act)
	return limb_blows_finished(limb_blows_written(act), findtext(act, " both"))

/// Gives the moves of a blow what all blows have in common, and returns them. What goes "in" starts at the hips and ends at the hand, and what comes after it
/// comes to rest in that order. The shoulders turn after whichever hand is ahead, unless both hold the weapon, and no elbow bends backwards.
/proc/limb_blows_finished(list/moves, both)
	. = moves
	var/strikes = FALSE
	for (var/list/move in moves)
		if (move[2] == "in")
			strikes = TRUE
	var/list/seen = list()
	for (var/i = 1 to length(moves))
		var/list/move = moves[i]
		var/list/side = move[3]
		if (move[2] == "in")
			move[2] = "whip"
		else if (move[2] == "out" && i > 1)
			var/list/last = moves[i - 1]
			if (last[2] == "whip" && last[3] != side)
				move[2] = "follow"
		if (side in seen)
			continue
		seen += list(side)
		var/list/ahead = list()
		for (var/s in list("r", "l"))
			var/arm = side["[s]_arm"]
			// An arm thrown up behind is held out sideways, and bends the other way.
			if (side["[s]_elbow"] < 0 && arm > -60)
				arm += side["[s]_elbow"] * 0.4
				side["[s]_arm"] = arm
				side["[s]_elbow"] = 0
			ahead[s] = 4 * sin(arm) + 3.5 * sin(arm + side["[s]_elbow"])
		if (!strikes || both || side["twist"])
			continue
		var/turned = round(max(-22, min(22, 3.2 * (ahead["l"] - ahead["r"]))))
		for (var/n = 3 to move.len)
			var/list/P = move[n]
			P["twist"] = turned

/// Returns the moves of limb_fight_moves() as they are written.
/proc/limb_blows_written(act)
	switch (act)
		if ("slash")
			// The back foot stays where it is and the front one steps in. Hips, trunk, arm and blade go one after the other, and stop in that order.
			var/list/wind = limb_point(limb_feet(limb_pose(ra = 136, re = 34, la = 40, le = 24, hip = -1.6, lean = -8, head = 6), 0.6, 0, 3.2, 0, 2.8), 148)
			var/list/cut = limb_point(limb_feet(limb_pose(ra = 88, re = 4, la = -6, le = 26, hip = 2, lean = 7, head = -5), 1.2, 0, 6), 34)
			var/list/past = limb_point(limb_feet(limb_pose(ra = 34, re = 6, la = -34, le = 22, hip = 2.6, lean = 12, head = -9), 1.7, 0, 6), -52)
			var/list/back = limb_point(limb_feet(limb_pose(ra = 26, re = 40, la = 6, le = 14, hip = 0.3, lean = 3, head = -2), 0.7, 0, 2.8, 0, 2.2), 24)
			// From the front it is the same arm, held out over the shoulder and then drawn across the body.
			var/list/wind_f = limb_point(limb_feet_ahead(limb_arms_of(wind, 34, 14, limb_pose(hip = -1.4, lean = -7, head = 5)), 0, 0, 2.6), 142)
			var/list/cut_f = limb_point(limb_feet_ahead(limb_arms_of(cut, 8, 18, limb_pose(hip = 1.2, lean = 4, head = -3)), -0.6, 1.8), 24)
			var/list/past_f = limb_point(limb_feet_ahead(limb_arms_of(past, -34, 24, limb_pose(hip = 2, lean = 9, head = -6, nod = 0.6)), -0.6, 1.8), -70)
			var/list/back_f = limb_point(limb_feet_ahead(limb_arms_of(back, -6, 10, limb_pose(hip = 0.3, lean = 2, head = -1)), 0, 0.6, 1.8), 16)
			// Going away from the viewer it is swung from up at the side to across the far side, and the step goes up the screen.
			var/list/wind_n = wind_f.Copy()
			wind_n["r_angle"] = 56
			var/list/cut_n = limb_point(limb_feet_ahead(cut_f.Copy(), 0.6, -1.8), 14)
			var/list/past_n = limb_feet_ahead(past_f.Copy(), 0.6, -1.8)
			var/list/back_n = limb_feet_ahead(back_f.Copy(), 0, -0.6, 1.8)
			limb_twisted(28, wind, wind_f, wind_n)
			limb_twisted(-14, cut, cut_f, cut_n)
			limb_twisted(-32, past, past_f, past_n)
			limb_twisted(-6, back, back_f, back_n)
			return list(list(1, "out", wind, wind_f, wind_n), list(1, "whip", cut, cut_f, cut_n), list(1, "follow", past, past_f, past_n), list(2, "ease", back, back_f, back_n))
		if ("slash both")
			var/list/back = limb_point(limb_pose(ra = 128, re = 26, rl = 8, ll = -12, lean = -7, head = 4), 132)
			var/list/back_f = limb_point(limb_pose(ra = 118, re = 18, rl = 8, ll = 8, hip = -1, lean = -6), 125)
			var/list/cut = limb_point(limb_pose(ra = 88, re = 4, rl = 24, rk = -20, ll = -14, lk = -6, lean = 8, head = -4), 8)
			var/list/cut_f = limb_point(limb_pose(ra = 26, re = -44, rl = 10, rk = -12, ll = 10, lk = -12, hip = 1, lean = 5), -8)
			var/list/past = limb_point(limb_pose(ra = 34, re = 10, rl = 24, rk = -22, ll = -14, lk = -6, lean = 10, head = -5), -48)
			var/list/past_f = limb_point(limb_pose(ra = 18, re = -96, rl = 10, rk = -12, ll = 10, lk = -12, hip = 1.5, lean = 8), -72)
			limb_both_all(list(back, cut, past), list(back_f, cut_f, past_f))
			// Drawn back over the shoulder, the other hand across the chest.
			back_f["r_arm"] = 60
			back_f["r_elbow"] = 96
			back_f["l_arm"] = 30
			back_f["l_elbow"] = -146
			// Going away from the viewer it is swung from up at the side to across the far side.
			var/list/back_n = back_f.Copy()
			back_n["r_angle"] = 52
			var/list/cut_n = cut_f.Copy()
			cut_n["r_arm"] = 124
			cut_n["r_elbow"] = -10
			limb_both_behind(cut_n)
			return list(list(1, "out", back, back_f, back_n), list(1, "in", cut, cut_f, cut_n), list(1, "out", past, past_f), list(1, "line", past, past_f))
		if ("chop", "chop both", "tap")
			var/small = act == "tap"
			var/list/up = limb_point(limb_pose(ra = small ? 120 : 160, re = 14, rl = 6, ll = -10, lean = small ? -3 : -9, head = 5), 118)
			var/list/up_f = limb_point(limb_pose(ra = small ? 110 : 152, re = 8, lean = -3, nod = -0.5), 165)
			var/list/down = limb_point(limb_pose(ra = 74, re = 6, rl = 26, rk = -30, ll = -14, lk = -14, lean = small ? 5 : 13, head = -4), -14)
			var/list/down_f = limb_point(limb_pose(ra = 24, re = -40, rl = 14, rk = -24, ll = 14, lk = -24, lean = 2, nod = 1.5), 4)
			if (act == "chop both")
				for (var/list/P in list(up, down, up_f, down_f))
					limb_both_hands(P, P == up_f || P == down_f)
			else
				up["l_arm"] = 26
				down["l_arm"] = -24
				up_f["l_arm"] = 16
				down_f["l_arm"] = 26
			// Behind the back the weapon goes up the screen, not down it.
			var/list/up_n = up_f.Copy()
			up_n["r_angle"] = 24
			var/list/down_n = down_f.Copy()
			down_n["r_arm"] = 112
			down_n["r_elbow"] = -34
			if (act == "chop both")
				limb_both_behind(down_n)
			return list(list(1, "out", up, up_f, up_n), list(1, "in", down, down_f, down_n), list(1.5, "line", down, down_f, down_n))
		if ("thrust", "thrust both", "stab", "bayonet")
			var/list/drawn = limb_point(limb_pose(ra = -34, re = 104, la = 40, le = 40, rl = 14, rk = -18, ll = -18, lk = -10, lean = -4), 2)
			var/list/drawn_f = limb_point(limb_pose(ra = 34, re = -34, la = 24, le = -40, rl = 10, rk = -14, ll = 10, lk = -14, lean = -3), 8)
			var/list/home = limb_point(limb_pose(ra = 82, re = 8, la = -30, le = 20, rl = 34, rk = -30, ll = -24, lk = -4, lean = 11, head = -5), 0)
			var/list/home_f = limb_point(limb_pose(ra = 14, re = -22, la = 28, le = -20, rl = 14, rk = -22, ll = 12, lk = -20, lean = 2, nod = 1), 0)
			var/list/home_n = limb_point(limb_pose(ra = 150, re = -16, la = 28, le = -20, rl = 14, rk = -22, ll = 12, lk = -20, lean = 2, nod = -1), 0)
			if (act == "thrust both" || act == "bayonet")
				for (var/list/P in list(drawn, home, drawn_f, home_f, home_n))
					limb_both_hands(P, P != drawn && P != home)
				drawn["l_arm"] = 36
				drawn["l_elbow"] = 44
			else if (act == "stab")
				// Overhand and short.
				drawn = limb_point(limb_pose(ra = 122, re = 40, la = 40, le = 40, rl = 8, ll = -12, lean = -5), 30)
				home = limb_point(limb_pose(ra = 70, re = 20, la = -20, le = 20, rl = 26, rk = -24, ll = -16, lean = 11), -20)
			return list(list(1, "out", drawn, drawn_f), list(1, "in", home, home_f, home_n), list(1.5, "line", home, home_f, home_n))
		if ("butt")
			var/list/drawn = limb_point(limb_pose(ra = 20, re = 84, la = 60, le = 50, rl = 10, ll = -14, lean = -5), 40)
			var/list/drawn_f = limb_point(limb_pose(ra = 40, re = -70, la = 40, le = -70, lean = -5), 60)
			var/list/home = limb_point(limb_pose(ra = 86, re = 4, la = 70, le = 60, rl = 28, rk = -26, ll = -18, lean = 11), 96)
			var/list/home_f = limb_point(limb_pose(ra = 20, re = -30, la = 34, le = -80, rl = 12, rk = -20, ll = 12, lk = -20, lean = 5, nod = 1), 120)
			return list(list(1, "out", drawn, drawn_f), list(1, "in", home, home_f), list(1.5, "line", home, home_f))
		if ("jab")
			// A step in with the front foot. The shoulders turn behind the fist, the elbow opens last, and the fist stays out long enough to be seen before it springs back.
			var/list/wind = limb_feet(limb_pose(ra = -16, re = 112, la = 48, le = 78, hip = -1.4, lean = -5, head = 4), 0.7, 0, 3, 0, 2.6)
			var/list/hit = limb_feet(limb_pose(ra = 96, re = 0, la = 22, le = 104, hip = 2, lean = 9, head = -7), 1.1, 0, 5.5)
			var/list/off = limb_feet(limb_pose(ra = 84, re = 26, la = 30, le = 98, hip = 1.7, lean = 7, head = -5), 1, 0, 5.5)
			var/list/guard = limb_feet(limb_pose(ra = 34, re = 100, la = 48, le = 84, hip = 0.2, lean = 2, head = -1), 0.6, 0, 2.6, 0, 2.2)
			// From the front it is the same arm: the elbows by the ribs, the fists up, and the blow goes to the middle.
			var/list/wind_f = limb_feet_ahead(limb_arms_of(wind, 8, 8, limb_pose(hip = -1.2, lean = -4, head = 3)), 0, 0, 2.4)
			var/list/hit_f = limb_feet_ahead(limb_arms_of(hit, -34, 8, limb_pose(hip = 1.4, lean = 5, head = -4, nod = 1)), -0.6, 1.7)
			var/list/off_f = limb_feet_ahead(limb_arms_of(off, -20, 8, limb_pose(hip = 1.2, lean = 4, head = -3, nod = 0.6)), -0.6, 1.7)
			var/list/guard_f = limb_feet_ahead(limb_arms_of(guard, 8, 8, limb_pose(hip = 0.2, lean = 1)), 0, 0.6, 1.8)
			// Going away it passes beside the head.
			var/list/hit_n = limb_feet_ahead(limb_arms_of(hit, 6, 8, limb_pose(hip = 1.4, lean = 6, head = -4)), 0.6, -1.7)
			var/list/off_n = limb_feet_ahead(limb_arms_of(off, 6, 8, limb_pose(hip = 1.2, lean = 4, head = -3)), 0.6, -1.7)
			var/list/guard_n = limb_feet_ahead(guard_f.Copy(), 0, -0.6, 1.8)
			// An arm thrown out straight is drawn a little longer, or it barely clears the face.
			hit["r_ashort"] = -2
			hit_f["r_ashort"] = -2.5
			hit_n["r_ashort"] = -2
			limb_twisted(24, wind, wind_f)
			limb_twisted(-34, hit, hit_f, hit_n)
			limb_twisted(-24, off, off_f, off_n)
			limb_twisted(4, guard, guard_f, guard_n)
			return list(list(1, "out", wind, wind_f), list(1, "whip", hit, hit_f, hit_n), list(1, "in", off, off_f, off_n), list(2, "out", guard, guard_f, guard_n))
		if ("kick", "stomp")
			var/list/cocked = limb_pose(ra = 40, re = 70, la = -20, le = 50, rl = 74, rk = -88, ll = -4, lk = -8, lean = -8, head = 6)
			// From the front the knee comes up at the viewer, then the boot does.
			var/list/cocked_f = limb_pose(ra = 34, re = -60, la = 40, le = -40, rl = 4, hip = 1, lean = 3)
			var/list/out = limb_pose(ra = -26, re = 50, la = 52, le = 40, rl = 92, rk = -4, ll = -10, lk = -8, lean = -18, head = 14)
			var/list/out_f = limb_pose(ra = 48, re = -40, la = 52, le = -30, rl = 6, hip = 1.5, lean = 5, nod = -1)
			if (act == "stomp")
				out = limb_pose(ra = 20, re = 50, la = -20, le = 50, rl = 34, rk = -28, ll = -4, lk = -14, lean = 8, nod = 1)
				out_f = limb_pose(ra = 44, re = -40, la = 44, le = -40, rl = 10, rk = -6, ll = 8, lk = -14, lean = 3, nod = 2)
			else
				out_f["r_lift"] = 8
				out_f["r_short"] = -3
			cocked_f["r_lift"] = 4
			// Seen from behind it goes away and gets smaller.
			var/list/out_n = out_f.Copy()
			if (act == "kick")
				out_n["r_lift"] = 1.5
				out_n["r_short"] = 4
			for (var/list/P in list(cocked, cocked_f, out, out_f, out_n))
				P["steady"] = 1
			return list(list(1, "out", cocked, cocked_f), list(1, "in", out, out_f, out_n), list(1.5, "line", out, out_f, out_n), list(1.5, "ease", cocked, cocked_f))
		if ("shove", "reach", "touch")
			var/list/back = limb_pose(ra = 24, re = 100, la = 30, le = 96, rl = 10, rk = -14, ll = -12, lk = -8, lean = -5)
			var/list/back_f = limb_pose(ra = 34, re = -110, la = 34, le = -110, nod = 0.5)
			var/list/out = limb_pose(ra = 90, re = 4, la = 84, le = 6, rl = 28, rk = -28, ll = -22, lk = -6, lean = 12, head = -4)
			// Arms held out at the viewer are short, with the hands before the chest.
			var/list/out_f = limb_pose(ra = 44, re = -70, la = 44, le = -70, rl = 14, rk = -24, ll = 10, lk = -18, nod = 1.5)
			out_f["r_ashort"] = 4
			out_f["l_ashort"] = 4
			var/list/out_n = limb_pose(ra = 156, re = -6, la = 156, le = -6, rl = 14, rk = -24, ll = 10, lk = -18, nod = -0.5)
			if (act == "touch")
				out = limb_pose(ra = 78, re = 8, lean = 5)
				out_f = limb_pose(ra = 44, re = -70, nod = 0.5)
				out_f["r_ashort"] = 4
				out_n = limb_pose(ra = 140, re = -10, nod = -0.5)
				back = limb_pose(ra = 30, re = 50)
				back_f = limb_pose(ra = 24, re = -60)
			else if (act == "reach")
				out["r_elbow"] = 34
				out["l_elbow"] = 40
			else
				for (var/list/P in list(out, out_n))
					P["r_ashort"] = -3
					P["l_ashort"] = -3
			return list(list(1, "out", back, back_f), list(1, "in", out, out_f, out_n), list(2, "line", out, out_f, out_n))
		if ("bite")
			var/list/back = limb_pose(ra = 60, re = 40, la = 56, le = 44, lean = -8, head = -14, nod = -1)
			var/list/back_f = limb_pose(ra = 40, re = -50, la = 40, le = -50, nod = -2)
			var/list/snap = limb_pose(ra = 74, re = 30, la = 70, le = 34, rl = 20, rk = -22, ll = -16, lean = 16, head = 18, nod = 1)
			var/list/snap_f = limb_pose(ra = 26, re = -30, la = 26, le = -30, rl = 10, rk = -18, ll = 10, lk = -18, nod = 3)
			return list(list(1, "out", back, back_f), list(1, "in", snap, snap_f), list(1.5, "line", snap, snap_f))
		if ("tackle")
			var/list/dive = limb_pose(ra = 96, re = 6, la = 104, le = 4, rl = -30, rk = -20, ll = 30, lk = -60, lean = 34, head = -14)
			var/list/dive_f = limb_pose(ra = 60, re = -10, la = 60, le = -10, rl = 18, rk = -40, ll = 8, lk = -30, nod = 3)
			var/list/dive_n = limb_pose(ra = 150, re = -10, la = 150, le = -10, rl = 18, rk = -40, ll = 8, lk = -30, nod = -1)
			return list(list(1, "in", dive, dive_f, dive_n), list(4, "line", dive, dive_f, dive_n))
		if ("shield bash", "shield up")
			var/up = act == "shield up"
			var/list/back = limb_pose(ra = 30, re = 90, la = -10, le = 60, rl = 10, rk = -14, ll = -14, lk = -8, lean = -4)
			var/list/back_f = limb_pose(ra = 24, re = -80, la = 20, le = -40)
			var/list/out = limb_pose(ra = up ? 74 : 86, re = up ? 50 : 10, la = -24, le = 60, rl = 22, rk = -30, ll = -20, lk = -16, lean = up ? -6 : 12, head = up ? 6 : -3)
			var/list/out_f = limb_pose(ra = 34, re = -100, la = 30, le = -20, rl = 12, rk = -22, ll = 12, lk = -22, nod = 1.5)
			if (up)
				return list(list(1, "out", out, out_f), list(2, "line", out, out_f))
			out_f["r_ashort"] = -1
			return list(list(1, "out", back, back_f), list(1, "in", out, out_f), list(1.5, "line", out, out_f))
		if ("parry", "forearm")
			var/list/up = limb_pose(ra = 84, re = 40, la = -14, le = 50, rl = 16, rk = -20, ll = -22, lk = -14, lean = -8, head = 4)
			var/list/up_f = limb_pose(ra = 60, re = -96, la = 30, le = -30, rl = 10, rk = -18, ll = 12, lk = -18, lean = 4, nod = 0.5)
			if (act == "parry")
				limb_point(up, 78)
				limb_point(up_f, -110)
			var/list/up_n = up_f.Copy()
			up_n["r_angle"] = -70
			return list(list(1, "out", up, up_f, up_n), list(2, "line", up, up_f, up_n))
		if ("slip")
			var/list/P = limb_pose(ra = 40, re = 100, la = 46, le = 90, rl = 14, rk = -34, ll = -14, lk = -26, lean = -14, head = -6, nod = 1)
			var/list/P_f = limb_pose(ra = 28, re = -116, la = 28, le = -116, rl = 18, rk = -34, ll = 4, lk = -20, hip = 3, lean = 14, head = -8)
			return list(list(1, "out", P, P_f), list(1.5, "line", P, P_f))
		if ("sprawl")
			var/list/P = limb_pose(ra = 74, re = 14, la = 70, le = 18, rl = -32, rk = -30, ll = 34, lk = -64, lean = 22, head = -12)
			var/list/P_f = limb_pose(ra = 44, re = -30, la = 44, le = -30, rl = 34, rk = -50, ll = 34, lk = -50, nod = 2)
			return list(list(1, "out", P, P_f), list(2, "line", P, P_f))
		if ("hit front")
			var/list/P = limb_pose(ra = 40, re = -10, la = 26, le = 10, rl = 10, rk = -14, ll = -10, lk = -10, lean = -9, head = -20)
			var/list/P_f = limb_pose(ra = 40, re = 20, la = 18, le = -10, rl = 6, rk = -14, ll = 10, lk = -12, hip = 1.5, lean = 8, head = 16)
			return list(list(1, "out", P, P_f), list(1, "line", P, P_f))
		if ("hit back")
			var/list/P = limb_pose(ra = -36, re = 20, la = -20, le = 20, rl = 14, rk = -20, ll = -10, lk = -16, lean = 11, head = -22)
			return list(list(1, "out", P, P), list(1, "line", P, P))
		if ("grip")
			// Holding on to someone.
			var/list/P = limb_pose(ra = 80, re = 16, la = 74, le = 20, rl = 14, rk = -16, ll = -14, lk = -8, lean = 6)
			var/list/P_f = limb_pose(ra = 40, re = -84, la = 40, le = -84, rl = 8, rk = -12, ll = 8, lk = -12, nod = 1)
			P_f["r_ashort"] = 3
			P_f["l_ashort"] = 3
			var/list/P_n = limb_pose(ra = 146, re = -14, la = 146, le = -14, rl = 8, rk = -12, ll = 8, lk = -12)
			return list(list(2, "out", P, P_f, P_n))
		if ("shoulder")
			// Someone slung over the shoulders, an arm and a leg held in front.
			var/list/P = limb_pose(ra = 62, re = 104, la = 48, le = 112, rl = 8, rk = -12, ll = -8, lk = -8, lean = 9, head = -5)
			var/list/P_f = limb_pose(ra = 56, re = 112, la = 56, le = 112, rl = 8, rk = -12, ll = 8, lk = -12, nod = 1)
			return list(list(3, "out", P, P_f))
		if ("choke")
			var/list/P = limb_pose(ra = 98, re = 14, la = 92, le = 18, rl = 18, rk = -20, ll = -18, lk = -8, lean = 8, head = -4)
			var/list/P_f = limb_pose(ra = 64, re = -140, la = 64, le = -140, rl = 10, rk = -16, ll = 10, lk = -16, nod = 1)
			P_f["r_ashort"] = 2
			P_f["l_ashort"] = 2
			var/list/P_n = limb_pose(ra = 158, re = -10, la = 158, le = -10, rl = 10, rk = -16, ll = 10, lk = -16)
			return list(list(2, "out", P, P_f, P_n))
	return limb_weapon_moves(act)

/// Puts the feet of a pose seen side on so many pixels ahead of where somebody stands, and off the ground, with the hips low pixels lower. The legs' joints follow from that, for a leg of 11 pixels.
/// A foot that is 0 ahead in every pose stays where it is, whatever the length of the leg and wherever the hips go.
/proc/limb_feet(list/P, low, r_ahead, l_ahead, r_up = 0, l_up = 0)
	for (var/s in list("r", "l"))
		var/ahead = s == "r" ? r_ahead : l_ahead
		var/down = 11 - low - (s == "r" ? r_up : l_up)
		var/far = min(10.99, sqrt(ahead * ahead + down * down))
		P["[s]_leg"] = arctan(down, ahead) + arccos((far * far - 11) / (10 * far)) // a thigh of 5 and a shin of 6
		P["[s]_knee"] = arccos((61 - far * far) / 60) - 180
	return P

/// Puts the feet of a pose seen from the front so many pixels down the screen, which is nearer the viewer, with the left knee picked up by l_lift.
/proc/limb_feet_ahead(list/P, r_near, l_near, l_lift = 0)
	P["steady"] = 2
	P["r_short"] = -r_near
	P["l_short"] = -l_near
	P["l_lift"] = l_lift
	return P

/// Gives a pose seen from the front the arms of the same moment side on, each held so many degrees out from the body, or minus across it, and returns it.
/proc/limb_arms_of(list/side, r_out, l_out, list/P)
	P["r_arm"] = r_out
	P["l_arm"] = l_out
	for (var/s in list("r", "l"))
		P["[s]_ahead"] = side["[s]_arm"]
		P["[s]_bend"] = side["[s]_elbow"]
	return P

/// Turns the shoulders of some poses against the hips.
/proc/limb_twisted(degrees)
	for (var/i = 2 to args.len)
		var/list/P = args[i]
		P["twist"] = degrees

/// Returns the moves of a blow that only one kind of weapon strikes. With " both" behind its name both hands strike it.
/proc/limb_weapon_moves(act)
	var/both = findtext(act, " both")
	switch (both ? copytext(act, 1, both) : act)
		if ("great cut")
			// A great sword: wheeled round over the head and on past the knee, with the whole body behind it.
			var/list/back = limb_point(limb_pose(ra = 134, re = 58, la = 30, rl = 4, rk = -8, ll = -20, lk = -14, lean = -14, head = 8), 196)
			var/list/back_f = limb_point(limb_pose(ra = 128, re = 20, la = 30, rl = 12, rk = -14, ll = 8, hip = -2, lean = -10, head = 4), 100)
			var/list/over = limb_point(limb_pose(ra = 150, re = 20, la = 10, rl = 16, rk = -16, ll = -18, lk = -6, lean = -2), 100)
			var/list/over_f = limb_point(limb_pose(ra = 120, re = 16, la = 24, rl = 10, rk = -12, ll = 10, lk = -12, lean = -2), 176)
			var/list/cut = limb_point(limb_pose(ra = 80, re = 2, la = -30, rl = 36, rk = -32, ll = -26, lk = -4, lean = 13, head = -5), -4)
			var/list/cut_f = limb_point(limb_pose(ra = 26, re = -50, la = 34, rl = 12, rk = -22, ll = 14, lk = -20, hip = 1, lean = 6, nod = 1), -36)
			var/list/past = limb_point(limb_pose(ra = 22, re = -8, la = -40, rl = 36, rk = -40, ll = -26, lk = -10, lean = 20, head = -9), -96)
			var/list/past_f = limb_point(limb_pose(ra = 16, re = -100, la = 40, rl = 12, rk = -24, ll = 16, lk = -26, hip = 3, lean = 13, nod = 1.5), -104)
			if (both)
				limb_both_all(list(back, over, cut, past), list(back_f, over_f, cut_f, past_f))
			return list(list(1.2, "out", back, back_f, limb_seen_behind(back_f, 130, 20, 80, both)), list(0.7, "in", over, over_f, limb_seen_behind(over_f, 150, 10, 10, both)),
				list(0.7, "line", cut, cut_f, limb_seen_behind(cut_f, 118, -20, -36, both)), list(1, "out", past, past_f, limb_seen_behind(past_f, 60, -70, -100, both)), list(1.5, "line", past, past_f, limb_seen_behind(past_f, 60, -70, -100, both)))
		if ("lunge")
			// A rapier: the point runs out straight ahead, the front knee deep and the free hand thrown up behind.
			var/list/guard = limb_point(limb_pose(ra = 26, re = 66, la = -104, le = -62, rl = 14, rk = -26, ll = -14, lk = -24, lean = -4), 6)
			var/list/guard_f = limb_point(limb_feet_ahead(limb_pose(ra = 30, re = -40, la = 96, le = 66), 0.7, -0.7), 14)
			var/list/out = limb_point(limb_pose(ra = 92, re = 0, la = -78, le = 14, rl = 58, rk = -56, ll = -46, lk = 0, lean = 13, head = -6), 0)
			// Towards the viewer the front foot comes down the screen and the back one stays up it, with the whole body lower.
			var/list/out_f = limb_point(limb_feet_ahead(limb_pose(ra = 20, re = -28, la = 84, le = 6, hop = -1.8, lean = -3, nod = 1.4), 0.4, -3.2), 0)
			out["r_ashort"] = -3
			var/list/guard_n = limb_feet_ahead(guard_f.Copy(), -0.7, 0.7)
			var/list/out_n = limb_feet_ahead(limb_seen_behind(out_f, 156, -10, 0), -4, -0.4)
			return list(list(1, "out", guard, guard_f, guard_n), list(0.8, "in", out, out_f, out_n), list(1.2, "line", out, out_f, out_n), list(1.2, "ease", guard, guard_f, guard_n))
		if ("cleave")
			// A battle axe: from behind the shoulder down across the body, the knees giving with it.
			var/list/up = limb_point(limb_pose(ra = 158, re = 50, la = 34, rl = 6, rk = -6, ll = -18, lk = -8, lean = -15, head = 8), 150)
			var/list/up_f = limb_point(limb_pose(ra = 132, re = 30, la = 20, rl = 10, rk = -10, ll = 6, hip = -1.5, lean = -10, head = 5), 142)
			var/list/down = limb_point(limb_pose(ra = 66, re = 4, la = -34, rl = 34, rk = -46, ll = -22, lk = -20, lean = 20, head = -8), -28)
			var/list/down_f = limb_point(limb_pose(ra = 24, re = -58, la = 34, rl = 14, rk = -36, ll = 16, lk = -34, hip = 1.5, lean = 10, nod = 2), -30)
			var/list/past = limb_point(limb_pose(ra = 40, re = 2, la = -40, rl = 34, rk = -54, ll = -22, lk = -30, lean = 26, head = -11), -62)
			var/list/past_f = limb_point(limb_pose(ra = 18, re = -80, la = 38, rl = 14, rk = -42, ll = 18, lk = -40, hip = 2.5, lean = 14, nod = 2.5), -58)
			if (both)
				limb_both_all(list(up, down, past), list(up_f, down_f, past_f))
			var/list/past_n = limb_seen_behind(past_f, 74, -56, -56, both)
			return list(list(1.2, "out", up, up_f, limb_seen_behind(up_f, 140, 20, 34, both)), list(1, "in", down, down_f, limb_seen_behind(down_f, 104, -34, -28, both)), list(0.6, "out", past, past_f, past_n), list(1.5, "line", past, past_f, past_n))
		if ("smash")
			// A war hammer: lifted straight overhead onto the toes, dropped with all the weight, and it bounces.
			var/list/up = limb_point(limb_pose(ra = 174, re = 6, la = 30, rl = 4, ll = -6, lean = -5, head = 10, hop = 2), 98)
			var/list/up_f = limb_point(limb_pose(ra = 150, re = 14, la = 24, nod = -1.5, hop = 2), 178)
			var/list/down = limb_point(limb_pose(ra = 50, re = 0, la = -30, rl = 30, rk = -62, ll = -8, lk = -52, lean = 24, head = -10), -34)
			var/list/down_f = limb_point(limb_pose(ra = 24, re = -44, la = 30, rl = 18, rk = -56, ll = 18, lk = -56, nod = 3), 0)
			var/list/bounce = limb_point(limb_pose(ra = 74, re = 10, la = -20, rl = 26, rk = -46, ll = -8, lk = -36, lean = 14, head = -6), -4)
			var/list/bounce_f = limb_point(limb_pose(ra = 30, re = -54, la = 30, rl = 14, rk = -40, ll = 14, lk = -40, nod = 2), 20)
			if (both)
				limb_both_all(list(up, down, bounce), list(up_f, down_f, bounce_f))
			var/list/down_n = limb_seen_behind(down_f, 100, -36, 0, both)
			return list(list(1.5, "out", up, up_f, limb_seen_behind(up_f, 156, 10, 8, both)), list(0.8, "in", down, down_f, down_n), list(0.7, "out", bounce, bounce_f, limb_seen_behind(bounce_f, 116, -30, 14, both)), list(0.8, "in", down, down_f, down_n), list(1, "line", down, down_f, down_n))
		if ("bash")
			// A mace or a club: cocked beside the ear, round at the height of the head, and it springs back.
			var/list/back = limb_point(limb_pose(ra = 96, re = 92, la = 34, le = 30, rl = 10, rk = -12, ll = -14, lk = -6, lean = -7, head = 4), 128)
			var/list/back_f = limb_point(limb_pose(ra = 84, re = 78, la = 26, le = -50, rl = 9, rk = -10, ll = 7, hip = -1.5, lean = -6), 132)
			var/list/hit = limb_point(limb_pose(ra = 100, re = 4, la = -26, le = 30, rl = 26, rk = -24, ll = -18, lk = -4, lean = 9, head = -4), 26)
			var/list/hit_f = limb_point(limb_pose(ra = 48, re = -80, la = 30, le = -30, rl = 11, rk = -16, ll = 11, lk = -14, hip = 1.5, lean = 7, nod = 1), -62)
			var/list/off = limb_point(limb_pose(ra = 84, re = 50, la = -10, le = 40, rl = 22, rk = -22, ll = -16, lk = -4, lean = 2), 84)
			var/list/off_f = limb_point(limb_pose(ra = 50, re = -30, la = 28, le = -40, rl = 10, rk = -14, ll = 10, lk = -12, lean = 1), 60)
			if (both)
				limb_both_all(list(back, hit, off), list(back_f, hit_f, off_f))
			return list(list(1, "out", back, back_f, limb_seen_behind(back_f, 110, 50, 50, both)), list(0.7, "in", hit, hit_f, limb_seen_behind(hit_f, 122, -40, -50, both)), list(0.8, "out", off, off_f, limb_seen_behind(off_f, 110, 0, 40, both)), list(1.2, "line", off, off_f, limb_seen_behind(off_f, 110, 0, 40, both)))
		if ("rap")
			// A baton: two short knocks from the wrist.
			var/list/up = limb_point(limb_pose(ra = 76, re = 62, la = 24, le = 40, rl = 10, rk = -12, ll = -12, lk = -6, lean = -2), 104)
			var/list/up_f = limb_point(limb_pose(ra = 50, re = -14, la = 22, le = -40), 150)
			var/list/hit = limb_point(limb_pose(ra = 82, re = 14, la = 14, le = 40, rl = 20, rk = -20, ll = -14, lk = -6, lean = 7, head = -3), -4)
			var/list/hit_f = limb_point(limb_pose(ra = 34, re = -54, la = 24, le = -40, rl = 10, rk = -14, ll = 8, lk = -10, nod = 1), 6)
			if (both)
				limb_both_all(list(up, hit), list(up_f, hit_f))
			var/list/up_n = limb_seen_behind(up_f, 112, 16, 40, both)
			var/list/hit_n = limb_seen_behind(hit_f, 128, -26, 0, both)
			return list(list(0.8, "out", up, up_f, up_n), list(0.6, "in", hit, hit_f, hit_n), list(0.7, "out", up, up_f, up_n), list(0.6, "in", hit, hit_f, hit_n), list(1, "line", hit, hit_f, hit_n))
		if ("flail")
			// A flail: once round over the head to give the ball its swing, then down.
			var/list/round = list()
			var/i = 0
			for (var/angle in list(100, 340, 220, 100))
				var/list/P = limb_point(limb_pose(ra = 150 + 10 * sin(angle), re = 24 + 14 * cos(angle), la = 30, le = 30, rl = 8, rk = -10, ll = -14, lk = -6, lean = -5 + 4 * cos(angle), head = 4), angle)
				var/list/P_f = limb_point(limb_pose(ra = 134, re = 24 + 12 * cos(angle), la = 26, le = -30, rl = 8, rk = -8, ll = 8, lk = -8, lean = 4 * cos(angle)), angle + 78)
				if (both)
					limb_both_all(list(P), list(P_f))
				round += list(list(i++ ? 0.6 : 0.8, "line", P, P_f, limb_seen_behind(P_f, 140, P_f["r_elbow"], angle - 88, both)))
			var/list/down = limb_point(limb_pose(ra = 84, re = 2, la = -30, le = 20, rl = 30, rk = -32, ll = -20, lk = -8, lean = 15, head = -6), -30)
			var/list/down_f = limb_point(limb_pose(ra = 30, re = -48, la = 32, le = -20, rl = 12, rk = -24, ll = 12, lk = -24, hip = 1, lean = 5, nod = 2), -16)
			if (both)
				limb_both_all(list(down), list(down_f))
			var/list/down_n = limb_seen_behind(down_f, 128, -8, 8, both)
			return round + list(list(0.8, "in", down, down_f, down_n), list(1.4, "line", down, down_f, down_n))
		if ("hook")
			// A halberd: brought down at arm's length, then dragged home by its hook.
			var/list/up = limb_point(limb_pose(ra = 132, re = 24, la = 30, rl = 8, rk = -10, ll = -16, lk = -6, lean = -8, head = 5), 84)
			var/list/up_f = limb_point(limb_pose(ra = 124, re = 10, la = 24, lean = -3, nod = -0.5), 168)
			var/list/down = limb_point(limb_pose(ra = 90, re = 0, la = -24, rl = 34, rk = -34, ll = -24, lk = -4, lean = 15, head = -6), -12)
			var/list/down_f = limb_point(limb_pose(ra = 22, re = -34, la = 28, rl = 14, rk = -28, ll = 12, lk = -26, lean = 2, nod = 2), 0)
			var/list/drag = limb_point(limb_pose(ra = -4, re = 78, la = 20, rl = 30, rk = -14, ll = -26, lk = -40, lean = -16, head = 8), -10)
			var/list/drag_f = limb_point(limb_pose(ra = 40, re = -92, la = 40, rl = 12, rk = -12, ll = 12, lk = -30, hip = -1, lean = -6, nod = -1), 14)
			if (both)
				limb_both_all(list(up, down, drag), list(up_f, down_f, drag_f))
				drag["l_arm"] = 40
				drag["l_elbow"] = 34
			var/list/drag_n = limb_seen_behind(drag_f, 40, -80, 8, both)
			return list(list(1, "out", up, up_f, limb_seen_behind(up_f, 150, 6, 14, both)), list(0.8, "in", down, down_f, limb_seen_behind(down_f, 128, -20, 0, both)), list(0.5, "line", down, down_f, limb_seen_behind(down_f, 128, -20, 0, both)), list(1.2, "in", drag, drag_f, drag_n), list(1, "line", drag, drag_f, drag_n))
		if ("rising cut")
			// A curved blade, or one on a pole: up from the far hip and out over the shoulder.
			var/list/low = limb_point(limb_pose(ra = 8, re = 34, la = 10, le = 20, rl = 16, rk = -30, ll = -12, lk = -24, lean = 14, head = -7), -96)
			var/list/low_f = limb_point(limb_pose(ra = 14, re = -104, la = 26, le = -20, rl = 9, rk = -24, ll = 13, lk = -24, hip = 2, lean = 10, nod = 1.5), -76)
			var/list/cut = limb_point(limb_pose(ra = 78, re = 6, la = -20, le = 20, rl = 26, rk = -24, ll = -18, lk = -6, lean = 4), 4)
			var/list/cut_f = limb_point(limb_pose(ra = 34, re = -44, la = 30, le = -20, rl = 11, rk = -14, ll = 10, lk = -12, lean = 1), 20)
			var/list/high = limb_point(limb_pose(ra = 134, re = 6, la = -36, le = 20, rl = 26, rk = -14, ll = -18, lean = -8, head = 5), 84)
			var/list/high_f = limb_point(limb_pose(ra = 116, re = 6, la = 40, le = -10, rl = 12, rk = -10, ll = 8, hip = -1.5, lean = -8, nod = -1), 132)
			if (both)
				limb_both_all(list(low, cut, high), list(low_f, cut_f, high_f))
			var/list/high_n = limb_seen_behind(high_f, 126, 6, 46, both)
			return list(list(1, "out", low, low_f, limb_seen_behind(low_f, 26, -90, -110, both)), list(0.6, "in", cut, cut_f, limb_seen_behind(cut_f, 96, -40, -20, both)), list(0.6, "out", high, high_f, high_n), list(1.4, "line", high, high_f, high_n))
		if ("mow")
			// A scythe: bent low, round from behind the hip to across the shins.
			var/list/back = limb_point(limb_pose(ra = -36, re = 20, la = 20, le = 10, rl = 18, rk = -36, ll = -20, lk = -30, lean = 12, head = -6), -152)
			var/list/back_f = limb_point(limb_pose(ra = 58, re = -6, la = 24, le = -40, rl = 18, rk = -28, ll = 14, lk = -28, hip = -2.5, lean = -10, nod = 1), 74)
			var/list/cut = limb_point(limb_pose(ra = 40, re = 6, la = 20, le = 10, rl = 28, rk = -40, ll = -22, lk = -26, lean = 22, head = -10), -34)
			var/list/cut_f = limb_point(limb_pose(ra = 24, re = -40, la = 30, le = -40, rl = 16, rk = -32, ll = 16, lk = -32, nod = 2.5), 0)
			var/list/past = limb_point(limb_pose(ra = 52, re = 20, la = 30, le = 20, rl = 28, rk = -36, ll = -22, lk = -22, lean = 18, head = -8), -14)
			var/list/past_f = limb_point(limb_pose(ra = 14, re = -90, la = 50, le = -30, rl = 14, rk = -28, ll = 18, lk = -28, hip = 3, lean = 12, nod = 2), -78)
			if (both)
				limb_both_all(list(back, cut, past), list(cut_f))
				back_f["l_elbow"] = -110
				past_f["l_elbow"] = -20
			var/list/past_n = limb_seen_behind(past_f, 40, -80, -84, both)
			return list(list(1.2, "out", back, back_f, limb_seen_behind(back_f, 60, 0, 90, both)), list(0.8, "in", cut, cut_f, limb_seen_behind(cut_f, 84, -30, 0, both)), list(0.6, "out", past, past_f, past_n), list(1.3, "line", past, past_f, past_n))
		if ("staff")
			// A staff: one end, then the other.
			var/list/up = limb_point(limb_pose(ra = 108, re = 40, la = 40, le = 40, rl = 8, rk = -10, ll = -14, lk = -6, lean = -5, head = 3), 92)
			var/list/up_f = limb_point(limb_pose(ra = 70, re = 0, la = 30, le = -40, lean = -4), 150)
			var/list/one = limb_point(limb_pose(ra = 82, re = 10, la = 20, le = 40, rl = 24, rk = -24, ll = -18, lk = -4, lean = 9, head = -4), 6)
			var/list/one_f = limb_point(limb_pose(ra = 34, re = -60, la = 34, le = -60, rl = 11, rk = -16, ll = 10, lk = -14, hip = 1, lean = 4, nod = 1), -10)
			var/list/turned = limb_point(limb_pose(ra = 70, re = 46, la = 50, le = 40, rl = 20, rk = -18, ll = -18, lk = -8, lean = -2), 98)
			var/list/turned_f = limb_point(limb_pose(ra = 40, re = -84, la = 40, le = -84, rl = 10, rk = -12, ll = 10, lk = -12), 84)
			var/list/other = limb_point(limb_pose(ra = 74, re = 26, la = 80, le = 10, rl = 28, rk = -28, ll = -20, lk = -4, lean = 11, head = -5), 176)
			var/list/other_f = limb_point(limb_pose(ra = 40, re = -70, la = 34, le = -50, rl = 10, rk = -16, ll = 12, lk = -18, hip = -1, lean = -4, nod = 1.5), 172)
			if (both)
				limb_both_all(list(up, one, turned, other), list(up_f, one_f, turned_f, other_f))
			var/list/other_n = limb_seen_behind(other_f, 104, -40, 172, both)
			return list(list(0.8, "out", up, up_f, limb_seen_behind(up_f, 110, 10, 40, both)), list(0.7, "in", one, one_f, limb_seen_behind(one_f, 118, -34, -10, both)), list(0.7, "line", turned, turned_f, limb_seen_behind(turned_f, 60, -80, 84, both)), list(0.7, "in", other, other_f, other_n), list(1.2, "line", other, other_f, other_n))
		if ("overhand")
			// A spear in one hand: held level over the shoulder and driven down over a shield.
			var/list/back = limb_point(limb_pose(ra = 118, re = 78, la = 50, le = 60, rl = 12, rk = -16, ll = -16, lk = -8, lean = -7, head = 3), 2)
			var/list/back_f = limb_point(limb_pose(ra = 108, re = 70, la = 28, le = -70, rl = 9, rk = -10, ll = 9, lk = -10, hip = -1, lean = -4), 12)
			var/list/out = limb_point(limb_pose(ra = 116, re = -6, la = 40, le = 70, rl = 32, rk = -28, ll = -24, lk = -2, lean = 12, head = -5), -14)
			var/list/out_f = limb_point(limb_pose(ra = 92, re = -70, la = 28, le = -80, rl = 12, rk = -20, ll = 12, lk = -18, lean = 3, nod = 1.5), 0)
			out["r_ashort"] = -2
			var/list/out_n = limb_seen_behind(out_f, 160, -14, 0)
			return list(list(1, "out", back, back_f, limb_seen_behind(back_f, 120, 50, 8)), list(0.7, "in", out, out_f, out_n), list(1, "line", out, out_f, out_n), list(1, "ease", back, back_f, limb_seen_behind(back_f, 120, 50, 8)))
		if ("spike")
			// A pick: swung in overhead, stuck, and wrenched out again.
			var/list/up = limb_point(limb_pose(ra = 164, re = 24, la = 26, rl = 6, ll = -12, lean = -10, head = 6), 122)
			var/list/up_f = limb_point(limb_pose(ra = 144, re = 12, la = 20, lean = -3, nod = -1), 172)
			var/list/in_it = limb_point(limb_pose(ra = 72, re = 0, la = -24, rl = 28, rk = -36, ll = -16, lk = -20, lean = 16, head = -6), -18)
			var/list/in_f = limb_point(limb_pose(ra = 24, re = -44, la = 28, rl = 14, rk = -30, ll = 14, lk = -30, lean = 2, nod = 2), 2)
			var/list/loose = limb_point(limb_pose(ra = 40, re = 50, la = 10, rl = 32, rk = -16, ll = -22, lk = -36, lean = -12, head = 6), 24)
			var/list/loose_f = limb_point(limb_pose(ra = 34, re = -86, la = 34, rl = 12, rk = -14, ll = 10, lk = -26, lean = -5, nod = -0.5), 40)
			if (both)
				limb_both_all(list(up, in_it, loose), list(up_f, in_f, loose_f))
			var/list/in_n = limb_seen_behind(in_f, 112, -34, 2, both)
			return list(list(1.2, "out", up, up_f, limb_seen_behind(up_f, 150, 10, 20, both)), list(0.8, "in", in_it, in_f, in_n), list(1, "line", in_it, in_f, in_n), list(0.8, "out", loose, loose_f, limb_seen_behind(loose_f, 60, -70, 30, both)), list(0.8, "line", loose, loose_f, limb_seen_behind(loose_f, 60, -70, 30, both)))
		if ("crack")
			// A whip: thrown forward from behind the head and snatched back.
			var/list/back = limb_point(limb_pose(ra = 150, re = 70, la = 30, le = 30, rl = 8, rk = -10, ll = -16, lk = -6, lean = -11, head = 6), 186)
			var/list/back_f = limb_point(limb_pose(ra = 126, re = 40, la = 30, le = -30, hip = -1.5, lean = -7), 118)
			var/list/out = limb_point(limb_pose(ra = 98, re = -4, la = -34, le = 20, rl = 30, rk = -26, ll = -22, lk = -4, lean = 12, head = -5), 6)
			var/list/out_f = limb_point(limb_pose(ra = 36, re = -50, la = 40, le = -10, rl = 12, rk = -18, ll = 11, lk = -14, hip = 1, lean = 5, nod = 1), -8)
			var/list/home = limb_point(limb_pose(ra = 60, re = 80, la = 10, le = 40, rl = 20, rk = -16, ll = -18, lk = -12, lean = -5, head = 2), 58)
			var/list/home_f = limb_point(limb_pose(ra = 56, re = -40, la = 26, le = -40, lean = -3), 70)
			if (both)
				limb_both_all(list(back, out, home), list(back_f, out_f, home_f))
			var/list/home_n = limb_seen_behind(home_f, 70, -20, 60, both)
			return list(list(1, "out", back, back_f, limb_seen_behind(back_f, 130, 30, 70, both)), list(0.5, "in", out, out_f, limb_seen_behind(out_f, 130, -20, -8, both)), list(0.6, "out", home, home_f, home_n), list(1.4, "line", home, home_f, home_n))
		if ("round punch")
			// Knuckles: the fist comes round from outside with the hips behind it.
			var/list/guard = limb_pose(ra = 20, re = 120, la = 56, le = 92, rl = 12, rk = -20, ll = -18, lk = -14, lean = -7, head = 3)
			var/list/guard_f = limb_pose(ra = 78, re = 40, la = 28, le = -124, rl = 10, rk = -14, ll = 9, lk = -14, hip = -2, lean = -7)
			var/list/hit = limb_pose(ra = 100, re = 34, la = 30, le = 110, rl = 28, rk = -30, ll = -22, lk = -6, lean = 14, head = -6)
			var/list/hit_f = limb_pose(ra = 74, re = -112, la = 28, le = -124, rl = 11, rk = -20, ll = 12, lk = -18, hip = 2.5, lean = 11, nod = 1)
			hit["r_ashort"] = -2
			hit_f["r_ashort"] = -2
			var/list/hit_n = hit_f.Copy()
			hit_n["r_arm"] = 124
			hit_n["r_elbow"] = -56
			return list(list(0.8, "out", guard, guard_f), list(0.7, "in", hit, hit_f, hit_n), list(0.8, "line", hit, hit_f, hit_n), list(1.2, "ease", guard, guard_f))
	return null

/// Puts both hands on what is held in each of these poses, side on and from the front.
/proc/limb_both_all(list/side, list/front)
	for (var/list/P in side)
		limb_both_hands(P, FALSE)
	for (var/list/P in front)
		limb_both_hands(P, TRUE)

/// Returns a pose from the front as it is from behind, where a thing held out in front goes up the screen: the arm, the elbow and the angle of what it holds.
/proc/limb_seen_behind(list/front, arm, elbow, angle, both)
	. = front.Copy()
	.["r_arm"] = arm
	.["r_elbow"] = elbow
	.["r_angle"] = angle
	if (both)
		limb_both_behind(.)

/// Puts both hands on what is held in a pose seen from behind: over the head, beyond it at arm's length, or before the chest, where the body hides them.
/proc/limb_both_behind(list/P)
	var/arm = P["r_arm"]
	var/ahead = arm >= 80
	P["r_arm"] = ahead ? (arm >= 130 ? 156 : 150) : 24
	P["r_elbow"] = ahead ? (arm >= 130 ? 72 : 84) : -84
	P["l_arm"] = P["r_arm"]
	P["l_elbow"] = P["r_elbow"]
	if (ahead && arm < 130)
		P["r_ashort"] = 1.5
		P["l_ashort"] = 1.5

/// Puts the left hand on what the right hand holds, a little behind it.
/proc/limb_both_hands(list/P, front)
	if (!front)
		P["l_arm"] = P["r_arm"] - 14
		P["l_elbow"] = P["r_elbow"] + 18
		return
	// From the front the hands meet over the middle.
	if (P["r_arm"] > 90)
		// Over the head.
		P["r_arm"] = 156
		P["l_arm"] = 156
		P["r_elbow"] = 72
		P["l_elbow"] = 72
		return
	P["l_arm"] = max(24, P["r_arm"])
	P["l_elbow"] = -84
	P["r_elbow"] = min(P["r_elbow"], -56)
