// Cutting an outfit into limbs once (limb_rig.dm).
//
// The masks of a rig's pieces are alpha filters on one hidden picture of the whole body. That shows whatever is
// worn from the first moment, but the player's computer then cuts every piece out again in every frame: 40 dancers
// brought a test client down to 3 frames a second.
//
// So the server also draws everything worn into one picture and cuts that along the same masks, once for everybody
// who looks the same. The rig changes over to those pieces when they are done, and nobody should see a difference.
// An outfit that can't be drawn into one picture (something on it moves by itself, say) stays on the masks, and so
// does one that is worn for a moment only.

/// Most outfits whose pieces are kept; past that the older half is forgotten.
#define LIMB_OUTFITS_KEPT 400
/// Most outfits cut in one round. The server never frees a picture it has made, and each is about 5 kB.
#define LIMB_OUTFITS_MOST 5000
/// Tenths of a second an outfit is worn on moving limbs before it is cut (shorter when actively shown on a turned view).
#define LIMB_OUTFIT_WORN 20
#define LIMB_OUTFIT_WORN_URGENT 5
/// Tenths of a second new pieces are sent to the players before they are shown, so that no limb is missing meanwhile.
#define LIMB_OUTFIT_SENT 15
/// How full a tick, in percent, may be before cutting yields to the next tick (and lower cap before packing/fcopy_rsc).
#define LIMB_OUTFIT_BUSY 45
#define LIMB_OUTFIT_URGENT_BUSY 75
#define LIMB_OUTFIT_PACK_BUSY 30
#define LIMB_FOUR_WAYS_KEPT 500

/// Look of a dressed body = its /datum/limb_outfit.
var/global/list/limb_outfits = null
/// Outfits still to be cut (priority 0: actively viewed base cuts, priority 1: background base cuts, priority 2: between-quarter cuts).
var/global/list/limb_outfits_urgent = null
var/global/list/limb_outfits_due = null
var/global/list/limb_betweens_due = null
var/global/limb_cutting = 0
var/global/limb_cutting_run = 0
var/global/limb_outfits_cut = 0

/// Returns TRUE once the server has reached its round-wide cap on generated limb outfit resources.
/proc/limb_cuts_full()
	return limb_outfits_cut >= LIMB_OUTFITS_MOST

/// A body and what is worn on it, drawn into one picture and cut into pieces.
/datum/limb_outfit
	/// The body and what is worn on it, with what goes with the head under it. This is the key of the outfit too.
	var/look = null
	/// The same without what covers the hands, or null.
	var/bare = null
	/// The same without what hangs on the clothes, or null.
	var/plain = null
	/// The masks, the joints and the hem of the rig it was first seen on.
	var/mask_icon = null
	var/datum/limb_joints/joints = null
	var/hem = 0
	/// When somebody first moved in it, and whether it is waiting to be cut (and prioritized for an active viewer).
	var/worn_since = 0
	var/due = FALSE
	var/urgent = FALSE
	/// The pieces, each a state of its own name, and when every player has had time to fetch them.
	var/icon = null
	var/ready = 0
	/// Whether what goes with the head is handled by the cut pieces (baked into head, or none worn).
	var/headgear = FALSE
	/// Whether flat head overlays were actually baked onto the head piece (which may extend past the head mask box).
	var/has_headgear = FALSE
	/// Set when this can only be shown through the masks.
	var/whole = FALSE

/// Returns the outfit of a body that looks like state, of which those in over_hands cover the hands, or null for a body that is more than an icon.
/obj/effect/limb_rig/proc/outfit_of(datum/limb_state/state, list/over_hands)
	return limb_outfit_of(state, over_hands, mask_icon, joints, hem)

/// Returns the outfit of any body that looks like state and is cut along the masks of mask_icon.
/proc/limb_outfit_of(datum/limb_state/state, list/over_hands, mask_icon, datum/limb_joints/joints, hem)
	if (!isicon(state.body) && !isfile(state.body))
		return null
	var/wide = length(over_hands) > 0
	var/static/mutable_appearance/mould = null
	if (!mould)
		mould = new
	// Equal appearances are one and the same to the server, so the look can be its own key.
	mould.name = "\ref[mask_icon] [joints.type] [hem] [wide]"
	mould.icon = state.body
	mould.overlays = state.worn
	mould.underlays = state.head
	var/look = mould.appearance
	LAZYINITLIST(limb_outfits)
	var/datum/limb_outfit/O = limb_outfits[look]
	if (O)
		return O
	O = new
	O.look = look
	O.mask_icon = mask_icon
	O.joints = joints
	O.hem = hem
	O.worn_since = world.time
	if (wide)
		mould.overlays = state.worn - over_hands
		O.bare = mould.appearance
	if (length(state.hanging))
		mould.overlays = state.worn - state.hanging
		O.plain = mould.appearance
	if (limb_outfits.len >= LIMB_OUTFITS_KEPT)
		limb_outfits.Cut(1, LIMB_OUTFITS_KEPT / 2)
	limb_outfits[look] = O
	return O

/// TRUE when the pieces can be shown.
/datum/limb_outfit/proc/is_ready()
	return icon && world.time >= ready

/// Has this outfit cut if it has been worn for long enough. urgent prioritizes actively viewed rigs ahead of background cuts.
/datum/limb_outfit/proc/want(is_urgent = FALSE)
	if (icon || whole || world.time < worn_since + (is_urgent ? LIMB_OUTFIT_WORN_URGENT : LIMB_OUTFIT_WORN))
		return
	if (is_urgent)
		if (!urgent)
			urgent = TRUE
			if (due)
				LAZYREMOVE(limb_outfits_due, src)
			due = TRUE
			LAZYADD(limb_outfits_urgent, src)
	else if (!due)
		due = TRUE
		LAZYADD(limb_outfits_due, src)
	limb_cut_due()

/// Cuts the outfits that are due one after the other, a little in each tick. Actively viewed base cuts finish first, then background base cuts, then between-quarter cuts.
/proc/limb_cut_due()
	set waitfor = FALSE
	// Left over from a run that broke off: begin another.
	if (limb_cutting && world.time < limb_cutting + 50)
		return
	var/my_run = ++limb_cutting_run
	limb_cutting = world.time || 1
	sleep(world.tick_lag)
	while (limb_cutting_run == my_run && (length(limb_outfits_urgent) || length(limb_outfits_due) || length(limb_betweens_due)))
		if (length(limb_outfits_urgent) || length(limb_outfits_due))
			var/datum/limb_outfit/O
			var/is_urgent = FALSE
			if (length(limb_outfits_urgent))
				O = limb_outfits_urgent[1]
				limb_outfits_urgent.Cut(1, 2)
				is_urgent = TRUE
			else
				O = limb_outfits_due[1]
				limb_outfits_due.Cut(1, 2)
			if (is_urgent)
				limb_cut_pause(LIMB_OUTFIT_URGENT_BUSY, 1)
			else
				limb_cut_pause(LIMB_OUTFIT_BUSY, 2)
			if (limb_cutting_run != my_run)
				return
			if (!O.icon && !O.whole)
				O.whole = !O.cut(is_urgent)
			O.due = FALSE
			O.urgent = FALSE
			if (!O.whole && !limb_cuts_full() && length(O.between_due) && !(O in limb_betweens_due))
				LAZYADD(limb_betweens_due, O)
			continue
		var/datum/limb_outfit/B = limb_betweens_due[1]
		limb_betweens_due.Cut(1, 2)
		if (limb_cuts_full() || B.whole)
			B.between_due = null
			B.pixels = null
		else if (B.icon && length(B.between_due))
			var/degrees = B.between_due[1]
			B.between_due.Cut(1, 2)
			if (!B.between?["[degrees]"])
				limb_cut_pause(LIMB_OUTFIT_PACK_BUSY, 30)
				if (limb_cutting_run != my_run)
					return
				B.cut_between(degrees)
			if (length(B.between_due) && !limb_cuts_full())
				if (!(B in limb_betweens_due))
					LAZYADD(limb_betweens_due, B)
			else
				B.between_due = null
				B.pixels = null
	if (limb_cutting_run == my_run)
		limb_cutting = 0

/// Waits for a tick with headroom when background cutting is running and this tick is already busy (accounting for map_cpu).
/proc/limb_cut_pause(limit = LIMB_OUTFIT_BUSY, max_waits = 6)
	if (!limb_cutting)
		return
	var/waits = 0
	while (world.tick_usage > min(limit, max(15, 85 - world.map_cpu)) && ++waits <= max_waits)
		limb_cutting = world.time || 1
		sleep(world.tick_lag)
	limb_cutting = world.time || 1

/// Draws this outfit into one picture and cuts it along every mask. Returns TRUE when that is done.
/datum/limb_outfit/proc/cut(is_urgent = FALSE)
	if (limb_outfits_cut >= LIMB_OUTFITS_MOST)
		return FALSE
	var/mutable_appearance/all = look
	var/mutable_appearance/no_skirt = bare
	var/icon/flat = limb_drawn_flat(all.icon, all.overlays, joints.icon_size, is_urgent)
	var/icon/arms = no_skirt ? limb_drawn_flat(no_skirt.icon, no_skirt.overlays, joints.icon_size, is_urgent) : flat
	var/mutable_appearance/no_hanging = plain
	var/icon/clothes = no_hanging ? limb_drawn_flat(no_hanging.icon, no_hanging.overlays, joints.icon_size, is_urgent) : flat
	if (!flat || !arms || !clothes)
		return FALSE
	var/list/icon/parts = list()
	// Merge fill underneath torso: both are always adjacent in limb_order(), share joint "torso", and never shade.
	var/icon/torso_icon = icon(flat)
	torso_icon.Blend(mask("torso"), ICON_MULTIPLY)
	var/icon/fill_icon = fill(flat, clothes, torso_icon)
	torso_icon.Blend(fill_icon, ICON_UNDERLAY)
	parts["torso"] = torso_icon
	limb_cut_pause(is_urgent ? LIMB_OUTFIT_URGENT_BUSY : LIMB_OUTFIT_BUSY, is_urgent ? 1 : 2)
	var/static/list/cut_parts = null
	if (!cut_parts)
		cut_parts = list("head", "r_upper", "r_fore", "l_upper", "l_fore", "r_thigh", "r_shin", "l_thigh", "l_shin", "l_skirt", "r_skirt")
	for (var/part in cut_parts)
		if (!hem && (part == "l_skirt" || part == "r_skirt"))
			continue
		if (part == "r_skirt" && parts["l_skirt"])
			parts["r_skirt"] = parts["l_skirt"]
			continue
		var/icon/piece = icon((part == "r_fore" || part == "l_fore") ? arms : flat)
		piece.Blend(mask(part), ICON_MULTIPLY)
		parts[part] = piece
		limb_cut_pause(is_urgent ? LIMB_OUTFIT_URGENT_BUSY : LIMB_OUTFIT_BUSY, is_urgent ? 1 : 2)
	var/has_underlays = length(all.underlays) > 0
	var/icon/on_head = has_underlays ? limb_drawn_flat(null, all.underlays, joints.icon_size, is_urgent) : null
	if (on_head)
		// Hair and hats share joint "head", are always adjacent in limb_order(), and never shade.
		parts["head"].Blend(on_head, ICON_OVERLAY)
	// Put together in one go: other work on icons in between can leave a half filled one broken ("bad icon operation").
	limb_cut_pause(is_urgent ? LIMB_OUTFIT_URGENT_BUSY : LIMB_OUTFIT_PACK_BUSY, is_urgent ? 1 : 4)
	var/icon/made = new
	for (var/part in parts)
		made.Insert(parts[part], part)
	if (length(icon_states(made)) != parts.len)
		return FALSE
	limb_outfits_cut++
	icon = fcopy_rsc(made)
	headgear = !has_underlays || !!on_head
	has_headgear = !!on_head
	ready = world.time + LIMB_OUTFIT_SENT
	return TRUE

/// Returns what shows of the trunk, side on, when the near arm leaves its place: the clothes just in front of it, and
/// at the arm's own edge what hangs on the back there, a pack or a cloak, which would come away from the back otherwise.
/// clothes is the body without what hangs at one spot, so that a lantern does not show twice.
/datum/limb_outfit/proc/fill(icon/flat, icon/clothes = flat, icon/trunk = null)
	var/icon/piece = icon(clothes)
	piece.Blend(mask("fill"), ICON_MULTIPLY)
	if (!trunk)
		trunk = icon(flat)
		trunk.Blend(mask("torso"), ICON_MULTIPLY)
	var/static/list/side_ways = null
	if (!side_ways)
		side_ways = list(EAST, WEST)
	for (var/way in side_ways)
		var/near = way == EAST ? "r" : "l"
		var/icon/ahead = icon(clothes, "", way)
		ahead.Shift(turn(way, 180), joints.fill_shift)
		ahead.Blend(icon(mask("fill"), "", way), ICON_MULTIPLY)
		var/icon/arm = icon(mask("[near]_upper"), "", way)
		arm.Blend(icon(mask("[near]_fore"), "", way), ICON_OVERLAY)
		var/icon/behind = icon(trunk, "", way)
		behind.Shift(way, 1)
		behind.Blend(arm, ICON_MULTIPLY)
		ahead.Blend(behind, ICON_UNDERLAY)
		piece.Insert(ahead, "", dir = way)
	return piece

/// Masks, joints, piece and skirt = the mask of that piece.
var/global/list/limb_masks_kept = null

/// Returns the mask of a piece without the parts a skirt covers: what the filters of cuts_for() leave.
/datum/limb_outfit/proc/mask(part)
	LAZYINITLIST(limb_masks_kept)
	var/skirt = part == "l_skirt" || part == "r_skirt"
	var/key = "\ref[mask_icon] [joints.type] [skirt ? "skirt" : part] [hem] [bare ? 1 : 0]"
	if (limb_masks_kept[key])
		return limb_masks_kept[key]
	var/size = joints.icon_size
	var/icon/M = icon(mask_icon, skirt ? (bare ? "lower_wide" : "lower") : part)
	if (skirt)
		if (hem < size)
			M.DrawBox(null, 1, 1, size, size - hem)
	else if (hem && (part == "r_thigh" || part == "l_thigh" || part == "r_shin" || part == "l_shin"))
		M.DrawBox(null, 1, size + 1 - hem, size, size)
	else if (part == "torso" && bare)
		M.DrawBox(null, 1, 1, size, size - joints.wide_row)
	limb_masks_kept[key] = M
	return M

/// Draws body and the pictures worn on it into one icon for all four ways. Returns null when there is nothing to draw
/// or it would not look the same. Without a body the pictures have to be size pixels wide and high.
/proc/limb_drawn_flat(body, list/pictures, size, is_urgent = FALSE)
	var/icon/flat = body ? limb_four_ways(body, "") : null
	if (body && !flat)
		return null
	// From the lowest layer up, as the players' computers would.
	var/list/order = list()
	var/list/heights = list()
	for (var/mutable_appearance/A as anything in pictures)
		if (!limb_plain(A) || length(A.underlays))
			return null
		var/list/over = list(A)
		for (var/mutable_appearance/N as anything in A.overlays)
			// What is pinned on a garment goes where the garment does, and takes its colour.
			if (!limb_plain(N) || length(N.overlays) || length(N.underlays) || A.color || A.alpha != 255 || A.pixel_x || A.pixel_y || A.pixel_w || A.pixel_z)
				return null
			over += N
		for (var/mutable_appearance/N as anything in over)
			// Nothing shows for a state that is missing from an icon without a nameless one.
			if (!N.icon || (!limb_has_state(N.icon, N.icon_state) && !limb_has_state(N.icon, "")))
				continue
			var/height = max(0, N.layer < 0 ? A.layer : N.layer)
			var/at = heights.len + 1
			while (at > 1 && heights[at - 1] > height)
				at--
			heights.Insert(at, height)
			order.Insert(at, N)
	for (var/mutable_appearance/A as anything in order)
		// icon() takes the first state there is when the one asked for is missing.
		var/icon/I = limb_four_ways(A.icon, limb_has_state(A.icon, A.icon_state) ? A.icon_state : "")
		if (!I)
			return null
		var/x = A.pixel_x + A.pixel_w
		var/y = A.pixel_y + A.pixel_z
		if (!body && (x || y || I.Width() != size || I.Height() != size))
			return null
		if (A.color)
			I.Blend(A.color, ICON_MULTIPLY)
		if (A.alpha != 255)
			I.Blend(rgb(255, 255, 255, A.alpha), ICON_MULTIPLY)
		if (flat)
			flat.Blend(I, ICON_OVERLAY, 1 + x, 1 + y)
		else
			flat = I
		limb_cut_pause(is_urgent ? LIMB_OUTFIT_URGENT_BUSY : LIMB_OUTFIT_BUSY, is_urgent ? 1 : 2)
	return flat

/// Returns TRUE for a picture that can be drawn into another: no filters, no turn, no way of its own.
/proc/limb_plain(mutable_appearance/A)
	if (length(A.filters) || A.render_source || A.render_target || A.blend_mode > BLEND_OVERLAY || A.plane != FLOAT_PLANE || (A.appearance_flags & KEEP_APART))
		return FALSE
	// Without an icon it borrows that of what it lies on. A list of colours is more than a tint.
	if ((!A.icon && A.icon_state) || A.dir != SOUTH || A.maptext || islist(A.color))
		return FALSE
	var/matrix/M = A.transform
	return M.a == 1 && !M.b && !M.c && !M.d && M.e == 1 && !M.f

/// Icon file = its states.
var/global/list/limb_states_kept = null

/// Returns whether an icon has a state. One made while the server runs has no name to keep its states by, and always counts as having it.
/proc/limb_has_state(file, state)
	var/key = "[file]"
	if (!key)
		return TRUE
	LAZYINITLIST(limb_states_kept)
	var/list/lookup = limb_states_kept[key]
	if (!lookup)
		lookup = list()
		for (var/s in icon_states(file))
			lookup[s] = TRUE
		limb_states_kept[key] = lookup
	return !!lookup["[state]"]

/// Cached four-way base icons for static resource files ("file|state" = /icon or FALSE for animated states).
var/global/list/limb_four_ways_cache = null

/// Returns this picture with one for each way, also when it has the same for all of them, or null when it moves.
/proc/limb_four_ways(from, state)
	var/fkey = (!istype(from, /icon) && isfile(from)) ? "[from]" : null
	if (fkey)
		LAZYINITLIST(limb_four_ways_cache)
		var/ckey = "[fkey]|[state]"
		var/cached = limb_four_ways_cache[ckey]
		if (!isnull(cached))
			return cached ? icon(cached) : null
		if (limb_four_ways_cache.len >= LIMB_FOUR_WAYS_KEPT)
			limb_four_ways_cache.Cut(1, LIMB_FOUR_WAYS_KEPT / 2)
		var/icon/I = icon(from, state)
		var/icon/test = icon(I)
		test.DrawBox("#ffffff", 1, 1, 1, 1)
		if (test.GetPixel(1, 1, "", SOUTH, 2))
			limb_four_ways_cache[ckey] = FALSE
			return null
		if (test.GetPixel(1, 1, "", NORTH))
			limb_four_ways_cache[ckey] = I
			return icon(I)
		var/icon/four = new
		var/static/list/four_dirs = null
		if (!four_dirs)
			four_dirs = list(SOUTH, NORTH, EAST, WEST)
		for (var/way in four_dirs)
			four.Insert(I, "", dir = way)
		limb_four_ways_cache[ckey] = four
		return icon(four)
	var/icon/I = icon(from, state)
	var/icon/test = icon(I)
	test.DrawBox("#ffffff", 1, 1, 1, 1)
	if (test.GetPixel(1, 1, "", SOUTH, 2))
		return null
	if (test.GetPixel(1, 1, "", NORTH))
		return I
	var/icon/four = new
	var/static/list/four_dirs = null
	if (!four_dirs)
		four_dirs = list(SOUTH, NORTH, EAST, WEST)
	for (var/way in four_dirs)
		four.Insert(I, "", dir = way)
	return four

// ---- Showing them ----

/obj/effect/limb_rig
	/// What the body wears, and whether the pieces show it cut up instead of through their masks.
	var/tmp/datum/limb_outfit/outfit = null
	var/tmp/cut_up = FALSE
	/// Set once this rig has been shown through masks (so switching to cuts must replace pieces via fresh_piece()).
	var/tmp/was_masked = FALSE
	/// The cut pieces are ready but wait for the pieces to stop moving (show_cuts).
	var/tmp/cuts_due = FALSE
	/// Monotonic token preventing duplicate wait_for_cuts() coroutines across rapid outfit changes.
	var/tmp/cut_wait_run = 0
	/// world.time the pieces' last move ends.
	var/tmp/moving_until = 0
	/// TRUE while a looping gait runs on some pieces (loop_all), until a whole-body move or settle().
	var/tmp/loop_running = FALSE

/// Called after this rig changes between cut-up pieces (is_cut = TRUE) and masked render-source pieces (FALSE).
/obj/effect/limb_rig/proc/on_cut_state_changed(is_cut)
	return

/// Shows outfit O on the pieces: cut up if that is done, and through their masks until then or without one.
/obj/effect/limb_rig/proc/wear(datum/limb_outfit/O)
	var/other = O != outfit
	outfit = O
	if (other)
		cut_wait_run++
	var/ready = O && O.is_ready()
	if (ready && !(other && cuts_wait()))
		show_cuts()
		return
	show_masks()
	if (ready)
		cuts_due = TRUE
	else if (other && O && !O.whole)
		wait_for_cuts(O, cut_wait_run)

/// Changes over to the pieces of outfit O when they are made and every player near has had time to fetch them.
/obj/effect/limb_rig/proc/wait_for_cuts(datum/limb_outfit/O, wait_run = 0)
	set waitfor = FALSE
	var/mob/wearer = owner
	var/obj/effect/limb_source/sent = null
	while (owner && outfit == O && cut_wait_run == wait_run && !O.whole && !O.is_ready())
		if (limb_cuts_full() && !O.icon)
			break
		var/viewed = is_picture && hung && looked >= 0
		var/seen = viewed || watched()
		if (seen)
			O.want(viewed)
		if (O.icon && !sent && seen)
			// Drawn to a hidden picture that nothing uses.
			sent = new(null)
			sent.render_target = "*limbs-sent-\ref[src]"
			sent.icon = O.icon
			sent.icon_state = "torso"
			wearer.vis_contents += sent
		sleep(3)
	if (sent)
		if (wearer && !QDELETED(wearer))
			wearer.vis_contents -= sent
		qdel(sent)
	if (owner && outfit == O && cut_wait_run == wait_run && O.icon)
		show_cuts()

/// TRUE while the pieces move, so that cut pictures have to wait.
/obj/effect/limb_rig/proc/cuts_wait()
	return loop_running || (world.time < moving_until && !(is_picture && !direct_vis))

// A piece whose look changes while an animate() still runs on the player's side keeps drawing the old look until its
// next animate(): a hidden picture that is gone, so trunk, arms, legs and head vanished. The server can't tell when a
// move is over there (a routine's next move may start half a tick early, and messages don't travel evenly), so the cut
// pictures go on new pieces, which nothing ever moved. Those start where the last move ends, so the change waits for
// the pieces to stop or for the start of the next move.
/// Gives the pieces their own pictures, so that nothing has to be cut out while they move.
/obj/effect/limb_rig/proc/show_cuts()
	if (cuts_wait())
		cuts_due = TRUE
		return
	show_cuts_now()

/// Shows cuts that waited for the pieces to stop, if they are still wanted.
/obj/effect/limb_rig/proc/show_due_cuts(notify = TRUE)
	if (!cuts_due)
		return
	cuts_due = FALSE
	if (owner && outfit && outfit.icon && outfit.is_ready())
		show_cuts_now(notify)

/// Swaps the pieces for new ones with the cut pictures at once (or configures them in-place on a fresh rig never shown masked).
/obj/effect/limb_rig/proc/show_cuts_now(notify = TRUE)
	cuts_due = FALSE
	cut_up = TRUE
	struck_exact = FALSE
	var/list/hidden = hidden_pictures()
	if (owner && hidden.len)
		owner.vis_contents -= hidden
	var/replace = was_masked || struck.len > 0
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (!P.mask && !(part == "gear" && outfit.headgear))
			continue
		// Merged or unused skirt pieces stay empty and are pruned from body.vis_contents by sync_pieces().
		if (part == "fill" || (part == "gear" && outfit.headgear) || (!hem && (part == "l_skirt" || part == "r_skirt")))
			P.render_source = null
			P.filters = null
			P.overlays = null
			P.icon = null
			P.icon_state = null
			P.pixel_w = 0
			P.appearance_flags &= ~KEEP_TOGETHER
			continue
		if (replace)
			P = fresh_piece(part, TRUE)
		P.render_source = null
		P.filters = null
		P.overlays = null
		P.pixel_w = 0
		P.appearance_flags &= ~KEEP_TOGETHER
		P.icon = outfit.icon
		P.icon_state = part
	sync_pieces()
	on_cut_state_changed(TRUE)
	if (notify && hung && !paused && is_picture && !direct_vis && can_direct() && owner && !direct_notifying)
		direct_notifying = TRUE
		owner.limbs_view_changed()
		direct_notifying = FALSE

/// Puts a new piece in place of one, with its look and where its last move ends, and returns it.
/obj/effect/limb_rig/proc/fresh_piece(part, skip_vis = FALSE)
	var/obj/effect/limb_piece/old = pieces[part]
	var/obj/effect/limb_piece/P = new old.type(null)
	P.appearance = old.appearance
	P.dir = old.dir // the one part of a look that an appearance leaves out
	P.joint = old.joint
	P.mask = old.mask
	P.insert_before = old.insert_before
	P.insert_offset = old.insert_offset
	P.turning = old.turning
	pieces[part] = P
	if (!skip_vis && (old in body.vis_contents))
		body.vis_contents += P
		body.vis_contents -= old
	qdel(old)
	return P

/// Shows the pieces through their masks. put_on() has put back what goes with the head.
/obj/effect/limb_rig/proc/show_masks()
	cuts_due = FALSE
	was_masked = TRUE
	struck_exact = FALSE
	if (direct_vis)
		to_direct(FALSE)
	ensure_sources()
	var/was_cut = cut_up
	if (cut_up)
		cut_up = FALSE
		for (var/part in pieces)
			var/obj/effect/limb_piece/P = pieces[part]
			if (!P.mask && part != "gear")
				continue
			P.icon = null
			P.icon_state = null
			if (P.mask)
				P.appearance_flags |= KEEP_TOGETHER
				P.render_source = part == "fill" && plain_source ? plain_source.render_target : source.render_target
		var/obj/effect/limb_piece/fill_p = pieces["fill"]
		var/obj/effect/limb_piece/torso_p = pieces["torso"]
		if (fill_p && torso_p)
			animate(fill_p)
			fill_p.transform = torso_p.transform
			fill_p.dir = torso_p.dir
			struck["fill"] = null
		var/obj/effect/limb_piece/gear_p = pieces["gear"]
		var/obj/effect/limb_piece/head_p = pieces["head"]
		if (gear_p && head_p)
			animate(gear_p)
			gear_p.transform = head_p.transform
			gear_p.dir = head_p.dir
			struck["gear"] = null
	if (hung && !direct_vis && owner)
		owner.vis_contents |= hidden_pictures()
	cut()
	sync_pieces()
	if (was_cut)
		on_cut_state_changed(FALSE)

#undef LIMB_OUTFITS_KEPT
#undef LIMB_OUTFITS_MOST
#undef LIMB_OUTFIT_WORN
#undef LIMB_OUTFIT_WORN_URGENT
#undef LIMB_OUTFIT_SENT
#undef LIMB_OUTFIT_BUSY
#undef LIMB_OUTFIT_URGENT_BUSY
#undef LIMB_OUTFIT_PACK_BUSY
#undef LIMB_FOUR_WAYS_KEPT
