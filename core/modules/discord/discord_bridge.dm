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
	var/tmp/address = null
	var/tmp/key = null
	var/tmp/list/queue = null
	var/tmp/running = FALSE
	var/tmp/sent = 0
	var/tmp/failed = 0
	var/tmp/dropped = 0
	// record name -> list(target, proc, field count, is_global)
	var/tmp/list/handlers = null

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

/// The request text for method and data.
/datum/discord_bridge/proc/query_for(method, list/data)
	return "[address]?key=[url_encode(key)]&method=[method]&data=[url_encode(json_encode(data))]"

/// Queues one request to the bot. Does nothing while the bridge is off. TRUE when queued.
/datum/discord_bridge/proc/send(method, list/data)
	if (!enabled() || !valid_method(method))
		return FALSE
	if (!islist(data))
		data = list()
	data = context(data, method)
	return enqueue(query_for(method, data))

/// Adds a request to the queue, dropping the oldest when full. TRUE when queued.
/datum/discord_bridge/proc/enqueue(query)
	if (!istext(query) || !length(query))
		return FALSE
	LAZYINITLIST(queue)
	if (queue.len >= DISCORD_BRIDGE_QUEUE_LIMIT)
		queue.Cut(1, 2)
		dropped++
		if (dropped == 1 || !(dropped % 100))
			core_hooks().log_core("Discord bridge: the bot is not keeping up; [dropped] requests dropped so far.")
	queue += query
	if (!running)
		running = TRUE
		drain()
	return TRUE

/// Sends queued requests one after another.
/datum/discord_bridge/proc/drain()
	set waitfor = FALSE
	while (length(queue))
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
		else
			failed++
	running = FALSE

/// Sends one request. TRUE when the bot answered. Sleeps.
/datum/discord_bridge/proc/deliver(query)
	return !isnull(core_hooks().http_get(query))

/// One line for staff status panels.
/datum/discord_bridge/proc/summary()
	return "queued [length(queue)], sent [sent], failed [failed], dropped [dropped]"

// ---------------------------------------------------------------------------
// Bot to world

/// Calls proc_ref on target with each record of discord2<name>.txt that has exactly fields fields.
/datum/discord_bridge/proc/on_record(name, datum/target, proc_ref, fields)
	if (!istext(name) || !length(name) || !proc_ref || !isnum(fields) || fields < 1)
		return FALSE
	LAZYSET(handlers, name, list(target, proc_ref, fields, isnull(target)))
	return TRUE

/datum/discord_bridge/proc/forget_record(name)
	LAZYREMOVE(handlers, name)

/// The path of record file name.
/datum/discord_bridge/proc/record_path(name)
	return "[record_dir]discord2[name].txt"

/// Reads and removes discord2<name>.txt. Returns its records with exactly fields fields, each a list of
/// text fields; empty when the file is missing.
/datum/discord_bridge/proc/read_records(name, fields)
	. = list()
	var/path = record_path(name)
	if (!fexists(path))
		return
	var/text = file2text(path)
	if (!istext(text))
		return
	fdel(path)
	for (var/line in splittext(replacetext(text, ascii2text(13), ""), "\n"))
		if (!length(line))
			continue
		var/list/parts = splittext(line, DISCORD_BRIDGE_FIELD_SEPARATOR)
		if (parts.len == fields)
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
		for (var/list/parts in read_records(name, handler[3]))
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
