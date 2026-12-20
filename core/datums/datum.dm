// The core datum lifecycle: Destroy() and qdel(). A game with its own garbage
// collector overrides qdel_finish() to queue the datum instead of dropping it.

/datum
	// world.time when the datum was destroyed, or null while it lives.
	var/tmp/gc_destroyed = null
	// The datum's weak reference (core/datums/weakref.dm), made on first use.
	var/tmp/datum/weakref/weak_reference = null

/// Cleans up before deletion. Returns a QDEL_HINT_* value.
/datum/proc/Destroy(force = FALSE)
	return QDEL_HINT_QUEUE

/// Destroys D: calls Destroy() and marks it deleted unless it asks to live.
/proc/qdel(datum/D, force = FALSE)
	if (!istype(D) || D.gc_destroyed)
		return
	SEND_SIGNAL(D, COMSIG_QDELETING, force)
	var/hint = D.Destroy(force)
	if (hint == QDEL_HINT_LETMELIVE && !force)
		return
	D._clear_components(force)
	D._clear_signals()
	// world.time is 0 at start-up, so a datum destroyed then still reads as destroyed.
	D.gc_destroyed = max(1, world.time)
	core_hooks().qdel_finish(D)
