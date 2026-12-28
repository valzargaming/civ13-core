// Breathing (limb_rig.dm): what somebody does who stands there and does nothing.
//
// The chest fills and sinks, and the shoulders, the arms and the head go up and down with it; the hips, the legs and
// a skirt stay where they are. It is one loop that the players' own programs go on with by themselves, so a crowd that
// stands about sends nothing. Everybody has a pace and a starting point of their own.
//
// The game's rig answers breathes(). A rig that comes to rest then breathes for as long as that is TRUE, instead of
// going away, and whoever has not moved yet starts with limbs_breathe(). The rig's mode is LIMBS_IDLE meanwhile, so
// anything may move the limbs, which ends it.

/// Tenths of a second between two looks at whether somebody still breathes and which way they face.
#define LIMB_BREATH_LOOK 2
/// The shortest and the longest breath, in and out, in tenths of a second.
#define LIMB_BREATH_SHORTEST 34
#define LIMB_BREATH_LONGEST 48

/obj/effect/limb_rig
	/// TRUE while the owner breathes, how long one breath takes in tenths of a second, and when the round began.
	var/tmp/breathing = FALSE
	var/tmp/breath_round = 0
	var/tmp/breath_start = 0

/// Has this mob, which stands and does nothing, breathe if its rig says so (breathes()). The game calls it now and then for whoever a player can see. Returns TRUE when it breathes.
/mob/proc/limbs_breathe()
	if (limb_rig)
		return limb_rig.breathing // whatever its limbs do ends in a breath
	var/obj/effect/limb_rig/R = limbs()
	if (!R)
		return FALSE
	if (!R.breathes())
		qdel(R)
		return FALSE
	R.breathe()
	return TRUE

/// Returns how full the chest is at each key of a breath: in, a little slower out, and a moment's rest.
/proc/limb_breath_levels()
	var/static/list/levels = list(0, 0.3, 0.8, 1, 0.8, 0.42, 0.12, 0)
	return levels

/// Returns the poses of a breath, one for each key. The list is shared: nobody may change it.
/proc/limb_breath_poses()
	var/static/list/poses = null
	if (!poses)
		poses = list()
		for (var/level in limb_breath_levels())
			poses += list(level ? list("breath" = level, "nod" = 0.45 * level) : list())
	return poses

/// Returns the alpha of A, a thing or a picture. A body whose limbs move, as those of whoever stands and breathes do, is see-through behind them, and this is what it has without them.
/proc/limbs_own_alpha(A)
	var/mob/M = A
	return istype(M) && M.limb_rig && !M.alpha ? M.limb_rig.kept_alpha : A:alpha

/// Returns how long a breath of this body takes, in tenths of a second. A game may have it quicker for somebody who has been running.
/obj/effect/limb_rig/proc/breath_time()
	return rand(LIMB_BREATH_SHORTEST, LIMB_BREATH_LONGEST)

/// Breathes until something else moves the limbs. The rig goes once breathes() is FALSE.
/obj/effect/limb_rig/proc/breathe()
	set waitfor = FALSE
	var/me = start(LIMBS_IDLE)
	breathing = TRUE
	group_pieces()
	breath_round = breath_time()
	// Everybody joins the round somewhere else, and fills the chest that far first.
	var/phase = rand(0, LIMB_KEYS - 1)
	var/level = limb_breath_levels()[phase + 1]
	var/time = 0
	if (level)
		time = max(world.tick_lag, breath_round * 0.4 * level)
		strike_all(limb_breath_poses()[phase + 1], time, "ease")
	breath_start = world.time + time - phase * breath_round / LIMB_KEYS
	while (run == me && owner)
		if (!breathes())
			breath_ends()
			return
		if (owner.alpha)
			// The game changed how see-through the body is, and that shows it beside its limbs.
			kept_alpha = owner.alpha
			breath_ends()
			return
		breath_look()
		sleep(LIMB_BREATH_LOOK)

/// Drops the rig of somebody who breathed until now and no longer should.
/obj/effect/limb_rig/proc/breath_ends()
	qdel(src)

/// Sends the round to this side alone once more, from where it is now: a piece on a loop keeps the look it was sent with.
/obj/effect/limb_rig/proc/breath_resend()
	var/obj/effect/limb_rig/main = owner?.limb_rig
	if (!breathing || !loop_running || !main)
		return
	var/was_quiet = quiet
	quiet = TRUE // the views between two quarters see to themselves
	breath_loop(main.breath_phase(), main.breath_round)
	quiet = was_quiet

/// Has the player's computer put the pieces together before it draws them, or not: that takes longer than all the rest, and
/// a breathing body looks the same without it, unless it is seen through or has a filter.
/obj/effect/limb_rig/proc/group_pieces()
	if (direct_vis)
		return
	if (breathing && cut_up && !is_picture && alpha == 255 && !length(filters))
		appearance_flags &= ~KEEP_TOGETHER
	else if (!(appearance_flags & KEEP_TOGETHER))
		appearance_flags |= KEEP_TOGETHER

/// Turns a breathing body the way its owner faces by now, and begins the round, or goes on with it where something stopped it or new pictures wait for it.
/obj/effect/limb_rig/proc/breath_look()
	if (!breathing || !owner)
		return
	var/way = limb_facing(owner.dir)
	var/turned = way != facing
	if (turned)
		face_all(way, !loop_running)
	if (loop_running)
		if (turned || cuts_due)
			breath_again()
			return
		for (var/obj/effect/limb_rig/V in views)
			if (V.cuts_due && !V.paused)
				breath_again()
				return
	else if (world.time >= moving_until)
		breath_again()

/// Sends the round again to every side the body is seen from, from where it is now.
/obj/effect/limb_rig/proc/breath_again()
	if (!breathing)
		return
	var/phase = breath_phase()
	for (var/obj/effect/limb_rig/R in rigs())
		R.breath_loop(phase, breath_round)

/// Runs the chest round a breath of length tenths of a second, from the key phase.
/obj/effect/limb_rig/proc/breath_loop(phase, length)
	loop_all(breath_track(), phase, length / LIMB_KEYS)
	pose = limb_breath_poses()[phase + 1]
	pose_key = null
	pose_key_for = null

/// Returns the key of its round the breath is at: the first one while the chest still fills up to where the round is joined.
/obj/effect/limb_rig/proc/breath_phase()
	if (breath_round <= 0 || world.time <= breath_start)
		return 0
	return round((world.time - breath_start) / breath_round * LIMB_KEYS, 1) %% LIMB_KEYS

/// Returns the keys of a breath for the way this rig faces, worked out once for everybody who looks the same.
/obj/effect/limb_rig/proc/breath_track()
	var/key = pose_holder_key(null)
	if (key)
		key = "breath [key]"
		. = limb_gait_tracks?[key]
		if (.)
			return
	. = list()
	for (var/list/P in limb_breath_poses())
		. += list(work_out_pose(P))
	limb_keep_track(key, .)

#undef LIMB_BREATH_LOOK
#undef LIMB_BREATH_SHORTEST
#undef LIMB_BREATH_LONGEST
