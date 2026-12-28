// Holding, firing and working guns, bows and slings (limb_moves.dm says how they are written).

/// Returns the moves of holding, firing or working a gun.
/proc/limb_shoot_moves(act)
	var/list/level = limb_point(limb_pose(ra = 46, re = 66, la = 84, le = 6, rl = 12, rk = -10, ll = -12, lk = -4, lean = 3, head = 4, nod = 0.5), 0)
	// At the viewer: the butt in the shoulder and the barrel nearly end on.
	var/list/level_f = limb_point(limb_pose(ra = 45, re = -145, la = 10, le = -85, rl = 7, rk = -8, ll = 7, lk = -8, head = -5, nod = 1), -8)
	var/list/level_n = limb_point(limb_pose(ra = 52, re = -118, la = 14, le = -90, rl = 7, rk = -8, ll = 7, lk = -8, head = -4), 0)
	switch (act)
		if ("level")
			return list(list(2, "out", level, level_f, level_n))
		if ("level shot")
			var/list/kick = limb_point(limb_pose(ra = 34, re = 84, la = 78, le = 20, rl = 12, rk = -10, ll = -14, lk = -4, lean = -4, head = -3), 9)
			var/list/kick_f = limb_point(limb_pose(ra = 52, re = -164, la = 14, le = -98, rl = 7, rk = -8, ll = 7, lk = -8, lean = -3, head = -5, nod = -0.5), 4)
			var/list/kick_n = limb_point(limb_pose(ra = 58, re = -138, la = 18, le = -100, rl = 7, rk = -8, ll = 7, lk = -8, nod = -1), 5)
			return list(list(0.6, "line", kick, kick_f, kick_n), list(1.6, "ease", level, level_f, level_n))
		if ("tube", "tube shot")
			// Over the shoulder, both hands under it.
			var/list/P = limb_point(limb_pose(ra = 70, re = 80, la = 84, le = 40, rl = 16, rk = -20, ll = -16, lk = -12, head = 3), 0)
			var/list/P_f = limb_point(limb_pose(ra = 20, re = -130, la = 0, le = -120, rl = 10, rk = -16, ll = 10, lk = -16, nod = 0.5), 0)
			if (act == "tube")
				return list(list(3, "out", P, P_f))
			var/list/kick = limb_point(limb_pose(ra = 60, re = 92, la = 74, le = 52, rl = 16, rk = -20, ll = -18, lk = -12, lean = -5), 6)
			return list(list(1, "line", kick, P_f), list(3, "ease", P, P_f))
		if ("pistol", "pistol both")
			var/list/P = limb_point(limb_pose(ra = 88, re = 2, la = 6, rl = 8, ll = -10, lean = 1), 0)
			var/list/P_f = limb_point(limb_pose(ra = 40, re = -62, la = 6, rl = 5, ll = 5, nod = 0.5), 0)
			var/list/P_n = limb_point(limb_pose(ra = 156, re = -10, la = 6, rl = 5, ll = 5), 0)
			P["r_ashort"] = -2
			P_f["r_ashort"] = 4
			P_n["r_ashort"] = 3
			if (act == "pistol both")
				P["l_ashort"] = -1
				P["l_arm"] = 80
				P["l_elbow"] = 10
				P_f["r_arm"] = 24
				P_f["r_elbow"] = -118
				P_f["l_arm"] = 24
				P_f["l_elbow"] = -112
				P_n["l_arm"] = -10
				P_n["l_elbow"] = -60
			return list(list(1.5, "out", P, P_f, P_n))
		if ("pistol shot", "pistol both shot")
			var/list/steady = limb_shoot_moves(copytext(act, 1, -5))
			var/list/last = steady[1]
			var/list/kicked = list()
			for (var/i = 3 to 5)
				var/list/K = last[i]
				K = K.Copy()
				K["r_arm"] += i == 3 ? 12 : -4
				K["r_elbow"] += i == 3 ? 12 : -14
				if (act == "pistol both shot")
					K["l_arm"] += i == 3 ? 12 : -4
					K["l_elbow"] += i == 3 ? 12 : -10
				K["r_angle"] = 32
				K["lean"] -= 2
				kicked += list(K)
			return list(list(0.6, "line", kicked[1], kicked[2], kicked[3]), list(1.6, "ease", last[3], last[4], last[5]))
		if ("bow drawn")
			var/list/P = limb_pose(ra = 90, re = 0, la = 66, le = 112, rl = 14, ll = -16, lean = -2, head = 2)
			// From the front the bow is upright before the chest, edge on, and the string hand at the cheek.
			var/list/P_f = limb_pose(ra = 12, re = -34, la = 95, le = -205, rl = 8, ll = 8, head = -3)
			P_f["r_ashort"] = 3.5
			// That arm is drawn back level with the shoulder, not ahead.
			P_f["l_ahead"] = 1
			P["r_aim"] = 1
			P["r_angle"] = 90
			P_f["r_aim"] = 1
			P_f["r_angle"] = 180
			P["r_ashort"] = -3
			var/list/P_n = P_f.Copy()
			P_n["r_arm"] = 124
			P_n["r_elbow"] = -20
			P_n["r_angle"] = 0
			return list(list(3, "out", P, P_f, P_n))
		if ("bow drawn shot")
			// The string hand flies back past the ear and opens.
			var/list/P = limb_point(limb_pose(ra = 88, re = 2, la = 10, le = 150, rl = 14, ll = -16, lean = -5, head = 2), 84)
			var/list/P_f = limb_point(limb_pose(ra = 12, re = -34, la = 100, le = -120, rl = 8, ll = 8, head = -3), 176)
			var/list/down = limb_point(limb_pose(ra = 72, re = 8, la = 6, le = 30, rl = 10, ll = -10), 84)
			var/list/down_f = limb_point(limb_pose(ra = 16, re = -20, la = 20, le = -30, rl = 6, ll = 6), 170)
			P["r_ashort"] = -3
			P_f["r_ashort"] = 3.5
			var/list/P_n = P_f.Copy()
			P_n["r_arm"] = 124
			P_n["r_elbow"] = -20
			P_n["r_angle"] = 4
			var/list/down_n = down_f.Copy()
			down_n["r_arm"] = 60
			down_n["r_angle"] = 10
			return list(list(0.6, "line", P, P_f, P_n), list(4, "line", P, P_f, P_n), list(3, "ease", down, down_f, down_n))
		if ("sling", "sling shot")
			var/list/P = limb_point(limb_pose(ra = 150, re = 20, la = 60, le = 10, rl = 10, ll = -12, lean = -5), 100)
			var/list/P_f = limb_point(limb_pose(ra = 150, re = 10, la = 40, le = -20, rl = 8, ll = 8), 170)
			var/list/P_n = P_f.Copy()
			P_n["r_angle"] = 10
			if (act == "sling")
				return list(list(2, "out", P, P_f, P_n))
			// Twice round overhead, then let go.
			var/list/loose = limb_point(limb_pose(ra = 92, re = 0, la = -20, le = 20, rl = 20, rk = -16, ll = -16, lean = 9), 0)
			var/list/loose_f = limb_point(limb_pose(ra = 24, re = -40, la = 34, rl = 10, rk = -12, ll = 10, lk = -12, nod = 1), 0)
			var/list/round = P.Copy()
			var/list/round_f = P_f.Copy()
			var/list/round_n = P_n.Copy()
			round["r_angle"] = 280
			round_f["r_angle"] = 350
			round_n["r_angle"] = 190
			return list(list(0.6, "line", P, P_f, P_n), list(1, "line", round, round_f, round_n), list(1, "in", loose, loose_f), list(3, "line", loose, loose_f))
		if ("bolt", "pump", "cock", "lever")
			// The other hand leaves the fore-end for the bolt and comes back; a pump slides along under the barrel.
			// From the front the muzzle is across the body, over the other hand.
			var/list/low = limb_point(limb_pose(ra = 24, re = 76, la = 62, le = 24, head = 6, nod = 1), 14)
			var/list/low_f = limb_point(limb_pose(ra = 4, re = -80, la = -6, le = -70, nod = 2), -50)
			var/list/back = low.Copy()
			var/list/back_f = low_f.Copy()
			back["l_arm"] = 24
			back["l_elbow"] = act == "pump" ? 66 : 96
			back["r_angle"] = act == "pump" ? 20 : 24
			back_f["l_arm"] = act == "pump" ? 6 : 20
			back_f["l_elbow"] = act == "pump" ? -96 : -118
			back_f["r_angle"] = -58
			return list(list(1.5, "out", low, low_f), list(1.2, "in", back, back_f), list(0.6, "line", back, back_f), list(1.2, "in", low, low_f), list(1, "line", low, low_f))
		if ("magazine", "round")
			// Down to the belt, up under the gun, and a push home.
			var/list/tilt = limb_point(limb_pose(ra = 30, re = 78, la = 2, le = 24, rl = 5, head = 8, nod = 1.5), 34)
			var/list/tilt_f = limb_point(limb_pose(ra = 8, re = -84, la = 14, le = -20, nod = 2), -60)
			var/list/up = limb_point(limb_pose(ra = 30, re = 78, la = 30, le = 66, head = 8, nod = 1.5), 34)
			var/list/up_f = limb_point(limb_pose(ra = 8, re = -84, la = -4, le = -86, nod = 2), -60)
			var/list/push = limb_point(limb_pose(ra = 34, re = 80, la = 40, le = 74, head = 8, nod = 1), 30)
			var/list/push_f = limb_point(limb_pose(ra = 8, re = -90, la = -2, le = -106, nod = 1.5), -56)
			return list(list(2, "ease", tilt, tilt_f), list(1, "line", tilt, tilt_f), list(2, "ease", up, up_f), list(0.8, "in", push, push_f), list(1.5, "line", push, push_f))
		if ("grenade")
			// The other hand pulls the pin and flicks away.
			var/list/hold = limb_pose(ra = 40, re = 84, la = 44, le = 80, head = 8, nod = 1)
			var/list/hold_f = limb_pose(ra = 28, re = -100, la = 28, le = -100, nod = 2)
			var/list/pull = limb_pose(ra = 44, re = 80, la = -10, le = 60, head = 4, nod = 0.5)
			var/list/pull_f = limb_pose(ra = 28, re = -100, la = 64, le = -30, nod = 1)
			return list(list(2, "ease", hold, hold_f), list(1, "line", hold, hold_f), list(1, "in", pull, pull_f), list(3, "line", pull, pull_f))
	return null
