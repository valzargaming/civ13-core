// Water that mirrors what stands beside it on a tilted screen.
//
// Whatever stands upright there is drawn by an image of its own, so its mirror is a second image: the same picture stood
// on its head from the ground down, on the plane of the ground. Ground that mirrors lies on a layer below
// FREE_VIEW_MIRROR_LAYER and all other ground above it, so banks, decks and bridges cover what falls on them and no
// mask is needed.
//
// The client draws every ripple filter as a picture of its own, which costs far more than the mirrors do. So the ripples
// are moving pictures, made here once for each look, one a look. Plain walls and people, small and always moving, have
// none, nor has a thing with a picture for every side while the view turns.
//
// A game turns it on with fv_mirror_alpha(). Without such ground in view nothing is made and nothing is drawn.

#define MIRROR_FAR 8 // tiles before a thing that are searched for water
#define MIRROR_MOST 200 // mirrors on one screen
#define MIRROR_MADE 400 // moving pictures made in a world; any more lie still
#define MIRROR_SEARCH 10 // looks between two searches of the same tiles for water
#define MIRROR_AFRESH 40 // looks between two searches of the tiles before a thing
#define MIRROR_WAVE 40 // screen pixels from one ripple to the next
#define MIRROR_SWAY 2 // pixels a ripple moves the picture aside
#define MIRROR_TIME 28 // deciseconds a ripple takes to move on by its own length
#define MIRROR_PAUSE 2 // deciseconds between two of them
#define MIRROR_FRAMES 7 // pictures in which it does

// A record in mirrors.
#define MIRROR_IMAGE 1
#define MIRROR_OF 2 // the raised piece it mirrors, or the atom with an upright picture
#define MIRROR_GROUND 3 // for an upright picture: pixels from the middle of its tile up to the line it mirrors about
#define MIRROR_LOOK 4 // what the picture looked like
#define MIRROR_LATER 5 // TRUE while its ripples are still to be made

/datum/free_view
	var/list/mirrors = null // lazy: picture = its mirror, list(MIRROR_...)
	var/list/mirror_wets = null // lazy: turf = bit n set for water n tiles before it
	var/mirror_wets_for = null
	var/list/mirror_tiles = null // the tiles last searched for water
	var/mirror_plane = null // the plane of the water in view, or null without any
	var/list/mirror_sets = null
	var/list/mirror_sets_angles = null
	var/mirror_only = FALSE // TRUE while run_upright() is only to run the mirror of a picture

/// Returns how strongly water mirrors on this screen, from 0 for not at all to 255.
/datum/free_view/proc/fv_mirror_alpha()
	return 0

/// Returns how many pixels of upright A are under the water it stands in.
/datum/free_view/proc/fv_mirror_foot(atom/A)
	return 0

/// Takes every mirror away.
/datum/free_view/proc/mirrors_clear()
	if (owner && mirrors)
		var/list/gone = list()
		for (var/image/I as anything in mirrors)
			gone += mirrors[I][MIRROR_IMAGE]
		owner.images -= gone
	mirrors = null
	mirror_wets = null
	mirror_sets = null
	mirror_sets_angles = null

/// Takes the mirror of picture I away.
/datum/free_view/proc/mirror_drop(image/I)
	var/list/rec = mirrors ? mirrors[I] : null
	if (!rec)
		return
	mirrors -= I
	if (owner)
		owner.images -= rec[MIRROR_IMAGE]

/// Shows in the mirror of person picture I what I shows now.
/datum/free_view/proc/mirror_same(image/I)
	var/list/rec = mirrors ? mirrors[I] : null
	if (!rec)
		return
	var/image/J = rec[MIRROR_IMAGE]
	J.overlays = I.overlays
	J.vis_contents = I.vis_contents

/// Returns bit n set for water n tiles before T, seen with bearing at the top of the screen.
/datum/free_view/proc/mirror_wet(turf/T, bearing)
	. = 0
	var/x = -sin(bearing)
	var/y = -cos(bearing)
	for (var/n = 0 to MIRROR_FAR)
		var/turf/N = locate(T.x + round(x * n, 1), T.y + round(y * n, 1), T.z)
		if (N && N.layer < FREE_VIEW_MIRROR_LAYER)
			. |= 1 << n
	mirror_wets[T] = .

/// Returns the bits of mirror_wet() where the mirror of what reaches from up to top pixels off the ground falls, and one tile round it.
/datum/free_view/proc/mirror_span(up, top)
	var/deep = 32 * owner.view_squash
	var/first = clamp(round(up / deep) - 1, 0, MIRROR_FAR)
	var/last = clamp(-round(-top / deep) + 1, first, MIRROR_FAR)
	return (1 << (last + 1)) - (1 << first)

/// Returns TRUE when any of the mirror of what stands on T and reaches from up to top pixels off the ground falls on the screen.
/datum/free_view/proc/mirror_on_screen(turf/T, up, top)
	if (!frustum_active)
		return TRUE
	var/deep = 32 * owner.view_squash
	var/x = -sin(look_bearing) / deep
	var/y = -cos(look_bearing) / deep
	return frustum_in(T.x + x * up, T.y + y * up) || frustum_in(T.x + x * top, T.y + y * top)

/// Brings the mirrors in line with the pictures round the player. With afresh the ground itself has turned by a quarter.
/datum/free_view/proc/mirrors_look(list/tiles, list/angles, each, afresh = FALSE)
	var/alpha = owner.view_squash == 1 || tips ? 0 : fv_mirror_alpha()
	if (alpha && (tiles != mirror_tiles || !(looks % MIRROR_SEARCH)))
		mirror_tiles = tiles
		mirror_plane = null
		for (var/turf/T as anything in tiles)
			if (T.layer < FREE_VIEW_MIRROR_LAYER)
				mirror_plane = T.plane
				break
	if (!alpha || isnull(mirror_plane))
		mirror_tiles = null
		if (mirrors)
			mirrors_clear()
		return
	var/bearing = round(look_bearing / 45, 1) * 45
	var/wets_for = "[bearing %% 360] [centre.z]"
	if (!mirror_wets || mirror_wets_for != wets_for || !(looks % MIRROR_AFRESH))
		mirror_wets = list()
		mirror_wets_for = wets_for
	if (!mirrors)
		mirrors = list()
	var/list/want = mirrors_wanted(bearing)
	var/list/gone = list()
	var/list/fresh = list()
	for (var/image/I as anything in mirrors)
		var/list/rec = mirrors[I]
		if (!want[I] || rec[MIRROR_LOOK] != mirror_look(I, want[I]) || (rec[MIRROR_LATER] && angles.len == 1 && free_view_ripples_ready()))
			gone += rec[MIRROR_IMAGE]
			mirrors -= I
	for (var/image/I as anything in want)
		var/of = want[I]
		var/list/rec = mirrors[I]
		var/run = afresh
		if (!rec)
			rec = mirror_make(I, of, alpha)
			mirrors[I] = rec
			fresh += rec[MIRROR_IMAGE]
			run = TRUE
		var/image/J = rec[MIRROR_IMAGE]
		J.layer = FREE_VIEW_MIRROR_LAYER + 0.01 + (I.layer - TILT_LAYER) * 0.01 // nearer ones over farther ones
		if (islist(of))
			if (run || rec[MIRROR_OF] != of)
				rec[MIRROR_OF] = of
				if (!run_later) // else draw() runs them all
					mirror_run_piece(rec, angles, each)
			continue
		var/ground = mirror_ground(of)
		if (!run && rec[MIRROR_GROUND] == ground)
			continue
		rec[MIRROR_GROUND] = ground
		if (run_later)
			continue
		mirror_only = TRUE
		if (creatures[of] == I)
			run_creature(of, I, angles, each, list())
		else
			run_picture(of, shown[of], angles, each, list())
		mirror_only = FALSE
	if (gone.len)
		owner.images -= gone
	if (fresh.len)
		owner.images += fresh

/// Returns the pictures that fall on water as picture = its raised piece, or the atom it stands for.
/datum/free_view/proc/mirrors_wanted(bearing)
	var/list/want = list()
	var/tp = tilt_plane
	var/list/hidden = fv_los_hidden()
	for (var/mob/M as anything in creatures)
		var/image/I = creatures[M]
		if (!I || QDELETED(M) || I.plane != tp || (hidden && hidden[M]) || !(I.overlays.len || I.vis_contents.len) || fv_bed_lying(M))
			continue
		var/turf/T = map_turn_atom_turf(M)
		var/wet = T ? mirror_wets[T] : 0
		if (isnull(wet))
			wet = mirror_wet(T, bearing)
		if (wet)
			var/up = fv_storey_of(M) * TILT_STOREY
			if ((wet & mirror_span(up, up + 32)) && mirror_on_screen(T, up, up + 32))
				want[I] = M
	for (var/atom/A as anything in shown)
		var/list/pic = shown[A]
		if (!pic[FREE_PIC_STANDS])
			continue
		var/image/I = pic[FREE_PIC_IMAGE]
		if (I.plane != tp || !I.alpha || !I.icon || isarea(A) || fv_atom_flies(A))
			continue
		var/turf/T = map_turn_atom_turf(A)
		var/wet = T ? mirror_wets[T] : 0
		if (isnull(wet))
			wet = mirror_wet(T, bearing)
		if (!wet)
			continue
		var/up = fv_storey_of(A) * TILT_STOREY
		var/top = up + free_view_icon_size(I.icon)[2]
		if ((wet & mirror_span(up, top)) && mirror_on_screen(T, up, top))
			want[I] = A
	for (var/atom/A as anything in solids)
		var/turf/T = map_turn_atom_turf(A)
		var/wet = T ? mirror_wets[T] : 0
		if (isnull(wet))
			wet = mirror_wet(T, bearing)
		if (wet)
			mirrors_wanted_of(solids[A][3], wet, want, T)
	for (var/turf/T as anything in raised)
		var/wet = mirror_wets[T]
		if (isnull(wet))
			wet = mirror_wet(T, bearing)
		if (wet)
			mirrors_wanted_of(raised[T][2], wet, want, T)
	if (want.len > MIRROR_MOST)
		want.Cut(MIRROR_MOST + 1)
	return want

/// Adds to want the upright ones of the pieces on T that fall on the water of bits wet.
/datum/free_view/proc/mirrors_wanted_of(list/pieces, wet, list/want, turf/T)
	for (var/list/piece as anything in pieces)
		if (!piece[8] || !(piece[4] > 0))
			continue
		var/image/I = piece[1]
		if (I.plane != tilt_plane || !I.alpha)
			continue
		if (piece.len > 9)
			var/list/place = piece[10]
			if (place.len != 4)
				continue
		else if (piece[2] == "back" || piece[2] == "top" || piece[2] == "laid")
			continue
		var/top = piece[3] + piece[4]
		if ((wet & mirror_span(piece[3], top)) && mirror_on_screen(T, piece[3], top))
			want[I] = piece

/// Returns what tells whether picture I, that of a raised piece or an atom, still looks as it did when its mirror was made.
/datum/free_view/proc/mirror_look(image/I, of)
	var/list/pic = shown[of]
	var/list/model = pic ? pic[FREE_PIC_MODEL] : null
	return "\ref[I.icon] [model ? "[model[1]] [model[2]]" : I.icon_state] [I.dir] [I.overlays.len] [I.alpha]"

/// Returns how many pixels above the middle of its tile upright A meets the ground or the water.
/datum/free_view/proc/mirror_ground(atom/A)
	var/list/pic = shown[A]
	if (pic && pic[FREE_PIC_MODEL])
		return 0
	return TILT_FOOT - 16 + fv_mirror_foot(A)

/// Makes the mirror of picture I, that of a raised piece or an atom.
/datum/free_view/proc/mirror_make(image/I, of, alpha)
	var/image/free_view_picture/J = new
	J.appearance = I.appearance
	J.loc = I.loc
	J.dir = I.dir
	J.override = FALSE
	J.mouse_opacity = 0
	J.plane = mirror_plane
	J.transform = null
	J.alpha = alpha * I.alpha / 255
	// The light of the ground falls on it by itself: it is drawn in its own colours.
	var/later = FALSE
	if (islist(of))
		var/list/piece = of
		if (piece.len > 9)
			if (piece[7])
				J.color = piece[7]
			later = mirror_ripple(J)
		else if (piece[7])
			var/image/free_view_picture/P = I
			if (istype(P))
				J.faced = P.faced
				J.tex_info = P.tex_info
				J.floor_info = P.floor_info
			tilt_shade(J, piece[7], fv_tiles_ic, fv_walls_ic)
			later = mirror_ripple_laid(J)
	else if (creatures[of] == I)
		J.color = null
		J.vis_contents = I.vis_contents
		J.appearance_flags |= KEEP_TOGETHER
	else if (!fv_tilt_own_light(of))
		var/atom/A = of
		if (shown[A][FREE_PIC_MODEL]) // mirror_run_upright() ripples it
			J.color = fv_tilt_colour(A)
			J.appearance_flags |= KEEP_TOGETHER
		else
			J.color = A.color
			later = mirror_ripple(J)
	return list(J, of, null, mirror_look(I, of), later)

/// Gives picture or overlay J and what is drawn over it their moving pictures. Returns TRUE when one is still to be made.
/datum/free_view/proc/mirror_ripple(image/J)
	. = FALSE
	if (J.icon)
		var/moving = free_view_rippled(J.icon, J.icon_state, J.dir)
		if (moving)
			J.icon = moving
			J.icon_state = ""
			J.dir = SOUTH
		else if (!isnull(moving))
			. = TRUE
	if (!J.overlays.len)
		return
	var/list/parts = list()
	for (var/part in J.overlays)
		var/mutable_appearance/P = new(part)
		if (mirror_ripple(P))
			. = TRUE
		parts += P
	J.overlays = parts

/// Does so for the window or door laid on mirrored wall piece J, in its own colours.
/datum/free_view/proc/mirror_ripple_laid(image/J)
	. = FALSE
	if (!J.overlays.len)
		return
	var/list/over = J.overlays.Copy()
	var/mutable_appearance/M = new(over[over.len])
	if (M.icon || M.blend_mode == BLEND_MULTIPLY || !(M.appearance_flags & RESET_COLOR))
		return
	M.color = null
	. = mirror_ripple(M)
	over[over.len] = M
	J.overlays = over

/// Returns TRUE when a moving picture may be made now. After one that took the server took deciseconds it rests, so
/// that they take a twentieth of its time at most: 6 ms for a window, 60 ms for a car, whose sheet is large.
/proc/free_view_ripples_ready(took = null)
	var/static/next = 0
	if (!isnull(took))
		next = world.time + max(MIRROR_PAUSE, took * 20)
	return world.time >= next

/// Returns picture I as a file of its own. A picture cut from a sheet is only a note of the steps that make it, and
/// each use of the note may open the whole sheet again: 55 ms for the cars'. Going through a savefile settles it.
/proc/free_view_settled(icon/I)
	var/savefile/S = new
	S["it"] << fcopy_rsc(I)
	S["it"] >> .

/// Returns a mask as large as still of the rows that a ripple moves by pixels aside in its nth picture.
/proc/free_view_ripple_rows(icon/still, wide, high, by, n)
	var/static/list/made = null
	if (!made)
		made = list()
	var/key = "[wide] [high] [by] [n]"
	var/icon/rows = made[key]
	if (rows)
		return rows
	rows = icon(still)
	rows.DrawBox(null, 1, 1, wide, high)
	var/first = 0
	for (var/y = 1 to high + 1)
		if (y <= high && round(MIRROR_SWAY * sin(360 * (y / MIRROR_WAVE + n / MIRROR_FRAMES)), 1) == by)
			first ||= y
		else if (first)
			rows.DrawBox("#000000", 1, first, wide, y - 1)
			first = 0
	made[key] = free_view_settled(rows)
	return made[key]

/// Returns a moving picture of state in from facing dir with ripples running through it, 0 when it has to wait or null when too many were made. It is made once.
/proc/free_view_rippled(from, state, dir)
	var/static/list/made = null
	var/static/count = 0
	if (!made)
		made = list()
	var/list/of = made[from]
	if (!of)
		of = list()
		made[from] = of
	var/key = "[state] [dir]"
	if (of[key])
		return of[key]
	if (count >= MIRROR_MADE)
		return null
	if (!free_view_ripples_ready())
		return 0
	var/begun = world.tick_usage
	count++
	var/icon/still = icon(from, state, dir, 1)
	if (dir != SOUTH)
		// A state with one direction has no picture for the others.
		var/icon/whole = icon(from, state, , 1)
		whole.DrawBox("#ffffff", 1, 1)
		if (!whole.GetPixel(1, 1, null, dir))
			still = icon(from, state, SOUTH, 1)
	still = icon(free_view_settled(still))
	var/wide = still.Width()
	var/high = still.Height()
	var/list/aside = list()
	for (var/by = -MIRROR_SWAY to MIRROR_SWAY)
		var/icon/moved = icon(still)
		if (by)
			moved.Shift(EAST, by, 1)
		aside["[by]"] = moved
	var/icon/moving = icon(still)
	for (var/n = 1 to MIRROR_FRAMES)
		var/icon/frame = null
		for (var/by = -MIRROR_SWAY to MIRROR_SWAY)
			var/icon/band = icon(aside["[by]"])
			band.Blend(free_view_ripple_rows(still, wide, high, by, n), ICON_AND)
			if (frame)
				frame.Blend(band, ICON_OVERLAY)
			else
				frame = band
		moving.Insert(frame, "", frame = n, delay = MIRROR_TIME / MIRROR_FRAMES)
	. = fcopy_rsc(moving)
	of[key] = .
	free_view_ripples_ready((world.tick_usage - begun) * world.tick_lag / 100)

/// Turns the mirrors of raised pieces through angles, each lasting each. Those of upright pictures turn with their pictures.
/datum/free_view/proc/mirrors_draw(list/angles, each)
	if (tips)
		mirrors_clear()
		return
	for (var/image/I as anything in mirrors)
		var/list/rec = mirrors[I]
		if (islist(rec[MIRROR_OF]))
			mirror_run_piece(rec, angles, each)

/// Turns the mirror in rec of a raised piece through angles: the same face, going down from the ground instead of up.
/datum/free_view/proc/mirror_run_piece(list/rec, list/angles, each)
	var/list/piece = rec[MIRROR_OF]
	if (mirror_sets_angles != angles)
		mirror_sets_angles = angles
		mirror_sets = list()
	var/key = piece.len > 9 ? piece[2] : "[piece[2]],[piece[3]],[piece[4]]"
	var/list/M = mirror_sets[key]
	if (!M)
		M = list()
		for (var/k = 1 to angles.len)
			M += piece.len > 9 ? tilt_face_matrix(piece[10], angles[k], squash_at(k), -piece[3], -piece[4]) : tilt_matrix(piece[2], angles[k], squash_at(k), -piece[3], -piece[4])
		mirror_sets[key] = M
	free_view_run(rec[MIRROR_IMAGE], M, each)

/// Returns the name of the picture from the side that a mirror shows where the thing itself shows the one named state, of sides all round: water shows it as from below, whose outline is that of the picture from the far side stood on its head.
/proc/free_view_mirror_side(state, sides)
	if (sides % 2)
		return state
	var/dash = findlasttext(state, "-")
	return "[copytext(state, 1, dash)]-[(sides * 3 / 2 - text2num(copytext(state, dash + 1))) % sides]"

/// Returns how many pixels farther right the picture named name has its thing from the front than from behind: twice as far as the thing itself lies off the middle.
/proc/free_view_mirror_aside(from, name, sides)
	var/static/list/found = null
	if (sides < 4 || sides % 2 || free_view_icon_size(from)[1] <= 32)
		return 0
	if (!found)
		found = list()
	var/key = "\ref[from] [name]"
	. = found[key]
	if (isnull(.))
		. = free_view_picture_middle(icon(from, "[name]-0", frame = 1)) - free_view_picture_middle(icon(from, "[name]-[sides / 2]", frame = 1))
		found[key] = .

/// Returns about which pixel column is in the middle of what is drawn in I.
/proc/free_view_picture_middle(icon/I)
	var/wide = I.Width()
	var/high = I.Height()
	var/first = 0
	for (var/x = 1 to wide)
		for (var/y = 1 to high step 8)
			if (I.GetPixel(x, y))
				first = x
				break
		if (first)
			break
	if (!first)
		return wide / 2
	for (var/x = wide to first step -1)
		for (var/y = 1 to high step 8)
			if (I.GetPixel(x, y))
				return (first + x) / 2

/// Turns the mirror in rec of an upright picture through angles as run_upright() turns the picture.
/datum/free_view/proc/mirror_run_upright(list/rec, list/angles, each, rise, matrix/own, lift, list/states, hung = 0)
	var/down = 2 * (rec[MIRROR_GROUND] - rise) - lift
	var/dx = 0
	var/dy = 0
	var/image/J = rec[MIRROR_IMAGE]
	var/list/pic = states ? shown[rec[MIRROR_OF]] : null
	if (pic)
		var/list/model = pic[FREE_PIC_MODEL]
		var/image/I = pic[FREE_PIC_IMAGE]
		var/sides = model.len > 2 ? model[3] : 1
		var/list/far = list()
		for (var/state in states)
			far += free_view_mirror_side(state, sides)
		states = far
		var/aside = free_view_mirror_aside(I.icon, model[1], sides)
		dx = aside * cos(quarter + model[2])
		dy = aside * sin(quarter + model[2])
		var/moving = states.len == 1 ? free_view_rippled(I.icon, states[1], I.dir) : null
		rec[MIRROR_LATER] = states.len > 1 || moving == 0
		if (moving)
			J.icon = moving
			J.icon_state = ""
			states = null
		else
			J.icon = I.icon
	var/list/matrices = list()
	for (var/k = 1 to angles.len)
		var/matrix/M = free_view_upright(angles[k], rise, own, squash_at(k), down, hung)
		matrices += matrix(M.a, -M.b, M.c + dx, M.d, -M.e, M.f + dy)
	free_view_run(J, matrices, each, null, states)

#undef MIRROR_FAR
#undef MIRROR_MOST
#undef MIRROR_MADE
#undef MIRROR_SEARCH
#undef MIRROR_AFRESH
#undef MIRROR_WAVE
#undef MIRROR_SWAY
#undef MIRROR_TIME
#undef MIRROR_PAUSE
#undef MIRROR_FRAMES
#undef MIRROR_IMAGE
#undef MIRROR_OF
#undef MIRROR_GROUND
#undef MIRROR_LOOK
#undef MIRROR_LATER
