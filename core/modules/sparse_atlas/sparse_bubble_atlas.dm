// Sparse Bubble Atlas (/datum/sparse_bubble_atlas and /datum/atlas_bubble).
//
// Solves BYOND's dense (1, 1)-anchored z-level turf table cost (6.75 bytes per tile slot across
// 1..world.maxx x 1..world.maxy) and idle full-map simulation sweeps across two modes:
//
// 1. SPARSE_ATLAS_MODE_VIRTUAL (streamed / procedural / tile-pack worlds such as 19,968 x 16,128):
//    - Packs disconnected active square clusters into compact physical bubble slots on z,
//      separated by impassable void filler gutters beyond client view and interaction reach.
//    - Maintains a constant integer square offset (off_cx, off_cy) inside each bubble so local
//      Euclidean tile geometry, block(), range(), vehicles, lighting, and 2.5D views work unchanged.
//    - Translates physical (px, py) <-> logical (wx, wy) in O(1) via a 2D slot table.
//    - Re-centers wandering bubbles in-place inside their existing slot once trailing squares unload,
//      expands across contiguous multi-slot spans for wide towns/parties, merges approaching bubbles
//      off-screen before players enter visual range, and shrinks world.maxx x world.maxy back to
//      min_grid x min_grid when empty.
//
// 2. SPARSE_ATLAS_MODE_OVERLAY (fixed .dmm Persistence, continent, ocean, orbit, station, and round maps):
//    - Keeps 1:1 tile coordinates (off_x = 0, off_y = 0) so compiled landmarks, edge crossings, and
//      world-save coordinates never move.
//    - Tracks active player / home / vessel / station interest bubbles and answers O(1)-amortized
//      is_idle(), has_bubble_near(), and cell_active() queries so weather, ocean, and ambient loops
//      hibernate when empty and throttle dormant wilderness cells.

/datum/atlas_bubble
	var/id = 0
	var/z = 1
	var/mode = SPARSE_ATLAS_MODE_VIRTUAL
	// 0-based physical slot span [slot_x1..slot_x2, slot_y1..slot_y2] in VIRTUAL mode.
	var/slot_x1 = 0
	var/slot_y1 = 0
	var/slot_x2 = 0
	var/slot_y2 = 0
	// 0-based physical usable square bounds [phys_cx1..phys_cx2, phys_cy1..phys_cy2].
	var/phys_cx1 = 0
	var/phys_cy1 = 0
	var/phys_cx2 = 0
	var/phys_cy2 = 0
	// Constant translation: pcx = cx + off_cx, px = wx + off_x (0 in OVERLAY mode).
	var/off_cx = 0
	var/off_cy = 0
	var/off_x = 0
	var/off_y = 0
	// Logical square bounds [log_cx1..log_cx2, log_cy1..log_cy2] covered by this bubble.
	var/log_cx1 = 0
	var/log_cy1 = 0
	var/log_cx2 = 0
	var/log_cy2 = 0
	//Logical tile bounds [log_x1..log_x2, log_y1..log_y2] (1-based inclusive).
	var/log_x1 = 1
	var/log_y1 = 1
	var/log_x2 = 1
	var/log_y2 = 1
	// Lazy assoc set "cx,cy" -> TRUE of currently pinned/loaded logical squares in VIRTUAL mode.
	var/list/squares = null
	var/last_active_time = 0

/datum/atlas_bubble/Destroy(force = FALSE)
	squares = null
	return ..()

/// Number of usable squares across this bubble's physical window.
/datum/atlas_bubble/proc/phys_width_sq()
	return max(0, phys_cx2 - phys_cx1 + 1)

/// Number of usable squares up this bubble's physical window.
/datum/atlas_bubble/proc/phys_height_sq()
	return max(0, phys_cy2 - phys_cy1 + 1)

/// Updates derived logical square and tile windows from phys_cx*, off_cx*, and square_size.
/datum/atlas_bubble/proc/sync_bounds(square_size, logical_w, logical_h)
	off_x = off_cx * square_size
	off_y = off_cy * square_size
	log_cx1 = phys_cx1 - off_cx
	log_cy1 = phys_cy1 - off_cy
	log_cx2 = phys_cx2 - off_cx
	log_cy2 = phys_cy2 - off_cy
	log_x1 = max(1, log_cx1 * square_size + 1)
	log_y1 = max(1, log_cy1 * square_size + 1)
	log_x2 = min(logical_w, (log_cx2 + 1) * square_size)
	log_y2 = min(logical_h, (log_cy2 + 1) * square_size)

/// TRUE when logical square (cx, cy) fits inside this bubble's current physical window.
/datum/atlas_bubble/proc/fits_square(cx, cy)
	return cx >= log_cx1 && cx <= log_cx2 && cy >= log_cy1 && cy <= log_cy2

/// Returns list(min_cx, min_cy, max_cx, max_cy) across all currently pinned squares, or null when empty.
/datum/atlas_bubble/proc/pinned_square_bounds()
	if (!length(squares))
		return null
	var/min_x = null
	var/min_y = null
	var/max_x = null
	var/max_y = null
	for (var/key in squares)
		var/comma = findtext(key, ",")
		if (!comma)
			continue
		var/cx = text2num(copytext(key, 1, comma))
		var/cy = text2num(copytext(key, comma + 1))
		if (isnull(min_x) || cx < min_x)
			min_x = cx
		if (isnull(max_x) || cx > max_x)
			max_x = cx
		if (isnull(min_y) || cy < min_y)
			min_y = cy
		if (isnull(max_y) || cy > max_y)
			max_y = cy
	if (isnull(min_x))
		return null
	return list(min_x, min_y, max_x, max_y)


/datum/sparse_bubble_atlas
	var/z = 1
	var/mode = SPARSE_ATLAS_MODE_VIRTUAL
	var/logical_width = 32
	var/logical_height = 32
	var/square_size = SPARSE_ATLAS_DEFAULT_SQUARE
	var/logical_cols = 1
	var/logical_rows = 1
	var/slot_squares = SPARSE_ATLAS_DEFAULT_SLOT_SQUARES
	var/gutter_squares = SPARSE_ATLAS_DEFAULT_GUTTER_SQUARES
	var/merge_gap_squares = SPARSE_ATLAS_DEFAULT_MERGE_GAP
	var/pad_squares = SPARSE_ATLAS_DEFAULT_PAD_SQUARES
	var/min_grid = SPARSE_ATLAS_DEFAULT_MIN_GRID
	var/grid_step = SPARSE_ATLAS_DEFAULT_GRID_STEP
	var/grid_rim = SPARSE_ATLAS_DEFAULT_GRID_RIM
	// Reserved origin gutter in squares so compiled (1..min_grid, 1..min_grid) metadata atoms stay untouched.
	var/origin_squares = 1
	var/next_bubble_id = 0
	// Active /datum/atlas_bubble list.
	var/list/bubbles = null
	// VIRTUAL mode O(1) tables:
	// - slot_map["sx,sy"] -> /datum/atlas_bubble
	// - square_to_bubble["cx,cy"] -> /datum/atlas_bubble
	var/list/slot_map = null
	var/list/square_to_bubble = null
	// Telemetry counters.
	var/tmp/allocations = 0
	var/tmp/recenters = 0
	var/tmp/expansions = 0
	var/tmp/compactions = 0
	var/tmp/merges = 0
	var/tmp/grid_grows = 0
	var/tmp/grid_shrinks = 0
	var/tmp/reentrancy_lock = FALSE
	var/tmp/last_overlay_sync = -1

/datum/sparse_bubble_atlas/New(
	z_level = 1,
	atlas_mode = SPARSE_ATLAS_MODE_VIRTUAL,
	log_w = 0,
	log_h = 0,
	sq_size = SPARSE_ATLAS_DEFAULT_SQUARE,
	slot_sq = SPARSE_ATLAS_DEFAULT_SLOT_SQUARES,
	gutter_sq = SPARSE_ATLAS_DEFAULT_GUTTER_SQUARES,
	min_phys = SPARSE_ATLAS_DEFAULT_MIN_GRID
)
	..()
	z = (isnum(z_level) && z_level >= 1) ? round(z_level) : 1
	mode = isnum(atlas_mode) ? round(atlas_mode) : SPARSE_ATLAS_MODE_VIRTUAL
	square_size = (isnum(sq_size) && sq_size >= 1) ? round(sq_size) : SPARSE_ATLAS_DEFAULT_SQUARE
	slot_squares = (isnum(slot_sq) && slot_sq >= 4) ? round(slot_sq) : SPARSE_ATLAS_DEFAULT_SLOT_SQUARES
	gutter_squares = (isnum(gutter_sq) && gutter_sq >= 1) ? round(gutter_sq) : SPARSE_ATLAS_DEFAULT_GUTTER_SQUARES
	min_grid = (isnum(min_phys) && min_phys >= 1) ? round(min_phys) : SPARSE_ATLAS_DEFAULT_MIN_GRID
	var/w = (isnum(log_w) && log_w >= 1) ? round(log_w) : max(1, world.maxx)
	var/h = (isnum(log_h) && log_h >= 1) ? round(log_h) : max(1, world.maxy)
	configure_dimensions(w, h)

/datum/sparse_bubble_atlas/Destroy(force = FALSE)
	if (bubbles)
		for (var/datum/atlas_bubble/B as anything in bubbles.Copy())
			if (!QDELETED(B))
				qdel(B)
	bubbles = null
	slot_map = null
	square_to_bubble = null
	return ..()

/// Updates logical world dimensions and derived square counts.
/datum/sparse_bubble_atlas/proc/configure_dimensions(log_w, log_h)
	logical_width = max(square_size, round(log_w))
	logical_height = max(square_size, round(log_h))
	logical_cols = max(1, round((logical_width + square_size - 1) / square_size))
	logical_rows = max(1, round((logical_height + square_size - 1) / square_size))
	origin_squares = max(1, round((min_grid + square_size - 1) / square_size))

/// Pitch in squares between adjacent physical slot origins.
/datum/sparse_bubble_atlas/proc/slot_pitch_sq()
	return slot_squares + gutter_squares

/// Integer floor division floor(a / b) for positive b.
/datum/sparse_bubble_atlas/proc/_div_floor(a, b)
	var/q = round(a / b)
	if (q * b > a)
		q--
	return q

/// TRUE when no bubbles or pinned squares are currently active on this atlas.
/datum/sparse_bubble_atlas/proc/is_idle()
	if (mode == SPARSE_ATLAS_MODE_VIRTUAL)
		return !length(bubbles) && !length(square_to_bubble)
	if (mode == SPARSE_ATLAS_MODE_OVERLAY)
		return !length(bubbles)
	return TRUE

/// Number of currently active bubbles.
/datum/sparse_bubble_atlas/proc/bubble_count()
	return length(bubbles)

/// Number of currently pinned logical squares in VIRTUAL mode.
/datum/sparse_bubble_atlas/proc/pinned_square_count()
	return length(square_to_bubble)

// ---------------------------------------------------------------------------
// O(1) Coordinate Translation (VIRTUAL & OVERLAY)

/// Returns the /datum/atlas_bubble owning physical tile (px, py), or null when in a void gutter or unallocated.
/datum/sparse_bubble_atlas/proc/bubble_at_phys_tile(px, py)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/atlas_bubble
#endif
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return length(bubbles) ? bubbles[1] : null
	if (!slot_map || !isnum(px) || !isnum(py))
		return null
	var/ix = round(px)
	var/iy = round(py)
	if (ix <= origin_squares * square_size || iy <= origin_squares * square_size)
		return null
	var/pcx = _div_floor(ix - 1, square_size)
	var/pcy = _div_floor(iy - 1, square_size)
	return bubble_at_phys_square(pcx, pcy)

/// Returns the /datum/atlas_bubble owning 0-based physical square (pcx, pcy), or null when in a gutter.
/datum/sparse_bubble_atlas/proc/bubble_at_phys_square(pcx, pcy)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/atlas_bubble
#endif
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL || !slot_map)
		return null
	if (pcx < origin_squares || pcy < origin_squares)
		return null
	var/pitch = slot_pitch_sq()
	var/sx = _div_floor(pcx - origin_squares, pitch)
	var/sy = _div_floor(pcy - origin_squares, pitch)
	var/datum/atlas_bubble/B = slot_map["[sx],[sy]"]
	if (!B || QDELETED(B))
		return null
	if (pcx < B.phys_cx1 || pcx > B.phys_cx2 || pcy < B.phys_cy1 || pcy > B.phys_cy2)
		return null
	return B

/// Returns the /datum/atlas_bubble currently covering 0-based logical square (cx, cy), or null.
/datum/sparse_bubble_atlas/proc/bubble_for_logical_square(cx, cy)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/atlas_bubble
#endif
	if (!isnum(cx) || !isnum(cy) || cx < 0 || cy < 0 || cx >= logical_cols || cy >= logical_rows)
		return null
	if (square_to_bubble)
		var/datum/atlas_bubble/pinned = square_to_bubble["[round(cx)],[round(cy)]"]
		if (pinned && !QDELETED(pinned))
			return pinned
	if (bubbles)
		for (var/datum/atlas_bubble/B as anything in bubbles)
			if (!QDELETED(B) && B.fits_square(cx, cy))
				return B
	return null

/// Converts physical tile (px, py) to logical world list(wx, wy), or null if (px, py) lies in a void gutter.
/datum/sparse_bubble_atlas/proc/phys_to_world_xy(px, py)
	if (!isnum(px) || !isnum(py))
		return null
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return list(round(px), round(py))
	var/datum/atlas_bubble/B = bubble_at_phys_tile(px, py)
	if (!B)
		return null
	var/wx = round(px) - B.off_x
	var/wy = round(py) - B.off_y
	if (wx < 1 || wy < 1 || wx > logical_width || wy > logical_height)
		return null
	return list(wx, wy)

/// Fast scalar logical world X for physical tile (px, py) (returns px when unmapped or in OVERLAY mode).
/datum/sparse_bubble_atlas/proc/world_x_from_phys(px, py)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL || !isnum(px) || !isnum(py))
		return px
	var/datum/atlas_bubble/B = bubble_at_phys_tile(px, py)
	return B ? (round(px) - B.off_x) : px

/// Fast scalar logical world Y for physical tile (px, py) (returns py when unmapped or in OVERLAY mode).
/datum/sparse_bubble_atlas/proc/world_y_from_phys(px, py)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL || !isnum(px) || !isnum(py))
		return py
	var/datum/atlas_bubble/B = bubble_at_phys_tile(px, py)
	return B ? (round(py) - B.off_y) : py

/// Converts logical world coordinate (wx, wy) to physical list(px, py) when covered by an active bubble,
/// optionally creating/expanding a bubble when create_bubble is TRUE. Returns null if out of bounds or unmapped.
/datum/sparse_bubble_atlas/proc/world_to_phys_xy(wx, wy, create_bubble = FALSE)
	if (!isnum(wx) || !isnum(wy))
		return null
	var/ix = round(wx)
	var/iy = round(wy)
	if (ix < 1 || iy < 1 || ix > logical_width || iy > logical_height)
		return null
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return list(ix, iy)
	var/cx = _div_floor(ix - 1, square_size)
	var/cy = _div_floor(iy - 1, square_size)
	var/datum/atlas_bubble/B = create_bubble ? ensure_bubble_for_square(cx, cy, FALSE) : bubble_for_logical_square(cx, cy)
	if (!B)
		return null
	var/px = ix + B.off_x
	var/py = iy + B.off_y
	if (create_bubble && (px > world.maxx || py > world.maxy))
		ensure_physical_grid(px, py)
	return list(px, py)

/// Resolves logical (wx, wy) to a live physical /turf on z, growing the bubble/grid when create_bubble is TRUE.
/datum/sparse_bubble_atlas/proc/turf_at_world(wx, wy, create_bubble = TRUE)
	var/list/p = world_to_phys_xy(wx, wy, create_bubble)
	if (!p)
		return null
	if (p[1] < 1 || p[2] < 1 || p[1] > world.maxx || p[2] > world.maxy)
		if (!create_bubble)
			return null
		ensure_physical_grid(p[1], p[2])
	return locate(p[1], p[2], z)

/// Returns physical 1-based left tile X of logical square S = (cx, cy) inside its owning bubble (or cx*sq+1 fallback).
/datum/sparse_bubble_atlas/proc/square_phys_left(cx, cy)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return cx * square_size + 1
	var/datum/atlas_bubble/B = bubble_for_logical_square(cx, cy)
	if (!B)
		return cx * square_size + 1
	return (cx + B.off_cx) * square_size + 1

/// Returns physical 1-based bottom tile Y of logical square S = (cx, cy) inside its owning bubble (or cy*sq+1 fallback).
/datum/sparse_bubble_atlas/proc/square_phys_bottom(cx, cy)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return cy * square_size + 1
	var/datum/atlas_bubble/B = bubble_for_logical_square(cx, cy)
	if (!B)
		return cy * square_size + 1
	return (cy + B.off_cy) * square_size + 1

// ---------------------------------------------------------------------------
// Physical Slot Allocator, Dynamic Re-centering, Expansion, and Off-screen Merge

/// Registers B across its (slot_x1..slot_x2, slot_y1..slot_y2) rectangle in slot_map and computes phys_cx*.
/datum/sparse_bubble_atlas/proc/_bind_bubble_slots(datum/atlas_bubble/B, sx1, sy1, sx2, sy2)
	if (!slot_map)
		slot_map = list()
	var/pitch = slot_pitch_sq()
	B.slot_x1 = sx1
	B.slot_y1 = sy1
	B.slot_x2 = sx2
	B.slot_y2 = sy2
	B.phys_cx1 = origin_squares + sx1 * pitch
	B.phys_cy1 = origin_squares + sy1 * pitch
	B.phys_cx2 = origin_squares + sx2 * pitch + slot_squares - 1
	B.phys_cy2 = origin_squares + sy2 * pitch + slot_squares - 1
	for (var/sx in sx1 to sx2)
		for (var/sy in sy1 to sy2)
			slot_map["[sx],[sy]"] = B

/// Removes B from slot_map across its current (slot_x1..slot_x2, slot_y1..slot_y2) rectangle.
/datum/sparse_bubble_atlas/proc/_unbind_bubble_slots(datum/atlas_bubble/B)
	if (!slot_map || !B)
		return
	for (var/sx in B.slot_x1 to B.slot_x2)
		for (var/sy in B.slot_y1 to B.slot_y2)
			var/key = "[sx],[sy]"
			if (slot_map[key] == B)
				slot_map -= key

/// TRUE when every slot in (sx1..sx2, sy1..sy2) is free (or already owned by ignore_bubble).
/datum/sparse_bubble_atlas/proc/_slots_free(sx1, sy1, sx2, sy2, datum/atlas_bubble/ignore_bubble = null)
	if (sx1 < 0 || sy1 < 0 || sx2 < sx1 || sy2 < sy1)
		return FALSE
	if (!slot_map)
		return TRUE
	for (var/sx in sx1 to sx2)
		for (var/sy in sy1 to sy2)
			var/datum/atlas_bubble/owner = slot_map["[sx],[sy]"]
			if (owner && !QDELETED(owner) && owner != ignore_bubble)
				return FALSE
	return TRUE

/// Finds the most compact free contiguous slot rectangle of size span_x x span_y (minimizing max physical coordinate).
/datum/sparse_bubble_atlas/proc/_find_free_slot_span(span_x = 1, span_y = 1, datum/atlas_bubble/ignore_bubble = null)
	var/wx = max(1, round(span_x))
	var/wy = max(1, round(span_y))
	// Search outward by shell radius max(sx + wx, sy + wy) so physical world.maxx x world.maxy stays nearly square and minimal.
	for (var/ring in 0 to 64)
		for (var/sy in 0 to ring)
			for (var/sx in 0 to ring)
				if (max(sx, sy) != ring)
					continue
				if (_slots_free(sx, sy, sx + wx - 1, sy + wy - 1, ignore_bubble))
					return list(sx, sy, sx + wx - 1, sy + wy - 1)
	return list(0, 0, wx - 1, wy - 1)

/// Computes an offset (off_cx, off_cy) centering logical square range (req_cx1..req_cx2, req_cy1..req_cy2)
/// inside physical square range (pcx1..pcx2, pcy1..pcy2), clamped to 0..logical_cols-1.
/datum/sparse_bubble_atlas/proc/_centered_offsets(req_cx1, req_cy1, req_cx2, req_cy2, pcx1, pcy1, pcx2, pcy2)
	var/pw = pcx2 - pcx1 + 1
	var/ph = pcy2 - pcy1 + 1
	var/rw = req_cx2 - req_cx1 + 1
	var/rh = req_cy2 - req_cy1 + 1
	var/slack_x = max(0, round((pw - rw) / 2))
	var/slack_y = max(0, round((ph - rh) / 2))
	var/log_start_x = clamp(req_cx1 - slack_x, 0, max(0, logical_cols - pw))
	var/log_start_y = clamp(req_cy1 - slack_y, 0, max(0, logical_rows - ph))
	// Guarantee req_cx1..req_cx2 is covered even near the upper logical edge.
	if (log_start_x > req_cx1)
		log_start_x = req_cx1
	if (log_start_x + pw - 1 < req_cx2)
		log_start_x = req_cx2 - pw + 1
	if (log_start_y > req_cy1)
		log_start_y = req_cy1
	if (log_start_y + ph - 1 < req_cy2)
		log_start_y = req_cy2 - ph + 1
	return list(pcx1 - log_start_x, pcy1 - log_start_y)

/// Minimum slot span required to hold width_sq squares across (slot_squares per slot + absorbed internal gutters).
/datum/sparse_bubble_atlas/proc/_slots_needed_for_squares(count_sq)
	if (count_sq <= slot_squares)
		return 1
	var/pitch = slot_pitch_sq()
	var/extra = count_sq - slot_squares
	return 1 + round((extra + pitch - 1) / pitch)

/// Quantizes a required physical tile coordinate up to step_override (default grid_step), or min_grid.
/datum/sparse_bubble_atlas/proc/_quantize_phys(need_tiles, step_override = 0)
	if (need_tiles <= min_grid)
		return min_grid
	var/step_tiles = (isnum(step_override) && step_override >= 1) ? round(step_override) : grid_step
	return round((need_tiles + step_tiles - 1) / step_tiles) * step_tiles

/// Public dimension quantizer for callers matching the atlas's physical grid stepping.
/datum/sparse_bubble_atlas/proc/quantize_dim(need_tiles, step_override = 0)
	return _quantize_phys(need_tiles, step_override)

/// Grows world.maxx and world.maxy on demand to cover physical tile (need_px, need_py) plus outer gutter/rim.
/datum/sparse_bubble_atlas/proc/ensure_physical_grid(need_px, need_py)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return FALSE
	var/tx = _quantize_phys(max(min_grid, round(need_px) + grid_rim))
	var/ty = _quantize_phys(max(min_grid, round(need_py) + grid_rim))
	if (tx <= world.maxx && ty <= world.maxy)
		return FALSE
	var/old_x = world.maxx
	var/old_y = world.maxy
	var/target_x = max(world.maxx, tx)
	var/target_y = max(world.maxy, ty)
	var/datum/core_hooks/hooks = core_hooks()
	hooks.sparse_atlas_before_grid_resize(z, old_x, old_y, target_x, target_y)
	if (target_y < target_x)
		if (world.maxy != target_y)
			world.maxy = target_y
		if (world.maxx != target_x)
			world.maxx = target_x
	else
		if (world.maxx != target_x)
			world.maxx = target_x
		if (world.maxy != target_y)
			world.maxy = target_y
	grid_grows++
	hooks.sparse_atlas_on_grid_resized(z, old_x, old_y, world.maxx, world.maxy)
	return TRUE

/// Computes the tightest quantized physical list(want_maxx, want_maxy) covering all active bubbles on z.
/datum/sparse_bubble_atlas/proc/active_physical_bounds()
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL || !length(bubbles))
		return list(min_grid, min_grid)
	var/max_pcx = 0
	var/max_pcy = 0
	for (var/datum/atlas_bubble/B as anything in bubbles)
		if (QDELETED(B))
			continue
		max_pcx = max(max_pcx, B.phys_cx2 + gutter_squares)
		max_pcy = max(max_pcy, B.phys_cy2 + gutter_squares)
	if (!max_pcx && !max_pcy)
		return list(min_grid, min_grid)
	var/px = (max_pcx + 1) * square_size
	var/py = (max_pcy + 1) * square_size
	return list(_quantize_phys(max(min_grid, px)), _quantize_phys(max(min_grid, py)))

/// Releases any VIRTUAL bubbles that have zero pinned squares and shrinks world.maxx/world.maxy when force is TRUE.
/datum/sparse_bubble_atlas/proc/prune_and_shrink(force_shrink = FALSE, extra_max_px = 0, extra_max_py = 0)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return FALSE
	if (bubbles)
		for (var/datum/atlas_bubble/B as anything in bubbles.Copy())
			if (QDELETED(B))
				bubbles -= B
				continue
			if (!length(B.squares))
				_unbind_bubble_slots(B)
				bubbles -= B
				qdel(B)
	if (!force_shrink)
		return FALSE
	var/list/bounds = active_physical_bounds()
	var/want_x = max(bounds[1], extra_max_px > 0 ? _quantize_phys(extra_max_px) : min_grid)
	var/want_y = max(bounds[2], extra_max_py > 0 ? _quantize_phys(extra_max_py) : min_grid)
	if (want_x >= world.maxx && want_y >= world.maxy)
		return FALSE
	var/old_x = world.maxx
	var/old_y = world.maxy
	var/datum/core_hooks/hooks = core_hooks()
	hooks.sparse_atlas_before_grid_resize(z, old_x, old_y, min(old_x, want_x), min(old_y, want_y))
	if (want_y < world.maxy)
		world.maxy = want_y
	if (want_x < world.maxx)
		world.maxx = want_x
	grid_shrinks++
	hooks.sparse_atlas_on_grid_resized(z, old_x, old_y, world.maxx, world.maxy)
	return TRUE

/// Relocates all pinned squares of B from (old_off_cx, old_off_cy) to (new_off_cx, new_off_cy) in topological
/// non-overlapping order so even overlapping in-slot shifts never clobber a live square.
/datum/sparse_bubble_atlas/proc/_shift_bubble_squares(datum/atlas_bubble/B, old_off_cx, old_off_cy, new_off_cx, new_off_cy)
	var/dcx = new_off_cx - old_off_cx
	var/dcy = new_off_cy - old_off_cy
	if (!dcx && !dcy)
		return
	if (!length(B.squares))
		return
	// Ensure destination physical grid exists BEFORE moving the first square.
	var/max_dst_px = (B.phys_cx2 + gutter_squares + 1) * square_size
	var/max_dst_py = (B.phys_cy2 + gutter_squares + 1) * square_size
	ensure_physical_grid(max_dst_px, max_dst_py)

	// Collect and sort pinned (cx, cy) opposite to shift vector (dcx, dcy) so every destination square is empty filler.
	var/list/coords = list()
	for (var/key in B.squares)
		var/comma = findtext(key, ",")
		if (!comma)
			continue
		coords += list(list(text2num(copytext(key, 1, comma)), text2num(copytext(key, comma + 1))))
	// Simple insertion sort (typically 16..64 squares per bubble).
	for (var/i = 2, i <= coords.len, i++)
		var/list/cur = coords[i]
		var/j = i - 1
		while (j >= 1)
			var/list/prev = coords[j]
			var/swap = FALSE
			if (dcy > 0)
				swap = prev[2] < cur[2]
			else if (dcy < 0)
				swap = prev[2] > cur[2]
			if (!swap && prev[2] == cur[2])
				if (dcx > 0)
					swap = prev[1] < cur[1]
				else if (dcx < 0)
					swap = prev[1] > cur[1]
			if (!swap)
				break
			coords[j + 1] = prev
			j--
		coords[j + 1] = cur

	var/datum/core_hooks/hooks = core_hooks()
	var/old_x1 = (B.phys_cx1) * square_size + 1
	var/old_y1 = (B.phys_cy1) * square_size + 1
	// Compute old physical envelope across the squares being shifted for off-square entity relocation.
	var/min_old_px = null
	var/min_old_py = null
	var/max_old_px = null
	var/max_old_py = null
	for (var/list/pair as anything in coords)
		var/cx = pair[1]
		var/cy = pair[2]
		var/old_px0 = (cx + old_off_cx) * square_size + 1
		var/old_py0 = (cy + old_off_cy) * square_size + 1
		var/new_px0 = (cx + new_off_cx) * square_size + 1
		var/new_py0 = (cy + new_off_cy) * square_size + 1
		min_old_px = isnull(min_old_px) ? old_px0 : min(min_old_px, old_px0)
		min_old_py = isnull(min_old_py) ? old_py0 : min(min_old_py, old_py0)
		max_old_px = isnull(max_old_px) ? (old_px0 + square_size - 1) : max(max_old_px, old_px0 + square_size - 1)
		max_old_py = isnull(max_old_py) ? (old_py0 + square_size - 1) : max(max_old_py, old_py0 + square_size - 1)
		hooks.sparse_atlas_relocate_square(z, cx, cy, old_px0, old_py0, new_px0, new_py0, square_size)
	var/ used_x1 = isnull(min_old_px) ? old_x1 : min_old_px
	var/ used_y1 = isnull(min_old_py) ? old_y1 : min_old_py
	hooks.sparse_atlas_on_bubble_shifted(z, B, dcx * square_size, dcy * square_size, used_x1, used_y1, max_old_px || used_x1, max_old_py || used_y1)

/// Re-centers or expands bubble B so it covers logical square range (req_cx1..req_cx2, req_cy1..req_cy2).
/datum/sparse_bubble_atlas/proc/_accommodate_in_bubble(datum/atlas_bubble/B, req_cx1, req_cy1, req_cx2, req_cy2)
	var/list/pbounds = B.pinned_square_bounds()
	var/u_cx1 = pbounds ? min(pbounds[1], req_cx1) : req_cx1
	var/u_cy1 = pbounds ? min(pbounds[2], req_cy1) : req_cy1
	var/u_cx2 = pbounds ? max(pbounds[3], req_cx2) : req_cx2
	var/u_cy2 = pbounds ? max(pbounds[4], req_cy2) : req_cy2
	if (u_cx1 >= B.log_cx1 && u_cx2 <= B.log_cx2 && u_cy1 >= B.log_cy1 && u_cy2 <= B.log_cy2)
		return TRUE

	var/datum/core_hooks/hooks = core_hooks()
	var/has_pinned = length(B.squares) > 0
	var/can_reloc = !has_pinned || (!reentrancy_lock && hooks.sparse_atlas_can_relocate_bubble(z, B))

	var/need_w = u_cx2 - u_cx1 + 1
	var/need_h = u_cy2 - u_cy1 + 1
	// Scale directional padding down inside a 1x1 micro-slot so solo players and safehouses
	// fit in one slot without spilling into a 2x2 multi-slot allocation prematurely.
	var/eff_pad_x = pad_squares
	var/eff_pad_y = pad_squares
	if (need_w <= slot_squares - 2 && need_h <= slot_squares - 2)
		eff_pad_x = min(pad_squares, max(1, round((slot_squares - need_w) / 2)))
		eff_pad_y = min(pad_squares, max(1, round((slot_squares - need_h) / 2)))
	var/pad_cx1 = max(0, u_cx1 - eff_pad_x)
	var/pad_cy1 = max(0, u_cy1 - eff_pad_y)
	var/pad_cx2 = min(logical_cols - 1, u_cx2 + eff_pad_x)
	var/pad_cy2 = min(logical_rows - 1, u_cy2 + eff_pad_y)

	// Fast path 1: Everything still fits inside B's CURRENT physical slot span! Re-center in-place (zero slot or grid growth!).
	if (can_reloc && need_w <= B.phys_width_sq() && need_h <= B.phys_height_sq())
		reentrancy_lock = TRUE
		var/old_off_cx = B.off_cx
		var/old_off_cy = B.off_cy
		var/fit_cx1 = (pad_cx2 - pad_cx1 + 1 <= B.phys_width_sq()) ? pad_cx1 : u_cx1
		var/fit_cx2 = (pad_cx2 - pad_cx1 + 1 <= B.phys_width_sq()) ? pad_cx2 : u_cx2
		var/fit_cy1 = (pad_cy2 - pad_cy1 + 1 <= B.phys_height_sq()) ? pad_cy1 : u_cy1
		var/fit_cy2 = (pad_cy2 - pad_cy1 + 1 <= B.phys_height_sq()) ? pad_cy2 : u_cy2
		var/list/offs = _centered_offsets(fit_cx1, fit_cy1, fit_cx2, fit_cy2, B.phys_cx1, B.phys_cy1, B.phys_cx2, B.phys_cy2)
		B.off_cx = offs[1]
		B.off_cy = offs[2]
		B.sync_bounds(square_size, logical_width, logical_height)
		_shift_bubble_squares(B, old_off_cx, old_off_cy, B.off_cx, B.off_cy)
		recenters++
		reentrancy_lock = FALSE
		return TRUE

	// Fast path 2: Extend B east and/or north into adjacent free slots WITHOUT changing (off_cx, off_cy)
	// (used when active squares exceed current slot width/height, or while a square is mid-build).
	if (u_cx1 >= B.log_cx1 && u_cy1 >= B.log_cy1)
		var/east_need_sq = (u_cx2 + B.off_cx) - B.phys_cx1 + 1
		var/north_need_sq = (u_cy2 + B.off_cy) - B.phys_cy1 + 1
		var/grow_sx2 = B.slot_x1 + _slots_needed_for_squares(max(B.phys_width_sq(), east_need_sq)) - 1
		var/grow_sy2 = B.slot_y1 + _slots_needed_for_squares(max(B.phys_height_sq(), north_need_sq)) - 1
		if (_slots_free(B.slot_x1, B.slot_y1, grow_sx2, grow_sy2, B))
			_unbind_bubble_slots(B)
			_bind_bubble_slots(B, B.slot_x1, B.slot_y1, grow_sx2, grow_sy2)
			B.sync_bounds(square_size, logical_width, logical_height)
			ensure_physical_grid((B.phys_cx2 + gutter_squares + 1) * square_size, (B.phys_cy2 + gutter_squares + 1) * square_size)
			expansions++
			return TRUE

	if (!can_reloc)
		return FALSE

	reentrancy_lock = TRUE
	var/old_off_cx = B.off_cx
	var/old_off_cy = B.off_cy

	// Path 3: Allocate a wider contiguous multi-slot span [sx1..sx2, sy1..sy2] and relocate B into it.
	var/span_x = _slots_needed_for_squares(max(need_w, pad_cx2 - pad_cx1 + 1))
	var/span_y = _slots_needed_for_squares(max(need_h, pad_cy2 - pad_cy1 + 1))
	var/list/span = _find_free_slot_span(span_x, span_y, B)
	_unbind_bubble_slots(B)
	_bind_bubble_slots(B, span[1], span[2], span[3], span[4])
	var/list/new_offs = _centered_offsets(pad_cx1, pad_cy1, pad_cx2, pad_cy2, B.phys_cx1, B.phys_cy1, B.phys_cx2, B.phys_cy2)
	B.off_cx = new_offs[1]
	B.off_cy = new_offs[2]
	B.sync_bounds(square_size, logical_width, logical_height)
	ensure_physical_grid((B.phys_cx2 + gutter_squares + 1) * square_size, (B.phys_cy2 + gutter_squares + 1) * square_size)
	_shift_bubble_squares(B, old_off_cx, old_off_cy, B.off_cx, B.off_cy)
	expansions++
	reentrancy_lock = FALSE
	return TRUE

/// Merges bubble B2 into B1 so approaching clusters share one contiguous Euclidean coordinate offset off-screen.
/datum/sparse_bubble_atlas/proc/merge_bubbles(datum/atlas_bubble/B1, datum/atlas_bubble/B2)
	if (!B1 || !B2 || B1 == B2 || QDELETED(B1) || QDELETED(B2) || mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return B1
	var/datum/core_hooks/hooks = core_hooks()
	if (reentrancy_lock || !hooks.sparse_atlas_can_relocate_bubble(z, B1) || !hooks.sparse_atlas_can_relocate_bubble(z, B2))
		return B1
	// Keep the larger bubble as B1 so fewer live squares move.
	if (length(B2.squares) > length(B1.squares))
		var/datum/atlas_bubble/tmp = B1
		B1 = B2
		B2 = tmp

	var/list/b1 = B1.pinned_square_bounds() || list(B1.log_cx1, B1.log_cy1, B1.log_cx2, B1.log_cy2)
	var/list/b2 = B2.pinned_square_bounds() || list(B2.log_cx1, B2.log_cy1, B2.log_cx2, B2.log_cy2)
	var/u_cx1 = min(b1[1], b2[1])
	var/u_cy1 = min(b1[2], b2[2])
	var/u_cx2 = max(b1[3], b2[3])
	var/u_cy2 = max(b1[4], b2[4])

	// First ensure B1's physical window covers the combined logical envelope B1 U B2.
	if (!_accommodate_in_bubble(B1, u_cx1, u_cy1, u_cx2, u_cy2))
		return B1

	reentrancy_lock = TRUE
	// Now B2's destination physical coordinates inside B1 are guaranteed disjoint from B2's own slot!
	var/b2_old_off_cx = B2.off_cx
	var/b2_old_off_cy = B2.off_cy
	if (length(B2.squares))
		_shift_bubble_squares(B2, b2_old_off_cx, b2_old_off_cy, B1.off_cx, B1.off_cy)
		for (var/key in B2.squares)
			LAZYSET(B1.squares, key, TRUE)
			if (square_to_bubble)
				square_to_bubble[key] = B1
		B2.squares = null
	_unbind_bubble_slots(B2)
	if (bubbles)
		bubbles -= B2
	merges++
	qdel(B2)
	reentrancy_lock = FALSE
	return B1

/// Minimum Chebyshev distance in squares between logical square (cx, cy) and bubble B's active squares (or window).
/datum/sparse_bubble_atlas/proc/_distance_to_bubble_sq(datum/atlas_bubble/B, cx, cy)
	var/list/pb = B.pinned_square_bounds()
	var/x1 = pb ? pb[1] : B.log_cx1
	var/y1 = pb ? pb[2] : B.log_cy1
	var/x2 = pb ? pb[3] : B.log_cx2
	var/y2 = pb ? pb[4] : B.log_cy2
	var/dx = cx < x1 ? (x1 - cx) : (cx > x2 ? (cx - x2) : 0)
	var/dy = cy < y1 ? (y1 - cy) : (cy > y2 ? (cy - y2) : 0)
	return max(dx, dy)

/// Ensures an active bubble covers logical square (cx, cy), merging approaching bubbles when within merge_gap_squares.
/// When pin is TRUE, marks (cx, cy) as resident so the bubble cannot be pruned until unpin_square(cx, cy).
/datum/sparse_bubble_atlas/proc/ensure_bubble_for_square(cx, cy, pin = TRUE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/atlas_bubble
#endif
	if (!isnum(cx) || !isnum(cy))
		return null
	var/icx = round(cx)
	var/icy = round(cy)
	if (icx < 0 || icy < 0 || icx >= logical_cols || icy >= logical_rows)
		return null
	var/key = "[icx],[icy]"
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return null

	if (square_to_bubble)
		var/datum/atlas_bubble/existing = square_to_bubble[key]
		if (existing && !QDELETED(existing))
			existing.last_active_time = world.time
			return existing

	// Find all live bubbles within merge_gap_squares (or already containing icx, icy).
	var/list/near = null
	if (bubbles)
		for (var/datum/atlas_bubble/B as anything in bubbles)
			if (QDELETED(B))
				continue
			if (B.fits_square(icx, icy) || _distance_to_bubble_sq(B, icx, icy) <= merge_gap_squares)
				LAZYADD(near, B)

	var/datum/atlas_bubble/chosen = null
	if (length(near))
		chosen = near[1]
		if (near.len > 1)
			for (var/i = 2, i <= near.len, i++)
				var/datum/atlas_bubble/other = near[i]
				if (other && !QDELETED(other) && other != chosen)
					chosen = merge_bubbles(chosen, other)
		if (!chosen.fits_square(icx, icy))
			if (!_accommodate_in_bubble(chosen, icx, icy, icx, icy))
				chosen = null

	if (!chosen)
		// Allocate a fresh 1x1 slot bubble centered on (icx, icy).
		chosen = new /datum/atlas_bubble
		chosen.id = ++next_bubble_id
		chosen.z = z
		chosen.mode = SPARSE_ATLAS_MODE_VIRTUAL
		var/list/span = _find_free_slot_span(1, 1, null)
		_bind_bubble_slots(chosen, span[1], span[2], span[3], span[4])
		var/list/offs = _centered_offsets(icx, icy, icx, icy, chosen.phys_cx1, chosen.phys_cy1, chosen.phys_cx2, chosen.phys_cy2)
		chosen.off_cx = offs[1]
		chosen.off_cy = offs[2]
		chosen.sync_bounds(square_size, logical_width, logical_height)
		LAZYADD(bubbles, chosen)
		allocations++
		ensure_physical_grid((chosen.phys_cx2 + gutter_squares + 1) * square_size, (chosen.phys_cy2 + gutter_squares + 1) * square_size)

	chosen.last_active_time = world.time
	if (pin)
		pin_square(icx, icy, chosen)
	return chosen

/// Marks logical square (cx, cy) as resident inside bubble B (creating/resolving B when omitted).
/datum/sparse_bubble_atlas/proc/pin_square(cx, cy, datum/atlas_bubble/B = null)
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL)
		return null
	var/icx = round(cx)
	var/icy = round(cy)
	if (!B)
		return ensure_bubble_for_square(icx, icy, TRUE)
	var/key = "[icx],[icy]"
	LAZYSET(B.squares, key, TRUE)
	if (!square_to_bubble)
		square_to_bubble = list()
	square_to_bubble[key] = B
	var/max_px = (icx + B.off_cx + 1) * square_size
	var/max_py = (icy + B.off_cy + 1) * square_size
	if (max_px > world.maxx || max_py > world.maxy)
		ensure_physical_grid(max_px, max_py)
	return B

/// Unmarks logical square (cx, cy) when it unloads. Empty bubbles are freed on the next prune_and_shrink().
/datum/sparse_bubble_atlas/proc/unpin_square(cx, cy)
	if (!square_to_bubble)
		return FALSE
	var/key = "[round(cx)],[round(cy)]"
	var/datum/atlas_bubble/B = square_to_bubble[key]
	if (!B)
		return FALSE
	square_to_bubble -= key
	if (!QDELETED(B) && B.squares)
		B.squares -= key
	return TRUE

/// Compacts any multi-slot VIRTUAL bubbles whose pinned squares have shrunk back within a 1x1 micro-slot.
/datum/sparse_bubble_atlas/proc/compact_oversized_bubbles()
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL || !length(bubbles) || reentrancy_lock)
		return 0
	var/datum/core_hooks/hooks = core_hooks()
	var/compacted = 0
	for (var/datum/atlas_bubble/B as anything in bubbles.Copy())
		if (QDELETED(B) || !length(B.squares))
			continue
		if (B.slot_x2 <= B.slot_x1 && B.slot_y2 <= B.slot_y1)
			continue
		var/list/pb = B.pinned_square_bounds()
		if (!pb)
			continue
		var/need_w = pb[3] - pb[1] + 1
		var/need_h = pb[4] - pb[2] + 1
		if (need_w > slot_squares - 2 || need_h > slot_squares - 2)
			continue
		if (reentrancy_lock || !hooks.sparse_atlas_can_relocate_bubble(z, B))
			continue
		var/eff_pad_x = min(pad_squares, max(1, round((slot_squares - need_w) / 2)))
		var/eff_pad_y = min(pad_squares, max(1, round((slot_squares - need_h) / 2)))
		var/pad_cx1 = max(0, pb[1] - eff_pad_x)
		var/pad_cy1 = max(0, pb[2] - eff_pad_y)
		var/pad_cx2 = min(logical_cols - 1, pb[3] + eff_pad_x)
		var/pad_cy2 = min(logical_rows - 1, pb[4] + eff_pad_y)
		reentrancy_lock = TRUE
		var/old_off_cx = B.off_cx
		var/old_off_cy = B.off_cy
		var/list/span = _find_free_slot_span(1, 1, B)
		_unbind_bubble_slots(B)
		_bind_bubble_slots(B, span[1], span[2], span[3], span[4])
		var/list/new_offs = _centered_offsets(pad_cx1, pad_cy1, pad_cx2, pad_cy2, B.phys_cx1, B.phys_cy1, B.phys_cx2, B.phys_cy2)
		B.off_cx = new_offs[1]
		B.off_cy = new_offs[2]
		B.sync_bounds(square_size, logical_width, logical_height)
		ensure_physical_grid((B.phys_cx2 + gutter_squares + 1) * square_size, (B.phys_cy2 + gutter_squares + 1) * square_size)
		_shift_bubble_squares(B, old_off_cx, old_off_cy, B.off_cx, B.off_cy)
		compactions++
		compacted++
		reentrancy_lock = FALSE
	return compacted

/// Proactively checks all active bubbles for overlapping merge margins, edge proximity, or multi-slot compaction.
/datum/sparse_bubble_atlas/proc/maintain_virtual_bubbles()
	if (mode != SPARSE_ATLAS_MODE_VIRTUAL || !length(bubbles) || reentrancy_lock)
		return
	// Merge any pair of bubbles whose pinned squares have approached within merge_gap_squares.
	var/merged_any = TRUE
	while (merged_any && length(bubbles) > 1)
		merged_any = FALSE
		for (var/i = 1, i <= bubbles.len, i++)
			var/datum/atlas_bubble/B1 = bubbles[i]
			if (QDELETED(B1) || !length(B1.squares))
				continue
			var/list/pb1 = B1.pinned_square_bounds()
			if (!pb1)
				continue
			for (var/j = i + 1, j <= bubbles.len, j++)
				var/datum/atlas_bubble/B2 = bubbles[j]
				if (QDELETED(B2) || !length(B2.squares))
					continue
				var/list/pb2 = B2.pinned_square_bounds()
				if (!pb2)
					continue
				var/dx = pb2[1] > pb1[3] ? (pb2[1] - pb1[3]) : (pb1[1] > pb2[3] ? (pb1[1] - pb2[3]) : 0)
				var/dy = pb2[2] > pb1[4] ? (pb2[2] - pb1[4]) : (pb1[2] > pb2[4] ? (pb1[2] - pb2[4]) : 0)
				if (max(dx, dy) <= merge_gap_squares)
					merge_bubbles(B1, B2)
					merged_any = TRUE
					break
			if (merged_any)
				break
	compact_oversized_bubbles()

// ---------------------------------------------------------------------------
// OVERLAY Mode (1:1 Interest-Bubble Tracking & Dormant-Cell Culling)

/// Rebuilds 1:1 interest bubbles from a list of list(x1, y1, x2, y2) boxes (or list(x, y, radius) points),
/// coalescing overlapping or nearby boxes into merged logical interest bubbles.
/datum/sparse_bubble_atlas/proc/sync_overlay_interests(list/boxes, default_radius_tiles = 96)
	if (bubbles)
		for (var/datum/atlas_bubble/old_b as anything in bubbles)
			if (!QDELETED(old_b))
				qdel(old_b)
		bubbles = null
	last_overlay_sync = world.time
	if (!islist(boxes) || !boxes.len)
		return 0

	var/list/rects = list()
	var/rad = max(1, round(default_radius_tiles))
	for (var/entry as anything in boxes)
		if (istype(entry, /atom))
			var/atom/A = entry
			var/turf/T = isturf(A) ? A : (isturf(A.loc) ? A.loc : null)
			if (!T || T.z != z)
				continue
			rects += list(list(
				max(1, T.x - rad),
				max(1, T.y - rad),
				min(logical_width, T.x + rad),
				min(logical_height, T.y + rad),
			))
		else if (islist(entry))
			var/list/L = entry
			if (L.len >= 4 && isnum(L[1]) && isnum(L[2]) && isnum(L[3]) && isnum(L[4]))
				rects += list(list(
					clamp(round(min(L[1], L[3])), 1, logical_width),
					clamp(round(min(L[2], L[4])), 1, logical_height),
					clamp(round(max(L[1], L[3])), 1, logical_width),
					clamp(round(max(L[2], L[4])), 1, logical_height),
				))
			else if (L.len >= 2 && isnum(L[1]) && isnum(L[2]))
				var/r = (L.len >= 3 && isnum(L[3]) && L[3] > 0) ? round(L[3]) : rad
				rects += list(list(
					clamp(round(L[1]) - r, 1, logical_width),
					clamp(round(L[2]) - r, 1, logical_height),
					clamp(round(L[1]) + r, 1, logical_width),
					clamp(round(L[2]) + r, 1, logical_height),
				))

	if (!rects.len)
		return 0

	// Coalesce overlapping or touching interest rectangles (each box already includes its active radius).
	var/changed = TRUE
	while (changed && rects.len > 1)
		changed = FALSE
		for (var/i = 1, i <= rects.len, i++)
			var/list/r1 = rects[i]
			for (var/j = i + 1, j <= rects.len, j++)
				var/list/r2 = rects[j]
				if (r1[3] >= r2[1] && r2[3] >= r1[1] && r1[4] >= r2[2] && r2[4] >= r1[2])
					r1[1] = min(r1[1], r2[1])
					r1[2] = min(r1[2], r2[2])
					r1[3] = max(r1[3], r2[3])
					r1[4] = max(r1[4], r2[4])
					rects.Cut(j, j + 1)
					changed = TRUE
					break
			if (changed)
				break

	for (var/list/R as anything in rects)
		var/datum/atlas_bubble/B = new /datum/atlas_bubble
		B.id = ++next_bubble_id
		B.z = z
		B.mode = SPARSE_ATLAS_MODE_OVERLAY
		B.log_x1 = R[1]
		B.log_y1 = R[2]
		B.log_x2 = R[3]
		B.log_y2 = R[4]
		B.log_cx1 = _div_floor(R[1] - 1, square_size)
		B.log_cy1 = _div_floor(R[2] - 1, square_size)
		B.log_cx2 = _div_floor(R[3] - 1, square_size)
		B.log_cy2 = _div_floor(R[4] - 1, square_size)
		B.phys_cx1 = B.log_cx1
		B.phys_cy1 = B.log_cy1
		B.phys_cx2 = B.log_cx2
		B.phys_cy2 = B.log_cy2
		B.last_active_time = world.time
		LAZYADD(bubbles, B)
	return length(bubbles)

/// TRUE when logical world coordinate (wx, wy) lies within pad_tiles of any active bubble (VIRTUAL or OVERLAY).
/datum/sparse_bubble_atlas/proc/has_bubble_near(wx, wy, pad_tiles = 0)
	if (!length(bubbles) || !isnum(wx) || !isnum(wy))
		return FALSE
	var/pad = isnum(pad_tiles) ? max(0, round(pad_tiles)) : 0
	for (var/datum/atlas_bubble/B as anything in bubbles)
		if (QDELETED(B))
			continue
		if (mode == SPARSE_ATLAS_MODE_VIRTUAL)
			var/list/pb = B.pinned_square_bounds()
			if (!pb)
				continue
			var/bx1 = pb[1] * square_size + 1 - pad
			var/by1 = pb[2] * square_size + 1 - pad
			var/bx2 = (pb[3] + 1) * square_size + pad
			var/by2 = (pb[4] + 1) * square_size + pad
			if (wx >= bx1 && wx <= bx2 && wy >= by1 && wy <= by2)
				return TRUE
		else
			if (wx >= B.log_x1 - pad && wx <= B.log_x2 + pad && wy >= B.log_y1 - pad && wy <= B.log_y2 + pad)
				return TRUE
	return FALSE

/// TRUE when coarse 1-based grid cell (cx, cy) of cell_size tiles overlaps any active bubble padded by pad_tiles.
/datum/sparse_bubble_atlas/proc/cell_active(cx, cy, cell_size, pad_tiles = 64)
	if (!length(bubbles))
		return FALSE
	var/cs = max(1, round(cell_size))
	var/x1 = (round(cx) - 1) * cs + 1
	var/y1 = (round(cy) - 1) * cs + 1
	var/x2 = x1 + cs - 1
	var/y2 = y1 + cs - 1
	var/pad = isnum(pad_tiles) ? max(0, round(pad_tiles)) : 0
	for (var/datum/atlas_bubble/B as anything in bubbles)
		if (QDELETED(B))
			continue
		var/bx1
		var/by1
		var/bx2
		var/by2
		if (mode == SPARSE_ATLAS_MODE_VIRTUAL)
			var/list/pb = B.pinned_square_bounds()
			if (!pb)
				continue
			bx1 = pb[1] * square_size + 1 - pad
			by1 = pb[2] * square_size + 1 - pad
			bx2 = (pb[3] + 1) * square_size + pad
			by2 = (pb[4] + 1) * square_size + pad
		else
			bx1 = B.log_x1 - pad
			by1 = B.log_y1 - pad
			bx2 = B.log_x2 + pad
			by2 = B.log_y2 + pad
		if (x2 >= bx1 && x1 <= bx2 && y2 >= by1 && y1 <= by2)
			return TRUE
	return FALSE
