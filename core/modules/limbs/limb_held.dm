// Pointing what is in a hand (limb_rig.dm). In-hand pictures lie every way: a sword slants up, a shotgun down, a pike
// stands upright. A pose that points its thing ("aim" and "angle") needs to know which way its picture lies, so the line
// from the hand to the far end is read from the picture's own pixels, once.

/// Icon, state, facing and kind = list(degrees clockwise from straight up that a held picture points, side its edge is on).
var/global/list/limb_axis_cache = null

// The farthest pixel tells the way a sword or a spear points, but the muzzle of a
// pistol lies level with the hand while the barrel slants, and the far corner of an
// axe is its edge. So a barrel is the line through the muzzle that meets most of the
// picture, and a handle such a line near the hand.
/// Returns list(the way a held picture points in degrees clockwise from straight up, the side of that its edge is on: 1 clockwise, -1 the other, 0 for neither).
/proc/limb_held_axis(image/I, facing, list/hold, kind)
	if (!I || !I.icon)
		return list(0, 0)
	var/key = "\ref[I.icon]-[I.icon_state]-[facing]-[hold[1]]-[hold[2]]-[kind]"
	LAZYINITLIST(limb_axis_cache)
	if (!limb_axis_cache[key])
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/ahead = facing == EAST ? 1 : (facing == WEST ? -1 : 0)
		var/best = 0
		var/axis = 0
		/// "x,y" = list(x, y) from the hold.
		var/list/spots = list()
		var/list/muzzle = null
		for (var/px = 1 to held.Width())
			for (var/py = 1 to held.Height())
				if (!held.GetPixel(px, py))
					continue
				var/dx = px - (held.Width() + 1) / 2 + I.pixel_x - hold[1]
				var/dy = py - (held.Height() + 1) / 2 + I.pixel_y - hold[2]
				spots["[px],[py]"] = list(dx, dy)
				var/far = sqrt(dx * dx + dy * dy)
				// The muzzle is ahead of the hand and the stock behind it; a blade is above the hand and its pommel below.
				if (kind == "gun" ? dx * ahead < 0 : dy < 0)
					far *= 0.6
				if (far > best)
					best = far
					muzzle = list(dx, dy)
					axis = dx || dy ? 90 - limb_atan(dx, dy) : 0
		var/off = 0
		if (kind)
			var/list/found = limb_long_line(spots, axis, best, kind == "gun" ? muzzle : null)
			axis = found[1]
			off = found[2]
		var/across = 0
		var/many = 0
		for (var/k in spots)
			var/list/at = spots[k]
			if (at[1] * sin(axis) + at[2] * cos(axis) > best * 0.4)
				across += at[1] * cos(axis) - at[2] * sin(axis) - off
				many++
		var/edge = many ? across / many : 0
		limb_axis_cache[key] = list(axis, kind == "gun" || abs(edge) < 0.5 ? 0 : (edge > 0 ? 1 : -1))
	return limb_axis_cache[key]

/// Returns list(way, pixels beside the hold) of the line within some degrees of axis that meets most of a picture: back from the muzzle, or out along a handle when there is none.
/proc/limb_long_line(list/spots, axis, length, list/muzzle)
	var/widest = muzzle ? 60 : 45
	var/beside = muzzle ? 1 : 2
	/// Each line tried, a list(way, pixels beside), and how much of the picture it meets.
	var/list/lines = list()
	var/list/scores = list()
	var/most = 0
	for (var/way = axis - widest to axis + widest step 5)
		var/x = sin(way)
		var/y = cos(way)
		for (var/off = -beside to beside)
			var/list/met = list()
			for (var/k in spots)
				var/list/at = spots[k]
				var/along = at[1] * x + at[2] * y
				var/across = at[1] * y - at[2] * x - off
				if (muzzle)
					along = muzzle[1] * x + muzzle[2] * y - along
					across -= muzzle[1] * y - muzzle[2] * x
				if (abs(across) <= 0.6 && (muzzle ? along > -0.5 && along < length : along > 0 && along <= length * 0.7))
					met["[round(along, 1)]"] = TRUE
			// A line through the muzzle or the hand is likelier than one beside it.
			var/score = met.len - abs(off) * 0.25
			lines += list(list(way, off))
			scores += score
			most = max(most, score)
	var/way_sum = 0
	var/off_sum = 0
	var/many = 0
	var/least = 1000
	var/last = -1000
	for (var/i = 1 to lines.len)
		var/list/line = lines[i]
		if (scores[i] >= most - (muzzle ? 0.5 : 0))
			way_sum += line[1]
			off_sum += line[2]
			many++
		if (scores[i] >= most - 1.5)
			least = min(least, line[1])
			last = max(last, line[1])
	// Long guns are mostly drawn level; a thick one meets lines of many slopes equally.
	if (muzzle && length >= 10)
		for (var/level in list(90, -90, 270))
			if (level >= least - 2.5 && level <= last + 2.5)
				return list(level, 0)
	return many ? list(way_sum / many, off_sum / many) : list(axis, 0)

/// Returns the angle of x, y in degrees counterclockwise from the right.
/proc/limb_atan(x, y)
	if (!x && !y)
		return 0
	var/a = arccos(x / sqrt(x * x + y * y))
	return y >= 0 ? a : -a
