// Side view: a cutaway picture of storeys (and stacked z-levels) seen from the side, for ships,
// submarines and tall buildings. A prototype: nothing runs until a game makes a /datum/side_view.
//
// The picture is a slice through the map. Columns run across the way it looks, rows are the
// storeys, and each cell is filled from the cut plane backwards: whatever stands there, then the
// tile behind, a little darker each time, until a wall closes it. Everything nearer than the cut
// is left out, so moving the cut (`cut`) walks through a hull from side to side.
//
// Icons are drawn from above, so nothing here is a true side view. People and most machines are
// drawn upright and read well; facings are turned to the camera, so a person walking along a hull
// shows in profile. Floors are squashed into a slab and walls stretched to the ceiling. Ladders
// and stairs are drawn from scratch, running from one floor to the next. A game with a proper
// side icon for something returns it from side_look().
//
// Nothing is put in vis_contents: the picture is a list of appearance copies in one screen
// object's overlays. It ignores line of sight, so the game decides who may have one.
// See docs/side-view.md.

#define SIDE_VIEW_TILE 32 // pixels to a tile
#define SIDE_VIEW_LANE 10 // layers kept for each lane, so a nearer lane always draws over a farther one

/datum/side_view
	/// What the picture is centred on: a turf, or something that moves. Let go of when it is destroyed.
	var/tmp/atom/focus = null
	/// The way the camera looks: NORTH, SOUTH, EAST or WEST.
	var/look = NORTH
	/// Tiles shown left and right of the focus.
	var/left = 7
	var/right = 7
	/// Storeys shown under and over the focus's own.
	var/below = 1
	var/above = 1
	/// Where the picture is cut: tiles past the focus the way it looks (negative: nearer).
	var/cut = 0
	/// Tiles seen behind the cut where no wall closes the view.
	var/depth = 4
	/// Pixels from one floor to the next, and how many of them are the floor's slab.
	var/storey_height = 40
	var/slab = 6
	/// The most things copied into one picture.
	var/cap = 600
	/// Things more invisible than this are left out.
	var/see_invisible = 0
	/// What shows where there is nothing, and how black each lane behind the cut gets (of 255).
	var/backdrop = "#10181c"
	var/lane_shade = 45
	var/fluid_colour = "#2f6f9f"
	var/ladder_colour = "#c4c8cc"
	var/stairs_colour = "#b08a5c"

	var/tmp/icon/blank = null // a white tile, made from the first icon drawn
	var/tmp/list/widths = null // icon -> its width in pixels
	var/tmp/list/climbs = null // "ladder", "stairs[facing]" -> its picture, one storey tall
	var/tmp/copied = 0

/datum/side_view/New(atom/focus, look = NORTH)
	..()
	SET_WEAK(focus, focus)
	src.look = look

/datum/side_view/Destroy()
	SET_WEAK(focus, null)
	blank = null
	widths = null
	climbs = null
	return ..()

// ---------------------------------------------------------------------------
// What a game may answer

/// How A is drawn: SIDE_VIEW_HIDE, _FLOOR, _WALL, _STAND, _LADDER or _STAIRS.
/datum/side_view/proc/kind_of(atom/A)
	if (A.invisibility > see_invisible)
		return SIDE_VIEW_HIDE
	if (isturf(A))
		return A.density ? SIDE_VIEW_WALL : SIDE_VIEW_FLOOR
	if (core_hooks().storey_connector(A))
		return SIDE_VIEW_LADDER
	if (!ismob(A) && A.density && A.opacity)
		return SIDE_VIEW_WALL
	return SIDE_VIEW_STAND

/// A side icon for A as an appearance, facing the way it looks in the picture (NORTH: away from
/// the camera, EAST: right), or null to draw A as the map does.
/datum/side_view/proc/side_look(atom/A, facing)
	return null

/// How many storeys ladder or stairs A climbs from the floor it stands on: negative for a hatch that
/// leads down, 0 when its other end is a thing of its own that is drawn already.
/datum/side_view/proc/climb_rise(atom/A)
	return 1

/// How much of the room at storey of T is under water or another fluid, 0 to 1.
/datum/side_view/proc/fluid_share(turf/T, storey)
	return 0

/// How black (0 to 255) storey of T is drawn for want of light.
/datum/side_view/proc/darkness(turf/T, storey)
	return 0

// ---------------------------------------------------------------------------
// Geometry

/// The picture's width in pixels.
/datum/side_view/proc/width()
	return (left + right + 1) * SIDE_VIEW_TILE

/// The picture's height in pixels.
/datum/side_view/proc/height()
	return (below + above + 1) * storey_height

/// The direction that is right in the picture.
/datum/side_view/proc/right_dir()
	return turn(look, -90)

/// A map direction as the camera sees it: NORTH faces away from it, EAST right.
/datum/side_view/proc/facing(direction)
	switch (look)
		if (EAST)
			return turn(direction, 90)
		if (SOUTH)
			return turn(direction, 180)
		if (WEST)
			return turn(direction, -90)
	return direction

/// How far map offset (x, y) goes the way direction points.
/datum/side_view/proc/along(x, y, direction)
	switch (direction)
		if (NORTH)
			return y
		if (SOUTH)
			return -y
		if (EAST)
			return x
	return -x

/// The turf column tiles right of the focus and lane tiles behind the cut on level z, or null.
/datum/side_view/proc/turf_at(turf/centre, column, lane, z)
	var/r = right_dir()
	var/back = cut + lane
	var/x = centre.x + column * along(1, 0, r) + back * along(1, 0, look)
	var/y = centre.y + column * along(0, 1, r) + back * along(0, 1, look)
	if (x < 1 || y < 1 || x > world.maxx || y > world.maxy)
		return null
	return locate(x, y, z)

/// The rows of the picture, lowest first, as places in the focus's column; null for a row past the
/// top or bottom of the world.
/datum/side_view/proc/rows()
	. = new /list(below + above + 1)
	var/datum/place/here = place_of(focus)
	if (!here)
		return
	.[below + 1] = here
	var/datum/place/P = here
	for (var/i in 1 to below)
		P = place_below(P.turf, P.storey)
		if (!P)
			break
		.[below + 1 - i] = P
	P = here
	for (var/i in 1 to above)
		P = place_above(P.turf, P.storey)
		if (!P)
			break
		.[below + 1 + i] = P

// ---------------------------------------------------------------------------
// The picture

/// The picture as a list of appearances, placed from its bottom left corner.
/datum/side_view/proc/picture()
	. = list()
	copied = 0
	var/first = !blank
	var/turf/centre = turf_of(focus)
	if (!centre)
		return
	var/list/floors = rows()
	var/slide = 0
	if (ismovable(focus))
		var/atom/movable/F = focus
		slide = along(F.step_x, F.step_y, right_dir())
	for (var/row in 1 to floors.len)
		var/datum/place/P = floors[row]
		if (!P)
			continue
		var/y = (row - 1) * storey_height
		for (var/column in -left to right)
			draw_cell(., centre, column, P, (column + left) * SIDE_VIEW_TILE - slide, y)
	// Boxes drawn before the first icon gave the white tile are missing: draw it all again, once.
	if (first && blank)
		return picture()
	// One veil over the whole picture for each lane behind the cut.
	if (lane_shade && blank)
		for (var/lane in 1 to depth)
			. += rect(0, 0, width(), height(), "#000000", lane_shade, (depth - lane) * SIDE_VIEW_LANE + 9)

/// Adds one cell to L: the storey of place P in column, from the cut back to the first wall.
/datum/side_view/proc/draw_cell(list/L, turf/centre, column, datum/place/P, x, y)
	var/storey = P.storey
	for (var/lane in 0 to depth)
		var/turf/T = turf_at(centre, column, lane, P.turf.z)
		if (!T)
			return
		var/base = (depth - lane) * SIDE_VIEW_LANE
		var/closed = FALSE
		for (var/atom/A in cell_things(T, storey))
			var/kind = kind_of(A)
			if (!kind)
				continue
			if (copied >= cap)
				return
			if (draw_thing(L, A, kind, x, y, base) && kind == SIDE_VIEW_WALL)
				closed = TRUE
		if (!lane)
			if (closed)
				// Cut through: darker than a wall seen from inside.
				if (blank)
					L += rect(x, y, SIDE_VIEW_TILE, storey_height, "#000000", 120, base + 6)
			else
				draw_air(L, T, storey, x, y, base)
		if (closed)
			return

/// The turf (on the ground storey) and movables of storey on T.
/datum/side_view/proc/cell_things(turf/T, storey)
	. = list()
	if (!storey)
		. += T
	for (var/atom/movable/A in storey_contents_at(T, storey))
		// A tile also lists things that only overlap it.
		if (A.loc == T)
			. += A

/// Adds the water and the dark of the room at storey of T.
/datum/side_view/proc/draw_air(list/L, turf/T, storey, x, y, base)
	if (!blank)
		return
	var/room = storey_height - slab
	var/share = min(1, max(0, fluid_share(T, storey)))
	if (share)
		L += rect(x, y + slab, SIDE_VIEW_TILE, max(1, round(room * share, 1)), fluid_colour, 120, base + 7)
	var/dark = darkness(T, storey)
	if (dark)
		L += rect(x, y, SIDE_VIEW_TILE, storey_height, "#000000", dark, base + 8)

/// Adds a copy of A to L, on the floor at x, y. Returns TRUE when it drew something.
/datum/side_view/proc/draw_thing(list/L, atom/A, kind, x, y, base)
	var/facing = facing(A.dir)
	var/own = side_look(A, facing)
	var/mutable_appearance/M = new(own || A)
	if (!M.icon && !length(M.overlays))
		return FALSE
	if (!blank)
		make_blank(M.icon, M.icon_state)
	if (!own && (kind == SIDE_VIEW_LADDER || kind == SIDE_VIEW_STAIRS))
		return draw_climb(L, A, kind, facing, x, y, base)
	// An overlay forgets a direction set on its appearance; only one given to image() is kept.
	if (!own)
		M = new(image(M, dir = kind == SIDE_VIEW_STAND ? facing : A.dir))
	copied++
	// The ground goes under anything laid on it, whatever planes the game keeps them on.
	var/sort = isturf(A) ? 0 : min(0.99, max(0, M.layer) / 100)
	M.plane = FLOAT_PLANE
	M.invisibility = 0
	M.blend_mode = BLEND_INSET_OVERLAY
	// Clothes and held things carry layers of their own: keep them inside this copy.
	M.appearance_flags = (M.appearance_flags | KEEP_TOGETHER) & ~KEEP_APART
	switch (kind)
		if (SIDE_VIEW_FLOOR)
			M.layer = base + 1 + sort
			flatten(M, x, y, slab)
		if (SIDE_VIEW_WALL)
			M.layer = base + 2 + sort
			flatten(M, x, y, storey_height)
		else
			M.layer = base + 4 + sort
			if (!own)
				turn_offsets(M)
			if (ismovable(A))
				var/atom/movable/AM = A
				x += along(AM.step_x, AM.step_y, right_dir())
			M.pixel_x += x
			M.pixel_y += y + slab
	L += M
	return TRUE

/// Adds ladder or stairs A to L, from the floor at x, y to the one it leads to. Returns TRUE when it drew something.
/datum/side_view/proc/draw_climb(list/L, atom/A, kind, facing, x, y, base)
	var/rise = climb_rise(A)
	if (!rise || !blank)
		return FALSE
	copied++
	for (var/i in min(0, rise) to max(0, rise) - 1)
		var/mutable_appearance/M = new
		M.icon = climb_picture(kind, facing)
		M.color = kind == SIDE_VIEW_STAIRS ? stairs_colour : ladder_colour
		// Over the slab it passes through, behind whoever stands by it.
		M.layer = base + 3
		M.plane = FLOAT_PLANE
		M.blend_mode = BLEND_INSET_OVERLAY
		M.pixel_x = x
		M.pixel_y = y + slab + i * storey_height
		L += M
	return TRUE

/// A ladder, or stairs that climb the way facing points in the picture, one storey tall in shades of white.
/datum/side_view/proc/climb_picture(kind, facing)
	var/sideways = facing & (EAST|WEST)
	var/key = kind == SIDE_VIEW_LADDER ? "ladder" : "stairs[sideways]"
	if (climbs?[key])
		return climbs[key]
	var/icon/I = icon(blank)
	I.Scale(SIDE_VIEW_TILE, storey_height)
	I.DrawBox(null, 1, 1, SIDE_VIEW_TILE, storey_height)
	if (kind == SIDE_VIEW_LADDER)
		for (var/rung = 4, rung <= storey_height, rung += 6)
			I.DrawBox("#d0d0d0", 11, rung, 22, rung + 1)
		I.DrawBox("#ffffff", 9, 1, 10, storey_height)
		I.DrawBox("#a0a0a0", 23, 1, 24, storey_height)
	else
		var/steps = 8
		for (var/i in 1 to steps)
			var/top = round(storey_height * i / steps)
			var/under = round(storey_height * (i - 1) / steps)
			if (!sideways)
				// Seen end on: one step above the other.
				I.DrawBox("#909090", 3, under + 1, 30, top)
				I.DrawBox("#ffffff", 3, top - 1, 30, top)
				continue
			var/wide = SIDE_VIEW_TILE / steps
			var/from = (sideways == EAST ? i - 1 : steps - i) * wide + 1
			I.DrawBox("#808080", from, max(1, under - 5), from + wide - 1, top)
			I.DrawBox("#ffffff", from, top - 1, from + wide - 1, top)
	LAZYSET(climbs, key, I)
	return I

/// Squeezes or stretches tile picture M to tall pixels with its bottom left corner at x, y.
/datum/side_view/proc/flatten(mutable_appearance/M, x, y, tall)
	M.pixel_x = 0
	M.pixel_y = 0
	M.transform = matrix(1, 0, x, 0, tall / SIDE_VIEW_TILE, y + (tall - SIDE_VIEW_TILE) / 2)

/// Turns M's offsets to the camera: a lamp set out towards the wall behind it hangs up that wall.
/datum/side_view/proc/turn_offsets(mutable_appearance/M)
	if (look == NORTH || (!M.pixel_x && !M.pixel_y))
		return
	// A wide icon's offset only centres it on its tile.
	if (icon_width(M.icon) > SIDE_VIEW_TILE)
		return
	var/x = M.pixel_x
	var/y = M.pixel_y
	M.pixel_x = along(x, y, right_dir())
	M.pixel_y = along(x, y, look)

/datum/side_view/proc/icon_width(icon)
	if (!icon)
		return 0
	if (isnull(widths?[icon]))
		var/icon/I = icon(icon)
		LAZYSET(widths, icon, I.Width())
	return widths[icon]

// The core ships no icons (a game's build could not find them by path), so the white tile is
// painted over one the game already has.
/datum/side_view/proc/make_blank(source, state)
	if (!source)
		return
	var/icon/I = icon(source, state, SOUTH, 1)
	if (!I.Width())
		return
	I.Scale(SIDE_VIEW_TILE, SIDE_VIEW_TILE)
	I.DrawBox("#ffffff", 1, 1, SIDE_VIEW_TILE, SIDE_VIEW_TILE)
	blank = I

/// A plain box for the picture.
/datum/side_view/proc/rect(x, y, wide, tall, colour, alpha, layer)
	var/mutable_appearance/M = new
	M.icon = blank
	M.color = colour
	M.alpha = alpha
	M.layer = layer
	M.plane = FLOAT_PLANE
	M.blend_mode = BLEND_INSET_OVERLAY
	M.transform = matrix(wide / SIDE_VIEW_TILE, 0, x + (wide - SIDE_VIEW_TILE) / 2, 0, tall / SIDE_VIEW_TILE, y + (tall - SIDE_VIEW_TILE) / 2)
	return M

/// The picture's empty background at its full size, or null before anything was drawn.
/datum/side_view/proc/tube()
	if (!blank)
		return null
	var/icon/I = icon(blank)
	I.Scale(width(), height())
	I.DrawBox(backdrop, 1, 1, width(), height())
	return I

// ---------------------------------------------------------------------------
// One player's side view

/// The screen object that holds the picture.
/atom/movable/side_view_screen
	name = "side view"
	appearance_flags = KEEP_TOGETHER
	mouse_opacity = 0
	layer = 20

/datum/side_view_camera
	var/tmp/mob/viewer = null
	var/datum/side_view/view = null
	var/tmp/atom/movable/side_view_screen/screen = null // owned
	/// Deciseconds between pictures.
	var/refresh = 5
	var/tmp/client/shown_to = null
	var/tmp/timer = null

/// Shows view to M at screen_loc until close(). The camera owns view from here on.
/datum/side_view_camera/New(mob/M, datum/side_view/view, screen_loc = "CENTER,CENTER")
	..()
	if (!M || !view)
		return
	SET_WEAK(viewer, M)
	src.view = view
	screen = new
	screen.screen_loc = screen_loc
	tick()
	if (!QDELETED(src))
		timer = addtimer(CALLBACK(src, PROC_REF(tick)), refresh, TIMER_LOOP | TIMER_STOPPABLE)

/datum/side_view_camera/Destroy()
	if (timer)
		deltimer(timer)
		timer = null
	if (shown_to)
		shown_to.screen -= screen
		shown_to = null
	if (view)
		qdel(view)
		view = null
	if (screen)
		qdel(screen)
		screen = null
	SET_WEAK(viewer, null)
	return ..()

/// TRUE while the viewer may keep the picture. Games add where they must stand and what they must hold.
/datum/side_view_camera/proc/usable()
	return viewer && !QDELETED(viewer) && viewer.client

/// Draws the next picture, or closes the view when the viewer can no longer watch.
/datum/side_view_camera/proc/tick()
	if (QDELETED(src))
		return
	if (!usable() || !turf_of(view.focus))
		close()
		return
	if (shown_to != viewer.client)
		if (shown_to)
			shown_to.screen -= screen
		shown_to = viewer.client
		if (shown_to)
			shown_to.screen += screen
	draw()

/// Puts the current picture on the screen object.
/datum/side_view_camera/proc/draw()
	var/list/picture = view.picture()
	if (!screen.icon)
		screen.icon = view.tube()
	screen.overlays = picture

/// Moves the cut steps tiles further from the camera (negative: nearer), at most reach either way.
/datum/side_view_camera/proc/move_cut(steps, reach = 10)
	view.cut = min(reach, max(-reach, view.cut + steps))
	draw()

/// Looks from the other side; the cut stays where it is.
/datum/side_view_camera/proc/turn_about()
	view.look = turn(view.look, 180)
	view.cut = -view.cut
	draw()

/datum/side_view_camera/proc/close()
	qdel(src)

#undef SIDE_VIEW_TILE
#undef SIDE_VIEW_LANE
