// Pointing what is in a hand (limb_rig.dm). In-hand pictures lie every way: a sword slants up, a shotgun down, a pike
// stands upright. A pose that points its thing ("aim" and "angle") needs to know which way its picture lies, so the line
// from the hand to the far end is read from the picture's own pixels, once.

/// Icon, state, facing and kind = list(degrees clockwise from straight up that a held picture points, side its edge is on, pixels it reaches out of the hand).
var/global/list/limb_axis_cache = null
#define LIMB_AXIS_CACHE_MOST 2000

// The farthest pixel tells the way a sword or a spear points, but the muzzle of a
// pistol lies level with the hand while the barrel slants, and the far corner of an
// axe is its edge. So a barrel is the line through the muzzle that meets most of the
// picture, and a handle such a line near the hand.
/// Returns list(the way a held picture points in degrees clockwise from straight up, the side of that its edge is on: 1 clockwise, -1 the other, 0 for neither, the pixels it reaches out of the hand).
/proc/limb_held_axis(image/I, facing, list/hold, kind, size = 32)
	if (!I || !I.icon)
		return list(0, 0, 0)
	var/key = "\ref[I.icon]-[I.icon_state]-[facing]-[hold[1]]-[hold[2]]-[I.pixel_x]-[I.pixel_y]-[kind]-[size]"
	LAZYINITLIST(limb_axis_cache)
	if (!limb_axis_cache[key])
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/w = held.Width() || size
		var/h = held.Height() || size
		// The hold is told from the middle of the body, which a wider picture is shifted to.
		var/cx = (size + 1) / 2 - I.pixel_x + hold[1]
		var/cy = (size + 1) / 2 - I.pixel_y + hold[2]
		var/ahead = facing == EAST ? 1 : (facing == WEST ? -1 : 0)
		var/best = 0
		var/axis = 0
		var/list/spot_x = list()
		var/list/spot_y = list()
		var/list/muzzle = null
		for (var/px = 1 to w)
			var/dx = px - cx
			for (var/py = 1 to h)
				if (!held.GetPixel(px, py))
					continue
				var/dy = py - cy
				spot_x += dx
				spot_y += dy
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
			var/list/found = limb_long_line(spot_x, spot_y, axis, best, kind == "gun" ? muzzle : null)
			axis = found[1]
			off = found[2]
		var/across = 0
		var/many = 0
		var/axis_s = sin(axis)
		var/axis_c = cos(axis)
		var/limit = best * 0.4
		for (var/i = 1 to spot_x.len)
			var/sx = spot_x[i]
			var/sy = spot_y[i]
			if (sx * axis_s + sy * axis_c > limit)
				across += sx * axis_c - sy * axis_s - off
				many++
		var/edge = many ? across / many : 0
		if (limb_axis_cache.len > LIMB_AXIS_CACHE_MOST)
			limb_axis_cache.Cut(1, LIMB_AXIS_CACHE_MOST / 2)
		limb_axis_cache[key] = list(axis, kind == "gun" || abs(edge) < 0.5 ? 0 : (edge > 0 ? 1 : -1), best)
	return limb_axis_cache[key]

/// Returns list(way, pixels beside the hold) of the line within some degrees of axis that meets most of a picture: back from the muzzle, or out along a handle when there is none.
/proc/limb_long_line(list/spot_x, list/spot_y, axis, length, list/muzzle)
	var/widest = muzzle ? 60 : 45
	var/beside = muzzle ? 1 : 2
	var/n = spot_x.len
	var/max_along = length * 0.7
	/// Each line tried, a list(way, pixels beside), and how much of the picture it meets.
	var/list/lines = list()
	var/list/scores = list()
	var/most = 0
	for (var/way = axis - widest to axis + widest step 5)
		var/x = sin(way)
		var/y = cos(way)
		var/mx = muzzle ? muzzle[1] * x + muzzle[2] * y : 0
		var/my = muzzle ? muzzle[1] * y - muzzle[2] * x : 0
		for (var/off = -beside to beside)
			var/list/met = list()
			if (muzzle)
				var/bias = my + off
				for (var/i = 1 to n)
					var/sx = spot_x[i]
					var/sy = spot_y[i]
					var/along = mx - (sx * x + sy * y)
					var/across = sx * y - sy * x - bias
					if (abs(across) <= 0.6 && along > -0.5 && along < length)
						met["[round(along, 1)]"] = TRUE
			else
				for (var/i = 1 to n)
					var/sx = spot_x[i]
					var/sy = spot_y[i]
					var/along = sx * x + sy * y
					var/across = sx * y - sy * x - off
					if (abs(across) <= 0.6 && along > 0 && along <= max_along)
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
	var/a = arccos(max(-1, min(1, x / sqrt(x * x + y * y))))
	return y >= 0 ? a : -a

#undef LIMB_AXIS_CACHE_MOST
