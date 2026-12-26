// 3D sofa slicing and multi-piece layout for 2.5D tilted views.
//
// Slices each sofa sprite into front, seat, deep back, sloped corners, and end arms.
// Game-specific sofa icon_state tables live behind core_hooks().free_view_sofa_kinds()
// and core_hooks().free_view_sofa_state(A) so zero game types live in core.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/sofas.dm.

#define SOFA_FRONT 12 // pixels from tile middle to sofa front
#define SOFA_REAR -5 // pixels from tile middle to sofa rear
#define SOFA_SHADE "#a8a8a8" // side shading multiplier

var/global/list/tilt_sofa_cache = null // lazy: icon ref = tilt_sofa_art()

/// Crops columns x1..x2 and rows y1..y2 of I and scales to 32x32.
/proc/tilt_cut_out(icon/I, x1, x2, y1, y2)
	var/icon/part = icon(I)
	part.Crop(x1, y1, x2, y2)
	part.Scale(32, 32)
	return part

/// Returns the first and last rows of I spanning over half the width of box.
/proc/tilt_long_rows(icon/I, list/box)
	var/first = 0
	var/last = 0
	for (var/y = box[3] to box[4])
		var/count = 0
		for (var/x = box[1] to box[2])
			if (I.GetPixel(x, y))
				count++
		if (count * 2 > box[2] - box[1])
			first = first || y
			last = y
	return list(first || box[3], last || box[4])

/// Fills narrow gaps along one outer arm edge (-1 left, 1 right) of rows y1..y2.
/proc/tilt_full_end(icon/I, end, outer, y1, y2)
	var/icon/full = icon(I)
	for (var/y = y1 to y2)
		var/gap = 0
		while (gap < 8 && !I.GetPixel(outer - end * gap, y))
			gap++
		if (gap)
			var/edge = outer - end * gap
			full.DrawBox(I.GetPixel(edge - end, y), min(outer, edge), y, max(outer, edge), y)
			full.DrawBox(I.GetPixel(edge, y), outer, y)
	return full

/// Synthesizes a sofa side texture of depth deep and height up from front sprite.
/proc/tilt_sofa_side(icon/front, list/rows, column, deep, up, shade = SOFA_SHADE)
	var/x1 = column - round(deep / 2)
	var/icon/side = icon(front)
	side.Crop(x1, rows[1], x1 + deep - 1, rows[2] - 1)
	side.Scale(deep, min(up, TILT_SEAT_UP))
	if (up > TILT_SEAT_UP)
		var/more = up - TILT_SEAT_UP
		var/y = min(rows[3] + 2, rows[4] - more + 1)
		var/icon/cover = icon(front)
		cover.Crop(x1, y, x1 + deep - 1, y + more - 1)
		cover.Crop(1, 1 - TILT_SEAT_UP, deep, more)
		side.Crop(1, 1, deep, up)
		side.Blend(cover, ICON_OVERLAY)
	side.Blend(shade, ICON_MULTIPLY)
	side.Scale(32, 32)
	return side

/// Returns TRUE when seat A has distinct NORTH artwork.
/proc/tilt_faces_away(atom/A)
	if (!A.overlays.len)
		return !!tilt_art(A.icon, A.icon_state, NORTH)
	for (var/over in A.overlays)
		var/mutable_appearance/P = new(over)
		if (P.icon && tilt_art(P.icon, P.icon_state, NORTH))
			return TRUE
	return FALSE

/// Builds and caches sliced sofa face textures and dimensions for atom A.
/proc/tilt_sofa_art(atom/A)
	if (!tilt_sofa_cache)
		tilt_sofa_cache = list()
	var/icon/front = tilt_drawn(A, SOUTH)
	var/key = "\ref[front]"
	. = tilt_sofa_cache[key]
	if (.)
		return
	var/list/box = tilt_art(front, "", SOUTH)
	if (!box)
		return null
	var/list/rows = tilt_long_rows(front, box)
	var/first = rows[1]
	var/last = rows[2]
	var/datum/core_hooks/H = core_hooks()
	var/state = H.free_view_sofa_state(A)
	var/list/kinds = H.free_view_sofa_kinds()
	var/list/kind = kinds ? kinds[state] : null
	var/seat = kind ? kind[1] : first + max(1, round((last - first + 1) * 0.3))
	var/back = kind ? kind[2] : max(seat + 1, seat + round((last - first + 1) * 0.27))
	var/arm = kind && kind.len > 2 ? kind[3] : 0
	var/x1 = arm < 0 ? kind[5] + 1 : box[1]
	var/x2 = arm > 0 ? kind[4] - 1 : box[2]
	var/top = TILT_SEAT_UP + last - back + 1
	var/column = 16 - arm * 4
	rows = list(first, seat, back, last)
	. = list("top" = top, "arm" = arm)
	.["front"] = tilt_cut_out(front, x1, x2, first, seat - 1)
	.["seat"] = tilt_cut_out(front, x1, x2, seat, back - 1)
	.["seat_from"] = x1 - 17
	.["seat_to"] = x2 - 16
	.["lid"] = tilt_cut_out(front, 16, 16, last - 2, last - 2)
	.["end"] = tilt_sofa_side(front, rows, column, SOFA_FRONT - SOFA_REAR, TILT_SEAT_UP)
	var/b1 = box[1]
	var/b2 = box[2]
	var/slope = 0
	var/slope_up = top
	var/icon/behind = null
	if (arm)
		var/edge = arm < 0 ? box[1] : box[2]
		for (var/n = 1 to 8)
			if (front.GetPixel(edge, kind[6] + 2))
				break
			edge -= arm
		if (arm < 0)
			b1 = edge
		else
			b2 = edge
		while (!front.GetPixel(edge - arm * slope, last) && slope < 8)
			slope++
		if (slope > 1)
			for (var/y = last, y > kind[6] && !front.GetPixel(edge, y), y--)
				slope_up--
		else
			slope = 0
		behind = icon(front)
		for (var/y = back to kind[6] + 7)
			for (var/x = max(kind[4], b1) to min(kind[5], b2))
				if (x != edge && front.GetPixel(x, y))
					behind.DrawBox(front.GetPixel(x - arm * 8, y), x, y)
		for (var/n = 1 to slope)
			var/x = edge - arm * (n - 1)
			for (var/k = 1, k < (top - slope_up) * n / slope + 1 && k <= top - slope_up, k++)
				if (!front.GetPixel(x, last - top + slope_up + k))
					behind.DrawBox(front.GetPixel(edge, kind[6] + 2), x, last - top + slope_up + k)
	.["back"] = tilt_cut_out(behind || front, b1, b2, back, last)
	.["back_from"] = b1 - 17
	.["back_to"] = b2 - 16
	.["slope"] = slope
	.["slope_up"] = slope_up
	.["back_end"] = tilt_sofa_side(front, rows, column, -SOFA_REAR, top)
	var/up = arm ? kind[6] - first + 1 : 0
	var/icon/rear = null
	var/icon/away = tilt_faces_away(A) ? tilt_drawn(A, NORTH) : null
	var/list/other = away ? tilt_art(away, "", SOUTH) : null
	if (other)
		var/list/long = tilt_long_rows(away, other)
		if (arm)
			away = tilt_full_end(away, -arm, arm < 0 ? other[2] : other[1], long[1], long[1] - 1 + round(up * (long[2] - long[1] + 1) / top))
		rear = tilt_cut_out(away, other[1], other[2], long[1], long[2])
		.["rear_from"] = box[1] - 17
		.["rear_to"] = box[2] - 16
	else
		rear = tilt_sofa_side(front, rows, column, 20, top, "#c8c8c8")
		.["rear_from"] = b1 - 17
		.["rear_to"] = b2 - 16
	for (var/n = 1 to slope)
		var/x = arm < 0 ? 33 - n : n
		var/high = round((slope_up + (top - slope_up) * n / slope) * 32 / top)
		if (high < 32)
			rear.DrawBox(null, x, high + 1, x, 32)
	.["rear"] = rear
	if (!arm)
		tilt_sofa_cache[key] = .
		return
	.["arm_up"] = up
	.["arm_from"] = kind[4] - 17
	.["arm_to"] = kind[5] - 16
	.["arm_front"] = tilt_cut_out(tilt_full_end(front, arm, arm < 0 ? kind[4] : kind[5], first, kind[6]), kind[4], kind[5], first, kind[6])
	.["arm_top"] = tilt_cut_out(front, 13, 12 + kind[5] - kind[4] + 1, back + 1, min(last - 1, back + SOFA_FRONT))
	.["arm_side"] = tilt_sofa_side(front, rows, column, SOFA_FRONT - SOFA_REAR, up)
	var/icon/inner = tilt_cut_out(front, 11, 10 + SOFA_FRONT, back + 2, back + 1 + up - TILT_SEAT_UP)
	inner.Blend(SOFA_SHADE, ICON_MULTIPLY)
	.["arm_inner"] = inner
	tilt_sofa_cache[key] = .

/// Returns TRUE when another same-facing sofa sits on the tile in direction way on the same storey.
/datum/free_view/proc/fv_sofa_beside(atom/A, way)
	var/turf/N = get_step(A, way)
	if (!N)
		return FALSE
	var/a_storey = fv_storey_of(A)
	for (var/obj/O in N) // any storey
		if (O.loc == N && O.dir == A.dir && fv_solid_shape(O) == TILT_SHAPE_SOFA && fv_storey_of(O) == a_storey)
			return TRUE
	return FALSE

/// Builds all 3D face pieces for sofa atom A.
/datum/free_view/proc/sofa_pieces(atom/A, seen, lift, storey)
	. = list()
	var/list/art = tilt_sofa_art(A)
	if (!art)
		return
	var/way = A.dir & (A.dir - 1) ? A.dir & (NORTH | SOUTH) : A.dir
	var/fx = way == EAST ? 1 : way == WEST ? -1 : 0
	var/fy = way == NORTH ? 1 : way == SOUTH ? -1 : 0
	var/list/turned = list(-fy, fx, fx, fy)
	var/top = art["top"]
	var/before = seen & way ? 0 : 0.06
	. += list(solid_piece(A, art["seat"], "", null, sofa_flat(turned, art["seat_from"], art["seat_to"], 0, SOFA_FRONT), lift + TILT_SEAT_UP, 0, storey, 0, 0, TRUE))
	var/arm = art["arm"]
	var/slope = art["slope"]
	var/from = art["back_from"]
	var/to_end = art["back_to"]
	. += list(solid_piece(A, art["lid"], "", null, sofa_flat(turned, from + (arm < 0 ? slope : 0), to_end - (arm > 0 ? slope : 0), SOFA_REAR, 0), lift + top, 0, storey, 0.02, before))
	if (slope)
		var/low = art["slope_up"]
		var/middle = arm < 0 ? from + slope / 2 : to_end - slope / 2
		var/list/spot = sofa_spot(turned, middle, SOFA_REAR / 2)
		var/list/deep = free_view_screen_offset(fx * SOFA_REAR / 32 * arm, fy * SOFA_REAR / 32 * arm, quarter)
		var/list/rise = free_view_screen_offset(turned[1] * -arm * slope / 32, turned[2] * -arm * slope / 32, quarter)
		. += list(solid_piece(A, art["lid"], "", null, spot + list(deep[1], rise[1], deep[2], rise[2], 1), lift + (top + low) / 2, top - low, storey, 0.021, before))
	if (seen & way)
		. += list(solid_piece(A, art["front"], "", null, sofa_face(turned, art["seat_from"], art["seat_to"], SOFA_FRONT, 1), lift, TILT_SEAT_UP, storey, 0.01))
		. += list(solid_piece(A, art["back"], "", null, sofa_face(turned, from, to_end, 0, 1), lift + TILT_SEAT_UP, top - TILT_SEAT_UP, storey, -0.01))
	if (seen & turn(way, 180))
		. += list(solid_piece(A, art["rear"], "", null, sofa_face(turned, art["rear_from"], art["rear_to"], SOFA_REAR, -1), lift, top, storey, 0.02, before))
	for (var/end in list(-1, 1))
		var/side = turn(way, 90 * end)
		var/open = (seen & side) && !fv_sofa_beside(A, side)
		if (arm != end)
			if (open)
				. += list(solid_piece(A, art["end"], "", null, sofa_side(turned, end < 0 ? art["seat_from"] : art["seat_to"], SOFA_REAR, SOFA_FRONT, end), lift, TILT_SEAT_UP, storey, 0.01))
				. += list(solid_piece(A, art["back_end"], "", null, sofa_side(turned, end < 0 ? from : to_end, SOFA_REAR, 0, end), lift, top, storey, 0.02, before))
			continue
		var/up = art["arm_up"]
		var/near = seen & side ? ((seen & way) ? 0 : 0.06) : 0
		var/outer = end < 0 ? art["arm_from"] : art["arm_to"]
		var/edge = end < 0 ? from : to_end
		if (seen & way)
			. += list(solid_piece(A, art["arm_front"], "", null, sofa_face(turned, art["arm_from"], art["arm_to"], SOFA_FRONT, 1), lift, up, storey, 0.013, near))
		. += list(solid_piece(A, art["arm_top"], "", null, sofa_flat(turned, art["arm_from"], art["arm_to"], 0, SOFA_FRONT), lift + up, 0, storey, 0.014, near))
		if (outer != edge)
			. += list(solid_piece(A, art["arm_top"], "", null, sofa_flat(turned, min(outer, edge), max(outer, edge), SOFA_REAR, 0), lift + up, 0, storey, 0.014, near))
			if ((seen & turn(way, 180)) && art[end < 0 ? "rear_from" : "rear_to"] == edge)
				. += list(solid_piece(A, art["arm_side"], "", null, sofa_face(turned, min(outer, edge), max(outer, edge), SOFA_REAR, -1), lift, up, storey, 0.015, before))
		if (seen & turn(side, 180))
			. += list(solid_piece(A, art["arm_inner"], "", null, sofa_side(turned, end < 0 ? art["arm_to"] : art["arm_from"], 0, SOFA_FRONT, -end), lift + TILT_SEAT_UP, up - TILT_SEAT_UP, storey, 0.012))
		if (!open)
			continue
		. += list(solid_piece(A, art["arm_side"], "", null, sofa_side(turned, outer, SOFA_REAR, SOFA_FRONT, end), lift, up, storey, 0.012, near))
		if (art["slope_up"] > up)
			. += list(solid_piece(A, art["back_end"], "", null, sofa_side(turned, edge, SOFA_REAR, 0, end), lift + up, art["slope_up"] - up, storey, 0.02, before))

/datum/free_view/proc/sofa_spot(list/turned, along, ahead)
	return free_view_screen_offset(turned[1] * along + turned[3] * ahead, turned[2] * along + turned[4] * ahead, quarter)

/datum/free_view/proc/sofa_flat(list/turned, from, to_end, rear, ahead)
	var/list/right = free_view_screen_offset(turned[1] * (to_end - from) / 32, turned[2] * (to_end - from) / 32, quarter)
	var/list/far = free_view_screen_offset(-turned[3] * (ahead - rear) / 32, -turned[4] * (ahead - rear) / 32, quarter)
	return sofa_spot(turned, (from + to_end) / 2, (rear + ahead) / 2) + list(right[1], far[1], right[2], far[2])

/datum/free_view/proc/sofa_face(list/turned, from, to_end, ahead, seen_from)
	var/wide = (to_end - from) / 32 * seen_from
	return sofa_spot(turned, (from + to_end) / 2, ahead) + free_view_screen_offset(turned[1] * wide, turned[2] * wide, quarter)

/datum/free_view/proc/sofa_side(list/turned, along, rear, ahead, end)
	var/deep = (ahead - rear) / 32 * -end
	return sofa_spot(turned, along, (rear + ahead) / 2) + free_view_screen_offset(turned[3] * deep, turned[4] * deep, quarter)

#undef SOFA_FRONT
#undef SOFA_REAR
#undef SOFA_SHADE
