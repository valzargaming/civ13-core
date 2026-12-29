// Timers: call a callback after a delay, on the scheduler (core/controllers/scheduler.dm).
//
//   var/id = addtimer(CALLBACK(src, PROC_REF(close)), 50) // deciseconds
//   deltimer(id)
//   timeleft(id) // deciseconds, or null
//
// Timers fire from the timer subsystem, so nothing fires until scheduler().start(). A wait is rounded up
// to whole ticks, one tick at least. Destroying a callback's target drops its timers at once. A callback
// that fails is logged and the other timers go on.

#define TIMER_IDLE_NEXT_FIRE 1e30
#define TIMER_POOL_LIMIT 256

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
	// 1-based position inside the binary min-heap (0 when not in heap, e.g. deferred).
	var/heap_index = 0
	// Monotonic sequence number for deterministic FIFO tie-breaking on equal fire_time.
	var/seq = 0

/datum/subsystem/timer
	name = "Timers"
	wait = 0
	priority = 100
	flags = SS_NO_INIT
	// Everything waits on timers, so nothing stops them.
	failure_limit = 0
	// Waiting timers, binary min-heap (soonest first, FIFO on equal fire_time).
	var/list/queue = null
	// Timers queued while fire() is active; flushed into the heap on yield or completion.
	var/list/deferred_queue = null
	// id -> timer.
	var/list/by_id = null
	// timer_key() -> timer, for TIMER_UNIQUE.
	var/list/by_hash = null
	var/next_id = 0
	var/next_seq = 0
	// Part of every id, so an id that was saved with its owner never names a timer of a later start.
	var/id_tag = null
	var/rounds = 0
	var/tmp/firing = FALSE
	// Bounded pool of retired /datum/timer instances reused by add() to avoid GC churn.
	var/tmp/list/pool = null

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
	var/datum/timer/T
	if (pool && pool.len)
		T = pool[pool.len]
		pool.len--
	else
		T = new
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
			RegisterSignal(C.object, COMSIG_QDELETED, PROC_REF(on_target_qdeleted))
		LAZYADD(C.object._timers, T)
	return T.id

/datum/subsystem/timer/New()
	..()
	id_tag = "[rand(1, 16777215)]"
	next_fire = TIMER_IDLE_NEXT_FIRE

/datum/subsystem/timer/on_scheduler_ready()
	_sync_next_fire()

/datum/subsystem/timer/schedule_next_fire()
	_sync_next_fire()

/// Aligns next_fire to the earliest queued timer, or puts the subsystem to sleep when empty.
/datum/subsystem/timer/proc/_sync_next_fire()
	if (queue && queue.len)
		var/datum/timer/head = queue[1]
		next_fire = head.fire_time
	else
		next_fire = TIMER_IDLE_NEXT_FIRE

/// Clears T's fields and returns it to the bounded pool once no references remain.
/datum/subsystem/timer/proc/_recycle(datum/timer/T)
	if (!T || !T.id)
		return
	T.id = null
	T.callback = null
	T.hash = null
	T.fire_time = 0
	T.wait = 0
	T.flags = 0
	T.queued_round = 0
	T.heap_index = 0
	T.seq = 0
	if (!pool)
		pool = list(T)
	else if (pool.len < TIMER_POOL_LIMIT)
		pool += T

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
		UnregisterSignal(target, COMSIG_QDELETED)

/// A timer must not keep a destroyed target in memory until it would have fired.
/datum/subsystem/timer/proc/on_target_qdeleted(datum/source, force)
	SIGNAL_HANDLER
	var/list/timers = source._timers
	if (!timers)
		return
	source._timers = null
	UnregisterSignal(source, COMSIG_QDELETED)
	for (var/datum/timer/T as anything in timers)
		if (T && T.id)
			remove(T.id)

/// Strict ordering comparator for the binary min-heap (soonest fire_time first, FIFO by seq on ties).
/datum/subsystem/timer/proc/_timer_before(datum/timer/A, datum/timer/B)
	return A.fire_time < B.fire_time || (A.fire_time == B.fire_time && A.seq < B.seq)

/// Sifts the timer at idx up to restore the min-heap invariant.
/datum/subsystem/timer/proc/_sift_up(idx)
	var/datum/timer/item = queue[idx]
	var/ft = item.fire_time
	var/sq = item.seq
	while (idx > 1)
		var/parent_idx = idx >> 1
		var/datum/timer/parent = queue[parent_idx]
		var/pft = parent.fire_time
		if (ft > pft || (ft == pft && sq >= parent.seq))
			break
		queue[idx] = parent
		parent.heap_index = idx
		idx = parent_idx
	queue[idx] = item
	item.heap_index = idx

/// Sifts the timer at idx down to restore the min-heap invariant.
/datum/subsystem/timer/proc/_sift_down(idx)
	var/len = queue.len
	if (idx > len)
		return
	var/datum/timer/item = queue[idx]
	var/ft = item.fire_time
	var/sq = item.seq
	var/half = len >> 1
	while (idx <= half)
		var/child_idx = idx << 1
		var/datum/timer/child = queue[child_idx]
		var/cft = child.fire_time
		var/csq = child.seq
		var/right_idx = child_idx + 1
		if (right_idx <= len)
			var/datum/timer/right = queue[right_idx]
			var/rft = right.fire_time
			if (rft < cft || (rft == cft && right.seq < csq))
				child_idx = right_idx
				child = right
				cft = rft
				csq = right.seq
		if (cft > ft || (cft == ft && csq >= sq))
			break
		queue[idx] = child
		child.heap_index = idx
		idx = child_idx
	queue[idx] = item
	item.heap_index = idx

/datum/subsystem/timer/proc/_sort_timers_by_seq(list/L, low, high)
	if (low >= high)
		return
	var/datum/timer/mid_timer = L[(low + high) >> 1]
	var/pivot = mid_timer.seq
	var/i = low
	var/j = high
	while (i <= j)
		var/datum/timer/ti = L[i]
		while (ti.seq < pivot)
			i++
			ti = L[i]
		var/datum/timer/tj = L[j]
		while (tj.seq > pivot)
			j--
			tj = L[j]
		if (i <= j)
			if (i != j)
				L[i] = tj
				L[j] = ti
			i++
			j--
	if (low < j)
		_sort_timers_by_seq(L, low, j)
	if (i < high)
		_sort_timers_by_seq(L, i, high)

/// Re-keys active timers in relative seq order so next_seq stays within exact 32-bit float integers (<= 2^24 - 1).
/datum/subsystem/timer/proc/_rekey_sequences()
	var/list/all_timers = list()
	if (queue)
		all_timers += queue
	if (deferred_queue)
		all_timers += deferred_queue
	var/n = all_timers.len
	if (!n)
		next_seq = 0
		return
	if (n > 1)
		_sort_timers_by_seq(all_timers, 1, n)
	for (var/i in 1 to n)
		var/datum/timer/T = all_timers[i]
		T.seq = i
	next_seq = n

/// Moves all timers deferred during fire() into the binary min-heap.
/datum/subsystem/timer/proc/_flush_deferred()
	if (!length(deferred_queue))
		deferred_queue = null
		_sync_next_fire()
		return
	LAZYINITLIST(queue)
	var/list/Q = queue
	var/list/pending = deferred_queue
	deferred_queue = null
	for (var/datum/timer/T in pending)
		var/idx = Q.len + 1
		Q.len = idx
		var/ft = T.fire_time
		var/sq = T.seq
		while (idx > 1)
			var/parent_idx = idx >> 1
			var/datum/timer/parent = Q[parent_idx]
			var/pft = parent.fire_time
			if (ft > pft || (ft == pft && sq >= parent.seq))
				break
			Q[idx] = parent
			parent.heap_index = idx
			idx = parent_idx
		Q[idx] = T
		T.heap_index = idx
	_sync_next_fire()

/// Puts T into the heap (or deferred_queue while firing) in (fire_time, seq) order.
/datum/subsystem/timer/proc/enqueue(datum/timer/T)
	T.queued_round = rounds
	if (!T.seq)
		if (next_seq >= 16777215)
			_rekey_sequences()
		T.seq = ++next_seq
	if (firing)
		T.heap_index = 0
		LAZYADD(deferred_queue, T)
		return
	LAZYINITLIST(queue)
	var/list/Q = queue
	var/idx = Q.len + 1
	Q.len = idx
	var/ft = T.fire_time
	var/sq = T.seq
	while (idx > 1)
		var/parent_idx = idx >> 1
		var/datum/timer/parent = Q[parent_idx]
		var/pft = parent.fire_time
		if (ft > pft || (ft == pft && sq >= parent.seq))
			break
		Q[idx] = parent
		parent.heap_index = idx
		idx = parent_idx
	Q[idx] = T
	T.heap_index = idx
	if (idx == 1 && ft < next_fire)
		next_fire = ft

/datum/subsystem/timer/proc/remove(id)
	var/datum/timer/T = by_id && istext(id) ? by_id[id] : null
	if (!T)
		return FALSE
	forget(T)
	var/idx = T.heap_index
	T.heap_index = 0
	var/list/Q = queue
	if (idx > 0 && Q && idx <= Q.len && Q[idx] == T)
		var/last_idx = Q.len
		if (idx == last_idx)
			Q.len--
		else
			var/datum/timer/item = Q[last_idx]
			var/len = last_idx - 1
			Q.len = len
			var/ft = item.fire_time
			var/sq = item.seq
			var/moved_up = FALSE
			if (idx > 1)
				var/parent_idx = idx >> 1
				var/datum/timer/parent = Q[parent_idx]
				var/pft = parent.fire_time
				if (ft < pft || (ft == pft && sq < parent.seq))
					moved_up = TRUE
					Q[idx] = parent
					parent.heap_index = idx
					idx = parent_idx
					while (idx > 1)
						parent_idx = idx >> 1
						parent = Q[parent_idx]
						pft = parent.fire_time
						if (ft > pft || (ft == pft && sq >= parent.seq))
							break
						Q[idx] = parent
						parent.heap_index = idx
						idx = parent_idx
			if (!moved_up)
				var/half = len >> 1
				while (idx <= half)
					var/child_idx = idx << 1
					var/datum/timer/child = Q[child_idx]
					var/cft = child.fire_time
					var/csq = child.seq
					var/right_idx = child_idx + 1
					if (right_idx <= len)
						var/datum/timer/right = Q[right_idx]
						var/rft = right.fire_time
						if (rft < cft || (rft == cft && right.seq < csq))
							child_idx = right_idx
							child = right
							cft = rft
							csq = right.seq
					if (cft > ft || (cft == ft && csq >= sq))
						break
					Q[idx] = child
					child.heap_index = idx
					idx = child_idx
			Q[idx] = item
			item.heap_index = idx
	else if (deferred_queue)
		LAZYREMOVE(deferred_queue, T)
	_recycle(T)
	if (!firing)
		_sync_next_fire()
	return TRUE

/datum/subsystem/timer/fire(resumed)
	rounds++
	firing = TRUE
	// A little ahead, so a rounding error in fire_time doesn't cost a timer a whole tick.
	var/now = world.time + world.tick_lag * 0.1
	var/list/Q = queue
	while (length(Q))
		var/datum/timer/T = Q[1]
		// Timers queued in this round sort after every older one that is due, so stop before them.
		if (T.fire_time > now || T.queued_round == rounds)
			break
		var/last_idx = Q.len
		T.heap_index = 0
		if (last_idx == 1)
			Q.len = 0
		else
			var/datum/timer/item = Q[last_idx]
			var/len = last_idx - 1
			Q.len = len
			if (len == 1)
				Q[1] = item
				item.heap_index = 1
			else
				var/ft = item.fire_time
				var/sq = item.seq
				var/idx = 1
				var/half = len >> 1
				while (idx <= half)
					var/child_idx = idx << 1
					var/datum/timer/child = Q[child_idx]
					var/cft = child.fire_time
					var/csq = child.seq
					var/right_idx = child_idx + 1
					if (right_idx <= len)
						var/datum/timer/right = Q[right_idx]
						var/rft = right.fire_time
						if (rft < cft || (rft == cft && right.seq < csq))
							child_idx = right_idx
							child = right
							cft = rft
							csq = right.seq
					if (cft > ft || (cft == ft && csq >= sq))
						break
					Q[idx] = child
					child.heap_index = idx
					idx = child_idx
				Q[idx] = item
				item.heap_index = idx
		var/datum/callback/cb = T.callback
		var/recycle_after = FALSE
		if (!(T.flags & TIMER_LOOP) || !cb.valid())
			forget(T)
			recycle_after = TRUE
		else
			T.fire_time = world.time + T.wait
			T.seq = 0
			enqueue(T)
		try
			cb.InvokeAsync()
		catch (var/exception/E)
			core_hooks().caught_error(E, "Timer [cb.delegate]")
		if (recycle_after)
			_recycle(T)
		if (MC_TICK_CHECK)
			firing = FALSE
			_flush_deferred()
			return
		Q = queue
	firing = FALSE
	_flush_deferred()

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
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/timer // checked by DreamChecker; nothing at compile time
#endif
	var/datum/scheduler/M = scheduler_instance
	if (M && M.timer_ss)
		return M.timer_ss
	M = scheduler()
	if (!M.subsystems)
		M.make_subsystems()
	M.timer_ss = M.get(/datum/subsystem/timer)
	return M.timer_ss

#undef TIMER_IDLE_NEXT_FIRE
#undef TIMER_POOL_LIMIT
