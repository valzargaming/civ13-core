// A pose as still pictures (limb_rig.dm).
//
// A rig is about 16 objects, each sent to every player who comes near. That is right for somebody who moves and far too
// much for a field full of bodies that never will again. So a body that lies still is drawn with its outfit's cut pieces
// (limb_cuts.dm) as overlays, each with the transform the pose gives it, and has no rig. The overlays belong to the
// mob's own picture: whatever turns, tilts, copies or films that shows the pose too.

/// Returns the pictures of somebody who looks like state and lies in a pose, the farthest first, or null while the outfit isn't cut. They go on a mob whose own icon doesn't show. shown is the side that shows.
/mob/proc/limbs_laid(list/pose, shown, datum/limb_state/state)
	var/datum/core_hooks/hooks = core_hooks()
	var/mask_icon = hooks.limb_mask_icon(src)
	if (!mask_icon || !state || !pose)
		return null
	// A rig that nobody gets works out the transforms and the outfit.
	var/obj/effect/limb_rig/laid/R = new(null, src, state, shown)
	. = R.pictures(pose)
	qdel(R)

/// A rig that is never shown: it only says where the pieces go.
/obj/effect/limb_rig/laid
	var/tmp/lies = SOUTH

/obj/effect/limb_rig/laid/New(loc, mob/M, datum/limb_state/state, shown)
	lies = shown
	..(null, M, state, 0, FALSE)

// It never stands in for the mob.
/obj/effect/limb_rig/laid/take_over()
	face(lies)

/obj/effect/limb_rig/laid/give_back()
	return

/obj/effect/limb_rig/laid/watched()
	return TRUE

/// Returns the pieces in a pose as pictures, the farthest first, or null while the outfit isn't cut.
/obj/effect/limb_rig/laid/proc/pictures(list/pose)
	if (!outfit)
		return null
	if (!outfit.is_ready())
		if (!outfit.whole && !limb_cuts_full())
			outfit.want(TRUE)
		return null
	if (!cut_up)
		show_cuts_now(FALSE)
	. = list()
	var/list/at = pose_matrices(pose)
	var/matrix/whole = at["body"]
	for (var/part in limb_order(facing))
		var/obj/effect/limb_piece/P = active_pieces[part]
		var/matrix/M = P ? at[P.joint] : null
		if (!M)
			continue
		var/mutable_appearance/A = new(P)
		A.dir = P.dir
		A.transform = M * whole
		A.layer = FLOAT_LAYER
		A.plane = FLOAT_PLANE
		A.appearance_flags = PIXEL_SCALE | (P.appearance_flags & KEEP_TOGETHER)
		. += A
