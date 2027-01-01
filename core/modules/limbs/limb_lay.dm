// A pose as still pictures (limb_rig.dm).
//
// A rig is about 16 objects, each sent to every player who comes near. That is right for somebody who moves and far too
// much for a field full of bodies that never will again. So a body that lies still is drawn with its outfit's cut pieces
// (limb_cuts.dm) as overlays, each with the transform the pose gives it, and has no rig. The overlays belong to the
// mob's own picture: whatever turns, tilts, copies or films that shows the pose too.
//
// The pieces go into an icon that has only the side the body lies on. An icon with all four turns with a player's map,
// and the pieces, placed for one side, would come apart when it showed another.

/// Tenths of a second the pictures of a side are sent to the players near before they are shown.
#define LIMB_LAID_SENT 10
/// Most sides made in one round. The server never frees a picture it has made, and each is about 2 kB.
#define LIMB_LAID_MOST 5000

var/global/limb_laid_made = 0

/datum/limb_outfit
	/// Side as text = list(the pieces as seen from there and from nowhere else, when every player has had time to fetch them).
	var/list/laid = null

/// Returns the pieces of this outfit as seen from one side only, null while there are none to show yet, or FALSE when no more are made. wearer sends them to whoever is near.
/datum/limb_outfit/proc/laid_icon(side, mob/wearer)
	var/list/made = laid?["[side]"]
	if (made)
		return world.time >= made[2] ? made[1] : null
	if (!icon || limb_laid_made >= LIMB_LAID_MOST)
		return FALSE
	var/icon/one = new
	for (var/part in icon_states(icon))
		one.Insert(icon(icon, part, side, 1), part)
	limb_laid_made++
	made = list(fcopy_rsc(one), world.time + LIMB_LAID_SENT)
	LAZYINITLIST(laid)
	laid["[side]"] = made
	wearer?.limbs_send(made[1])
	return null

/// Has the players near this mob fetch an icon before it is shown.
/mob/proc/limbs_send(icon)
	set waitfor = FALSE
	var/obj/effect/limb_source/sent = new(null)
	sent.render_target = "*limbs-sent-\ref[sent]"
	sent.icon = icon
	sent.icon_state = "torso"
	vis_contents += sent
	sleep(LIMB_LAID_SENT + 2)
	if (!QDELETED(src))
		vis_contents -= sent
	qdel(sent)

/// Returns the pictures of somebody who looks like state and lies in a pose, the farthest first, null while there are none yet (ask again a little later), or FALSE when there never will be: something worn moves by itself, or the server has made as many as it may. They go on a mob whose own icon doesn't show. shown is the side that shows.
/mob/proc/limbs_laid(list/pose, shown, datum/limb_state/state)
	var/datum/core_hooks/hooks = core_hooks()
	var/mask_icon = hooks.limb_mask_icon(src)
	if (!mask_icon || !state || !pose)
		return FALSE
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

/// Returns the pieces in a pose as pictures, the farthest first, or null or FALSE as limbs_laid().
/obj/effect/limb_rig/laid/proc/pictures(list/pose)
	if (!outfit || outfit.whole)
		return FALSE
	if (!outfit.is_ready())
		if (!outfit.icon && limb_cuts_full())
			return FALSE
		outfit.want(TRUE)
		return null
	if (!cut_up)
		show_cuts_now(FALSE)
	var/drawn = outfit.laid_icon(facing, owner)
	if (!drawn)
		return drawn
	. = list()
	var/list/at = pose_matrices(pose)
	var/matrix/whole = at["body"]
	var/list/order = limb_order(facing)
	var/far_skirt = facing == EAST ? "l_skirt" : (facing == WEST ? "r_skirt" : null)
	for (var/i = 1 to order.len)
		var/part = order[i]
		var/obj/effect/limb_piece/P = active_pieces[part]
		var/matrix/M = P ? at[P.joint] : null
		if (!M)
			continue
		var/mutable_appearance/A = new(P)
		if (P.mask)
			A.icon = drawn
			// The far arm and leg are darker, as on a rig (face()).
			A.color = far_skirt && i <= 5 ? "#c4c4c4" : (part == far_skirt ? "#dcdcdc" : null)
		else
			A.dir = facing
		A.transform = M * whole
		A.layer = FLOAT_LAYER
		A.plane = FLOAT_PLANE
		A.appearance_flags = PIXEL_SCALE | (P.appearance_flags & KEEP_TOGETHER)
		. += A

#undef LIMB_LAID_SENT
#undef LIMB_LAID_MOST
