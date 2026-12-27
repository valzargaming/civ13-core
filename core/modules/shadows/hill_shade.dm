// Game-neutral terrain heightfield hill shading and cast-shadow marching.
// Operates on a flat row-major list of corner heights of length (width * height)
// indexed as (cy * width + cx + 1) for 0-based (cx, cy). Returns light chars "a".."e".

/// Returns the shading char ("a" darkest to "e" brightest) for corner (cx, cy) of a flat height list under angles list(azimuth, elevation).
/proc/shadow_hill_corner_char(list/corner, width, height, cy, cx, list/angles, top, range_tiles = SHADOW_HILL_RANGE, level_tiles = SHADOW_HILL_LEVEL_TILES)
	var/maxx = width - 1
	var/maxy = height - 1
	var/row_base = cy * width + 1
	var/h0 = corner[row_base + cx]
	var/el = angles[2]
	var/east = sin(angles[1])
	var/south = -cos(angles[1])
	var/x_major = abs(east) >= abs(south)
	var/stride = 1 / (x_major ? abs(east) : abs(south))
	var/side = (x_major ? south : east) * stride
	var/ahead = (x_major ? east : south) > 0 ? 1 : -1
	var/rise = tan(el) / level_tiles * stride
	var/spread = SHADOW_HILL_PENUMBRA_SPREAD * stride
	var/shade = 0
	if (h0 < top && rise > 0)
		var/reach = min(ceil(range_tiles / stride), ceil((top - h0) / rise))
		if (x_major)
			for (var/k in 1 to reach)
				var/px = cx + k * ahead
				var/fy = cy + k * side
				var/py = floor(fy)
				if (px < 0 || px > maxx || py < 0 || py > maxy)
					break
				var/h = corner[py * width + px + 1]
				fy -= py
				if (fy > 0)
					h += (corner[min(py + 1, maxy) * width + px + 1] - h) * fy
				var/over = h - h0 - k * rise
				if (over > 0)
					over /= SHADOW_HILL_PENUMBRA + k * spread
					if (over > shade)
						shade = over
						if (shade >= 1)
							return "a"
		else
			for (var/k in 1 to reach)
				var/py = cy + k * ahead
				var/fx = cx + k * side
				var/px = floor(fx)
				if (px < 0 || px > maxx || py < 0 || py > maxy)
					break
				var/h = corner[py * width + px + 1]
				fx -= px
				if (fx > 0)
					h += (corner[py * width + min(px + 1, maxx) + 1] - h) * fx
				var/over = h - h0 - k * rise
				if (over > 0)
					over /= SHADOW_HILL_PENUMBRA + k * spread
					if (over > shade)
						shade = over
						if (shade >= 1)
							return "a"
	var/gx = (corner[row_base + min(cx + 1, maxx)] - corner[row_base + max(cx - 1, 0)]) / 2
	var/gy = (corner[min(cy + 1, maxy) * width + cx + 1] - corner[max(cy - 1, 0) * width + cx + 1]) / 2
	var/static/list/light_chars = null
	if (!light_chars)
		light_chars = list("a", "b", "c", "d", "e")
	if (!gx && !gy)
		if (!shade)
			return "c"
		return light_chars[3 + floor(-2 * shade + 0.5)]
	var/nx = -gx * SHADOW_HILL_RELIEF
	var/ny = -gy * SHADOW_HILL_RELIEF
	var/light_x = east * cos(el)
	var/light_y = south * cos(el)
	var/light_z = sin(el)
	var/level = clamp(((nx * light_x + ny * light_y + light_z) / sqrt(nx * nx + ny * ny + 1) - light_z) / SHADOW_HILL_LIGHT_STEP, -2, 2)
	level -= (level + 2) * shade
	return light_chars[3 + floor(level + 0.5)]

/// Builds a list of height strings (length width each) of shading chars ("a".."e") for a flat corner-height list under angles list(azimuth, elevation).
/proc/shadow_hill_build_rows(list/corner, width, height, list/angles, top = null, range_tiles = SHADOW_HILL_RANGE, level_tiles = SHADOW_HILL_LEVEL_TILES)
	if (!corner || !angles || width <= 0 || height <= 0)
		return null
	if (isnull(top))
		top = 0
		for (var/i in 1 to width * height)
			if (corner[i] > top)
				top = corner[i]
	. = new /list(height)
	for (var/cy in 0 to height - 1)
		var/list/chars = new /list(width)
		for (var/cx in 0 to width - 1)
			chars[cx + 1] = shadow_hill_corner_char(corner, width, height, cy, cx, angles, top, range_tiles, level_tiles)
		.[cy + 1] = jointext(chars, "")
