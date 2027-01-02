// Core 2.5D / arbitrary-angle view renderer.
//
// How it draws: BYOND's own map rotation (client.dir) takes the nearest quarter, and
// the world's planes turn by the 45 degrees or less left over via /datum/map_turn.
// Because client.dir rotates tile positions without turning sprites, each viewer receives
// per-client override images: flat things turned back with the ground, upright things
// rotated back upright, and live mobs routed through creature_depth.dm (and direct_vis
// limb rigs when CORE_HAS_LIMBS is enabled).
//
// Game-neutral foundation extracted from Civ13's code/modules/free_view/free_view.dm.
// All game-specific policies (planes, LOS, storeys, lighting, atom classification,
// vehicles, models, hills, stairs) live behind virtual hooks on /datum/free_view and
// /datum/core_hooks so Civ13, PS13, and Kepler share one engine at zero hot-path overhead.
//
// Selective-include safe: relies only on BYOND built-ins, addtimer/deltimer/CALLBACK,
// QDELETED/qdel, /datum/core_hooks, map_turn.dm, and creature_depth.dm.

#define CORE_HAS_FREE_VIEW 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _FV_UNDEF_PROC_REF 1
#endif

#define FREE_VIEW_RATE 6 // degrees a decisecond while a turn key is held
#define FREE_VIEW_PIECE 22.5 // most degrees in one straight tween: corners cut inside its arc
#define FREE_VIEW_STRAIGHT_PIECE 22.5 // the same while standing pictures draw straight on the screen (straight.dm)
#define FREE_VIEW_FILM_PIECE 5 // the same for a film camera, whose server may take its time
#define FREE_VIEW_LOOK 3 // deciseconds between looks over the things around a turned view
#define FREE_VIEW_JUMP 3 // tiles a player moves between two looks that bring things into sight the client has not been sent
#define FREE_VIEW_LATE 2 // deciseconds after a jump until pictures are sent once more
#define FREE_VIEW_LATE_BUSY 20 // the same for a busy server, which sends a new place in pieces
#define FREE_VIEW_LATE_WAIT 10 // deciseconds left of a turn that sending them once more waits for
#define FREE_VIEW_COAST 4 // degrees a turn runs on once its key is let go
#define FREE_VIEW_HOLD_MAX 300 // deciseconds a turn key can be held for, should its release never arrive
#define FREE_VIEW_LYING_MAX 4000 // finished looks of lying pictures kept before starting afresh
#define FREE_VIEW_REORDER 5 // degrees a view turns before the order of standing things is worked out again
#define FREE_VIEW_DRIFT 6 // tiles its middle moves before reordering when flat
#define FREE_VIEW_DEPTH_TILES 64 // rows of tiles that flat order covers: more than a screen
#define FREE_VIEW_AHEAD 200 // most different things whose turned pictures are sent before a turn
#define FREE_VIEW_DEPTH 0.0005 // layers from back to front of a flat turned screen, between same-layer things

// ---------------------------------------------------------------------------
// Core hooks for the shared 2.5D renderer

/// Returns the wall-material texture icon (64px tall states), or null for plain colored walls.
/datum/core_hooks/proc/free_view_walls_icon()
#ifdef CORE_FREE_VIEW_WALLS_ICON
	return CORE_FREE_VIEW_WALLS_ICON
#else
	return null
#endif

/// Returns TRUE for an overlay that nobody sees by itself, such as the mask of a glow or the shape that blocks one.
/// A box, table or seat is drawn from its flattened picture, which leaves these out.
/datum/core_hooks/proc/free_view_piece_unseen(mutable_appearance/P)
	return FALSE

/// Returns the plane used for floating chat/overhead text images that should stay upright, or null.
/datum/core_hooks/proc/free_view_chat_plane()
	return null

/// Returns the plane number of the black covers round the player's own view. A plane above the HUD that has no plane
/// master is much cheaper: the covers then cost only what shows of them in the window, not the whole wider view.
/datum/core_hooks/proc/free_view_edge_plane()
	return free_view_hud_plane()

/// Returns sofa icon_state -> layout list for sofas.dm (empty by default; games override for custom sofa sprites).
/datum/core_hooks/proc/free_view_sofa_kinds()
	return list()

/// Returns the base icon_state key used to look up sofa layout for atom A.
/datum/core_hooks/proc/free_view_sofa_state(atom/A)
	return A.icon_state

/// Creates the /datum/free_view instance for client C. Games override to instantiate their adapter subtype.
/datum/core_hooks/proc/free_view_new_view(client/C)
	return new /datum/free_view(C)

/// Called whenever client C's 2.5D tilted mode toggles on or off (safe even if free_view was deleted when turning off).
/datum/core_hooks/proc/free_view_on_tilt_changed(client/C, on)
	return

// ---------------------------------------------------------------------------
// Client state

/client/var/tmp/datum/free_view/free_view = null

// ---------------------------------------------------------------------------
// Pure geometry, icon, and color helpers

/// Returns the four cardinal directions in a lazily allocated static list.
/proc/free_view_cardinals()
	var/static/list/dirs = null
	if (!dirs)
		dirs = list(NORTH, SOUTH, EAST, WEST)
	return dirs

/// Returns the area containing A, or A itself when A is an area, or null.
/proc/free_view_atom_area(atom/A)
	if (!A)
		return null
	if (isarea(A))
		return A
	var/turf/T = map_turn_atom_turf(A)
	return T ? T.loc : null

/// Returns how far down a screen whose top is at bearing the middle of A's tile lies, in tiles: larger is nearer the viewer.
/proc/free_view_depth_key(atom/A, bearing)
	return -(A.x * sin(bearing) + A.y * cos(bearing))

/// Returns the bearing of the quarter nearest to bearing: 0, 90, 180 or 270.
/proc/free_view_quarter(bearing)
	return map_turn_quarter(bearing)

/// Returns a world offset of (x, y) pixels as list(right, up) on a screen turned to a quarter, exactly.
/proc/free_view_screen_offset(x, y, quarter)
	switch (quarter)
		if (90)
			return list(-y, x)
		if (180)
			return list(-x, -y)
		if (270)
			return list(y, -x)
	return list(x, y)

/// Returns the matrix that keeps a standing picture upright on a map drawn turned off its quarter by off degrees
/// and then squashed to squash of its height: turned back by the same about its foot (rise pixels under its middle).
/// lift is how far up the screen it is raised; own is the thing's own transform. aside is how far right of its foot its middle is.
/proc/free_view_upright(off, rise = 0, matrix/own = null, squash = 1, lift = 0, aside = 0)
	var/matrix/M = own ? matrix(own) : matrix()
	if (squash != 1)
		M.Scale(1, 1 / squash)
	if (off)
		M.Turn(off)
	var/up = (rise + lift) / squash
	if (up || rise)
		M.Translate(up * sin(off), up * cos(off) - rise)
	if (aside)
		M.Translate(aside * (cos(off) - 1), -aside * sin(off))
	return M

/// Returns the default ground-plane transform for off degrees off quarter and vertical squash.
/proc/free_view_ground_matrix(off, squash = 1)
	var/matrix/M = matrix()
	if (off)
		M.Turn(-off)
	if (squash != 1)
		M.Scale(1, squash)
	return M

/// Returns the size of icon file from in pixels, as list(wide, high).
var/global/list/free_view_icon_sizes = null // lazy: icon = list(width, height)
/proc/free_view_icon_size(from)
	if (!free_view_icon_sizes)
		free_view_icon_sizes = list()
	. = free_view_icon_sizes[from]
	if (!.)
		var/icon/I = icon(from)
		. = list(I.Width(), I.Height())
		free_view_icon_sizes[from] = .

/// Returns the picture that state of from shows in direction facing, as an icon with no other directions.
var/global/list/free_view_icon_cuts = null // lazy: "icon ref-state-dir" = single-direction icon
/proc/free_view_cut_icon(from, state, facing)
	if (!from)
		return null
	if (!free_view_icon_cuts)
		free_view_icon_cuts = list()
	var/key = "\ref[from]-[state]-[facing]"
	var/icon/cut = free_view_icon_cuts[key]
	if (!cut)
		cut = icon(from, state, facing)
		if (facing != SOUTH && free_view_cut_blank(cut) && free_view_cut_one_way(from, state))
			cut = icon(from, state, SOUTH)
		free_view_icon_cuts[key] = cut
	return cut

/// Returns TRUE when this state has only one direction.
/proc/free_view_cut_one_way(from, state)
	var/icon/whole = icon(from, state)
	whole.DrawBox("#ffffff", 1, 1)
	return !whole.GetPixel(1, 1, null, EAST)

/// Returns TRUE when picture I has no opaque pixels.
/proc/free_view_cut_blank(icon/I)
	for (var/px = 1, px <= I.Width(), px++)
		for (var/py = 1, py <= I.Height(), py++)
			if (I.GetPixel(px, py))
				return FALSE
	return TRUE

/// Blends hex color one toward hex color two by amount (0 to 1), lazily cached.
var/global/list/free_view_blend_cache = null
/proc/free_view_blend_rgb(one, two, amount)
	if (!free_view_blend_cache)
		free_view_blend_cache = list()
	var/key = "[one]|[two]|[amount]"
	. = free_view_blend_cache[key]
	if (!.)
		if (free_view_blend_cache.len > 4000)
			free_view_blend_cache.Cut()
		var/list/a = istext(one) ? rgb2num(one) : null
		var/list/b = istext(two) ? rgb2num(two) : null
		if (!a || !b)
			. = istext(one) ? one : "#ffffff"
		else
			var/t = clamp(amount, 0, 1)
			var/inv = 1 - t
			. = rgb(round(a[1] * inv + b[1] * t), round(a[2] * inv + b[2] * t), round(a[3] * inv + b[3] * t))
		free_view_blend_cache[key] = .

/// Returns the average color of A's icon state, lazily cached.
var/global/list/free_view_avg_colours = null
/proc/free_view_avg_colour(atom/A, state = null, fallback = "#7a7a7a")
	if (!A)
		return fallback
	if (isnull(state))
		state = A.icon_state
	if (!free_view_avg_colours)
		free_view_avg_colours = list()
	var/key = "\ref[A.icon]|[state]"
	. = free_view_avg_colours[key]
	if (.)
		return
	var/red = 0
	var/green = 0
	var/blue = 0
	var/n = 0
	if (A.icon)
		var/icon/I = icon(A.icon, state, SOUTH, 1)
		for (var/px = 3 to 31 step 4)
			for (var/py = 3 to 31 step 4)
				var/c = I.GetPixel(px, py)
				if (!c)
					continue
				var/list/parts = rgb2num(c)
				red += parts[1]
				green += parts[2]
				blue += parts[3]
				n++
	. = n ? rgb(red / n, green / n, blue / n) : fallback
	free_view_avg_colours[key] = .

/// Returns a copy of overlay piece that can be changed. A game may give every new mutable_appearance the float plane
/// (tg's do), so new(piece) would draw a glow, or the black shape that blocks one, over the thing itself.
/proc/free_view_piece_copy(piece)
	var/mutable_appearance/P = new
	P.appearance = piece
	return P

/// Returns the effective direction of overlay/image piece when its holder faces facing.
/proc/free_view_piece_dir(piece, facing)
	var/mutable_appearance/P = piece
	if (istype(P) && (P.appearance_flags & KEEP_APART) && P.dir)
		return P.dir
	return facing

/// Puts a screen object or image at the first matrix and runs it through the rest, each lasting each.
/// alphas: opacity at each step. states: icon_state at the first, then evenly across each step.
/proc/free_view_run(thing, list/matrices, each, list/alphas = null, list/states = null, list/layers = null, snap = FALSE)
	var/const_each = isnum(each)
	var/first = const_each ? each : free_view_step_time(each, 1)
	if (istype(thing, /image))
		var/image/I = thing
		if (states)
			if (alphas)
				I.alpha = alphas[1]
			var/clear = I.alpha
			var/layer = I.layer
			if (layers)
				layer = layers[1]
			if (matrices.len < 2)
				animate(I, transform = matrices[1], icon_state = states[1], alpha = clear, layer = layer, time = 0)
				return
			animate(I, transform = matrices[1], icon_state = states[1], alpha = clear, layer = layer, time = 0)
			var/parts = (states.len - 1) / (matrices.len - 1)
			var/n = 1
			for (var/k = 2 to matrices.len)
				var/matrix/begin = matrices[k - 1]
				var/matrix/end = matrices[k]
				var/clear_from = clear
				var/layer_from = layer
				var/time = (const_each ? each : free_view_step_time(each, k - 1)) / parts
				for (var/part = 1 to parts)
					var/done = part / parts
					if (alphas)
						clear = clear_from + (alphas[k] - clear_from) * done
					if (layers)
						layer = layer_from + (layers[k] - layer_from) * done
					var/matrix/M = end
					if (part < parts)
						M = matrix(begin.a + (end.a - begin.a) * done, begin.b + (end.b - begin.b) * done, begin.c + (end.c - begin.c) * done, begin.d + (end.d - begin.d) * done, begin.e + (end.e - begin.e) * done, begin.f + (end.f - begin.f) * done)
					n++
					animate(transform = M, icon_state = states[n], alpha = clear, layer = layer, time = time)
			return
		if (matrices.len < 2)
			if (snap)
				if (alphas)
					I.alpha = alphas[1]
				if (layers)
					I.layer = layers[1]
				I.transform = matrices[1]
				return
			if (alphas)
				if (layers)
					animate(I, transform = matrices[1], alpha = alphas[1], layer = layers[1], time = 0)
				else
					animate(I, transform = matrices[1], alpha = alphas[1], time = 0)
			else if (layers)
				animate(I, transform = matrices[1], layer = layers[1], time = 0)
			else
				animate(I, transform = matrices[1], time = 0)
			return
		if (layers)
			if (alphas)
				animate(I, transform = matrices[1], alpha = alphas[1], layer = layers[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
				for (var/k = 2 to matrices.len)
					animate(transform = matrices[k], alpha = alphas[k], layer = layers[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
				return
			animate(I, transform = matrices[1], layer = layers[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
			for (var/k = 2 to matrices.len)
				animate(transform = matrices[k], layer = layers[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
			return
		if (alphas)
			animate(I, transform = matrices[1], alpha = alphas[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
			for (var/k = 2 to matrices.len)
				animate(transform = matrices[k], alpha = alphas[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
			return
		animate(I, transform = matrices[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
		for (var/k = 2 to matrices.len)
			animate(transform = matrices[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
		return
	var/atom/movable/AM = thing
	if (states)
		if (alphas)
			AM.alpha = alphas[1]
		var/clear = AM.alpha
		var/layer = AM.layer
		if (layers)
			layer = layers[1]
		if (matrices.len < 2)
			animate(AM, transform = matrices[1], icon_state = states[1], alpha = clear, layer = layer, time = 0)
			return
		animate(AM, transform = matrices[1], icon_state = states[1], alpha = clear, layer = layer, time = 0)
		var/parts = (states.len - 1) / (matrices.len - 1)
		var/n = 1
		for (var/k = 2 to matrices.len)
			var/matrix/begin = matrices[k - 1]
			var/matrix/end = matrices[k]
			var/clear_from = clear
			var/layer_from = layer
			var/time = (const_each ? each : free_view_step_time(each, k - 1)) / parts
			for (var/part = 1 to parts)
				var/done = part / parts
				if (alphas)
					clear = clear_from + (alphas[k] - clear_from) * done
				if (layers)
					layer = layer_from + (layers[k] - layer_from) * done
				var/matrix/M = end
				if (part < parts)
					M = matrix(begin.a + (end.a - begin.a) * done, begin.b + (end.b - begin.b) * done, begin.c + (end.c - begin.c) * done, begin.d + (end.d - begin.d) * done, begin.e + (end.e - begin.e) * done, begin.f + (end.f - begin.f) * done)
				n++
				animate(transform = M, icon_state = states[n], alpha = clear, layer = layer, time = time)
		return
	if (matrices.len < 2)
		if (snap)
			if (alphas)
				AM.alpha = alphas[1]
			if (layers)
				AM.layer = layers[1]
			AM.transform = matrices[1]
			return
		if (alphas)
			if (layers)
				animate(AM, transform = matrices[1], alpha = alphas[1], layer = layers[1], time = 0)
			else
				animate(AM, transform = matrices[1], alpha = alphas[1], time = 0)
		else if (layers)
			animate(AM, transform = matrices[1], layer = layers[1], time = 0)
		else
			animate(AM, transform = matrices[1], time = 0)
		return
	var/snap_am = snap || !istype(AM.transform, /matrix)
	if (layers)
		if (alphas)
			if (snap_am)
				animate(AM, transform = matrices[1], alpha = alphas[1], layer = layers[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
				for (var/k = 2 to matrices.len)
					animate(transform = matrices[k], alpha = alphas[k], layer = layers[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
			else
				animate(AM, transform = matrices[2], alpha = alphas[2], layer = layers[2], time = first, flags = ANIMATION_LINEAR_TRANSFORM)
				for (var/k = 3 to matrices.len)
					animate(transform = matrices[k], alpha = alphas[k], layer = layers[k], time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
			return
		if (snap_am)
			animate(AM, transform = matrices[1], layer = layers[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
			for (var/k = 2 to matrices.len)
				animate(transform = matrices[k], layer = layers[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
		else
			animate(AM, transform = matrices[2], layer = layers[2], time = first, flags = ANIMATION_LINEAR_TRANSFORM)
			for (var/k = 3 to matrices.len)
				animate(transform = matrices[k], layer = layers[k], time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
		return
	if (alphas)
		if (snap_am)
			animate(AM, transform = matrices[1], alpha = alphas[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
			for (var/k = 2 to matrices.len)
				animate(transform = matrices[k], alpha = alphas[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
		else
			animate(AM, transform = matrices[2], alpha = alphas[2], time = first, flags = ANIMATION_LINEAR_TRANSFORM)
			for (var/k = 3 to matrices.len)
				animate(transform = matrices[k], alpha = alphas[k], time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)
		return
	if (snap_am)
		animate(AM, transform = matrices[1], time = 0, flags = ANIMATION_LINEAR_TRANSFORM)
		for (var/k = 2 to matrices.len)
			animate(transform = matrices[k], time = k == 2 ? first : (const_each ? each : free_view_step_time(each, k - 1)), flags = ANIMATION_LINEAR_TRANSFORM)
	else
		animate(AM, transform = matrices[2], time = first, flags = ANIMATION_LINEAR_TRANSFORM)
		for (var/k = 3 to matrices.len)
			animate(transform = matrices[k], time = const_each ? each : free_view_step_time(each, k - 1), flags = ANIMATION_LINEAR_TRANSFORM)

// ---------------------------------------------------------------------------
// Picture image subtype and edge-mask screen movable

/// A picture of a thing sent to one player by their turned view.
/image/free_view_picture
	var/turns = FALSE // TRUE for one made for the quarter the map had then
	var/icon_dx = null // half of (icon width - 32), lazily cached
	var/icon_dy = null
	var/faced = FALSE // whether its face is the first of its overlays
	var/list/tex_info = null // list(texture_state, wall_up, tall) for 1-pass <-> 2-pass wall shading
	var/list/floor_info = null // list(floor_icon, paint_colour) for 1-pass <-> 2-pass floor shading
	var/tilt_key = null // cached geometry key for draw_raised_fast()
	var/plain_pos = FALSE // TRUE when pixel_x/y/w/z and icon_dx/dy are all zero
	var/wheels_off = FALSE // whether a vehicle's wheels were left off its lying picture (fv_lying_wheels_off())
	var/core = null // appearance without transform for lying.dm riding pictures
	var/trip = FALSE // TRUE when hauling.dm drives this picture along a shaft

/// Black edge-mask screen object covering the grown diagonal view margin (never /obj/screen, tg-safe).
/atom/movable/free_view_edge
	name = ""
	icon_state = "white"
	color = "#000000"
	layer = 0.5
	screen_loc = "CENTER"
	mouse_opacity = 0

/atom/movable/free_view_edge/New()
	..()
	var/ic = core_hooks().free_view_tiles_icon()
	if (ic)
		icon = ic
	plane = core_hooks().free_view_hud_plane()

// ---------------------------------------------------------------------------
// Map-turn holder for a freely turned view

/// Holds the wider diagonal view, black edge masks, precache carrier, and turned plane masters.
/datum/map_turn/free_view
	clicks = "client"
	centre = "middle"
	var/list/edges = null // the four covers round the player's own view
	var/edge_plane = null // the plane those are on (core_hooks().free_view_edge_plane())
	var/covered_view = null // the wider view they were placed for
	var/atom/movable/free_view_edge/ahead = null // owned: holds precached pictures under one edge cover

/datum/map_turn/free_view/New(client/C)
	..()
	edge_plane = core_hooks().free_view_edge_plane()

/datum/map_turn/free_view/proc/update(time = 0)
	if (!owner)
		return
	hold = TRUE
	fit_view()
	cover_edges()

/datum/map_turn/free_view/Destroy()
	if (edges)
		for (var/atom/movable/free_view_edge/E in edges)
			if (owner)
				owner.screen -= E
			qdel(E)
		edges = null
	if (ahead)
		if (owner)
			owner.screen -= ahead
		qdel(ahead)
		ahead = null
	return ..()

/// Sends the client these appearances under an edge cover before they appear on screen.
/datum/map_turn/free_view/proc/send_ahead(list/pictures, more = FALSE)
	if (!owner || !length(pictures))
		return
	if (!ahead)
		ahead = new
		ahead.icon = null
		ahead.color = null
		ahead.plane = min(edge_plane, hud_plane()) // under the covers, and drawn also where the window is too small to show it
		ahead.layer = 0.4
		ahead.appearance_flags |= KEEP_TOGETHER
	var/list/laid = list()
	for (var/picture in pictures)
		var/mutable_appearance/P = new(picture)
		P.appearance_flags = KEEP_TOGETHER
		P.transform = matrix()
		P.pixel_w = 0
		P.pixel_z = 0
		P.plane = FLOAT_PLANE
		P.layer = FLOAT_LAYER
		laid += P
	if (more && ahead.overlays.len < FREE_VIEW_AHEAD)
		ahead.overlays += laid
	else
		ahead.overlays = laid
	place_ahead()

/// Puts the precached pictures under the right-hand cover once the view is grown.
/datum/map_turn/free_view/proc/place_ahead()
	if (!ahead || !grown_view || !owner)
		return
	var/list/seen = map_turn_view_size(shown_view_string())
	var/matrix/M = matrix()
	M.Translate(seen[1] * 16 + pad_x / 2, 0)
	ahead.transform = M
	owner.screen |= ahead

/// Covers what the wider diagonal view shows past the player's own view.
/datum/map_turn/free_view/proc/cover_edges()
	if (covered_view == grown_view || !owner)
		return
	covered_view = grown_view
	if (!grown_view)
		if (edges)
			for (var/atom/movable/free_view_edge/E in edges)
				owner.screen -= E
		if (ahead)
			owner.screen -= ahead
		return
	var/list/seen = map_turn_view_size(shown_view_string())
	if (!edges)
		edges = list()
		for (var/k = 1 to 4)
			var/atom/movable/free_view_edge/E = new
			E.plane = edge_plane
			edges += E
	for (var/k = 1 to 4)
		var/atom/movable/free_view_edge/E = edges[k]
		var/upright = k <= 2
		var/way = k % 2 ? 1 : -1
		var/matrix/M = matrix()
		if (upright)
			M.Scale(pad_x / 32, seen[2] + pad_y / 16)
			M.Translate(way * (seen[1] * 16 + pad_x / 2), 0)
		else
			M.Scale(seen[1] + pad_x / 16, pad_y / 32)
			M.Translate(0, way * (seen[2] * 16 + pad_y / 2))
		E.transform = M
	owner.screen |= edges
	place_ahead()

/// Notes the turn to want over time and returns the plane masters that draw it.
/datum/map_turn/free_view/proc/turned_for_view(want, time)
	draw(owner.mob, want, time, 0, 0, 0, 0, TRUE)
	return turned

/datum/map_turn/free_view/on_waited(time)
	fit_view()
	cover_edges()

/// Returns how much higher than its layer the client draws what an area wears near turf T: a layer for every 8192 rows from
/// the map's south edge. Measured on 516.1694, the same whichever way the view faces.
/proc/free_view_area_lift(turf/T)
	return T ? (T.y * 32 + T.x) / 262144 : 0

// ---------------------------------------------------------------------------
// One player's turned / 2.5D view datum

/datum/free_view
	var/client/owner = null
	var/datum/map_turn/free_view/turner = null // owned unless overridden by fv_get_turner()
	var/tilt_plane = 0 // cached core_hooks().free_view_tilt_plane() for zero-cost hot-path comparisons
	/// The plane on which the tilted view draws the weather of areas, or null to leave it on their own. A plane that is
	/// drawn anyway, such as the ground's, saves the client a hidden picture for the weather.
	var/weather_plane = null
	var/weather_layer = 0 // its layer there, over all that it falls on
	var/chat_plane = null // cached core_hooks().free_view_chat_plane()
	var/fv_tiles_ic = null // cached core_hooks().free_view_tiles_icon()
	var/fv_walls_ic = null // cached core_hooks().free_view_walls_icon()
	var/uses_roof_overlays = FALSE // set TRUE by adapters that attach separate roof overlay images to objects
	var/quarter = 0 // the bearing client.dir shows
	var/turn_from = 0 // leg in hand: starting bearing,
	var/turn_to = 0 // ending bearing,
	var/turn_start = 0 // start world.time,
	var/turn_time = 0 // duration in deciseconds
	var/goal = 0 // bearing the whole turn ends at
	var/rate = FREE_VIEW_RATE
	var/leg_timer = null
	var/look_timer = null
	var/list/shown = null // atom = list(FREE_PIC_...)
	var/list/creatures = null // mob = this player's own depth image of it
	var/list/lifts = null // mob = how far up the screen its image was put
	var/list/planes = null // the plane masters turned
	var/turf/centre = null
	var/turf/looked_from = null // where the player was at the last look
	var/list/late = null // moments to send the pictures once more after a jump, soonest first
	var/list/others = null // atom = TRUE where another system draws an override image for this player
	var/list/roofs = null // roof image = list(copy_image, appearance)
	var/list/texts = null // overhead chat/alert image = TRUE, kept upright
	var/depth_bearing = 0
	var/depth_zero = 0
	var/looks = 0
	var/images_seen = 0
	var/list/settled = null // turf = list(atom = last appearance)
	var/settled_for = null
	var/settled_seen = 0
	var/list/tiles_cached = null
	var/list/tiles_cached_areas = null
	var/turf/tiles_cached_centre = null
	var/tiles_cached_reach = 0
	var/tiles_cached_back = 0
	var/tiles_cached_bearings = null
	var/reach = 0
	var/waiting = 0
	var/held = 0 // 1 clockwise, -1 anticlockwise
	var/held_until = 0
	var/run_later = FALSE // TRUE while draw() follows immediately
	var/lockstep_active = FALSE // TRUE while committing a static quarter crossing via direct transform updates
	var/snap_after_lockstep = FALSE // TRUE on the first smooth animate() leg following a lockstep commit
	var/list/tips = null // tip.dm samples across leg_angles()
	// Extension-module state slots (used by PR 3 opt-in sub-modules or game adapters; inert in PR 2)
	var/follow = FALSE
	var/own_turn = FALSE
	var/list/swing = null
	var/list/swing_done = null
	var/list/swing_left = null
	var/list/swing_each = null
	var/list/repaint = null
	var/ground_base = null
	var/list/ground_corners = null
	var/view_ground = 0
	var/list/climbs = null
	var/list/swings = null
	var/list/swing_tiles = null
	var/list/leaning_tiles = null
	var/list/roofed = null
	var/list/carried_light = null
	var/climb_drawn = null
	var/list/climb_ends = null

/datum/free_view/New(client/C)
	..()
	owner = C
	var/datum/core_hooks/H = core_hooks()
	tilt_plane = H.free_view_tilt_plane()
	chat_plane = H.free_view_chat_plane()
	fv_tiles_ic = H.free_view_tiles_icon()
	fv_walls_ic = H.free_view_walls_icon()
	shown = list()
	creatures = list()
	lifts = list()
	planes = list()
	others = list()
	roofs = list()
	texts = list()
	settled = list()
	repaint = list()
	fades = list()
	leaving = list()
	beams = list()
	lamps_due = list()
	covers = list()
	person_sources = list()
	raised = list()
	raised_blanks = list()
	raised_blanks_inv = list()
	raised_blanks_los = list()
	solids = list()
	solid_adj = list()
	scanned = list()
	stamps = list()
	marks = list()
	sites = list()
	cuts = list()
	cut_whole = list()
	cut_own = list()
	near_ways = list()
	hall_rows = list()
	hall_floor = list()
	hall_spans = list()
	lights = list()
	shade_corners = list()
	floors_up = list()
	straight_at = list()
	climbs = list()
	swings = list()
	swing_tiles = list()
	leaning_tiles = list()
	roofed = list()
	carried_light = list()
	look_timer = addtimer(CALLBACK(src, PROC_REF(look_over), FALSE, TRUE), FREE_VIEW_LOOK, TIMER_LOOP | TIMER_STOPPABLE)

/datum/free_view/Destroy()
	fv_on_follow_destroy()
	fv_walk_turned()
	fv_drop_north()
	if (leg_timer)
		deltimer(leg_timer)
		leg_timer = null
	if (look_timer)
		deltimer(look_timer)
		look_timer = null
	tip_end()
	clear_pictures()
	fv_clear_hills()
	hall_look(0)
	if (texts)
		for (var/image/I in texts)
			animate(I, transform = matrix(), time = 0, flags = ANIMATION_PARALLEL)
		texts = null
	straight_end()
	planes = null
	if (owner && person_sources && person_sources.len)
		for (var/mob/M as anything in person_sources)
			if (M && !QDELETED(M))
				fv_person_left_between(M, owner.ckey)
		person_sources.Cut()
	creatures = null
	lifts = null
	straight_at = null
	straight_raised_at = null
	straight_since = null
	others = null
	settled = null
	tiles_cached = null
	tiles_cached_areas = null
	tiles_cached_centre = null
	tiles_cached_bearings = null
	raised_from = null
	cuts = null
	cuts_were = null
	cuts_known = null
	cut_whole = null
	cut_own = null
	hall_rows = null
	hall_rows_centre = null
	hall_floor = null
	hall_spans = null
	floors_up = null
	climb_drawn = null
	climb_ends = null
	leaning_tiles = null
	swing_tiles = null
	swings = null
	roofed = null
	lamps_due = null
	frustum_tile_in = null
	frustum_culled = null
	frustum_vecs = null
	frustum_key = null
	var/client/C = owner
	owner = null
	centre = null
	if (turner)
		var/datum/map_turn/T = turner
		turner = null
		qdel(T)
	if (C)
		if (C.free_view == src)
			C.free_view = null
			C.view_squash = 1
		C.creature_depth_refresh()
		fv_on_destroy(C)
	return ..()

// ---------------------------------------------------------------------------
// Virtual game & sub-module hooks (override in game adapters or PR 3 sub-modules)

/datum/free_view/proc/fv_allowed()
	return owner && owner.mob && isturf(map_turn_atom_turf(owner.eye))

/datum/free_view/proc/fv_flat()
	return FALSE

/datum/free_view/proc/fv_film_camera()
	return FALSE

/datum/free_view/proc/fv_hard_pixels()
	return FALSE

/datum/free_view/proc/fv_get_turner()
	return turner

/datum/free_view/proc/fv_make_turner()
	if (!turner && owner)
		turner = new /datum/map_turn/free_view(owner)
	return turner

/datum/free_view/proc/fv_shown_view()
	var/datum/map_turn/T = fv_get_turner()
	return T ? T.shown_view_string() : (owner ? owner.view : 15)

/datum/free_view/proc/fv_raw_view()
	var/datum/map_turn/T = fv_get_turner()
	return T ? T.get_view_string() : (owner ? owner.view : 15)

/datum/free_view/proc/fv_pivot_at(k)
	return list(0, 0)

/datum/free_view/proc/fv_ground_matrix(off, step_k)
	var/list/at = fv_pivot_at(step_k)
	var/matrix/G = map_turn_matrix(-off, at[1], at[2])
	if (owner && owner.view_squash != 1)
		G.Scale(1, squash_at(step_k))
		if (view_storey || view_ground)
			G.Translate(0, -(view_storey * TILT_STOREY + view_ground) * tip_of(step_k))
	return G

/datum/free_view/proc/fv_on_destroy(client/C)
	if (C && C.dir != NORTH)
		C.dir = NORTH

/datum/free_view/proc/fv_on_cross(next)
	return

/datum/free_view/proc/fv_on_leg_drawn()
	if (owner)
		var/want = map_turn_angle2dir(quarter)
		if (owner.dir != want)
			owner.dir = want

/datum/free_view/proc/fv_on_look_start()
	return

/datum/free_view/proc/fv_on_first_look()
	return

/datum/free_view/proc/fv_storey_of(atom/A)
	return 0

/datum/free_view/proc/fv_own_storey()
	return owner && owner.mob ? fv_storey_of(owner.mob) : 0

/datum/free_view/proc/fv_los_hidden()
	return null

/datum/free_view/proc/fv_los_owned()
	return null

/datum/free_view/proc/fv_los_tree_images()
	return null

/datum/free_view/proc/fv_los_rev()
	return 0

/datum/free_view/proc/fv_take_tree(atom/A)
	return

/datum/free_view/proc/fv_is_tall_tree(atom/A)
	return FALSE

/datum/free_view/proc/fv_never_drawn(tilted)
	return null

/datum/free_view/proc/fv_item_pile_images()
	return null

/datum/free_view/proc/fv_loft_blanked()
	return null

/datum/free_view/proc/fv_loft_wall_blanked(atom/A)
	return FALSE

/datum/free_view/proc/fv_settled_extra()
	return ""

/datum/free_view/proc/fv_text_rise(image/I)
	return 0

/datum/free_view/proc/fv_roof_overlay_of(atom/A)
	return null

/datum/free_view/proc/fv_roof_hidden_set()
	return null

/datum/free_view/proc/fv_roof_lifted_set()
	return null

/datum/free_view/proc/fv_atom_stands(atom/A)
	if (ismob(A))
		return TRUE
	if (!isobj(A))
		return FALSE
	var/atom/movable/AM = A
	if (AM.layer <= TURF_LAYER + 0.5 || AM.bound_width > 32 || AM.bound_height > 32)
		return FALSE
	return TRUE

/datum/free_view/proc/fv_atom_turns_itself(atom/A)
	return FALSE

/datum/free_view/proc/fv_atom_same_every_way(atom/A)
	return FALSE

/datum/free_view/proc/fv_atom_keeps_picture(atom/A)
	return FALSE

/datum/free_view/proc/fv_atom_covers_floor(atom/A)
	return FALSE

/datum/free_view/proc/fv_atom_flies(atom/A)
	return 0

/datum/free_view/proc/fv_is_floor_turf(turf/T)
	return !T.density

/datum/free_view/proc/fv_is_wall_turf(turf/T)
	return T.density

/datum/free_view/proc/fv_turf_shows(turf/T)
	return T.density

/datum/free_view/proc/fv_turf_always_check(turf/T)
	return FALSE

/datum/free_view/proc/fv_is_item(atom/A)
	return FALSE

/datum/free_view/proc/fv_weather_area_stands(area/A)
	return FALSE

/// Returns TRUE when the tilted view draws the weather that area A wears on weather_plane, whichever way it lies.
/datum/free_view/proc/fv_weather_shows(area/A)
	return FALSE

/datum/free_view/proc/fv_drawn_elsewhere(atom/A)
	return FALSE

/datum/free_view/proc/fv_passing_picture(atom/A, stands, list/angles, each, list/sets)
	return stands ? standing_picture(A) : lying_picture(A, TRUE)

// Optional PR 3 / game extension hooks (no-op defaults)
/datum/free_view/proc/fv_on_follow_destroy()
	return

/datum/free_view/proc/fv_follow_update()
	return

/datum/free_view/proc/fv_pivot_update()
	return

/datum/free_view/proc/fv_follow_bearing()
	return null

/datum/free_view/proc/fv_stood(atom/A)
	return A.transform

/datum/free_view/proc/fv_stood_person(mob/M)
	return M.transform

/// Returns list(x, y): how much of mob M's pixel_x and pixel_y only centres a picture wider than its tile, or null.
/// The rest of them says where on its tile M stands, and turns with the map.
/datum/free_view/proc/fv_mob_centred(mob/M)
	return null

/datum/free_view/proc/fv_swing_share(dt)
	return 1

/datum/free_view/proc/fv_swing_angles()
	return list(off_quarter(turn_to))

/datum/free_view/proc/fv_walk_turned()
	return

/datum/free_view/proc/fv_draw_north(list/angles, each)
	return

/datum/free_view/proc/fv_drop_north()
	return

/datum/free_view/proc/fv_north_known()
	return TRUE

/datum/free_view/proc/fv_hill_rebase()
	return FALSE

/datum/free_view/proc/fv_ground_of(atom/A)
	return 0

/datum/free_view/proc/fv_hill_lift(atom/A)
	return 0

/datum/free_view/proc/fv_look_hills(list/tiles, list/angles, each)
	return

/datum/free_view/proc/fv_draw_hills(list/angles, each)
	return

/datum/free_view/proc/fv_clear_hills()
	return

/datum/free_view/proc/fv_clear_ground()
	return

/datum/free_view/proc/fv_carrier(turf/T)
	return T

/datum/free_view/proc/fv_tilt_lean(atom/A)
	return 0

/datum/free_view/proc/fv_place_turned(list/place, lean)
	return place

/datum/free_view/proc/fv_lean_layers(atom/carrier)
	return 0

/datum/free_view/proc/fv_run_leaning(list/piece, lean, list/angles, each)
	return

/datum/free_view/proc/fv_leaning_look(list/angles, each)
	return

/datum/free_view/proc/fv_run_swinging(list/piece, list/angles, each)
	return FALSE

/datum/free_view/proc/fv_swings_done()
	return

/datum/free_view/proc/fv_swing_solids(list/things, list/dirs, angle, time, steps)
	return

/datum/free_view/proc/fv_swing_raised(list/was_at, angle, time, steps, px, py)
	return

/datum/free_view/proc/fv_swing_rows(list/was_at, angle, time, steps, px, py)
	return

/datum/free_view/proc/fv_swung_nearer(atom/A)
	return 0

/datum/free_view/proc/fv_rows_look(list/things)
	return

/datum/free_view/proc/fv_row_look(atom/A)
	return

/datum/free_view/proc/fv_riders_look()
	return

/datum/free_view/proc/fv_lowered_look(tilted)
	return

/datum/free_view/proc/fv_model_for(atom/A, list/model)
	return model

/datum/free_view/proc/fv_lying_wheels_off(atom/A)
	return FALSE

/datum/free_view/proc/fv_lying_pieces(atom/A)
	return A.overlays

/datum/free_view/proc/fv_order_turns_in_tile(atom/A)
	return FALSE

/datum/free_view/proc/fv_order_in_tile(atom/A, bearing)
	return 0

/datum/free_view/proc/fv_straight_loads(list/seen, list/angles, each)
	return

/datum/free_view/proc/fv_tilt_car_covers(atom/A)
	return FALSE

/datum/free_view/proc/fv_raised_place(side, joined = FALSE)
	switch (side)
		if ("front")
			return list(0, -16, 1, 0)
		if ("left")
			return list(-16, 0, 0, -1)
		if ("right")
			return list(16, 0, 0, 1)
		if ("back")
			return list(0, 16, -1, 0)
		if ("laid")
			var/matrix/M = matrix()
			M.Turn(-quarter)
			return list(0, 0, M.a, M.b, M.d, M.e)
	return list(0, 0, 1, 0, 0, 1)

/datum/free_view/proc/fv_turn_swing_done(elapsed, duration, steps)
	return duration > 0 ? clamp(elapsed / duration, 0, 1) * steps : steps

/datum/free_view/proc/fv_turn_swing_offset(dx, dy, degrees)
	var/c = cos(degrees)
	var/s = sin(degrees)
	return list(dx * c + dy * s, dy * c - dx * s)

/datum/free_view/proc/fv_rides(matrix/T)
	return FALSE

/datum/free_view/proc/fv_core_appearance(atom/A)
	return null

/datum/free_view/proc/fv_lying_same(atom/A, image/I)
	return FALSE

/// Shows pic, the new picture of something that lies flat, in the image old_img that the client has already, and puts that one in pic.
/datum/free_view/proc/fv_repaint_picture(image/old_img, list/pic)
	free_view_repaint(old_img, pic)

/// Repaints existing lying image old in place with newly generated pic, avoiding drop/re-add flicker.
/proc/free_view_repaint(image/free_view_picture/old, list/pic)
	var/image/free_view_picture/I = pic[FREE_PIC_IMAGE]
	old.appearance = I.appearance
	old.dir = I.dir
	old.override = TRUE
	old.core = I.core
	old.wheels_off = I.wheels_off
	old.turns = I.turns
	old.icon_dx = I.icon_dx
	old.icon_dy = I.icon_dy
	pic[FREE_PIC_IMAGE] = old

/datum/free_view/proc/fv_turns_ahead(atom/A)
	return list()

/datum/free_view/proc/fv_atom_climbing(atom/A)
	return FALSE

/datum/free_view/proc/fv_view_climb()
	return null

/datum/free_view/proc/fv_view_climbs(climb)
	return

/datum/free_view/proc/fv_view_rise(climb, t)
	return 0

/datum/free_view/proc/fv_run_climbing(image/I, list/matrices, list/angles, each, climb)
	return

/datum/free_view/proc/fv_climb_fade(image/I, climb)
	return

/datum/free_view/proc/fv_climb_along(atom/movable/A, list/angles, each)
	return

/datum/free_view/proc/fv_climb_end_take(image/I)
	return

/datum/free_view/proc/fv_climb_ends_sweep()
	return

/datum/free_view/proc/fv_ride_passes()
	return

/datum/free_view/proc/fv_ride_floor()
	return null

/datum/free_view/proc/fv_on_climb(atom/A)
	return 0

/datum/free_view/proc/fv_tilt_climb(atom/A)
	return null

/datum/free_view/proc/fv_climb_key(atom/A)
	return ""

/datum/free_view/proc/fv_climb_pieces(atom/A, climb, seen, lift, storey)
	return list()

/datum/free_view/proc/fv_run_trip(image/free_view_picture/P, list/matrices, list/angles, each)
	return

/datum/free_view/proc/fv_tilt_model(atom/A)
	return null

/datum/free_view/proc/fv_model_picture(atom/A, list/model)
	return standing_picture(A)

/datum/free_view/proc/fv_run_model(atom/A, list/pic, list/angles, each, list/sets)
	run_upright(pic[FREE_PIC_IMAGE], angles, each, pic[FREE_PIC_RISE], fv_stood(A), sets, lift_of(A))

/datum/free_view/proc/fv_standing_layer(atom/A)
	return tilt_layer(A, fv_storey_of(A), TILT_THINGS)

/datum/free_view/proc/fv_tilt_colour(atom/A)
	return A.color

/datum/free_view/proc/fv_tilt_own_light(atom/A)
	return FALSE

/datum/free_view/proc/fv_under_vehicle_roof(atom/A)
	return FALSE

/datum/free_view/proc/fv_vehicle_roofs_note()
	return

/datum/free_view/proc/fv_vehicle_tops_ahead(list/seen)
	return list()

/datum/free_view/proc/fv_vehicle_tops_update()
	return

/datum/free_view/proc/fv_vehicles_clear()
	return

/datum/free_view/proc/fv_car_opened(atom/A)
	return FALSE

/datum/free_view/proc/fv_car_over(turf/T)
	return FALSE

/datum/free_view/proc/fv_on_deck(atom/A)
	return 0

/datum/free_view/proc/fv_in_pit(atom/A)
	return 0

/datum/free_view/proc/fv_has_vehicle_offset_riders()
	return FALSE

/datum/free_view/proc/fv_step_slide_pending(mob/M)
	return FALSE

// ---------------------------------------------------------------------------
// Turn lifecycle and leg animation

/// Returns the bearing at the top of the screen now.
/datum/free_view/proc/bearing_now()
	if (turn_time <= 0 || world.time >= turn_start + turn_time - 0.05)
		return map_turn_angle_norm(turn_to)
	if (swing)
		return map_turn_angle_norm(turn_from + (turn_to - turn_from) * fv_swing_share(world.time - turn_start))
	return map_turn_angle_norm(turn_from + (turn_to - turn_from) * (world.time - turn_start) / turn_time)

/// Returns how far the map is drawn turned off its quarter for bearing.
/datum/free_view/proc/off_quarter(bearing)
	return fv_flat() ? 0 : map_turn_fold(bearing - quarter)

/// Turns the view by degrees (clockwise positive) at speed degrees a decisecond.
/datum/free_view/proc/turn_by(degrees, speed = FREE_VIEW_RATE)
	var/now = bearing_now()
	goal = now + degrees
	rate = speed
	start_leg(now)

/// Turns the view the short way to bearing.
/datum/free_view/proc/turn_to(bearing, speed = FREE_VIEW_RATE)
	turn_by(map_turn_fold(bearing - bearing_now()), speed)

/// Stops a turn where it has got to, coasting slightly.
/datum/free_view/proc/stop()
	held = 0
	if (turn_time <= 0)
		if (leg_timer)
			deltimer(leg_timer)
			leg_timer = null
			goal = turn_to
		return
	var/left = goal - (turn_from + (turn_to - turn_from) * min(1, (world.time - turn_start) / turn_time))
	turn_by(clamp(left, -FREE_VIEW_COAST, FREE_VIEW_COAST), max(rate * 0.75, 1))

/// Begins the next leg of the turn from bearing now.
/datum/free_view/proc/start_leg(now)
	if (leg_timer)
		deltimer(leg_timer)
		leg_timer = null
	if (!owner)
		return
	swing = null
	fv_pivot_update()
	var/datum/map_turn/free_view/T = fv_make_turner()
	if (istype(T))
		T.update()
		if (goal != now && !planes.len && !waiting)
			T.send_ahead(turned_ahead())
		if (goal != now && !planes.len && T.view_pending() && waiting < 20)
			waiting++
			turn_from = now
			turn_to = now
			turn_time = 0
			leg_timer = addtimer(CALLBACK(src, PROC_REF(start_leg), now), world.tick_lag, TIMER_STOPPABLE)
			return
	waiting = 20
	if (!planes.len)
		centre = map_turn_atom_turf(owner.eye)
		if (centre)
			depth_update(now)
			fv_hill_rebase()
		creature_depth_update()
	var/way = map_turn_sign(goal - now)
	var/off = map_turn_fold(now - quarter)
	var/crossing = (abs(off) >= 44.95 && way && map_turn_sign(off) == way) || abs(off) > 45.01
	if (crossing)
		quarter = abs(off) > 45.01 ? free_view_quarter(now) : map_turn_angle_norm(quarter + 90 * map_turn_sign(off))
		off = map_turn_fold(now - quarter)
	var/most = owner.view_squash != 1 && off * way < -0.01 ? 0 : 45
	var/end = goal
	if (way > 0)
		end = min(goal, now + most - off)
	else if (way < 0)
		end = max(goal, now - most - off)
	var/tilted_turn = way && owner.view_squash != 1 && !tip_left() && !fv_flat()
	var/tick = max(world.tick_lag, 0.1)
	var/leg_fire = 0
	if (tilted_turn)
		// Pipeline tilted legs with a 1-tick lookahead cushion (3 ticks queued on client GPU, renewed after 2 ticks
		// from live progress along the turn) so Dream Seeker's 60+ FPS interpolation never runs dry on server tick jitter
		// while keeping per-leg steps compact (~7.2 deg) with zero multi-step M_end drift.
		var/pace_time = max(tick * 2, 0.8)
		var/buf_time = pace_time + tick
		var/rem_deg = abs(end - now)
		var/pace_deg = rate * pace_time
		var/buf_deg = rate * buf_time
		if (rem_deg > buf_deg + 0.01)
			end = now + way * buf_deg
			leg_fire = pace_time
		else if (rem_deg > pace_deg + rate * tick * 0.5 && abs(goal - end) > 0.01 && held)
			leg_fire = max(tick, round(rem_deg / max(rate, 0.1), tick))
	turn_from = now
	turn_to = end
	turn_start = world.time
	turn_time = way ? max(tick, round(abs(end - now) / max(rate, 0.1), tick)) : tip_left()
	if (!leg_fire)
		leg_fire = turn_time
	leg_nodes = null
	if (crossing)
		cross(quarter)
	else if (way && looked_sides && looked_sides != leg_sides())
		run_later = TRUE
		look_over()
		run_later = FALSE
	if (!owner)
		return
	if (tilted_turn)
		fades_sweep()
		if (crossing)
			// Commit the 90 deg client.dir quarter flip atomically via direct state-packet transforms at static M1 (now)
			// for 1 tick before resuming smooth 60+ FPS GPU animate() interpolation.
			turn_to = now
			turn_time = 0
			lockstep_active = TRUE
			snap_after_lockstep = FALSE
			draw()
			lockstep_active = FALSE
			snap_after_lockstep = TRUE
			fv_on_leg_drawn()
			if (held || abs(goal - now) > 0.01)
				leg_timer = addtimer(CALLBACK(src, PROC_REF(start_leg), now), tick, TIMER_STOPPABLE)
			else if (person_turning)
				aim_people()
			return
	draw()
	snap_after_lockstep = FALSE
	fv_on_leg_drawn()
	if (!turn_time)
		if (!off && !quarter && owner.view_squash == 1 && !follow)
			qdel(src)
		else if (person_turning)
			aim_people()
		return
	leg_timer = addtimer(CALLBACK(src, PROC_REF(next_leg)), leg_fire, TIMER_STOPPABLE)

/// The leg in hand has ended.
/datum/free_view/proc/next_leg()
	leg_timer = null
	if (!owner)
		return
	if (held && (world.time >= held_until || !owner.mob))
		stop()
		return
	var/now = (turn_time <= 0 || world.time >= turn_start + turn_time - 0.05) ? turn_to : (turn_from + (turn_to - turn_from) * clamp((world.time - turn_start) / turn_time, 0, 1))
	if (held)
		goal = now + held * 180
	start_leg(now)

/// Switches client.dir rotation to quarter next and rebuilds quarter-dependent pictures.
/datum/free_view/proc/cross(next)
	quarter = next
	clear_pictures(TRUE)
	fv_on_cross(next)
	run_later = TRUE
	look_over(TRUE)
	run_later = FALSE
	if (!owner)
		return
	if (tip_left() || tip_to < 1)
		cover_walls()
	person_busy = FALSE
	person_way = null
	owner.creature_depth_refresh()
	for (var/mob/M in creatures)
		fv_sync_mob_rigs(M)

/// Draws the leg in hand on the planes and on everything that stands.
/datum/free_view/proc/draw()
	leg_nodes = null
	text_plane_on = !!text_plane_wanted()
	var/datum/map_turn/free_view/T = fv_get_turner()
	planes = istype(T) ? T.turned_for_view(-off_quarter(turn_to), turn_time) : list()
	var/list/angles = leg_angles()
	order_begin(angles)
	straight_begin(angles)
	var/each = leg_each(angles)
	if (angles.len > 1 && !swing && !tips)
		leg_nodes = angles
		leg_nodes_at = world.time
		leg_nodes_each = each
	run_planes(angles, each)
	var/list/sets = upright_sets_for(angles)
	for (var/atom/A as anything in shown)
		var/list/pic = shown[A]
		if (pic[FREE_PIC_STANDS])
			run_picture(A, pic, angles, each, sets)
	for (var/mob/M in creatures)
		run_creature(M, creatures[M], angles, each, sets)
	for (var/image/I in texts)
		run_text(I, angles, each)
	draw_raised(angles, each)
	if (mirrors)
		mirrors_draw(angles, each)
	fv_draw_hills(angles, each)
	beams_draw(angles, each)
	fv_draw_north(angles, each)
	order_shift = null

/// Returns the angles off the quarter that the rest of the leg in hand passes through.
/datum/free_view/proc/leg_angles(even = FALSE)
	var/end = off_quarter(turn_to)
	if (turn_time <= 0 || world.time >= turn_start + turn_time || fv_flat())
		swing_done = null
		tip_samples(0, 0)
		return list(end)
	if (swing)
		return fv_swing_angles()
	if (leg_nodes && !even && !tip_left())
		return leg_rest()
	var/begin = end - (turn_to - turn_from) * (1 - (world.time - turn_start) / turn_time)
	var/left = turn_start + turn_time - world.time
	var/piece = fv_film_camera() ? FREE_VIEW_FILM_PIECE : straight_fits() ? FREE_VIEW_STRAIGHT_PIECE : FREE_VIEW_PIECE
	var/pieces = max(1, -round(-abs(end - begin) / piece), tip_pieces(left))
	tip_samples(left, pieces)
	. = list()
	for (var/k = 0 to pieces)
		. += begin + (end - begin) * k / pieces

/// Turns picture pic of standing atom A upright through angles, each lasting each.
/datum/free_view/proc/run_picture(atom/A, list/pic, list/angles, each, list/sets)
	if (run_later)
		return
	if (pic[FREE_PIC_MODEL])
		fv_run_model(A, pic, angles, each, sets)
	else
		run_upright(pic[FREE_PIC_IMAGE], angles, each, pic[FREE_PIC_RISE], fv_stood(A), sets, lift_of(A))

/// Runs picture pic of standing atom A and records its tile for hill tracking.
/datum/free_view/proc/raise_picture(atom/A, list/pic, list/angles, each, list/sets)
	run_picture(A, pic, angles, each, sets)
	if (pic.len < FREE_PIC_AT)
		pic.len = FREE_PIC_AT
	pic[FREE_PIC_AT] = A.loc

/// Turns picture I upright through angles, caching plain-transform matrix lists by rise and lift.
/datum/free_view/proc/run_upright(image/I, list/angles, each, rise, matrix/own, list/sets, lift = 0, list/alphas = null, list/states = null, aside = 0)
	if (mirrors && mirrors[I])
		mirror_run_upright(mirrors[I], angles, each, rise, own, lift, states, aside)
	if (mirror_only)
		return
	var/plain = !own || (own.a == 1 && !own.b && !own.c && !own.d && own.e == 1 && !own.f)
	var/key = aside ? "[rise],[lift],[aside]" : "[rise],[lift]"
	var/list/M = plain ? sets[key] : null
	if (!M)
		M = list()
		for (var/k = 1 to angles.len)
			M += free_view_upright(angles[k], rise, plain ? null : own, squash_at(k), lift * tip_of(k), aside)
		if (plain)
			sets[key] = M
	run_shown(I, M, angles, each, alphas || (tips && I.loc && fv_storey_of(I.loc) > view_storey ? tip_fade() : null), states)

/// Keeps overhead text I upright through angles alongside its own animations.
/datum/free_view/proc/run_text(image/I, list/angles, each)
	var/lift = I.loc ? lift_of(I.loc) + fv_ground_of(I.loc) - fv_hill_lift(I.loc) : 0
	var/rise = fv_text_rise(I)
	animate(I, transform = free_view_upright(angles[1], rise, null, squash_at(1), lift * tip_of(1)), time = 0, flags = ANIMATION_PARALLEL)
	for (var/k = 2 to angles.len)
		animate(transform = free_view_upright(angles[k], rise, null, squash_at(k), lift * tip_of(k)), time = free_view_step_at(each, k - 1) - free_view_step_at(each, k - 2))

/// Takes up overhead text I from its first frame.
/datum/free_view/proc/stand_text(image/I)
	take_text(I)
	text_plane_use()

/// Notes overhead text I and stands it upright, without waking the plane it is on.
/datum/free_view/proc/take_text(image/I)
	texts[I] = TRUE
	var/list/angles = leg_angles()
	run_text(I, angles, leg_each(angles))

// ---------------------------------------------------------------------------
// Picture management and scene refresh loop

/// Removes all pictures (or with crossing, only quarter-dependent ones).
/datum/free_view/proc/clear_pictures(crossing = FALSE)
	if (!crossing)
		mirrors_clear()
	var/list/kept = list()
	if (owner && (shown.len || repaint.len))
		var/list/gone = list()
		for (var/atom/A as anything in repaint)
			gone += repaint[A]
		repaint = list()
		for (var/atom/A as anything in shown)
			var/list/pic = shown[A]
			if (crossing && pic[FREE_PIC_STANDS] && (!pic[FREE_PIC_MODEL] || !order_is_wide(A)))
				var/image/free_view_picture/I = pic[FREE_PIC_IMAGE]
				if (!I.turns)
					kept[A] = pic
					continue
			if (crossing && !pic[FREE_PIC_STANDS] && pic[FREE_PIC_LOOK] != FREE_PIC_NONE && !fv_atom_flies(A))
				repaint[A] = pic[FREE_PIC_IMAGE]
				continue
			gone += pic[FREE_PIC_IMAGE]
		if (gone.len)
			owner.images -= gone
	shown = kept
	upright_sets_angles = null
	if (!crossing)
		straight_raised_at = null
		straight_since = null
		if (lamps_due)
			lamps_due.Cut()
	clear_raised(crossing)
	fades_clear(kept)
	settled = list()
	if (frustum_culled)
		frustum_culled.Cut()
	beams_update()
	fv_vehicles_clear()
	roofs_update(list())
	fv_clear_ground()

/// Returns a copy of roof image R cut to SOUTH so it can be rotated.
/datum/free_view/proc/roof_copy(image/R)
	var/image/I = new
	if (owner.view_squash != 1)
		return I
	I.appearance = R.appearance
	I.icon = free_view_cut_icon(R.icon, R.icon_state, SOUTH)
	I.icon_state = ""
	return I

/// Swaps roof overlay images in near for rotated copies and restores any left behind.
/datum/free_view/proc/roofs_update(list/near = null)
	if (!owner || (!length(near) && !roofs.len))
		return
	var/list/hidden = fv_roof_hidden_set()
	var/list/lifted = fv_roof_lifted_set()
	var/list/had = list()
	for (var/image/R in (near ? near & owner.images : null))
		had[R] = TRUE
	var/list/own = list()
	var/list/back = list()
	var/list/gone = list()
	var/list/fresh = list()
	for (var/image/R in (near || roofs))
		if ((hidden && hidden[R]) || (lifted && lifted[R]) || !(roofs[R] || had[R]))
			continue
		var/list/copy = roofs[R]
		if (!copy || copy[2] != R.appearance)
			if (copy)
				gone += copy[1]
			var/image/I = roof_copy(R)
			I.loc = R.loc
			var/matrix/T = matrix()
			T.Turn(-quarter)
			I.transform = T
			fresh += I
			copy = list(I, R.appearance)
		own[R] = copy
	for (var/image/R in roofs)
		if (own[R])
			continue
		gone += roofs[R][1]
		if (!QDELETED(R.loc) && !(hidden && hidden[R]) && !(lifted && lifted[R]))
			back += R
	owner.images -= gone + own
	owner.images += fresh + back
	roofs = own

/// Sends the pictures of things once more, a moment after a jump. A client that is told of a picture in the tick a far place comes into sight has not been sent the things there yet, and forgets it: they would lie flat for good.
/// Returns TRUE when they must be made afresh instead, in the middle of a long turn: sent again they would jump to its end.
/datum/free_view/proc/send_late()
	if (!length(late) || world.time < late[1])
		return FALSE
	var/left = max(turn_time > 0 ? turn_start + turn_time - world.time : 0, tip_left())
	if (left > 0 && left <= FREE_VIEW_LATE_WAIT)
		return FALSE
	late.Cut(1, 2)
	if (left > 0)
		return TRUE
	var/list/pictures = list()
	for (var/image/free_view_picture/I in owner.images)
		if (istype(I.loc, /atom/movable) && !fades[I])
			pictures += I
	if (pictures.len)
		owner.images -= pictures
		owner.images += pictures
	return FALSE

/// Reconciles pictures around the player: new things, changed ones, and those left behind.
/datum/free_view/proc/look_over(crossing = FALSE, from_timer = FALSE)
	if (!owner || !owner.mob)
		if (!owner)
			qdel(src)
		return
	if (!fv_allowed())
		qdel(src)
		return
	centre = map_turn_atom_turf(owner.eye)
	if (!centre)
		return
	if (from_timer && !crossing && !run_later && owner.view_squash != 1 && (leg_running() || leg_timer) && centre == looked_from)
		// Defer periodic look_timer image mutations until the active tilted turn ends so Dream Seeker never flashes mid-turn.
		return
	if (!looked_from || looked_from.z != centre.z || get_dist(looked_from, centre) >= FREE_VIEW_JUMP)
		late = list(world.time + FREE_VIEW_LATE, world.time + FREE_VIEW_LATE_BUSY)
	looked_from = centre
	fades_sweep()
	fv_climb_ends_sweep()
	if (!straight && planes.len && straight_fits())
		draw()
	if (held && world.time >= held_until)
		stop()
	if (!crossing)
		fv_follow_update()
	if (fv_hill_rebase() || send_late())
		clear_pictures()
		crossing = TRUE
		draw()
	var/datum/map_turn/free_view/T = fv_get_turner()
	if (istype(T))
		T.update()
		if (!owner)
			return
	fv_on_look_start()
	var/turning = turn_time > 0 && world.time < turn_start + turn_time
	var/off = off_quarter(bearing_now())
	var/tilted = owner.view_squash != 1
	if (!quarter && !off && !turning && !tilted)
		if (!crossing && !leg_timer)
			clear_pictures()
		return
	var/leaning = !!(off || turning || crossing || tilted)
	var/list/size = map_turn_view_size(fv_shown_view())
	var/vis_w = (istype(T) && T.pane && T.pane.len >= 2) ? max(size[1], T.pane[1]) : size[1]
	var/vis_h = (istype(T) && T.pane && T.pane.len >= 2) ? max(size[2], T.pane[2]) : size[2]
	reach = round(sqrt(vis_w * vis_w + vis_h * vis_h / (owner.view_squash * owner.view_squash)) / 2) + 2
	var/list/angles = leg_angles()
	var/each = leg_each(angles)
	var/bearing = quarter + off
	look_bearing = bearing
	var/back = tilted ? tilt_behind() : 0
	frustum_prepare(angles, back, size, T)
	aim_people()
	var/reorder = turning && tilted ? depth_jumped() : depth_update(bearing)
	if (reorder)
		for (var/mob/M in creatures)
			creature_picture(M)
	else if (!turning)
		fv_riders_look()
	if (!looks++)
		fv_on_first_look()
	var/list/tiles = tiles_round(reach, back, back ? (list(bearing) | (quarter + angles[1]) | (quarter + angles[angles.len])) : null)
	if (back)
		reach = max(sent_map())
	var/seen = tilted ? sides_seen() : 0
	var/seen_changed = seen != settled_seen
	var/frustum_turned = frustum_active && (isnull(frustum_raised_bearing) || abs(map_turn_fold(bearing - frustum_raised_bearing)) >= 10)
	var/raising = tilted && (crossing || reorder || seen_changed || frustum_turned || centre != raised_from || !(looks % (turning ? 12 : 6)) || fv_own_storey() != view_storey)
	if (raising)
		frustum_raised_bearing = bearing
	if (raising || (tilted && turning))
		if (centre != raised_from)
			settled_for = null
		raised_from = centre
		if (look_cut(tiles, bearing))
			angles = leg_angles()
			each = leg_each(angles)
		if (cuts_moved)
			raising = TRUE
	if (crossing || looks % 6 == 1 || owner.images.len != images_seen)
		others = other_pictures()
	var/list/sets = upright_sets_for(angles)
	var/list/rsets = tilted ? raised_sets_for(angles) : sets
	var/list/kept = list()
	var/list/fresh = list()
	var/list/ways = list()
	var/list/gone = list()
	var/list/hidden = fv_los_hidden()
	var/list/never = fv_never_drawn(tilted)
	var/list/shown_mobs = owner.creature_depth_shown
	if (tilted)
		look_light()
		fv_vehicle_roofs_note()
	var/list/roofs_near = list()
	var/list/areas = list()
	var/list/solid = list()
	looked_sides = tilted ? leg_sides() : null
	var/settling = settled_key(leaning)
	fv_lowered_look(tilted)
	var/quick = !crossing && !reorder && settling == settled_for && (!turning || !back)
	if (!quick)
		settled = list()
		if (frustum_culled)
			frustum_culled.Cut()
	settled_for = settling
	settled_seen = seen
	var/row_mod = turning ? 9 : 6
	var/list/piled = fv_item_pile_images()
	if (leaning)
		if (tiles == tiles_cached && tiles_cached_areas)
			areas = tiles_cached_areas
		else
			for (var/turf/T2 as anything in tiles)
				areas[T2.loc] = TRUE
			if (tiles == tiles_cached)
				tiles_cached_areas = areas
	var/list/loft_blanked = fv_loft_blanked()
	var/has_fades_lo = fades.len > 0
	for (var/turf/at as anything in tiles)
		var/at_in_frustum = TRUE
		if (frustum_active && !swing_tiles[at] && !leaning_tiles[at])
			var/cached_in = frustum_tile_in[at]
			if (isnull(cached_in))
				cached_in = frustum_in(at.x, at.y, 0)
				frustum_tile_in[at] = cached_in
			at_in_frustum = cached_in
		var/list/here = at.contents
		if (!at_in_frustum)
			settled -= at
			if (quick && !has_fades_lo && (at.y + looks) % row_mod && frustum_culled[at] == here.len + 1)
				continue
		var/list/same = at_in_frustum && quick && (at.y + looks) % row_mod ? settled[at] : null
		var/list/note = null
		if (at_in_frustum && !same)
			note = list()
			settled[at] = note
		var/culled_clean = !at_in_frustum
		var/floor_covered = FALSE
		var/check_turf = at_in_frustum && (quarter || (tilted && fv_turf_always_check(at)))
		for (var/atom/A as anything in here)
			if (uses_roof_overlays && (quarter || tilted) && isobj(A))
				var/image/ro = fv_roof_overlay_of(A)
				if (ro)
					roofs_near += ro
					culled_clean = FALSE
			if ((hidden && hidden[A]) || (never && never[A.type]) || kept[A] || solid[A] || (shown_mobs && shown_mobs[A]))
				continue
			if (!at_in_frustum)
				var/atom/movable/FAM = istype(A, /atom/movable) ? A : null
				if (!fv_atom_beam(A) && !(FAM && (FAM.bound_width > 32 || FAM.bound_height > 32)) && !fv_is_tall_tree(A))
					var/a_st = tilted ? fv_storey_of(A) : 0
					if (a_st <= 0 || !frustum_in(at.x, at.y, (a_st + 1) * TILT_STOREY / (32 * owner.view_squash)))
						if (!has_fades_lo || (!shown[A] && !solids[A]))
							continue
				culled_clean = FALSE
			if (others[A])
				if (tilted)
					let_leave(A, at, kept, solid)
				continue
			if (!floor_covered && quarter && A.alpha == 255 && !A.invisibility && !A.density && !(loft_blanked && loft_blanked[A]) && fv_atom_covers_floor(A))
				floor_covered = TRUE
			if (same && (!seen_changed || !solids[A]) && same[A] == A.appearance && (!piled || !piled[A]))
				var/list/srec = solids[A]
				if (srec)
					solid[A] = srec
				var/list/shrec = shown[A]
				if (shrec)
					kept[A] = shrec
					if (tilted && shrec[FREE_PIC_STANDS] && !lights[at])
						relight(A, shrec, at)
				continue
			if (note && !ismob(A))
				note[A] = A.appearance
			var/way = way_drawn(A, leaning)
			if (!way)
				if (tilted)
					let_leave(A, at, kept, solid)
				continue
			if (fades.len)
				let_stay(A)
			var/shape = tilted ? fv_solid_shape(A) : 0
			if (shape && (shape == TILT_SHAPE_CAR || !fv_under_vehicle_roof(A)))
				solid_look(A, shape, seen, solid, angles, each, rsets, fresh, gone, reorder)
				if (shape != TILT_SHAPE_CAR || !fv_car_opened(A))
					continue
			var/list/had = shown[A]
			if (tilted)
				if (floor_up(A))
					continue
				if (left_out(A, at))
					if (had && let_leave(A, at, kept, solid))
						continue
					if (!had || had[FREE_PIC_LOOK] != FREE_PIC_NONE)
						if (had)
							gone += had[FREE_PIC_IMAGE]
						had = list(blank_piece(A)[1], FREE_PIC_NONE, A.dir, FALSE, 0, null)
						fresh += had[FREE_PIC_IMAGE]
						if (fv_atom_beam(A))
							lamps_due += A
					kept[A] = had
					continue
			var/stands = way == FREE_VIEW_STANDS
			if (had && !stands && !had[FREE_PIC_STANDS] && had[FREE_PIC_LOOK] && had[FREE_PIC_LOOK] != FREE_PIC_NONE && had[FREE_PIC_LOOK] != A.appearance && had[FREE_PIC_DIR] == A.dir && fv_lying_same(A, had[FREE_PIC_IMAGE]))
				had[FREE_PIC_LOOK] = A.appearance
			if (had && had[FREE_PIC_LOOK] == A.appearance && had[FREE_PIC_DIR] == A.dir)
				kept[A] = had
				if (stands && (reorder || tilted))
					var/image/I = had[FREE_PIC_IMAGE]
					if (reorder)
						I.layer = tilted ? fv_standing_layer(A) : depth_layer(A)
					if (tilted)
						relight(A, had, at)
					if (!isnull(ground_base) && (had.len < FREE_PIC_AT || had[FREE_PIC_AT] != A.loc))
						raise_picture(A, had, angles, each, sets)
				continue
			if (had)
				gone += had[FREE_PIC_IMAGE]
			var/list/pic
			if (fv_atom_flies(A))
				pic = fv_passing_picture(A, stands, angles, each, sets)
			else
				pic = stands ? standing_picture(A) : lying_picture(A, TRUE)
				if (!stands && istype(A, /atom/movable))
					ways += fv_turns_ahead(A)
				if (stands)
					if (tilted && (!had || had[FREE_PIC_LOOK] == FREE_PIC_NONE) && moves_with_storey(A, at, 1))
						fade_in(pic[FREE_PIC_IMAGE])
					raise_picture(A, pic, angles, each, sets)
				else if (repaint[A])
					fv_repaint_picture(repaint[A], pic)
					repaint -= A
					kept[A] = pic
					fv_take_tree(A)
					continue
			fresh += pic[FREE_PIC_IMAGE]
			kept[A] = pic
			fv_take_tree(A)
		if (!at_in_frustum)
			if (culled_clean)
				frustum_culled[at] = here.len + 1
			else
				frustum_culled -= at
		if (check_turf && !(floor_covered && fv_is_floor_turf(at) && !(tilted && fv_turf_always_check(at))) && !(hidden && hidden[at]) && !(never && never[at.type]) && !kept[at] && !solid[at])
			if (others[at])
				if (tilted)
					let_leave(at, at, kept, solid)
			else if (same && (!seen_changed || !solids[at]) && same[at] == at.appearance && (!piled || !piled[at]))
				var/list/tsrec = solids[at]
				if (tsrec)
					solid[at] = tsrec
				var/list/tshrec = shown[at]
				if (tshrec)
					kept[at] = tshrec
					if (tilted && tshrec[FREE_PIC_STANDS])
						relight(at, tshrec, at)
			else
				if (note)
					note[at] = at.appearance
				var/way = way_drawn(at, leaning)
				if (!way)
					if (tilted)
						let_leave(at, at, kept, solid)
				else
					if (fades.len)
						let_stay(at)
					var/shape = tilted ? fv_solid_shape(at) : 0
					var/skip_turf = FALSE
					if (shape && (shape == TILT_SHAPE_CAR || !fv_under_vehicle_roof(at)))
						solid_look(at, shape, seen, solid, angles, each, rsets, fresh, gone, reorder)
						if (!quarter)
							skip_turf = TRUE
					if (!skip_turf)
						var/list/had = shown[at]
						if (had && had[FREE_PIC_LOOK] == at.appearance && had[FREE_PIC_DIR] == at.dir)
							kept[at] = had
						else
							if (had)
								gone += had[FREE_PIC_IMAGE]
							var/list/pic = lying_picture(at, TRUE)
							if (repaint[at])
								fv_repaint_picture(repaint[at], pic)
								repaint -= at
								kept[at] = pic
							else
								fresh += pic[FREE_PIC_IMAGE]
								kept[at] = pic
	if (areas.len)
		var/falls_on = tilted && !isnull(weather_plane) ? weather_layer - free_view_area_lift(centre) : null
		for (var/atom/A as anything in areas)
			if ((hidden && hidden[A]) || (never && never[A.type]) || kept[A] || solid[A] || others[A])
				continue
			var/way = way_drawn(A, leaning)
			if (!way)
				continue
			if (fades.len)
				let_stay(A)
			var/list/had = shown[A]
			if (had && had[FREE_PIC_LOOK] == A.appearance && had[FREE_PIC_DIR] == A.dir)
				kept[A] = had
				var/image/falls = had[FREE_PIC_IMAGE]
				if (!isnull(falls_on) && abs(falls.layer - falls_on) > 0.02) // the player has come some 160 rows further
					falls.layer = falls_on
				continue
			if (had)
				gone += had[FREE_PIC_IMAGE]
			var/list/pic = way == FREE_VIEW_STANDS ? standing_picture(A) : lying_picture(A, TRUE)
			if (!isnull(falls_on))
				var/image/falling = pic[FREE_PIC_IMAGE]
				falling.plane = weather_plane
				falling.layer = falls_on
			if (way == FREE_VIEW_STANDS)
				raise_picture(A, pic, angles, each, sets)
			else if (repaint[A])
				fv_repaint_picture(repaint[A], pic)
				repaint -= A
				kept[A] = pic
				continue
			fresh += pic[FREE_PIC_IMAGE]
			kept[A] = pic
	for (var/atom/A as anything in shown)
		if (!kept[A])
			gone += shown[A][FREE_PIC_IMAGE]
	for (var/atom/A as anything in repaint)
		gone += repaint[A]
	repaint = list()
	for (var/atom/A as anything in solids)
		if (!solid[A])
			for (var/list/piece as anything in solids[A][3])
				gone += piece[1]
			solid_adj -= A
	solids = solid
	if (gone.len)
		owner.images -= gone
	if (fresh.len)
		owner.images += fresh
	if (ways.len && istype(T))
		T.send_ahead(ways, TRUE)
	shown = kept
	beams_update()
	roofs_update(roofs_near)
	fv_vehicle_tops_update()
	if (tilted)
		fv_look_hills(tiles, angles, each)
		fv_leaning_look(angles, each)
	if (raising || (tilted && raised_from != centre))
		if (raised_from != centre)
			settled_for = null
			raised_from = centre
		look_raised(tiles, reach, angles, each)
		look_doors(angles, each)
	if (cuts_moved)
		cuts_moved = FALSE
		owner.creature_depth_refresh()
	mirrors_look(tiles, angles, each, crossing)
	text_plane_look()
	cuts_were = null
	images_seen = owner.images.len
	floors_up.Cut()
	fv_swings_done()

/// Prepares the rotated-viewport frustum union for the current leg.
/datum/free_view/proc/frustum_prepare(list/angles, back, list/size, datum/map_turn/T)
	if (!T || !T.grown_view || !isnull(ground_base) || !centre || abs(owner.pixel_x) > 32 || abs(owner.pixel_y) > 32)
		frustum_active = FALSE
		frustum_key = null
		frustum_vecs = null
		frustum_tile_in = null
		frustum_culled = null
		return
	var/sq = owner.view_squash
	var/n = angles.len
	var/leg_turn = !swing && turn_time > 0 && world.time < turn_start + turn_time
	var/b1 = leg_turn ? turn_from : quarter + angles[1]
	var/b2 = leg_turn ? turn_to : quarter + angles[n]
	var/way = held ? held : map_turn_sign(goal - b1)
	var/ahead = 0
	if (way)
		var/span = rate * FREE_VIEW_LOOK * 2
		ahead = held ? way * span : clamp(goal - b2, -span, span)
	var/vis_w = (T.pane && T.pane.len >= 2) ? max(size[1], T.pane[1]) : size[1]
	var/vis_h = (T.pane && T.pane.len >= 2) ? max(size[2], T.pane[2]) : size[2]
	var/fkey = "[centre.x],[centre.y],[centre.z],[vis_w],[vis_h],[sq],[back],[round(b1, 1)],[round(b2, 1)],[round(ahead, 1)]"
	if (frustum_active && frustum_key == fkey)
		return
	frustum_key = fkey
	frustum_hw = vis_w * 0.5 + 2.5
	frustum_ht_top = vis_h * 0.5 / sq + 2.5
	frustum_ht_bot = vis_h * 0.5 / sq + 3.0
	frustum_cx = centre.x
	frustum_cy = centre.y
	var/min_r = min(frustum_hw, frustum_ht_top, frustum_ht_bot) - back
	frustum_inner_r2 = min_r > 0 ? min_r * min_r : -1
	var/list/bs = list(b1)
	if (b1 != b2)
		bs |= (b1 + b2) * 0.5
		bs |= b2
	if (ahead)
		bs |= b2 + ahead * 0.5
		bs |= b2 + ahead
	var/list/vecs = list()
	for (var/b in bs)
		var/sb = sin(b)
		var/cb = cos(b)
		vecs += list(list(sb, cb, centre.x + sb * back, centre.y + cb * back))
	frustum_vecs = vecs
	frustum_tile_in = list()
	frustum_culled = list()
	frustum_active = TRUE

/// Returns TRUE when tile (tx, ty) lies within the swept rotated viewport frustum.
/datum/free_view/proc/frustum_in(tx, ty, extra_bot = 0)
	if (frustum_inner_r2 > 0)
		var/cdx = tx - frustum_cx
		var/cdy = ty - frustum_cy
		if (cdx * cdx + cdy * cdy <= frustum_inner_r2)
			return TRUE
	var/hw = frustum_hw
	var/ht_top = frustum_ht_top
	var/ht_bot = frustum_ht_bot + extra_bot
	for (var/list/v as anything in frustum_vecs)
		var/dx = tx - v[3]
		var/dy = ty - v[4]
		var/rx = dx * v[2] - dy * v[1]
		if (rx > hw || rx < -hw)
			continue
		var/ry = dx * v[1] + dy * v[2]
		if (ry <= ht_top && ry >= -ht_bot)
			return TRUE
	return FALSE

/// Returns a signature for everything outside the tiles themselves that determines how things draw.
/datum/free_view/proc/settled_key(leaning)
	if (roofed.len)
		return "[looks]"
	var/mob/M = owner.mob
	return "[centre.x],[centre.y],[centre.z] [quarter] [leaning] [owner.view_squash] [fv_storey_of(M)] [M.see_invisible] \ref[M] [fv_settled_extra()]"

/// Updates the lighting color of standing picture pic of A on turf at.
/datum/free_view/proc/relight(atom/A, list/pic, turf/at)
	if (fv_tilt_own_light(A))
		return
	var/lit = tilt_lit(pic[FREE_PIC_MODEL] ? fv_tilt_colour(A) : A.color, tile_light(at))
	var/image/I = pic[FREE_PIC_IMAGE]
	if (I.color != lit)
		I.color = lit

/// Returns half-extents of the map sent to the client as list(east_west, north_south).
/datum/free_view/proc/sent_map()
	var/list/sent = map_turn_view_size(fv_raw_view())
	return list(max(reach, round(sent[1] / 2) + 1), max(reach, round(sent[2] / 2) + 1))

/// Returns the turfs within reach tiles of centre (cached when back == 0).
/datum/free_view/proc/tiles_round(reach, back = 0, list/bearings = null)
	var/bkey = null
	if (!back)
		if (tiles_cached && tiles_cached_centre == centre && tiles_cached_reach == reach && !tiles_cached_back)
			return tiles_cached
	else
		bkey = bearings ? jointext(bearings, ",") : ""
		if (tiles_cached && tiles_cached_centre == centre && tiles_cached_reach == reach && tiles_cached_back == back && tiles_cached_bearings == bkey)
			return tiles_cached
	. = list()
	var/list/middles = list(list(0, 0))
	var/far_x = reach
	var/far_y = reach
	if (back)
		var/list/sent = sent_map()
		far_x = sent[1]
		far_y = sent[2]
		var/steps = -round(-back / 3)
		for (var/bearing in bearings)
			for (var/k = 1 to steps)
				middles += list(list(sin(bearing) * back * k / steps, cos(bearing) * back * k / steps))
	for (var/y = max(1, centre.y - far_y) to min(world.maxy, centre.y + far_y))
		var/first = null
		var/last = null
		for (var/list/at as anything in middles)
			var/off = y - centre.y - at[2]
			if (abs(off) > reach)
				continue
			var/half = sqrt(reach * reach - off * off)
			first = isnull(first) ? at[1] - half : min(first, at[1] - half)
			last = isnull(last) ? at[1] + half : max(last, at[1] + half)
		if (isnull(first))
			continue
		first = max(-round(-first), -far_x)
		last = min(round(last), far_x)
		. += block(locate(max(1, centre.x + first), y, centre.z), locate(min(world.maxx, centre.x + last), y, centre.z))
	tiles_cached = .
	tiles_cached_areas = null
	tiles_cached_centre = centre
	tiles_cached_reach = reach
	tiles_cached_back = back
	tiles_cached_bearings = bkey

/// Updates flat depth ordering bearing and origin; returns TRUE when the order changed.
/datum/free_view/proc/depth_update(bearing)
	var/here = free_view_depth_key(centre, bearing)
	var/tilted = owner && owner.view_squash != 1
	if (abs(map_turn_fold(bearing - depth_bearing)) < (tilted ? 0.1 : FREE_VIEW_REORDER) && abs(here - depth_zero) < (tilted ? TILT_DRIFT : FREE_VIEW_DRIFT))
		return FALSE
	depth_bearing = bearing
	depth_trig_for = bearing
	depth_sin = sin(bearing)
	depth_cos = cos(bearing)
	depth_zero = here
	return TRUE

/// Moves the origin of the depth ordering along when the view has jumped far during a turn; returns TRUE when it did.
/// What is drawn past TILT_ROWS from the origin is held at the last row, and the next turn would then shift it to a wrong place.
/datum/free_view/proc/depth_jumped()
	if (abs(free_view_depth_key(centre, depth_bearing) - depth_zero) < TILT_DRIFT * 1.5)
		return FALSE
	order_x = centre.x
	order_y = centre.y
	return depth_update(depth_bearing)

/// Returns normalized depth of A down this screen (0 back to 1 front).
/datum/free_view/proc/depth_of(atom/A)
	return clamp((free_view_depth_key(A, depth_bearing) - depth_zero) / FREE_VIEW_DEPTH_TILES + 0.5, 0, 1)

/// Returns the layer of a standing picture of A in flat turned view.
/datum/free_view/proc/depth_layer(atom/A)
	return fv_is_item(A) || isarea(A) ? A.layer : A.layer + FREE_VIEW_DEPTH * depth_of(A)

/// Scans owner.images for non-free_view override images and overhead chat text images.
/datum/free_view/proc/other_pictures()
	. = list()
	var/list/trees = fv_los_tree_images()
	var/list/said = texts
	texts = list()
	var/list/hidden = fv_los_hidden()
	var/list/los_owned = fv_los_owned()
	var/has_chat = !isnull(chat_plane)
	for (var/image/I as anything in owner.images)
		if (istype(I, /image/free_view_picture))
			continue
		if (los_owned && los_owned[I])
			continue
		if (I.override)
			var/atom/at = I.loc
			if (!at || (hidden && hidden[at]) || (trees && trees[at]) || creatures[at] == I)
				continue
			.[at] = TRUE
		else if (has_chat && I.plane == chat_plane)
			if (said[I])
				texts[I] = TRUE
			else if (I.loc)
				take_text(I)

/// Collects appearances around the player to precache before the first turn starts.
/datum/free_view/proc/turned_ahead()
	. = list()
	var/turf/at = map_turn_atom_turf(owner.eye)
	if (!at)
		return
	var/list/size = map_turn_view_size(fv_shown_view())
	var/list/seen = list()
	. += fv_vehicle_tops_ahead(seen)
	for (var/atom/A as anything in range(round(sqrt(size[1] * size[1] + size[2] * size[2]) / 2) + 1, at))
		if (isobj(A))
			var/image/ro = fv_roof_overlay_of(A)
			if (ro && !seen[ro.appearance])
				seen[ro.appearance] = TRUE
				var/image/copy = roof_copy(ro)
				. += copy.appearance
				continue
		if (!A.icon || seen[A.appearance] || seen.len >= FREE_VIEW_AHEAD)
			continue
		if (isturf(A) ? fv_turf_shows(A) : (istype(A, /atom/movable) && A.alpha && A.invisibility <= owner.mob.see_invisible && !fv_atom_stands(A)))
			var/list/pic = lying_picture(A)
			var/image/L = pic[FREE_PIC_IMAGE]
			. += L.appearance
			if (istype(A, /atom/movable))
				. += fv_turns_ahead(A)
		else
			continue
		seen[A.appearance] = TRUE

/// Returns FREE_VIEW_LIES, FREE_VIEW_STANDS, or 0 for how A should be drawn on this screen.
/datum/free_view/proc/way_drawn(atom/A, leaning)
	var/mob/M = owner.mob
	if (!A.icon || A.invisibility > M.see_invisible || !A.alpha || (!isnull(chat_plane) && A.plane >= chat_plane))
		return 0
	var/list/los_images = fv_los_hidden()
	if (others[A] || (los_images && los_images[A]))
		return 0
	var/tilted = owner.view_squash != 1
	if (isarea(A))
		if (!leaning || (tilted && !isnull(weather_plane) && !fv_weather_shows(A)))
			return 0
		return fv_weather_area_stands(A) ? FREE_VIEW_STANDS : (tilted && !isnull(weather_plane) ? FREE_VIEW_LIES : 0)
	if (isturf(A))
		if (tilted && fv_is_wall_turf(A) && view_storey >= 0 && sites[A] && sites[A][1]["0"] == A && tilt_cut(A) >= 0)
			return 0
		return (quarter && fv_turf_shows(A)) || (tilted && fv_turf_always_check(A)) ? FREE_VIEW_LIES : 0
	if (!istype(A, /atom/movable) || (owner.creature_depth_shown && owner.creature_depth_shown[A]) || fv_drawn_elsewhere(A))
		return 0
	var/list/piled = fv_item_pile_images()
	if (piled && piled[A])
		return 0
	var/list/loft_blanked = fv_loft_blanked()
	if ((loft_blanked && loft_blanked[A]) || fv_loft_wall_blanked(A))
		return 0
	if (!tilted && fv_atom_turns_itself(A))
		return 0
	if (!fv_atom_stands(A) && !(tilted && fv_tilt_model(A)))
		var/solid_or_flies = tilted && (fv_solid_shape(A) || fv_atom_flies(A))
		if (!solid_or_flies && fv_atom_same_every_way(A) && !A.overlays.len)
			return 0
		return quarter || solid_or_flies ? FREE_VIEW_LIES : 0
	if (tilted && fv_under_vehicle_roof(A))
		return 0
	return leaning || (quarter && !fv_is_item(A)) ? FREE_VIEW_STANDS : 0

/// Removes this view's picture(s) of A immediately.
/datum/free_view/proc/hide_thing(atom/A)
	if (ismob(A))
		person_out(A)
	var/list/note = settled[A.loc]
	if (note)
		note -= A
	if (solids[A])
		if (owner)
			for (var/list/piece as anything in solids[A][3])
				owner.images -= piece[1]
				mirror_drop(piece[1])
		solids -= A
	var/list/pic = shown[A]
	if (!pic)
		return
	shown -= A
	mirror_drop(pic[FREE_PIC_IMAGE])
	if (owner)
		owner.images -= pic[FREE_PIC_IMAGE]
	if (beams[A])
		beams_update()

/// Draws A immediately without waiting for the next look_over().
/datum/free_view/proc/show_thing(atom/A)
	if (!owner || !owner.mob || QDELETED(A) || shown[A])
		return
	if (ismob(A))
		person_back(A)
	var/list/angles = leg_angles()
	var/off = off_quarter(bearing_now())
	var/way = way_drawn(A, off || angles.len > 1 || owner.view_squash != 1)
	if (!way)
		return
	var/shape = owner.view_squash != 1 ? fv_solid_shape(A) : 0
	if (shape && (solids[A] || !centre || raised_for != order_key()))
		return
	if (owner.view_squash != 1 && isturf(A.loc) && left_out(A, A.loc))
		var/list/none = list(blank_piece(A)[1], FREE_PIC_NONE, A.dir, FALSE, 0, null)
		owner.images += none[FREE_PIC_IMAGE]
		shown[A] = none
		beams_update()
		return
	if (shape)
		var/list/fresh = list()
		var/list/gone = list() // a door takes the place of the wall that was drawn round it
		solid_look(A, shape, sides_seen(), solids, angles, leg_each(angles), raised_sets_for(angles), fresh, gone, FALSE)
		owner.images -= gone
		owner.images += fresh
		return
	var/list/pic = way == FREE_VIEW_STANDS ? standing_picture(A) : lying_picture(A, TRUE)
	if (way == FREE_VIEW_STANDS)
		run_picture(A, pic, angles, leg_each(angles), list())
	owner.images += pic[FREE_PIC_IMAGE]
	shown[A] = pic
	beams_update()
	fv_take_tree(A)

/// Draws newly spawned atom A immediately in every nearby turned or tilted view.
/proc/free_views_show(atom/A)
	var/turf/T = map_turn_atom_turf(A)
	if (!T)
		return
	for (var/client/C in core_hooks().free_view_clients())
		var/turf/centre = C.free_view ? C.creature_depth_centre() : null
		if (centre && centre.z == T.z && get_dist(centre, T) <= C.creature_depth_radius())
			C.free_view.show_thing(A)

/// Stands another system's image I of A upright in place of this view's own.
/datum/free_view/proc/stand_for(atom/A, image/I)
	hide_thing(A)
	var/list/angles = leg_angles()
	if (angles.len < 2 && !angles[1] && owner.view_squash == 1)
		return
	var/list/size = free_view_icon_size(A.icon)
	run_upright(I, angles, leg_each(angles), (size[2] - 32) / 2, A.transform, list(), lift_of(A))

// ---------------------------------------------------------------------------
// Picture construction (lying, standing, and live creatures)

/// Creates an override image standing in for A on this player's screen.
/datum/free_view/proc/picture_of(atom/A)
	var/image/free_view_picture/I = new
	I.appearance = A.appearance
	I.override = TRUE
	I.loc = A
	I.dir = A.dir
	I.pixel_x = 0
	I.pixel_y = 0
	I.pixel_w = 0
	I.pixel_z = 0
	I.appearance_flags |= RESET_TRANSFORM | RESET_COLOR | RESET_ALPHA
	if (fv_is_tall_tree(A))
		I.appearance_flags &= ~TILE_BOUND
	if (istype(A, /atom/movable))
		var/atom/movable/AM = A
		if (AM.vis_contents.len)
			I.vis_contents += AM.vis_contents
			if (fv_atom_beam(A))
				lamps_due += A
	return I

var/global/list/free_view_lying = null // lazy: "quarter,facing,rides,hx,hy" = list(appearance = finished lying appearance)
var/global/free_view_lying_count = 0

/// Builds the picture record for flat atom A, rotated to stay aligned with the world.
/datum/free_view/proc/lying_picture(atom/A, rides = FALSE, keep = TRUE)
	var/look = A.appearance
	var/facing = A.dir
	var/shares = keep && !A.opacity
	var/is_mov = istype(A, /atom/movable)
	if (shares && is_mov)
		var/atom/movable/AM = A
		shares = !AM.vis_contents.len
	rides = rides && is_mov && fv_rides(A.transform)
	var/core = rides ? fv_core_appearance(A) : null
	var/list/hung = wide_corner(A)
	var/list/looks = null
	var/wheels_off = fv_lying_wheels_off(A)
	if (shares)
		var/key = "[quarter],[facing],[rides],[hung[1]],[hung[2]],[owner && owner.view_squash != 1],[wheels_off]"
		if (!free_view_lying)
			free_view_lying = list()
		looks = free_view_lying[key]
		if (!looks)
			looks = list()
			free_view_lying[key] = looks
		var/made = looks[core || look]
		if (made)
			var/image/free_view_picture/same = new
			same.appearance = made
			same.override = TRUE
			same.loc = A
			same.core = core
			same.wheels_off = wheels_off
			return list(same, look, facing, FALSE, 0, null)
	var/image/free_view_picture/I = picture_of(A)
	I.core = core
	I.wheels_off = wheels_off
	I.vis_contents.Cut()
	I.icon = free_view_cut_icon(A.icon, A.icon_state, A.dir)
	I.icon_state = ""
	I.dir = SOUTH
	var/list/corner = lying_corner(A.icon, A.pixel_w, A.pixel_z)
	if (I.icon)
		var/list/lsize = free_view_icon_size(I.icon)
		I.icon_dx = (lsize[1] - 32) * 0.5
		I.icon_dy = (lsize[2] - 32) * 0.5
	I.pixel_w = corner[1] - A.pixel_w - hung[1]
	I.pixel_z = corner[2] - A.pixel_z - hung[2]
	if (A.overlays.len)
		I.overlays = lying_overlays(fv_lying_pieces(A), A.dir, A.pixel_w, A.pixel_z, corner)
	if (rides)
		I.appearance_flags &= ~RESET_TRANSFORM
	var/matrix/T = A.transform && !rides ? matrix(A.transform) : matrix()
	T.Turn(-quarter)
	I.transform = T
	if (shares)
		if (++free_view_lying_count > FREE_VIEW_LYING_MAX)
			free_view_lying = null
			free_view_lying_count = 0
		else
			looks[core || look] = I.appearance
	return list(I, look, facing, FALSE, 0, null)

/// Returns the anchor corner offset of a multi-tile movable on the turned screen.
/datum/free_view/proc/wide_corner(atom/A)
	if (!quarter || !order_is_wide(A))
		return list(0, 0)
	var/atom/movable/AM = A
	var/list/far = free_view_screen_offset(AM.bound_width - 32, AM.bound_height - 32, quarter)
	return list(min(far[1], 0), min(far[2], 0))

/// Returns the rotated lower-left corner offset for an icon drawn lying flat.
/datum/free_view/proc/lying_corner(from, x, y)
	var/list/size = from ? free_view_icon_size(from) : list(32, 32)
	var/right = (size[1] - 32) / 2
	var/up = (size[2] - 32) / 2
	var/list/mid = free_view_screen_offset(x + right, y + up, quarter)
	return list(mid[1] - right, mid[2] - up)

/// Cuts overlays to their world facing and rotates their pixel offsets to match the ground.
/datum/free_view/proc/lying_overlays(list/pieces, facing, x, y, list/at)
	. = list()
	for (var/piece in pieces)
		var/mutable_appearance/P = free_view_piece_copy(piece)
		var/way = free_view_piece_dir(piece, facing)
		var/right = x + P.pixel_x + P.pixel_w
		var/up = y + P.pixel_y + P.pixel_z
		var/list/corner = lying_corner(P.icon, right, up)
		if (P.icon)
			P.icon = free_view_cut_icon(P.icon, P.icon_state, way)
			P.icon_state = ""
			P.dir = SOUTH
		P.pixel_x = 0
		P.pixel_y = 0
		P.pixel_w = corner[1] - at[1]
		P.pixel_z = corner[2] - at[2]
		if (P.overlays.len)
			P.overlays = lying_overlays(P.overlays, way, right, up, corner)
		. += P

/// Builds the picture record for standing atom A.
/datum/free_view/proc/standing_picture(atom/A)
	if (owner.view_squash != 1)
		var/list/model = fv_tilt_model(A)
		if (model)
			return fv_model_picture(A, fv_model_for(A, model))
	var/image/free_view_picture/I = picture_of(A)
	var/list/size = free_view_icon_size(A.icon)
	I.icon_dx = (size[1] - 32) * 0.5
	I.icon_dy = (size[2] - 32) * 0.5
	if (fv_atom_keeps_picture(A))
		I.turns = TRUE
		I.dir = turn(A.dir, -quarter)
	if (size[1] != 32)
		I.turns = TRUE
		if (quarter)
			var/right = (size[1] - 32) / 2 + A.pixel_w
			var/list/mid = free_view_screen_offset(right, 0, quarter)
			I.pixel_w = mid[1] - right
			I.pixel_z = mid[2]
	var/rise = (size[2] - 32) / 2
	if (rise > 0 && A.pixel_y == -rise)
		// Centred on its tile, such as smoke or a splash: it stands about the middle of the tile, not on the one to the south.
		I.pixel_y = rise
		I.pixel_z -= rise
		rise = 0
	if (A.overlays.len)
		var/list/pieces = standing_overlays(A.overlays)
		if (pieces)
			I.overlays = pieces
	if (owner.view_squash == 1 || isarea(A))
		I.layer = depth_layer(A)
	else
		I.layer = tilt_layer(A, fv_storey_of(A), TILT_THINGS)
		I.plane = tilt_plane
		I.appearance_flags |= PIXEL_SCALE
		if (I.overlays.len || (I.vis_contents.len && !fv_atom_beam(A)))
			I.appearance_flags |= KEEP_TOGETHER
		I.color = fv_tilt_own_light(A) ? A.color : tilt_lit(A.color, tile_light(map_turn_atom_turf(A)))
	return list(I, A.appearance, A.dir, TRUE, rise, null)

/// Moves overlay pixel_x/y into pixel_w/z so standing overlays do not rotate with the map.
/datum/free_view/proc/standing_overlays(list/pieces)
	var/moved = FALSE
	for (var/image/piece as anything in pieces)
		if (piece.pixel_x || piece.pixel_y)
			moved = TRUE
			break
	if (!moved)
		return null
	. = list()
	for (var/piece in pieces)
		var/mutable_appearance/P = free_view_piece_copy(piece)
		if (P.pixel_x || P.pixel_y)
			P.pixel_w += P.pixel_x
			P.pixel_z += P.pixel_y
			P.pixel_x = 0
			P.pixel_y = 0
		. += P

/// Returns the flat screen-quarter placement laying a buckled bed-sleeper along bed.dir.
/datum/free_view/proc/bed_lying_place(atom/bed)
	var/way = bed.dir & (bed.dir - 1) ? bed.dir & (NORTH | SOUTH) : bed.dir
	var/a = 1
	var/b = 0
	var/d = 0
	var/e = 1
	switch (way)
		if (NORTH)
			a = -1
			b = 0
			d = 0
			e = -1
		if (EAST)
			a = 0
			b = -1
			d = 1
			e = 0
		if (WEST)
			a = 0
			b = 1
			d = -1
			e = 0
	switch (quarter)
		if (90)
			return list(0, 0, -d, -e, a, b)
		if (180)
			return list(0, 0, -a, -b, -d, -e)
		if (270)
			return list(0, 0, d, e, -a, -b)
	return list(0, 0, a, b, d, e)

/// Returns TRUE when creature M currently renders through a between-quarter limb atom.
/datum/free_view/proc/creature_is_between_limb(mob/M)
	var/ps = person_sources[M]
#ifdef CORE_HAS_LIMBS
	if (istype(ps, /obj/effect/limb_still) || istype(ps, /obj/effect/limb_between))
		return TRUE
#endif
	return istext(ps) && (findtext(ps, "*limb-still-") == 1 || findtext(ps, "*limb-between-") == 1)

/// Orients creature image I upright, or flat along the mattress when buckled on a bed.
/datum/free_view/proc/run_creature(mob/M, image/I, list/angles, each, list/sets)
	var/atom/bed = owner.view_squash != 1 ? fv_bed_lying(M) : null
	if (bed && creature_is_between_limb(M))
		var/list/place = bed_lying_place(bed)
		var/up = lift_of(M) - TILT_FOOT + 1
		var/list/mats = list()
		for (var/k = 1 to angles.len)
			mats += tilt_face_matrix(place, angles[k], owner.view_squash, up, 0)
		run_shown(I, mats, angles, each)
		return
	var/list/middle = creature_middle(I)
	run_upright(I, angles, each, middle ? middle[2] : 0, fv_stood_person(M), sets, lift_of(M), aside = middle ? middle[1] : 0)

/// Returns how far right of and above the middle of its tile the middle of creature image I is, as list(right, up), or null
/// for one that fits its tile. The image has no icon of its own, only what is drawn on it, which is as big as the creature's icon.
/datum/free_view/proc/creature_middle(image/I)
	var/atom/A = I.loc
	if (I.icon || !(I.pixel_w || I.pixel_z) || !istype(A) || !A.icon)
		return null
	var/list/size = free_view_icon_size(A.icon)
	return list(I.pixel_w + (size[1] - 32) / 2, I.pixel_z + (size[2] - 32) / 2)

/// Returns this player's live image of mob M, upright and depth-ordered on their turned screen.
/datum/free_view/proc/creature_picture(mob/M)
	var/image/I = creatures[M]
	var/run = !I
	var/stepping = FALSE
	if (!I)
		I = M.creature_depth_picture(map_turn_angle2dir(quarter))
		I.render_source = null
		if (!fv_atom_climbing(M) && moves_with_storey(M, M.loc, 1))
			fade_in(I)
		I.appearance_flags = (I.appearance_flags | PIXEL_SCALE) & ~KEEP_TOGETHER
		if (owner.view_squash != 1)
			I.color = creature_light(M)
		creatures[M] = I
		person_sources -= M
	else if (owner.view_squash != 1 && lifts[M] != lift_of(M))
		// Whoever has just stepped is drawn on the way there at the end of the tick, and goes up or down on that way (straight_shift()).
		if (straight && straight_at[M] && free_view_moved && free_view_moved[M] && !fv_atom_climbing(M))
			stepping = TRUE
		else
			run = TRUE
	var/was_between_bed = owner.view_squash != 1 && fv_bed_lying(M) && creature_is_between_limb(M)
	if (!person_busy || !person_sources[M])
		aim_person(M, I, null, null, null, null, FALSE)
	var/now_between_bed = owner.view_squash != 1 && fv_bed_lying(M) && creature_is_between_limb(M)
	if (now_between_bed != was_between_bed)
		run = TRUE
	var/list/soff = owner.view_squash == 1 ? null : fv_seat_offset(M)
	var/want_px = soff ? soff[1] : 0
	var/want_py = soff ? soff[2] : 0
	if (owner.view_squash != 1)
		want_py -= fv_seat_pixel_y(M)
	var/list/centred = fv_mob_centred(M)
	var/want_pw = 0
	var/want_pz = 0
	if (centred)
		// These pixels lead from the tile to the corner of a wide picture, which is upright from every side: they go along the screen, not along the map.
		want_pw = centred[1]
		want_pz = centred[2]
		want_px -= want_pw
		want_py -= want_pz
	if (I.pixel_x != want_px || I.pixel_y != want_py || I.pixel_w != want_pw || I.pixel_z != want_pz)
		I.pixel_x = want_px
		I.pixel_y = want_py
		I.pixel_w = want_pw
		I.pixel_z = want_pz
		run = TRUE
	if (!straight_at[M])
		straight_at[M] = free_view_place(M)
	var/raised = owner.view_squash != 1 && !fv_under_vehicle_roof(M)
	var/on = raised ? tilt_plane : M.plane
	if (I.plane != on)
		I.plane = on
		run = TRUE
	var/want
	if (raised)
		want = tilt_layer(M, fv_storey_of(M), TILT_CREATURES)
	else
		if (depth_trig_for != depth_bearing)
			depth_trig_for = depth_bearing
			depth_sin = sin(depth_bearing)
			depth_cos = cos(depth_bearing)
		want = creature_depth_layer_at(M, depth_of(M) * (FREE_VIEW_DEPTH_TILES - 1)) + order_inside(M, depth_sin, depth_cos)
	if (raised ? abs(I.layer - want) > TILT_PART / 10 && !(climb_ends && climb_ends[I]) : I.layer != want)
		I.layer = want
		if (raised && order_leg && world.time < turn_start + turn_time)
			run = TRUE
	if (run || !stepping)
		lifts[M] = lift_of(M)
	if (run)
		var/list/angles = leg_angles()
		run_creature(M, I, angles, leg_each(angles), list())
	return I

// ---------------------------------------------------------------------------
// Client entry helpers (prefixed free_view_ to avoid colliding with game verbs)

/// Returns the bearing at the top of this client's screen in degrees clockwise from north.
/client/proc/free_view_angle()
	if (free_view)
		return free_view.bearing_now()
	return map_turn_angle_norm(map_turn_dir2angle(dir))

/// Returns TRUE while this client's view is turned off north or tilted.
/client/proc/free_view_turned()
	return free_view || dir != NORTH

/// Returns this client's /datum/free_view, creating it via core_hooks().free_view_new_view() if allowed.
/client/proc/free_view_get()
	if (!mob || !isturf(map_turn_atom_turf(eye)))
		return null
	if (!free_view)
		var/datum/free_view/V = core_hooks().free_view_new_view(src)
		if (!V)
			return null
		if (!V.fv_allowed())
			qdel(V)
			return null
		free_view = V
	return free_view

/// Starts or stops holding a continuous turn: way 1 clockwise, -1 anticlockwise, 0 stop.
/// When way is 0 and released is non-zero, stops only if the active hold matches released.
/client/proc/free_view_hold(way, released = 0)
	if (!way)
		if (free_view && free_view.held && (!released || free_view.held == released))
			free_view.stop()
		return
	var/datum/free_view/V = free_view_get()
	if (!V)
		return
	if (V.held == way && (V.leg_timer || V.leg_running()))
		V.held_until = world.time + FREE_VIEW_HOLD_MAX
		return
	V.held = way
	V.own_turn = TRUE
	V.held_until = world.time + FREE_VIEW_HOLD_MAX
	V.turn_by(way * 180)

/// Squares the view to the nearest quarter, or north if already square.
/client/proc/free_view_square()
	if (!free_view)
		return
	var/bow = free_view.follow ? free_view.fv_follow_bearing() : null
	var/up = bow || 0
	var/now = free_view.bearing_now() - up
	var/nearest = free_view_quarter(now)
	free_view.held = 0
	free_view.own_turn = TRUE
	var/square = abs(map_turn_fold(now - nearest)) < 0.5
	free_view.turn_to(up + (square && (!isnull(bow) || free_view.fv_north_known()) ? 0 : nearest))

#undef FREE_VIEW_RATE
#undef FREE_VIEW_PIECE
#undef FREE_VIEW_STRAIGHT_PIECE
#undef FREE_VIEW_FILM_PIECE
#undef FREE_VIEW_LOOK
#undef FREE_VIEW_JUMP
#undef FREE_VIEW_LATE
#undef FREE_VIEW_LATE_BUSY
#undef FREE_VIEW_LATE_WAIT
#undef FREE_VIEW_COAST
#undef FREE_VIEW_HOLD_MAX
#undef FREE_VIEW_DEPTH
#undef FREE_VIEW_LYING_MAX
#undef FREE_VIEW_REORDER
#undef FREE_VIEW_DRIFT
#undef FREE_VIEW_DEPTH_TILES
#undef FREE_VIEW_AHEAD
#ifdef _FV_UNDEF_PROC_REF
#undef PROC_REF
#undef _FV_UNDEF_PROC_REF
#endif
