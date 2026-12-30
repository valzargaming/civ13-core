// Pure 2D exact-contact Separating Axis Theorem (SAT) geometric line-of-sight
// primitives and a per-capture spatial blocker grid.
//
// Coordinates are eye-relative so float32 products stay small on large maps.
// Closed contact blocks; no epsilon opens a corner crack. Co-located roots on
// the same native tile share that tile's visibility while blockers on other
// tiles occlude normally.

#define CORE_HAS_LOS_GEOMETRY 1

#ifndef LOS_DENY
#define LOS_DENY 0
#define LOS_WORLD 1
#define LOS_SURFACE 2
#endif

#ifndef LOS_TERRAIN_EPSILON
#define LOS_TERRAIN_EPSILON 0.001
#endif

/// Returns TRUE when the axis (nx, ny) strictly separates triangle (ex, ey)-(ax, ay)-(bx, by) from the closed unit square at (cx, cy).
/proc/los_axis_separates(nx, ny, ex, ey, ax, ay, bx, by, cx, cy)
	var/p = nx * ex + ny * ey
	var/q = nx * ax + ny * ay
	var/r = nx * bx + ny * by
	var/center = nx * cx + ny * cy
	var/radius = (abs(nx) + abs(ny)) * 0.5
	return max(p, q, r) < center - radius || center + radius < min(p, q, r)

/// Returns TRUE when the closed triangle (ex, ey)-(ax, ay)-(bx, by) touches the closed unit square at (cx, cy).
/proc/los_triangle_hits_cell(ex, ey, ax, ay, bx, by, cx, cy)
	if (los_axis_separates(1, 0, ex, ey, ax, ay, bx, by, cx, cy))
		return FALSE
	if (los_axis_separates(0, 1, ex, ey, ax, ay, bx, by, cx, cy))
		return FALSE
	if (los_axis_separates(ey - ay, ax - ex, ex, ey, ax, ay, bx, by, cx, cy))
		return FALSE
	if (los_axis_separates(ay - by, bx - ax, ex, ey, ax, ay, bx, by, cx, cy))
		return FALSE
	if (los_axis_separates(by - ey, ex - bx, ex, ey, ax, ay, bx, by, cx, cy))
		return FALSE
	return TRUE

/// SAT axis test for conv(eye, target square of half_size) against the closed unit square at (cx, cy).
/proc/los_hull_axis_separates(nx, ny, ex, ey, tx, ty, half_size, cx, cy)
	var/eye = nx * ex + ny * ey
	var/target = nx * tx + ny * ty
	var/extent = abs(nx) + abs(ny)
	var/target_radius = extent * half_size
	var/cell = nx * cx + ny * cy
	var/cell_radius = extent * 0.5
	return max(eye, target + target_radius) < cell - cell_radius || cell + cell_radius < min(eye, target - target_radius)

/// Returns TRUE when conv((ex, ey), square at (tx, ty) with half_size) touches the closed unit square at (cx, cy).
/proc/los_footprint_hits_cell(ex, ey, tx, ty, half_size, cx, cy)
	if (max(ex, tx + half_size) < cx - 0.5 || min(ex, tx - half_size) > cx + 0.5 || max(ey, ty + half_size) < cy - 0.5 || min(ey, ty - half_size) > cy + 0.5)
		return FALSE
	if (los_hull_axis_separates(ey - ty + half_size, tx - half_size - ex, ex, ey, tx, ty, half_size, cx, cy))
		return FALSE
	if (!half_size)
		return TRUE
	if (los_hull_axis_separates(ey - ty + half_size, tx + half_size - ex, ex, ey, tx, ty, half_size, cx, cy))
		return FALSE
	if (los_hull_axis_separates(ey - ty - half_size, tx + half_size - ex, ex, ey, tx, ty, half_size, cx, cy))
		return FALSE
	if (los_hull_axis_separates(ey - ty - half_size, tx - half_size - ex, ex, ey, tx, ty, half_size, cx, cy))
		return FALSE
	return TRUE

/// Returns TRUE when blocker (cx, cy) on native tile (blocker_tile_x, blocker_tile_y) occludes eye-relative target (tx, ty) on (target_tile_x, target_tile_y).
/proc/los_target_blocked(tx, ty, cx, cy, target_tile_x, target_tile_y, blocker_tile_x, blocker_tile_y, opaque_target)
	if (target_tile_x == blocker_tile_x && target_tile_y == blocker_tile_y)
		return FALSE
	if (opaque_target)
		return los_footprint_hits_cell(0, 0, tx, ty, 0, cx, cy)
	return los_footprint_hits_cell(0, 0, tx, ty, 0.25, cx, cy)

/// Returns the 4-tile spatial bin index for an eye-relative coordinate.
/proc/los_bucket_index(coordinate)
	return round(coordinate / 4)

/// Returns the lowest 4-tile bin index reachable by a hull from 0 to target_coordinate +/- half_size expanded by 0.5.
/proc/los_bucket_lower(target_coordinate, half_size)
	return los_bucket_index(min(0, target_coordinate - half_size) - 0.5)

/// Returns the highest 4-tile bin index reachable by a hull from 0 to target_coordinate +/- half_size expanded by 0.5.
/proc/los_bucket_upper(target_coordinate, half_size)
	return los_bucket_index(max(0, target_coordinate + half_size) + 0.5)

/// Returns a rational slab interval list(low_num, high_num, positive_den) for segment e..t against c +/- 0.5, or null if disjoint.
/proc/los_ray_axis(e, t, c)
	var/d = 2 * (t - e)
	if (!d)
		if (2 * e < 2 * c - 1 || 2 * e > 2 * c + 1)
			return null
		return list(-1, 2, 1)
	if (d > 0)
		return list(2 * c - 1 - 2 * e, 2 * c + 1 - 2 * e, d)
	return list(2 * e - 2 * c - 1, 2 * e - 2 * c + 1, -d)

/// Returns rational entry parameter list(num, den) where segment (ex, ey)->(tx, ty) enters unit cell (cx, cy), or null if it misses.
/proc/los_ray_entry(ex, ey, tx, ty, cx, cy)
	var/list/u = los_ray_axis(ex, tx, cx)
	var/list/v = los_ray_axis(ey, ty, cy)
	if (!u || !v)
		return null
	var/lo_n = 0
	var/lo_d = 1
	var/hi_n = 1
	var/hi_d = 1
	if (u[1] * lo_d > lo_n * u[3])
		lo_n = u[1]
		lo_d = u[3]
	if (v[1] * lo_d > lo_n * v[3])
		lo_n = v[1]
		lo_d = v[3]
	if (u[2] * hi_d < hi_n * u[3])
		hi_n = u[2]
		hi_d = u[3]
	if (v[2] * hi_d < hi_n * v[3])
		hi_n = v[2]
		hi_d = v[3]
	if (lo_n * hi_d > hi_n * lo_d)
		return null
	return list(lo_n, lo_d)

/// Returns rational shadow interval list(low_n, low_d, high_n, high_d) cast by unit cell (cx, cy) onto an eye-facing edge at positive depth face, or null.
/proc/los_surface_shadow(face, edge_low, edge_high, cx, cy)
	var/near_depth = max(0, cx - 0.5)
	var/far_depth = min(face, cx + 0.5)
	if (far_depth <= 0 || near_depth >= face)
		return null
	var/low_y = cy - 0.5
	var/high_y = cy + 0.5
	var/low_n = low_y
	var/low_d = far_depth
	var/high_n = high_y
	var/high_d = far_depth
	if (low_y < 0)
		low_d = near_depth
		if (!low_d)
			low_n = edge_low
			low_d = face
	if (high_y > 0)
		high_d = near_depth
		if (!high_d)
			high_n = edge_high
			high_d = face
	return list(low_n, low_d, high_n, high_d)

/// One captured blocker cell in eye-relative tile coordinates.
/datum/los_blocker_cell
	var/cell_x = 0
	var/cell_y = 0
	var/tile_x = 0
	var/tile_y = 0
	var/atom/surface_owner = null // owned
	var/owners = 0
	/// Optional absolute top height for height-aware sight; null blocks from any height.
	var/top = null

/// Spatial index over eye-relative blocker cells for fast, exact-contact LoS queries.
/// Static tile-aligned blockers sit in a flat grid walked along the ray hull; moving
/// or multi-cell blockers stay in a small loose list tested on every query.
/datum/los_blocker_grid
	var/eye_x = 0
	var/eye_y = 0
	var/radius_x = 0
	var/radius_y = 0
	var/list/blockers = list()
	var/list/blocker_bins = null
	var/list/blocker_grid = null
	var/list/loose_blockers = null
	var/list/clear_footprints = list()
	var/list/blocking_tiles = null
	var/tmp/list/blocking_tile_grid = null
	var/tmp/list/clear_tile_grid = null
	var/tmp/list/bin_grid = null
	var/tmp/bin_min_x = 0
	var/tmp/bin_min_y = 0
	var/tmp/bin_width = 0
	var/tmp/bin_height = 0
	var/grid_frac_x = 0
	var/grid_frac_y = 0
	var/grid_min_x = 0
	var/grid_min_y = 0
	var/grid_width = 0
	var/grid_height = 0
	var/grid_size = 0
	/// Eye absolute height for optional height-over-blocker checks.
	var/eye_top = 0
	/// Current query target absolute top height (null disables seeing over blockers).
	var/query_top = null

/datum/los_blocker_grid/New(ex = 0, ey = 0, rx = 7, ry = 7)
	..()
	eye_x = ex
	eye_y = ey
	radius_x = rx
	radius_y = ry

/// Adds one eye-relative blocker cell to this grid before index_blockers() is called.
/datum/los_blocker_grid/proc/add_blocker(cell_x, cell_y, tile_x = cell_x, tile_y = cell_y, atom/owner = null, owners = 1, top = null)
	var/datum/los_blocker_cell/B = new
	B.cell_x = cell_x
	B.cell_y = cell_y
	B.tile_x = tile_x
	B.tile_y = tile_y
	B.surface_owner = owner
	B.owners = owners
	B.top = top
	blockers += B
	return B

/// Builds the flat static tile grid and loose blocker list from blockers.
/datum/los_blocker_grid/proc/index_blockers()
	blocker_bins = null
	bin_grid = null
	blocking_tiles = null
	blocking_tile_grid = null
	clear_tile_grid = null
	blocker_grid = null
	loose_blockers = null
	if (blockers.len <= 16)
		return
	grid_frac_x = eye_x - round(eye_x)
	grid_frac_y = eye_y - round(eye_y)
	grid_min_x = round(-radius_x - 2)
	grid_min_y = round(-radius_y - 2)
	grid_width = round(radius_x + 2) - grid_min_x + 1
	grid_height = round(radius_y + 2) - grid_min_y + 1
	blocker_grid = new /list(grid_width * grid_height)
	grid_size = blocker_grid.len
	loose_blockers = list()
	for (var/datum/los_blocker_cell/B in blockers)
		var/kx = round(B.cell_x + grid_frac_x + 0.5)
		var/ky = round(B.cell_y + grid_frac_y + 0.5)
		var/slot = (kx - grid_min_x) * grid_height + (ky - grid_min_y) + 1
		if (B.cell_x != B.tile_x || B.cell_y != B.tile_y || abs(B.cell_x + grid_frac_x - kx) > 0.001 || abs(B.cell_y + grid_frac_y - ky) > 0.001 || ky < grid_min_y || ky >= grid_min_y + grid_height || slot < 1 || slot > grid_size || blocker_grid[slot])
			loose_blockers += B
			continue
		blocker_grid[slot] = B

/// Builds 4-tile spatial bins on demand for surface-edge visibility queries.
/datum/los_blocker_grid/proc/ensure_blocker_bins()
	if (bin_grid || blocker_bins || blockers.len <= 16)
		return bin_grid || blocker_bins
	bin_min_x = los_bucket_index(-radius_x - 6)
	bin_min_y = los_bucket_index(-radius_y - 6)
	var/bin_max_x = los_bucket_index(radius_x + 6)
	var/bin_max_y = los_bucket_index(radius_y + 6)
	bin_width = bin_max_x - bin_min_x + 1
	bin_height = bin_max_y - bin_min_y + 1
	var/total_bins = bin_width * bin_height
	if (total_bins > 0 && total_bins <= 4096)
		bin_grid = new /list(total_bins)
		for (var/datum/los_blocker_cell/B as anything in blockers)
			var/bx = los_bucket_index(B.cell_x)
			var/by = los_bucket_index(B.cell_y)
			if (bx < bin_min_x || bx > bin_max_x || by < bin_min_y || by > bin_max_y)
				if (!blocker_bins)
					blocker_bins = list()
				var/okey = "[bx],[by]"
				var/list/obin = blocker_bins[okey]
				if (!obin)
					obin = list(B)
					blocker_bins[okey] = obin
				else
					obin += B
				continue
			var/slot = (bx - bin_min_x) * bin_height + (by - bin_min_y) + 1
			var/list/bin = bin_grid[slot]
			if (!bin)
				bin_grid[slot] = list(B)
			else
				bin += B
		return bin_grid
	blocker_bins = list()
	for (var/datum/los_blocker_cell/B as anything in blockers)
		var/bin_key = "[los_bucket_index(B.cell_x)],[los_bucket_index(B.cell_y)]"
		var/list/bin = blocker_bins[bin_key]
		if (!bin)
			bin = list(B)
			blocker_bins[bin_key] = bin
		else
			bin += B
	return blocker_bins

/// Returns candidate blocker cells whose 4-tile bins overlap the hull to (tx, ty).
/datum/los_blocker_grid/proc/surface_blockers(tx, ty)
	if (!ensure_blocker_bins())
		return blockers
	var/list/candidates = list()
	var/min_x = los_bucket_lower(tx, 0.5)
	var/max_x = los_bucket_upper(tx, 0.5)
	var/min_y = los_bucket_lower(ty, 0.5)
	var/max_y = los_bucket_upper(ty, 0.5)
	if (bin_grid)
		var/b_max_x = bin_min_x + bin_width - 1
		var/b_max_y = bin_min_y + bin_height - 1
		var/cx_low = max(min_x, bin_min_x)
		var/cx_high = min(max_x, b_max_x)
		var/cy_low = max(min_y, bin_min_y)
		var/cy_high = min(max_y, b_max_y)
		for (var/bx = cx_low, bx <= cx_high, bx++)
			var/col_base = (bx - bin_min_x) * bin_height - bin_min_y + 1
			for (var/by = cy_low, by <= cy_high, by++)
				var/list/bin = bin_grid[col_base + by]
				if (bin)
					candidates += bin
		if (blocker_bins)
			for (var/bx in min_x to max_x)
				for (var/by in min_y to max_y)
					if (bx >= bin_min_x && bx <= b_max_x && by >= bin_min_y && by <= b_max_y)
						continue
					var/list/obin = blocker_bins["[bx],[by]"]
					if (obin)
						candidates += obin
		return candidates
	for (var/bx in min_x to max_x)
		for (var/by in min_y to max_y)
			var/list/bin = blocker_bins["[bx],[by]"]
			if (bin)
				candidates += bin
	return candidates

/// Returns TRUE when the sight line from eye_top to query_top clears blocker B at (tx, ty).
/datum/los_blocker_grid/proc/blocker_height_clears(datum/los_blocker_cell/B, tx, ty)
	if (isnull(query_top) || isnull(B.top))
		return FALSE
	var/length2 = tx * tx + ty * ty
	if (!length2)
		return FALSE
	var/t = clamp((B.cell_x * tx + B.cell_y * ty) / length2, 0, 1)
	return B.top < eye_top + (query_top - eye_top) * t - LOS_TERRAIN_EPSILON

/// Returns TRUE when any indexed blocker occludes eye-relative target (tx, ty) on native tile (target_tile_x, target_tile_y).
/datum/los_blocker_grid/proc/blocks_target(tx, ty, target_tile_x = tx, target_tile_y = ty, opaque_target = FALSE)
	if (!blocker_grid)
		for (var/datum/los_blocker_cell/B in blockers)
			if (los_target_blocked(tx, ty, B.cell_x, B.cell_y, target_tile_x, target_tile_y, B.tile_x, B.tile_y, opaque_target) && !blocker_height_clears(B, tx, ty))
				return TRUE
		return FALSE
	if (loose_blockers.len)
		for (var/datum/los_blocker_cell/B in loose_blockers)
			if (los_target_blocked(tx, ty, B.cell_x, B.cell_y, target_tile_x, target_tile_y, B.tile_x, B.tile_y, opaque_target) && !blocker_height_clears(B, tx, ty))
				return TRUE
	var/half_size = opaque_target ? 0 : 0.25
	var/x_major = abs(tx) >= abs(ty)
	var/tu = x_major ? tx : ty
	var/tv = x_major ? ty : tx
	var/frac_u = x_major ? grid_frac_x : grid_frac_y
	var/frac_v = x_major ? grid_frac_y : grid_frac_x
	var/v_low = min(0, tv - half_size)
	var/v_high = max(0, tv + half_size)
	var/slope_known = abs(tu) > half_size
	var/slope_low = 0
	var/slope_high = 0
	if (slope_known)
		var/s1 = (tv - half_size) / (tu - half_size)
		var/s2 = (tv + half_size) / (tu - half_size)
		var/s3 = (tv - half_size) / (tu + half_size)
		var/s4 = (tv + half_size) / (tu + half_size)
		slope_low = min(s1, s2, s3, s4)
		slope_high = max(s1, s2, s3, s4)
	var/ku_low = -round(-(min(0, tu - half_size) - 0.5 + frac_u - 0.001))
	var/ku_high = round(max(0, tu + half_size) + 0.5 + frac_u + 0.001)
	var/u_min = x_major ? grid_min_x : grid_min_y
	var/v_min = x_major ? grid_min_y : grid_min_x
	var/u_count = x_major ? grid_width : grid_height
	var/v_count = x_major ? grid_height : grid_width
	var/stride = x_major ? 1 : grid_height
	var/u_stride = x_major ? grid_height : 1
	ku_low = max(ku_low, u_min)
	ku_high = min(ku_high, u_min + u_count - 1)
	var/v_max = v_min + v_count - 1
	var/v_offset = v_min * stride
	var/base = (ku_low - u_min) * u_stride - v_offset + 1 - u_stride
	var/slab_low = ku_low - frac_u - 1.5
	for (var/ku = ku_low, ku <= ku_high, ku++)
		base += u_stride
		slab_low += 1
		var/slab_high = slab_low + 1
		var/row_low = v_low
		var/row_high = v_high
		if (slope_known)
			var/low_at_low_slope = slab_low * slope_low
			var/low_at_high_slope = slab_low * slope_high
			var/high_at_low_slope = slab_high * slope_low
			var/high_at_high_slope = slab_high * slope_high
			row_low = max(v_low, min(low_at_low_slope, low_at_high_slope, high_at_low_slope, high_at_high_slope))
			row_high = min(v_high, max(low_at_low_slope, low_at_high_slope, high_at_low_slope, high_at_high_slope))
			if (row_low > row_high)
				continue
		var/kv_low = max(v_min, -round(-(row_low - 0.5 + frac_v - 0.001)))
		var/kv_high = min(v_max, round(row_high + 0.5 + frac_v + 0.001))
		for (var/kv = kv_low, kv <= kv_high, kv++)
			var/datum/los_blocker_cell/B = blocker_grid[base + kv * stride]
			if (B && los_target_blocked(tx, ty, B.cell_x, B.cell_y, target_tile_x, target_tile_y, B.tile_x, B.tile_y, opaque_target) && !blocker_height_clears(B, tx, ty))
				return TRUE
	return FALSE

/// Returns TRUE when at least one of the 8 neighbours of eye-relative tile (target_tile_x, target_tile_y) is open and visible.
/datum/los_blocker_grid/proc/opaque_borders_visible(target_tile_x, target_tile_y)
	if (blocker_grid && target_tile_x == round(target_tile_x) && target_tile_y == round(target_tile_y))
		if (!blocking_tile_grid)
			blocking_tile_grid = new /list(grid_size)
			for (var/datum/los_blocker_cell/B as anything in blockers)
				var/btx = B.tile_x
				var/bty = B.tile_y
				if (btx == round(btx) && bty == round(bty) && btx >= grid_min_x && btx < grid_min_x + grid_width && bty >= grid_min_y && bty < grid_min_y + grid_height)
					blocking_tile_grid[(btx - grid_min_x) * grid_height + (bty - grid_min_y) + 1] = TRUE
				else
					if (!blocking_tiles)
						blocking_tiles = list()
					blocking_tiles["[btx],[bty]"] = TRUE
		if (!clear_tile_grid || !clear_footprints.len)
			if (!clear_footprints.len)
				clear_footprints["__grid_active"] = TRUE
			clear_tile_grid = new /list(grid_size)
		var/max_gx = grid_min_x + grid_width - 1
		var/max_gy = grid_min_y + grid_height - 1
		for (var/dx = -1, dx <= 1, dx++)
			var/nx = target_tile_x + dx
			if (abs(nx) > radius_x + 0.5)
				continue
			var/in_gx = nx >= grid_min_x && nx <= max_gx
			var/col_base = in_gx ? ((nx - grid_min_x) * grid_height - grid_min_y + 1) : 0
			for (var/dy = -1, dy <= 1, dy++)
				if (!dx && !dy)
					continue
				var/ny = target_tile_y + dy
				if (abs(ny) > radius_y + 0.5)
					continue
				if (in_gx && ny >= grid_min_y && ny <= max_gy)
					var/slot = col_base + ny
					if (blocking_tile_grid[slot])
						continue
					var/neighbour = clear_tile_grid[slot]
					if (isnull(neighbour))
						neighbour = blocks_target(nx, ny, nx, ny, FALSE) ? LOS_DENY : LOS_WORLD
						clear_tile_grid[slot] = neighbour
					if (neighbour)
						return TRUE
				else
					if (blocking_tiles && blocking_tiles["[nx],[ny]"])
						continue
					var/neighbour_key = "0|[nx],[ny]|[nx],[ny]"
					var/neighbour = clear_footprints[neighbour_key]
					if (isnull(neighbour))
						neighbour = blocks_target(nx, ny, nx, ny, FALSE) ? LOS_DENY : LOS_WORLD
						clear_footprints[neighbour_key] = neighbour
					if (neighbour)
						return TRUE
		return FALSE
	if (!blocking_tiles)
		blocking_tiles = list()
		for (var/datum/los_blocker_cell/B as anything in blockers)
			blocking_tiles["[B.tile_x],[B.tile_y]"] = TRUE
	for (var/dx in -1 to 1)
		for (var/dy in -1 to 1)
			if (!dx && !dy)
				continue
			var/nx = target_tile_x + dx
			var/ny = target_tile_y + dy
			if (abs(nx) > radius_x + 0.5 || abs(ny) > radius_y + 0.5 || blocking_tiles["[nx],[ny]"])
				continue
			var/neighbour_key = "0|[nx],[ny]|[nx],[ny]"
			var/neighbour = clear_footprints[neighbour_key]
			if (isnull(neighbour))
				neighbour = LOS_WORLD
				if (blocks_target(nx, ny, nx, ny, FALSE))
					neighbour = LOS_DENY
				clear_footprints[neighbour_key] = neighbour
			if (neighbour)
				return TRUE
	return FALSE
