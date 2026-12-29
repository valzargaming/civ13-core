// Terrain elevation displacement hills and hill-pointer raycasting for 2.5D tilted views.
//
// Renders a heightmap ramp per turf onto an offscreen hill plane (core_hooks().free_view_hill_plane())
// and applies a displacement filter to ground planes so terrain, decals, and shadows bend
// seamlessly across hills while standing atoms lift via fv_hill_lift().
//
// Opt-in Track A PR 3 sub-module extracted from Civ13's code/modules/free_view/hills.dm.
// Selective-include safe: relies only on map_turn.dm, free_view.dm, tilt.dm, straight.dm,
// core_hooks(), and BYOND built-ins (zero /obj/screen, zero hardcoded .dmi or plane macros).

#define CORE_HAS_FREE_VIEW_HILLS 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _FV_HILLS_UNDEF_PROC_REF 1
#endif

#define HILL_RESCAN 60 // deciseconds between height rescans per turf
#define HILL_REBASE 4 // terrain levels climbed before rebasing ground_base
#define HILL_WALK 1 // deciseconds between walking elevation checks
#define HILL_OVERLAP 2.5 // overlap pixels per ramp to prevent sub-pixel seams
#define HILL_TWIST 4 // max pixel twist before subdividing a tile ramp
#define HILL_STEEP 20 // drop pixels over a tile considered steep enough for foreground ledges
#define HILL_ROWS 4 // max rows ahead of a steep drop checked for foreground ledges
#define HILL_FILTER "tilt_hills"
#define HILL_STRIDE 8 // raymarch pixel stride for hill pointer hits
#define HILL_NEAR 11 // hit radius around small ground items
#define HILL_KEY 1
#define HILL_PIECES 2
#define HILL_AGAIN 3

/// Offscreen plane master carrying terrain height ramps for displacement filters (never /obj/screen).
/atom/movable/free_view_hills
	name = ""
	icon = null
	appearance_flags = PLANE_MASTER | NO_CLIENT_COLOR
	render_target = "*tilt_hills"
	mouse_opacity = 0
	screen_loc = "CENTER"

/atom/movable/free_view_hills/New()
	..()
	plane = core_hooks().free_view_hill_plane()

/datum/free_view
	var/hill_plane_num = null // cached core_hooks().free_view_hill_plane()
	var/list/hills = null // turf = list(HILL_...)
	var/list/steeps = null // turf = TRUE where slope exceeds HILL_STEEP
	var/list/ledges = null // turf = list(appearance, piece, key)
	var/list/walked = null // mob = last drawn hill_lift
	var/hill_order = null // depth_bearing hills were last ordered for
	var/turf/hill_from = null // centre when hills were last scanned
	var/walk_timer = null
	var/atom/movable/free_view_hills/hill_plane = null // owned

// ---------------------------------------------------------------------------
// Virtual terrain-height adapter hooks (games override to supply a heightmap)

/// Returns TRUE when terrain height displacement is active for owner on centre.z.
/datum/free_view/proc/fv_hills_enabled()
	return FALSE

/// Returns the terrain height level at tile (x, y, z).
/datum/free_view/proc/fv_terrain_height_at(x, y, z)
	return 0

/// Returns the flat building floor height level for turf T, or null when T is open terrain.
/datum/free_view/proc/fv_building_level(turf/T)
	return null

/// Returns TRUE when plane_num should receive the hill displacement filter.
/datum/free_view/proc/fv_hill_displace_plane(plane_num)
	return plane_num != tilt_plane && plane_num != chat_plane && plane_num != hill_plane_num

/// Returns the floor plane whose overlays remain valid on raised cliff ledges.
/datum/free_view/proc/fv_ledge_floor_plane()
	return core_hooks().free_view_game_plane()

// ---------------------------------------------------------------------------
// Pure hill matrix & displacement color math

/// Returns the matrix raising a ground ramp piece on a turned, squashed, tipped map.
/proc/tilt_hill_matrix(high, east, north, x, y, share, off, squash, tip = 1)
	var/qx = sin(off) / squash * tip
	var/qy = cos(off) / squash * tip
	var/size = share + HILL_OVERLAP / 32
	return matrix((1 + east * qx / 32) * size, north * qx / 32 * size, x + high * qx, east * qy / 32 * size, (1 + north * qy / 32) * size, y + high * qy)

/// Returns the 20-float color matrix mapping height (red) into screen-space displacement (red/green).
/proc/tilt_hill_colour(off, squash, tip = 1)
	var/share = TILT_SQUASH / squash * tip
	var/across = -sin(off) * share
	var/up = cos(off) * share
	var/half = (TILT_HILL_MOST + 1) / 255
	return list(across, up, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, half * (1 - across), half * (1 - up), 0, 0)

/// Filters floor overlays suitable for drawing on a raised steep ledge.
/proc/free_view_ledge_overlays(list/pieces, floor_plane)
	. = list()
	for (var/piece in pieces)
		var/mutable_appearance/P = free_view_piece_copy(piece)
		if (P.plane != FLOAT_PLANE && P.plane != floor_plane)
			continue
		P.plane = FLOAT_PLANE
		if (P.layer > 0)
			P.layer = FLOAT_LAYER - 1 + P.layer / 100
		. += P

// ---------------------------------------------------------------------------
// Core /datum/free_view hill hook overrides

/datum/free_view/fv_hill_rebase()
	if (!owner || owner.view_squash == 1 || !centre || !fv_hills_enabled())
		if (isnull(ground_base))
			return FALSE
		fv_clear_hills()
		ground_base = null
		view_ground = 0
		return TRUE
	var/level = fv_terrain_height_at(centre.x, centre.y, centre.z)
	if (!isnull(ground_base) && abs(level - ground_base) < HILL_REBASE)
		return FALSE
	fv_clear_hills()
	if (isnull(hill_plane_num))
		hill_plane_num = core_hooks().free_view_hill_plane()
	ground_base = round(level, 1)
	view_ground = fv_ground_of(owner.eye)
	return TRUE

/datum/free_view/fv_clear_ground()
	hill_order = null
	hill_from = null
	if (owner && ((hills && hills.len) || (ledges && ledges.len)))
		var/list/gone = list()
		if (hills)
			for (var/turf/T as anything in hills)
				for (var/list/piece as anything in hills[T][HILL_PIECES])
					gone += piece[1]
		if (ledges)
			for (var/turf/T as anything in ledges)
				gone += ledges[T][2][1]
		if (gone.len)
			owner.images -= gone
	hills = list()
	ledges = list()

/datum/free_view/fv_clear_hills()
	if (walk_timer)
		deltimer(walk_timer)
		walk_timer = null
	ground_corners = list()
	steeps = list()
	walked = list()
	fv_clear_ground()
	if (hill_plane)
		if (planes)
			for (var/atom/movable/P in planes)
				var/existing = P.filters ? P.filters[HILL_FILTER] : null
				if (existing)
					P.filters -= existing
		if (owner)
			owner.screen -= hill_plane
		qdel(hill_plane)
		hill_plane = null

/// Computes the averaged height in pixels at the corner shared with (dx, dy).
/datum/free_view/proc/hill_corner(turf/T, dx, dy)
	var/total = 0
	var/count = 0
	var/built = null
	for (var/turf/N in list(T, locate(T.x + dx, T.y, T.z), locate(T.x, T.y + dy, T.z), locate(T.x + dx, T.y + dy, T.z)))
		var/level = fv_building_level(N)
		if (!isnull(level))
			built = isnull(built) ? level : max(built, level)
		else
			total += fv_terrain_height_at(N.x, N.y, N.z)
			count++
	var/base_lvl = !isnull(built) ? built : (count ? total / count : ground_base)
	return clamp(round((base_lvl - ground_base) * TILT_HILL, 1), -TILT_HILL_MOST, TILT_HILL_MOST)

/// Returns the cached SW, SE, NW, NE pixel heights of turf T.
/datum/free_view/proc/hill_corners(turf/T)
	if (!ground_corners)
		ground_corners = list()
	. = ground_corners[T]
	if (.)
		return
	var/built = fv_building_level(T)
	if (isnull(built))
		. = list(hill_corner(T, -1, -1), hill_corner(T, 1, -1), hill_corner(T, -1, 1), hill_corner(T, 1, 1))
	else
		built = clamp(round((built - ground_base) * TILT_HILL, 1), -TILT_HILL_MOST, TILT_HILL_MOST)
		. = list(built, built, built, built)
	ground_corners[T] = .
	if (!steeps)
		steeps = list()
	if (max(.[1], .[2], .[3], .[4]) - min(.[1], .[2], .[3], .[4]) >= HILL_STEEP)
		steeps[T] = TRUE
	else
		steeps -= T

/datum/free_view/fv_ground_of(atom/A)
	if (isnull(ground_base) || !A)
		return 0
	var/turf/T = map_turn_atom_turf(A)
	if (!T || !centre || T.z != centre.z)
		return 0
	var/list/C = hill_corners(T)
	var/fx = 0.5
	var/fy = 0.5
	if (istype(A, /atom/movable) && A.loc == T)
		var/atom/movable/M = A
		fx = clamp(0.5 + M.step_x / 32, 0, 1)
		fy = clamp(0.5 + M.step_y / 32, 0, 1)
	return round((C[1] * (1 - fx) + C[2] * fx) * (1 - fy) + (C[3] * (1 - fx) + C[4] * fx) * fy, 1)

/datum/free_view/fv_hill_lift(atom/A)
	return fv_under_vehicle_roof(A) ? 0 : fv_ground_of(A)

/datum/free_view/fv_look_hills(list/tiles, list/angles, each)
	if (isnull(ground_base) || (centre == hill_from && hill_order == depth_bearing && looks % 3))
		return
	if (!hills)
		hills = list()
	if (!ledges)
		ledges = list()
	if (!steeps)
		steeps = list()
	if (!ground_corners)
		ground_corners = list()
	if (isnull(hill_plane_num))
		hill_plane_num = core_hooks().free_view_hill_plane()
	hill_from = centre
	var/list/fresh = list()
	var/list/gone = list()
	var/list/sets = list()
	var/reorder = hill_order != depth_bearing
	hill_order = depth_bearing
	var/list/kept = list()
	var/flat = TRUE
	for (var/turf/T as anything in tiles)
		var/list/had = hills[T]
		if (had && world.time < had[HILL_AGAIN])
			if (reorder)
				for (var/list/piece as anything in had[HILL_PIECES])
					var/image/I = piece[1]
					I.layer = tilt_layer(T, 0, 0)
			kept[T] = had
			flat = FALSE
			continue
		ground_corners -= T
		var/list/C = hill_corners(T)
		if (C[1] || C[2] || C[3] || C[4])
			flat = FALSE
		var/key = "[C[1]],[C[2]],[C[3]],[C[4]]"
		var/again = world.time + HILL_RESCAN + (T.x * 3 + T.y * 7) % 20
		if (had && had[HILL_KEY] == key)
			had[HILL_AGAIN] = again
			kept[T] = had
			continue
		if (had)
			for (var/list/piece as anything in had[HILL_PIECES])
				gone += piece[1]
		var/list/pieces = hill_pieces(T, C)
		kept[T] = list(key, pieces, again)
		for (var/list/piece as anything in pieces)
			fresh += piece[1]
			run_hill(piece, angles, each, sets)
	if (flat)
		for (var/turf/T as anything in hills)
			for (var/list/piece as anything in hills[T][HILL_PIECES])
				gone += piece[1]
		for (var/turf/T as anything in ledges)
			gone += ledges[T][2][1]
		kept = list()
		ledges = list()
		fresh = list()
	else
		for (var/turf/T as anything in hills)
			if (!kept[T])
				ground_corners -= T
				steeps -= T
				for (var/list/piece as anything in hills[T][HILL_PIECES])
					gone += piece[1]
	hills = kept
	look_ledges(angles, each, fresh, gone)
	if (gone.len && owner)
		owner.images -= gone
	if (fresh.len && owner)
		owner.images += fresh
	if (flat || !owner)
		if (walk_timer)
			deltimer(walk_timer)
			walk_timer = null
		if (flat && planes)
			for (var/atom/movable/P in planes)
				var/existing = P.filters ? P.filters[HILL_FILTER] : null
				if (existing)
					P.filters -= existing
		return
	if (!walk_timer)
		walk_timer = addtimer(CALLBACK(src, PROC_REF(hill_walk)), HILL_WALK, TIMER_LOOP | TIMER_STOPPABLE)
	if (!hill_plane)
		hill_plane = new
		owner.screen += hill_plane
		run_hill_plane(angles, each)
	for (var/atom/movable/P in planes)
		if (fv_hill_displace_plane(P.plane) && !(P.filters && P.filters[HILL_FILTER]))
			P.filters += filter(type = "displace", name = HILL_FILTER, size = (TILT_HILL_MOST + 1) / TILT_SQUASH, render_source = "*tilt_hills")

/// Updates foreground ground ledges ahead of steep drops so cliffs occlude lower actors behind them.
/datum/free_view/proc/look_ledges(list/angles, each, list/fresh, list/gone)
	var/list/kept = list()
	var/list/hidden = fv_los_hidden()
	var/toward = turn(map_turn_angle2dir(look_bearing), 180)
	var/floor_pl = fv_ledge_floor_plane()
	for (var/turf/S as anything in steeps)
		var/list/low = hill_corners(S)
		var/foot = (low[1] + low[2] + low[3] + low[4]) / 4
		var/turf/T = S
		for (var/i = 1 to HILL_ROWS)
			T = get_step(T, toward)
			if (!T || !hills[T] || (hidden && hidden[T]))
				break
			if (kept[T])
				continue
			var/list/C = hill_corners(T)
			var/drop = (C[1] + C[2] + C[3] + C[4]) / 4 - foot
			if (drop < HILL_STEEP * (i - 0.5))
				continue
			var/key = "[quarter],[C[1]],[C[2]],[C[3]],[C[4]]"
			var/list/had = ledges[T]
			if (!hill_bare(T))
				continue
			var/image/I = had ? had[2][1] : null
			if (!had || had[1] != T.appearance || had[3] != key)
				var/list/piece = hill_pieces(T, C, TRUE)[1]
				I = lying_picture(T)[1]
				I.override = FALSE
				I.overlays = free_view_ledge_overlays(I.overlays, floor_pl)
				I.plane = tilt_plane
				I.appearance_flags |= KEEP_TOGETHER
				I.mouse_opacity = 0
				piece[1] = I
				had = list(T.appearance, piece, key)
				run_ledge(piece, angles, each)
				fresh += I
			else
				ledges -= T
			I.color = tilt_lit(T.color, tile_light(T))
			I.layer = tilt_layer(T, 0, TILT_FACE) - TILT_PART / 2
			kept[T] = had
	for (var/turf/T as anything in ledges)
		gone += ledges[T][2][1]
	ledges = kept

/// Returns TRUE when nothing flat lies on T that a foreground cliff ledge would obscure.
/datum/free_view/proc/hill_bare(turf/T)
	var/list/rec = raised[T]
	if (rec && length(rec[2]))
		return FALSE
	var/see_inv = owner && owner.mob ? owner.mob.see_invisible : 0
	for (var/atom/movable/A as anything in T) // any storey
		if (A.icon && A.alpha && A.mouse_opacity && A.invisibility <= see_inv && !hill_stands(A))
			return FALSE
	return TRUE

/datum/free_view/proc/run_ledge(list/piece, list/angles, each)
	var/list/M = list()
	for (var/k = 1 to angles.len)
		var/matrix/laid = matrix()
		laid.Turn(-quarter)
		M += laid * tilt_hill_matrix(piece[2], piece[3], piece[4], piece[5], piece[6], piece[7], angles[k], squash_at(k), tip_of(k))
	run_shown(piece[1], M, angles, each)

/// Builds subdivided ramp pieces for turf T with corner heights C.
/datum/free_view/proc/hill_pieces(turf/T, list/C, whole = FALSE)
	var/sw = C[1]
	var/se = C[2]
	var/nw = C[3]
	var/ne = C[4]
	switch (quarter)
		if (90)
			sw = C[3]
			se = C[1]
			nw = C[4]
			ne = C[2]
		if (180)
			sw = C[4]
			se = C[3]
			nw = C[2]
			ne = C[1]
		if (270)
			sw = C[2]
			se = C[4]
			nw = C[1]
			ne = C[3]
	var/twist = ne - nw - se + sw
	var/cells = whole ? 1 : max(1, -round(-sqrt(abs(twist) / HILL_TWIST)))
	. = list()
	for (var/i = 1 to cells)
		for (var/j = 1 to cells)
			var/u = (i - 0.5) / cells
			var/v = (j - 0.5) / cells
			. += list(hill_piece(T, sw + (se - sw) * u + (nw - sw) * v + twist * u * v, se - sw + twist * v, nw - sw + twist * u, u * 32 - 16, v * 32 - 16, 1 / cells))

/// Builds one heightmap ramp image on hill_plane_num using fv_tiles_ic "ramp" state.
/datum/free_view/proc/hill_piece(turf/T, high, east, north, x, y, share)
	var/image/free_view_picture/I = new(fv_tiles_ic, T, "ramp")
	I.plane = isnull(hill_plane_num) ? core_hooks().free_view_hill_plane() : hill_plane_num
	I.layer = tilt_layer(T, 0, 0)
	// Its colour is a height. The hill plane's own NO_CLIENT_COLOR does not reach what is on it: tinted, the ground would sink away from what stands on it.
	I.appearance_flags = RESET_TRANSFORM | RESET_COLOR | RESET_ALPHA | NO_CLIENT_COLOR
	I.mouse_opacity = 0
	var/size = share + HILL_OVERLAP / 32
	var/low = high - (east + north) * size / 2 + TILT_HILL_MOST + 1
	I.color = list(east * size / 255, 0, 0, 0, north * size / 255, 0, 0, 0, low / 255, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0)
	return list(I, high, east, north, x, y, share)

/datum/free_view/proc/run_hill(list/piece, list/angles, each, list/sets)
	var/key = "[piece[2]],[piece[3]],[piece[4]],[piece[5]],[piece[6]],[piece[7]]"
	var/list/M = sets[key]
	if (!M)
		M = list()
		for (var/k = 1 to angles.len)
			M += tilt_hill_matrix(piece[2], piece[3], piece[4], piece[5], piece[6], piece[7], angles[k], squash_at(k), tip_of(k))
		sets[key] = M
	free_view_run(piece[1], M, each)

/datum/free_view/proc/run_hill_plane(list/angles, each)
	if (!hill_plane)
		return
	hill_plane.color = tilt_hill_colour(angles[1], squash_at(1), tip_of(1))
	for (var/k = 2 to angles.len)
		if (k == 2)
			animate(hill_plane, color = tilt_hill_colour(angles[k], squash_at(k), tip_of(k)), time = free_view_step_at(each, 1))
		else
			animate(color = tilt_hill_colour(angles[k], squash_at(k), tip_of(k)), time = free_view_step_at(each, k - 1) - free_view_step_at(each, k - 2))

/datum/free_view/fv_draw_hills(list/angles, each)
	if (!hills || !hills.len)
		return
	var/list/sets = list()
	for (var/turf/T as anything in hills)
		for (var/list/piece as anything in hills[T][HILL_PIECES])
			run_hill(piece, angles, each, sets)
	if (ledges)
		for (var/turf/T as anything in ledges)
			run_ledge(ledges[T][2], angles, each)
	run_hill_plane(angles, each)

/// Per-tick timer updating viewer elevation and walking mobs climbing hills.
/datum/free_view/proc/hill_walk()
	if (!owner || isnull(ground_base) || !hills || !hills.len)
		return
	var/turf/at = map_turn_atom_turf(owner.eye)
	if (!at || !centre || at.z != centre.z)
		return
	var/turning = turn_time > 0 && world.time < turn_start + turn_time
	var/list/angles = leg_angles(TRUE)
	var/each = leg_each(angles)
	var/mine = fv_ground_of(owner.eye)
	var/tp = tilt_plane
	if (mine != view_ground && !fv_view_climb())
		view_ground = mine
		straight_angles = null
		if (turning)
			run_planes(angles, each)
		else
			var/matrix/ground = fv_ground_matrix(angles[1], 1)
			for (var/atom/movable/P in planes)
				animate(P, transform = straight && P.plane == tp ? straight_plane(list(ground))[1] : ground, time = hill_pace(owner.eye))
	if (!walked)
		walked = list()
	var/list/moved = list()
	for (var/mob/M as anything in creatures)
		if (QDELETED(M))
			continue
		var/high = fv_hill_lift(M)
		if (walked[M] == high || fv_atom_climbing(M))
			continue
		var/first = isnull(walked[M])
		walked[M] = high
		if (first)
			continue
		moved[M] = TRUE
		lifts[M] = lift_of(M)
		if (turning)
			run_creature(M, creatures[M], angles, each, list())
		else
			var/image/I = creatures[M]
			var/list/stands = list(free_view_upright(angles[1], 0, fv_stood_person(M), squash_at(1), lifts[M] * tip_of(1)))
			if (straight && I.plane == tp)
				stands = straight_matrices(I, stands, straight_grounds(angles))
			animate(I, transform = stands[1], time = hill_pace(M))
			if (fades[I])
				fade_run(I)
	if (moved.len && texts)
		for (var/image/I as anything in texts)
			if (moved[I.loc])
				run_text(I, angles, each)
	for (var/mob/M as anything in walked)
		if (!creatures[M])
			walked -= M

/datum/free_view/proc/hill_pace(atom/A)
	if (!istype(A, /atom/movable))
		return HILL_WALK
	var/atom/movable/M = A
	return M.step_x || M.step_y || M.glide_size <= 0 ? HILL_WALK : clamp(32 / M.glide_size * world.tick_lag, HILL_WALK, 10)

// ---------------------------------------------------------------------------
// Displaced hill pointer raycasting

/// Returns TRUE when A is drawn upright or raised (so client click targets are already exact).
/datum/free_view/proc/hill_stands(atom/A)
	if (ismob(A) || solids[A])
		return TRUE
	var/list/pic = shown[A]
	if (pic && pic[FREE_PIC_STANDS])
		return TRUE
	var/turf/T = map_turn_atom_turf(A)
	var/list/rec = T ? raised[T] : null
	return !!(rec && length(rec[2]))

/// Raycasts displaced ground under screen pixel (sx, sy).
/datum/free_view/proc/hill_under(sx, sy)
	var/datum/map_turn/T = fv_get_turner()
	if (!T || !centre || !owner)
		return null
	var/list/V = map_turn_view_size(fv_raw_view())
	var/off = off_quarter(bearing_now())
	var/list/cam = T.camera()
	var/list/shift = free_view_screen_offset(cam[1], cam[2], quarter)
	var/mid_x = shift[1] + (V[1] % 2 ? 0 : -16)
	var/mid_y = shift[2] + (V[2] % 2 ? 0 : -16)
	return hill_hit(sx - 0.5 - V[1] * 16, sy - 0.5 - V[2] * 16 + view_storey * TILT_STOREY + view_ground, off, owner.view_squash, mid_x, mid_y)

/// Marches along the camera ray to find the first displaced hill surface hit.
/datum/free_view/proc/hill_hit(across, up, off, squash, mid_x = 0, mid_y = 0)
	var/c = cos(off)
	var/s = sin(off)
	var/was = null
	var/list/before = null
	for (var/row = (up - TILT_HILL_MOST) / squash to (up + TILT_HILL_MOST) / squash + HILL_STRIDE step HILL_STRIDE)
		var/gx = across * c + row * s + mid_x
		var/gy = row * c - across * s + mid_y
		var/list/world_at = free_view_screen_offset(gx, gy, (360 - quarter) % 360)
		var/list/at = hill_spot(world_at[1], world_at[2])
		var/now = at ? row * squash + at[4] - up : null
		if (at && now >= 0)
			if (isnull(was) || now - was <= 0)
				return at
			var/share = -was / (now - was)
			var/list/found = hill_spot(before[1] + (world_at[1] - before[1]) * share, before[2] + (world_at[2] - before[2]) * share)
			return found || at
		was = now
		before = world_at
	return null

/// Samples the hill height at pixel offset (x, y) from centre's middle.
/datum/free_view/proc/hill_spot(x, y)
	var/dx = round((x + 16) / 32)
	var/dy = round((y + 16) / 32)
	var/turf/T = locate(centre.x + dx, centre.y + dy, centre.z)
	if (!T)
		return null
	var/in_x = x + 16 - dx * 32
	var/in_y = y + 16 - dy * 32
	var/list/C = hill_corners(T)
	var/fx = in_x / 32
	var/fy = in_y / 32
	return list(T, in_x, in_y, (C[1] * (1 - fx) + C[2] * fx) * (1 - fy) + (C[3] * (1 - fx) + C[4] * fx) * fy)

/// Remaps a click reported on flat object at screen pixel (sx, sy) onto the displaced hill target.
/datum/free_view/proc/hill_pointed(atom/object, sx, sy)
	if (!hills || !hills.len || !istype(object, /atom) || (!isturf(object) && !isturf(object.loc)) || hill_stands(object))
		return null
	var/list/at = hill_under(sx, sy)
	if (!at)
		return null
	var/turf/T = at[1]
	var/turf/reported = map_turn_atom_turf(object)
	if (T == reported && abs(at[4]) < HILL_NEAR / 3)
		return null
	var/atom/target = T
	var/list/hidden = fv_los_hidden()
	var/see_inv = owner && owner.mob ? owner.mob.see_invisible : 0
	var/has_chat = !isnull(chat_plane)
	for (var/atom/movable/A in T) // any storey
		if (!A.mouse_opacity || !A.alpha || A.invisibility > see_inv || (has_chat && A.plane >= chat_plane) || (hidden && hidden[A]) || hill_stands(A))
			continue
		if (abs(at[2] - 16 - A.pixel_x) > HILL_NEAR || abs(at[3] - 16 - A.pixel_y) > HILL_NEAR)
			continue
		if (target == T || A.plane > target.plane || (A.plane == target.plane && A.layer >= target.layer))
			target = A
	return list("verdict" = "neither", "seen" = T, "flat" = reported, "target" = target, "moved" = TRUE, "icon_x" = clamp(round(at[2]) + 1, 1, 32), "icon_y" = clamp(round(at[3]) + 1, 1, 32))

/datum/map_turn/free_view/pointer(atom/object, sx, sy)
	var/datum/free_view/V = owner ? owner.free_view : null
	return (V && V.hills && V.hills.len && isnum(sx) && isnum(sy)) ? V.hill_pointed(object, sx, sy) : ..()

/// Returns the true atom under the pointer on a displaced hill, or object when not on a hill.
/client/proc/free_view_pointed_on_hill(atom/object, params)
	if (!free_view || !free_view.hills || !free_view.hills.len || !params)
		return object
	var/list/point = map_turn_parse_mouse_pixels(params)
	var/list/found = point ? free_view.hill_pointed(object, point[1], point[2]) : null
	return found ? found["target"] : object

#undef HILL_RESCAN
#undef HILL_REBASE
#undef HILL_WALK
#undef HILL_OVERLAP
#undef HILL_TWIST
#undef HILL_STEEP
#undef HILL_ROWS
#undef HILL_FILTER
#undef HILL_STRIDE
#undef HILL_NEAR
#undef HILL_KEY
#undef HILL_PIECES
#undef HILL_AGAIN
#ifdef _FV_HILLS_UNDEF_PROC_REF
#undef PROC_REF
#undef _FV_HILLS_UNDEF_PROC_REF
#endif
