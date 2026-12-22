// Moving limbs: arms, legs, trunk and head that move apart from each other, for any body in any clothes.
//
// Somebody is drawn once, dressed as they are, onto a hidden picture (a render target) and shown through
// masks as separate pieces. Only the pieces' transforms are animated, so clothes, hair and held things
// move without one new icon frame. Hats and hair go with the head, held things with the hand.
//
// The pieces hang on the mob (vis_contents), so steps, slides and the game's own animations of the mob
// carry them along. Meanwhile the mob's own picture is see-through (alpha 0).
//
// The game answers three hooks (core/datums/hooks.dm): limb_mask_icon(), limb_joints() and limb_state().
// Until it does, limbs() returns null and nothing here runs. See docs/limbs.md.

/mob
	/// The pieces this mob is drawn with while its limbs move, or null.
	var/tmp/obj/effect/limb_rig/limb_rig = null // owned

/// What somebody looks like now, from core_hooks().limb_state(). Overlay lists hold images or appearances.
/datum/limb_state
	/// The naked body's icon, or an appearance for a body that is more than an icon.
	var/body = null
	/// Overlays drawn into the hidden picture: clothes, belts, wounds.
	var/list/worn = null
	/// Overlays that go with the head: hair, hats, masks.
	var/list/head = null
	/// Images of what each hand holds. The first one decides where it is taken hold of.
	var/list/r_held = null
	var/list/l_held = null
	/// The arms ("r", "l") with a shield strapped to them: it goes with the forearm by its middle and never turns.
	var/list/strapped = null
	/// Those images of worn that may be a skirt, a robe or a long coat. The core reads the hem from their pixels.
	var/list/skirts = null
	/// The layer the body is drawn on.
	var/layer = MOB_LAYER

/// One moving piece of a body.
/obj/effect/limb_piece
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | PIXEL_SCALE
	/// Which joint moves it: a key of /datum/limb_joints/proc/matrices().
	var/tmp/joint = null
	/// Its state in the mask icon, or null for a piece with pictures of its own.
	var/tmp/mask = null

/// The hidden picture the pieces are cut from.
/obj/effect/limb_source
	density = FALSE
	mouse_opacity = 0
	// Without KEEP_TOGETHER the clothes, which carry layers of their own, are drawn beside the picture instead of into it.
	appearance_flags = KEEP_TOGETHER | RESET_ALPHA | RESET_COLOR | RESET_TRANSFORM
	vis_flags = VIS_INHERIT_PLANE

/// Holds every piece, so that a flip, a spin or a hop moves them all at once.
/obj/effect/limb_body
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE

/// The spot of shade under somebody who is off the ground.
/obj/effect/limb_shadow
	icon_state = "shadow"
	density = FALSE
	mouse_opacity = 0
	alpha = 0
	color = "#000000"
	vis_flags = VIS_INHERIT_PLANE

/obj/effect/limb_rig
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | RESET_ALPHA | PIXEL_SCALE
	var/tmp/mob/owner = null // holder
	var/tmp/datum/limb_joints/joints = null
	/// The game's masks: one state per piece.
	var/tmp/mask_icon = null
	var/tmp/obj/effect/limb_source/source = null // owned
	/// A second picture without the skirt, for the forearms of somebody whose skirt covers their hands.
	var/tmp/obj/effect/limb_source/bare_source = null // owned
	var/tmp/obj/effect/limb_body/body = null // owned
	var/tmp/obj/effect/limb_shadow/shadow = null // owned
	/// Piece name = /obj/effect/limb_piece
	var/tmp/list/pieces = null
	var/tmp/facing = SOUTH
	var/tmp/base_layer = MOB_LAYER
	/// The last pose sent to the players.
	var/tmp/list/pose = null
	/// First row from the top under the hem of a skirt or long coat, or 0 for trousers; wide when it covers the hands.
	var/tmp/hem = 0
	var/tmp/wide = FALSE
	/// The mob's own alpha, given back when the rig goes.
	var/tmp/kept_alpha = 255
	/// What the rig is doing: a LIMBS_ define or one of the game's own.
	var/tmp/mode = LIMBS_IDLE
	/// Raised whenever something new starts, which ends the loop of what went on before.
	var/tmp/run = 0
	/// How far a held thing turns with the forearm, 0 to 1. Less than 0 leaves it with the trunk, as a wheel in front of a driver.
	var/tmp/grip = 1
	/// How far it turns back as an arm is raised to the side, seen from the front or back; null to go by grip there too.
	var/tmp/wrist = null
	/// "r" and "l" = list(x, y) of where a held thing is taken hold of, for the way the body faces.
	var/tmp/list/holds = null
	var/tmp/list/held_images = null
	var/tmp/list/strapped = null
	/// The routine going on, its beat in tenths of a second and when its round began.
	var/tmp/datum/limb_routine/routine = null
	var/tmp/beat = 4
	var/tmp/round_start = 0
	/// Most degrees a piece turns in one straight tween. Longer turns are split so that joints stay together.
	var/tmp/tween_degrees = 30
	/// Tenths of a second the rig stays after the limbs come to rest, in case they move again.
	var/tmp/linger = 6

/// Returns this mob's rig, made now if need be, or null when the game has no limbs for it.
/mob/proc/limbs()
	if (limb_rig)
		return limb_rig
	if (gc_destroyed)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	var/masks = hooks.limb_mask_icon(src)
	if (!masks)
		return null
	var/datum/limb_state/state = hooks.limb_state(src)
	var/datum/limb_joints/joints = hooks.limb_joints(src)
	if (!state || !joints)
		return null
	return new /obj/effect/limb_rig(null, src, masks, joints, state)

/// Draws the limbs again from what this mob wears and holds now. The game calls it when that changes.
/mob/proc/limbs_dress()
	if (!limb_rig)
		return
	var/datum/limb_state/state = core_hooks().limb_state(src)
	if (state)
		limb_rig.dress(state)
	else
		qdel(limb_rig)

/obj/effect/limb_rig/New(loc, mob/M, masks, datum/limb_joints/new_joints, datum/limb_state/state)
	..(null)
	owner = M
	name = M.name
	joints = new_joints
	mask_icon = masks
	facing = limb_facing(M.dir)
	base_layer = state.layer
	layer = base_layer
	pose = list()
	pieces = list()
	source = new(null)
	source.render_target = "*limbs-\ref[src]"
	bare_source = new(null)
	bare_source.render_target = "*limbs-bare-\ref[src]"
	body = new(null)
	shadow = new(null)
	shadow.icon = masks
	shadow.layer = base_layer - 0.001
	vis_contents += list(shadow, body)
	for (var/part in list("fill", "torso", "skirt", "head", "gear", "r_upper", "r_fore", "r_held", "l_upper", "l_fore", "l_held", "r_thigh", "r_shin", "l_thigh", "l_shin"))
		var/obj/effect/limb_piece/P = new(null)
		P.joint = part == "gear" ? "head" : part
		if (part != "gear" && part != "r_held" && part != "l_held")
			P.mask = part == "skirt" ? "lower" : part
			P.render_source = source.render_target
		pieces[part] = P
		body.vis_contents += P
	dress(state)
	face(facing)
	M.limb_rig = src
	kept_alpha = M.alpha
	M.vis_contents += list(source, bare_source, src)
	M.alpha = 0
	RegisterSignal(M, COMSIG_QDELETING, PROC_REF(on_owner_gone))

/obj/effect/limb_rig/proc/on_owner_gone(datum/D)
	SIGNAL_HANDLER
	qdel(src)

/obj/effect/limb_rig/Destroy(force = FALSE)
	run++
	end_routine()
	if (owner)
		UnregisterSignal(owner, COMSIG_QDELETING)
		owner.vis_contents -= list(source, bare_source, src)
		if (owner.limb_rig == src)
			owner.limb_rig = null
			owner.alpha = kept_alpha
		owner = null
	vis_contents.Cut()
	body.vis_contents.Cut()
	for (var/part in pieces)
		qdel(pieces[part])
	pieces = null
	held_images = null
	qdel(body)
	qdel(shadow)
	qdel(source)
	qdel(bare_source)
	body = null
	shadow = null
	source = null
	bare_source = null
	return ..()

/// Draws the hidden picture and the head and hand pieces from how the mob looks.
/obj/effect/limb_rig/proc/dress(datum/limb_state/state)
	if (isicon(state.body) || istext(state.body) || isfile(state.body))
		source.icon = state.body
	else
		source.appearance = state.body
		source.appearance_flags = initial(source.appearance_flags)
		source.vis_flags = initial(source.vis_flags)
		source.render_target = "*limbs-\ref[src]"
	source.dir = facing
	source.overlays = state.worn
	set_overlays("gear", state.head)
	set_overlays("r_held", state.r_held)
	set_overlays("l_held", state.l_held)
	held_images = list("r" = length(state.r_held) ? state.r_held[1] : null, "l" = length(state.l_held) ? state.l_held[1] : null)
	strapped = state.strapped
	find_holds()
	var/new_hem = joints.hem_of(state.skirts)
	var/list/over_hands = joints.over_hands(state.skirts)
	var/new_wide = length(over_hands) > 0
	bare_source.icon = new_wide ? source.icon : null
	bare_source.overlays = new_wide ? state.worn - over_hands : null
	if (new_hem != hem || new_wide != wide)
		hem = new_hem
		wide = new_wide
		cut()

/obj/effect/limb_rig/proc/set_overlays(part, list/pictures)
	var/obj/effect/limb_piece/P = pieces[part]
	P.overlays = pictures

/// Notes where each held thing is taken hold of, for the way the body faces.
/obj/effect/limb_rig/proc/find_holds()
	holds = list()
	for (var/s in held_images)
		var/image/I = held_images[s]
		if (istype(I))
			holds[s] = (s in strapped) ? limb_hold_middle(I, facing, joints.icon_size) : limb_hold(I, facing, joints.hand_x(s, facing), joints.fist_y, joints.icon_size)

/// Hides or shows what the hands hold, for a movement that needs them free.
/obj/effect/limb_rig/proc/show_held(shown)
	for (var/part in list("r_held", "l_held"))
		var/obj/effect/limb_piece/P = pieces[part]
		P.alpha = shown ? 255 : 0

/// Sets every piece's masks for the way the body faces.
/obj/effect/limb_rig/proc/cut()
	var/side = facing & (EAST | WEST)
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (!P.mask)
			continue
		// The near arm's gap in the trunk is filled from the clothes just in front of it.
		var/shift = part == "fill" && side ? (facing == EAST ? joints.fill_shift : -joints.fill_shift) : 0
		var/list/cuts = list(filter(type = "alpha", icon = icon(mask_icon, part == "skirt" && wide ? "lower_wide" : P.mask, facing), x = shift))
		P.pixel_x = -shift
		switch (part)
			if ("r_fore", "l_fore")
				P.render_source = wide ? bare_source.render_target : source.render_target
			if ("r_thigh", "l_thigh", "r_shin", "l_shin")
				// Legs show under the hem, the skirt over it.
				if (hem)
					cuts += filter(type = "alpha", icon = icon(mask_icon, "solid", SOUTH), y = -hem)
			if ("skirt")
				cuts += filter(type = "alpha", icon = icon(mask_icon, "solid", SOUTH), y = joints.icon_size - hem)
				P.alpha = hem ? 255 : 0
			if ("torso")
				// A wide skirt's own piece has everything from the hands down.
				if (wide)
					cuts += filter(type = "alpha", icon = icon(mask_icon, "solid", SOUTH), y = joints.icon_size - joints.wide_row)
		P.filters = cuts

/// Turns the body: picks the masks, the pictures and which pieces lie in front.
/obj/effect/limb_rig/proc/face(new_dir)
	facing = new_dir
	source.dir = new_dir
	bare_source.dir = new_dir
	find_holds()
	var/list/order
	switch (new_dir)
		if (NORTH)
			order = list("r_held", "l_held", "r_fore", "l_fore", "r_upper", "l_upper", "r_thigh", "l_thigh", "r_shin", "l_shin", "fill", "torso", "skirt", "head", "gear")
		if (EAST)
			order = list("l_thigh", "l_shin", "l_held", "l_upper", "l_fore", "r_thigh", "r_shin", "fill", "torso", "skirt", "head", "gear", "r_upper", "r_fore", "r_held")
		if (WEST)
			order = list("r_thigh", "r_shin", "r_held", "r_upper", "r_fore", "l_thigh", "l_shin", "fill", "torso", "skirt", "head", "gear", "l_upper", "l_fore", "l_held")
		else
			order = list("r_thigh", "l_thigh", "r_shin", "l_shin", "fill", "torso", "skirt", "head", "gear", "r_upper", "l_upper", "r_fore", "l_fore", "r_held", "l_held")
	for (var/i = 1 to order.len)
		var/obj/effect/limb_piece/P = pieces[order[i]]
		P.dir = new_dir
		P.layer = base_layer + i * 0.0001
		// Side on, the far arm and leg are copies of the near ones, a little darker.
		P.color = (new_dir & (EAST | WEST)) && i <= 5 && P.mask ? "#c4c4c4" : null
	cut()

/// Returns every joint's transform for a pose of this body.
/obj/effect/limb_rig/proc/matrices(list/P)
	return joints.matrices(P, facing, holds, grip, strapped, wrist)

/// Moves every piece from the last pose to a new one over time (tenths of a second). A null target holds the pose.
/obj/effect/limb_rig/proc/strike(list/target, time, kind)
	if (!target)
		return
	var/list/from = pose.Copy()
	// A finished flip starts the next move from upright instead of unwinding.
	if (abs(from["spin"]) >= 360)
		from["spin"] %= 360
	var/widest = abs(target["spin"] - from["spin"])
	for (var/s in list("r", "l"))
		for (var/list/bend in list(list("arm", "elbow"), list("leg", "knee")))
			var/upper = target["[s]_[bend[1]]"] - from["[s]_[bend[1]]"]
			widest = max(widest, abs(upper), abs(upper + target["[s]_[bend[2]]"] - from["[s]_[bend[2]]"]))
	var/steps = max(kind == "line" ? 1 : 4, round(widest / tween_degrees) + 1)
	var/list/keys = from | target
	var/list/tracks = list()
	for (var/i = 1 to steps)
		var/t = limb_ease(i / steps, kind)
		var/list/between = list()
		for (var/k in keys)
			between[k] = from[k] + (target[k] - from[k]) * t
		// "steady" says how the legs are worked out, so it is never halfway.
		between["steady"] = target["steady"]
		tracks += list(matrices(between))
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		limb_track(P, tracks, P.joint, time / steps)
	limb_track(body, tracks, "body", time / steps)
	if (from["hop"] || target["hop"])
		animate(shadow, alpha = target["hop"] > 3 ? 90 : 0, transform = matrix() * max(0.5, 1 - target["hop"] * 0.012), time = time)
	if (from["x"] != target["x"] || from["y"] != target["y"])
		animate(src, pixel_w = target["x"], pixel_z = target["y"], time = time)
	pose = target

/// Animates one piece through its transforms, an even share of time each.
/proc/limb_track(atom/movable/P, list/tracks, joint, time)
	for (var/i = 1 to tracks.len)
		var/list/at = tracks[i]
		if (i == 1)
			animate(P, transform = at[joint], time = time)
		else
			animate(transform = at[joint], time = time)

/// Puts every piece at the last pose at once, after a turn.
/obj/effect/limb_rig/proc/settle()
	var/list/at = matrices(pose)
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		animate(P)
		P.transform = at[P.joint]
	animate(body)
	body.transform = at["body"]

/// Turns to the way the mob faces, if it has turned. Returns TRUE when it had.
/obj/effect/limb_rig/proc/follow_facing()
	var/way = limb_facing(owner.dir)
	if (way == facing)
		return FALSE
	face(way)
	settle()
	return TRUE

/// Starts something new: ends what went on before and returns the run number, which stays the rig's while this goes on.
/obj/effect/limb_rig/proc/start(new_mode, hold = 1, new_wrist = null)
	. = ++run
	end_routine()
	show_held(TRUE)
	mode = new_mode
	grip = hold
	wrist = new_wrist

/// Brings the limbs to rest and drops the rig a little later, unless something moves them first.
/obj/effect/limb_rig/proc/rest(time = 1.5)
	set waitfor = FALSE
	var/me = start(LIMBS_IDLE)
	strike(list(), time, "out")
	sleep(time)
	for (var/left = linger, left > 0, left -= 1)
		if (run != me)
			return
		follow_facing()
		sleep(1)
	if (run == me)
		qdel(src)

/// Plays one movement, a list of list(time, easing, pose), then rests.
/obj/effect/limb_rig/proc/once(list/moves, hold = 1, new_wrist = null)
	set waitfor = FALSE
	var/me = start(LIMBS_ONCE, hold, new_wrist)
	follow_facing()
	for (var/list/move in moves)
		strike(move[3], move[1], move[2])
		sleep(move[1])
		if (run != me)
			return
	rest(3)

/// Something that goes on in rounds until it is stopped: a dance, a kind of work. One datum may serve several
/// rigs at once, which then keep time together.
/datum/limb_routine
	/// How far held things turn with the forearm, and whether they are put out of sight.
	var/hold = 1
	/// How far they turn back as an arm is raised to the side, seen from the front or back (0.3 suits a dance); null to go by hold.
	var/wrist = null
	var/hands_free = FALSE

/// Returns one round for this rig, as a list of list(beats, easing, way to face or 0, pose or null to hold still, cue or nothing).
/datum/limb_routine/proc/round_for(obj/effect/limb_rig/R)
	return null

/// TRUE while this rig can go on. Asked before every move.
/datum/limb_routine/proc/can_go_on(obj/effect/limb_rig/R)
	return TRUE

/// A move with a cue began: a sound, a puff of dust, a step to the next tile.
/datum/limb_routine/proc/on_cue(obj/effect/limb_rig/R, cue)
	return

/// This rig has left the routine.
/datum/limb_routine/proc/left_by(obj/effect/limb_rig/R)
	return

/obj/effect/limb_rig/proc/end_routine()
	var/datum/limb_routine/was = routine
	routine = null
	if (was)
		was.left_by(src)

/// Goes through a routine's rounds until something stops it. new_beat is in tenths of a second and need not be a
/// whole number of ticks. Everybody given the same start_at (a world.time) moves together.
/obj/effect/limb_rig/proc/perform(datum/limb_routine/what, new_beat = 4, start_at = 0)
	set waitfor = FALSE
	var/me = start(LIMBS_ROUTINE, what.hold, what.wrist)
	routine = what
	beat = max(0.1, new_beat)
	show_held(!what.hands_free)
	// Every move ends at a time counted from the start, so an uneven beat never drifts.
	var/at = start_at || world.time
	while (run == me)
		var/list/moves = what.round_for(src)
		var/beats = 0
		for (var/list/move in moves)
			beats += move[1]
		if (beats <= 0)
			rest()
			return
		// A server that fell far behind starts afresh instead of rushing to catch up.
		if (world.time > at + beats * beat)
			at = world.time
		round_start = at
		for (var/list/move in moves)
			var/end = at + move[1] * beat
			at = end
			if (end <= world.time)
				continue
			while (world.time < end - move[1] * beat - world.tick_lag / 2)
				sleep(world.tick_lag)
				if (run != me)
					return
			if (!what.can_go_on(src))
				if (run == me)
					rest()
				return
			if (move[3] && move[3] != facing)
				face(move[3])
				settle()
			strike(move[4], end - world.time, move[2])
			if (move.len > 4 && move[5])
				what.on_cue(src, move[5])
				if (run != me)
					return
			sleep(max(world.tick_lag, end - world.time))
			if (run != me)
				return
		// A round shorter than a tick still gives way.
		if (world.time >= at)
			sleep(0)

// What a picture's own pixels say. Each is read once.

/// "kind-icon-state" = what was read from it.
var/global/list/limb_icon_facts = null

/// Returns list(x, y), from the middle of the icon, of where a held thing is held: the hand at hand_x, hand_y if its
/// picture reaches that, else its nearest spot, or null. Side on, the far hand's thing is drawn some way from that hand, so it has to turn about
/// its own handle.
/proc/limb_hold(image/I, facing, hand_x, hand_y, size = 32)
	if (!I.icon)
		return null
	LAZYINITLIST(limb_icon_facts)
	var/key = "hold-\ref[I.icon]-[I.icon_state]-[facing]-[hand_x]-[hand_y]-[I.pixel_x]-[I.pixel_y]"
	if (isnull(limb_icon_facts[key]))
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/middle = (size + 1) / 2
		var/at_x = round(hand_x + middle - I.pixel_x)
		var/at_y = round(hand_y + middle - I.pixel_y)
		var/best = 1000
		var/list/found = list()
		for (var/ring = 0 to 12)
			if (ring * ring >= best)
				break
			for (var/dx = -ring to ring)
				for (var/dy = -ring to ring step (abs(dx) == ring ? 1 : max(1, ring * 2)))
					var/far = dx * dx + dy * dy
					if (far < best && at_x + dx > 0 && at_y + dy > 0 && held.GetPixel(at_x + dx, at_y + dy))
						best = far
						found = list(at_x + dx - middle + I.pixel_x, at_y + dy - middle + I.pixel_y)
		// Pictures leave out the part of the handle inside the fist, so one this near is held right where the hand is.
		if (best <= 12)
			found = list(hand_x, hand_y)
		limb_icon_facts[key] = found
	var/list/found = limb_icon_facts[key]
	return found.len ? found : null

/// Returns list(x, y), from the middle of the icon, of the middle of a held thing's picture, or null.
/proc/limb_hold_middle(image/I, facing, size = 32)
	if (!I.icon)
		return null
	LAZYINITLIST(limb_icon_facts)
	var/key = "middle-\ref[I.icon]-[I.icon_state]-[facing]-[I.pixel_x]-[I.pixel_y]"
	if (isnull(limb_icon_facts[key]))
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/middle = (size + 1) / 2
		var/sum_x = 0
		var/sum_y = 0
		var/many = 0
		for (var/px = 1 to size)
			for (var/py = 1 to size)
				if (held.GetPixel(px, py))
					sum_x += px
					sum_y += py
					many++
		limb_icon_facts[key] = many ? list(round(sum_x / many, 0.5) - middle + I.pixel_x, round(sum_y / many, 0.5) - middle + I.pixel_y) : list()
	var/list/found = limb_icon_facts[key]
	return found.len ? found : null

/// Returns the first row from the top under the longest skirt among these images, or 0 for none. Trousers show a
/// gap between the legs; a skirt, a robe or a long coat does not.
/datum/limb_joints/proc/hem_of(list/garments)
	. = 0
	for (var/image/I in garments)
		if (!I.icon)
			continue
		LAZYINITLIST(limb_icon_facts)
		var/key = "hem-[type]-\ref[I.icon]-[I.icon_state]"
		if (isnull(limb_icon_facts[key]))
			var/icon/garment = icon(I.icon, I.icon_state, SOUTH, 1)
			var/found = 0
			for (var/row = hem_from to hem_to)
				if (!garment.GetPixel(hem_columns[1], icon_size - row) || !garment.GetPixel(hem_columns[2], icon_size - row))
					break
				found = row + 1
			limb_icon_facts[key] = found
		. = max(., limb_icon_facts[key])

/// Returns those of these images that cover both hands of somebody standing, which only a wide skirt does.
/datum/limb_joints/proc/over_hands(list/garments)
	. = list()
	for (var/image/I in garments)
		if (!I.icon)
			continue
		LAZYINITLIST(limb_icon_facts)
		var/key = "hands-[type]-\ref[I.icon]-[I.icon_state]"
		if (isnull(limb_icon_facts[key]))
			var/icon/garment = icon(I.icon, I.icon_state, SOUTH, 1)
			var/row = icon_size - wide_row + 1
			limb_icon_facts[key] = garment.GetPixel(hand_columns[1], row) && garment.GetPixel(hand_columns[2], row) ? TRUE : FALSE
		if (limb_icon_facts[key])
			. += I
