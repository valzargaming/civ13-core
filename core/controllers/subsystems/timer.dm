// Timers: call a callback after a delay, on the scheduler (core/controllers/scheduler.dm).
//
//   var/id = addtimer(CALLBACK(src, PROC_REF(close)), 50) // deciseconds
//   deltimer(id)
//   timeleft(id) // deciseconds, or null
//
// Timers fire from the timer subsystem, so nothing fires until scheduler().start(). A wait is rounded up
// to whole ticks, one tick at least. Destroying a callback's target drops its timers at once. A callback
// that fails is logged and the other timers go on.

/datum
	// The waiting timers whose callback this datum is the target of.
	var/tmp/list/_timers = null

/datum/timer
	var/id = null
	var/datum/callback/callback = null
	var/fire_time = 0
	var/wait = 0
	var/flags = 0
	// The callback's timer_key(), for TIMER_UNIQUE.
	var/hash = null
	// The timer subsystem's round when it was queued: it never fires in the round that queued it.
	var/queued_round = 0

/datum/subsystem/timer
	name = "Timers"
	wait = 0
	priority = 100
	flags = SS_NO_INIT
	// Everything waits on timers, so nothing stops them.
	failure_limit = 0
	// Waiting timers, soonest first.
	var/list/queue = null
	// id -> timer.
	var/list/by_id = null
	// timer_key() -> timer, for TIMER_UNIQUE.
	var/list/by_hash = null
	var/next_id = 0
	// Part of every id, so an id that was saved with its owner never names a timer of a later start.
	var/id_tag = null
	var/rounds = 0

/// What makes two unique timers the same: target, proc and arguments.
/proc/timer_key(datum/callback/C)
	var/list/parts = list(C.object == GLOBAL_PROC ? "global" : REF(C.object), "[C.delegate]")
	for (var/value in C.arguments)
		if (isnum(value))
			parts += num2text(value, 20)
		else if (istext(value))
			parts += json_encode(value)
		else if (isnull(value) || ispath(value))
			parts += "([value])"
		else
			parts += REF(value)
	return jointext(parts, "|")

/datum/subsystem/timer/proc/add(datum/callback/C, wait, flags)
	if (!istype(C) || !C.valid())
		return null
	if (!isnum(wait) || isnan(wait))
		wait = 0
	if (isinf(wait) && wait > 0)
		core_hooks().log_core("Timers: [C.delegate] was given an endless wait and will never run.")
		return null
	var/hash = null
	if (flags & TIMER_UNIQUE)
		hash = timer_key(C)
		var/datum/timer/old = by_hash ? by_hash[hash] : null
		if (old)
			if (!(flags & TIMER_OVERRIDE))
				return old.id
			remove(old.id)
	var/datum/timer/T = new
	T.id = new_id()
	T.callback = C
	// Up to whole ticks, and at least one: a wait too small for world.time to show would fire forever within one tick.
	// (The 0.001 keeps a rounding error from adding a tick.)
	T.wait = max(-round(0.001 - wait / world.tick_lag), 1) * world.tick_lag
	T.flags = flags
	T.hash = hash
	T.fire_time = world.time + T.wait
	LAZYSET(by_id, T.id, T)
	if (hash)
		LAZYSET(by_hash, hash, T)
	enqueue(T)
	if (C.object != GLOBAL_PROC)
		if (!C.object._timers)
			RegisterSignal(C.object, COMSIG_QDELETING, PROC_REF(on_target_qdeleting))
		LAZYADD(C.object._timers, T)
	return T.id

/datum/subsystem/timer/New()
	..()
	id_tag = "[rand(1, 16777215)]"

/// An id no waiting timer has. Counting stops being exact past 2^24, so ids start again before it.
/datum/subsystem/timer/proc/new_id()
	do
		next_id = next_id >= 16777215 ? 1 : next_id + 1
		. = "[num2text(next_id, 20)]-[id_tag]"
	while (by_id && by_id[.])

/// Lets go of T everywhere but the queue.
/datum/subsystem/timer/proc/forget(datum/timer/T)
	LAZYREMOVE(by_id, T.id)
	if (T.hash && by_hash && by_hash[T.hash] == T)
		LAZYREMOVE(by_hash, T.hash)
	var/datum/target = T.callback.object
	if (!target || target == GLOBAL_PROC || !target._timers)
		return
	LAZYREMOVE(target._timers, T)
	if (!target._timers)
		UnregisterSignal(target, COMSIG_QDELETING)

/// A timer must not keep a destroyed target in memory until it would have fired.
/datum/subsystem/timer/proc/on_target_qdeleting(datum/source, force)
	SIGNAL_HANDLER
	for (var/datum/timer/T in source._timers?.Copy())
		remove(T.id)

/// Puts T into the queue after every timer due at or before it.
/datum/subsystem/timer/proc/enqueue(datum/timer/T)
	LAZYINITLIST(queue)
	T.queued_round = rounds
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
	var/datum/timer/T = by_id && istext(id) ? by_id[id] : null
	if (!T)
		return FALSE
	forget(T)
	if (queue)
		queue -= T
	return TRUE

/datum/subsystem/timer/fire(resumed)
	rounds++
	// A little ahead, so a rounding error in fire_time doesn't cost a timer a whole tick.
	var/now = world.time + world.tick_lag * 0.1
	while (length(queue))
		var/datum/timer/T = queue[1]
		// Timers queued in this round sort after every older one that is due, so the first ends the round.
		if (T.fire_time > now || T.queued_round == rounds)
			return
		queue.Cut(1, 2)
		if (!(T.flags & TIMER_LOOP) || !T.callback.valid())
			forget(T)
		else
			T.fire_time = world.time + T.wait
			enqueue(T)
		try
			T.callback.InvokeAsync()
		catch (var/exception/E)
			core_hooks().caught_error(E, "Timer [T.callback.delegate]")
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
	var/datum/timer/T = S.by_id && istext(id) ? S.by_id[id] : null
	return T ? max(0, T.fire_time - world.time) : null

/proc/timer_subsystem()
	var/datum/scheduler/M = scheduler()
	if (!M.subsystems)
		M.make_subsystems()
	return M.get(/datum/subsystem/timer)
