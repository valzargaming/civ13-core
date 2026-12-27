// Game-neutral height-aware terrain line-of-sight horizon sweep and raycast.
//
// Builds an interpolated ring-horizon visibility field (XDraw-style) over any
// flat list of ground heights for a square window around an eye, plus a
// single-ray terrain occlusion check and sub-tile eye quantization helpers.
// Zero game-map, tree, vehicle, or area dependencies.

#define CORE_HAS_LOS_HEIGHTFIELD 1

#ifndef LOS_EYE_OFFSET_QUANTUM
#define LOS_EYE_OFFSET_QUANTUM 16
#endif
#ifndef LOS_GROUND_TOP
#define LOS_GROUND_TOP 0.25
#endif
#ifndef LOS_TERRAIN_RELIEF
#define LOS_TERRAIN_RELIEF 0.5
#endif
#ifndef LOS_TERRAIN_ALLOWANCE
#define LOS_TERRAIN_ALLOWANCE 0.5
#endif
#ifndef LOS_SPECKLE_NEIGHBOURS
#define LOS_SPECKLE_NEIGHBOURS 2
#endif
#ifndef LOS_TERRAIN_EPSILON
#define LOS_TERRAIN_EPSILON 0.001
#endif

/// Returns the signed physical quadrant index for a pixel step offset.
/proc/los_eye_quadrant(step)
	return round(step / LOS_EYE_OFFSET_QUANTUM)

/// Returns a pixel step offset quantized to the nearest eye quantum.
/proc/los_eye_quantized(step)
	return round(step / LOS_EYE_OFFSET_QUANTUM + 0.5) * LOS_EYE_OFFSET_QUANTUM

/// Returns TRUE when the sight line from eye_top at (0, 0) to query_top at (tx, ty) clears a blocker of height blocker_top at (bx, by).
/proc/los_height_line_clears(eye_top, query_top, blocker_top, bx, by, tx, ty)
	if (isnull(query_top) || isnull(blocker_top))
		return FALSE
	var/length2 = tx * tx + ty * ty
	if (!length2)
		return FALSE
	var/t = clamp((bx * tx + by * ty) / length2, 0, 1)
	return blocker_top < eye_top + (query_top - eye_top) * t - LOS_TERRAIN_EPSILON

/// Game-neutral ring-horizon heightfield visibility answer for one eye position.
/datum/los_heightfield
	var/radius = 0
	var/side = 0
	/// Absolute eye height in terrain levels.
	var/eye = 0
	/// TRUE when every cell in the window equals the eye's ground height.
	var/flat = FALSE
	/// Flat list indexed (i + radius) * side + (j + radius) + 1: ground height per cell.
	var/list/ground = null
	/// Flat list with the same index: sight-line floor per cell in sight units (null = always seen).
	var/list/required = null
	var/relief = LOS_TERRAIN_RELIEF
	var/allowance = LOS_TERRAIN_ALLOWANCE

/// Returns the 1-based flat index for cell (i, j) relative to the eye tile.
/datum/los_heightfield/proc/index(i, j)
	return (i + radius) * side + (j + radius) + 1

/// Returns TRUE when a target at eye-relative cell (i, j) with top height above its ground reaches the sight-line floor.
/datum/los_heightfield/proc/visible(i, j, top)
	if (flat || !required || abs(i) > radius || abs(j) > radius)
		return TRUE
	var/n = (i + radius) * side + (j + radius) + 1
	var/need = required[n]
	return isnull(need) || (ground[n] * relief + top + allowance >= need - LOS_TERRAIN_EPSILON)

/// Builds the horizon field from a flat (2*view_radius+1)^2 list of ground heights indexed (i + r) * side + (j + r) + 1.
/// fx, fy are eye fractional offsets within half a tile; eye_level is eye height above the eye cell's ground.
/// Returns FALSE when the sampled window is completely flat.
/datum/los_heightfield/proc/build_from_grid(list/heights, view_radius, fx, fy, eye_level, ground_top = LOS_GROUND_TOP, relief_scale = LOS_TERRAIN_RELIEF, allow = LOS_TERRAIN_ALLOWANCE, despeckle = LOS_SPECKLE_NEIGHBOURS)
	radius = max(1, view_radius)
	side = radius * 2 + 1
	relief = relief_scale
	allowance = allow
	var/total = side * side
	if (!heights || heights.len < total)
		flat = TRUE
		ground = null
		required = null
		return FALSE
	var/center = radius * side + radius + 1
	var/base = heights[center]
	ground = new /list(total)
	var/list/floor_h = new /list(total)
	flat = TRUE
	for (var/n in 1 to total)
		var/g = heights[n]
		if (g != base)
			flat = FALSE
		ground[n] = g
		floor_h[n] = g * relief
	eye = base + eye_level
	if (flat)
		ground = null
		required = null
		return FALSE
	required = new /list(total)
	var/sight_eye = base * relief + eye_level
	var/ground_margin = ground_top + allowance
	var/list/hidden_flag = new /list(total)
	var/list/hidden = list()
	// Walk concentric rings 2..radius split into four sides (rings 0 and 1 are always seen).
	for (var/k = 2, k <= radius, k++)
		var/km = k - 1
		var/d
		var/dp
		var/ratio
		var/inv_ratio
		var/cross
		var/lo
		var/a
		var/b
		var/need
		var/g
		var/n
		// Bottom row: j = -k, i in -k..k
		d = -k - fy
		dp = d + 1
		ratio = dp / d
		inv_ratio = d / dp
		var/row_prev = (radius - km) + 1
		var/row_curr = (radius - k) + 1
		for (var/i = -k, i <= k, i++)
			cross = fx + (i - fx) * ratio
			lo = round(cross)
			a = floor_h[(max(lo, -km) + radius) * side + row_prev]
			b = floor_h[(min(lo + 1, km) + radius) * side + row_prev]
			need = sight_eye + (a + (b - a) * (cross - lo) - sight_eye) * inv_ratio
			n = (i + radius) * side + row_curr
			required[n] = need
			g = floor_h[n]
			if (need > g)
				floor_h[n] = need
				if (g + ground_margin < need - LOS_TERRAIN_EPSILON)
					hidden_flag[n] = TRUE
					hidden += n
		// Top row: j = k, i in -k..k
		d = k - fy
		dp = d - 1
		ratio = dp / d
		inv_ratio = d / dp
		row_prev = (radius + km) + 1
		row_curr = (radius + k) + 1
		for (var/i = -k, i <= k, i++)
			cross = fx + (i - fx) * ratio
			lo = round(cross)
			a = floor_h[(max(lo, -km) + radius) * side + row_prev]
			b = floor_h[(min(lo + 1, km) + radius) * side + row_prev]
			need = sight_eye + (a + (b - a) * (cross - lo) - sight_eye) * inv_ratio
			n = (i + radius) * side + row_curr
			required[n] = need
			g = floor_h[n]
			if (need > g)
				floor_h[n] = need
				if (g + ground_margin < need - LOS_TERRAIN_EPSILON)
					hidden_flag[n] = TRUE
					hidden += n
		// Left column: i = -k, j in -km..km
		d = -k - fx
		dp = d + 1
		ratio = dp / d
		inv_ratio = d / dp
		var/col_prev = (radius - km) * side + radius + 1
		var/col_curr = (radius - k) * side + radius + 1
		for (var/j = -km, j <= km, j++)
			cross = fy + (j - fy) * ratio
			lo = round(cross)
			a = floor_h[col_prev + max(lo, -km)]
			b = floor_h[col_prev + min(lo + 1, km)]
			need = sight_eye + (a + (b - a) * (cross - lo) - sight_eye) * inv_ratio
			n = col_curr + j
			required[n] = need
			g = floor_h[n]
			if (need > g)
				floor_h[n] = need
				if (g + ground_margin < need - LOS_TERRAIN_EPSILON)
					hidden_flag[n] = TRUE
					hidden += n
		// Right column: i = k, j in -km..km
		d = k - fx
		dp = d - 1
		ratio = dp / d
		inv_ratio = d / dp
		col_prev = (radius + km) * side + radius + 1
		col_curr = (radius + k) * side + radius + 1
		for (var/j = -km, j <= km, j++)
			cross = fy + (j - fy) * ratio
			lo = round(cross)
			a = floor_h[col_prev + max(lo, -km)]
			b = floor_h[col_prev + min(lo + 1, km)]
			need = sight_eye + (a + (b - a) * (cross - lo) - sight_eye) * inv_ratio
			n = col_curr + j
			required[n] = need
			g = floor_h[n]
			if (need > g)
				floor_h[n] = need
				if (g + ground_margin < need - LOS_TERRAIN_EPSILON)
					hidden_flag[n] = TRUE
					hidden += n
	// Despeckle isolated hidden dips with at most despeckle hidden neighbours.
	if (despeckle >= 0)
		for (var/h in hidden)
			var/hi = round((h - 1) / side)
			var/hj = (h - 1) % side
			var/count = 0
			var/low_j = max(0, hj - 1)
			var/high_j = min(side - 1, hj + 1)
			for (var/di in max(0, hi - 1) to min(side - 1, hi + 1))
				var/row_start = di * side + 1
				for (var/slot in row_start + low_j to row_start + high_j)
					count += hidden_flag[slot]
			if (count <= despeckle + 1)
				required[h] = ground[h] * relief
	return TRUE

/// Single-ray terrain occlusion check over a flat width*height grid indexed (y - 1) * width + x (1-based x, y).
/// Returns TRUE when intermediate ground rises above the sight line from (x0, y0) at eye_level to (x1, y1) at target_top.
/proc/los_heightfield_ray_blocked(x0, y0, x1, y1, eye_level, target_top, list/grid, width, height, relief = LOS_TERRAIN_RELIEF, allowance = LOS_TERRAIN_ALLOWANCE)
	if (!grid || width < 1 || height < 1)
		return FALSE
	var/dx = x1 - x0
	var/dy = y1 - y0
	var/steps = max(abs(dx), abs(dy))
	if (steps < 3)
		return FALSE
	if (x0 < 1 || x0 > width || y0 < 1 || y0 > height || x1 < 1 || x1 > width || y1 < 1 || y1 > height)
		return FALSE
	var/eye = grid[(y0 - 1) * width + x0] * relief + eye_level
	var/rise = grid[(y1 - 1) * width + x1] * relief + target_top + allowance - eye
	for (var/n in 2 to steps - 1)
		var/t = n / steps
		var/sx = x0 + round(dx * t + 0.5)
		var/sy = y0 + round(dy * t + 0.5)
		if (sx >= 1 && sx <= width && sy >= 1 && sy <= height)
			if (grid[(sy - 1) * width + sx] * relief > eye + rise * t + LOS_TERRAIN_EPSILON)
				return TRUE
	return FALSE
