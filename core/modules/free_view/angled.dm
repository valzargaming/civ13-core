// Arbitrary-angle live mob views and direct_vis routing for turned screens.
//
// When CORE_HAS_LIMBS is enabled, mobs with limb rigs render from intermediate
// bearings via limb_between.dm / limb_views.dm and attach directly through
// I.vis_contents (zero render_target FBO) whenever safe across all viewers.
// When limbs are absent (e.g. TG selective-include without limbs), cleanly falls
// back to creature_depth_source() via /datum/core_hooks.
//
// Game-neutral module extracted from Civ13's code/modules/free_view/angled.dm.

#define PERSON_STEP 22.5 // degrees between rendered person angles
#define PERSON_STEP_QUICK 45 // step while turning faster than PERSON_QUICK deg/ds
#define PERSON_QUICK 2
#define PERSON_BUSY 70 // max tick_usage percent before deferring crowd aiming
#define PERSON_LEAST 8 // minimum mobs aimed per tick regardless of tick_usage
#define PERSON_OUT "out" // in person_sources: viewer cannot see this mob and its picture is empty

/datum/free_view
	var/list/person_sources = null // mob = render_target string, direct_vis view atom, or PERSON_OUT
	var/person_way = null // last aimed "[person_bearing()] [quarter]"
	var/person_turning = FALSE // TRUE when the view was turning at the last aim pass
	var/person_run = 0 // generation counter for async crowd passes
	var/person_busy = FALSE // TRUE while an async aim_people() pass is running

// ---------------------------------------------------------------------------
// Virtual limb / posture hooks (overridden by game adapters when needed)

/// Returns TRUE when mob M's limb view can render directly via I.vis_contents.
/datum/free_view/proc/fv_can_direct(mob/M)
#ifdef CORE_HAS_LIMBS
	if (M && M.limb_rig)
		return M.limb_rig.can_direct()
#endif
	return FALSE

/// Returns the active limb view atom of mob M for quarter direction d, or null.
/datum/free_view/proc/fv_person_view(mob/M, d, direct = FALSE)
#ifdef CORE_HAS_LIMBS
	if (M && M.limb_rig)
		return M.limb_rig.seen_from(map_turn_dir2angle(d), TRUE, direct)
#endif
	return null

/// Returns the between-quarter limb view atom of mob M for bearing, or null.
/datum/free_view/proc/fv_person_between_view(mob/M, bearing, q, who, direct = FALSE)
#ifdef CORE_HAS_LIMBS
	if (M && M.icon)
		return M.limbs_between_view(bearing, q, who, direct)
#endif
	return null

/// Releases between-quarter limb view ownership for viewer key who on mob M.
/datum/free_view/proc/fv_person_left_between(mob/M, who)
#ifdef CORE_HAS_LIMBS
	if (M)
		M.limbs_left_between(who)
#endif
	return

/// Syncs viewed limb rigs on mob M after crossing quarters or switching to a diagonal rig.
/datum/free_view/proc/fv_sync_mob_rigs(mob/M)
#ifdef CORE_HAS_LIMBS
	if (M && M.limb_rig)
		M.limb_rig.sync_viewed_rigs()
#endif
	return

/// Returns the bed atom mob M is lying buckled on (or null when standing/not bed-lying).
/datum/free_view/proc/fv_bed_lying(mob/M)
	return null

// ---------------------------------------------------------------------------
// Crowd aiming and direct_vis / render_target selection

/// Returns the quantized bearing people are currently shown from.
/datum/free_view/proc/person_bearing()
	if (fv_flat())
		return quarter
	var/quick = turn_time > 0 && rate > PERSON_QUICK && world.time < turn_start + turn_time
	return round(bearing_now(), quick ? PERSON_STEP_QUICK : PERSON_STEP) %% 360

/// Aims all tracked creatures toward the current bearing, yielding over ticks for large crowds.
/datum/free_view/proc/aim_people()
	set waitfor = FALSE
	if (!owner)
		return
	var/turning = (turn_time > 0 && world.time < turn_start + turn_time) || !!leg_timer || abs(map_turn_fold(goal - bearing_now())) > 0.5
	var/bearing = person_bearing()
	var/way = "[bearing] [quarter] [owner.mob ? owner.mob.see_invisible : 0]"
	if (way == person_way && turning == person_turning && (person_busy || looks % 3))
		return
	person_way = way
	person_turning = turning
	person_busy = TRUE
	var/run = ++person_run
	for (var/mob/M as anything in person_sources)
		if (!M || QDELETED(M))
			person_sources -= M
		else if (!creatures[M])
			person_sources -= M
			if (owner)
				fv_person_left_between(M, owner.ckey)
	var/done = 0
	var/is_diag = !!(bearing %% 90)
	var/datum/core_hooks/H = core_hooks()
	var/list/active_clients = H.free_view_clients()
	var/top_d = owner ? H.creature_depth_top(owner) : NORTH
	var/list/blockers = null
	if (active_clients.len > 1)
		for (var/client/C as anything in active_clients)
			if (C == owner)
				continue
			if (C.free_view ? C.free_view.fades.len : !!C.creature_depth_shown)
				if (!blockers)
					blockers = list()
				blockers += C
	var/block_arg = blockers || FALSE
	for (var/mob/L in creatures)
		if (!(++done % PERSON_LEAST) && world.tick_usage > PERSON_BUSY)
			sleep(world.tick_lag)
			if (!owner || run != person_run)
				if (!owner)
					person_busy = FALSE
				return
			bearing = person_bearing()
			is_diag = !!(bearing %% 90)
			active_clients = H.free_view_clients()
			top_d = H.creature_depth_top(owner)
			blockers = null
			if (active_clients.len > 1)
				for (var/client/C as anything in active_clients)
					if (C == owner)
						continue
					if (C.free_view ? C.free_view.fades.len : !!C.creature_depth_shown)
						if (!blockers)
							blockers = list()
						blockers += C
			block_arg = blockers || FALSE
		if (creatures[L])
			aim_person(L, creatures[L], active_clients, top_d, bearing, block_arg)
			if (is_diag)
				var/ps = person_sources[L]
				var/is_between = istext(ps) && findtext(ps, "*limb-between-") == 1
#ifdef CORE_HAS_LIMBS
				if (!is_between && istype(ps, /obj/effect/limb_between))
					is_between = TRUE
#endif
				if (is_between)
					fv_sync_mob_rigs(L)
	person_busy = FALSE

/// Returns TRUE when mob L is hidden from this viewer (invisible, behind LOS wall, or blanked by loft/storey).
/datum/free_view/proc/person_hidden(mob/L)
	var/mob/M = owner ? owner.mob : null
	if (!M || L == M)
		return FALSE
	if (L.invisibility > M.see_invisible)
		return TRUE
	var/list/los = fv_los_hidden()
	if (los && los[L])
		return TRUE
	var/list/loft = fv_loft_blanked()
	return !!(loft && loft[L])

/// Empties the picture of mob L while out of this viewer's sight so direct_vis limbs do not float in air.
/datum/free_view/proc/person_out(mob/L)
	var/image/I = creatures ? creatures[L] : null
	if (!I || fades[I] || person_sources[L] == PERSON_OUT)
		return
	person_sources[L] = PERSON_OUT
	I.overlays = null
	I.vis_contents = null
	mirror_drop(I)
	if (owner)
		fv_person_left_between(L, owner.ckey)

/// Restores mob L's picture once it returns into this viewer's sight.
/datum/free_view/proc/person_back(mob/L)
	if (creatures && creatures[L] && person_sources[L] == PERSON_OUT)
		aim_person(L, creatures[L])

/// Has picture I replace mob L on this screen, with own TRUE only when I shows L's own hidden picture. The client draws every
/// hidden picture in view, also one that nobody looks at: with eight people about that took a quarter of its time.
/datum/free_view/proc/person_replaced(mob/L, image/I, own = FALSE)
	I.override = !own && !fades[I] && !(others && others[L]) // of the pictures that replace one mob only the newest is drawn

/// Points image I of mob L at L's current bearing view (direct_vis when safe, else render_source).
/datum/free_view/proc/aim_person(mob/L, image/I, list/active_clients = null, top_d = null, bearing = null, blockers = null, reorient = TRUE)
	if (!owner)
		return
	if (!fades[I] && person_hidden(L))
		person_out(L)
		return
	if (isnull(bearing))
		bearing = person_bearing()
	var/datum/core_hooks/H = core_hooks()
	if (!active_clients)
		active_clients = H.free_view_clients()
	if (isnull(top_d))
		top_d = H.creature_depth_top(owner)
	var/want_direct = !fades[I] && fv_can_direct(L)
	if (want_direct)
		if (islist(blockers))
			for (var/client/C as anything in blockers)
				if (C.free_view)
					var/image/CI = C.free_view.creatures[L]
					if (CI && C.free_view.fades[CI])
						want_direct = FALSE
						break
				else if (C.creature_depth_shown && C.creature_depth_shown[L])
					want_direct = FALSE
					break
		else if (isnull(blockers) && active_clients.len > 1)
			for (var/client/C as anything in active_clients)
				if (C == owner)
					continue
				if (C.free_view)
					if (C.free_view.fades.len)
						var/image/CI = C.free_view.creatures[L]
						if (CI && C.free_view.fades[CI])
							want_direct = FALSE
							break
				else if (C.creature_depth_shown && C.creature_depth_shown[L])
					want_direct = FALSE
					break
	var/is_bed = reorient && owner.view_squash != 1 && fv_bed_lying(L)
	var/was_bed_between = is_bed && creature_is_between_limb(L)
	var/atom/movable/view = null
	if (bearing %% 90)
		view = fv_person_between_view(L, bearing, quarter, owner.ckey, want_direct)
	else
		fv_person_left_between(L, owner.ckey)
	if (!view)
		view = fv_person_view(L, top_d, want_direct)
	var/is_direct = FALSE
#ifdef CORE_HAS_LIMBS
	if (istype(view, /obj/effect/limb_rig))
		var/obj/effect/limb_rig/R = view
		is_direct = R.direct_vis
	else if (istype(view, /obj/effect/limb_between))
		var/obj/effect/limb_between/B = view
		is_direct = B.direct_vis
	else if (istype(view, /obj/effect/limb_still))
		var/obj/effect/limb_still/S = view
		is_direct = S.direct_vis
#endif
	if (is_direct)
		person_replaced(L, I)
		if (person_sources[L] == view)
			return
		person_sources[L] = view
		I.overlays = null
		I.vis_contents = list(view)
		mirror_same(I)
		if (active_clients.len > 1)
			for (var/client/C as anything in active_clients)
				if (C != owner && C.free_view)
					var/image/CI = C.free_view.creatures[L]
					var/cps = CI ? C.free_view.person_sources[L] : null
					if (CI && istext(cps) && cps != PERSON_OUT)
						C.free_view.aim_person(L, CI)
		if (reorient && (is_bed && creature_is_between_limb(L)) != was_bed_between)
			var/list/angles = leg_angles()
			run_creature(L, I, angles, leg_each(angles), list())
		return
	var/source = view ? view.render_target : null
	if (!source)
		source = H.creature_depth_source(L, top_d)
	person_replaced(L, I, !source || source == L.render_target)
	if (person_sources[L] == source)
		return
	person_sources[L] = source
	if (I.vis_contents.len)
		I.vis_contents = null
	var/mutable_appearance/seen = new
	seen.render_source = source
	seen.plane = FLOAT_PLANE
	seen.layer = FLOAT_LAYER
	seen.appearance_flags = PIXEL_SCALE
	var/mutable_appearance/after = creature_depth_after(L.icon)
	if (after)
		I.overlays = list(seen, after)
	else
		I.overlays = list(seen)
	mirror_same(I)
	if (reorient && (is_bed && creature_is_between_limb(L)) != was_bed_between)
		var/list/angles = leg_angles()
		run_creature(L, I, angles, leg_each(angles), list())

#undef PERSON_STEP
#undef PERSON_STEP_QUICK
#undef PERSON_QUICK
#undef PERSON_BUSY
#undef PERSON_LEAST
#undef PERSON_OUT
