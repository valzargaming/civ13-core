// 3D solid furniture geometry, sprite slicing, and piece reconciliation for 2.5D views.
//
// Builds multi-face 3D shapes (tables, boxes, chairs, stools, sofas, fences/railings,
// doors, and custom TILT_SHAPE_OWN meshes) from each atom's own 32x32 sprite.
// Preserves Wave 2 solid_adj neighbor caching, solid_keep() image reuse across quarter
// crossings, and I.tilt_key / I.plain_pos fast-path metadata for draw_raised_fast().
//
// Game-neutral module extracted from Civ13's code/modules/free_view/solid.dm.
// Zero game type lists or hardcoded .dmi literals: games classify their furniture
// types via fv_solid_* virtuals on /datum/free_view.

#define SOLID_STOOL_BACK 5 // back thickness in pixels for TILT_SHAPE_STOOL
#define SOLID_TABLE_UP 9 // default height of a table top from the floor
#define SOLID_LEGS 5 // default rows sliced for legs on beds/tables
#define SOLID_SEEN 0.03 // sine threshold for visible face directions
#define SOLID_DOOR_OUT 15.9 // pixels from the middle of its tile to a door in a wall
#define SOLID_REC_LOOK 1
#define SOLID_REC_KEY 2
#define SOLID_REC_PIECES 3
#define SOLID_REC_DENSE 4

// ---------------------------------------------------------------------------
// Pure sprite-slicing and 3D face-matrix helpers

var/global/list/tilt_drawn_cache = null // lazy: look and direction = composited icon
var/global/list/tilt_art_cache = null // lazy: sprite bounds, extruded side, lid color, back
var/global/list/tilt_table_cache = null // lazy: table top/skirt/side slices
var/global/list/tilt_seat_cache = null // lazy: chair/stool slices

/// Composites A's base sprite and overlays for one direction into a single cached icon.
/proc/tilt_drawn(atom/A, dir)
	if (!A.overlays.len)
		return tilt_drawn_part(A.icon, A.icon_state, null, dir)
	var/key = "\ref[A.icon]|[A.icon_state]|[dir]"
	var/list/parts = list()
	var/datum/core_hooks/hooks = core_hooks()
	for (var/over in A.overlays)
		var/mutable_appearance/P = free_view_piece_copy(over)
		if (!P.icon || hooks.free_view_piece_unseen(P))
			continue
		parts += P
		key += "|\ref[P.icon],[P.icon_state],[P.color],[P.pixel_x],[P.pixel_y]"
	if (!tilt_drawn_cache)
		tilt_drawn_cache = list()
	. = tilt_drawn_cache[key]
	if (.)
		return
	var/icon/I = icon(tilt_drawn_part(A.icon, A.icon_state, null, dir))
	for (var/mutable_appearance/P as anything in parts)
		I.Blend(tilt_drawn_part(P.icon, P.icon_state, P.color, dir), ICON_OVERLAY, 1 + P.pixel_x, 1 + P.pixel_y)
	tilt_drawn_cache[key] = I
	return I

/// Returns one direction of a sprite tinted by colour, falling back to SOUTH if single-direction.
/proc/tilt_drawn_part(from, state, colour, dir)
	if (!tilt_drawn_cache)
		tilt_drawn_cache = list()
	var/key = "\ref[from]|[state]|[colour]|[dir]"
	. = tilt_drawn_cache[key]
	if (.)
		return
	var/icon/I = icon(from, state, dir, 1)
	if (dir != SOUTH && !tilt_art(from, state, dir))
		I = icon(from, state, SOUTH, 1)
	if (istext(colour))
		I.Blend(colour, ICON_MULTIPLY)
	tilt_drawn_cache[key] = I
	return I

/// Computes opaque bounding box, extruded side texture, and lid color: list(x1, x2, y1, y2, side_icon, lid_hex).
/proc/tilt_art(from, state, dir)
	if (!tilt_art_cache)
		tilt_art_cache = list()
	var/key = "\ref[from]|[state]|[dir]"
	if (key in tilt_art_cache)
		return tilt_art_cache[key]
	var/icon/I = icon(from, state, dir, 1)
	var/x1 = 0
	var/x2 = 0
	var/y1 = 0
	var/y2 = 0
	for (var/x = 1, x <= 32 && !x1, x++)
		for (var/y = 1 to 32)
			if (I.GetPixel(x, y))
				x1 = x
				break
	if (!x1)
		tilt_art_cache[key] = null
		return null
	for (var/x = 32, x >= x1 && !x2, x--)
		for (var/y = 1 to 32)
			if (I.GetPixel(x, y))
				x2 = x
				break
	for (var/y = 1, y <= 32 && !y1, y++)
		for (var/x = x1 to x2)
			if (I.GetPixel(x, y))
				y1 = y
				break
	for (var/y = 32, y >= y1 && !y2, y--)
		for (var/x = x1 to x2)
			if (I.GetPixel(x, y))
				y2 = y
				break
	var/icon/side = icon(from, state, dir, 1)
	var/column = max(x1, x2 - 2)
	side.Crop(column, 1, column, 32)
	side.Scale(32, 32)
	var/lid = I.GetPixel(round((x1 + x2) / 2), max(y1, y2 - 2)) || "#808080"
	. = list(x1, x2, y1, y2, side, copytext(lid, 1, 8))
	tilt_art_cache[key] = .

/// Returns the cached back face icon for a box art record from tilt_art().
/proc/tilt_back(list/art)
	if (art.len < 7)
		var/icon/back = icon(art[5])
		var/list/rgb_parts = rgb2num(art[6])
		back.MapColors(0.25,0,0,0, 0,0.25,0,0, 0,0,0.25,0, 0,0,0,1, rgb_parts[1] * 0.75 / 255, rgb_parts[2] * 0.75 / 255, rgb_parts[3] * 0.75 / 255, 0)
		art += back
	return art[7]

/// Slices a table sprite into top, skirt, and west/east/north reach extents.
/proc/tilt_table_art(from, state, dir, legs, alone)
	if (!tilt_table_cache)
		tilt_table_cache = list()
	var/key = "\ref[from]|[state]|[dir]|[legs]"
	. = tilt_table_cache[key]
	if (.)
		return
	var/icon/top = icon(from, state, dir, 1)
	var/icon/skirt = null
	if (legs)
		var/list/art = tilt_art(from, state, dir)
		var/list/single = tilt_art(from, alone, SOUTH) || art
		var/first = single ? single[3] : 1
		skirt = icon(from, state, dir, 1)
		skirt.Crop(1, first, 32, first + legs - 1)
		skirt.Scale(32, 32)
		top.Crop(1, first + legs, 32, art ? art[4] : 32)
		top.Scale(32, 32)
	. = list(top, skirt, tilt_reach(top, WEST), tilt_reach(top, EAST), tilt_reach(top, NORTH))
	tilt_table_cache[key] = .

/// Builds a table side skirt with legs omitted at ends joined to adjacent tables.
/proc/tilt_table_side(from, alone, legs, left, right)
	var/icon/whole = tilt_table_art(from, alone, SOUTH, legs, alone)[2]
	if (!left && !right)
		return whole
	var/key = "\ref[from]|[alone]|side [!!left][!!right]"
	. = tilt_table_cache[key]
	if (.)
		return
	var/icon/between = icon(whole)
	between.Crop(16, 1, 17, 32)
	between.Scale(32, 32)
	var/icon/half = icon(right ? between : whole)
	half.Crop(17, 1, 32, 32)
	half.Crop(-15, 1, 16, 32)
	var/icon/side = icon(left ? between : whole)
	side.Crop(1, 1, 16, 32)
	side.Crop(1, 1, 32, 32)
	side.Blend(half, ICON_OVERLAY)
	tilt_table_cache[key] = side
	return side

/// Measures how many pixels sprite I extends from tile center along cardinal direction way.
/proc/tilt_reach(icon/I, way)
	for (var/n = 16, n >= 1, n--)
		if (I.GetPixel(way == EAST ? 16 + n : way == WEST ? 17 - n : 16, way == NORTH ? 16 + n : 16))
			return n
	return 16

/// Slices a chair or stool sprite into front, seat, back, rear, center x, width, and back height.
/proc/tilt_seat_art(front, behind)
	if (!tilt_seat_cache)
		tilt_seat_cache = list()
	var/key = "\ref[front]"
	. = tilt_seat_cache[key]
	if (.)
		return
	var/list/art = tilt_art(front, "", SOUTH)
	if (!art)
		return null
	var/tall = art[4] - art[3] + 1
	var/seat = art[3] + max(1, round(tall * 0.3))
	var/back = max(seat + 1, seat + round(tall * 0.27))
	. = list()
	for (var/list/rows in list(list(art[3], seat - 1), list(seat, back - 1), list(min(back, art[4]), art[4])))
		var/icon/I = icon(front, "", SOUTH, 1)
		I.Crop(art[1], rows[1], art[2], max(rows[1], rows[2]))
		I.Scale(32, 32)
		. += I
	var/list/other = tilt_art(behind, "", SOUTH) || art
	var/icon/rear = icon(behind, "", SOUTH, 1)
	rear.Crop(other[1], other[3], other[2], other[4])
	rear.Scale(32, 32)
	. += list(rear, (art[1] + art[2] - 1) / 2 - 16, art[2] - art[1] + 1, TILT_SEAT_UP + max(6, art[4] - back + 1))
	tilt_seat_cache[key] = .

/// Extracts a chair's side-view sprite when distinct from SOUTH.
/proc/tilt_seat_end(atom/A, dir)
	var/icon/whole = tilt_drawn(A, dir)
	if (whole == tilt_drawn(A, SOUTH))
		return null
	if (!tilt_seat_cache)
		tilt_seat_cache = list()
	var/key = "end \ref[whole]"
	. = tilt_seat_cache[key]
	if (.)
		return
	var/list/art = tilt_art(whole, "", SOUTH)
	if (!art)
		return null
	var/icon/I = icon(whole, "", SOUTH, 1)
	I.Crop(art[1], art[3], art[2], art[4])
	I.Scale(32, 32)
	tilt_seat_cache[key] = I
	return I

/// Returns the transform matrix for an arbitrary upright (4-elem), flat (6-elem), or sloped (7-elem) face.
/proc/tilt_face_matrix(list/place, off, squash, up, tall)
	var/qx = sin(off) / squash
	var/qy = cos(off) / squash
	if (place.len > 6)
		var/rise = tall / 32
		return matrix(place[3], place[4] + rise * qx, place[1] + up * qx, place[5], place[6] + rise * qy, place[2] + up * qy)
	if (place.len > 4)
		return matrix(place[3], place[4], place[1] + up * qx, place[5], place[6], place[2] + up * qy)
	var/k = tall / 32
	var/mid = up + tall / 2
	return matrix(place[3], k * qx, place[1] + mid * qx, place[4], k * qy, place[2] + mid * qy)

// ---------------------------------------------------------------------------
// Virtual furniture-classification hooks on /datum/free_view

/datum/free_view/proc/fv_solid_shape(atom/A)
	return 0

/datum/free_view/proc/fv_solid_is_table(atom/A)
	return FALSE

/datum/free_view/proc/fv_solid_table_legs(atom/A)
	return SOLID_LEGS

/datum/free_view/proc/fv_solid_table_alone(atom/A)
	return initial(A.icon_state)

/datum/free_view/proc/fv_solid_is_double_front_box(atom/A)
	return FALSE

/datum/free_view/proc/fv_solid_joined(atom/A, way, shape)
	var/turf/N = get_step(A, way)
	if (!N)
		return FALSE
	var/s = fv_storey_of(A)
	for (var/obj/O in N) // any storey
		if (O.loc == N && fv_storey_of(O) == s && (shape == TILT_SHAPE_TABLE ? fv_solid_is_table(O) : O.type == A.type))
			return TRUE
	return FALSE

/datum/free_view/proc/fv_solid_one_front(atom/A)
	return fv_solid_shape(A) == TILT_SHAPE_BOX

/datum/free_view/proc/fv_solid_own_faces(atom/A)
	return null

/datum/free_view/proc/fv_solid_own_glows(atom/A)
	return FALSE

/datum/free_view/proc/fv_solid_own_shine(atom/A)
	return null

/datum/free_view/proc/fv_solid_extra_key(atom/A, shape)
	return ""

/datum/free_view/proc/fv_solid_extra_pieces(atom/A, shape, seen, lift, storey)
	return list()

/datum/free_view/proc/fv_solid_box_extra_pieces(atom/A, front, seen, lift, storey, y, deep, top_h)
	return list()

/datum/free_view/proc/fv_solid_on_table(atom/A)
	return 0

/datum/free_view/proc/fv_solid_on_seat(atom/A)
	return 0

/datum/free_view/proc/fv_seat_offset(mob/M)
	return null

/datum/free_view/proc/fv_seat_pixel_y(mob/M)
	return 0

// ---------------------------------------------------------------------------
// Face placement and piece building

/// Rotates upright face placement (x, y, along_x, along_y) into the current quarter.
/datum/free_view/proc/upright_place(x, y, ax, ay)
	switch (quarter)
		if (90)
			return list(-y, x, -ay, ax)
		if (180)
			return list(-x, -y, -ax, -ay)
		if (270)
			return list(y, -x, ay, -ax)
	return list(x, y, ax, ay)

/// Rotates flat face placement (x, y, wide, deep) into the current quarter.
/datum/free_view/proc/flat_place(x, y, wide = 1, deep = 1)
	switch (quarter)
		if (90)
			return list(-y, x, 0, -deep, wide, 0)
		if (180)
			return list(-x, -y, -wide, 0, 0, -deep)
		if (270)
			return list(y, -x, 0, deep, -wide, 0)
	return list(x, y, wide, 0, 0, deep)

/// Returns the bitmask of cardinal directions facing the viewer at any step of the current leg.
/// lean: clockwise rotation in degrees of a leaning standing atom, for its own side directions.
/datum/free_view/proc/sides_seen(lean = 0)
	. = 0
	var/list/angles = leg_angles()
	if (angles.len > 1 && leg_nodes)
		angles = angles + leg_nodes
	for (var/off in angles)
		var/x = -sin(quarter + off - lean)
		var/y = -cos(quarter + off - lean)
		if (abs(x) > SOLID_SEEN)
			. |= x > 0 ? EAST : WEST
		if (abs(y) > SOLID_SEEN)
			. |= y > 0 ? NORTH : SOUTH

/// Builds one solid face piece record compatible with draw_raised_fast().
/datum/free_view/proc/solid_piece(atom/A, source, state, colour, list/place, up, tall, storey, part, rows = 0, over = FALSE)
	var/image/I = null
	if (source == A)
		I = picture_of(A)
		if (I.overlays.len || I.vis_contents.len)
			I.appearance_flags |= KEEP_TOGETHER
		I.appearance_flags |= PIXEL_SCALE
		I.dir = turn(SOUTH, -quarter)
	else
		var/image/free_view_picture/FP = new(source, A, state)
		FP.appearance_flags = RESET_TRANSFORM | RESET_COLOR | RESET_ALPHA | PIXEL_SCALE
		FP.alpha = A.alpha
		if (source == fv_tiles_ic)
			FP.icon_dx = 0
			FP.icon_dy = 0
		I = FP
	I.override = over
	var/turf/T = isturf(A.loc) ? A.loc : map_turn_atom_turf(A)
	var/light = lights[T] || tile_light(T)
	if (!colour)
		colour = A.color || "#ffffff"
	I.color = tilt_lit(colour, light)
	I.plane = tilt_plane
	part += TILT_THINGS + rows * TILT_ROW_PARTS
	I.layer = tilt_layer(A, storey, part)
	up += fv_ground_of(T)
	var/list/base_place = place
	var/lean = fv_tilt_lean(A)
	if (lean)
		place = fv_place_turned(place, lean)
	var/key
	if (place.len == 4)
		key = "[place[1]],[place[2]],[place[3]],[place[4]],[up],[tall]"
	else if (place.len == 6)
		key = "[place[1]],[place[2]],[place[3]],[place[4]],[place[5]],[place[6]],[up],[tall]"
	else
		key = "[place[1]],[place[2]],[place[3]],[place[4]],[place[5]],[place[6]],[place[7]],[up],[tall]"
	if (istype(I, /image/free_view_picture))
		var/image/free_view_picture/FPI = I
		FPI.tilt_key = key
		if (!FPI.pixel_x && !FPI.pixel_y && !FPI.pixel_w && !FPI.pixel_z && FPI.icon_dx == 0 && FPI.icon_dy == 0)
			FPI.plain_pos = TRUE
	return list(I, key, up, tall, part, storey, istext(colour) ? colour : null, T, light, place, lean, base_place)

/// Builds all 3D face pieces for solid atom A of shape.
/datum/free_view/proc/solid_pieces(atom/A, shape, seen)
	. = list()
	var/storey = fv_storey_of(A)
	var/lift = storey * TILT_STOREY + (shape == TILT_SHAPE_CLIMB ? 0 : fv_on_climb(A))
	var/list/dirs = free_view_cardinals()
	switch (shape)
		if (TILT_SHAPE_TABLE)
			var/is_tbl = fv_solid_is_table(A)
			var/front = is_tbl && fv_solid_joined(A, SOUTH, TILT_SHAPE_TABLE)
			var/legs = is_tbl ? fv_solid_table_legs(A) : SOLID_LEGS
			var/alone = is_tbl ? fv_solid_table_alone(A) : ""
			var/list/art = !is_tbl ? tilt_table_art(tilt_drawn(A, SOUTH), "", SOUTH, legs, "") : tilt_table_art(A.icon, A.icon_state, A.dir, front ? 0 : legs, alone)
			. += list(solid_piece(A, art[1], "", null, flat_place(0, 0), lift + SOLID_TABLE_UP, 0, storey, 0, 0, TRUE))
			for (var/way in dirs)
				if (!(seen & way) || (way == SOUTH ? front : (is_tbl && fv_solid_joined(A, way, TILT_SHAPE_TABLE))))
					continue
				var/side = art[2]
				if (is_tbl && way != SOUTH)
					side = tilt_table_side(A.icon, alone, legs, fv_solid_joined(A, turn(way, -90), TILT_SHAPE_TABLE), fv_solid_joined(A, turn(way, 90), TILT_SHAPE_TABLE))
				. += list(solid_side(A, side || art[1], way, way == WEST ? art[3] : art[4], way == NORTH ? art[5] : 16, lift, SOLID_TABLE_UP, storey))
		if (TILT_SHAPE_BOX)
			var/list/art = tilt_art(A.icon, A.icon_state, SOUTH)
			if (!art)
				return
			var/x = (art[1] + art[2] - 1) / 2 - 16
			var/wide = art[2] - art[1] + 1
			var/deep = clamp(wide * 0.7, 10, 20)
			var/y = min(art[3] - 1, 16) - 16 + deep / 2
			var/up = lift - (art[3] - 1)
			var/front = stand_way(A)
			var/turned = (map_turn_dir2angle(SOUTH) - map_turn_dir2angle(front) + 360) % 360
			var/list/foot = free_view_screen_offset(x, y, turned)
			var/fronts = front
			if (fv_solid_is_double_front_box(A))
				fronts |= turn(front, 180)
			var/lengthways = front & (EAST | WEST)
			var/list/extra_box = fv_solid_box_extra_pieces(A, front, seen, lift, storey, y, deep, up - lift + art[4])
			if (extra_box && extra_box.len)
				. += extra_box
			. += list(solid_piece(A, fv_tiles_ic, "white", free_view_blend_rgb(art[6], "#ffffff", 0.08), flat_place(foot[1], foot[2], (lengthways ? deep : wide) / 32, (lengthways ? wide : deep) / 32), up + art[4], 0, storey, (extra_box && extra_box.len) ? -0.02 : 0.02, 0, !(seen & fronts)))
			for (var/way in dirs)
				if (!(seen & way))
					continue
				var/list/out = free_view_screen_offset(0, -1, (map_turn_dir2angle(SOUTH) - map_turn_dir2angle(way) + 360) % 360)
				if (way & fronts)
					var/list/middle = free_view_screen_offset(0, y, turned)
					. += list(solid_piece(A, A, null, null, upright_place(middle[1] + out[1] * deep / 2, middle[2] + out[2] * deep / 2, -out[2], out[1]), up, 32, storey, 0.01, 0, TRUE))
					continue
				var/back = way == turn(front, 180)
				var/half = (back ? deep : wide) / 2
				var/broad = (back ? wide : deep) / 32
				. += list(solid_piece(A, back ? tilt_back(art) : art[5], "", back ? "#b4b4b4" : "#9e9e9e", upright_place(foot[1] + out[1] * half, foot[2] + out[2] * half, -out[2] * broad, out[1] * broad), up, 32, storey, 0))
		if (TILT_SHAPE_CLIMB)
			. += fv_climb_pieces(A, fv_tilt_climb(A), seen, lift, storey)
		if (TILT_SHAPE_CHAIR, TILT_SHAPE_STOOL)
			. += seat_pieces(A, shape, seen, lift, storey)
		if (TILT_SHAPE_SOFA)
			. += sofa_pieces(A, seen, lift, storey)
		if (TILT_SHAPE_OWN)
			. += own_pieces(A, seen, lift, storey)
		if (TILT_SHAPE_DOOR)
			. += door_pieces(A, seen, lift, storey)
		if (TILT_SHAPE_LIFT)
			. += fv_lift_pieces(A, seen, lift, storey)
		if (TILT_SHAPE_FACE, TILT_SHAPE_EDGE)
			var/way = A.dir
			if (shape == TILT_SHAPE_FACE)
				var/across = fv_solid_joined(A, EAST, shape) || fv_solid_joined(A, WEST, shape)
				var/along = fv_solid_joined(A, NORTH, shape) || fv_solid_joined(A, SOUTH, shape)
				way = across == along ? (A.dir & (EAST | WEST) ? EAST : SOUTH) : (along ? EAST : SOUTH)
			else if (way & (way - 1))
				way &= NORTH | SOUTH
			var/out = shape == TILT_SHAPE_EDGE ? 15 : 0
			var/x = way == EAST ? out : way == WEST ? -out : 0
			var/y = way == NORTH ? out : way == SOUTH ? -out : 0
			var/list/art = tilt_art(A.icon, A.icon_state, SOUTH)
			var/up = lift - (art ? art[3] - 1 : 0)
			var/turned = way & (NORTH | SOUTH) ? (seen & SOUTH ? 1 : -1) : (seen & EAST ? 1 : -1)
			var/list/place = way & (NORTH | SOUTH) ? upright_place(x, y, turned, 0) : upright_place(x, y, 0, turned)
			. += list(solid_piece(A, A, null, null, place, up, 32, storey, 0, shape == TILT_SHAPE_EDGE ? (seen & way ? 0.45 : -0.45) : 0, TRUE))
		else
			var/list/extra = fv_solid_extra_pieces(A, shape, seen, lift, storey)
			if (extra && extra.len)
				. += extra

/// Returns the direction a single-front box faces (away from any adjacent wall, else SOUTH).
/datum/free_view/proc/stand_way(atom/A)
	var/turf/T = map_turn_atom_turf(A)
	if (!fv_has_reader() || !T)
		return SOUTH
	var/a_storey = fv_storey_of(A)
	var/s = max(0, a_storey)
	var/beside = 0
	var/list/dirs = free_view_cardinals()
	for (var/way in dirs)
		var/turf/N = get_step(T, way)
		if (!N)
			continue
		for (var/obj/O in N) // any storey
			if (O.loc == N && fv_storey_of(O) == a_storey && fv_solid_one_front(O))
				beside |= way
				break
	var/list/backs = dirs
	if ((beside & (EAST | WEST)) && !(beside & (NORTH | SOUTH)))
		backs = list(NORTH, SOUTH)
	else if ((beside & (NORTH | SOUTH)) && !(beside & (EAST | WEST)))
		backs = list(EAST, WEST)
	for (var/way in backs)
		var/turf/N = get_step(T, way)
		if (N && walled(N, s))
			return turn(way, 180)
	return SOUTH

/// Returns TRUE when door A is closed inside a non-cut wall (so the raised wall draws it).
/datum/free_view/proc/door_in_wall(atom/A)
	var/turf/T = map_turn_atom_turf(A)
	var/s = max(0, fv_storey_of(A))
	if (!fv_door_looks_shut(A) || !fv_has_reader() || tilt_cut(T) <= s)
		return FALSE
	for (var/way in free_view_cardinals())
		var/list/parts = site_parts(get_step(T, way))
		if (parts && parts[1]["[s]"])
			return TRUE
	return FALSE

/// Returns the facing axis across the wall door A sits in: SOUTH or EAST.
/datum/free_view/proc/door_way(atom/A)
	var/s = max(0, fv_storey_of(A))
	var/turf/T = map_turn_atom_turf(A)
	if (fv_has_reader() && T)
		var/across = walled(get_step(T, EAST), s) + walled(get_step(T, WEST), s)
		var/along = walled(get_step(T, NORTH), s) + walled(get_step(T, SOUTH), s)
		if (across != along)
			return along > across ? EAST : SOUTH
	return A.dir & (EAST | WEST) ? EAST : SOUTH

/// Builds standalone upright door piece (or blank when drawn inside its raised wall).
/datum/free_view/proc/door_pieces(atom/A, seen, lift, storey)
	if (door_in_wall(A) || (fv_has_reader() && storey > round(tilt_cut(map_turn_atom_turf(A)))))
		return list(blank_piece(A))
	var/way = door_way(A)
	var/turned = way == SOUTH ? (seen & SOUTH ? 1 : -1) : (seen & EAST ? 1 : -1)
	// The frame sits in the wall's near side, where the shut door is drawn, and joins the wall on both sides of it.
	var/out = door_framed(A, way) ? SOLID_DOOR_OUT : 0
	var/list/place = way == SOUTH ? upright_place(0, -out * turned, turned, 0) : upright_place(out * turned, 0, 0, turned)
	return list(solid_piece(A, A, null, null, place, lift, TILT_DOOR, storey, 0, out ? 0.45 : 0, TRUE))

/// Returns TRUE when a wall that a door facing way goes through stands beside it, up or cut low.
/datum/free_view/proc/door_framed(atom/A, way)
	var/turf/T = map_turn_atom_turf(A)
	if (!fv_has_reader() || !T)
		return FALSE
	var/s = max(0, fv_storey_of(A))
	return way == SOUTH ? walled(get_step(T, EAST), s) || walled(get_step(T, WEST), s) : walled(get_step(T, NORTH), s) || walled(get_step(T, SOUTH), s)

/// Builds custom mesh pieces declared via fv_solid_own_faces(A).
/datum/free_view/proc/own_pieces(atom/A, seen, lift, storey)
	. = list()
	var/list/faces = fv_solid_own_faces(A)
	if (!faces)
		return
	var/way = A.dir & (A.dir - 1) ? A.dir & (NORTH | SOUTH) : A.dir
	var/fx = way == EAST ? 1 : way == WEST ? -1 : 0
	var/fy = way == NORTH ? 1 : way == SOUTH ? -1 : 0
	var/ax = -fy
	var/ay = fx
	var/list/along = free_view_screen_offset(ax, ay, quarter)
	var/list/far = free_view_screen_offset(-fx, -fy, quarter)
	var/list/size = free_view_icon_size(A.icon)
	var/first = TRUE
	var/glows = fv_solid_own_glows(A)
	for (var/list/face as anything in faces)
		var/stands = face[2]
		if ((stands == "front" && !(seen & way) && (seen & turn(way, 180))) || (stands == "back" && (seen & way) && !(seen & turn(way, 180))))
			continue
		var/x = ax * face[3] - fx * face[4]
		var/y = ay * face[3] - fy * face[4]
		var/part = (seen & way ? -face[4] : face[4]) / 100 - 0.5
		var/list/piece
		if (stands == "lid")
			var/list/at = free_view_screen_offset(x, y, quarter)
			piece = solid_piece(A, A.icon, face[1], null, at + list(along[1], far[1], along[2], far[2]), lift + face[5], 0, storey, part, 0, first)
		else
			var/turned = stands == "back" ? -1 : 1
			piece = solid_piece(A, A.icon, face[1], null, upright_place(x, y, ax * turned, ay * turned), lift + face[5] + (size[2] - 32) / 2, 32, storey, part, 0, first)
		var/image/free_view_picture/I = piece[1]
		I.icon_dx = (size[1] - 32) * 0.5
		I.icon_dy = (size[2] - 32) * 0.5
		I.pixel_w = 16 - size[1] / 2
		I.pixel_z = 16 - size[2] / 2
		I.pixel_x = -A.pixel_x
		I.pixel_y = -A.pixel_y
		I.plain_pos = !I.pixel_x && !I.pixel_y && !I.pixel_w && !I.pixel_z && !I.icon_dx && !I.icon_dy
		if (glows && stands != "back")
			piece[7] = null
			var/atom/shine = fv_solid_own_shine(A)
			I.color = shine ? null : A.color
			if (shine)
				I.vis_contents += shine
		. += list(piece)
		first = FALSE

/// Builds 3D pieces for a chair or stool.
/datum/free_view/proc/seat_pieces(atom/A, shape, seen, lift, storey)
	. = list()
	var/front = tilt_drawn(A, SOUTH)
	var/list/art = tilt_seat_art(front, tilt_drawn(A, NORTH))
	if (!art)
		return
	var/fore = clamp(round(art[6] / 2), 5, 9)
	var/back = 1 - fore
	var/rear = back - (shape == TILT_SHAPE_CHAIR ? 1 : SOLID_STOOL_BACK)
	var/way = A.dir & (A.dir - 1) ? A.dir & (NORTH | SOUTH) : A.dir
	var/fx = way == EAST ? 1 : way == WEST ? -1 : 0
	var/fy = way == NORTH ? 1 : way == SOUTH ? -1 : 0
	var/ax = -fy
	var/ay = fx
	var/mx = ax * art[5]
	var/my = ay * art[5]
	var/wide = art[6] / 32
	var/top = art[7]
	var/before = seen & way ? 0 : 0.06
	var/list/along = free_view_screen_offset(ax * wide, ay * wide, quarter)
	var/list/seat_far = free_view_screen_offset(-fx * (fore - back) / 32, -fy * (fore - back) / 32, quarter)
	var/list/lid_far = free_view_screen_offset(-fx * (back - rear) / 32, -fy * (back - rear) / 32, quarter)
	var/list/seat_at = free_view_screen_offset(mx + fx * (fore + back) / 2, my + fy * (fore + back) / 2, quarter)
	var/list/lid_at = free_view_screen_offset(mx + fx * (back + rear) / 2, my + fy * (back + rear) / 2, quarter)
	. += list(solid_piece(A, art[2], "", null, seat_at + list(along[1], seat_far[1], along[2], seat_far[2]), lift + TILT_SEAT_UP, 0, storey, 0, 0, TRUE))
	var/list/lid = tilt_art(front, "", SOUTH)
	. += list(solid_piece(A, fv_tiles_ic, "white", lid[6], lid_at + list(along[1], lid_far[1], along[2], lid_far[2]), lift + top, 0, storey, 0.02, before))
	if (seen & way)
		. += list(solid_piece(A, art[1], "", null, upright_place(mx + fx * fore, my + fy * fore, ax * wide, ay * wide), lift, TILT_SEAT_UP, storey, 0.01))
		. += list(solid_piece(A, art[3], "", null, upright_place(mx + fx * back, my + fy * back, ax * wide, ay * wide), lift + TILT_SEAT_UP, top - TILT_SEAT_UP, storey, -0.01))
	if (seen & turn(way, 180))
		. += list(solid_piece(A, art[4], "", null, upright_place(mx + fx * rear, my + fy * rear, -ax * wide, -ay * wide), lift, top, storey, 0.02, before))
	for (var/hand in list(1, -1))
		var/side = turn(way, 90 * hand)
		if (!(seen & side))
			continue
		var/ex = mx + ax * hand * art[6] / 2
		var/ey = my + ay * hand * art[6] / 2
		var/icon/end = tilt_seat_end(A, hand == 1 ? WEST : EAST)
		if (end)
			var/along_seat = -hand * (fore - rear) / 32
			. += list(solid_piece(A, end, "", "#dcdcdc", upright_place(ex + fx * (fore + rear) / 2, ey + fy * (fore + rear) / 2, fx * along_seat, fy * along_seat), lift, top, storey, 0.02))
			continue
		. += list(solid_piece(A, lid[5], "", "#a8a8a8", upright_place(ex + fx * (fore + rear) / 2, ey + fy * (fore + rear) / 2, fx * (fore - rear) / 32, fy * (fore - rear) / 32), lift, TILT_SEAT_UP, storey, 0.01))
		. += list(solid_piece(A, lid[5], "", "#a8a8a8", upright_place(ex + fx * (back + rear) / 2, ey + fy * (back + rear) / 2, fx * (back - rear) / 32, fy * (back - rear) / 32), lift, top, storey, 0.02, before))

/// Builds a skirt face along cardinal side way of a table/bed.
/datum/free_view/proc/solid_side(atom/A, source, way, half_x, half_y, up, tall, storey)
	var/list/place
	switch (way)
		if (SOUTH)
			place = upright_place(0, -half_y, 1, 0)
		if (NORTH)
			place = upright_place(0, half_y, -1, 0)
		if (EAST)
			place = upright_place(half_x, 0, 0, 1)
		if (WEST)
			place = upright_place(-half_x, 0, 0, -1)
	return solid_piece(A, source, "", way & (EAST | WEST) ? "#a8a8a8" : null, place, up, tall, storey, -0.02)

/// Refreshes standalone door solids after nearby walls cut away or restore.
/datum/free_view/proc/look_doors(list/angles, each)
	var/list/fresh = list()
	var/list/gone = list()
	var/list/sets = raised_sets_for(angles)
	var/seen = sides_seen()
	for (var/atom/A as anything in solids)
		if (fv_is_door_atom(A) && !QDELETED(A) && A.loc)
			solid_look(A, TILT_SHAPE_DOOR, seen, solids, angles, each, sets, fresh, gone, FALSE)
	if (gone.len)
		owner.images -= gone
	if (fresh.len)
		owner.images += fresh

/// Updates solid atom A's 3D pieces (reusing existing images when unchanged or crossing quarters).
/datum/free_view/proc/solid_look(atom/A, shape, seen, list/kept, list/angles, each, list/sets, list/fresh, list/gone, reorder)
	var/list/had = solids[A]
	var/seen_key = seen
	if (shape == TILT_SHAPE_EDGE)
		var/ew = A.dir & (A.dir - 1) ? (A.dir & (NORTH | SOUTH)) : A.dir
		seen_key = (ew & (NORTH | SOUTH)) ? (seen & (NORTH | SOUTH)) : (seen & (EAST | WEST))
	else if (shape == TILT_SHAPE_DOOR)
		seen_key = door_way(A) == SOUTH ? !!(seen & SOUTH) : !!(seen & EAST)
	var/swung = shape == TILT_SHAPE_CAR && swings[A]
	var/key = "[seen_key],[quarter],[A.dir],[swung ? "swings" : "[A.x],[A.y],[A.z],[fv_ground_of(A)]"]"
	if (shape == TILT_SHAPE_CLIMB)
		climbs[A.loc] = A
		var/list/cached_climb = solid_adj[A]
		if (cached_climb && cached_climb[1] == A.loc && cached_climb[2] == A.dir && looks - cached_climb[4] < 3)
			key += cached_climb[3]
		else
			var/ck = fv_climb_key(A)
			solid_adj[A] = list(A.loc, A.dir, ck, looks)
			key += ck
	else if (climbs.len)
		key += ",[fv_on_climb(A)]"
	else
		key += ",0"
	if (shape == TILT_SHAPE_DOOR)
		key += ",[A.density],[fv_door_looks_shut(A)],[door_in_wall(A)],[door_way(A)],[door_framed(A, door_way(A))],[fv_has_reader() ? fv_storey_of(A) > round(tilt_cut(map_turn_atom_turf(A))) : 0]"
	var/extra_k = fv_solid_extra_key(A, shape)
	if (extra_k)
		key += extra_k
	if (shape == TILT_SHAPE_TABLE || shape == TILT_SHAPE_FACE || shape == TILT_SHAPE_BOX || shape == TILT_SHAPE_SOFA)
		var/list/cached_adj = solid_adj[A]
		if (cached_adj && cached_adj[1] == A.loc && cached_adj[2] == A.dir && looks - cached_adj[4] < 3)
			key += cached_adj[3]
		else
			var/adj
			if (shape == TILT_SHAPE_TABLE || shape == TILT_SHAPE_FACE)
				adj = ","
				for (var/way in free_view_cardinals())
					adj += fv_solid_joined(A, way, shape) ? "1" : "0"
			else if (shape == TILT_SHAPE_SOFA)
				adj = ",[fv_sofa_beside(A, turn(A.dir, 90))][fv_sofa_beside(A, turn(A.dir, -90))]"
			else
				adj = ",[stand_way(A)]"
			solid_adj[A] = list(A.loc, A.dir, adj, looks)
			key += adj
	if (had && (swung || had[SOLID_REC_LOOK] == A.appearance) && had[SOLID_REC_KEY] == key)
		kept[A] = had
		if (reorder && shape != TILT_SHAPE_PIT && !swung)
			for (var/list/piece as anything in had[SOLID_REC_PIECES])
				var/image/I = piece[1]
				I.layer = tilt_layer(A, piece[6], piece[5])
		return
	var/list/pieces = solid_pieces(A, shape, seen)
	var/list/reused = null
	if (had)
		if (had[SOLID_REC_LOOK] == A.appearance || (shape == TILT_SHAPE_DOOR && pieces.len && !pieces[1][8]))
			reused = solid_keep(had[SOLID_REC_PIECES], pieces)
		for (var/list/piece as anything in had[SOLID_REC_PIECES])
			if (!(reused && reused[piece[1]]))
				gone += piece[1]
		if (shape == TILT_SHAPE_DOOR && (had[SOLID_REC_LOOK] != A.appearance || had[SOLID_REC_DENSE] != A.density))
			door_moved(A.loc)
	else if (shape == TILT_SHAPE_DOOR && pieces.len && !pieces[1][8])
		door_wall_anew(A, gone)
	kept[A] = list(A.appearance, key, pieces, A.density)
	var/comes = !had && moves_with_storey(A, A.loc, 1)
	for (var/list/piece as anything in pieces)
		var/was_reused = reused && reused[piece[1]]
		if (comes && piece[8] && !was_reused)
			fade_in(piece[1])
		run_raised(piece, angles, each, sets)
		if (!was_reused)
			fresh += piece[1]

/// Reuses unchanged solid images from had in pieces and returns reused image = TRUE.
/datum/free_view/proc/solid_keep(list/had, list/pieces)
	. = list()
	for (var/n = 1 to pieces.len)
		var/list/piece = pieces[n]
		var/image/I = piece[1]
		for (var/list/old as anything in had)
			var/image/was = old[1]
			if (.[was] || was.loc != I.loc || was.icon != I.icon || was.icon_state != I.icon_state || was.dir != I.dir || was.override != I.override || was.alpha != I.alpha || was.pixel_x != I.pixel_x || was.pixel_y != I.pixel_y || was.pixel_w != I.pixel_w || was.pixel_z != I.pixel_z)
				continue
			if ((was.appearance_flags & KEEP_TOGETHER) != (I.appearance_flags & KEEP_TOGETHER) || was.overlays.len != I.overlays.len || was.vis_contents.len != I.vis_contents.len)
				continue
			if ((was.overlays.len && !(was.overlays ~= I.overlays)) || (was.vis_contents.len && !(was.vis_contents ~= I.vis_contents)))
				continue
			if (was.color != I.color)
				was.color = I.color
			if (abs(was.layer - I.layer) > TILT_PART / 10)
				was.layer = I.layer
			if (istype(was, /image/free_view_picture))
				var/image/free_view_picture/FW = was
				FW.tilt_key = piece[2]
			piece[1] = was
			.[was] = TRUE
			break

#undef SOLID_STOOL_BACK
#undef SOLID_TABLE_UP
#undef SOLID_LEGS
#undef SOLID_SEEN
#undef SOLID_DOOR_OUT
#undef SOLID_REC_LOOK
#undef SOLID_REC_KEY
#undef SOLID_REC_PIECES
#undef SOLID_REC_DENSE
