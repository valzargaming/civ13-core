// An instrument while it is played: drawn from its own picture, small, where a player holds it, instead of in one hand.
//
// R.perform(new /datum/limb_routine/tune("strings", lute, 45), 2.5) plays on and on, one stroke a beat, until something
// else moves the limbs or can_go_on() says no. The strokes are limb_music_poses() (limb_moves_music.dm).

/// Playing an instrument. A new round goes through its strokes once.
/datum/limb_routine/tune
	/// How it is played: a kind limb_music_poses() knows.
	var/kind = "strings"
	/// What is played on.
	var/tmp/obj/instrument = null // holder: cleared on COMSIG_QDELETING, left_by(), and Destroy()
	/// The degrees the long side of its own picture is turned anticlockwise from lying with its far end to the right.
	var/lie = 0

/datum/limb_routine/tune/New(new_kind, obj/new_instrument, new_lie = 0)
	..()
	kind = new_kind
	instrument = new_instrument
	if (instrument)
		RegisterSignal(instrument, COMSIG_QDELETING, PROC_REF(on_instrument_gone))
	lie = new_lie

/datum/limb_routine/tune/proc/clear_instrument()
	if (instrument)
		UnregisterSignal(instrument, COMSIG_QDELETING)
		instrument = null

/datum/limb_routine/tune/proc/on_instrument_gone(datum/D)
	SIGNAL_HANDLER
	clear_instrument()

/datum/limb_routine/tune/left_by(obj/effect/limb_rig/R)
	clear_instrument()
	..()

/datum/limb_routine/tune/Destroy(force = FALSE)
	clear_instrument()
	return ..()

/datum/limb_routine/tune/round_for(obj/effect/limb_rig/R)
	. = list()
	for (var/list/P in limb_music_poses(kind, R.facing))
		. += list(list(1, "out", 0, P))

/datum/limb_routine/tune/can_go_on(obj/effect/limb_rig/R)
	return instrument && !instrument.gc_destroyed && instrument.loc == R.owner

/// Returns where an instrument is while it is played: list(joint it goes with, x, y, degrees its far end points anticlockwise from
/// the right, size), seen from the front or, when side is set, from its right side. Null for one that stays where it is.
/proc/limb_music_place(kind, side)
	switch (kind)
		if ("fiddle")
			return side ? list("torso", 6, 4, 8, 0.45) : list("torso", 7, 4, -4, 0.5)
		if ("strings")
			return side ? list("torso", 4, -2, 38, 0.55) : list("torso", 2, -2.5, 24, 0.62)
		if ("harp")
			return side ? list("torso", 5, 0, 0, 0.5) : list("torso", 1, -0.5, 0, 0.5)
		if ("trumpet")
			return side ? list("head", 11, 6.5, 6, 0.5) : list("head", 5, 5.5, -12, 0.5)
		if ("fife")
			return side ? list("head", 6, 6, 0, 0.35) : list("head", -6, 6, 176, 0.5)
		if ("pipe")
			return side ? list("head", 7, 3, -42, 0.45) : list("head", 0, 2, -90, 0.45)
		if ("horn")
			return side ? list("head", 10, 8, 14, 0.5) : list("head", 6, 7, 14, 0.5)
		if ("whistle")
			return side ? list("head", 6, 6.5, 0, 0.25) : list("head", 0, 5.5, 0, 0.25)
		if ("drum")
			return side ? list("torso", 6, -6, 0, 0.5) : list("torso", 0, -6.5, 0, 0.55)
		if ("frame drum")
			return side ? list("torso", 7, 0, 0, 0.45) : list("torso", 4, -0.5, 0, 0.5)
	return null

/// Returns what else a kind of music needs in the hands, as hand = list(length, degrees anticlockwise from the right, colour): a bow or drumsticks.
/proc/limb_music_sticks(kind, side)
	switch (kind)
		if ("fiddle")
			return list("r" = list(15, side ? 74 : 40, "#7a4a22"))
		if ("kit")
			return side ? list("r" = list(9, -18, "#caa468"), "l" = list(9, -18, "#caa468")) : list("r" = list(9, 214, "#caa468"), "l" = list(9, -34, "#caa468"))
		if ("drum")
			return side ? list("r" = list(7, -24, "#caa468"), "l" = list(7, -24, "#caa468")) : list("r" = list(7, -30, "#caa468"), "l" = list(7, 210, "#caa468"))
	return list()

/// Returns the tune being played, or null. Rigs for turned maps follow the first one.
/obj/effect/limb_rig/person/proc/tune()
	var/obj/effect/limb_rig/main = owner?.limb_rig
	var/datum/limb_routine/tune/T = main?.routine
	return istype(T) && T.instrument ? T : null

// Shows the instrument, bow and drumsticks while they are played and takes them away after. Held things are out of sight meanwhile.
/obj/effect/limb_rig/person/place_more()
	..()
	var/datum/limb_routine/tune/T = tune()
	if (!T && !pieces["tune"])
		return
	for (var/part in list("tune", "r_stick", "l_stick"))
		var/obj/effect/limb_piece/P = pieces[part]
		if (!P)
			P = new(null)
			P.joint = part
			pieces[part] = P
		P.alpha = 0
	if (!T)
		sync_pieces()
		return
	if (direct_vis)
		to_direct(FALSE)
	if (T.kind != "keys")
		for (var/part in list("r_held", "l_held"))
			var/obj/effect/limb_piece/held = pieces[part]
			held.alpha = 0
	// Seen from behind, the player is in front of it all.
	var/layer_at = base_layer + 0.00005
	if (facing != NORTH)
		var/obj/effect/limb_piece/near = pieces[facing == WEST ? "l_upper" : "r_upper"]
		layer_at = near.layer - 0.00005
		if (facing == SOUTH)
			for (var/part in list("l_upper", "r_fore", "l_fore"))
				near = pieces[part]
				layer_at = min(layer_at, near.layer - 0.00005)
	var/side = facing & (EAST | WEST)
	if (limb_music_place(T.kind, side))
		var/obj/effect/limb_piece/P = pieces["tune"]
		P.icon = T.instrument.icon
		P.icon_state = T.instrument.icon_state
		P.color = T.instrument.color
		P.dir = turn(SOUTH, -by)
		P.layer = layer_at
		P.alpha = 255
	var/list/sticks = limb_music_sticks(T.kind, side)
	for (var/s in sticks)
		var/list/stick = sticks[s]
		var/obj/effect/limb_piece/P = pieces["[s]_stick"]
		P.icon = mask_icon
		P.icon_state = "solid"
		P.dir = SOUTH
		P.color = stick[3]
		P.layer = layer_at + (facing == NORTH ? 0.00001 : 0.00002)
		P.alpha = 255
	sync_pieces()
	// At once where they belong, not from the middle of the tile.
	var/list/at = pose_matrices(pose)
	for (var/part in list("tune", "r_stick", "l_stick"))
		if (at[part])
			place_piece(pieces[part], part, at[part])

/obj/effect/limb_rig/person/more_joints(list/out, list/fists)
	..()
	if (!pieces["tune"])
		return
	var/datum/limb_routine/tune/T = tune()
	out["tune"] = T ? tune_matrix(T, out) : matrix()
	for (var/s in list("r", "l"))
		out["[s]_stick"] = T ? stick_matrix(T, s, fists[s]) : matrix()

/// Returns the transform of an instrument that goes with one of the joints in out.
/obj/effect/limb_rig/person/proc/tune_matrix(datum/limb_routine/tune/T, list/out)
	var/list/place = limb_music_place(T.kind, facing & (EAST | WEST))
	if (!place)
		return matrix()
	// The places are measured on the default joints: on a shorter body they are as far from the waist or the neck.
	var/static/datum/limb_joints/measured = new
	var/low = place[1] == "head" ? joints.neck_y - measured.neck_y : joints.waist_y - measured.waist_y
	// The pictures are drawn for one side; the other way round they are turned over.
	var/flip = facing == NORTH || facing == WEST
	var/matrix/M = matrix()
	M.Turn(T.lie - place[4])
	M.Scale(flip ? -place[5] : place[5], place[5])
	M.Translate(flip ? -place[2] : place[2], place[3] + low)
	return M * out[place[1]]

/// Returns the transform of a bow or a stick held at the point hand.
/obj/effect/limb_rig/person/proc/stick_matrix(datum/limb_routine/tune/T, s, list/hand)
	var/list/sticks = limb_music_sticks(T.kind, facing & (EAST | WEST))
	var/list/stick = sticks[s]
	if (!stick)
		return matrix()
	var/matrix/M = matrix()
	M.Scale(stick[1] / 32, 1 / 32)
	M.Translate(stick[1] / 2 - 1, 0)
	M.Turn(-stick[2])
	if (facing == NORTH || facing == WEST)
		M.Scale(-1, 1)
	M.Translate(hand[1], hand[2])
	return M
