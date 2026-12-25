// Moving limbs seen from between two quarters (limb_views.dm has the quarters themselves).
//
// A character's icon has four ways and a pose is drawn for the front or for the side, so a rig shows one of four sides. A
// player whose view is turned by, say, 30 degrees sees something between two of them. That is put together from the rigs for
// the quarters next to it: each joint goes where the two place it in space, and the pieces' pictures are turned to that angle
// (limb_between_cuts.dm). Those two rigs go through every pose as always, so whatever moves the limbs need not know of this.
//
// The two are told apart from it by tell(): each says what it has just done, and once both have, the view does the same.
// The game asks for a view with seen_between(). It has none yet while the pictures are made and sent to the players, and none
// at all for somebody whose outfit can't be cut: the nearest quarter (seen_from()) is shown then.
//
// Somebody who stands still has no rig. They get one picture of the whole body and what they hold (/obj/effect/limb_still).

/// Tenths of a second a view is kept after the last player looked from there.
#define LIMB_BETWEEN_KEPT 20
/// Tenths of a second an outfit that nobody can see any more is still waited for.
#define LIMB_BETWEEN_PATIENCE 100

/mob
	/// The pictures of this mob standing still, seen from between two quarters.
	var/tmp/list/limb_stills = null // owned
	/// Degrees past a quarter that pictures of its outfit are being waited for.
	var/tmp/list/limb_views_due = null
	/// world.time before which there is no use in trying to show this mob from between: its outfit can't be cut.
	var/tmp/limb_views_after = 0

/// Called when players who look from between two quarters may have to be shown something else: a view can be shown now that could not before, or one is gone. The game overrides it.
/mob/proc/limbs_view_changed()
	return

/// Returns the hidden picture (a render_target) of this mob for players whose map is turned by so many degrees, any number of them, or null when only the quarters can be shown now. The game calls it for as long as one of them looks. top is the degrees their client itself turns pictures by, and who a text of its own for each of them.
/mob/proc/limbs_seen_between(degrees, top = 0, who = null)
	degrees = ((degrees %% 360) + 360) %% 360
	var/past = degrees %% 90
	if (!past)
		return null
	if (limb_rig)
		var/obj/effect/limb_between/V = limb_rig.seen_between(degrees, top, who)
		return V?.render_target
	for (var/obj/effect/limb_still/S in limb_stills)
		if (S.by == degrees && (S.top == top || limb_only_looker(S.lookers, who)))
			if (S.top != top)
				S.top = top
				S.face(TRUE)
			S.look(who)
			return S.render_target
	if ((past in limb_views_due) || world.time < limb_views_after)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	var/mask_icon = hooks.limb_mask_icon(src)
	var/datum/limb_joints/joints = hooks.limb_joints(src)
	var/datum/limb_state/state = mask_icon && joints ? hooks.limb_state(src) : null
	if (!state)
		return null
	var/datum/limb_outfit/O = limb_outfit_of(state, joints.over_hands(state.skirts), mask_icon, joints, joints.hem_of(state.skirts))
	if (!O || O.whole)
		limb_views_after = world.time + LIMB_BETWEEN_PATIENCE
		return null
	var/icon = O.icon ? O.between_icon(past) : null
	if (!icon)
		limbs_wait_between(O, past)
		return null
	var/obj/effect/limb_still/S = new(null, src, O, state, degrees, top, icon)
	S.look(who)
	return S.render_target

/// Notes in lookers, a list of who = when, that who looks now, and returns that list.
/proc/limb_note_looker(list/lookers, who)
	. = lookers || list()
	.[who || "nobody"] = world.time

/// Returns whether nobody but who has looked lately.
/proc/limb_only_looker(list/lookers, who)
	for (var/other in lookers)
		if (other != who && world.time <= lookers[other] + LIMB_BETWEEN_KEPT)
			return FALSE
	return !!who

/// Has the pictures of outfit O for so many degrees past a quarter made and sent to the players near, and then tells the game to ask again.
/mob/proc/limbs_wait_between(datum/limb_outfit/O, past)
	set waitfor = FALSE
	if (past in limb_views_due)
		return
	LAZYADD(limb_views_due, past)
	var/obj/effect/limb_source/sent = null
	var/icon = null
	var/until = world.time + LIMB_BETWEEN_PATIENCE
	while (!gc_destroyed && !O.whole && world.time < until)
		if (O.icon)
			icon = O.between_icon(past)
			if (icon)
				break
			until = max(until, world.time + LIMB_BETWEEN_PATIENCE / 2)
		else
			O.want()
			if (O.due)
				until = world.time + LIMB_BETWEEN_PATIENCE // in line behind others
		var/list/made = O.between?["[past]"]
		if (made && !sent)
			sent = new(null)
			sent.render_target = "*limbs-between-sent-\ref[src]-[past]"
			sent.icon = made[1]
			sent.icon_state = "torso-[SOUTH]"
			vis_contents += sent
		sleep(3)
	if (sent)
		vis_contents -= sent
		qdel(sent)
	LAZYREMOVE(limb_views_due, past)
	if (!gc_destroyed && icon)
		limbs_view_changed()

/// Brings the pictures of somebody who stands still up to date when they turn. The game calls it.
/mob/proc/limbs_turned()
	for (var/obj/effect/limb_still/S in limb_stills)
		S.face()

/// Lets go of the pictures of somebody who stands still: something moves their limbs now.
/mob/proc/limbs_drop_stills()
	for (var/obj/effect/limb_still/S in limb_stills?.Copy())
		qdel(S)

/// Somebody who stands still, seen from between two quarters.
/obj/effect/limb_still
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | KEEP_APART | PIXEL_SCALE
	var/tmp/mob/owner = null // holder
	var/tmp/datum/limb_outfit/outfit = null
	/// How far clockwise the map is turned for the players it is for, and how far the client turns pictures itself.
	var/tmp/by = 0
	var/tmp/top = 0
	var/tmp/facing = 0
	/// Images of what each hand holds.
	var/tmp/list/r_held = null
	var/tmp/list/l_held = null
	/// When a player last looked from here, and who = when each did.
	var/tmp/looked = 0
	var/tmp/list/lookers = null

/obj/effect/limb_still/New(loc, mob/M, datum/limb_outfit/O, datum/limb_state/state, degrees, turned, icon/made)
	..(null)
	owner = M
	outfit = O
	by = degrees
	top = turned
	icon = made
	name = M.name
	looked = world.time
	render_target = "*limb-still-\ref[src]"
	take(state)
	face()
	LAZYADD(M.limb_stills, src)
	M.vis_contents += src
	RegisterSignal(M, COMSIG_QDELETING, PROC_REF(on_owner_gone))
	wait_for_end()

/obj/effect/limb_still/Destroy(force = FALSE)
	if (owner)
		UnregisterSignal(owner, COMSIG_QDELETING)
		LAZYREMOVE(owner.limb_stills, src)
		owner.vis_contents -= src
		owner = null
	outfit = null
	r_held = null
	l_held = null
	return ..()

/obj/effect/limb_still/proc/on_owner_gone(datum/D)
	SIGNAL_HANDLER
	qdel(src)

/// Notes that a player looks from here.
/obj/effect/limb_still/proc/look(who)
	looked = world.time
	lookers = limb_note_looker(lookers, who)
	face()

/// Goes once nobody has looked for a while.
/obj/effect/limb_still/proc/wait_for_end()
	set waitfor = FALSE
	while (owner && world.time <= looked + LIMB_BETWEEN_KEPT)
		sleep(LIMB_BETWEEN_KEPT)
	if (owner)
		qdel(src)

/obj/effect/limb_still/proc/take(datum/limb_state/state)
	filters = state.filters
	r_held = state.r_held
	l_held = state.l_held

/// Takes up what the body wears and holds now. Other clothes end it, until there are pictures of those.
/obj/effect/limb_still/proc/look_again()
	var/datum/limb_state/state = core_hooks().limb_state(owner)
	if (state)
		var/datum/limb_joints/J = outfit.joints
		if (limb_outfit_of(state, J.over_hands(state.skirts), outfit.mask_icon, J, J.hem_of(state.skirts)) == outfit)
			take(state)
			face(TRUE)
			return
	var/mob/M = owner
	qdel(src)
	M.limbs_view_changed()

/// Turns the body the way its owner faces now.
/obj/effect/limb_still/proc/face(again = FALSE)
	var/quarter = round(by / 90) * 90
	var/way = turn(limb_facing(owner.dir), quarter)
	if (way == facing && !again)
		return
	facing = way
	icon_state = "whole-[way]"
	// What is held shows as from the side, where the hand is from here.
	var/next = turn(way, 90)
	var/side = (way & (EAST | WEST)) ? way : next
	var/datum/limb_joints/J = outfit.joints
	dir = turn(side, -top)
	var/w1 = cos(by - quarter)
	var/w2 = sin(by - quarter)
	overlays.Cut()
	underlays.Cut()
	for (var/s in list("r", "l"))
		var/shift = w1 * (J.joint_x("elbow", s, way) - J.joint_x("middle", s, way)) + w2 * (J.joint_x("elbow", s, next) - J.joint_x("middle", s, next)) - J.joint_x("elbow", s, side)
		var/near = s == (side == EAST ? "r" : "l")
		var/list/shown = list()
		for (var/thing in (s == "r" ? r_held : l_held))
			var/mutable_appearance/A = new(thing)
			A.pixel_w += shift
			A.layer = FLOAT_LAYER
			shown += A
		if (!shown.len)
			continue
		if (near)
			overlays += shown
		else
			underlays = shown

/obj/effect/limb_rig
	/// The views between two quarters: the first rig has them.
	var/tmp/list/betweens = null // owned
	/// Set while this rig does something the views between are not to follow.
	var/tmp/quiet = FALSE

/// Returns the view for players whose map is turned by so many degrees, any number of them, or null when it can't be shown now. The game calls it for as long as one of them looks. top is the degrees their client itself turns pictures by.
/obj/effect/limb_rig/proc/seen_between(degrees, top = 0, who = null)
	if (!owner || by)
		return null
	degrees = ((degrees %% 360) + 360) %% 360
	for (var/obj/effect/limb_between/V in betweens)
		if (V.by == degrees && (V.top == top || limb_only_looker(V.lookers, who)))
			if (V.top != top)
				V.turn_top(top)
			V.looked = world.time
			V.lookers = limb_note_looker(V.lookers, who)
			return V
	var/quarter = round(degrees / 90) * 90
	var/past = degrees - quarter
	if (!past || !outfit || outfit.whole)
		return null
	var/icon = outfit.icon ? outfit.between_icon(past) : null
	if (!icon)
		owner.limbs_wait_between(outfit, past)
		return null
	var/obj/effect/limb_rig/first = side_rig(quarter)
	var/obj/effect/limb_rig/second = side_rig((quarter + 90) % 360)
	if (!first || !second || first == second || first.outfit != second.outfit)
		return null
	var/obj/effect/limb_between/V = new(null, src, first, second, degrees, top, icon)
	V.lookers = limb_note_looker(null, who)
	LAZYADD(betweens, V)
	V.take_up()
	return V

/// Returns the rig for a quarter, which no player gets if it had to be made for this.
/obj/effect/limb_rig/proc/side_rig(degrees)
	if (!degrees)
		return src
	for (var/obj/effect/limb_rig/V in views)
		if (V.by == degrees)
			V.needed = world.time
			return V
	var/obj/effect/limb_rig/V = seen_from(degrees)
	if (V == src)
		return null
	V.looked = -1000
	V.needed = world.time
	V.hang(FALSE)
	return V

/// Tells the views that go by this rig what it has just done.
/obj/effect/limb_rig/proc/tell(what, list/how = null)
	var/obj/effect/limb_rig/main = by ? owner?.limb_rig : src
	if (!main || !main.betweens || quiet)
		return
	for (var/obj/effect/limb_between/V in main.betweens.Copy())
		if (V.first == src || V.second == src)
			V.hear(src, what, how)

/obj/effect/limb_between
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | KEEP_APART | RESET_ALPHA | PIXEL_SCALE
	var/tmp/obj/effect/limb_rig/main = null // holder
	/// The rigs for the quarters before and after it, and which of them sees the body from the side.
	var/tmp/obj/effect/limb_rig/first = null // holder: they go when main does
	var/tmp/obj/effect/limb_rig/second = null // holder: they go when main does
	var/tmp/obj/effect/limb_rig/side = null // holder: they go when main does
	/// How far clockwise the map is turned for the players it is for, how far that is past the first quarter, and how far the client turns pictures itself.
	var/tmp/by = 0
	var/tmp/past = 0
	var/tmp/top = 0
	/// How much of a place across counts from each of the two.
	var/tmp/w1 = 1
	var/tmp/w2 = 0
	var/tmp/datum/limb_outfit/outfit = null
	var/tmp/obj/effect/limb_body/body = null // owned
	var/tmp/obj/effect/limb_shadow/shadow = null // owned
	/// Piece name = /obj/effect/limb_piece
	var/tmp/list/pieces = null // owned
	/// Piece name = the transform it was last sent to, or null.
	var/tmp/list/struck = null
	/// What each of the two did that the other hasn't yet, as list(what, how), and when.
	var/tmp/list/heard_first = null
	var/tmp/list/heard_second = null
	var/tmp/heard_at = 0
	/// When a player last looked from here, and who = when each did.
	var/tmp/looked = 0
	var/tmp/list/lookers = null

/obj/effect/limb_between/New(loc, obj/effect/limb_rig/rig, obj/effect/limb_rig/one, obj/effect/limb_rig/two, degrees, turned, icon/made)
	..(null)
	main = rig
	first = one
	second = two
	by = degrees
	past = (degrees - one.by + 360) %% 360
	top = turned
	w1 = cos(past)
	w2 = sin(past)
	name = rig.name
	looked = world.time
	outfit = one.outfit
	render_target = "*limb-between-\ref[src]"
	heard_first = list()
	heard_second = list()
	pieces = list()
	struck = list()
	body = new(null)
	shadow = new(null)
	shadow.icon = rig.mask_icon
	vis_contents += list(shadow, body)
	for (var/part in list("fill", "torso", "l_skirt", "r_skirt", "head", "r_upper", "r_fore", "r_held", "l_upper", "l_fore", "l_held", "r_thigh", "r_shin", "l_thigh", "l_shin"))
		var/obj/effect/limb_piece/P = new(null)
		P.joint = part
		if (part != "r_held" && part != "l_held")
			P.icon = made
			P.appearance_flags &= ~KEEP_TOGETHER
			P.mask = part
		pieces[part] = P
		body.vis_contents += P
	if (!outfit.headgear)
		// Something on the head that is no plain picture is shown as from the side.
		var/obj/effect/limb_piece/P = new(null)
		P.joint = "head"
		pieces["gear"] = P
		body.vis_contents += P
	rig.owner.vis_contents += src

/obj/effect/limb_between/Destroy(force = FALSE)
	if (main)
		LAZYREMOVE(main.betweens, src)
		if (main.owner)
			main.owner.vis_contents -= src
	main = null
	first = null
	second = null
	side = null
	outfit = null
	vis_contents.Cut()
	body.vis_contents.Cut()
	for (var/part in pieces)
		qdel(pieces[part])
	pieces = null
	qdel(body)
	qdel(shadow)
	body = null
	shadow = null
	return ..()

/// Keeps the rigs this view goes by, or ends it when nobody has looked for a while.
/obj/effect/limb_between/proc/keep()
	if (world.time > looked + LIMB_BETWEEN_KEPT)
		qdel(src)
		return
	for (var/obj/effect/limb_rig/R in list(first, second))
		R.needed = world.time
		// Nobody has to be sent a side that no player looks from any more.
		if (R.by && R.hung && world.time > R.looked + LIMB_BETWEEN_KEPT)
			R.hang(FALSE)

/// Notes what one of the two rigs has done, and does the same once both have.
/obj/effect/limb_between/proc/hear(obj/effect/limb_rig/from, what, list/how)
	if (heard_at != world.time)
		heard_at = world.time
		if (heard_first.len || heard_second.len)
			// Only one of them did something, which should not happen.
			heard_first.Cut()
			heard_second.Cut()
			settle()
	if (from == first)
		heard_first += list(list(what, how))
	else
		heard_second += list(list(what, how))
	while (heard_first.len && heard_second.len)
		var/list/one = heard_first[1]
		var/list/two = heard_second[1]
		heard_first.Cut(1, 2)
		heard_second.Cut(1, 2)
		if (one[1] != two[1])
			heard_first.Cut()
			heard_second.Cut()
			face()
			settle()
			return
		switch (one[1])
			if ("held")
				hold()
			if ("dress")
				if (!dress())
					return
			if ("face")
				face()
			if ("settle")
				settle()
			if ("strike")
				strike(one[2], two[2])
			if ("loop")
				loop(one[2], two[2])

/// Begins as the two rigs are now, in the middle of whatever they do.
/obj/effect/limb_between/proc/take_up()
	filters = first.filters
	face()
	settle()
	if (first.mode == LIMBS_GAIT && first.gait && first.loop_running)
		var/busy = main.arms_busy() ? "lower" : null
		var/phase = main.gait_phase()
		var/time = main.gait_round / LIMB_KEYS
		loop(list(first.gait_track(first.gait), phase, time, busy), list(second.gait_track(second.gait), phase, time, busy))
		return
	var/list/one = first.move_now
	var/list/two = second.move_now
	if (!one || !two || one[5] != two[5] || world.time >= one[5] + one[3])
		return
	// On from where the move has got to, evenly: what is left of an eased one is nearly that.
	var/done = limb_ease((world.time - one[5]) / one[3], one[4])
	var/list/now_one = limb_pose_between(one[1], one[2], done)
	var/list/now_two = limb_pose_between(two[1], two[2], done)
	place_all(blend(first.work_out_pose(now_one), second.work_out_pose(now_two)))
	place_at(now_one, now_two)
	var/left = one[5] + one[3] - world.time
	strike(list(now_one, one[2], left, "line", null), list(now_two, two[2], left, "line", null))

// ---- Looks ----

/// The client of the only player looking turns pictures by another quarter now, which only shows on what is held.
/obj/effect/limb_between/proc/turn_top(turned)
	top = turned
	var/found = FALSE
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (P.mask || !(P.icon || length(P.overlays)))
			continue
		// One in the middle of a movement would keep its look until the next.
		var/obj/effect/limb_piece/fresh = new(null)
		fresh.appearance = P.appearance
		fresh.joint = P.joint
		pieces[part] = fresh
		body.vis_contents += fresh
		body.vis_contents -= P
		qdel(P)
		found = TRUE
	if (found)
		take_up()

/// Takes up a change of what is worn or held. Returns FALSE when that ends this view.
/obj/effect/limb_between/proc/dress()
	if (first.outfit == outfit && second.outfit == outfit)
		filters = first.filters
		hold()
		return TRUE
	var/mob/M = main.owner
	qdel(src)
	M.limbs_view_changed()
	return FALSE

/// Turns the body: picks the pictures and which pieces lie in front.
/obj/effect/limb_between/proc/face()
	side = (first.facing & (EAST | WEST)) ? first : second
	layer = side.base_layer
	shadow.layer = side.shadow.layer
	var/list/order = limb_order(side.facing)
	for (var/i = 1 to order.len)
		var/obj/effect/limb_piece/P = pieces[order[i]]
		if (!P?.mask)
			continue
		P.icon_state = "[order[i]]-[first.facing]"
		P.layer = side.base_layer + i * 0.0001
		P.color = limb_between_shade(order[i], i)
	hold()

/// Returns whether this piece is a hand with nothing in it.
/obj/effect/limb_between/proc/empty_hand(part)
	return (part == "r_held" && !side.holds["r"]) || (part == "l_held" && !side.holds["l"])

/// Shows what is held, and a game's own pieces, as from the side.
/obj/effect/limb_between/proc/hold()
	if (!side)
		return
	for (var/part in side.pieces)
		var/obj/effect/limb_piece/from = side.pieces[part]
		var/obj/effect/limb_piece/P = pieces[part]
		if (part == "gear" ? !P : (from.mask || P?.mask))
			continue
		if (!P)
			P = new(null)
			pieces[part] = P
			body.vis_contents += P
		var/matrix/at = P.transform
		P.appearance = from.appearance
		P.transform = at
		P.dir = turn(from.dir, side.by - top)
		P.joint = from.joint
		if (empty_hand(part))
			struck[part] = null
		else if (isnull(struck[part]) && !first.loop_running)
			// Just taken up.
			var/list/now = pose_matrices()
			animate(P)
			P.transform = now[P.joint]
			struck[part] = now[P.joint]

// ---- Poses ----

/// Returns where matrix M takes the point x, y.
/proc/limb_put(matrix/M, x, y)
	return list(M.a * x + M.b * y + M.c, M.d * x + M.e * y + M.f)

/// Returns how far right of the middle a joint is for the way a body faces: "hip", "shoulder", "elbow" or "middle", of side s.
/datum/limb_joints/proc/joint_x(joint, s, facing)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	var/hand = s == "r" ? -1 : 1
	var/across = facing & (EAST | WEST)
	switch (joint)
		if ("hip")
			return across ? -hip_back * mirror : middle + hip_out * hand * mirror
		if ("shoulder")
			return across ? -shoulder_back * mirror : middle + shoulder_out * hand * mirror
		if ("elbow")
			return hand_x(s, facing)
	return across ? 0 : middle

/// Returns joint name = transform for the pose the two rigs are in.
/obj/effect/limb_between/proc/pose_matrices()
	return blend(first.pose_matrices(first.pose), second.pose_matrices(second.pose))

/// Returns joint name = transform seen from here, from what the two rigs have for the same moment.
/obj/effect/limb_between/proc/blend(list/A, list/B)
	var/datum/limb_joints/J = first.joints
	var/f1 = first.facing
	var/f2 = second.facing
	var/m1 = J.joint_x("middle", null, f1)
	var/m2 = J.joint_x("middle", null, f2)
	. = list()
	for (var/s in list("r", "l"))
		var/x1 = J.joint_x("hip", s, f1)
		var/x2 = J.joint_x("hip", s, f2)
		.["[s]_thigh"] = blend_part(A["[s]_thigh"], B["[s]_thigh"], x1, x2, J.hip_y, J.knee_y, m1, m2)
		.["[s]_shin"] = blend_part(A["[s]_shin"], B["[s]_shin"], x1, x2, J.knee_y, J.foot_y, m1, m2)
		.["[s]_upper"] = blend_part(A["[s]_upper"], B["[s]_upper"], J.joint_x("shoulder", s, f1), J.joint_x("shoulder", s, f2), J.shoulder_y, J.elbow_y, m1, m2)
		.["[s]_fore"] = blend_part(A["[s]_fore"], B["[s]_fore"], J.hand_x(s, f1), J.hand_x(s, f2), J.elbow_y, J.hand_y, m1, m2)
	.["torso"] = blend_part(A["torso"], B["torso"], m1, m2, J.waist_y, J.neck_y, m1, m2)
	.["fill"] = .["torso"]
	.["head"] = blend_part(A["head"], B["head"], m1, m2, J.neck_y, J.crown_y, m1, m2)
	var/list/C = side == first ? A : B
	var/list/waist = blend_point(A["torso"], B["torso"], m1, m2, J.waist_y, m1, m2)
	for (var/s in list("r", "l"))
		var/matrix/S1 = A["[s]_skirt"]
		var/matrix/S2 = B["[s]_skirt"]
		var/hang = w1 * S1.b + w2 * S2.b
		.["[s]_skirt"] = matrix(w1 * w1 * S1.a + w2 * w2 * S2.a, hang, waist[1] - hang * J.waist_y, 0, 1, waist[2] - J.waist_y)
		// What is held goes along with the hand.
		var/list/fist = blend_point(A["[s]_fore"], B["[s]_fore"], J.hand_x(s, f1), J.hand_x(s, f2), J.fist_y, m1, m2)
		var/list/was = limb_put(C["[s]_fore"], J.hand_x(s, side.facing), J.fist_y)
		var/matrix/held = matrix(C["[s]_held"])
		held.Translate(fist[1] - was[1], fist[2] - was[2])
		.["[s]_held"] = held
	var/list/was = limb_put(C["torso"], side == first ? m1 : m2, J.waist_y)
	for (var/joint in C)
		if (!.[joint])
			var/matrix/own = matrix(C[joint])
			if (joint != "body")
				own.Translate(waist[1] - was[1], waist[2] - was[2])
			.[joint] = own
	var/matrix/B1 = A["body"]
	var/matrix/B2 = B["body"]
	.["body"] = B1 * (w1 * w1) + B2 * (w2 * w2)

/// Returns where the point of a piece at height y, at x1 in the one picture and x2 in the other, is from here.
/obj/effect/limb_between/proc/blend_point(matrix/A, matrix/B, x1, x2, y, m1, m2)
	return list(w1 * (A.a * x1 + A.b * y + A.c - m1) + w2 * (B.a * x2 + B.b * y + B.c - m2),\
		w1 * w1 * (A.d * x1 + A.e * y + A.f) + w2 * w2 * (B.d * x2 + B.e * y + B.f))

/// Returns the transform of a piece whose joint is at height y and whose far end at y2: from where the joint is seen from here to where that end is.
/obj/effect/limb_between/proc/blend_part(matrix/A, matrix/B, x1, x2, y, y2, m1, m2)
	var/x = w1 * (x1 - m1) + w2 * (x2 - m2)
	var/list/from = blend_point(A, B, x1, x2, y, m1, m2)
	var/list/end = blend_point(A, B, x1, x2, y2, m1, m2)
	var/up = y2 > y ? 1 : -1
	var/dx = (end[1] - from[1]) * up
	var/dy = (end[2] - from[2]) * up
	var/long = sqrt(dx * dx + dy * dy)
	var/c = 1
	var/s = 0
	if (long > 0.5)
		c = dy / long
		s = dx / long
	var/size = max(0.35, long / abs(y2 - y)) // one that points at the viewer still shows
	return matrix(c, s * size, from[1] - c * x - s * size * y, -s, c * size, from[2] + s * x - c * size * y)

/// Puts every piece at the pose the two rigs are in, at once.
/obj/effect/limb_between/proc/settle()
	place_all(pose_matrices())
	place_at(first.pose, second.pose)

/obj/effect/limb_between/proc/place_all(list/at)
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		animate(P)
		P.transform = at[P.joint]
		struck[part] = at[P.joint]
	animate(body)
	body.transform = at["body"]
	struck["body"] = at["body"]

/// Puts the whole body where it stands from its spot in a pose, seen from the one quarter and from the other.
/obj/effect/limb_between/proc/place_at(list/P1, list/P2)
	animate(src)
	pixel_w = w1 * P1["x"] + w2 * P2["x"]
	pixel_z = w1 * P1["y"] + w2 * P2["y"]
	animate(shadow)
	shadow.alpha = P1["hop"] > 3 ? 90 : 0

/// Moves the pieces as the two rigs do. Each of one and two is list(from, to, time, easing, half of the body or null).
/obj/effect/limb_between/proc/strike(list/one, list/two)
	var/time = one[3]
	var/kind = one[4]
	var/only = one[5]
	var/list/tracks = null
	var/key = first.move_key(one[1], one[2], kind)
	var/more = key ? second.move_key(two[1], two[2], kind) : null
	if (more)
		key = "[past] [key] / [more]"
		tracks = limb_kept_moves()[key]
	if (!tracks)
		var/steps = max(limb_move_steps(one[1], one[2], kind), limb_move_steps(two[1], two[2], kind))
		var/list/stages = list()
		var/list/A = first.move_stages(one[1], one[2], kind, steps)
		var/list/B = second.move_stages(two[1], two[2], kind, steps)
		for (var/i = 1 to steps)
			stages += list(blend(A[i], B[i]))
		tracks = limb_tracks(blend(first.pose_matrices(one[1]), second.pose_matrices(two[1])), stages, kind)
		if (more)
			limb_kept_moves()[key] = tracks
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (empty_hand(part))
			struck[part] = null
			continue
		if (!first.hem && (part == "r_skirt" || part == "l_skirt"))
			continue
		if (!only || limb_upper(P.joint) == (only == "upper"))
			carry(P, part, tracks[P.joint], time, kind)
	if (only == "upper")
		return
	carry(body, "body", tracks["body"], time, kind)
	var/list/from = one[1]
	var/list/target = one[2]
	var/list/other = two[2]
	if (from["hop"] || target["hop"])
		animate(shadow, alpha = target["hop"] > 3 ? 90 : 0, transform = matrix() * max(0.5, 1 - target["hop"] * 0.012), time = time)
	var/x = w1 * target["x"] + w2 * other["x"]
	var/y = w1 * target["y"] + w2 * other["y"]
	if (x != pixel_w || y != pixel_z)
		animate(src, pixel_w = x, pixel_z = y, time = time)
	layer = side.base_layer + (w1 * w1 * first.pose_depth(target) + w2 * w2 * second.pose_depth(other)) * 0.0001

/// Moves one piece through its transforms, unless it is where it should be already.
/obj/effect/limb_between/proc/carry(atom/movable/P, part, list/track, time, kind)
	var/list/stretch = track[track.len]
	if (track.len == 1 && limb_same_matrix(struck[part], stretch[1]))
		return
	limb_play(P, track, time, kind)
	struck[part] = stretch[1]

/// Tracks of the one quarter = list(tracks of the other = list("degrees past" = tracks seen from there)).
var/global/list/limb_between_loops = null

/// Runs the pieces round and round as the two rigs do. Each of one and two is list(tracks, phase, time, half of the body or null).
/obj/effect/limb_between/proc/loop(list/one, list/two)
	LAZYINITLIST(limb_between_loops)
	if (limb_between_loops.len > 200)
		limb_between_loops.Cut()
	var/list/A = one[1]
	var/list/B = two[1]
	if (!limb_between_loops[A])
		limb_between_loops[A] = list()
	var/list/others = limb_between_loops[A]
	if (!others[B])
		others[B] = list()
	var/list/kept = others[B]
	var/key = "[past] [first.facing]"
	var/list/tracks = kept[key]
	if (!tracks)
		tracks = list()
		for (var/i = 1 to min(A.len, B.len))
			tracks += list(blend(A[i], B[i]))
		kept[key] = tracks
	var/only = one[4]
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (!only || limb_upper(P.joint) == (only == "upper"))
			limb_loop(P, tracks, P.joint, one[2], one[3])
			struck[part] = null
	if (only != "upper")
		limb_loop(body, tracks, "body", one[2], one[3])
		struck["body"] = null
	animate(shadow, alpha = 0, time = 1)
	if (pixel_w || pixel_z)
		animate(src, pixel_w = 0, pixel_z = 0, time = 1)

#undef LIMB_BETWEEN_KEPT
#undef LIMB_BETWEEN_PATIENCE
