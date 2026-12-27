// Unified bucket-wheel runechat scheduler: game-neutral floating speech captions.
//
// Replaces per-listener /obj/chat_text atom allocations and per-line spawn()/sleep()
// coroutines with lightweight /datum/chat_caption records managed by a single
// bucket wheel. Games advance the wheel from their own scheduler tick via tick()
// and render/deliver captions through their own viewer hooks (maptext, client
// images, or browser frame payloads).
//
// Selective-include compatible: no hard cross-module dependencies and no eager
// global lists (created on first use via /proc/runechat_wheel()).

#ifndef CORE_HAS_RUNECHAT
#define CORE_HAS_RUNECHAT 1
#endif

#ifndef RUNECHAT_DEFAULT_BUCKETS
#define RUNECHAT_DEFAULT_BUCKETS 64
#endif

#ifndef RUNECHAT_DEFAULT_TICK_DS
#define RUNECHAT_DEFAULT_TICK_DS 2
#endif

#ifndef RUNECHAT_DEFAULT_MAX_PER_SPEAKER
#define RUNECHAT_DEFAULT_MAX_PER_SPEAKER 5
#endif

#ifndef RUNECHAT_DEFAULT_MAX_TOTAL
#define RUNECHAT_DEFAULT_MAX_TOTAL 256
#endif

#ifndef RUNECHAT_DEFAULT_WRAP_CACHE_LIMIT
#define RUNECHAT_DEFAULT_WRAP_CACHE_LIMIT 256
#endif

#ifndef RUNECHAT_DEFAULT_WRAP_WIDTH
#define RUNECHAT_DEFAULT_WRAP_WIDTH 26
#endif

var/global/runechat_wheel_type = /datum/runechat_wheel
var/global/datum/runechat_wheel/runechat_wheel_instance = null

/// Returns the shared bucket-wheel runechat scheduler, made on first use.
/proc/runechat_wheel()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/runechat_wheel // checked by DreamChecker; nothing at compile time
#endif
	if (!runechat_wheel_instance)
		runechat_wheel_instance = new runechat_wheel_type
	return runechat_wheel_instance

/// Lightweight floating caption datum held in the bucket wheel (no world atom allocation).
/datum/chat_caption
	var/id = 0
	var/speaker_ref = null
	var/raw_text = ""
	var/wrapped_text = ""
	var/line_count = 1
	var/color = "#FFFFFF"
	var/style_class = null
	var/created_at = 0
	var/expires_at = 0
	var/bucket_slot = 0
	var/list/meta = null

/datum/chat_caption/Destroy(force = FALSE)
	meta = null
	speaker_ref = null
	return ..()

/// Single bucket-wheel scheduler for floating runechat captions.
/datum/runechat_wheel
	var/bucket_count = RUNECHAT_DEFAULT_BUCKETS
	var/tick_ds = RUNECHAT_DEFAULT_TICK_DS
	var/max_per_speaker = RUNECHAT_DEFAULT_MAX_PER_SPEAKER
	var/max_total = RUNECHAT_DEFAULT_MAX_TOTAL
	var/wrap_cache_limit = RUNECHAT_DEFAULT_WRAP_CACHE_LIMIT
	var/wrap_width = RUNECHAT_DEFAULT_WRAP_WIDTH
	var/tmp/next_id = 0
	var/tmp/current_slot = 1
	var/tmp/last_tick = 0
	var/tmp/active_count = 0
	var/tmp/expired_total = 0
	var/tmp/evicted_total = 0
	var/tmp/wrap_hits = 0
	var/tmp/wrap_misses = 0
	// Ring of bucket slots: bucket_slot (1..bucket_count) -> list of /datum/chat_caption
	var/tmp/list/buckets = null
	// speaker_ref -> list of /datum/chat_caption (oldest first)
	var/tmp/list/by_speaker = null
	// FIFO order of active /datum/chat_caption for O(1)-amortized global cap eviction
	var/tmp/list/active_order = null
	// Bounded text-wrap cache: "<width>\n<text>" -> list(wrapped_text, line_count)
	var/tmp/list/wrap_cache = null
	var/tmp/list/wrap_order = null

/datum/runechat_wheel/New(buckets_n = RUNECHAT_DEFAULT_BUCKETS, slot_ds = RUNECHAT_DEFAULT_TICK_DS)
	..()
	if (isnum(buckets_n) && buckets_n >= 4)
		bucket_count = round(buckets_n)
	if (isnum(slot_ds) && slot_ds >= 1)
		tick_ds = round(slot_ds)

/datum/runechat_wheel/Destroy(force = FALSE)
	clear_all()
	buckets = null
	by_speaker = null
	active_order = null
	wrap_cache = null
	wrap_order = null
	return ..()

/datum/runechat_wheel/proc/ensure_buckets()
	if (islist(buckets) && buckets.len == bucket_count)
		return
	buckets = new /list(bucket_count)
	for (var/i in 1 to bucket_count)
		buckets[i] = list()

/// Returns list(wrapped_text, line_count), using a bounded pre-wrap cache.
/datum/runechat_wheel/proc/wrap_text(text, width = 0)
	if (!istext(text))
		text = "[text]"
	var/max_cols = (isnum(width) && width >= 4) ? round(width) : wrap_width
	var/cache_key = "[max_cols]\n[text]"
	if (islist(wrap_cache) && (cache_key in wrap_cache))
		wrap_hits++
		var/list/hit = wrap_cache[cache_key]
		return hit.Copy()
	wrap_misses++
	var/list/lines = list()
	var/list/paragraphs = splittext(text, "\n")
	for (var/para in paragraphs)
		if (!length(para))
			lines += ""
			continue
		var/remaining = para
		while (length(remaining) > max_cols)
			var/cut = max_cols
			var/space_at = 0
			for (var/idx = max_cols, idx >= 1, idx--)
				if (copytext(remaining, idx, idx + 1) == " ")
					space_at = idx
					break
			if (space_at > 1)
				cut = space_at - 1
				lines += copytext(remaining, 1, cut + 1)
				remaining = copytext(remaining, space_at + 1)
			else
				lines += copytext(remaining, 1, cut + 1)
				remaining = copytext(remaining, cut + 1)
		lines += remaining
	var/list/entry = list(jointext(lines, "\n"), max(1, lines.len))
	if (wrap_cache_limit > 0)
		if (!islist(wrap_cache))
			wrap_cache = list()
		if (!islist(wrap_order))
			wrap_order = list()
		while (wrap_order.len >= wrap_cache_limit)
			var/oldest_key = wrap_order[1]
			wrap_order.Cut(1, 2)
			wrap_cache -= oldest_key
		wrap_cache[cache_key] = entry
		wrap_order += cache_key
	return entry.Copy()

/// Resolves a speaker key from a datum ref string or text id.
/datum/runechat_wheel/proc/normalize_speaker(speaker)
	if (istext(speaker) && length(speaker))
		return speaker
	if (istype(speaker, /datum))
		return "\ref[speaker]"
	return null

/// Schedules a caption on the bucket wheel. Returns the /datum/chat_caption, or null if invalid.
/datum/runechat_wheel/proc/add_caption(speaker, text, duration_ds = 30, color = "#FFFFFF", style_class = null, list/meta = null, now = null, width = 0)
	var/ref_key = normalize_speaker(speaker)
	if (!ref_key || !istext(text) || !length(text))
		return null
	if (isnull(now))
		now = world.time
	if (!isnum(duration_ds) || duration_ds < tick_ds)
		duration_ds = tick_ds
	ensure_buckets()
	if (!islist(by_speaker))
		by_speaker = list()
	if (!islist(active_order))
		active_order = list()

	// Enforce per-speaker cap by evicting the speaker's oldest caption.
	var/list/speaker_list = by_speaker[ref_key]
	if (islist(speaker_list))
		while (speaker_list.len >= max_per_speaker && speaker_list.len > 0)
			var/datum/chat_caption/old_cap = speaker_list[1]
			remove_caption(old_cap, TRUE)
			speaker_list = by_speaker[ref_key]
			if (!islist(speaker_list))
				break

	// Enforce global cap by evicting the globally oldest caption.
	while (active_count >= max_total && active_order.len > 0)
		var/datum/chat_caption/global_old = active_order[1]
		remove_caption(global_old, TRUE)

	var/list/wrapped = wrap_text(text, width)
	var/datum/chat_caption/C = new
	C.id = ++next_id
	C.speaker_ref = ref_key
	C.raw_text = text
	C.wrapped_text = wrapped[1]
	C.line_count = wrapped[2]
	C.color = istext(color) && length(color) ? color : "#FFFFFF"
	C.style_class = istext(style_class) ? style_class : null
	C.created_at = now
	C.expires_at = now + duration_ds
	if (islist(meta))
		C.meta = meta.Copy()

	var/slot_steps = max(1, min(bucket_count - 1, round((duration_ds + tick_ds - 1) / tick_ds)))
	var/slot = ((current_slot - 1 + slot_steps) % bucket_count) + 1
	C.bucket_slot = slot
	var/list/bucket = buckets[slot]
	bucket += C

	speaker_list = by_speaker[ref_key]
	if (!islist(speaker_list))
		speaker_list = list()
		by_speaker[ref_key] = speaker_list
	speaker_list += C

	active_order += C
	active_count++
	if (!last_tick)
		last_tick = now
	return C

/// Removes a caption from its bucket, speaker list, and active order. Returns TRUE if removed.
/datum/runechat_wheel/proc/remove_caption(datum/chat_caption/C, evicted = FALSE)
	if (!istype(C) || !C.speaker_ref)
		return FALSE
	var/ref_key = C.speaker_ref
	var/slot = C.bucket_slot
	if (islist(buckets) && slot >= 1 && slot <= buckets.len)
		var/list/bucket = buckets[slot]
		bucket -= C
	if (islist(by_speaker))
		var/list/speaker_list = by_speaker[ref_key]
		if (islist(speaker_list))
			speaker_list -= C
			if (!speaker_list.len)
				by_speaker -= ref_key
	if (islist(active_order))
		active_order -= C
	if (active_count > 0)
		active_count--
	if (evicted)
		evicted_total++
	else
		expired_total++
	C.speaker_ref = null
	C.bucket_slot = 0
	return TRUE

/// Advances the bucket wheel up to `now` and returns a list of expired /datum/chat_caption datums.
/datum/runechat_wheel/proc/tick(now = null)
	. = list()
	if (isnull(now))
		now = world.time
	if (!last_tick)
		last_tick = now
		return
	if (now < last_tick)
		// Clock wrapped or reset: resync safely.
		last_tick = now
		return
	if (now - last_tick < tick_ds)
		return
	ensure_buckets()
	var/steps = min(bucket_count, round((now - last_tick) / tick_ds))
	last_tick += steps * tick_ds
	if (now - last_tick >= bucket_count * tick_ds)
		last_tick = now
	for (var/s in 1 to steps)
		current_slot = (current_slot % bucket_count) + 1
		var/list/bucket = buckets[current_slot]
		if (!bucket.len)
			continue
		var/list/snapshot = bucket.Copy()
		for (var/datum/chat_caption/C in snapshot)
			if (!istype(C))
				bucket -= C
				continue
			if (C.expires_at > now)
				// Long-duration caption wrapped around the ring: keep it in this slot for the next lap.
				continue
			remove_caption(C, FALSE)
			. += C

/// Returns active captions for a speaker (oldest first).
/datum/runechat_wheel/proc/captions_for(speaker)
	var/ref_key = normalize_speaker(speaker)
	if (!ref_key || !islist(by_speaker))
		return list()
	var/list/speaker_list = by_speaker[ref_key]
	return islist(speaker_list) ? speaker_list.Copy() : list()

/// Removes all active captions for a speaker and returns the count removed.
/datum/runechat_wheel/proc/clear_speaker(speaker)
	var/ref_key = normalize_speaker(speaker)
	if (!ref_key || !islist(by_speaker))
		return 0
	var/list/speaker_list = by_speaker[ref_key]
	if (!islist(speaker_list) || !speaker_list.len)
		return 0
	var/list/copy = speaker_list.Copy()
	var/count = 0
	for (var/datum/chat_caption/C in copy)
		if (remove_caption(C, TRUE))
			count++
	return count

/// Clears all active captions across every bucket and speaker.
/datum/runechat_wheel/proc/clear_all()
	if (islist(active_order))
		var/list/copy = active_order.Copy()
		for (var/datum/chat_caption/C in copy)
			remove_caption(C, FALSE)
	if (islist(buckets))
		for (var/i in 1 to buckets.len)
			var/list/b = buckets[i]
			if (islist(b))
				b.Cut()
	if (islist(by_speaker))
		by_speaker.Cut()
	if (islist(active_order))
		active_order.Cut()
	active_count = 0

/// Returns a short status line for diagnostics.
/datum/runechat_wheel/proc/summary()
	return "active [active_count]/[max_total], expired [expired_total], evicted [evicted_total], wrap_cache [length(wrap_cache)] (hits [wrap_hits], misses [wrap_misses])"
