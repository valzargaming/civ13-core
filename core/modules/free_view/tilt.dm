// 2.5D tilted projection, raised wall/floor/roof geometry, cutaway logic, and
// 1-pass uniform / 2-pass gradient shading engine.
//
// Game-neutral renderer extracted from Civ13's tilt.dm and walls_raised.dm shading core.
// Preserves 100% of Wave 1 + Wave 2 optimizations: draw_raised_fast() hoisted loop,
// tilt_uniform_rgb() (0.012 threshold) 1-pass collapse, buried_top culling, seen_sides
// backface culling, frustum culling, quarter-independent raised_blanks, raised_keep()
// image reuse, floor_only fast key, and lighting-age remake skip.
//
// Ships with a built-in game-neutral default site reader (turf/atom density & opacity,
// area-based indoor cutaways, uniform lighting) so games without Civ13's side_view
// get working 2.5D walls, doors, rooms, and cutaways out of the box, while games
// like Civ13 override the fv_* virtuals for full multi-storey / 4-corner lighting parity.

#define TILT_ROWS 60 // max rows from centre ordered by depth
#define TILT_STUB 8 // pixels left of a wall cut away in front of the player
#define TILT_DARK 38 // unseen room block brightness (out of 255)
#define TILT_RESCAN 60 // deciseconds cached tile wall/floor scans remain valid
#define TILT_HALL 20 // tiles to scan for walls round an open indoor hall
#define TILT_HALL_STOREYS 4 // max gallery storeys visible across an open hall
#define TILT_GALLERY 10 // tiles hall floor extends under galleries
#define TILT_HALL_KEPT 600 // deciseconds cached hall flood-fill remains valid
#define TILT_BRIDGE 3 // tiles to open hall on both sides under a walkway
#define TILT_CUT 4 // rows in front of player where a 1-storey building cuts down
#define TILT_CUT_STOREYS 3 // extra storeys checked for cutaways
#define TILT_CUT_MORE 3 // extra rows per extra storey
#define TILT_PANE 38 // window pane pixel height in a wall
#define TILT_SILL 11 // window sill elevation in pixels
#define TILT_RUN 40 // max tiles followed along a wall: one that is cut down, or a row of openings in one
#define TILT_SIDE 0.25 // sine threshold for near_sides()
#define TILT_AJAR 7 // index of open doors map in tilt_site() record
#define TILT_UNSEEN -1
#define TILT_SEEN 1
#define TILT_REC_KEY 1
#define TILT_REC_PIECES 2
#define TILT_REC_MARKS 3
#define TILT_REC_AGE 4
#define TILT_REC_CUT 5
#define TILT_REMAKE 4
#define TILT_WALL_PICTURE 64 // pixel height of a wall texture state

// ---------------------------------------------------------------------------
// Standalone 2.5D layer, matrix, and shader helpers

/// Returns the layer of A on a tilted screen with top at bearing, storey, and part.
/proc/view_depth_layer(atom/A, bearing, storey = 0, part = 0, zero = 0)
	. = TILT_LAYER + clamp(free_view_depth_key(A, bearing) - zero, -TILT_ROWS, TILT_ROWS) * TILT_ROW + storey * TILT_LEVEL + part * TILT_PART
	if (part >= TILT_THINGS)
		. += clamp(creature_depth_true_layer(A) - TURF_LAYER, 0, 5) * TILT_PART * 0.15

/// Returns colour multiplied by light hex string.
/proc/tilt_lit(colour, light)
	if (light == "#ffffff")
		return colour
	if (!colour || colour == "#ffffff")
		return light
	if (!istext(colour))
		return colour
	var/list/C = rgb2num(colour)
	var/list/L = rgb2num(light)
	return rgb(C[1] * L[1] / 255, C[2] * L[2] / 255, C[3] * L[3] / 255)

/// Returns the transform matrix for a raised wall/floor face on ground turned by off degrees.
/proc/tilt_matrix(side, off, squash, up, tall)
	if (abs(off) < 0.005 && (side == "left" || side == "right"))
		// Keep side-wall matrices non-singular (det > 0) at 0 deg so Dream Seeker's animate() matrix interpolation does not blow up.
		off = side == "left" ? 0.005 : -0.005
	var/qx = sin(off) / squash
	var/qy = cos(off) / squash
	if (side == "top")
		return matrix(1, 0, up * qx, 0, 1, up * qy)
	var/k = tall / 32
	var/mid = up + tall / 2
	switch (side)
		if ("back")
			return matrix(-1, k * qx, mid * qx, 0, k * qy, mid * qy + 16)
		if ("left")
			return matrix(0, k * qx, mid * qx - 16, -1, k * qy, mid * qy)
		if ("right")
			return matrix(0, k * qx, mid * qx + 16, 1, k * qy, mid * qy)
	return matrix(1, k * qx, mid * qx, 0, k * qy, mid * qy - 16)

/// Returns TRUE when two colour matrices or hex strings are equal.
/proc/tilt_shade_same(a, b)
	if (a == b)
		return TRUE
	if (!islist(a) || !islist(b))
		return FALSE
	return a ~= b

var/global/list/tilt_darken_cache = null // lazy: "colour|share" = darkened hex
/// Returns colour blended toward black by share, lazily cached.
/proc/tilt_darken(colour, share)
	if (!tilt_darken_cache)
		tilt_darken_cache = list()
	var/key = "[colour]|[share]"
	. = tilt_darken_cache[key]
	if (!.)
		. = free_view_blend_rgb(colour, "#000000", share)
		tilt_darken_cache[key] = .

var/global/list/tilt_rgb_norm = null // lazy: "#rrggbb" = list(r/255, g/255, b/255)

/// Returns a flat "#rrggbb" midpoint string when 20-float shade matrix colour is uniform
/// (within ~3/255 across corners, <=1.5/255 max midpoint error), or null when a gradient is visible.
/proc/tilt_uniform_rgb(list/colour)
	if (!islist(colour) || colour.len < 19)
		return null
	if (abs(colour[1]) >= 0.012 || abs(colour[2]) >= 0.012 || abs(colour[3]) >= 0.012 || abs(colour[5]) >= 0.012 || abs(colour[6]) >= 0.012 || abs(colour[7]) >= 0.012 || abs(colour[9]) >= 0.012 || abs(colour[10]) >= 0.012 || abs(colour[11]) >= 0.012)
		return null
	var/r = colour[17] + 0.5 * colour[1] + 0.5 * colour[5] + 0.25 * colour[9]
	var/g = colour[18] + 0.5 * colour[2] + 0.5 * colour[6] + 0.25 * colour[10]
	var/b = colour[19] + 0.5 * colour[3] + 0.5 * colour[7] + 0.25 * colour[11]
	return rgb(round(clamp(r, 0, 1) * 255), round(clamp(g, 0, 1) * 255), round(clamp(b, 0, 1) * 255))

var/global/list/tilt_wall_cuts = null // lazy: "state|first-last" = cropped wall texture icon
/// Returns rows first to last of state in core_hooks().free_view_walls_icon(), or null when unavailable.
/proc/tilt_wall_cut(state, first, last, walls_ic = null)
	if (!walls_ic)
		walls_ic = core_hooks().free_view_walls_icon()
	if (!walls_ic)
		return null
	if (!tilt_wall_cuts)
		tilt_wall_cuts = list()
	var/key = "\ref[walls_ic]|[state]|[first]-[last]"
	. = tilt_wall_cuts[key]
	if (.)
		return
	var/icon/I = icon(walls_ic, state)
	I.Crop(1, first, 32, last)
	tilt_wall_cuts[key] = I
	return I

var/global/list/tilt_wall_overlays = null // lazy: 2-pass BLEND_MULTIPLY wall overlays
var/global/list/tilt_wall_direct_overlays = null // lazy: 1-pass BLEND_DEFAULT wall overlays

/// Lays rows first to last of state on M in 32px-tall slices so client rotation and scaling center on the face middle.
/proc/tilt_wall_fit(mutable_appearance/M, state, first, last, walls_ic = null)
	var/share = 32 / (last - first + 1)
	var/list/parts = list()
	for (var/low = first, low <= last, low += 32)
		var/icon/cut = tilt_wall_cut(state, low, min(low + 31, last), walls_ic)
		if (!cut)
			return
		if (last < low + 31)
			cut = icon(cut)
			cut.Crop(1, 1, 32, 32)
		var/mutable_appearance/part = new
		part.icon = cut
		part.appearance_flags = M.appearance_flags
		part.blend_mode = M.blend_mode
		part.plane = FLOAT_PLANE
		part.layer = FLOAT_LAYER
		var/matrix/fit = matrix()
		fit.Scale(1, share)
		fit.Translate(0, 16 * share - 16 + (low - first) * share)
		part.transform = fit
		parts += part
	M.overlays = parts

/// Returns the cached 2-pass BLEND_MULTIPLY wall material overlay for rows up..up+tall.
/proc/tilt_wall_overlay(state, up, tall, walls_ic = null)
	if (!walls_ic)
		walls_ic = core_hooks().free_view_walls_icon()
	if (!walls_ic)
		return null
	var/first = 1
	var/last = 32
	if (tall)
		first = clamp(round(up) % TILT_WALL_PICTURE + 1, 1, TILT_WALL_PICTURE)
		last = clamp(first + round(tall) - 1, first, TILT_WALL_PICTURE)
	if (!tilt_wall_overlays)
		tilt_wall_overlays = list()
	var/key = "\ref[walls_ic]|[state]|[first]-[last]"
	var/mutable_appearance/M = tilt_wall_overlays[key]
	if (!M)
		M = new
		M.appearance_flags = RESET_COLOR
		M.blend_mode = BLEND_MULTIPLY
		M.plane = FLOAT_PLANE
		M.layer = FLOAT_LAYER
		tilt_wall_fit(M, state, first, last, walls_ic)
		tilt_wall_overlays[key] = M
	return M

/// Returns the cached 1-pass BLEND_DEFAULT wall material overlay inheriting parent I.color directly.
/proc/tilt_wall_direct_overlay(state, up, tall, walls_ic = null)
	if (!walls_ic)
		walls_ic = core_hooks().free_view_walls_icon()
	if (!walls_ic)
		return null
	var/first = 1
	var/last = 32
	if (tall)
		first = clamp(round(up) % TILT_WALL_PICTURE + 1, 1, TILT_WALL_PICTURE)
		last = clamp(first + round(tall) - 1, first, TILT_WALL_PICTURE)
	if (!tilt_wall_direct_overlays)
		tilt_wall_direct_overlays = list()
	var/key = "\ref[walls_ic]|[state]|[first]-[last]"
	var/mutable_appearance/M = tilt_wall_direct_overlays[key]
	if (!M)
		M = new
		M.appearance_flags = 0
		M.blend_mode = BLEND_DEFAULT
		M.plane = FLOAT_PLANE
		M.layer = FLOAT_LAYER
		tilt_wall_fit(M, state, first, last, walls_ic)
		tilt_wall_direct_overlays[key] = M
	return M

/// Lays a wall material overlay on raised piece I.
/proc/tilt_wall_cover(image/I, state, up, tall, tiles_ic = null, walls_ic = null)
	var/mutable_appearance/ov = tilt_wall_overlay(state, up, tall, walls_ic)
	if (ov)
		tilt_cover(I, ov, tiles_ic)

/// Returns the bilinear light-face mutable_appearance for a 2-pass covered piece.
/proc/tilt_face(colour, tiles_ic = null)
	var/mutable_appearance/M = new
	M.icon = tiles_ic || core_hooks().free_view_tiles_icon()
	M.icon_state = "light"
	M.color = colour
	M.appearance_flags = RESET_COLOR
	M.plane = FLOAT_PLANE
	M.layer = FLOAT_LAYER
	return M

/// Returns the two layers of a floor with picture floor_info in light colour: the light is multiplied over the picture.
/// The other way round, a picture the client is still loading would leave a white floor in every lamp's light for a moment.
/proc/tilt_floor_layers(list/floor_info, colour, tiles_ic = null)
	var/mutable_appearance/light = tilt_face(colour, tiles_ic)
	light.blend_mode = BLEND_MULTIPLY
	var/mutable_appearance/M = new
	M.icon = floor_info[1]
	M.color = floor_info[2]
	M.appearance_flags = RESET_COLOR
	M.plane = FLOAT_PLANE
	M.layer = FLOAT_LAYER - 1 // under the light, which stays the first in the list
	return list(light, M)

/// Converts piece I to a 2-pass faced image and appends multiply overlay M.
/proc/tilt_cover(image/free_view_picture/I, mutable_appearance/M, tiles_ic = null)
	if (!I.faced)
		var/face = tilt_face(I.color, tiles_ic)
		I.faced = TRUE
		I.icon = null
		I.icon_state = ""
		I.color = null
		I.overlays += face
	I.overlays += M

/// Returns overlays sitting above the base light face of piece I.
/proc/tilt_laid(image/free_view_picture/I)
	var/list/laid = I.overlays.Copy()
	if (istype(I) && I.faced && laid.len)
		laid.Cut(1, 2)
	return laid

/// Returns the current shade color or color matrix of piece I.
/proc/tilt_shade_of(image/free_view_picture/I)
	if (!istype(I) || !I.faced || !I.overlays.len)
		return I.color
	var/mutable_appearance/M = I.overlays[1]
	return M.color

/// Updates piece I's shade, dynamically toggling 1-pass uniform <-> 2-pass gradient rendering.
/proc/tilt_shade(image/free_view_picture/I, colour, tiles_ic = null, walls_ic = null)
	if (!tiles_ic)
		tiles_ic = core_hooks().free_view_tiles_icon()
	if (istype(I) && I.floor_info)
		var/flat_f = istext(colour) ? colour : tilt_uniform_rgb(colour)
		if (flat_f)
			var/lit_f = tilt_lit(I.floor_info[2], flat_f)
			if (I.faced)
				I.faced = FALSE
				I.appearance_flags &= ~KEEP_TOGETHER
				I.overlays = null
				I.icon = I.floor_info[1]
				I.icon_state = ""
			if (I.color != lit_f)
				I.color = lit_f
			return
		if (!I.faced)
			I.faced = TRUE
			I.icon = null
			I.icon_state = ""
			I.color = null
		I.overlays = tilt_floor_layers(I.floor_info, colour, tiles_ic)
		return
	if (istype(I) && I.tex_info)
		var/flat_t = istext(colour) ? colour : tilt_uniform_rgb(colour)
		var/is_roof = !I.tex_info[3]
		if (flat_t)
			if (is_roof)
				if (I.faced)
					I.faced = FALSE
					I.appearance_flags &= ~KEEP_TOGETHER
					I.overlays = null
					I.icon = tilt_wall_cut(I.tex_info[1], 1, 32, walls_ic)
					I.icon_state = ""
				if (I.color != flat_t)
					I.color = flat_t
				return
			if (I.faced)
				var/list/ov = list(tilt_wall_direct_overlay(I.tex_info[1], I.tex_info[2], I.tex_info[3], walls_ic))
				if (I.overlays.len >= 3)
					ov += I.overlays[3]
				I.faced = FALSE
				I.appearance_flags &= ~KEEP_TOGETHER
				I.icon = null
				I.icon_state = ""
				I.overlays = ov
			if (I.color != flat_t)
				I.color = flat_t
			return
		if (!I.faced)
			var/list/ov = list(tilt_face(colour, tiles_ic), tilt_wall_overlay(I.tex_info[1], I.tex_info[2], I.tex_info[3], walls_ic))
			if (!is_roof && I.overlays.len >= 2)
				ov += I.overlays[2]
			I.faced = TRUE
			I.icon = null
			I.icon_state = ""
			I.color = null
			I.overlays = ov
		else
			I.overlays = list(tilt_face(colour, tiles_ic)) + tilt_laid(I)
		return
	if (istype(I) && I.faced)
		I.overlays = list(tilt_face(colour, tiles_ic)) + tilt_laid(I)
	else if (istext(colour))
		if (I.icon != tiles_ic || I.icon_state != "white")
			I.icon = tiles_ic
			I.icon_state = "white"
		I.color = colour
	else
		var/flat = tilt_uniform_rgb(colour)
		if (flat)
			if (I.icon != tiles_ic || I.icon_state != "white")
				I.icon = tiles_ic
				I.icon_state = "white"
			I.color = flat
		else
			if (I.icon != tiles_ic || I.icon_state != "light")
				I.icon = tiles_ic
				I.icon_state = "light"
			I.color = colour

var/global/list/tilt_floor_pictures = null // lazy: icon = hole-filled floor icon
/// Returns floor atom A's sprite composited over a dark backing so floor grates do not leak light.
/proc/tilt_floor_picture(atom/A, tiles_ic = null)
	if (!tilt_floor_pictures)
		tilt_floor_pictures = list()
	var/icon/cut = free_view_cut_icon(A.icon, A.icon_state, A.dir)
	var/key = cut || "null"
	. = tilt_floor_pictures[key]
	if (.)
		return
	if (!tiles_ic)
		tiles_ic = core_hooks().free_view_tiles_icon()
	if (!tiles_ic)
		tilt_floor_pictures[key] = cut
		return cut
	var/icon/whole = icon(tiles_ic, "white")
	whole.Blend("#181818", ICON_MULTIPLY)
	if (cut)
		whole.Blend(cut, ICON_OVERLAY)
	tilt_floor_pictures[key] = whole
	return whole

/// Propagates settled ground lighting to all tilted clients immediately.
/proc/tilt_lights_settled()
	for (var/client/C in core_hooks().free_view_clients())
		var/datum/free_view/V = C.free_view
		if (V && C.view_squash != 1 && V.lights && V.lights.len)
			V.look_light()

// ---------------------------------------------------------------------------
// Tilted state on /datum/free_view

/datum/free_view
	var/list/raised = null // turf = list(TILT_REC_...)
	var/list/raised_blanks = null // turf = list(atom = blank override) or FALSE
	var/list/raised_blanks_inv = null // turf = see_invisible cached
	var/list/raised_blanks_los = null // turf = blanks signature cached
	var/list/solids = null // atom = list(look, key, pieces, dense)
	var/list/solid_adj = null // atom = cached neighbour key tuple
	var/list/scanned = null // turf = next rescan timestamp
	var/list/stamps = null // turf = last site_stamp()
	var/list/marks = null // turf = incrementing site change counter
	var/mark_last = 0
	var/list/sites = null // turf = tile site parts
	var/cuts_by = null
	var/cuts_moved = FALSE
	var/list/cuts = null // turf = cutaway storey
	var/list/cut_whole = null // building_id or turf = TRUE
	var/list/cut_own = null // player's own building_id(s) = TRUE
	var/list/near_ways = null // cardinal directions facing viewer
	var/list/hall_rows = null
	var/turf/hall_rows_centre = null
	var/list/hall_floor = null
	var/list/hall_spans = null
	var/hall_read = 0
	var/raised_for = null
	var/list/lights = null // turf = hex light color
	var/floor_edge = 0 // pixels a floor over another storey is thick where it ends at open air; 0 draws no edges
	var/list/edged = null // lazy: turf = TRUE or FALSE, whether one of its floors ends beside open air
	var/list/floors_sent = null // lazy: floor picture = TRUE for those sent ahead of time
	var/lights_at = 0
	var/lights_sky_changed_at = 0
	var/lights_sky = null
	var/day_red = null
	var/day_green = 0
	var/day_blue = 0
	var/list/shade_corners = null
	var/list/floors_up = null
	var/turf/raised_from = null
	var/in_hall = FALSE
	var/hall_top = 0
	var/view_storey = 0
	var/view_ceiling = 1
	var/list/raised_sets = null
	var/list/raised_sets_angles = null
	var/list/upright_sets = null
	var/list/upright_sets_angles = null
	var/hall_hide_rev = 0
	var/frustum_active = FALSE
	var/frustum_key = null
	var/frustum_cx = 0
	var/frustum_cy = 0
	var/frustum_inner_r2 = -1
	var/frustum_hw = 0
	var/frustum_ht_top = 0
	var/frustum_ht_bot = 0
	var/list/frustum_vecs = null
	var/list/frustum_tile_in = null
	var/list/frustum_culled = null
	var/frustum_raised_bearing = null

// ---------------------------------------------------------------------------
// Virtual site-reader, lighting, and wall-style hooks (game-neutral defaults)

/datum/free_view/proc/fv_has_reader()
	return TRUE

/datum/free_view/proc/fv_is_inside_area(area/A)
	return FALSE

/datum/free_view/proc/fv_is_opening(atom/A)
	return FALSE

/datum/free_view/proc/fv_is_door_atom(atom/A)
	return FALSE

/// Returns TRUE while door atom A should be drawn shut in its wall (defaults to A.density).
/datum/free_view/proc/fv_door_looks_shut(atom/A)
	return A.density

/datum/free_view/proc/fv_is_open_door(atom/A)
	return fv_is_door_atom(A) && !fv_door_looks_shut(A)

/datum/free_view/proc/fv_is_window_frame(atom/A)
	return FALSE

/datum/free_view/proc/fv_door_closed_state(atom/A)
	return A.icon_state

/datum/free_view/proc/fv_is_roof_top_floor(atom/A)
	return FALSE

/datum/free_view/proc/fv_is_upper_deck(atom/A)
	return FALSE

/datum/free_view/proc/fv_is_lift_car(atom/A)
	return FALSE

/datum/free_view/proc/fv_lift_pieces(atom/A, seen, up, storey)
	return list()

/datum/free_view/proc/fv_is_blankable_raised(atom/A)
	return floor_up(A)

/datum/free_view/proc/fv_is_upper_floor_cover(atom/A)
	return FALSE

/datum/free_view/proc/fv_wall_light(atom/A)
	return FALSE

/datum/free_view/proc/fv_atom_hang(atom/A)
	return 0

/datum/free_view/proc/fv_ceiling_atom(atom/A)
	return FALSE

/datum/free_view/proc/fv_wall_style(turf/T, atom/wall)
	return null

/datum/free_view/proc/fv_roof_style(turf/T, atom/roof)
	return null

/// Returns what a raised floor made of A looks like: A itself, or a stand-in with its icon, icon_state, dir and color where the game colours A's own icon as it draws it.
/datum/free_view/proc/fv_floor_look(atom/A)
	return A

/datum/free_view/proc/fv_wall_texture(atom/A)
	return null

/// Returns list(material, colour) for the top of wall on T, or null for the plain dark one a building's walls have.
/datum/free_view/proc/fv_wall_top(turf/T, atom/wall)
	return null

/datum/free_view/proc/fv_roof_texture(atom/A)
	return null

/datum/free_view/proc/fv_tile_has_roof(turf/T)
	return FALSE

/datum/free_view/proc/fv_tile_sight(turf/T, list/hidden)
	return hidden[T] ? TILT_UNSEEN : TILT_SEEN

/datum/free_view/proc/fv_building_id(turf/T)
	if (!T)
		return null
	var/area/A = T.loc
	return (A && fv_is_inside_area(A)) ? A : null

/datum/free_view/proc/fv_wall_beside(turf/T, s)
	if (!T)
		return null
	for (var/way in free_view_cardinals())
		var/turf/N = get_step(T, way)
		if (!N)
			continue
		if (!s && N.density)
			return N
		for (var/obj/O in N) // any storey
			if (O.loc == N && O.density && O.opacity && fv_storey_of(O) == s && !fv_is_opening(O))
				return O
	return null

/// Default game-neutral tile_parts(): list(walls, openings, floors, top_storey, roof, ground).
/// A wall that is nowhere (no loc) stands for solid ground, such as rock round a cave; fv_wall_style() colours it.
/datum/free_view/proc/fv_tile_parts(turf/T)
	var/list/walls = list()
	var/list/openings = list()
	var/list/floors = list()
	var/top = 0
	var/atom/ground = T
	if (T.density)
		walls["0"] = T
	for (var/atom/movable/A in T) // any storey
		if (A.loc != T)
			continue
		var/s = fv_storey_of(A)
		if (s > top)
			top = s
		if (fv_is_opening(A))
			openings["[s]"] = A
		else if (isobj(A) && A.density && A.opacity && !walls["[s]"])
			walls["[s]"] = A
	for (var/s in openings)
		if (!walls[s])
			walls[s] = fv_wall_beside(T, text2num(s))
	return list(walls, openings, floors, top, null, ground)

/datum/free_view/proc/fv_tile_light(turf/T)
	return "#ffffff"

/datum/free_view/proc/fv_tile_has_lighting(turf/T)
	return FALSE

/datum/free_view/proc/fv_light_sky_key()
	return ""

/datum/free_view/proc/fv_light_changed_at(turf/T)
	return 0

/datum/free_view/proc/fv_look_day()
	return

/datum/free_view/proc/fv_piece_shade(list/piece)
	var/cname = piece[7]
	if (!tilt_rgb_norm)
		tilt_rgb_norm = list()
	var/list/norm = tilt_rgb_norm[cname]
	if (!norm)
		var/list/colour = rgb2num(cname)
		norm = list(colour[1] / 255, colour[2] / 255, colour[3] / 255)
		tilt_rgb_norm[cname] = norm
	var/turf/lit_by = piece[8]
	var/light = lit_by ? (lights[lit_by] || tile_light(lit_by)) : "#ffffff"
	if (light == "#ffffff")
		return list(0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1, norm[1], norm[2], norm[3], 0)
	var/list/L = rgb2num(light)
	return list(0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1, norm[1] * L[1] / 255, norm[2] * L[2] / 255, norm[3] * L[3] / 255, 0)

/datum/free_view/proc/fv_on_hall_look(top)
	return

/datum/free_view/proc/fv_hall_hide(list/tiles, cuts_changed = FALSE)
	return

// ---------------------------------------------------------------------------
// Matrix caching, layer math, and lighting

/datum/free_view/proc/sync_plane_masters()
	if (owner && planes && planes.len)
		draw()

/datum/free_view/proc/raised_sets_for(list/angles)
	if (raised_sets_angles != angles)
		raised_sets_angles = angles
		raised_sets = list()
	return raised_sets

/datum/free_view/proc/upright_sets_for(list/angles)
	if (upright_sets_angles != angles)
		upright_sets_angles = angles
		upright_sets = list()
	return upright_sets

/// Returns how far up the screen atom A stands off the ground in pixels.
/datum/free_view/proc/lift_of(atom/A)
	return (!owner || owner.view_squash == 1) ? 0 : TILT_FOOT + (!isnull(ground_base) ? fv_hill_lift(A) : 0) + fv_storey_of(A) * TILT_STOREY + fv_atom_flies(A) + fv_solid_on_table(A) + fv_solid_on_seat(A) + fv_on_deck(A) + fv_atom_hang(A) + (climbs.len ? fv_on_climb(A) : 0) - fv_in_pit(A)

/// Returns the layer of A on this tilted screen.
/datum/free_view/proc/tilt_layer(atom/A, storey, part)
	if (depth_trig_for != depth_bearing)
		depth_trig_for = depth_bearing
		depth_sin = sin(depth_bearing)
		depth_cos = cos(depth_bearing)
	. = TILT_LAYER + clamp(-(A.x * depth_sin + A.y * depth_cos) - depth_zero, -TILT_ROWS, TILT_ROWS) * TILT_ROW + storey * TILT_LEVEL + part * TILT_PART
	if (part >= TILT_THINGS)
		var/own_layer = A.layer
		if (ismob(A))
			var/mob/M = A
			if (M.creature_depth_hidden && own_layer == FLOAT_LAYER)
				own_layer = M.creature_depth_layer_kept
			. += order_inside(M, depth_sin, depth_cos)
		. += clamp(own_layer - TURF_LAYER, 0, 5) * TILT_PART * 0.15
		if (istype(A, /atom/movable))
			var/atom/movable/AM = A
			if (AM.bound_width > 32 || AM.bound_height > 32)
				. += (max(0, (1 - AM.bound_width / 32) * depth_sin) + max(0, (1 - AM.bound_height / 32) * depth_cos)) * TILT_ROW
	var/swung_near = fv_swung_nearer(A)
	if (swung_near)
		. += swung_near * TILT_ROW

/// Clears raised pieces and solids (or preserves reusable images across quarter crossings).
/datum/free_view/proc/clear_raised(crossing = FALSE)
	clear_covers()
	climbs = list()
	raised_sets_angles = null
	if (!crossing)
		scanned = list()
		stamps = list()
		marks = list()
		sites = list()
		solid_adj = list()
		lights = list()
		frustum_active = FALSE
		frustum_key = null
		frustum_vecs = null
		frustum_tile_in = null
		frustum_culled = null
		if (owner && raised_blanks.len)
			var/list/bgone = list()
			for (var/turf/T as anything in raised_blanks)
				var/list/blist = raised_blanks[T]
				if (islist(blist))
					for (var/atom/A as anything in blist)
						bgone += blist[A]
			if (bgone.len)
				owner.images -= bgone
		raised_blanks = list()
		raised_blanks_inv = list()
		raised_blanks_los = list()
	if (!raised.len && !solids.len)
		return
	if (crossing)
		if (owner && fades.len)
			var/list/fgone = list()
			for (var/atom/A as anything in solids.Copy())
				var/has_fade = FALSE
				for (var/list/piece as anything in solids[A][3])
					if (fades[piece[1]])
						has_fade = TRUE
						break
				if (has_fade)
					for (var/list/piece as anything in solids[A][3])
						fgone += piece[1]
					solids -= A
			for (var/turf/T as anything in raised.Copy())
				var/has_fade = FALSE
				for (var/list/piece as anything in raised[T][TILT_REC_PIECES])
					if (fades[piece[1]])
						has_fade = TRUE
						break
				if (has_fade)
					for (var/list/piece as anything in raised[T][TILT_REC_PIECES])
						fgone += piece[1]
					raised -= T
			if (fgone.len)
				owner.images -= fgone
		settled = list()
		carried_light = list()
		raised_for = null
		return
	if (owner)
		var/list/gone = list()
		for (var/atom/A as anything in solids)
			for (var/list/piece as anything in solids[A][3])
				gone += piece[1]
		for (var/turf/T as anything in raised)
			for (var/list/piece as anything in raised[T][TILT_REC_PIECES])
				gone += piece[1]
		if (gone.len)
			owner.images -= gone
	raised = list()
	solids = list()
	settled = list()
	carried_light = list()
	raised_for = null

/// Returns cached light color for turf T.
/datum/free_view/proc/tile_light(turf/T)
	if (!T)
		return "#ffffff"
	. = lights[T]
	if (.)
		return
	. = fv_tile_light(T)
	lights[T] = .

/// Returns tile corner indices for piece side on the current quarter.
/datum/free_view/proc/piece_corners(side)
	var/list/at
	switch (side)
		if ("laid")
			return list(3, 2, 4, 1)
		if ("front")
			at = list(3, 2)
		if ("left")
			at = list(4, 3)
		if ("right")
			at = list(2, 1)
		if ("back")
			at = list(1, 4)
		else
			at = list(3, 2, 4, 1)
	for (var/k = 1 to at.len)
		at[k] = (at[k] - 1 + quarter / 90) % 4 + 1
	return at

/// Returns the shade color or 20-float matrix for raised piece.
/datum/free_view/proc/piece_shade(list/piece)
	return fv_piece_shade(piece)

/// Refreshes lighting on changed turfs and propagates to raised pieces, solids, standing images, and mobs.
/datum/free_view/proc/look_light()
	var/sky = fv_light_sky_key()
	var/list/changed = carried_light
	carried_light = list()
	var/afresh = sky != lights_sky || !(looks % 20)
	if (sky != lights_sky)
		lights_sky_changed_at = world.time
	lights_sky = sky
	fv_look_day()
	for (var/turf/T as anything in lights)
		if (!afresh && fv_light_changed_at(T) < lights_at)
			continue
		var/now = fv_tile_light(T)
		if (now != lights[T])
			lights[T] = now
			changed[T] = TRUE
	lights_at = world.time
	if (changed.len)
		for (var/turf/T as anything in raised)
			light_pieces(raised[T][TILT_REC_PIECES], changed)
		for (var/atom/A as anything in solids)
			if (isturf(A.loc) && !changed[A.loc] && !order_is_wide(A))
				continue
			light_pieces(solids[A][3], changed)
		for (var/atom/A as anything in shown)
			if (shown[A][FREE_PIC_STANDS] && changed[A.loc])
				relight(A, shown[A], A.loc)
	for (var/mob/M in creatures)
		var/image/I = creatures[M]
		var/light = creature_light(M)
		if (I.color != light)
			I.color = light

/// Returns the light that creature M is drawn in on this screen: that of its tile.
/datum/free_view/proc/creature_light(mob/M)
	var/turf/T = isturf(M.loc) ? M.loc : map_turn_atom_turf(M)
	return T ? (lights[T] || tile_light(T)) : "#ffffff"

/// Updates lighting on raised pieces whose light turf is in changed.
/datum/free_view/proc/light_pieces(list/pieces, list/changed)
	var/tic = fv_tiles_ic
	var/wic = fv_walls_ic
	for (var/list/piece as anything in pieces)
		if (!piece[7] || !changed[piece[8]])
			continue
		var/light = lights[piece[8]]
		piece[9] = light
		var/image/I = piece[1]
		if (piece.len > 9)
			I.color = tilt_lit(piece[7], light)
			continue
		tilt_shade(I, piece_shade(piece), tic, wic)
		if (piece[2] != "laid")
			var/list/laid = tilt_laid(I)
			var/image/free_view_picture/FP = istype(I, /image/free_view_picture) ? I : null
			if (laid.len && !(FP && FP.tex_info && laid.len <= 1))
				var/list/over = I.overlays.Copy()
				var/mutable_appearance/M = new(over[over.len])
				if (M.blend_mode != BLEND_MULTIPLY && !M.icon && (M.appearance_flags & RESET_COLOR))
					M.color = light
					over[over.len] = M
					I.overlays = over

// ---------------------------------------------------------------------------
// Raised piece drawing (including Wave 2 hoisted draw_raised_fast())

/// Animates one raised or solid piece through angles.
/datum/free_view/proc/run_raised(list/piece, list/angles, each, list/sets)
	if (run_later || !piece[8])
		return
	if ((piece.len > 9 ? swings.len : swing_tiles.len) && fv_run_swinging(piece, angles, each))
		return
	var/image/I = piece[1]
	if (piece.len == 9)
		if (leaning_tiles.len && !isturf(I.loc))
			var/lean = leaning_tiles[map_turn_atom_turf(I.loc)]
			if (lean)
				fv_run_leaning(piece, lean, angles, each)
				return
		if (piece[2] == "back")
			if (I.alpha)
				I.alpha = 0
			return
		if (piece[2] == "left" || piece[2] == "right")
			if (angles.len == 1 && abs(angles[1]) < 0.05)
				if (I.alpha)
					I.alpha = 0
				return
			if (!(fades.len && fades[I]) && !I.alpha)
				I.alpha = 255
		if (istype(I.loc, /atom/movable) && I.alpha != 255)
			I.alpha = 255
	var/key = piece.len > 9 ? piece[2] : "[piece[2]],[piece[3]],[piece[4]]"
	var/list/M = sets[key]
	if (!M)
		M = list()
		for (var/k = 1 to angles.len)
			var/tip = tip_of(k)
			var/up = piece[3] * tip
			var/tall = piece[4] * max(tip, 0.01)
			if (piece[2] == "laid")
				var/matrix/laid = matrix()
				laid.Turn(-quarter)
				M += laid * tilt_matrix("top", angles[k], squash_at(k), up, 0)
			else
				M += piece.len > 9 ? tilt_face_matrix(piece[10], angles[k], squash_at(k), up, tall) : tilt_matrix(piece[2], angles[k], squash_at(k), up, tall)
		sets[key] = M
	var/list/alphas = null
	var/edge_fade = 0
	if (tips)
		if (piece[6] > view_storey && cut_own.len)
			alphas = tip_fade()
		else if (piece.len > 9)
			alphas = tip_shapes()
	else if (piece.len == 9 && (piece[2] == "left" || piece[2] == "right") && angles.len >= 2 && (abs(angles[1]) < 0.05 || abs(angles[angles.len]) < 0.05))
		// Avoid interpolating side-wall transforms into/out of near-singular 0 deg while keeping run_shown() on the straight_gm_of fast path.
		// Always hold the non-singular matrix even while fading so Dream Seeker never interpolates into det ~ 0.
		var/end_zero = abs(angles[angles.len]) < 0.05
		var/list/M_safe = M.Copy()
		var/fading = fades.len && fades[I]
		if (end_zero)
			M_safe[M_safe.len] = M_safe[M_safe.len - 1]
			if (!fading)
				edge_fade = -1
		else
			M_safe[1] = M_safe[2]
			if (!fading)
				edge_fade = 1
		M = M_safe
	if (alphas || (fades.len && fades[I]))
		tilt_gather(I)
	else if (I.appearance_flags & KEEP_TOGETHER)
		tilt_part(I)
	if (edge_fade > 0)
		I.alpha = 0
	run_shown(I, M, angles, each, alphas)
	if (edge_fade)
		var/fade_t = isnum(each) ? each : free_view_step_time(each, edge_fade < 0 ? angles.len - 1 : 1)
		if (edge_fade < 0 && angles.len > 2)
			var/delay_t = isnum(each) ? each * (angles.len - 2) : free_view_step_at(each, angles.len - 2)
			animate(I, alpha = 255, time = delay_t, flags = ANIMATION_PARALLEL)
			animate(alpha = 0, time = fade_t)
		else
			animate(I, alpha = edge_fade < 0 ? 0 : 255, time = fade_t, flags = ANIMATION_PARALLEL)

/// Draws all raised walls/floors, solids, leaving pieces, and tip covers.
/datum/free_view/proc/draw_raised(list/angles, each)
	var/list/sets = raised_sets_for(angles)
	if (straight && !tips && !run_later && !swings.len && !swing_tiles.len && !leaning_tiles.len && !climb_ends && !fv_has_vehicle_offset_riders())
		draw_raised_fast(angles, each, sets)
		for (var/image/I as anything in leaving)
			run_raised(leaving[I], angles, each, sets)
		draw_covers(angles, each)
		return
	for (var/turf/T as anything in raised)
		for (var/list/piece as anything in raised[T][TILT_REC_PIECES])
			if (piece[8])
				run_raised(piece, angles, each, sets)
	for (var/atom/A as anything in solids)
		for (var/list/piece as anything in solids[A][3])
			if (piece[8])
				run_raised(piece, angles, each, sets)
	for (var/image/I as anything in leaving)
		run_raised(leaving[I], angles, each, sets)
	draw_covers(angles, each)

/// Wave 2 hoisted straight-plane draw loop for static raised walls/floors/solids.
/datum/free_view/proc/draw_raised_fast(list/angles, each, list/sets)
	var/list/grounds = straight_grounds(angles)
	var/list/steps = order_angles == angles ? order_steps_row : order_through_row(angles)
	var/n = angles.len
	var/const_each = isnum(each)
	var/first_t = n >= 2 ? (const_each ? each : free_view_step_time(each, 1)) : 0
	var/t2 = n >= 3 ? (const_each ? each : free_view_step_time(each, 2)) : 0
	var/sx = straight_x
	var/sy = straight_y
	var/q = quarter
	var/ox = order_x
	var/oy = order_y
	var/tp = tilt_plane
	var/tic = fv_tiles_ic
	var/list/shift = order_shift
	var/s1x = shift ? shift[1] : 0
	var/s1y = shift ? shift[2] : 0
	var/s1c = shift ? shift[3] : 0
	var/list/S1 = steps ? steps[1] : null
	var/list/S2 = steps && n >= 2 ? steps[2] : null
	var/list/S3 = steps && n >= 3 ? steps[3] : null
	var/has_fades = fades.len > 0
	var/list/gm_map = list()
	var/matrix/G1 = grounds[1]
	var/g1_7 = G1.a - 1
	var/g1_8 = G1.b
	var/g1_9 = G1.d
	var/g1_10 = G1.e - 1
	var/g2_7 = 0
	var/g2_8 = 0
	var/g2_9 = 0
	var/g2_10 = 0
	var/g3_7 = 0
	var/g3_8 = 0
	var/g3_9 = 0
	var/g3_10 = 0
	if (n >= 2)
		var/matrix/G2 = grounds[2]
		g2_7 = G2.a - 1
		g2_8 = G2.b
		g2_9 = G2.d
		g2_10 = G2.e - 1
	if (n >= 3)
		var/matrix/G3 = grounds[3]
		g3_7 = G3.a - 1
		g3_8 = G3.b
		g3_9 = G3.d
		g3_10 = G3.e - 1
	for (var/turf/T as anything in raised)
		var/list/pieces = raised[T][TILT_REC_PIECES]
		if (!pieces.len)
			continue
		var/tx = T.x * 32 - sx
		var/ty = T.y * 32 - sy
		var/tfx
		var/tfy
		switch (q)
			if (90)
				tfx = -ty
				tfy = tx
			if (180)
				tfx = -tx
				tfy = -ty
			if (270)
				tfx = ty
				tfy = -tx
			else
				tfx = tx
				tfy = ty
		var/tox1 = g1_7 * tfx + g1_8 * tfy
		var/toy1 = g1_9 * tfx + g1_10 * tfy
		var/tox2 = n >= 2 ? (g2_7 * tfx + g2_8 * tfy) : 0
		var/toy2 = n >= 2 ? (g2_9 * tfx + g2_10 * tfy) : 0
		var/tox3 = n >= 3 ? (g3_7 * tfx + g3_8 * tfy) : 0
		var/toy3 = n >= 3 ? (g3_9 * tfx + g3_10 * tfy) : 0
		var/t_shift = shift ? (T.x * s1x + T.y * s1y + s1c) * TILT_ROW : 0
		var/tdx = T.x - ox
		var/tdy = T.y - oy
		var/l1 = S1 ? (tdx * S1[1] + tdy * S1[2]) : 0
		var/l2 = S2 ? (tdx * S2[1] + tdy * S2[2]) : 0
		var/l3 = S3 ? (tdx * S3[1] + tdy * S3[2]) : 0
		var/layer_moves = steps && (abs(l2 - l1) > 0.00001 || (n >= 3 && abs(l3 - l2) > 0.00001) || (n >= 4 && (tdx || tdy)))
		for (var/list/piece as anything in pieces)
			if (!piece[8])
				continue
			var/image/free_view_picture/I = piece[1]
			var/atom/A = I.loc
			if (A != T || I.plane != tp || I.trip || (has_fades && fades[I]))
				run_raised(piece, angles, each, sets)
				continue
			var/plen = piece.len
			if (plen == 9 && piece[2] == "back")
				if (I.alpha)
					I.alpha = 0
				continue
			var/side_edge = plen == 9 && (piece[2] == "left" || piece[2] == "right")
			if (side_edge)
				if (n == 1 && abs(angles[1]) < 0.05)
					if (I.alpha)
						I.alpha = 0
					continue
				if (!(n >= 2 && (abs(angles[1]) < 0.05 || abs(angles[n]) < 0.05)) && !I.alpha)
					I.alpha = 255
			if ((has_fades || I.faced) && (I.appearance_flags & KEEP_TOGETHER))
				tilt_part(I)
			var/key = I.tilt_key || (plen > 9 ? piece[2] : "[piece[2]],[piece[3]],[piece[4]]")
			var/list/gm = gm_map[key]
			if (!gm)
				var/list/M = sets[key]
				if (!M)
					M = list()
					for (var/k = 1 to n)
						if (piece[2] == "laid")
							var/matrix/laid = matrix()
							laid.Turn(-q)
							M += laid * tilt_matrix("top", angles[k], owner.view_squash, piece[3], 0)
						else
							M += plen > 9 ? tilt_face_matrix(piece[10], angles[k], owner.view_squash, piece[3], piece[4]) : tilt_matrix(piece[2], angles[k], owner.view_squash, piece[3], piece[4])
					sets[key] = M
				gm = straight_gm_of(M, grounds)
				gm_map[key] = gm
			var/base_layer = t_shift ? (I.layer - t_shift) : I.layer
			if (t_shift && (n < 2 || !layer_moves))
				I.layer = base_layer
			var/list/T1 = gm[1]
			if (I.plain_pos)
				if (side_edge && n >= 2 && (abs(angles[1]) < 0.05 || abs(angles[n]) < 0.05))
					// Avoid interpolating side-wall transforms into/out of near-singular 0 deg; hold the nearest non-zero matrix and fade alpha instead.
					var/end_zero = abs(angles[n]) < 0.05
					if (end_zero)
						if (n == 2)
							if (layer_moves)
								animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), layer = base_layer - l1, alpha = 255, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
								animate(layer = base_layer - l2, alpha = 0, time = first_t)
							else
								animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), alpha = 255, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
								animate(alpha = 0, time = first_t)
						else
							var/list/T2 = gm[2]
							if (layer_moves)
								animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), layer = base_layer - l1, alpha = 255, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
								animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
							else
								animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), alpha = 255, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
								animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
							for (var/k = 3 to n - 1)
								var/list/Tk = gm[k]
								if (layer_moves)
									var/list/Sk = steps[k]
									animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * tfx + Tk[8] * tfy, Tk[4], Tk[5], Tk[6] + Tk[9] * tfx + Tk[10] * tfy), layer = base_layer - (tdx * Sk[1] + tdy * Sk[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
								else
									animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * tfx + Tk[8] * tfy, Tk[4], Tk[5], Tk[6] + Tk[9] * tfx + Tk[10] * tfy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
							if (layer_moves)
								var/list/Sn = steps[n]
								animate(layer = base_layer - (tdx * Sn[1] + tdy * Sn[2]), alpha = 0, time = const_each ? each : free_view_step_time(each, n - 1))
							else
								animate(alpha = 0, time = const_each ? each : free_view_step_time(each, n - 1))
					else
						var/list/T2 = gm[2]
						if (layer_moves)
							animate(I, transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), layer = base_layer - l1, alpha = 0, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
							animate(layer = base_layer - l2, alpha = 255, time = first_t)
						else
							animate(I, transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), alpha = 0, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
							animate(alpha = 255, time = first_t)
						for (var/k = 3 to n)
							var/list/Tk = gm[k]
							if (layer_moves)
								var/list/Sk = steps[k]
								animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * tfx + Tk[8] * tfy, Tk[4], Tk[5], Tk[6] + Tk[9] * tfx + Tk[10] * tfy), layer = base_layer - (tdx * Sk[1] + tdy * Sk[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
							else
								animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * tfx + Tk[8] * tfy, Tk[4], Tk[5], Tk[6] + Tk[9] * tfx + Tk[10] * tfy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
				else if (n == 2)
					var/list/T2 = gm[2]
					if (layer_moves)
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					else
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
				else if (n == 3)
					var/list/T2 = gm[2]
					var/list/T3 = gm[3]
					if (layer_moves)
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T3[1], T3[2], T3[3] + tox3, T3[4], T3[5], T3[6] + toy3), layer = base_layer - l3, time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
					else
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T3[1], T3[2], T3[3] + tox3, T3[4], T3[5], T3[6] + toy3), time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
				else if (n >= 2)
					if (layer_moves)
						var/list/T2 = gm[2]
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						for (var/k = 3 to n)
							var/list/Tk = gm[k]
							var/list/Sk = steps[k]
							animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * tfx + Tk[8] * tfy, Tk[4], Tk[5], Tk[6] + Tk[9] * tfx + Tk[10] * tfy), layer = base_layer - (tdx * Sk[1] + tdy * Sk[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
					else
						var/list/T2 = gm[2]
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + tox2, T2[4], T2[5], T2[6] + toy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						for (var/k = 3 to n)
							var/list/Tk = gm[k]
							animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * tfx + Tk[8] * tfy, Tk[4], Tk[5], Tk[6] + Tk[9] * tfx + Tk[10] * tfy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
				else if (lockstep_active)
					I.transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + tox1, T1[4], T1[5], T1[6] + toy1), time = 0)
				continue
			var/fx = tfx
			var/fy = tfy
			if (I.pixel_x || I.pixel_y || I.pixel_w || I.pixel_z || isnull(I.icon_dx) || I.icon_dx || I.icon_dy)
				var/ix = tx + I.pixel_x
				var/iy = ty + I.pixel_y
				var/ir = I.pixel_w
				var/iu = I.pixel_z
				if (isnull(I.icon_dx))
					if (I.icon && I.icon != tic)
						var/list/psize = free_view_icon_size(I.icon)
						I.icon_dx = (psize[1] - 32) * 0.5
						I.icon_dy = (psize[2] - 32) * 0.5
					else
						I.icon_dx = 0
						I.icon_dy = 0
				ir += I.icon_dx
				iu += I.icon_dy
				switch (q)
					if (90)
						fx = -iy + ir
						fy = ix + iu
					if (180)
						fx = -ix + ir
						fy = -iy + iu
					if (270)
						fx = iy + ir
						fy = -ix + iu
					else
						fx = ix + ir
						fy = iy + iu
			if (n == 2)
				var/list/T2 = gm[2]
				if (side_edge && (abs(angles[1]) < 0.05 || abs(angles[2]) < 0.05))
					var/end_zero = abs(angles[2]) < 0.05
					var/list/Th = end_zero ? T1 : T2
					if (layer_moves)
						animate(I, transform = matrix(Th[1], Th[2], Th[3] + Th[7] * fx + Th[8] * fy, Th[4], Th[5], Th[6] + Th[9] * fx + Th[10] * fy), layer = base_layer - l1, alpha = end_zero ? 255 : 0, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(layer = base_layer - l2, alpha = end_zero ? 0 : 255, time = first_t)
					else
						animate(I, transform = matrix(Th[1], Th[2], Th[3] + Th[7] * fx + Th[8] * fy, Th[4], Th[5], Th[6] + Th[9] * fx + Th[10] * fy), alpha = end_zero ? 255 : 0, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(alpha = end_zero ? 0 : 255, time = first_t)
				else if (layer_moves)
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
			else if (n == 3)
				var/list/T2 = gm[2]
				var/list/T3 = gm[3]
				if (layer_moves)
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T3[1], T3[2], T3[3] + T3[7] * fx + T3[8] * fy, T3[4], T3[5], T3[6] + T3[9] * fx + T3[10] * fy), layer = base_layer - l3, time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T3[1], T3[2], T3[3] + T3[7] * fx + T3[8] * fy, T3[4], T3[5], T3[6] + T3[9] * fx + T3[10] * fy), time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
			else if (n >= 2)
				if (layer_moves)
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					var/list/T2 = gm[2]
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					for (var/k = 3 to n)
						var/list/Tk = gm[k]
						var/list/Sk = steps[k]
						animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), layer = base_layer - (tdx * Sk[1] + tdy * Sk[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					var/list/T2 = gm[2]
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					for (var/k = 3 to n)
						var/list/Tk = gm[k]
						animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
			else if (lockstep_active)
				I.transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy)
			else
				animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0)
	for (var/atom/A as anything in solids)
		var/list/pieces = solids[A][3]
		if (!pieces.len)
			continue
		var/atom/movable/AM = istype(A, /atom/movable) ? A : null
		if (AM && (!isturf(A.loc) || AM.step_x || AM.step_y || fv_atom_climbing(AM) || AM.bound_width > 32 || AM.bound_height > 32 || ismob(A) || straight_at[A] || (free_view_moved && free_view_moved[A])))
			for (var/list/piece as anything in pieces)
				if (piece[8])
					run_raised(piece, angles, each, sets)
			continue
		var/ax = A.x * 32 - sx + (AM ? AM.pixel_x : 0)
		var/ay = A.y * 32 - sy + (AM ? AM.pixel_y : 0)
		var/aright = AM ? AM.pixel_w : 0
		var/aup = AM ? AM.pixel_z : 0
		var/t_shift = shift ? (A.x * s1x + A.y * s1y + s1c) * TILT_ROW : 0
		var/tdx = A.x - ox
		var/tdy = A.y - oy
		var/l1 = S1 ? (tdx * S1[1] + tdy * S1[2]) : 0
		var/l2 = S2 ? (tdx * S2[1] + tdy * S2[2]) : 0
		var/l3 = S3 ? (tdx * S3[1] + tdy * S3[2]) : 0
		var/slayer_moves = steps && (abs(l2 - l1) > 0.00001 || (n >= 3 && abs(l3 - l2) > 0.00001) || (n >= 4 && (tdx || tdy)))
		var/afx
		var/afy
		switch (q)
			if (90)
				afx = -ay + aright
				afy = ax + aup
			if (180)
				afx = -ax + aright
				afy = -ay + aup
			if (270)
				afx = ay + aright
				afy = -ax + aup
			else
				afx = ax + aright
				afy = ay + aup
		var/aox1 = g1_7 * afx + g1_8 * afy
		var/aoy1 = g1_9 * afx + g1_10 * afy
		var/aox2 = n >= 2 ? (g2_7 * afx + g2_8 * afy) : 0
		var/aoy2 = n >= 2 ? (g2_9 * afx + g2_10 * afy) : 0
		var/aox3 = n >= 3 ? (g3_7 * afx + g3_8 * afy) : 0
		var/aoy3 = n >= 3 ? (g3_9 * afx + g3_10 * afy) : 0
		for (var/list/piece as anything in pieces)
			if (!piece[8])
				continue
			var/image/free_view_picture/I = piece[1]
			if (I.loc != A || I.plane != tp || I.trip || (has_fades && fades[I]))
				run_raised(piece, angles, each, sets)
				continue
			if ((has_fades || I.faced) && (I.appearance_flags & KEEP_TOGETHER))
				tilt_part(I)
			var/key = I.tilt_key || piece[2]
			var/list/gm = gm_map[key]
			if (!gm)
				var/list/M = sets[key]
				if (!M)
					M = list()
					for (var/k = 1 to n)
						M += tilt_face_matrix(piece[10], angles[k], owner.view_squash, piece[3], piece[4])
					sets[key] = M
				gm = straight_gm_of(M, grounds)
				gm_map[key] = gm
			var/sbase_layer = t_shift ? (I.layer - t_shift) : I.layer
			if (t_shift && (n < 2 || !slayer_moves))
				I.layer = sbase_layer
			var/list/T1 = gm[1]
			if (I.plain_pos)
				if (n == 2)
					var/list/T2 = gm[2]
					if (slayer_moves)
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), layer = sbase_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + aox2, T2[4], T2[5], T2[6] + aoy2), layer = sbase_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					else
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + aox2, T2[4], T2[5], T2[6] + aoy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
				else if (n == 3)
					var/list/T2 = gm[2]
					var/list/T3 = gm[3]
					if (slayer_moves)
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), layer = sbase_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + aox2, T2[4], T2[5], T2[6] + aoy2), layer = sbase_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T3[1], T3[2], T3[3] + aox3, T3[4], T3[5], T3[6] + aoy3), layer = sbase_layer - l3, time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
					else
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + aox2, T2[4], T2[5], T2[6] + aoy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T3[1], T3[2], T3[3] + aox3, T3[4], T3[5], T3[6] + aoy3), time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
				else if (n >= 2)
					if (slayer_moves)
						var/base_layer = sbase_layer
						var/list/T2 = gm[2]
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + aox2, T2[4], T2[5], T2[6] + aoy2), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						for (var/k = 3 to n)
							var/list/Tk = gm[k]
							var/list/Sk = steps[k]
							animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * afx + Tk[8] * afy, Tk[4], Tk[5], Tk[6] + Tk[9] * afx + Tk[10] * afy), layer = base_layer - (tdx * Sk[1] + tdy * Sk[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
					else
						var/list/T2 = gm[2]
						animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
						animate(transform = matrix(T2[1], T2[2], T2[3] + aox2, T2[4], T2[5], T2[6] + aoy2), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
						for (var/k = 3 to n)
							var/list/Tk = gm[k]
							animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * afx + Tk[8] * afy, Tk[4], Tk[5], Tk[6] + Tk[9] * afx + Tk[10] * afy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
				else if (lockstep_active)
					I.transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + aox1, T1[4], T1[5], T1[6] + aoy1), time = 0)
				continue
			if (isnull(I.icon_dx))
				if (I.icon && I.icon != tic)
					var/list/psize = free_view_icon_size(I.icon)
					I.icon_dx = (psize[1] - 32) * 0.5
					I.icon_dy = (psize[2] - 32) * 0.5
				else
					I.icon_dx = 0
					I.icon_dy = 0
			var/ix = ax + I.pixel_x
			var/iy = ay + I.pixel_y
			var/ir = aright + I.pixel_w + I.icon_dx
			var/iu = aup + I.pixel_z + I.icon_dy
			var/fx
			var/fy
			switch (q)
				if (90)
					fx = -iy + ir
					fy = ix + iu
				if (180)
					fx = -ix + ir
					fy = -iy + iu
				if (270)
					fx = iy + ir
					fy = -ix + iu
				else
					fx = ix + ir
					fy = iy + iu
			if (n == 2)
				var/list/T2 = gm[2]
				if (slayer_moves)
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), layer = sbase_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = sbase_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
			else if (n == 3)
				var/list/T2 = gm[2]
				var/list/T3 = gm[3]
				if (slayer_moves)
					var/base_layer = sbase_layer
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T3[1], T3[2], T3[3] + T3[7] * fx + T3[8] * fy, T3[4], T3[5], T3[6] + T3[9] * fx + T3[10] * fy), layer = base_layer - l3, time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					animate(transform = matrix(T3[1], T3[2], T3[3] + T3[7] * fx + T3[8] * fy, T3[4], T3[5], T3[6] + T3[9] * fx + T3[10] * fy), time = t2, flags = ANIMATION_LINEAR_TRANSFORM)
			else if (n >= 2)
				if (slayer_moves)
					var/base_layer = sbase_layer
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), layer = base_layer - l1, time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					var/list/T2 = gm[2]
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), layer = base_layer - l2, time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					for (var/k = 3 to n)
						var/list/Tk = gm[k]
						var/list/Sk = steps[k]
						animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), layer = base_layer - (tdx * Sk[1] + tdy * Sk[2]), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
				else
					animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
					var/list/T2 = gm[2]
					animate(transform = matrix(T2[1], T2[2], T2[3] + T2[7] * fx + T2[8] * fy, T2[4], T2[5], T2[6] + T2[9] * fx + T2[10] * fy), time = first_t, flags = ANIMATION_LINEAR_TRANSFORM)
					for (var/k = 3 to n)
						var/list/Tk = gm[k]
						animate(transform = matrix(Tk[1], Tk[2], Tk[3] + Tk[7] * fx + Tk[8] * fy, Tk[4], Tk[5], Tk[6] + Tk[9] * fx + Tk[10] * fy), time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
			else if (lockstep_active)
				I.transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy)
			else
				animate(I, transform = matrix(T1[1], T1[2], T1[3] + T1[7] * fx + T1[8] * fy, T1[4], T1[5], T1[6] + T1[9] * fx + T1[10] * fy), time = 0)

/// Runs the raised pieces belonging to moving floor A (e.g. a lift car).
/datum/free_view/proc/raised_rides(atom/movable/A, list/angles, each)
	var/list/rec = raised[A.loc]
	if (!rec)
		return
	for (var/list/piece as anything in rec[TILT_REC_PIECES])
		var/image/I = piece[1]
		if (I.loc == A)
			run_raised(piece, angles, each, list())

// ---------------------------------------------------------------------------
// Cutaway calculation and raised-tile reconciliation

/// Computes storey cutaways before look_over() scans tile contents. Returns TRUE if draw() ran.
/datum/free_view/proc/look_cut(list/tiles, bearing)
	var/was_storey = view_storey
	var/was_ceiling = view_ceiling
	var/was_hall = in_hall
	var/storey = fv_own_storey()
	climbed_from = storey > view_storey && fv_climbed() ? view_storey : null
	if (storey != view_storey)
		view_storey = storey
		draw()
		. = TRUE
	var/list/edges = tilt_inside()
	var/list/own = list()
	for (var/turf/T in edges)
		var/bid = fv_building_id(T)
		if (!isnull(bid))
			own[bid] = TRUE
	in_hall = edges.len && !isnull(hall_tile())
	view_ceiling = storey + 1
	if (in_hall)
		view_ceiling = max(view_ceiling, hall_ceiling(edges))
	else
		var/list/over = fv_tile_parts(centre)
		var/list/over_floors = over[3]
		while (view_ceiling < over[4] && !over_floors["[view_ceiling]"])
			view_ceiling++
	cuts_were = cuts_kept(tiles)
	cut_update(bearing, own)
	var/cut_by = "[jointext(near_ways, " ")],[view_ceiling],[in_hall],[cut_whole.len],[own.len]"
	if (cut_by != cuts_by)
		cuts_by = cut_by
		cuts_moved = TRUE
		if (view_storey != was_storey || view_ceiling != was_ceiling || in_hall != was_hall || !cuts_were || !settled.len)
			settled_for = null
		else
			var/list/dirs = free_view_cardinals()
			for (var/turf/ST as anything in sites)
				var/ncut = tilt_cut(ST)
				if (cuts_were[ST] != ncut)
					settled -= ST
					for (var/way in dirs)
						settled -= get_step(ST, way)
	var/was_hall_top = hall_top
	hall_look(in_hall && !storey ? min(view_ceiling - 1, TILT_HALL_STOREYS) : 0)
	var/turning = turn_time > 0 && world.time < turn_start + turn_time
	if (hall_top && (cuts_moved || hall_top != was_hall_top || !(looks % (turning ? 12 : 6))))
		fv_hall_hide(tiles, cuts_moved || hall_top != was_hall_top)
	if (. && owner && owner.mob && fv_atom_climbing(owner.mob))
		fv_ride_passes()

/// Returns where every tile was cut when it was last looked at, or null before the first look.
/// A short look, as in a running turn, asks about a few tiles only: what fades is told from what was cut before it.
/datum/free_view/proc/cuts_kept(list/tiles)
	if (!cuts)
		return null
	if (!cuts_known || cuts_known.len > tiles.len * 2)
		cuts_known = cuts.Copy()
	else
		for (var/turf/T as anything in cuts)
			cuts_known[T] = cuts[T]
	return cuts_known

/// Reconciles raised walls, upper floors, roofs, and unseen blocks for tiles.
/datum/free_view/proc/look_raised(list/tiles, reach, list/angles, each)
	var/list/sets = raised_sets_for(angles)
	var/list/fresh = list()
	var/list/gone = list()
	var/list/hidden = fv_los_hidden()
	var/order = order_key()
	var/reorder = raised_for != order
	var/list/known = list()
	var/list/unseen = list()
	var/list/seen_part = null
	raised_for = order
	var/see_inv = owner && owner.mob ? owner.mob.see_invisible : 100
	var/los_rev = fv_los_rev()
	var/blanks_sig = "[los_rev]|[hall_hide_rev]"
	var/list/loft_blanked = fv_loft_blanked()
	var/seen_sides = sides_seen()
	for (var/turf/T in raised)
		if (T.z != centre.z || get_dist(T, centre) > reach)
			for (var/list/piece as anything in raised[T][TILT_REC_PIECES])
				gone += piece[1]
			raised -= T
	for (var/turf/T in raised_blanks)
		if (T.z != centre.z || get_dist(T, centre) > reach)
			var/list/blist = raised_blanks[T]
			if (islist(blist))
				for (var/atom/A as anything in blist)
					gone += blist[A]
			raised_blanks -= T
			raised_blanks_inv -= T
			raised_blanks_los -= T
	for (var/turf/T in scanned)
		if (T.z != centre.z || get_dist(T, centre) > reach)
			scanned -= T
			edged?.Remove(T)
			stamps -= T
			marks -= T
			sites -= T
	if (lights.len > tiles.len + 64)
		var/light_reach = reach + 4
		for (var/turf/T as anything in lights)
			if (T.z != centre.z || get_dist(T, centre) > light_reach)
				lights -= T
	for (var/turf/T as anything in tiles)
		var/stale = world.time >= scanned[T]
		if (stale)
			read_site(T)
		var/list/had = raised[T]
		if (!sites[T] && !had)
			if (!isnull(raised_blanks[T]))
				var/list/blist = raised_blanks[T]
				if (islist(blist))
					for (var/atom/A as anything in blist)
						gone += blist[A]
				raised_blanks -= T
				raised_blanks_inv -= T
				raised_blanks_los -= T
			continue
		var/sight = hidden ? fv_tile_sight(T, hidden) : TILT_SEEN
		var/bid = fv_building_id(T)
		if (sight == TILT_SEEN && !isnull(bid))
			known[bid] = TRUE
			if (in_hall && cut_own[bid])
				seen_part = seen_part ? list(min(seen_part[1], T.x), min(seen_part[2], T.y), max(seen_part[3], T.x), max(seen_part[4], T.y)) : list(T.x, T.y, T.x, T.y)
		if (sight == TILT_UNSEEN && had && had[TILT_REC_KEY] != TILT_UNSEEN)
			for (var/list/piece as anything in had[TILT_REC_PIECES])
				gone += piece[1]
			raised -= T
		if (sight == TILT_UNSEEN)
			if (!isnull(raised_blanks[T]))
				var/list/blist = raised_blanks[T]
				if (islist(blist))
					for (var/atom/A as anything in blist)
						gone += blist[A]
				raised_blanks -= T
				raised_blanks_inv -= T
				raised_blanks_los -= T
			if (!isnull(bid))
				unseen += T
			continue
		var/list/sp = sites[T]
		var/list/turned = swing_tiles[T]
		var/atom/carrier = fv_carrier(T)
		var/lean = carrier == T ? 0 : fv_tilt_lean(carrier)
		var/cut = tilt_cut(T)
		if (frustum_active && !turned && !lean && carrier == T && !(frustum_tile_in && frustum_tile_in[T]))
			var/extra_bot = 1
			if (sp)
				var/top_s = sp[4]
				var/max_h
				if (sp[5] && cut > top_s + 1)
					max_h = (top_s + 1) * TILT_STOREY
				else if (cut == view_storey)
					max_h = view_storey * TILT_STOREY + TILT_STUB
				else
					max_h = (min(top_s, round(cut)) + 1) * TILT_STOREY
				extra_bot = max_h / (32 * owner.view_squash)
			if (!frustum_in(T.x, T.y, extra_bot))
				if (had)
					var/had_fading_f = FALSE
					if (fades.len)
						for (var/list/fp as anything in had[TILT_REC_PIECES])
							if (fades[fp[1]])
								had_fading_f = TRUE
								break
					if (!had_fading_f)
						for (var/list/piece as anything in had[TILT_REC_PIECES])
							gone += piece[1]
						raised -= T
						if (!isnull(raised_blanks[T]))
							var/list/blist_f = raised_blanks[T]
							if (islist(blist_f))
								for (var/atom/A as anything in blist_f)
									gone += blist_f[A]
							raised_blanks -= T
							raised_blanks_inv -= T
							raised_blanks_los -= T
						continue
				else
					if (!isnull(raised_blanks[T]))
						var/list/blist_f2 = raised_blanks[T]
						if (islist(blist_f2))
							for (var/atom/A as anything in blist_f2)
								gone += blist_f2[A]
						raised_blanks -= T
						raised_blanks_inv -= T
						raised_blanks_los -= T
					continue
		if (stale || isnull(raised_blanks[T]) || raised_blanks_inv[T] != see_inv || raised_blanks_los[T] != blanks_sig)
			raised_blanks_sync(T, see_inv, blanks_sig, hidden, loft_blanked, fresh, gone)
		if (floor_edge && (stale || isnull(edged?[T])))
			LAZYSET(edged, T, !!(sp && floor_ends(T, sp)))
		var/floor_only = sp && !length(sp[1]) && !length(sp[2]) && !length(sp[TILT_AJAR]) && !sp[5] && T != centre && !edged?[T]
		var/key
		if (floor_only)
			key = "F,[cut],[fv_ground_of(T)],[turned ? turned[1] : null],[!!lean]"
		else
			key = "[quarter],[seen_sides],[cut],[fv_ground_of(T)],[turned ? turned[1] : null],[!!lean]"
			for (var/way in near_ways)
				var/turf/N = get_step(T, way)
				key += N ? ",[tilt_cut(N)][cut == view_storey && tile_unseen(N) ? "u" : ""]" : ","
		var/same = had && had[TILT_REC_KEY] == key && !(reorder && turned)
		var/made_from = stale || !same ? (floor_only ? "[marks[T]]" : site_marks(T)) : null
		if (same && stale && had[TILT_REC_MARKS] == made_from)
			if (had[TILT_REC_AGE] < TILT_REMAKE)
				had[TILT_REC_AGE]++
				stale = FALSE
			else
				var/lit_at = had.len >= 6 ? had[6] : 0
				var/lit_dirty = lights_sky_changed_at > lit_at
				if (!lit_dirty)
					if (fv_light_changed_at(T) > lit_at)
						lit_dirty = TRUE
					else
						for (var/list/piece as anything in had[TILT_REC_PIECES])
							var/turf/LT = piece[8]
							if (LT && LT != T && fv_light_changed_at(LT) > lit_at)
								lit_dirty = TRUE
								break
				if (!lit_dirty)
					had[TILT_REC_AGE] = 0
					stale = FALSE
		if (same && !stale)
			if (reorder)
				var/more = lean ? fv_lean_layers(carrier) : 0
				for (var/list/piece as anything in had[TILT_REC_PIECES])
					var/image/I = piece[1]
					I.layer = tilt_layer(T, piece[6], piece[5]) + more
			continue
		if (carrier == T)
			leaning_tiles -= T
		else
			leaning_tiles[T] = lean
		var/list/pieces = raised_pieces(T, cut, TRUE, seen_sides)
		var/same_quarter = !had || drawn_for_quarter(had, floor_only)
		var/list/same_ones = had && carrier == T && !turned ? raised_keep(had[TILT_REC_PIECES], pieces, !same_quarter) : null
		if (had && same_quarter && carrier == T && !turned && had[TILT_REC_KEY] != key && had[TILT_REC_KEY] != TILT_UNSEEN)
			swap_pieces(had[TILT_REC_PIECES], pieces, same_ones, had.len < TILT_REC_CUT ? null : had[TILT_REC_CUT], cut, gone)
		else if (had)
			for (var/list/piece as anything in had[TILT_REC_PIECES])
				if (!(same_ones && same_ones[piece[1]]))
					gone += piece[1]
		else if (carrier == T && cuts_were && cuts_were[T] < cut)
			swap_pieces(null, pieces, null, isnull(cuts_were[T]) && !isnull(climbed_from) ? climbed_from + 0.5 : cuts_were[T], cut, gone)
		if (had)
			raised -= T
		raised[T] = list(key, pieces, made_from, 0, cut, world.time, quarter, seen_sides)
		for (var/list/piece as anything in pieces)
			if (same_ones && same_ones[piece[1]])
				if (!same_quarter && !run_later)
					run_raised(piece, angles, each, sets)
				continue
			run_raised(piece, angles, each, sets)
			fresh += piece[1]
	for (var/turf/T in unseen)
		var/list/had = raised[T]
		var/building = fv_building_id(T)
		var/cut = tilt_cut(T)
		if (!known[building] || (cut_own[building] ? !seen_part || T.x < seen_part[1] || T.y < seen_part[2] || T.x > seen_part[3] || T.y > seen_part[4] : cut != 99))
			if (had)
				for (var/list/piece as anything in had[TILT_REC_PIECES])
					gone += piece[1]
				raised -= T
			continue
		var/same_quarter = !had || had.len < 7 || had[7] == quarter
		var/same_seen = !had || had.len < 8 || had[8] == seen_sides
		if (had && had[TILT_REC_CUT] == cut && same_quarter && same_seen)
			if (reorder)
				for (var/list/piece as anything in had[TILT_REC_PIECES])
					var/image/I = piece[1]
					I.layer = tilt_layer(T, piece[6], piece[5])
			continue
		var/list/pieces = null
		if (cut_own[building])
			pieces = unseen_pieces(T, cut, seen_sides)
		else
			var/list/piece = roof_piece(T)
			pieces = piece ? list(piece) : list()
		var/list/same_ones = had ? raised_keep(had[TILT_REC_PIECES], pieces, !same_quarter) : null
		if (same_quarter)
			swap_pieces(had ? had[TILT_REC_PIECES] : null, pieces, same_ones, had ? had[TILT_REC_CUT] : (cuts_were ? cuts_were[T] : null), cut, gone)
		else if (had)
			for (var/list/piece as anything in had[TILT_REC_PIECES])
				if (!(same_ones && same_ones[piece[1]]))
					gone += piece[1]
		raised[T] = list(TILT_UNSEEN, pieces, null, 0, cut, world.time, quarter, seen_sides)
		for (var/list/piece as anything in pieces)
			if (same_ones && same_ones[piece[1]])
				if (!same_quarter && !run_later)
					run_raised(piece, angles, each, sets)
				continue
			run_raised(piece, angles, each, sets)
			fresh += piece[1]
	if (gone.len)
		owner.images -= gone
	if (fresh.len)
		owner.images += fresh

/// Returns TRUE when the pictures in raised record had are those of the quarter in hand.
/// A tile with floors only looks the same in every quarter, so its record may still name the one it was made in.
/datum/free_view/proc/drawn_for_quarter(list/had, floor_only)
	return had.len < 7 || had[7] == quarter || (floor_only && findtextEx(had[TILT_REC_KEY], "F,") == 1)

/// Reuses matching raised piece images across redraws and quarter crossings.
/datum/free_view/proc/raised_keep(list/had, list/pieces, crossed = FALSE)
	. = list()
	var/tic = fv_tiles_ic
	var/wic = fv_walls_ic
	for (var/n = 1 to pieces.len)
		var/list/piece = pieces[n]
		var/image/free_view_picture/I = piece[1]
		var/flat_face = piece[2] == "top" || piece[2] == "laid"
		for (var/list/old as anything in had)
			var/image/free_view_picture/was = old[1]
			if (.[was] || was.loc != I.loc || old.len != piece.len || old[3] != piece[3] || old[4] != piece[4] || old[5] != piece[5] || old[6] != piece[6])
				continue
			if (crossed)
				if (flat_face || old[2] == "top" || old[2] == "laid")
					if (old[2] != piece[2])
						continue
				else if (old[8] != piece[8])
					continue
			else if (old[2] != piece[2])
				continue
			if (was.override != I.override)
				continue
			var/same_art = FALSE
			if (istype(was) && istype(I) && was.floor_info && I.floor_info)
				same_art = was.floor_info[1] == I.floor_info[1] && was.floor_info[2] == I.floor_info[2]
			else if (istype(was) && istype(I) && was.tex_info && I.tex_info)
				var/list/was_laid = tilt_laid(was)
				var/list/i_laid = tilt_laid(I)
				same_art = (was.tex_info ~= I.tex_info) && (was_laid.len == i_laid.len)
				if (same_art && i_laid.len > 1)
					same_art = (was_laid[was_laid.len] == i_laid[i_laid.len])
			else if (istype(was) && istype(I) && !was.faced && !I.faced && !was.overlays.len && !I.overlays.len)
				same_art = (was.icon == I.icon && was.icon_state == I.icon_state)
			else
				var/list/laid = tilt_laid(was)
				same_art = (was.icon == I.icon && was.icon_state == I.icon_state && (laid ~= tilt_laid(I)))
			if (!same_art)
				continue
			var/shade = tilt_shade_of(I)
			if (istype(was) && was.floor_info && !I.faced)
				if (was.faced || was.color != I.color)
					tilt_shade(was, piece_shade(piece), tic, wic)
			else if (istype(was) && was.tex_info && !I.faced)
				if (was.faced || was.color != shade)
					tilt_shade(was, shade, tic, wic)
			else if (!tilt_shade_same(tilt_shade_of(was), shade) || (istype(was) && was.faced != (istype(I) && I.faced)))
				tilt_shade(was, shade, tic, wic)
			if (abs(was.layer - I.layer) > TILT_PART / 10)
				was.layer = I.layer
			if (istype(was))
				was.tilt_key = piece.len > 9 ? piece[2] : "[piece[2]],[piece[3]],[piece[4]]"
			piece[1] = was
			.[was] = TRUE
			break

// ---------------------------------------------------------------------------
// Indoor hall detection, site scanning, and cut rules

/// Returns TRUE when T is indoors and open to the roof (no upper floor over it).
/datum/free_view/proc/hall_open(turf/T)
	var/area/A = free_view_atom_area(T)
	return A && fv_is_inside_area(A) && isnull(fv_building_id(T))

/// Returns the open hall reference tile near centre, or null when not in an open hall.
/datum/free_view/proc/hall_tile()
	if (hall_open(centre))
		return centre
	if (view_storey || isnull(fv_building_id(centre)))
		return null
	var/static/list/hall_axes = list(NORTH, EAST)
	for (var/way in hall_axes)
		var/turf/near = null
		var/sides = 0
		for (var/side in list(way, turn(way, 180)))
			var/turf/T = centre
			for (var/i = 1 to TILT_BRIDGE)
				T = get_step(T, side)
				if (!T || walled(T, 0))
					break
				if (hall_open(T))
					sides++
					if (!near || get_dist(centre, T) < get_dist(centre, near))
						near = T
					break
		if (sides == 2)
			return near

/// Returns centre when in a building, or surrounding gallery edge tiles in an open hall.
/datum/free_view/proc/tilt_inside()
	. = list()
	var/turf/from = hall_tile()
	if (!from)
		return isnull(fv_building_id(centre)) ? . : list(centre)
	var/list/dirs = free_view_cardinals()
	var/list/ways = list(from, from, from, from)
	for (var/i = 1 to TILT_HALL)
		for (var/k = 1 to 4)
			var/turf/T = ways[k]
			T = T ? get_step(T, dirs[k]) : null
			if (T && !isnull(fv_building_id(T)))
				. += T
				T = null
			ways[k] = T

/// Returns the storey above the highest gallery around edges.
/datum/free_view/proc/hall_ceiling(list/edges)
	. = 0
	for (var/turf/T in edges)
		var/list/parts = fv_tile_parts(T)
		var/top = parts[4]
		. = max(., fv_is_roof_top_floor(parts[3]["[top]"]) ? top : top + 1)

/// Reads tile_parts() for T plus open doors at index TILT_AJAR, or null when T has nothing raised.
/datum/free_view/proc/tilt_site(turf/T)
	var/list/parts = fv_tile_parts(T)
	var/list/walls = parts[1]
	var/list/openings = parts[2]
	var/list/ajar = list()
	for (var/obj/D in T) // any storey
		if (D.loc == T && fv_is_open_door(D))
			var/ds = fv_storey_of(D)
			if (fv_wall_beside(T, ds))
				ajar["[ds]"] = D
	parts += list(ajar)
	return walls.len || openings.len || ajar.len || parts[4] || parts[5] ? parts : null

/// Refreshes cached site scan for T and bumps its mark counter when its appearance/density changed.
/datum/free_view/proc/read_site(turf/T)
	scanned[T] = world.time + TILT_RESCAN + (T.x * 3 + T.y * 7) % 30
	var/list/parts = tilt_site(T)
	if (parts)
		sites[T] = parts
	else
		sites -= T
	cuts -= T
	var/stamp = site_stamp(T, parts)
	if (stamps[T] != stamp)
		stamps[T] = stamp
		marks[T] = ++mark_last

/// Marks T and its cardinal neighbours stale so a door opening/closing updates its wall immediately.
/datum/free_view/proc/door_moved(turf/T)
	if (!T || !scanned[T])
		return
	read_site(T)
	scanned[T] = 1
	for (var/way in free_view_cardinals())
		var/turf/N = get_step(T, way)
		if (N && scanned[N])
			scanned[N] = 1
	raised_from = null

/// Draws T afresh at the next look when a wall, window or the like was set up or taken away there, not when its scan runs out seconds later.
/datum/free_view/proc/tile_changed(turf/T)
	if (!T || !scanned[T])
		return
	var/stood = sites[T]
	read_site(T)
	if (stood || sites[T])
		door_moved(T)
	else
		scanned[T] = 1

/// Notifies every tilted viewer that something was built or taken down on T. Games call it wherever a wall, window or floor changes.
/proc/free_views_tile_changed(turf/T)
	if (!T)
		return
	for (var/client/C in core_hooks().free_view_clients())
		if (C.view_squash != 1 && C.free_view)
			C.free_view.tile_changed(T)

/// Notifies every tilted viewer that door A opened or shut so it and its wall redraw immediately.
/proc/free_views_door_moved(atom/A)
	for (var/client/C in core_hooks().free_view_clients())
		if (C.view_squash != 1 && C.free_view)
			C.free_view.door_show(A)

/// Redraws door A and the walls around it immediately in the tick it opens or closes.
/datum/free_view/proc/door_show(atom/A)
	var/turf/T = map_turn_atom_turf(A)
	if (!T || !scanned[T])
		return
	door_moved(T)
	if (!owner || !centre || T.z != centre.z || !solids[A] || raised_for != order_key())
		return
	var/list/angles = leg_angles()
	var/each = leg_each(angles)
	var/list/fresh = list()
	var/list/gone = list()
	// The door first: its blank must be older than the wall that takes its place (door_wall_anew()).
	solid_look(A, TILT_SHAPE_DOOR, sides_seen(), solids, angles, each, raised_sets_for(angles), fresh, gone, FALSE)
	owner.images -= gone
	owner.images += fresh
	var/list/hidden = fv_los_hidden()
	var/list/round_it = list()
	for (var/turf/N in list(T, get_step(T, NORTH), get_step(T, SOUTH), get_step(T, EAST), get_step(T, WEST)))
		if (!N)
			continue
		var/list/had = raised[N]
		if (had && had[TILT_REC_KEY] != TILT_UNSEEN && (!hidden || fv_tile_sight(N, hidden) != TILT_UNSEEN))
			round_it += N
	if (round_it.len)
		look_raised(round_it, reach, angles, each)

/// Invalidates the wall around newly-shut door A so the wall is redrawn after A's blank override.
/datum/free_view/proc/door_wall_anew(atom/A, list/gone)
	var/turf/T = A.loc
	var/list/had = raised[T]
	if (!had)
		return
	for (var/list/piece as anything in had[TILT_REC_PIECES])
		var/image/I = piece[1]
		if (I.loc != A)
			continue
		for (var/list/old as anything in had[TILT_REC_PIECES])
			gone += old[1]
		raised -= T
		door_moved(T)
		raised_from = null
		return

/// Returns a change-detection stamp for T's walls, openings, and structures.
/datum/free_view/proc/site_stamp(turf/T, list/parts)
	. = "\ref[T.appearance]"
	for (var/obj/A in T) // any storey
		if (A.loc == T && !fv_is_item(A))
			. += "\ref[A]\ref[A.appearance][A.density]"
	if (parts)
		var/list/walls = parts[1]
		for (var/s in walls)
			var/atom/wall = walls[s]
			if (wall)
				. += "[s]\ref[wall.appearance]"

/// Returns a key combining T's mark counter with surrounding neighbor marks and cut levels.
/datum/free_view/proc/site_marks(turf/T)
	. = "[marks[T]]"
	var/static/list/cardinal_sides = list("front", "left", "right", "back")
	for (var/side in cardinal_sides)
		var/turf/N = beside(T, side)
		. += N ? ",[marks[N]] [tilt_cut(N)]" : ","

/// Returns TRUE when T is hidden by LOS.
/datum/free_view/proc/tile_unseen(turf/T)
	var/list/hidden = fv_los_hidden()
	return hidden && fv_tile_sight(T, hidden) == TILT_UNSEEN

/// Returns the raised roof piece for T, or null when T has none.
/datum/free_view/proc/roof_piece(turf/T)
	var/list/parts = site_parts(T)
	if (!parts)
		return null
	var/top = parts[4]
	if (parts[5] && !roof_in_wall(T, parts))
		return roof_top(T, parts[5], top)
	var/obj/deck = parts[3]["[top]"]
	return deck && fv_is_upper_deck(deck) ? floor_piece(T, deck, top * TILT_STOREY, top) : null

/// Returns TRUE when the roof on T spans an opening whose flanking wall has no roof.
/datum/free_view/proc/roof_in_wall(turf/T, list/parts)
	var/top = parts[4]
	var/ajar = parts[TILT_AJAR]["[top]"]
	if (!parts[2]["[top]"] && !ajar)
		return FALSE
	var/atom/wall = ajar ? fv_wall_beside(T, top) : parts[1]["[top]"]
	var/turf/N = map_turn_atom_turf(wall)
	return N && N != T && !fv_tile_has_roof(N)

/// Builds the raised roof piece over the storeys of T.
/datum/free_view/proc/roof_top(turf/T, atom/roof, top)
	var/tex = fv_roof_texture(roof)
	var/list/style = tex ? fv_roof_style(T, roof) : null
	return raised_piece(fv_carrier(T), null, style ? style[5] : free_view_avg_colour(roof), "top", (top + 1) * TILT_STOREY, 0, TILT_CREATURES, top, texture = tex)

/// Returns TRUE while a non-swinging turn leg is actively running.
/datum/free_view/proc/leg_running()
	return !swing && turn_time > 0 && world.time < turn_start + turn_time

/// Returns cardinal directions facing the viewer for bearing (or across the current leg).
/datum/free_view/proc/near_sides(bearing)
	var/sides = 0
	for (var/at in leg_running() ? list(turn_from, turn_to) : list(bearing))
		var/x = -sin(at)
		var/y = -cos(at)
		if (abs(x) > TILT_SIDE)
			sides |= x > 0 ? EAST : WEST
		if (abs(y) > TILT_SIDE)
			sides |= y > 0 ? NORTH : SOUTH
	. = list()
	for (var/way in free_view_cardinals())
		if (sides & way)
			. += way

/// Returns a signature for sides visible during the current leg.
/datum/free_view/proc/leg_sides()
	return "[jointext(near_sides(bearing_now()), " ")],[sides_seen()]"

/// Computes near_ways and cut_whole buildings/walls obstructing the player.
/datum/free_view/proc/cut_update(bearing, list/own)
	cut_own = own
	cuts = list()
	if (hall_rows_centre != centre || world.time >= hall_read + TILT_HALL_KEPT)
		hall_rows = list()
		hall_rows_centre = centre
	near_ways = near_sides(bearing)
	if (in_hall)
		read_hall()
	var/x = -sin(bearing)
	var/y = -cos(bearing)
	var/list/dirs = free_view_cardinals()
	cut_whole = list()
	for (var/k = 1 to TILT_CUT + TILT_CUT_MORE * TILT_CUT_STOREYS)
		for (var/across = -1 to 1)
			var/turf/T = locate(round(centre.x + x * k + y * across, 1), round(centre.y + y * k - x * across, 1), centre.z)
			if (!T || T == centre)
				continue
			var/list/parts = site_parts(T)
			if (!parts)
				continue
			if (k > TILT_CUT + TILT_CUT_MORE * parts[4])
				continue
			var/bid = fv_building_id(T)
			if (!isnull(bid))
				cut_whole[bid] = TRUE
				continue
			if (!walled(T, view_storey))
				continue
			cut_whole[T] = TRUE
			for (var/way in dirs)
				var/turf/N = get_step(T, way)
				for (var/i = 1 to TILT_RUN)
					if (!N || !walled(N, view_storey))
						break
					cut_whole[N] = TRUE
					N = get_step(N, way)

/// Returns cached tilt_site(T) when scanned, else computes on demand.
/datum/free_view/proc/site_parts(turf/T)
	return scanned[T] ? sites[T] : tilt_site(T)

/// Updates open-hall gallery visibility level and invokes fv_on_hall_look().
/datum/free_view/proc/hall_look(top)
	if (top == hall_top)
		return
	hall_top = top
	hall_hide_rev++
	fv_on_hall_look(top)

/// Returns TRUE when T has a wall or opening on storey s.
/datum/free_view/proc/walled(turf/T, s)
	var/list/parts = site_parts(T)
	if (!parts)
		return FALSE
	var/list/walls = parts[1]
	var/list/openings = parts[2]
	var/list/ajar = parts[TILT_AJAR]
	return !!(walls["[s]"] || openings["[s]"] || ajar["[s]"])

/// Returns the lowest storey of T cut away for the player, or 99 when uncut.
/datum/free_view/proc/tilt_cut(turf/T)
	. = cuts[T]
	if (!isnull(.))
		return
	. = 99
	var/building = fv_building_id(T)
	if (!isnull(building) && cut_own[building])
		. = view_ceiling - 0.5
		if (!in_hall && walled(T, view_storey) ? hides_room(T) : ahead(T))
			. = view_storey
	else if (cut_whole[building || T])
		. = view_storey
	cuts[T] = .

/// Returns TRUE when T sits on the viewer's side of centre.
/datum/free_view/proc/ahead(turf/T)
	var/sides = 0
	for (var/way in near_ways)
		if (way & (EAST | WEST) ? (way == EAST ? T.x > centre.x : T.x < centre.x) : (way == NORTH ? T.y > centre.y : T.y < centre.y))
			if (!in_hall || hall_behind(T, way))
				return TRUE
			sides++
	return sides > 1

/// Returns TRUE when T lies in front of the player's hall along direction way.
/datum/free_view/proc/hall_behind(turf/T, way)
	var/along = way & (EAST | WEST)
	if (before_row(T, way, hall_row(along, along ? T.y : T.x)))
		return TRUE
	if (hall_floor[T])
		return FALSE
	if (before_hall(T, way))
		return TRUE
	for (var/side in list(turn(way, 90), turn(way, -90)))
		var/turf/N = get_step(T, side)
		var/turf/outer = get_step(T, turn(side, 180))
		if (N && !hall_floor[N] && !hall_floor[get_step(N, turn(way, 180))] && before_hall(N, way) && (!outer || isnull(fv_building_id(outer))))
			return TRUE
	return FALSE

/datum/free_view/proc/before_row(turf/T, way, list/ends)
	if (!ends || !ends[1])
		return FALSE
	var/at = way & (EAST | WEST) ? T.x : T.y
	return way & (NORTH | EAST) ? at > ends[1] : at < ends[2]

/datum/free_view/proc/before_hall(turf/T, way)
	return before_row(T, way, hall_spans[way & (EAST | WEST) ? "y[T.y]" : "x[T.x]"])

/// Flood-fills the open floor and adjacent under-gallery tiles of the player's hall.
/datum/free_view/proc/read_hall()
	var/turf/from = hall_tile()
	if (!from || (hall_floor[from] && world.time < hall_read + TILT_HALL_KEPT))
		return
	hall_read = world.time
	hall_spans = list()
	hall_floor = list()
	hall_floor[from] = 1
	var/list/kinds = list()
	var/list/found = list(from)
	var/list/dirs = free_view_cardinals()
	for (var/i = 1, i <= found.len, i++)
		var/turf/F = found[i]
		var/far = hall_floor[F] + 1
		for (var/way in dirs)
			var/turf/N = get_step(F, way)
			if (!N)
				continue
			var/open = kinds[N]
			if (isnull(open))
				var/nbid = fv_building_id(N)
				open = isnull(nbid) ? (hall_open(N) || -1) : (cut_own[nbid] ? FALSE : -1)
				if (get_dist(N, from) > TILT_HALL * 2 || (open != -1 && walled(N, 0)))
					open = -1
				kinds[N] = open
			if (open == -1)
				continue
			var/there = open ? 1 : far
			if (there > TILT_GALLERY + 1 || (hall_floor[N] && hall_floor[N] <= there))
				continue
			hall_floor[N] = there
			found += N
	for (var/turf/F as anything in hall_floor)
		for (var/key in list("x[F.x]", "y[F.y]"))
			var/at = key == "x[F.x]" ? F.y : F.x
			var/list/ends = hall_spans[key]
			if (ends)
				ends[1] = min(ends[1], at)
				ends[2] = max(ends[2], at)
			else
				hall_spans[key] = list(at, at)

/// Returns the first and last open-hall coordinate along row/column line.
/datum/free_view/proc/hall_row(along, line)
	var/key = "[along ? "y" : "x"][line]"
	. = hall_rows[key]
	if (.)
		return
	. = list(0, 0)
	for (var/i = -TILT_HALL to TILT_HALL)
		var/turf/N = along ? locate(centre.x + i, line, centre.z) : locate(line, centre.y + i, centre.z)
		if (N && hall_open(N))
			.[2] = along ? N.x : N.y
			.[1] ||= .[2]
	hall_rows[key] = .

/// Returns TRUE when a wall on T sits between the viewer and an indoor room tile.
/datum/free_view/proc/hides_room(turf/T)
	var/corner = 0
	for (var/way in near_ways)
		corner |= way
		if (room(get_step(T, turn(way, 180))))
			return TRUE
	return near_ways.len > 1 && room(get_step(T, turn(corner, 180)))

/// Returns TRUE when T is open floor inside the player's building or open hall.
/datum/free_view/proc/room(turf/T)
	if (!T || walled(T, view_storey))
		return FALSE
	var/bid = fv_building_id(T)
	return isnull(bid) ? hall_open(T) : cut_own[bid]

/// Returns the turf one step toward screen side ("front", "back", "left", "right") of T.
/datum/free_view/proc/beside(turf/T, side)
	switch (quarter)
		if (0)
			return get_step(T, side == "front" ? SOUTH : side == "right" ? EAST : side == "left" ? WEST : NORTH)
		if (90)
			return get_step(T, side == "front" ? WEST : side == "right" ? SOUTH : side == "left" ? NORTH : EAST)
		if (180)
			return get_step(T, side == "front" ? NORTH : side == "right" ? WEST : side == "left" ? EAST : SOUTH)
		if (270)
			return get_step(T, side == "front" ? EAST : side == "right" ? NORTH : side == "left" ? SOUTH : WEST)
	var/way = quarter + (side == "front" ? 180 : side == "right" ? 90 : side == "left" ? 270 : 0)
	return get_step(T, map_turn_angle2dir(way % 360))

// ---------------------------------------------------------------------------
// Raised wall, floor, roof, and opening piece construction

/// Keeps quarter-independent blank overrides for flat roofs/upper floors on T in sync.
/datum/free_view/proc/raised_blanks_sync(turf/T, see_inv, blanks_sig, list/los_hidden, list/loft_blanked, list/fresh, list/gone)
	var/list/old = islist(raised_blanks[T]) ? raised_blanks[T] : null
	var/list/keep = null
	for (var/obj/A in T) // any storey
		if (A.loc == T && A.invisibility <= see_inv && !(los_hidden && los_hidden[A]) && !(loft_blanked && loft_blanked[A]) && fv_is_blankable_raised(A))
			if (!keep)
				keep = list()
			var/image/I = old ? old[A] : null
			if (!I)
				I = new /image/free_view_picture(null, A)
				I.override = TRUE
				fresh += I
			keep[A] = I
	if (old)
		for (var/atom/A as anything in old)
			if (!(keep && keep[A]))
				gone += old[A]
	raised_blanks[T] = keep || FALSE
	raised_blanks_inv[T] = see_inv
	raised_blanks_los[T] = blanks_sig

/// Returns the wall nearest to T along its row of openings on storey s, or null.
/datum/free_view/proc/wall_along(turf/T, s)
	. = fv_wall_beside(T, s)
	if (.)
		return
	var/list/dirs = free_view_cardinals()
	var/list/ways = list(T, T, T, T)
	for (var/n = 1 to TILT_RUN)
		var/going = FALSE
		for (var/k = 1 to 4)
			var/turf/N = ways[k]
			N = N ? get_step(N, dirs[k]) : null
			var/list/parts = N && site_parts(N)
			if (!parts || !parts[2]["[s]"])
				ways[k] = null
				continue
			. = fv_wall_beside(N, s)
			if (.)
				return
			ways[k] = N
			going = TRUE
		if (!going)
			return

/// Builds all raised wall, floor, and roof pieces for tile T up to cutaway storey cut.
/datum/free_view/proc/raised_pieces(turf/T, cut, skip_blanks = FALSE, seen_sides = 0)
	. = list()
	var/list/parts = site_parts(T)
	if (!parts)
		return
	var/list/walls = parts[1]
	var/list/openings = parts[2]
	var/list/floors = parts[3]
	var/top = parts[4]
	var/atom/roof = parts[5]
	var/list/ajar = parts[TILT_AJAR]
	if (!skip_blanks)
		var/see_inv = owner && owner.mob ? owner.mob.see_invisible : 100
		var/list/los_hidden = fv_los_hidden()
		for (var/obj/A in T) // any storey
			if (A.loc == T && A.invisibility <= see_inv && !(los_hidden && los_hidden[A]) && fv_is_blankable_raised(A))
				. += list(blank_piece(A))
	var/list/next = null
	var/list/next_open = null
	var/list/next_cut = null
	var/list/next_turf = null
	var/atom/base = fv_carrier(T)
	var/cull_back = seen_sides && !swing_tiles[T] && !leaning_tiles[T]
	var/left_dir = quarter == 0 ? WEST : quarter == 90 ? NORTH : quarter == 180 ? EAST : SOUTH
	var/right_dir = quarter == 0 ? EAST : quarter == 90 ? SOUTH : quarter == 180 ? WEST : NORTH
	if (walls.len || openings.len || ajar.len)
		next = list()
		next_open = list()
		next_cut = list()
		next_turf = list()
		var/list/side_list
		if (swing_tiles[T] || leaning_tiles[T])
			side_list = list("front", "left", "right", "back")
		else if (cull_back)
			side_list = list("front")
			if (seen_sides & left_dir)
				side_list += "left"
			if (seen_sides & right_dir)
				side_list += "right"
		else
			side_list = list("front", "left", "right")
		for (var/side in side_list)
			var/turf/N = beside(T, side)
			next_turf[side] = N
			var/list/beyond = N ? site_parts(N) : null
			next[side] = beyond ? beyond[1] : list()
			next_open[side] = beyond ? beyond[2] : list()
			next_cut[side] = N ? tilt_cut(N) : 0
			if (cut == view_storey && next[side]["[cut]"] && tile_unseen(N))
				next[side] = list()
	var/max_s = min(top, round(cut))
	var/has_roof = roof && cut > top + 1 && !roof_in_wall(T, parts)
	for (var/s = 0 to max_s)
		var/up = s * TILT_STOREY
		var/atom/opening = openings["[s]"]
		var/alone = opening && fv_is_door_atom(opening) && !door_in_wall(opening)
		// For an opening walls holds what its wall is built of. A door that stands alone shows the floor it stands on.
		if (s && floors["[s]"] && (opening ? alone : !walls["[s]"]))
			. += fv_is_lift_car(floors["[s]"]) ? fv_lift_pieces(floors["[s]"], NORTH | SOUTH | EAST | WEST, up, s) : list(floor_piece(T, floors["[s]"], up, s))
			if (floor_edge)
				. += edge_pieces(T, floors["[s]"], up, s, !cull_back || (seen_sides & left_dir), !cull_back || (seen_sides & right_dir))
		var/atom/wall = walls["[s]"] || (opening && wall_along(T, s)) || opening
		var/stub = s == cut
		var/tall = stub ? TILT_STUB : TILT_STOREY
		var/lintel = !wall && ajar["[s]"] && !stub
		if (lintel)
			wall = fv_wall_beside(T, s)
			up += TILT_DOOR
			tall -= TILT_DOOR
		if (!wall || alone)
			continue
		var/list/style = fv_wall_style(T, wall)
		var/colour = style ? style[2] : free_view_avg_colour(wall)
		var/texture = style ? style[1] : fv_wall_texture(wall)
		var/ground = !opening && !isturf(wall) && !wall.loc // a stand-in for solid ground that no atom stands for: it hangs on the tile and hides nothing
		var/atom/hung = s || lintel || ground ? base : (opening || wall)
		var/buried_top = !stub && ((s < max_s && walls["[s + 1]"]) || (s == top && has_roof))
		if (lintel && buried_top)
			tall++ // it reaches under what is over it, or dots of what is behind show along the joint
		var/need_over = !s && !lintel && !ground
		// A door, window or built wall is hidden by a picture of its own: the game may hide it too, from a storey over it, and of the pictures that hide one thing a client draws only the newest.
		if (need_over && !isturf(hung))
			. += list(blank_piece(hung))
			need_over = FALSE
		var/emitted_over = FALSE
		// A door or a pane is seen on the two sides of the wall it goes through, not on an end of the wall that stands free beside an open door.
		var/on_front = opening && !stub && (door_way(opening) == SOUTH) == !(quarter % 180)
		for (var/side in next)
			var/atom/end = next_open[side]["[s]"]
			if ((next[side]["[s]"] || (end && (opening || stub))) && (stub || next_cut[side] > s) && (!end || !fv_is_door_atom(end) || door_in_wall(end)))
				continue
			var/turf/faced = next_turf[side] || T
			var/area/outer = free_view_atom_area(faced)
			var/inside = style && outer && fv_is_inside_area(outer)
			var/use_over = buried_top && need_over && !emitted_over
			if (use_over)
				emitted_over = TRUE
			. += list(raised_piece(hung, stub || (side == "front" || side == "back") != on_front ? null : opening, tilt_darken(inside ? style[4] : colour, side == "front" ? 0.1 : 0.3), side, up, tall, TILT_FACE, s, use_over, faced, inside ? style[3] : texture))
		if (!buried_top)
			var/list/lid = opening || lintel ? null : fv_wall_top(T, wall)
			. += list(raised_piece(hung, null, lid ? lid[2] : tilt_darken(colour, 0.4), "top", up + tall, 0, TILT_TOP, s, need_over, opening || lintel ? map_turn_atom_turf(wall) : null, lid ? lid[1] : null))
		else if (need_over && !emitted_over)
			. += list(blank_piece(hung))
	var/atom/car = T == centre ? fv_ride_floor() : null
	if (car)
		var/cs = fv_storey_of(car)
		if (cs > round(cut))
			. += fv_lift_pieces(car, NORTH | SOUTH | EAST | WEST, cs * TILT_STOREY, cs)
	if (has_roof)
		. += list(roof_top(T, roof, top))

/// Builds upper-storey raised pieces plus dark unseen ground block for an unseen building tile.
/datum/free_view/proc/unseen_pieces(turf/T, cut, seen_sides = 0)
	. = list()
	for (var/list/piece as anything in raised_pieces(T, cut, TRUE, seen_sides))
		if (piece[8] && (piece[6] || piece[5] == TILT_CREATURES))
			. += list(piece)
	var/tall = cut <= view_storey ? TILT_STUB : TILT_STOREY
	var/list/block_sides = list("top", "front")
	if (seen_sides)
		var/left_dir = quarter == 0 ? WEST : quarter == 90 ? NORTH : quarter == 180 ? EAST : SOUTH
		var/right_dir = quarter == 0 ? EAST : quarter == 90 ? SOUTH : quarter == 180 ? WEST : NORTH
		if (seen_sides & left_dir)
			block_sides += "left"
		if (seen_sides & right_dir)
			block_sides += "right"
	else
		block_sides += list("left", "right")
	var/tic = fv_tiles_ic
	for (var/side in block_sides)
		var/top = side == "top"
		var/list/piece = raised_piece(T, null, "#ffffff", side, top ? tall : 0, top ? 0 : tall, top ? TILT_TOP : TILT_FACE, 0)
		piece[7] = null
		var/image/I = piece[1]
		I.icon = tic
		I.icon_state = "white"
		I.color = top ? "#262626" : "#1b1b1b"
		. += list(piece)

/// Returns TRUE when a floor over the ground on T, whose parts are sp, ends beside open air.
/datum/free_view/proc/floor_ends(turf/T, list/sp)
	for (var/s in sp[3])
		var/storey = text2num(s)
		if (!storey)
			continue
		for (var/way in free_view_cardinals())
			var/turf/N = get_step(T, way)
			if (N && fv_open_air(N, storey))
				return TRUE
	return FALSE

/// Returns TRUE when there is neither floor nor wall on storey s of T: a hole in a floor, or the drop beside one.
/datum/free_view/proc/fv_open_air(turf/T, s)
	return FALSE

/// Builds the edges that the floor boards on storey s of T shows to the viewer where it ends beside open air.
/datum/free_view/proc/edge_pieces(turf/T, atom/boards, up, s, left, right)
	. = list()
	var/colour = null
	for (var/side in list("front", left ? "left" : null, right ? "right" : null))
		var/turf/N = side ? beside(T, side) : null
		if (!N || !fv_open_air(N, s))
			continue
		colour ||= free_view_avg_colour(fv_floor_look(boards))
		. += list(raised_piece(fv_carrier(T), null, tilt_darken(colour, side == "front" ? 0.3 : 0.5), side, up - floor_edge, floor_edge, TILT_FACE, s))

/// Builds a raised upper floor slab piece on storey s of T (collapsing to 1-pass when lighting is uniform).
/datum/free_view/proc/floor_piece(turf/T, obj/boards, up, s)
	var/obj/top = boards
	for (var/obj/C in T) // any storey
		if (floor_up(C) && fv_storey_of(C) == s)
			top = C
	var/atom/look = fv_floor_look(top)
	. = raised_piece(fv_carrier(T), null, "#ffffff", "laid", up, 0, TILT_TOP, s)
	var/image/free_view_picture/I = .[1]
	var/icon/fpic = tilt_floor_picture(look, fv_tiles_ic)
	if (fv_tile_has_lighting(T))
		I.floor_info = list(fpic, look.color)
		var/flat = tilt_uniform_rgb(I.color)
		if (flat)
			I.icon = fpic
			I.icon_state = ""
			I.color = tilt_lit(look.color, flat)
			return
		I.overlays = tilt_floor_layers(I.floor_info, I.color, fv_tiles_ic)
		I.faced = TRUE
		I.icon = null
		I.icon_state = ""
		I.color = null
		return
	var/mutable_appearance/M = new
	M.icon = fpic
	M.color = look.color
	M.appearance_flags = RESET_COLOR
	M.blend_mode = BLEND_MULTIPLY
	M.plane = FLOAT_PLANE
	M.layer = FLOAT_LAYER
	tilt_cover(I, M, fv_tiles_ic)

/// Sends the client the pictures of these floors, which it may see soon, such as those a stair leads up to.
/// Returns FALSE while there is nowhere to hide them on its screen.
/datum/free_view/proc/floors_ahead(list/floors)
	var/datum/map_turn/free_view/T = fv_get_turner()
	if (!istype(T) || !T.grown_view)
		return FALSE
	var/list/pictures = list()
	for (var/atom/A as anything in floors)
		var/atom/look = fv_floor_look(A)
		var/icon/fpic = tilt_floor_picture(look, fv_tiles_ic)
		if (floors_sent && floors_sent[fpic])
			continue
		LAZYSET(floors_sent, fpic, TRUE)
		pictures += image(fpic)
	T.send_ahead(pictures, TRUE)
	return TRUE

/// Cached per-look check for whether atom A is a floor cover laid on an upper storey.
/datum/free_view/proc/floor_up(atom/A)
	. = floors_up[A]
	if (isnull(.))
		. = fv_is_upper_floor_cover(A)
		floors_up[A] = .

/// Returns TRUE when A hangs on a cut wall or missing ceiling or under an opaque upper floor.
/datum/free_view/proc/left_out(atom/A, turf/T)
	return fv_tilt_car_covers(A) || (fv_has_reader() && (wall_gone(A, T) || ceiling_gone(A, T) || (fv_atom_hang(A) && floor_hides(A, T))))

/// Returns TRUE when A hangs on a wall that is cut away for the viewer.
/datum/free_view/proc/wall_gone(atom/A, turf/T)
	if (!isobj(A) || A.density || (!site_parts(T) && !fv_wall_light(A)))
		return FALSE
	var/s = max(0, fv_storey_of(A))
	if (!walled(T, s))
		if (!fv_wall_light(A))
			return FALSE
		T = get_step(T, A.dir)
		if (!T || !walled(T, s))
			return FALSE
	else if (fv_is_opening(A) || fv_is_upper_floor_cover(A))
		return FALSE
	return tilt_cut(T) <= s

/// Returns TRUE when A hangs from a ceiling that is cut away for the viewer.
/datum/free_view/proc/ceiling_gone(atom/A, turf/T)
	return fv_ceiling_atom(A) && !ceiled(T, max(0, fv_storey_of(A)) + 1)

/// Returns TRUE when tile T has a floor or roof drawn on storey k.
/datum/free_view/proc/ceiled(turf/T, k)
	var/list/parts = T ? site_parts(T) : null
	if (!parts)
		return FALSE
	var/cut = tilt_cut(T)
	if (parts[5] && k == parts[4] + 1)
		return cut > k
	return k <= cut && !!parts[3]["[k]"]

/// Returns how many tiles behind the player's own tile the screen center lies due to elevation.
/datum/free_view/proc/tilt_behind()
	return max(0, fv_storey_of(owner.mob) * TILT_STOREY + view_ground) / (world.icon_size * owner.view_squash)

/// Returns TRUE when an upper floor or roof drawn for the viewer occludes atom A on T.
/datum/free_view/proc/floor_hides(atom/A, turf/T)
	if (!T)
		return FALSE
	var/s = max(0, fv_storey_of(A))
	var/high = s * TILT_STOREY + fv_atom_hang(A) + 8
	for (var/k = s + 1 to view_storey + 1)
		var/rows = (k * TILT_STOREY - high) / (world.icon_size * owner.view_squash)
		if (ceiled(locate(round(T.x - sin(look_bearing) * rows, 1), round(T.y - cos(look_bearing) * rows, 1), T.z), k))
			return TRUE
	return FALSE

/// Creates an invisible override image hiding A's original sprite.
/datum/free_view/proc/blank_piece(atom/A)
	var/image/free_view_picture/I = new(null, A)
	I.override = TRUE
	return list(I, "top", 0, 0, TILT_FACE, 0, null, null, null)

/// Builds a raised wall/floor/roof piece, using 1-pass uniform shading whenever corner lighting is flat.
/datum/free_view/proc/raised_piece(atom/hung, atom/opening, colour, side, up, tall, part, storey, over = FALSE, turf/lit_by = null, texture = null)
	var/tic = fv_tiles_ic
	var/wic = texture ? fv_walls_ic : null
	if (texture && !wic)
		texture = null
	var/image/free_view_picture/I = texture ? new(null, hung) : new(tic, hung, "light")
	I.icon_dx = 0
	I.icon_dy = 0
	I.plain_pos = TRUE
	var/high = 0
	if (!isnull(ground_base))
		var/turf/ht = isturf(hung) ? hung : map_turn_atom_turf(hung)
		high = fv_ground_of(ht)
		if (side != "top" && !storey && ground_corners && ground_corners[ht])
			var/list/C = ground_corners[ht]
			var/low = min(C[1], C[2], C[3], C[4])
			tall += high - low
			high = low
		up += high
	if (!lit_by)
		lit_by = isturf(hung) ? hung : map_turn_atom_turf(hung)
	var/light = tile_light(lit_by)
	I.tilt_key = "[side],[up],[tall]"
	. = list(I, side, up, tall, part, storey, colour, lit_by, light)
	var/shade = piece_shade(.)
	I.appearance_flags = RESET_TRANSFORM | RESET_COLOR | RESET_ALPHA
	I.plane = tilt_plane
	I.layer = tilt_layer(hung, storey, part)
	I.override = over
	if (texture)
		var/w_up = side == "top" ? 0 : max(0, up - high - storey * TILT_STOREY) // from the foot of its storey, however high the ground is
		var/w_tall = side == "top" ? 0 : tall
		I.tex_info = list(texture, w_up, w_tall)
		var/flat_t = tilt_uniform_rgb(shade)
		if (flat_t)
			if (side == "top")
				I.icon = tilt_wall_cut(texture, 1, 32, wic)
				I.icon_state = ""
				I.color = flat_t
				return
			I.color = flat_t
			var/mutable_appearance/direct_ov = tilt_wall_direct_overlay(texture, w_up, tall, wic)
			if (opening)
				I.overlays = list(direct_ov, tilt_opening_overlay(opening, tall, light, wic))
			else
				I.overlays = list(direct_ov)
			return
		I.faced = TRUE
		var/mutable_appearance/wall_ov = tilt_wall_overlay(texture, w_up, tall, wic)
		if (opening && side != "top")
			I.overlays = list(tilt_face(shade, tic), wall_ov, tilt_opening_overlay(opening, tall, light, wic))
		else
			I.overlays = list(tilt_face(shade, tic), wall_ov)
		return
	var/flat = side != "laid" ? tilt_uniform_rgb(shade) : null
	if (flat)
		I.icon = tic
		I.icon_state = "white"
		I.color = flat
	else
		I.color = shade
	if (opening && side != "top")
		I.overlays += tilt_opening_overlay(opening, tall, light, wic)

/// Builds the door or window opening overlay placed on a raised wall face.
/datum/free_view/proc/tilt_opening_overlay(atom/opening, tall, light, walls_ic = null)
	var/mutable_appearance/M = new
	var/mutable_appearance/shows = new
	var/is_door = fv_is_door_atom(opening)
	var/pane = !is_door
	if (pane)
		var/icon/win_ic = tilt_wall_cut(fv_is_window_frame(opening) ? "broken" : "window", 1, TILT_PANE, walls_ic)
		if (win_ic)
			shows.icon = win_ic
			shows.icon_state = ""
			shows.color = null
		else
			shows.icon = opening.icon
			shows.icon_state = opening.icon_state
			shows.color = opening.color
	else
		shows.icon = opening.icon
		shows.icon_state = fv_door_looks_shut(opening) ? fv_door_closed_state(opening) : opening.icon_state
		shows.color = opening.color
	shows.plane = FLOAT_PLANE
	shows.layer = FLOAT_LAYER
	if (shows.icon)
		var/list/size = free_view_icon_size(shows.icon)
		var/part_of = (pane ? TILT_PANE : TILT_DOOR) * 32 / (tall * size[2])
		var/matrix/fit = matrix()
		fit.Scale(1, part_of)
		fit.Translate(0, (pane ? TILT_SILL * 32 / tall : 0) - size[2] / 2 * (1 - part_of))
		shows.transform = fit
	M.overlays += shows
	M.appearance_flags = RESET_COLOR
	M.color = light
	M.plane = FLOAT_PLANE
	M.layer = FLOAT_LAYER
	return M

/// Enables or disables 2.5D tilted projection on this client.
/client/proc/free_view_tilt(on)
	var/want = on ? TILT_SQUASH : 1
	if (want == view_squash)
		return
	var/datum/free_view/V = free_view
	if (V)
		V.clear_pictures()
		V.tip_end()
	view_squash = want
	V = free_view_get()
	if (!V)
		view_squash = 1
		return
	V.creatures = list()
	V.turn_by(0)
	creature_depth_update()
	if (!QDELETED(V))
		V.look_over(TRUE)
	core_hooks().free_view_on_tilt_changed(src, on)

#undef TILT_ROWS
#undef TILT_STUB
#undef TILT_DARK
#undef TILT_RESCAN
#undef TILT_CUT
#undef TILT_CUT_STOREYS
#undef TILT_CUT_MORE
#undef TILT_PANE
#undef TILT_AJAR
#undef TILT_SILL
#undef TILT_RUN
#undef TILT_SIDE
#undef TILT_HALL
#undef TILT_HALL_STOREYS
#undef TILT_GALLERY
#undef TILT_HALL_KEPT
#undef TILT_BRIDGE
#undef TILT_UNSEEN
#undef TILT_SEEN
#undef TILT_REC_KEY
#undef TILT_REC_PIECES
#undef TILT_REC_MARKS
#undef TILT_REC_AGE
#undef TILT_REC_CUT
#undef TILT_REMAKE
#undef TILT_WALL_PICTURE
