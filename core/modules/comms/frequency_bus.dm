// Unified frequency pub-sub registry: game-neutral O(N_tuned_receivers) lookup replacing
// full-mob scans (e.g. human_mob_list x view(7)) in radio, relay, and telecom routers.
//
// Subscribers are stored in per-frequency alist() sets with lazy null/QDELETED pruning on read.
// Multi-frequency receivers (listening to every frequency) live in a dedicated `multi` alist().

#ifndef CORE_HAS_FREQUENCY_BUS
#define CORE_HAS_FREQUENCY_BUS 1
#endif

#ifndef QDELETED
#define QDELETED(X) (!X)
#define _FREQUENCY_BUS_UNDEF_QDELETED 1
#endif

var/global/frequency_bus_type = /datum/frequency_bus
var/global/datum/frequency_bus/frequency_bus_instance = null

/// Returns the process-wide frequency pub-sub registry, created on first use.
/proc/frequency_bus()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/frequency_bus // checked by DreamChecker; nothing at compile time
#endif
	if (!frequency_bus_instance)
		frequency_bus_instance = new frequency_bus_type
	return frequency_bus_instance

/datum/frequency_bus
	/// Frequency key (text) -> alist(atom -> TRUE)
	var/tmp/list/by_freq = null
	/// alist(atom -> TRUE) for receivers monitoring all frequencies
	var/tmp/list/multi = null

/datum/frequency_bus/New()
	..()
	by_freq = alist()
	multi = alist()

/// Converts a numeric or non-empty text frequency into its canonical key string, or null.
/datum/frequency_bus/proc/normalize_freq(freq)
	if (isnum(freq))
		return "[freq]"
	if (istext(freq) && length(freq))
		return freq
	return null

/// Registers receiver atom A on frequency freq. Returns TRUE if accepted.
/datum/frequency_bus/proc/subscribe(freq, atom/A)
	if (!A || QDELETED(A))
		return FALSE
	var/fkey = normalize_freq(freq)
	if (!fkey)
		return FALSE
	if (!by_freq)
		by_freq = alist()
	var/list/bucket = by_freq[fkey]
	if (!bucket)
		bucket = alist()
		by_freq[fkey] = bucket
	bucket[A] = TRUE
	return TRUE

/// Unregisters receiver atom A from frequency freq. Returns TRUE if it was present.
/datum/frequency_bus/proc/unsubscribe(freq, atom/A)
	if (!A || !by_freq)
		return FALSE
	var/fkey = normalize_freq(freq)
	if (!fkey)
		return FALSE
	var/list/bucket = by_freq[fkey]
	if (!bucket || !(A in bucket))
		return FALSE
	bucket -= A
	if (!bucket.len)
		by_freq -= fkey
	return TRUE

/// Registers receiver atom A as a multi-frequency monitor. Returns TRUE if accepted.
/datum/frequency_bus/proc/subscribe_multi(atom/A)
	if (!A || QDELETED(A))
		return FALSE
	if (!multi)
		multi = alist()
	multi[A] = TRUE
	return TRUE

/// Unregisters receiver atom A from the multi-frequency monitor set. Returns TRUE if present.
/datum/frequency_bus/proc/unsubscribe_multi(atom/A)
	if (!A || !multi || !(A in multi))
		return FALSE
	multi -= A
	return TRUE

/// Removes receiver atom A from the multi-frequency set and every subscribed frequency bucket.
/datum/frequency_bus/proc/unsubscribe_all(atom/A)
	if (!A)
		return FALSE
	var/removed = FALSE
	if (multi && (A in multi))
		multi -= A
		removed = TRUE
	if (by_freq)
		var/list/empty_keys = null
		for (var/fkey in by_freq)
			var/list/bucket = by_freq[fkey]
			if (!bucket)
				LAZYADD(empty_keys, fkey)
				continue
			if (A in bucket)
				bucket -= A
				removed = TRUE
			if (!bucket.len)
				LAZYADD(empty_keys, fkey)
		if (empty_keys)
			for (var/fkey in empty_keys)
				by_freq -= fkey
	return removed

/// Returns a flat list of live atoms subscribed to freq (and multi-frequency monitors when include_multi is TRUE),
/// lazily pruning any null or QDELETED entries.
/datum/frequency_bus/proc/subscribers(freq, include_multi = TRUE)
	var/list/out = list()
	var/list/seen = include_multi ? alist() : null
	var/fkey = normalize_freq(freq)
	if (fkey && by_freq)
		var/list/bucket = by_freq[fkey]
		if (bucket)
			var/list/stale = null
			for (var/atom/A as anything in bucket)
				if (!A || QDELETED(A))
					LAZYADD(stale, A)
					continue
				out += A
				if (seen)
					seen[A] = TRUE
			if (stale)
				for (var/dead in stale)
					bucket -= dead
			if (!bucket.len)
				by_freq -= fkey
	if (include_multi && multi && multi.len)
		var/list/stale_multi = null
		for (var/atom/A as anything in multi)
			if (!A || QDELETED(A))
				LAZYADD(stale_multi, A)
				continue
			if (seen && (A in seen))
				continue
			out += A
		if (stale_multi)
			for (var/dead in stale_multi)
				multi -= dead
	return out

/// Number of active frequency buckets.
/datum/frequency_bus/proc/frequency_count()
	return by_freq ? by_freq.len : 0

/// Number of raw entries registered on freq (or across multi when freq is null).
/datum/frequency_bus/proc/subscriber_count(freq = null)
	if (isnull(freq))
		return multi ? multi.len : 0
	var/fkey = normalize_freq(freq)
	if (!fkey || !by_freq)
		return 0
	var/list/bucket = by_freq[fkey]
	return bucket ? bucket.len : 0

/// Removes all subscriptions from every frequency and the multi-frequency set.
/datum/frequency_bus/proc/clear()
	by_freq = alist()
	multi = alist()

#ifdef _FREQUENCY_BUS_UNDEF_QDELETED
#undef QDELETED
#undef _FREQUENCY_BUS_UNDEF_QDELETED
#endif
