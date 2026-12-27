// Game-neutral wall-shadow bitmask projection and non-overlapping rectangle
// decomposition. Operates on integer bit-row lists and returns plain numbers
// with zero /image, /icon, or game-type dependencies.

/// Projects an axis-aligned footprint box (list of x1, y1, x2, y2 in tile units) by (dx, dy) onto recipient tile (x, y). Returns a list of samples integer bit-rows, or null when empty.
/proc/shadow_wall_project_tile(x, y, dx, dy, list/box, samples = SHADOW_WALL_SAMPLES)
	if (!box || box.len < 4 || samples <= 0)
		return null
	var/list/rows = new /list(samples)
	var/has_pixels = FALSE
	var/b1 = box[1]
	var/b2 = box[2]
	var/b3 = box[3]
	var/b4 = box[4]
	var/inv_dx = dx ? 1 / dx : 0
	var/inv_dy = dy ? 1 / dy : 0
	var/step = 1 / samples
	for (var/sy in 1 to samples)
		var/py = y - 0.5 + (sy - 0.5) * step
		var/y_first = 0
		var/y_last = 1
		if (dy)
			var/ya = (py - b2) * inv_dy
			var/yb = (py - b4) * inv_dy
			y_first = max(0, min(ya, yb))
			y_last = min(1, max(ya, yb))
			if (y_first > y_last)
				continue
		else if (py < b2 || py > b4)
			continue
		var/row_bits = 0
		for (var/sx in 1 to samples)
			var/px = x - 0.5 + (sx - 0.5) * step
			var/first = y_first
			var/last = y_last
			if (dx)
				var/a = (px - b1) * inv_dx
				var/b = (px - b3) * inv_dx
				first = max(first, min(a, b))
				last = min(last, max(a, b))
			else if (px < b1 || px > b3)
				continue
			if (first <= last)
				row_bits |= 1 << (sx - 1)
		if (row_bits)
			rows[sy] = row_bits
			has_pixels = TRUE
	return has_pixels ? rows : null

/// Combines bit-row mask overlay onto base (creating a copy of overlay when base is null) and returns the union mask.
/proc/shadow_wall_combine_masks(list/base, list/overlay, samples = SHADOW_WALL_SAMPLES)
	if (!overlay)
		return base
	if (!base)
		return overlay.Copy()
	for (var/i in 1 to samples)
		base[i] |= overlay[i]
	return base

/// Decomposes a bit-row shadow mask into non-overlapping rectangles: returns list(list(x, y, width, height), ...) in 1-based sample coordinates.
/proc/shadow_wall_stamp_rects(list/rows, samples = SHADOW_WALL_SAMPLES)
	. = list()
	if (!rows)
		return
	var/list/left = rows.Copy()
	for (var/y in 1 to samples)
		var/x = 1
		while (x <= samples)
			if (!(left[y] & (1 << (x - 1))))
				x++
				continue
			var/width = 1
			while (x + width <= samples && (left[y] & (1 << (x + width - 1))))
				width++
			var/run = ((1 << width) - 1) << (x - 1)
			var/height = 1
			while (y + height <= samples && (left[y + height] & run) == run)
				left[y + height] &= ~run
				height++
			. += list(list(x, y, width, height))
			x += width
