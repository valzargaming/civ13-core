// Admin-help tickets in Discord. A player's admin help (or mentor help) opens a ticket, or adds to the
// one they already have open, and staff replies in either direction join it. Every change goes to the
// bot as a "ticket" request over the Discord bridge; the bot keeps one private Discord thread per
// ticket, adds the player when their account is linked, and sends closes back as
// discord2ticket.txt records: closer:::ckey:::how:::ticket id.
//
// Tickets live in memory only. A closed ticket reopens when its player writes again within
// reopen_time; an open ticket with no activity for idle_time expires the next time anyone looks it
// up, so nothing runs on a timer. A close from Discord applies only to the ticket its button was
// made for, so a stale button never closes a newer ticket.
//
// Game-neutral: the game says who counts as staff online, tells players and staff what happened and
// names its round through the hooks below. Ported from Civ13's ahelp tickets
// (code/modules/admin/verbs/ahelp_tickets.dm).

#define CORE_HAS_DISCORD_TICKETS 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/discord_tickets_type = /datum/discord_tickets
var/global/datum/discord_tickets/discord_tickets_instance = null

/// Returns the ticket service, made on first use.
/proc/discord_tickets()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/discord_tickets // checked by DreamChecker; nothing at compile time
#endif
	if (!discord_tickets_instance)
		discord_tickets_instance = new discord_tickets_type
	return discord_tickets_instance

/datum/discord_ticket
	/// "<round>-<n>", unique per world for the round.
	var/id
	var/ckey
	var/key
	/// "ahelp" or "mhelp".
	var/kind = "ahelp"
	/// "open", "resolved", "closed", "rejected" or "expired".
	var/state = "open"
	/// world.time of the last line.
	var/last_activity = 0
	/// world.time it stopped being open.
	var/closed_at = 0
	var/closed_by = null

/datum/discord_tickets
	/// Deciseconds a closed ticket can still be reopened by its player.
	var/reopen_time = 3000
	/// Deciseconds an open ticket may go without a line before it expires.
	var/idle_time = 36000
	var/tmp/list/tickets = null // ckey -> that player's latest /datum/discord_ticket
	var/tmp/count = 0

/datum/discord_tickets/New()
	..()
	discord_bridge().on_record("ticket", src, PROC_REF(close_from_discord), 4)

// ---------------------------------------------------------------------------
// Game hooks

/// The round's id, the first part of every ticket id.
/datum/discord_tickets/proc/round_id()
	return "round"

/// How many staff who can answer admin helps are online. The bot pings staff only when nobody can.
/datum/discord_tickets/proc/staff_online()
	return 0

/// Tells the player with ckey something about their ticket. Names from Discord in message are already
/// HTML-escaped; do not escape it again.
/datum/discord_tickets/proc/notify_player(ckey, message)
	return

/// Tells staff in game something about a ticket. message is HTML-safe like notify_player()'s.
/datum/discord_tickets/proc/notify_staff(message)
	core_hooks().alert_staff(message)

// ---------------------------------------------------------------------------
// Tickets

/// The ticket of ckey when it is open, or closed recently enough to reopen; otherwise null. An idle
/// open ticket expires here.
/datum/discord_tickets/proc/ticket_of(ckey)
	ckey = ckey(ckey)
	var/datum/discord_ticket/T = tickets ? tickets[ckey] : null
	if (!T)
		return null
	if (T.state == "open")
		if (world.time - T.last_activity <= idle_time)
			return T
		T.state = "expired"
		T.closed_at = world.time
		T.closed_by = "nobody (no reply in time)"
		send_event("expired", T, "", "", TRUE)
		return null
	if (T.state != "expired" && world.time - T.closed_at <= reopen_time)
		return T
	return null

/// Every open ticket, for staff menus.
/datum/discord_tickets/proc/open_tickets()
	. = list()
	for (var/account in tickets)
		var/datum/discord_ticket/T = ticket_of(account)
		if (T && T.state == "open")
			. += T

/// Adds a line to the player's ticket, opening or reopening it when open is TRUE, and tells the bot.
/// kind is "ahelp" or "mhelp". attachments is an optional list of sanitized attachment dicts.
/// Returns the ticket, or null when there was nothing to add to.
/datum/discord_tickets/proc/note(ckey, key, kind, author, text, from_staff = FALSE, open = TRUE, list/attachments = null)
	ckey = ckey(ckey)
	if (!length(ckey) || (!istext(text) && !length(attachments)))
		return null
	if (!istext(text))
		text = ""
	if (!length(text) && !length(attachments))
		return null
	var/datum/discord_ticket/T = ticket_of(ckey)
	var/event = "message"
	if (!T)
		if (!open)
			return null
		T = new
		count++
		T.id = "[round_id()]-[count]"
		T.ckey = ckey
		T.key = istext(key) && length(key) ? key : ckey
		T.kind = kind == "mhelp" ? "mhelp" : "ahelp"
		LAZYSET(tickets, ckey, T)
		event = "open"
	else if (T.state != "open")
		if (!open)
			return null
		T.state = "open"
		T.closed_at = 0
		T.closed_by = null
		event = "reopen"
	T.last_activity = world.time
	send_event(event, T, author, text, from_staff, attachments)
	return T

/// Attaches one or more evidence/screenshot descriptors to ckey's ticket thread.
/// Opens a new ahelp ticket only when open is TRUE. Returns TRUE when queued to the bridge.
/datum/discord_tickets/proc/attach(ckey, author, list/attachments, message = "", from_staff = TRUE, open = FALSE, kind = "ahelp")
	ckey = ckey(ckey)
	if (!length(ckey) || !islist(attachments) || !length(attachments))
		return FALSE
	var/list/clean = sanitize_attachments(attachments)
	if (!length(clean))
		return FALSE
	var/datum/discord_ticket/T = ticket_of(ckey)
	var/event = "attachment"
	if (!T)
		if (!open)
			return FALSE
		T = new
		count++
		T.id = "[round_id()]-[count]"
		T.ckey = ckey
		T.key = ckey
		T.kind = kind == "mhelp" ? "mhelp" : "ahelp"
		LAZYSET(tickets, ckey, T)
		event = "open"
	else if (T.state != "open")
		if (!open)
			return FALSE
		T.state = "open"
		T.closed_at = 0
		T.closed_by = null
		event = "reopen"
	T.last_activity = world.time
	return send_event(event, T, author, istext(message) ? message : "", from_staff, clean)

/// Validates and strips attachment descriptors to safe wire fields.
/datum/discord_tickets/proc/sanitize_attachments(list/attachments)
	. = list()
	if (!islist(attachments))
		return
	var/limit = min(length(attachments), 8)
	for (var/i in 1 to limit)
		var/list/item = attachments[i]
		if (!islist(item))
			continue
		var/name = istext(item["name"]) ? trim(copytext_char(item["name"], 1, 129)) : ""
		var/kind = istext(item["kind"]) ? lowertext(trim(copytext_char(item["kind"], 1, 33))) : "evidence"
		var/url = istext(item["url"]) ? trim(copytext(item["url"], 1, 513)) : null
		var/path = istext(item["path"]) ? trim(copytext(item["path"], 1, 257)) : null
		if (!length(name) || (!length(url) && !length(path)))
			continue
		if (url && copytext(lowertext(url), 1, 9) != "https://")
			url = null
		if (path && (findtext(path, "..") || copytext(path, 1, 2) == "/"))
			path = null
		if (!url && !path)
			continue
		var/list/entry = list("name" = name, "kind" = kind)
		if (url)
			entry["url"] = url
		if (path)
			entry["path"] = path
		if (istext(item["hash"]) && length(item["hash"]))
			entry["hash"] = copytext(item["hash"], 1, 129)
		if (isnum(item["bytes"]) && item["bytes"] > 0)
			entry["bytes"] = round(item["bytes"])
		if (istext(item["content_type"]) && length(item["content_type"]))
			entry["content_type"] = copytext(item["content_type"], 1, 65)
		. += list(entry)

/// Closes ckey's open ticket as how ("resolved", "closed" or "rejected") for closer. Returns TRUE
/// when a ticket closed. from_discord is TRUE when the close came from the bot, which already knows.
/datum/discord_tickets/proc/close(ckey, closer, how = "resolved", from_discord = FALSE)
	var/datum/discord_ticket/T = ticket_of(ckey)
	if (!T || T.state != "open")
		return FALSE
	if (how != "resolved" && how != "rejected")
		how = "closed"
	T.state = how
	T.closed_at = world.time
	T.closed_by = closer
	notify_player(T.ckey, "[closer] marked your admin help as [how]. Ask for help again if you still need it.")
	notify_staff("[closer] marked [T.key]'s admin help #[T.id] as [how][from_discord ? " from Discord" : ""].")
	core_hooks().log_core("TICKET: [closer] marked [T.key]'s admin help #[T.id] as [how][from_discord ? " (Discord)" : ""].")
	if (!from_discord)
		send_event(how, T, closer, "", TRUE)
	return TRUE

/// Sends one ticket event to the bot.
/datum/discord_tickets/proc/send_event(event, datum/discord_ticket/T, author, text, from_staff = FALSE, list/attachments = null)
	if (!T)
		return FALSE
	var/list/payload = list(
		"event" = event,
		"id" = T.id,
		"kind" = T.kind,
		"ckey" = T.ckey,
		"key" = T.key,
		"author" = author,
		"from_staff" = from_staff ? TRUE : FALSE,
		"message" = text,
		"staff_online" = staff_online(),
	)
	if (islist(attachments) && length(attachments))
		var/list/clean = sanitize_attachments(attachments)
		if (length(clean))
			payload["attachments"] = clean
	return discord_bridge().send("ticket", payload)

/// A close record from the bot: closer:::ckey:::how:::ticket id.
/datum/discord_tickets/proc/close_from_discord(closer, account, how, ticket_id)
	// Cut by characters before escaping, so neither a letter nor an entity is ever cut in half.
	closer = html_encode(trim(copytext_char(closer, 1, 46)))
	account = ckey(account)
	if (!length(closer) || !length(account))
		return FALSE
	var/datum/discord_ticket/T = ticket_of(account)
	if (!T || T.id != trim(ticket_id))
		return FALSE
	return close(account, "[closer] (Discord)", lowertext(trim(how)), TRUE)
