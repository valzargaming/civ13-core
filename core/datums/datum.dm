// The core datum lifecycle: Destroy() and qdel(). A game with its own garbage
// collector overrides qdel_finish() to queue the datum instead of dropping it;
// it may take Destroy()'s hint as a second argument, qdel_finish(datum/D, hint).

/datum
	// world.time when the datum was destroyed, GC_CURRENTLY_BEING_QDELETED while
	// its Destroy() runs, or null while it lives.
	var/tmp/gc_destroyed = null
	// The datum's weak reference (core/datums/weakref.dm), made on first use.
	var/tmp/datum/weakref/weak_reference = null

/// Cleans up before deletion. Returns a QDEL_HINT_* value.
/datum/proc/Destroy(force = FALSE)
	return QDEL_HINT_QUEUE

/// Destroys what the thing still holds: BYOND never frees a container that has contents. A type that
/// spills its contents moves them out before it calls the parent.
/atom/movable/Destroy(force = FALSE)
	. = ..()
	if (. == QDEL_HINT_LETMELIVE && !force)
		return
	for (var/atom/movable/held in contents)
		qdel(held)

/// Destroys D: calls Destroy() and marks it deleted unless it asks to live. Anything that is not a
/// datum is deleted natively.
/proc/qdel(datum/D, force = FALSE)
	if (!D)
		return
	if (!istype(D))
		core_hooks().log_core("qdel() was given [D], which is not a datum; it is deleted natively.")
		del(D)
		return
	if (D.gc_destroyed)
		return
	var/datum/core_hooks/hooks = core_hooks()
	// Marked before anyone is told, so two things that destroy each other don't loop.
	D.gc_destroyed = GC_CURRENTLY_BEING_QDELETED
	SEND_SIGNAL(D, COMSIG_QDELETING, force)
	var/hint = hooks.qdel_destroy(D, force)
	if (!D) // Destroy() deleted it natively
		return
	if (hint == QDEL_HINT_LETMELIVE && !force)
		D.gc_destroyed = null
		return
	// Fields that point at D are cleared now, not before: Destroy() works on them ("if (user.seat == src)").
	SEND_SIGNAL(D, COMSIG_QDELETED, force)
	if (D._components)
		D._clear_components(force)
	if (D._signal_procs || D._signal_listeners)
		D._clear_signals()
	D.tag = null // BYOND never frees a datum with a tag
	// world.time is 0 at start-up, so a datum destroyed then still reads as destroyed.
	D.gc_destroyed = max(1, world.time)
	hooks.qdel_finish(D, hint)
