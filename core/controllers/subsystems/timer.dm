// Timers: call a callback after a delay, on the scheduler (core/controllers/scheduler.dm).
//
//   var/id = addtimer(CALLBACK(src, PROC_REF(close)), 50) // deciseconds
//   deltimer(id)
//   timeleft(id) // deciseconds, or null
//
// Timers fire from the timer subsystem, so nothing fires until scheduler().start(). A timer whose
// callback target was destroyed is dropped without calling it.

/datum/timer
	var/id = null
	var/datum/callback/callback = null
	var/fire_time = 0
	var/wait = 0
	var/flags = 0
	// object:proc, for TIMER_UNIQUE.
	var/hash = null

/datum/subsystem/timer
	name = "Timers"
	wait = 1
	priority = 100
	flags = SS_NO_INIT
	// Waiting timers, soonest first.
	var/list/queue = null
	// id -> timer.
	var/list/by_id = null
	// object:proc -> timer, for TIMER_UNIQUE.
	var/list/by_hash = null
	var/next_id = 0

/datum/subsystem/timer/proc/add(datum/callback/C, wait, flags)
	if (!istype(C) || !C.valid())
		return null
	var/hash = null
	if (flags & TIMER_UNIQUE)
		hash = "[C.object == GLOBAL_PROC ? "global" : REF(C.object)]:[C.delegate]"
		var/datum/timer/old = by_hash ? by_hash[hash] : null
		if (old)
			if (!(flags & TIMER_OVERRIDE))
				return old.id
			remove(old.id)
	var/datum/timer/T = new
	T.id = "[++next_id]"
	T.callback = C
	T.wait = max(wait, 0)
	T.flags = flags
	T.hash = hash
	T.fire_time = world.time + T.wait
	LAZYSET(by_id, T.id, T)
	if (hash)
		LAZYSET(by_hash, hash, T)
	enqueue(T)
	return T.id

/// Puts T into the queue after every timer due at or before it.
/datum/subsystem/timer/proc/enqueue(datum/timer/T)
	LAZYINITLIST(queue)
	var/low = 1
	var/high = queue.len
	while (low <= high)
		var/mid = round((low + high) / 2)
		var/datum/timer/other = queue[mid]
		if (other.fire_time <= T.fire_time)
			low = mid + 1
		else
			high = mid - 1
	queue.Insert(low, T)

/datum/subsystem/timer/proc/remove(id)
	var/datum/timer/T = by_id ? by_id[id] : null
	if (!T)
		return FALSE
	LAZYREMOVE(by_id, id)
	if (T.hash && by_hash && by_hash[T.hash] == T)
		LAZYREMOVE(by_hash, T.hash)
	if (queue)
		queue -= T
	return TRUE

/datum/subsystem/timer/fire(resumed)
	while (length(queue))
		var/datum/timer/T = queue[1]
		if (T.fire_time > world.time)
			return
		queue.Cut(1, 2)
		if (!(T.flags & TIMER_LOOP) || !T.callback.valid())
			LAZYREMOVE(by_id, T.id)
			if (T.hash && by_hash && by_hash[T.hash] == T)
				LAZYREMOVE(by_hash, T.hash)
		else
			T.fire_time = world.time + max(T.wait, 1)
			enqueue(T)
		T.callback.InvokeAsync()
		if (MC_TICK_CHECK)
			return

/// Calls callback after wait deciseconds. Returns the timer's id, or null.
/proc/addtimer(datum/callback/callback, wait = 0, flags = 0)
	return timer_subsystem().add(callback, wait, flags)

/// Cancels a waiting timer. TRUE when there was one.
/proc/deltimer(id)
	return timer_subsystem().remove(id)

/// Deciseconds until timer id fires, or null when it is not waiting.
/proc/timeleft(id)
	var/datum/subsystem/timer/S = timer_subsystem()
	var/datum/timer/T = S.by_id ? S.by_id[id] : null
	return T ? max(0, T.fire_time - world.time) : null

/proc/timer_subsystem()
	var/datum/scheduler/M = scheduler()
	if (!M.subsystems)
		M.make_subsystems()
	return M.get(/datum/subsystem/timer)
