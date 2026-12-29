// Viewport map rotation, grown diagonal views, zoom locking, HUD edge shifting,
// plane-master animation, and turned-map click remapping.
//
// Game-neutral foundation extracted from Civ13's orbit_map_turn.dm. Games subtype
// /datum/map_turn to plug in their own plane-master list (flat HUD masters or tg
// RENDER_PLANE_GAME relay masters), viewport wrapper (bare client.view or tg
// client.view_size /datum/view_data), and HUD layout callbacks.
//
// Selective-include safe: relies only on BYOND built-ins, addtimer/deltimer/CALLBACK,
// QDELETED, and /datum/core_hooks (zero hard dependency on core_base.dme,
// core_timers.dme, /obj/screen, global clients, or game plane constants).

#define CORE_HAS_MAP_TURN 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#define _MAP_TURN_UNDEF_PROC_REF 1
#endif
#ifndef GLOBAL_PROC_REF
#define GLOBAL_PROC_REF(X) (/proc/##X)
#define _MAP_TURN_UNDEF_GLOBAL_PROC_REF 1
#endif

#ifndef MAP_TURN_TILE
#define MAP_TURN_TILE 32
#define MAP_TURN_SPLIT 90
#define MAP_TURN_BLEND 15
#define MAP_TURN_VIEW_MAX 49
#define MAP_TURN_VIEW_TILT_MAX 59
#define MAP_TURN_SPARE 3
#define MAP_TURN_SWEEP 2
#define MAP_TURN_SETTLE 1
#endif

// ---------------------------------------------------------------------------
// Core hooks for shared 2.5D / map-turn engine defaults

/// Returns the 32x32 helper icon with states "", "white", "light", and "ramp"
/// (core/icons/free_view_tiles.dmi), or null to fall back to lazy runtime icons.
/// Games mounting civ13-core as a submodule define CORE_FREE_VIEW_TILES_ICON or
/// override this hook with their submodule icon path.
/datum/core_hooks/proc/free_view_tiles_icon()
#ifdef CORE_FREE_VIEW_TILES_ICON
	return CORE_FREE_VIEW_TILES_ICON
#else
	return null
#endif

/// Primary world gameplay plane number (e.g. GAME_PLANE).
/datum/core_hooks/proc/free_view_game_plane()
	return 0

/// Lowest HUD plane number; planes at or above this never rotate with the world.
/datum/core_hooks/proc/free_view_hud_plane()
	return 20

/// Plane number for 2.5D raised walls, floors, furniture, and standing pictures.
/datum/core_hooks/proc/free_view_tilt_plane()
	return 0

/// Plane number for 2.5D terrain height displacement (hills), when enabled.
/datum/core_hooks/proc/free_view_hill_plane()
	return -21

/// Called right after map_turn_zoom_back() actually releases zoom=0 on client C (e.g. to refit viewport).
/datum/core_hooks/proc/map_turn_on_zoom_released(client/C)
	return

// ---------------------------------------------------------------------------
// Client vars (opt-out if the game declares them elsewhere)

#ifndef CORE_MAP_TURN_EXTERNAL_CLIENT_VARS
/client/var/tmp/datum/map_turn/map_turn = null
/client/var/tmp/datum/map_turn/map_turn_made = null
/client/var/tmp/view_shown = null
/client/var/tmp/view_zoom_held = FALSE
/client/var/tmp/view_squash = 1
#endif

/// Fallback plane master created for any turned world plane that has no game master.
/// Subtypes /atom/movable (not /obj/screen) for Civ13 and tgstation compatibility.
/atom/movable/map_turn_plane
	icon = null
	screen_loc = "CENTER"
	layer = 0
	mouse_opacity = 1
	appearance_flags = PLANE_MASTER

// ---------------------------------------------------------------------------
// Pure geometry, view sizing, screen-loc shifting, and click math

/// Strips leading and trailing ASCII spaces and tabs without relying on game trim().
/proc/map_turn_trim(text)
	if (!istext(text))
		return ""
	var/len = length(text)
	var/s = 1
	while (s <= len)
		var/c = text2ascii(text, s)
		if (c != 32 && c != 9)
			break
		s++
	var/e = len
	while (e >= s)
		var/c = text2ascii(text, e)
		if (c != 32 && c != 9)
			break
		e--
	return s <= e ? copytext(text, s, e + 1) : ""

/// Returns -1, 0, or 1 for the sign of x.
/proc/map_turn_sign(x)
	return x > 0 ? 1 : (x < 0 ? -1 : 0)

/// Normalizes angle to 0 through 360 degrees (exclusive of 360).
/proc/map_turn_angle_norm(angle)
	return ((angle %% 360) + 360) %% 360

/// Folds angle to -179 through 180 degrees clockwise.
/proc/map_turn_fold(angle)
	var/a = map_turn_angle_norm(angle)
	return a > 180 ? a - 360 : a

/// Converts a cardinal BYOND dir (NORTH/EAST/SOUTH/WEST) to clockwise degrees from north.
/proc/map_turn_dir2angle(d)
	switch (d)
		if (EAST)
			return 90
		if (SOUTH)
			return 180
		if (WEST)
			return 270
	return 0

/// Converts a bearing in degrees clockwise from north to the nearest cardinal BYOND dir.
/proc/map_turn_angle2dir(angle)
	switch (map_turn_quarter(angle))
		if (90)
			return EAST
		if (180)
			return SOUTH
		if (270)
			return WEST
	return NORTH

/// Returns the nearest quarter bearing (0, 90, 180, or 270) for bearing.
/proc/map_turn_quarter(bearing)
	return (round(map_turn_angle_norm(bearing) / 90 + 0.5) % 4) * 90

/// Walks loc to the enclosing /turf of A, or null. Works without game get_turf().
/proc/map_turn_atom_turf(atom/A)
	while (A && !isturf(A))
		A = A.loc
	return isturf(A) ? A : null

/// Parses a BYOND client.view value (integer radius or "WxH" string) into list(w, h) tiles.
/proc/map_turn_view_size(view)
	if (isnum(view))
		var/side = view * 2 + 1
		return list(side, side)
	if (istext(view))
		var/x_pos = findtext(view, "x")
		if (x_pos)
			var/w = text2num(copytext(view, 1, x_pos))
			var/h = text2num(copytext(view, x_pos + 1))
			if (isnum(w) && isnum(h) && w > 0 && h > 0)
				return list(w, h)
		var/r = text2num(view)
		if (isnum(r) && r >= 0)
			var/s = r * 2 + 1
			return list(s, s)
	return list(15, 15)

/// Returns TRUE when views a and b represent the same tile dimensions (e.g. 7 and "15x15").
/proc/map_turn_same_view(a, b)
	if (isnull(a) || isnull(b))
		return FALSE
	var/list/A = map_turn_view_size(a)
	var/list/B = map_turn_view_size(b)
	return A[1] == B[1] && A[2] == B[2]

/// Returns the transform of a plane turned angle degrees clockwise about (pivot_x, pivot_y)
/// pixels from the middle of the view, leaving that pivot at (back_x, back_y) from the middle.
/proc/map_turn_matrix(angle, pivot_x = 0, pivot_y = 0, back_x = 0, back_y = 0)
	var/matrix/M = matrix()
	if (pivot_x || pivot_y)
		M.Translate(-pivot_x, -pivot_y)
	if (angle)
		M.Turn(angle)
	if (back_x || back_y)
		M.Translate(back_x, back_y)
	return M

/// Returns how much of a pivot offset blends in at angle (0 at square, 1 from blend_deg).
/proc/map_turn_blend(angle, blend_deg = MAP_TURN_BLEND)
	return blend_deg > 0 ? min(1, abs(map_turn_fold(angle)) / blend_deg) : 1

/// Returns the pivot shift share at angle. A turn that leaves its pivot in place uses 1.
/proc/map_turn_share(angle, at_x, at_y, to_x, to_y, blend_deg = MAP_TURN_BLEND)
	if (at_x == to_x && at_y == to_y)
		return 1
	return map_turn_blend(angle, blend_deg)

/// Returns the grown view ("WxH") covering view (and optional pane tiles) at any turn and squash,
/// preserving odd/even parity on each axis so the center tile stays centered, or null if past max.
/// When clamp_max is TRUE, clamps oversized dimensions down to the cap instead of returning null.
/proc/map_turn_grown_view(view, list/pane = null, squash = 1, spare = MAP_TURN_SPARE, max_flat = MAP_TURN_VIEW_MAX, max_tilt = MAP_TURN_VIEW_TILT_MAX, clamp_max = FALSE)
	var/list/V = map_turn_view_size(view)
	var/w = V[1]
	var/h = V[2]
	if (islist(pane) && pane.len == 2 && isnum(pane[1]) && isnum(pane[2]))
		w = max(w, pane[1])
		h = max(h, pane[2])
	h /= squash
	var/need = sqrt(w * w + h * h) + spare
	var/list/out = list()
	for (var/i in 1 to 2)
		var/n = -round(-need)
		if ((n - V[i]) % 2)
			n++
		out += n
	var/cap = (squash == 1 ? max_flat : max_tilt)
	if (max(out[1], out[2]) > cap)
		if (!clamp_max)
			return null
		for (var/i in 1 to 2)
			if (out[i] > cap)
				var/n = cap
				if ((n - V[i]) % 2)
					n--
				out[i] = max(V[i], n)
		if (out[1] <= V[1] && out[2] <= V[2])
			return null
	return "[out[1]]x[out[2]]"

/// Returns the pixels added on each side by a grown view, as list(pad_x, pad_y).
/proc/map_turn_pad(view, grown)
	var/list/V = map_turn_view_size(view)
	var/list/G = map_turn_view_size(grown)
	return list((G[1] - V[1]) * MAP_TURN_TILE / 2, (G[2] - V[2]) * MAP_TURN_TILE / 2)

/// Returns the stretch-to-fit zoom factor for view inside a map control of size ("WxH" px)
/// and drawn view-size ("WxH" px), or 0 when neither is usable.
/proc/map_turn_zoom(view, size, drawn)
	var/list/V = map_turn_view_size(view)
	var/list/D = istext(drawn) ? splittext(drawn, "x") : null
	if (D && D.len == 2)
		var/dw = text2num(D[1])
		var/dh = text2num(D[2])
		if (dw > 0 && dh > 0 && abs(dw * V[2] - dh * V[1]) <= max(V[1], V[2]))
			return dw / (V[1] * MAP_TURN_TILE)
	var/list/S = istext(size) ? splittext(size, "x") : null
	if (S && S.len == 2)
		var/w = text2num(S[1])
		var/h = text2num(S[2])
		if (w > 0 && h > 0)
			return min(w / (V[1] * MAP_TURN_TILE), h / (V[2] * MAP_TURN_TILE))
	return 0

/// Returns the tiles visible in a map pane of pixel size ("WxH") at tile_px pixels per tile.
/proc/map_turn_pane(size, tile_px)
	var/list/S = istext(size) ? splittext(size, "x") : null
	if (!S || S.len != 2 || !isnum(tile_px) || tile_px <= 0)
		return null
	var/w = text2num(S[1])
	var/h = text2num(S[2])
	if (!(w > 0 && h > 0))
		return null
	return list(w / tile_px, h / tile_px)

/// Returns TRUE when view looks like a grown square view expanded from seen.
/proc/map_turn_grown_from(view, seen)
	if (isnull(view) || isnull(seen))
		return FALSE
	var/list/G = map_turn_view_size(view)
	var/list/V = map_turn_view_size(seen)
	return G[1] > V[1] && G[2] > V[2] && abs(G[1] - G[2]) <= 1

/// Moves one screen_loc axis word ("WEST+1:8") inward from its edge by pad pixels.
/// Keeps whole tiles as tiles and encodes one tile short + 32..63 px so nothing else collides.
/proc/map_turn_loc_word(word, pad_x, pad_y)
	var/px = 0
	var/head = word
	var/colon = findtext(word, ":")
	if (colon)
		px = text2num(copytext(word, colon + 1))
		if (!isnum(px))
			return word
		head = copytext(word, 1, colon)
	head = map_turn_trim(head)
	var/anchor = null
	var/shift = 0
	if (findtextEx(head, "WEST") == 1)
		anchor = "WEST"
		shift = pad_x
	else if (findtextEx(head, "LEFT") == 1)
		anchor = "LEFT"
		shift = pad_x
	else if (findtextEx(head, "EAST") == 1)
		anchor = "EAST"
		shift = -pad_x
	else if (findtextEx(head, "RIGHT") == 1)
		anchor = "RIGHT"
		shift = -pad_x
	else if (findtextEx(head, "SOUTH") == 1)
		anchor = "SOUTH"
		shift = pad_y
	else if (findtextEx(head, "BOTTOM") == 1)
		anchor = "BOTTOM"
		shift = pad_y
	else if (findtextEx(head, "NORTH") == 1)
		anchor = "NORTH"
		shift = -pad_y
	else if (findtextEx(head, "TOP") == 1)
		anchor = "TOP"
		shift = -pad_y
	else
		return word
	var/tiles = 0
	var/rest = copytext(head, length(anchor) + 1)
	if (length(rest))
		var/first_char = copytext(rest, 1, 2)
		if (findtext(rest, "%") || (first_char != "+" && first_char != "-"))
			return word
		tiles = text2num(replacetext(rest, "+", ""))
		if (!isnum(tiles))
			return word
	var/total = round(tiles * MAP_TURN_TILE + px + shift, 1)
	var/whole = round(total / MAP_TURN_TILE)
	var/left = total - whole * MAP_TURN_TILE
	if (whole >= 1 || anchor == "EAST" || anchor == "RIGHT" || anchor == "NORTH" || anchor == "TOP")
		whole--
		left += MAP_TURN_TILE
	return "[anchor][whole < 0 ? "-" : "+"][abs(whole)]:[left]"

/// Shifts edge-anchored words in screen_loc loc inward by (pad_x, pad_y) pixels.
/proc/map_turn_loc_shift(loc, pad_x, pad_y)
	if (!istext(loc) || (!pad_x && !pad_y))
		return loc
	var/list/ends = splittext(loc, " to ")
	for (var/i in 1 to ends.len)
		var/list/words = splittext(ends[i], ",")
		if (words.len != 2)
			return loc
		words[1] = map_turn_loc_word(words[1], pad_x, pad_y)
		words[2] = map_turn_loc_word(words[2], pad_x, pad_y)
		ends[i] = jointext(words, ",")
	return jointext(ends, " to ")

/// Shifts purely numeric tile coordinates in screen_loc loc by (dx, dy) tiles, optionally clamped inside view.
/proc/map_turn_loc_tiles(loc, dx, dy, view = null)
	if (!istext(loc) || (!dx && !dy && isnull(view)))
		return loc
	var/list/V = isnull(view) ? null : map_turn_view_size(view)
	var/list/by = list(dx, dy)
	var/list/ends = splittext(loc, " to ")
	for (var/i in 1 to ends.len)
		var/list/words = splittext(ends[i], ",")
		if (words.len != 2)
			return loc
		for (var/n in 1 to 2)
			var/word = map_turn_trim(words[n])
			var/rest = ""
			var/colon = findtext(word, ":")
			if (colon)
				rest = copytext(word, colon)
				word = copytext(word, 1, colon)
			var/tile = text2num(word)
			if (!isnum(tile) || "[tile]" != word)
				return loc
			tile += by[n]
			if (V)
				tile = clamp(tile, 1, V[n])
			words[n] = "[tile][rest]"
		ends[i] = jointext(words, ",")
	return jointext(ends, " to ")

/// Parses BYOND click params ("screen-loc=X:px,Y:py" or "screen-loc=map:X:px,Y:py")
/// into list(screen_px_x, screen_px_y) from (1, 1) at lower-left, or null.
/proc/map_turn_parse_mouse_pixels(params)
	if (!istext(params))
		return null
	var/list/P = params2list(params)
	var/sloc = P["screen-loc"]
	if (!istext(sloc))
		return null
	var/comma = findtext(sloc, ",")
	if (!comma)
		return null
	var/xw = map_turn_trim(copytext(sloc, 1, comma))
	var/yw = map_turn_trim(copytext(sloc, comma + 1))
	var/list/xb = splittext(xw, ":")
	var/tx = null
	var/px = 16
	if (xb.len == 1)
		tx = text2num(xb[1])
	else if (xb.len >= 2)
		var/x_prev = text2num(xb[xb.len - 1])
		var/x_last = text2num(xb[xb.len])
		if (isnum(x_prev) && isnum(x_last))
			tx = x_prev
			px = x_last
		else if (isnum(x_last))
			tx = x_last
	var/list/yb = splittext(yw, ":")
	var/ty = null
	var/py = 16
	if (yb.len == 1)
		ty = text2num(yb[1])
	else if (yb.len >= 2)
		var/y_prev = text2num(yb[yb.len - 1])
		var/y_last = text2num(yb[yb.len])
		if (isnum(y_prev) && isnum(y_last))
			ty = y_prev
			py = y_last
		else if (isnum(y_last))
			ty = y_last
	if (!isnum(tx) || !isnum(px) || !isnum(ty) || !isnum(py))
		return null
	return list((tx - 1) * MAP_TURN_TILE + px, (ty - 1) * MAP_TURN_TILE + py)

/// Maps screen pixel (sx, sy) of view turned angle degrees clockwise to list(dx_tiles, dy_tiles, icon_x, icon_y) from eye.
/proc/map_turn_tile(sx, sy, view, angle = 0, cam_x = 0, cam_y = 0, pivot_x = 0, pivot_y = 0, back_x = 0, back_y = 0, squash = 1)
	var/list/V = map_turn_view_size(view)
	var/w = V[1] * MAP_TURN_TILE
	var/h = V[2] * MAP_TURN_TILE
	var/px = sx - 0.5 - w / 2 - back_x
	var/py = sy - 0.5 - h / 2 - back_y
	if (squash && squash != 1)
		py /= squash
	var/c = cos(angle)
	var/s = sin(angle)
	var/wx = px * c - py * s + pivot_x
	var/wy = px * s + py * c + pivot_y
	wx += w / 2 - round(V[1] / 2) * MAP_TURN_TILE + cam_x
	wy += h / 2 - round(V[2] / 2) * MAP_TURN_TILE + cam_y
	var/tx = round(wx / MAP_TURN_TILE)
	var/ty = round(wy / MAP_TURN_TILE)
	return list(tx, ty, clamp(round(wx - tx * MAP_TURN_TILE) + 1, 1, MAP_TURN_TILE), clamp(round(wy - ty * MAP_TURN_TILE) + 1, 1, MAP_TURN_TILE))

/// Returns TRUE when tile offset (dx, dy) from eye lies inside view.
/proc/map_turn_sent(dx, dy, view)
	var/list/V = map_turn_view_size(view)
	var/left = round(V[1] / 2)
	var/down = round(V[2] / 2)
	return dx >= -left && dx <= V[1] - left - 1 && dy >= -down && dy <= V[2] - down - 1

/// Returns the turf under screen pixel (sx, sy) for an eye on turf eye, or null if outside view.
/proc/map_turn_turf(turf/eye, sx, sy, view, angle = 0, cam_x = 0, cam_y = 0, pivot_x = 0, pivot_y = 0, back_x = 0, back_y = 0, squash = 1, quarter = 0)
	if (!isturf(eye))
		return null
	var/list/at = map_turn_tile(sx, sy, view, angle, cam_x, cam_y, pivot_x, pivot_y, back_x, back_y, squash)
	if (!map_turn_sent(at[1], at[2], view))
		return null
	var/dx = at[1]
	var/dy = at[2]
	var/wx = dx
	var/wy = dy
	switch (map_turn_angle_norm(quarter))
		if (90)
			wx = dy
			wy = -dx
		if (180)
			wx = -dx
			wy = -dy
		if (270)
			wx = -dy
			wy = dx
	return locate(eye.x + wx, eye.y + wy, eye.z)

/// Returns TRUE when object could be drawn over turf T within reach tiles (0 for turfs).
/proc/map_turn_near(atom/object, turf/T, reach = 1)
	if (!T || !object)
		return FALSE
	var/turf/at = isturf(object) ? object : object.loc
	if (!isturf(at))
		return FALSE
	var/r = isturf(object) ? 0 : reach
	return abs(at.x - T.x) <= r && abs(at.y - T.y) <= r

/// Classifies whether the client resolved object on the turned picture ("client"),
/// square picture ("flat"), both ("same"), or "neither".
/proc/map_turn_verdict(atom/object, turf/seen, turf/flat, reach = 1)
	var/on_seen = map_turn_near(object, seen, reach)
	var/on_flat = map_turn_near(object, flat, reach)
	if (on_seen && on_flat)
		return "same"
	if (on_seen)
		return "client"
	if (on_flat)
		return "flat"
	return "neither"

/// Picks the topmost clickable atom on turf T visible to viewer (including optional extra candidates).
/proc/map_turn_pick(mob/viewer, turf/T, list/extra = null)
	if (!isturf(T))
		return null
	var/atom/best = T
	var/list/things = T.contents.Copy()
	if (extra)
		things |= extra
	var/sees = viewer ? viewer.see_invisible : 0
	for (var/atom/movable/A in things)
		if (!A.mouse_opacity || !A.alpha || A.invisibility > sees)
			continue
		if (A.plane > best.plane || (A.plane == best.plane && A.layer >= best.layer))
			best = A
	return best

/// Resolves a pointer event at (sx, sy) for viewer whose eye is on turf eye.
/// Returns list("verdict", "seen", "flat", "target", "moved", "icon_x", "icon_y").
/proc/map_turn_resolve(mob/viewer, turf/eye, view, angle, clicks, cam_x, cam_y, atom/object, sx, sy, pivot_x = 0, pivot_y = 0, back_x = 0, back_y = 0, reach = 1, list/extra = null, squash = 1, quarter = 0)
	var/list/at = map_turn_tile(sx, sy, view, angle, cam_x, cam_y, pivot_x, pivot_y, back_x, back_y, squash)
	var/turf/seen = map_turn_turf(eye, sx, sy, view, angle, cam_x, cam_y, pivot_x, pivot_y, back_x, back_y, squash, quarter)
	var/turf/flat = map_turn_turf(eye, sx, sy, view, 0, cam_x, cam_y, 0, 0, 0, 0, 1, quarter)
	var/verdict = map_turn_verdict(object, seen, flat, reach)
	var/atom/target = object
	if (clicks == "server" || (clicks == "auto" && verdict == "flat"))
		target = map_turn_pick(viewer, seen, extra)
	return list("verdict" = verdict, "seen" = seen, "flat" = flat, "target" = target, "moved" = (target != object), "icon_x" = at[3], "icon_y" = at[4])

/// Releases a zoom locked by /datum/map_turn for client C after its view has shrunk.
/proc/map_turn_zoom_back(client/C, control_id = "mapwindow.map")
	if (!C || !C.view_zoom_held)
		return
	var/datum/map_turn/T = C.map_turn_made
	if (T && !QDELETED(T) && (T.zoom == "held" || T.zoom == "asking"))
		return
	C.view_zoom_held = FALSE
	winset(C, control_id, "zoom=0")
	core_hooks().map_turn_on_zoom_released(C)

// ---------------------------------------------------------------------------
// Per-client viewport map-turn controller

/datum/map_turn
	var/tmp/client/owner = null // holder
	/// Click handling mode: "auto", "client" (leave clicks untouched), or "server" (always remap).
	var/clicks = "auto"
	/// Pivot camera mode: "tile", "eye", "scroll", or "middle".
	var/centre = "tile"
	/// Whether client.view is grown to cover rotated corners.
	var/grow = TRUE
	/// Current target turn in degrees clockwise, and tween state.
	var/angle = 0
	var/angle_from = 0
	var/turn_start = 0
	var/turn_time = 0
	var/pivot_x = 0
	var/pivot_y = 0
	var/back_x = 0
	var/back_y = 0
	/// Plane key -> fallback /atom/movable/map_turn_plane created by this controller.
	var/tmp/list/own = null
	/// Plane masters currently carrying this turn's transform.
	var/tmp/list/turned = null
	/// Click resolution counts keyed by verdict ("client", "flat", "same", "neither", "moved").
	var/tmp/list/counts = null
	/// Weak references to last pressed target and reported atom for drag remapping.
	var/tmp/datum/weakref/pressed = null
	var/tmp/datum/weakref/pressed_as = null
	/// Grown view tracking.
	var/base_view = null
	var/grown_view = null
	var/pad_x = 0
	var/pad_y = 0
	/// Map control zoom state: null, "asking", "held", "fixed", or "failed".
	var/zoom = null
	var/tmp/list/pane = null
	var/tmp/list/hud_shifts = null
	var/tmp/list/hud_moved = null
	var/tmp/sweep_timer = null
	/// TRUE while the view stays grown even at angle 0 (e.g. riding a turning vehicle/pod).
	var/hold = FALSE
	var/grown_at = 0
	var/wait_time = null
	var/tmp/wait_timer = null

/datum/map_turn/New(client/C)
	..()
	owner = C
	own = list()
	turned = list()
	counts = list("client" = 0, "flat" = 0, "same" = 0, "neither" = 0, "moved" = 0)
	hud_shifts = list()
	hud_moved = list()
	if (C)
		if (C.map_turn_made && C.map_turn_made != src && !QDELETED(C.map_turn_made))
			qdel(C.map_turn_made)
		C.map_turn_made = src

/datum/map_turn/Destroy(force = FALSE)
	if (turned)
		for (var/atom/movable/P in turned)
			if (!QDELETED(P))
				animate(P, transform = unturned_matrix(P), time = 0)
		turned.Cut()
	if (wait_timer)
		deltimer(wait_timer)
		wait_timer = null
	shrink_view()
	if (owner && owner.view_zoom_held)
		addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(map_turn_zoom_back), owner, map_control_id()), 2)
	if (own)
		for (var/key in own)
			var/atom/movable/P = own[key]
			if (owner)
				owner.screen -= P
			qdel(P)
		own.Cut()
	pressed = null
	pressed_as = null
	if (owner)
		if (owner.map_turn == src)
			owner.map_turn = null
		if (owner.map_turn_made == src)
			owner.map_turn_made = null
	owner = null
	return ..()

// ---------------------------------------------------------------------------
// Game adapter virtuals (override on game subtypes; zero core_hooks in hot loops)

/// Returns the BYOND skin map control id (default "mapwindow.map").
/datum/map_turn/proc/map_control_id()
	return "mapwindow.map"

/// Returns the world plane numbers that rotate together.
/// Flat HUD games return their world planes; tg relay games return list(RENDER_PLANE_GAME).
/datum/map_turn/proc/turned_planes()
	return list(game_plane())

/// Returns the transform plane master P has while it doesn't rotate. Games override it for masters
/// they shrink while their plane is empty: a turned or full-size master costs the client a whole hidden picture.
/datum/map_turn/proc/unturned_matrix(atom/movable/P)
	return matrix()

/// Primary world plane number.
/datum/map_turn/proc/game_plane()
	return core_hooks().free_view_game_plane()

/// Lowest HUD plane number; planes >= this never rotate.
/datum/map_turn/proc/hud_plane()
	return core_hooks().free_view_hud_plane()

/// 2.5D raised-geometry plane number.
/datum/map_turn/proc/tilt_plane()
	return core_hooks().free_view_tilt_plane()

/// 2.5D terrain height displacement plane number.
/datum/map_turn/proc/hill_plane()
	return core_hooks().free_view_hill_plane()

/// Looks up the game's existing plane master for plane_num on M's HUD, or null to let map_turn make one.
/datum/map_turn/proc/existing_plane_master(mob/M, plane_num)
	return null

/// Returns TRUE to skip rotating existing plane master P (default skips hidden "*" mask masters;
/// TG rendering-plate games override to FALSE because visible relay plates auto-generate "*" render_targets).
/datum/map_turn/proc/skip_plane_master(atom/movable/P)
	return istext(P.render_target) && copytext(P.render_target, 1, 2) == "*"

/// Configures a fallback /atom/movable/map_turn_plane created for plane_num (e.g. BLEND_ADD for additive light planes).
/datum/map_turn/proc/configure_own_plane(atom/movable/map_turn_plane/P, plane_num)
	return

/// Reads the client's current view string/radius. TG games can override for client.view_size.
/datum/map_turn/proc/get_view_string()
	return owner ? owner.view : null

/// Reads the un-grown view the player sees (for zoom calculation).
/datum/map_turn/proc/shown_view_string()
	return owner ? (owner.view_shown || get_view_string()) : null

/// Applies a new view string/radius to owner. TG games override to coordinate with client.view_size (/datum/view_data).
/datum/map_turn/proc/apply_view_string(view_str, is_grown = FALSE)
	if (owner)
		owner.view = view_str

/// Locks the map control zoom factor via winset.
/datum/map_turn/proc/apply_map_zoom(factor)
	if (owner)
		winset(owner, map_control_id(), "zoom=[factor]")

/// Called right before owner.view changes on grow/shrink (e.g. to reset hover labels).
/datum/map_turn/proc/on_view_changing()
	return

/// Called after growing or shrinking the view so the game can re-apply its HUD layout.
/datum/map_turn/proc/on_lay_hud()
	return

/// Called when winget fails to report map pane dimensions.
/datum/map_turn/proc/on_zoom_failed()
	return

/// Returns TRUE for a numeric-tile HUD panel that stays pinned inside the visible view when grown.
/datum/map_turn/proc/is_hud_tile_pinned(atom/movable/A)
	return FALSE

/// Returns extra clickable atoms over turf T for server-side click pick (e.g. large multi-tile hulls).
/datum/map_turn/proc/extra_click_targets(turf/T)
	return null

/// Returns the click reach in tiles for object (default 1).
/datum/map_turn/proc/click_reach(atom/object)
	return 1

/// Returns TRUE if object is drawn on a non-turned overlay plane and should skip click remapping.
/datum/map_turn/proc/click_exempt(atom/object)
	return FALSE

// ---------------------------------------------------------------------------
// Plane master collection and turn animation

/// Returns the map's instantaneous turn angle in degrees clockwise.
/datum/map_turn/proc/angle_now()
	if (turn_time <= 0 || world.time >= turn_start + turn_time)
		return angle
	return angle_from + map_turn_fold(angle - angle_from) * (world.time - turn_start) / turn_time

/// Collects the plane masters to rotate for M, creating fallback /atom/movable/map_turn_plane atoms where missing
/// and pruning stale owned masters when turned_planes() shrinks dynamically.
/datum/map_turn/proc/masters(mob/M)
	var/list/out = list()
	var/hud_p = hud_plane()
	var/list/want_planes = turned_planes()
	var/kept_own = 0
	var/list/kept_keys = null
	for (var/number in want_planes)
		var/key = "[number]"
		var/atom/movable/P = existing_plane_master(M, number)
		var/atom/movable/map_turn_plane/mine = own[key]
		if (P)
			if (mine)
				own -= key
				turned -= mine
				if (owner)
					owner.screen -= mine
				qdel(mine)
			// Skip hidden mask masters (games with visible "*" relay plates override skip_plane_master).
			if (skip_plane_master(P))
				continue
		else
			if (!mine)
				mine = new /atom/movable/map_turn_plane()
				mine.plane = number
				configure_own_plane(mine, number)
				own[key] = mine
			P = mine
			kept_own++
			if (owner)
				owner.screen |= mine
		if (P.plane >= hud_p)
			continue
		out += P
	if (own.len > kept_own)
		if (!kept_keys)
			kept_keys = list()
		for (var/number in want_planes)
			kept_keys["[number]"] = TRUE
		for (var/key in own.Copy())
			if (!kept_keys[key])
				var/atom/movable/map_turn_plane/stale = own[key]
				own -= key
				turned -= stale
				if (owner)
					owner.screen -= stale
				qdel(stale)
	return out

/// Returns the matrix for angle at with pivot (at_x, at_y) left at (to_x, to_y).
/datum/map_turn/proc/matrix_at(at, at_x, at_y, to_x, to_y)
	var/share = map_turn_share(at, at_x, at_y, to_x, to_y)
	return map_turn_matrix(at, at_x * share, at_y * share, to_x * share, to_y * share)

/// Applies or animates the map rotation across all active masters for M. Returns TRUE when anything changed.
/datum/map_turn/proc/draw(mob/M, want, time = 0, at_x = 0, at_y = 0, to_x = 0, to_y = 0, noted_only = FALSE)
	want = map_turn_fold(want)
	var/from = angle_now()
	var/turning = (want != angle)
	if (!turning)
		if (turn_time > 0 && world.time < turn_start + turn_time)
			at_x = pivot_x
			at_y = pivot_y
			to_x = back_x
			to_y = back_y
		time = 0
	var/changed = (turning || at_x != pivot_x || at_y != pivot_y || to_x != back_x || to_y != back_y)
	var/list/now = masters(M)
	var/matrix/goal = matrix_at(want, at_x, at_y, to_x, to_y)
	var/delta = map_turn_fold(want - from)
	var/matrix/mid = (time > 0 && abs(delta) > MAP_TURN_SPLIT) ? matrix_at(from + delta / 2, at_x, at_y, to_x, to_y) : null
	if (!noted_only)
		for (var/atom/movable/P in now)
			if (!(P in turned))
				animate(P, transform = goal, time = 0)
			else if (changed)
				if (time <= 0)
					animate(P, transform = goal, time = 0)
				else if (mid)
					animate(P, transform = mid, time = time / 2)
					animate(transform = goal, time = time / 2)
				else
					animate(P, transform = goal, time = time)
	for (var/atom/movable/P in turned)
		if (!(P in now) && !QDELETED(P))
			animate(P, transform = unturned_matrix(P), time = 0)
	turned = now
	pivot_x = at_x
	pivot_y = at_y
	back_x = to_x
	back_y = to_y
	if (turning)
		angle_from = from
		angle = want
		turn_start = world.time
		turn_time = max(0, time)
	return changed

/// Returns owner's eye step offset as list(step_x, step_y).
/datum/map_turn/proc/eye_step()
	var/atom/movable/E = owner ? owner.eye : null
	return istype(E) ? list(E.step_x, E.step_y) : list(0, 0)

/// Returns the camera offset from the eye's tile middle as list(cam_x, cam_y).
/datum/map_turn/proc/camera()
	var/list/cam = list(owner ? owner.pixel_x : 0, owner ? owner.pixel_y : 0)
	if (centre == "eye" || centre == "middle")
		var/list/E = eye_step()
		cam[1] += E[1]
		cam[2] += E[2]
	return cam

/// Returns where the turn leaves its pivot on screen as list(x, y) from the middle.
/datum/map_turn/proc/left_at()
	return centre == "tile" ? list(back_x, back_y) : list(0, 0)

/// Hook called once zoom/grow settles so subclasses can trigger their update().
/datum/map_turn/proc/on_waited(time)
	return

/// Returns TRUE while a first turn should wait for zoom lock and grown view settle.
/datum/map_turn/proc/view_pending()
	if (!owner || !grow)
		return FALSE
	if (isnull(zoom) || zoom == "asking")
		return TRUE
	if (zoom != "held" && zoom != "fixed")
		return FALSE
	return grown_view ? (world.time < grown_at + MAP_TURN_SETTLE) : FALSE

/// Resumes a turn that waited for the grown view to settle.
/datum/map_turn/proc/waited()
	if (wait_timer)
		deltimer(wait_timer)
		wait_timer = null
	var/time = wait_time
	wait_time = null
	on_waited(isnum(time) ? time : 0)

// ---------------------------------------------------------------------------
// Grown diagonal viewport, zoom lock, and HUD edge shifting

/// Returns TRUE while owner's view should stay grown.
/datum/map_turn/proc/wants_view()
	return grow && (hold || angle || angle_now()) ? TRUE : FALSE

/// Grows or shrinks owner's view to match wants_view().
/datum/map_turn/proc/fit_view()
	if (!owner)
		return
	if (!wants_view())
		shrink_view()
		return
	if (isnull(zoom))
		ask_zoom()
	else if (zoom == "held" || zoom == "fixed")
		grow_view()

/// Queries map pane dimensions, fixes zoom so growing the view crops rather than shrinks, then calls waited().
/datum/map_turn/proc/ask_zoom()
	set waitfor = FALSE
	if (!owner || !isnull(zoom))
		return
	zoom = "asking"
	var/client/C = owner
	var/ctrl = map_control_id()
	var/list/got = params2list(winget(C, ctrl, "size;view-size;icon-size"))
	if (QDELETED(src) || !C || owner != C || zoom != "asking")
		return
	if (text2num(got["icon-size"]) > 0 && !C.view_zoom_held)
		zoom = "fixed"
		pane = map_turn_pane(got["size"], text2num(got["icon-size"]))
	else
		var/factor = map_turn_zoom(shown_view_string(), got["size"], grown_view ? null : got["view-size"])
		if (!factor)
			zoom = "failed"
			map_turn_zoom_back(C, ctrl)
			on_zoom_failed()
			waited()
			return
		apply_map_zoom(factor)
		C.view_zoom_held = TRUE
		pane = map_turn_pane(got["size"], factor * MAP_TURN_TILE)
		winget(C, ctrl, "zoom")
		if (QDELETED(src) || !C || owner != C || zoom != "asking")
			return
		zoom = "held"
	waited()

/// Re-computes zoom and grown view after the map pane resizes.
/datum/map_turn/proc/refit()
	set waitfor = FALSE
	if (!owner || zoom != "held")
		return
	var/client/C = owner
	var/size = winget(C, map_control_id(), "size")
	if (QDELETED(src) || !C || owner != C || zoom != "held")
		return
	var/factor = map_turn_zoom(shown_view_string(), size, null)
	if (factor)
		apply_map_zoom(factor)
		pane = map_turn_pane(size, factor * MAP_TURN_TILE)
		if (grown_view)
			grow_view()

/// Records an explicit player icon-size choice (0 returns to stretch-to-fit).
/datum/map_turn/proc/zoom_chosen(size)
	if (!owner)
		return
	owner.view_zoom_held = FALSE
	if (size > 0)
		zoom = "fixed"
	else
		zoom = null
		fit_view()

/// Expands owner's view to cover rotated corners and shifts edge-anchored HUD elements inward.
/datum/map_turn/proc/grow_view()
	if (!owner)
		return
	var/cur_view = get_view_string()
	var/still_grown = grown_view && map_turn_same_view(cur_view, grown_view)
	var/seen = still_grown ? base_view : cur_view
	var/target = map_turn_grown_view(seen, pane, owner.view_squash, MAP_TURN_SPARE, MAP_TURN_VIEW_MAX, MAP_TURN_VIEW_TILT_MAX, TRUE)
	if (still_grown && map_turn_same_view(target, grown_view))
		return
	var/was = grown_view
	if (was)
		restore_hud()
		base_view = null
		grown_view = null
		owner.view_shown = null
		pad_x = 0
		pad_y = 0
		if (still_grown)
			apply_view_string(seen, FALSE)
	if (!target)
		if (was)
			on_lay_hud()
		return
	var/list/pad = map_turn_pad(seen, target)
	pad_x = pad[1]
	pad_y = pad[2]
	base_view = seen
	grown_view = target
	on_view_changing()
	owner.view_shown = base_view
	apply_view_string(grown_view, TRUE)
	grown_at = world.time
	for (var/atom/movable/A in owner.screen)
		if (is_hud_tile_pinned(A))
			continue
		var/moved = map_turn_loc_tiles(A.screen_loc, pad_x / MAP_TURN_TILE, pad_y / MAP_TURN_TILE, grown_view)
		if (moved != A.screen_loc)
			A.screen_loc = moved
			hud_moved |= A
	on_lay_hud()
	sweep()
	if (!sweep_timer)
		sweep_timer = addtimer(CALLBACK(src, PROC_REF(sweep)), MAP_TURN_SWEEP, TIMER_LOOP | TIMER_STOPPABLE)

/// Returns the visible view ("WxH") when the map pane shows more tiles than base_view, or null.
/datum/map_turn/proc/seen_view()
	if (!grown_view || !base_view || !islist(pane) || pane.len != 2)
		return null
	var/list/V = map_turn_view_size(base_view)
	var/w = max(V[1], -round(-pane[1]))
	var/h = max(V[2], -round(-pane[2]))
	if (w == V[1] && h == V[2])
		return null
	return "[w]x[h]"

/// Restores owner's original view and HUD screen_loc positions.
/datum/map_turn/proc/shrink_view()
	if (sweep_timer)
		deltimer(sweep_timer)
		sweep_timer = null
	if (!grown_view)
		return
	on_view_changing()
	restore_hud()
	if (owner)
		if (map_turn_same_view(get_view_string(), grown_view))
			apply_view_string(base_view, FALSE)
		owner.view_shown = null
	base_view = null
	grown_view = null
	pad_x = 0
	pad_y = 0
	on_lay_hud()

/// Periodically shifts newly added HUD objects while the view is grown.
/datum/map_turn/proc/sweep()
	if (!owner)
		if (sweep_timer)
			deltimer(sweep_timer)
			sweep_timer = null
		return
	if (!grown_view)
		return
	if (!map_turn_same_view(get_view_string(), grown_view))
		fit_view()
		return
	shift_hud(owner.screen)

/// Shifts edge-anchored and tile-pinned objects in things inward for the grown view. Returns count moved.
/datum/map_turn/proc/shift_hud(list/things)
	. = 0
	for (var/atom/movable/A in things)
		var/loc = A.screen_loc
		if (!istext(loc) || hud_shifts[loc])
			continue
		var/moved = loc
		if (findtextEx(loc, "ST") || findtextEx(loc, "TH") || findtextEx(loc, "LEFT") || findtextEx(loc, "RIGHT") || findtextEx(loc, "TOP") || findtextEx(loc, "BOTTOM"))
			moved = map_turn_loc_shift(loc, pad_x, pad_y)
		else if (is_hud_tile_pinned(A))
			moved = map_turn_loc_tiles(loc, pad_x / MAP_TURN_TILE, pad_y / MAP_TURN_TILE)
		if (moved == loc)
			continue
		A.screen_loc = moved
		hud_shifts[moved] = loc
		hud_moved |= A
		.++

/// Restores shifted screen objects (and any objects in also that copied a shifted screen_loc).
/datum/map_turn/proc/restore_hud(list/also = null)
	var/list/all = hud_moved ? hud_moved.Copy() : list()
	if (also)
		all |= also
	if (owner)
		all |= owner.screen
	for (var/atom/movable/A in all)
		if (QDELETED(A))
			continue
		var/was = istext(A.screen_loc) ? hud_shifts[A.screen_loc] : null
		if (was)
			A.screen_loc = was
		else if (pad_x || pad_y)
			was = map_turn_loc_tiles(A.screen_loc, -pad_x / MAP_TURN_TILE, -pad_y / MAP_TURN_TILE, base_view)
			if (was != A.screen_loc)
				A.screen_loc = was
	hud_shifts = list()
	hud_moved = list()

// ---------------------------------------------------------------------------
// Click and drag remapping

/// Resolves pointer screen pixel (sx, sy) for object on the turned map, or null if square/non-map.
/datum/map_turn/proc/pointer(atom/object, sx, sy)
	if (!owner || !istype(object, /atom) || !isnum(sx) || !isnum(sy))
		return null
	if (!isturf(object) && !isturf(object.loc))
		return null
	if (click_exempt(object))
		return null
	var/now = angle_now()
	var/squash = owner.view_squash || 1
	var/quarter = map_turn_dir2angle(owner.dir)
	if (!now && squash == 1 && !(quarter && clicks == "server"))
		return null
	var/turf/eye = map_turn_atom_turf(owner.eye)
	if (!eye)
		return null
	var/list/cam = camera()
	var/cx = cam[1]
	var/cy = cam[2]
	switch (quarter)
		if (90)
			cx = -cam[2]
			cy = cam[1]
		if (180)
			cx = -cam[1]
			cy = -cam[2]
		if (270)
			cx = cam[2]
			cy = -cam[1]
	var/share = map_turn_share(now, pivot_x, pivot_y, back_x, back_y)
	var/list/left = left_at()
	var/cur_view = get_view_string()
	var/list/extra = null
	if (clicks != "client")
		var/turf/seen = map_turn_turf(eye, sx, sy, cur_view, now, cx, cy, pivot_x * share, pivot_y * share, left[1] * share, left[2] * share, squash, quarter)
		if (seen)
			extra = extra_click_targets(seen)
	return map_turn_resolve(owner.mob, eye, cur_view, now, clicks, cx, cy, object, sx, sy, pivot_x * share, pivot_y * share, left[1] * share, left[2] * share, click_reach(object), extra, squash, quarter)

/// Checks a click or press; returns null to keep it as-is, or list(target, updated_params) to remap.
/datum/map_turn/proc/click(atom/object, params, count = TRUE)
	var/list/point = map_turn_parse_mouse_pixels(params)
	if (!point)
		return null
	var/list/found = pointer(object, point[1], point[2])
	if (!found)
		return null
	var/atom/target = found["target"]
	if (count)
		counts[found["verdict"]]++
		if (found["moved"])
			counts["moved"]++
	if (!found["moved"])
		return null
	var/list/P = params2list(params)
	P["icon-x"] = "[found["icon_x"]]"
	P["icon-y"] = "[found["icon_y"]]"
	return list(target, list2params(P))

/// Records the true target under a mouse press so a following drag starts from the turned position.
/datum/map_turn/proc/press(atom/object, params)
	var/list/seen = click(object, params, FALSE)
	pressed = (seen && istype(seen[1], /atom)) ? WEAKREF(seen[1]) : null
	pressed_as = pressed ? WEAKREF(object) : null

/// Returns the true drag source recorded by press(), or src_object if none or deleted.
/datum/map_turn/proc/take_pressed(atom/src_object)
	var/atom/real = pressed ? pressed.resolve() : null
	var/atom/reported = pressed_as ? pressed_as.resolve() : null
	pressed = null
	pressed_as = null
	return (istype(real, /atom) && reported == src_object && !QDELETED(real)) ? real : src_object

#ifdef _MAP_TURN_UNDEF_PROC_REF
#undef PROC_REF
#undef _MAP_TURN_UNDEF_PROC_REF
#endif
#ifdef _MAP_TURN_UNDEF_GLOBAL_PROC_REF
#undef GLOBAL_PROC_REF
#undef _MAP_TURN_UNDEF_GLOBAL_PROC_REF
#endif
