// Discord bridge: the two-way line between the world and its Discord bot (CivilizationBot or any
// bot that speaks the same protocol). Chat relays, admin-help tickets, Social SDK lobby chat and
// voice rosters all travel over it.
//
// World to bot: send(method, data) queues one request. Requests go out one at a time, in order,
// through the game's http_get hook, so the world never waits on the bot. The request is
//   <address>?key=<webhook key>&method=<method>&data=<url-encoded JSON of data>
// and the bot routes it by method. When the bot falls behind, the oldest requests are dropped.
//
// Bot to world: the bot appends lines to <record_dir>discord2<name>.txt, one record per line,
// fields separated by ":::". The game calls poll() from its own loop; each registered record
// name is read, handed to its handler one record at a time, and the file is removed. A line with
// the wrong number of fields is skipped, so an older or newer bot cannot misfire a handler.
//
// Game-neutral: the game adds its own fields to every request in context() (region, map) and
// does the HTTP in core_hooks().http_get(). Ported from Civ13's webhooks
// (code/modules/webhooks/webhooks.dm) and its discord2*.txt readers (code/world.dm).

#define DISCORD_BRIDGE_QUEUE_LIMIT 500
#define DISCORD_BRIDGE_FIELD_SEPARATOR ":::"
#define CORE_HAS_DISCORD_BRIDGE 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/discord_bridge_type = /datum/discord_bridge
var/global/datum/discord_bridge/discord_bridge_instance = null

/// Returns the Discord bridge, made on first use.
/proc/discord_bridge()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/discord_bridge // checked by DreamChecker; nothing at compile time
#endif
	if (!discord_bridge_instance)
		discord_bridge_instance = new discord_bridge_type
	return discord_bridge_instance

/datum/discord_bridge
	/// Folder of the bot's record files, ending in "/".
	var/record_dir = "SQL/"
	/// Opt-in authenticated POST mode: sends JSON payloads with X-Webhook-Key header instead of GET ?key=...
	var/use_post = FALSE
	var/tmp/address = null
	var/tmp/key = null
	var/tmp/list/queue = null
	var/tmp/running = FALSE
	var/tmp/sent = 0
	var/tmp/failed = 0
	var/tmp/dropped = 0
	var/tmp/consecutive_failures = 0
	/// Consecutive failed deliveries before exponential backoff engages.
	var/tmp/backoff_threshold = 3
	/// Initial backoff delay in deciseconds once consecutive_failures reaches backoff_threshold.
	var/tmp/backoff_base_ds = 20
	/// Maximum backoff delay in deciseconds while the bot remains unreachable.
	var/tmp/backoff_max_ds = 300
	var/tmp/backoff_until = 0
	var/tmp/backoff_logged = FALSE
	// record name -> list(target, proc, min fields, is_global, max fields)
	var/tmp/list/handlers = null
	// record name -> list(byte_length, md5_hash) already delivered when fdel() failed on a locked file
	var/tmp/list/stuck_record_prefix = null

// ---------------------------------------------------------------------------
// Game hooks

/// Adds the game's own fields to a request's data (for example the region and map), for every method or
/// only the ones that need them. Returns data.
/datum/discord_bridge/proc/context(list/data, method)
	return data

// ---------------------------------------------------------------------------
// World to bot

/// Points the bridge at the bot's webhook address with its key. TRUE when both are set.
/datum/discord_bridge/proc/configure(webhook_address, webhook_key)
	address = istext(webhook_address) && length(webhook_address) && length(webhook_address) <= 2048 ? webhook_address : null
	key = istext(webhook_key) && length(webhook_key) ? webhook_key : null
	return enabled()

/datum/discord_bridge/proc/enabled()
	return address && key ? TRUE : FALSE

/// TRUE when method is a name the bot can route: lowercase letters, digits and underscores.
/datum/discord_bridge/proc/valid_method(method)
	if (!istext(method) || !length(method) || length(method) > 64)
		return FALSE
	var/static/regex/name = regex(@"^[a-z0-9_]+$")
	return name.Find(method) ? TRUE : FALSE

/// The request text for method and data (legacy GET mode).
/datum/discord_bridge/proc/query_for(method, list/data)
	return "[address]?key=[url_encode(key)]&method=[method]&data=[url_encode(json_encode(data))]"

/// The JSON payload list for method and data (authenticated POST mode).
/datum/discord_bridge/proc/post_payload_for(method, list/data)
	return list("method" = method, "data" = data)

/// Queues one request to the bot. Does nothing while the bridge is off. TRUE when queued.
/datum/discord_bridge/proc/send(method, list/data)
	if (!enabled() || !valid_method(method))
		return FALSE
	if (!islist(data))
		data = list()
	data = context(data, method)
	if (use_post)
		return enqueue(post_payload_for(method, data))
	return enqueue(query_for(method, data))

/// Adds a request to the queue, dropping the oldest when full. TRUE when queued.
/datum/discord_bridge/proc/enqueue(request)
	if (islist(request))
		if (!length(request))
			return FALSE
	else if (!istext(request) || !length(request))
		return FALSE
	LAZYINITLIST(queue)
	if (queue.len >= DISCORD_BRIDGE_QUEUE_LIMIT)
		queue.Cut(1, 2)
		dropped++
		if (dropped == 1 || !(dropped % 100))
			core_hooks().log_core("Discord bridge: the bot is not keeping up; [dropped] requests dropped so far.")
	queue += list(request)
	if (!running)
		running = TRUE
		drain()
	return TRUE

/// Backoff delay in deciseconds for the current consecutive failure streak, or 0 while healthy.
/datum/discord_bridge/proc/backoff_delay()
	if (consecutive_failures < backoff_threshold || backoff_base_ds <= 0 || backoff_max_ds <= 0)
		return 0
	var/step = min(6, consecutive_failures - backoff_threshold)
	return min(backoff_max_ds, backoff_base_ds * (1 << step))

/// Sends queued requests one after another, backing off exponentially on sustained bot failures.
/datum/discord_bridge/proc/drain()
	set waitfor = FALSE
	while (length(queue))
		if (backoff_until > world.time)
			var/wait_ds = min(backoff_max_ds, backoff_until - world.time)
			if (wait_ds > 0)
				sleep(wait_ds)
			if (!length(queue))
				break
		var/query = queue[1]
		queue.Cut(1, 2)
		var/answered = FALSE
		// A game's HTTP client may fail outright: that request is lost, never the queue behind it. The
		// request holds the webhook key, so neither it nor the error is logged.
		try
			answered = deliver(query)
		catch
			if (!failed)
				core_hooks().log_core("Discord bridge: the game's HTTP client raised an error.")
		if (answered)
			sent++
			consecutive_failures = 0
			backoff_until = 0
			backoff_logged = FALSE
		else
			failed++
			consecutive_failures++
			var/delay = backoff_delay()
			if (delay > 0)
				backoff_until = world.time + delay
				if (!backoff_logged)
					backoff_logged = TRUE
					core_hooks().log_core("Discord bridge: bot unreachable ([consecutive_failures] consecutive failures); backing off.")
	running = FALSE

/// Sends one request. TRUE when the bot answered. Sleeps.
/datum/discord_bridge/proc/deliver(request)
	if (islist(request))
		return !isnull(core_hooks().http_post(address, json_encode(request), list("X-Webhook-Key" = key, "Content-Type" = "application/json")))
	return !isnull(core_hooks().http_get(request))

/// One line for staff status panels.
/datum/discord_bridge/proc/summary()
	var/state = consecutive_failures >= backoff_threshold ? ", backoff" : ""
	return "queued [length(queue)], sent [sent], failed [failed], dropped [dropped][state]"

// ---------------------------------------------------------------------------
// Bot to world

/// Calls proc_ref on target with each record of discord2<name>.txt that has fields (or fields..max_fields) fields.
/datum/discord_bridge/proc/on_record(name, datum/target, proc_ref, fields, max_fields = 0)
	if (!istext(name) || !length(name) || !proc_ref || !isnum(fields) || fields < 1)
		return FALSE
	var/upper = (isnum(max_fields) && max_fields >= fields) ? max_fields : fields
	LAZYSET(handlers, name, list(target, proc_ref, fields, isnull(target), upper))
	return TRUE

/datum/discord_bridge/proc/forget_record(name)
	LAZYREMOVE(handlers, name)
	LAZYREMOVE(stuck_record_prefix, name)

/// The path of record file name.
/datum/discord_bridge/proc/record_path(name)
	return "[record_dir]discord2[name].txt"

/// Removes a consumed record file. Separated so tests can simulate locked files on Windows.
/datum/discord_bridge/proc/delete_record_file(path)
	return fdel(path)

/// Reads and removes discord2<name>.txt. Returns its records with fields..max_fields fields, each a list of
/// text fields; empty when the file is missing. Protects against duplicate replay if file deletion fails.
/datum/discord_bridge/proc/read_records(name, fields, max_fields = 0)
	. = list()
	var/path = record_path(name)
	if (!fexists(path))
		LAZYREMOVE(stuck_record_prefix, name)
		return
	var/text = file2text(path)
	if (!istext(text))
		return
	var/deleted = delete_record_file(path)
	var/list/prev = stuck_record_prefix?[name]
	var/slice = text
	if (islist(prev) && prev.len == 2)
		var/prev_len = prev[1]
		var/prev_hash = prev[2]
		if (isnum(prev_len) && prev_len > 0 && length(text) >= prev_len && md5(copytext(text, 1, prev_len + 1)) == prev_hash)
			slice = copytext(text, prev_len + 1)
	if (deleted)
		LAZYREMOVE(stuck_record_prefix, name)
	else
		if (!stuck_record_prefix?[name])
			core_hooks().log_core("Discord bridge: could not remove [path]; suppressing duplicate replays until unlocked.")
		LAZYSET(stuck_record_prefix, name, length(text) ? list(length(text), md5(text)) : null)
	if (!length(slice))
		return
	var/upper = (isnum(max_fields) && max_fields >= fields) ? max_fields : fields
	for (var/line in splittext(replacetext(slice, ascii2text(13), ""), "\n"))
		if (!length(line))
			continue
		var/list/parts = splittext(line, DISCORD_BRIDGE_FIELD_SEPARATOR)
		if (parts.len >= fields && parts.len <= upper)
			. += list(parts)

/// Reads every registered record file and hands each record to its handler. Returns the number handled.
/datum/discord_bridge/proc/poll()
	. = 0
	for (var/name in handlers)
		var/list/handler = handlers[name]
		var/datum/target = handler[1]
		var/is_global = handler.len >= 4 ? handler[4] : isnull(target)
		if (!is_global && QDELETED(target))
			continue
		var/upper = handler.len >= 5 ? handler[5] : handler[3]
		for (var/list/parts in read_records(name, handler[3], upper))
			try
				if (is_global)
					call(handler[2])(arglist(parts))
				else
					call(target, handler[2])(arglist(parts))
				.++
			catch (var/exception/e)
				core_hooks().log_core("Discord bridge: a [name] record failed: [e].")

#undef DISCORD_BRIDGE_QUEUE_LIMIT
#undef DISCORD_BRIDGE_FIELD_SEPARATOR
