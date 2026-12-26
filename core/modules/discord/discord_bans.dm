// Discord bans and player notice payload helpers.
//
// Stores bans set from Discord (SQL/discord2ban.txt and SQL/discord2unban.txt) in a local JSON
// file so worlds can refuse banned accounts without a database, and optionally formats validated
// player_notice webhook payloads for away-character notifications.
//
// Ported from Pocket-Stronghold-13 (dwarfs/code/modules/hosting/bot_bridge.dm and
// discord_play_agent.dm) and Civ13 (code/modules/webhooks/discord_notices.dm).

#define CORE_HAS_DISCORD_BANS 1
#define DISCORD_BAN_EPOCH 10519200
#define DISCORD_BAN_NAME_LEN 45
#define DISCORD_BAN_TEXT_LEN 1024
#define DISCORD_BAN_NOTICE_TEXT 300
#define DISCORD_BAN_NOTICE_LAND 80

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/discord_ban_store_type = /datum/discord_ban_store
var/global/datum/discord_ban_store/discord_ban_store_instance = null

/// Returns the Discord ban store, made on first use.
/proc/discord_bans()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/discord_ban_store // checked by DreamChecker; nothing at compile time
#endif
	if (!discord_ban_store_instance)
		discord_ban_store_instance = new discord_ban_store_type
	return discord_ban_store_instance

/// Minutes since DISCORD_BAN_EPOCH (2020-01-01 00:00 UTC).
/proc/discord_ban_now()
	return round(world.realtime / 600) - DISCORD_BAN_EPOCH

/// Parses a ban duration like "1 hour", "3 days", "999 years", or "permanent" into minutes,
/// returning 0 for permanent or null when duration cannot be parsed.
/proc/discord_ban_minutes(duration)
	if (isnull(duration))
		return null
	duration = lowertext(trimtext("[duration]"))
	if (!length(duration))
		return null
	if (findtext(duration, "perm") == 1)
		return 0
	var/list/parts = splittext(duration, " ")
	if (length(parts) != 2)
		return null
	var/amount = text2num(parts[1])
	if (!isnum(amount) || amount <= 0)
		return null
	var/unit = parts[2]
	if (copytext(unit, -1) == "s")
		unit = copytext(unit, 1, -1)
	var/minutes
	switch (unit)
		if ("minute", "min")
			minutes = amount
		if ("hour", "hr")
			minutes = amount * 60
		if ("day")
			minutes = amount * 1440
		if ("week")
			minutes = amount * 10080
		if ("month")
			minutes = amount * 43200
		if ("year")
			if (amount >= 100)
				return 0 // "999 years" is how the bot spells permanent
			minutes = amount * 525600
		else
			return null
	return max(round(minutes), 1)

/datum/discord_ban_store
	var/path = "data/discord_bans.json"
	var/loaded = FALSE
	/// ckey -> list("admin", "reason", "duration", "set", "until"); until is minutes since
	/// DISCORD_BAN_EPOCH, 0 for a permanent ban.
	var/list/bans = null
	/// Optional trailing hint appended to the refusal description (for example an appeal server).
	var/appeal_text = null

// ---------------------------------------------------------------------------
// Game hooks

/// Logs storage errors. Games may override to route to their own server log.
/datum/discord_ban_store/proc/log_error(message)
	world.log << message

/// Called after a valid ban has been stored and saved.
/datum/discord_ban_store/proc/on_ban(key, duration, reason, admin, list/entry)
	return

/// Called after an active ban has been removed and saved.
/datum/discord_ban_store/proc/on_unban(key, admin)
	return

/// Called when add() receives an unreadable duration string.
/datum/discord_ban_store/proc/on_invalid_duration(key, duration, admin)
	return

// ---------------------------------------------------------------------------
// Persistence and ban operations

/// Cleans untrusted text from Discord for storage and display.
/datum/discord_ban_store/proc/clean_text(text, limit)
	if (!istext(text))
		return ""
	return trimtext(html_encode(copytext_char(trimtext(text), 1, limit + 1)))

/// Formats a remaining ban duration in minutes using pure-DM minute/hour/day units.
/datum/discord_ban_store/proc/format_remaining(minutes)
	var/remaining = max(1, round(minutes))
	if (remaining >= 1440)
		var/days = round(remaining / 1440)
		var/hours = round((remaining % 1440) / 60)
		return "[days] day[days == 1 ? "" : "s"][hours ? " and [hours] hour[hours == 1 ? "" : "s"]" : ""]"
	if (remaining >= 60)
		var/hours = round(remaining / 60)
		var/mins = remaining % 60
		return "[hours] hour[hours == 1 ? "" : "s"][mins ? " and [mins] minute[mins == 1 ? "" : "s"]" : ""]"
	return "[remaining] minute[remaining == 1 ? "" : "s"]"

/// Loads bans from path once. Keeps bans empty when missing and fails closed on invalid JSON.
/datum/discord_ban_store/proc/load()
	if (!islist(bans))
		bans = list()
	if (loaded)
		return TRUE
	loaded = TRUE
	if (!istext(path) || !length(path) || !fexists(path))
		return TRUE
	var/raw = null
	try
		raw = file2text(path)
	catch
		raw = null
	if (!istext(raw) || !length(raw))
		log_error("ERROR: [path] could not be read; Discord bans were not loaded.")
		return FALSE
	var/list/data = null
	try
		data = json_decode(raw)
	catch
		data = null
	if (!islist(data))
		log_error("ERROR: [path] is not valid JSON; Discord bans were not loaded.")
		return FALSE
	for (var/key in data)
		if (istext(key) && ckey(key) == key && islist(data[key]))
			bans[key] = data[key]
	return TRUE

/// Saves bans to path, deleting the existing file first so text2file() never appends. Fails closed.
/datum/discord_ban_store/proc/save()
	if (!istext(path) || !length(path))
		return FALSE
	if (!islist(bans))
		bans = list()
	if (fexists(path) && (!fdel(path) || fexists(path)))
		log_error("ERROR: could not replace [path]; Discord bans were not written.")
		return FALSE
	if (!text2file(json_encode(bans), path))
		log_error("ERROR: could not write [path]; Discord bans may be stale.")
		return FALSE
	return TRUE

/// Adds or updates a Discord ban for key. Returns TRUE when stored, FALSE on invalid key/duration.
/datum/discord_ban_store/proc/add(key, duration, reason, admin)
	load()
	key = ckey(key)
	admin = clean_text(admin, DISCORD_BAN_NAME_LEN)
	if (!length(admin))
		admin = "Discord"
	reason = clean_text(reason, DISCORD_BAN_TEXT_LEN)
	if (!length(reason))
		reason = "No reason given"
	if (!length(key))
		return FALSE
	var/minutes = discord_ban_minutes(duration)
	if (isnull(minutes))
		on_invalid_duration(key, duration, admin)
		return FALSE
	var/list/entry = list(
		"admin" = admin,
		"reason" = reason,
		"duration" = minutes ? html_encode("[duration]") : "permanent",
		"set" = time2text(world.realtime, "YYYY-MM-DD hh:mm"),
		"until" = minutes ? discord_ban_now() + minutes : 0,
	)
	bans[key] = entry
	save()
	on_ban(key, duration, reason, admin, entry)
	return TRUE

/// Removes an active Discord ban for key. Returns TRUE when a ban existed and was removed.
/datum/discord_ban_store/proc/remove(key, admin)
	load()
	key = ckey(key)
	if (!length(key) || !bans[key])
		return FALSE
	bans -= key
	save()
	admin = clean_text(admin, DISCORD_BAN_NAME_LEN)
	if (!length(admin))
		admin = "Discord"
	on_unban(key, admin)
	return TRUE

/// Returns the active ban entry for key, or null. Expired bans are pruned and saved.
/datum/discord_ban_store/proc/active(key)
	load()
	key = ckey(key)
	if (!length(key))
		return null
	var/list/ban = bans[key]
	if (!islist(ban))
		return null
	if (isnum(ban["until"]) && ban["until"] > 0 && ban["until"] <= discord_ban_now())
		bans -= key
		save()
		return null
	return ban

/// Returns a world/IsBanned()-compatible refusal list for key, or null when not banned.
/datum/discord_ban_store/proc/refusal(key)
	var/list/ban = active(key)
	if (!ban)
		return null
	var/until = ban["until"] ? " It ends in about [format_remaining(ban["until"] - discord_ban_now())]." : " It is permanent."
	var/hint = istext(appeal_text) && length(appeal_text) ? " [appeal_text]" : ""
	return list("reason" = "banned", "desc" = "\nReason: You were banned by [ban["admin"]] on [ban["set"]]: [ban["reason"]].[until][hint]")

#ifdef CORE_HAS_DISCORD_BRIDGE
/datum/discord_ban_store/proc/record_ban(admin, key, duration, reason)
	add(key, duration, reason, admin)

/datum/discord_ban_store/proc/record_unban(admin, key)
	remove(key, admin)

/// Registers discord2ban.txt (4 fields) and discord2unban.txt (2 fields) on B (or discord_bridge()).
/datum/discord_ban_store/proc/register_ban_records(datum/discord_bridge/B = null)
	if (!B)
		B = discord_bridge()
	if (!istype(B))
		return FALSE
	var/ok_ban = B.on_record("ban", src, PROC_REF(record_ban), 4)
	var/ok_unban = B.on_record("unban", src, PROC_REF(record_unban), 2)
	return ok_ban && ok_unban
#endif

// ---------------------------------------------------------------------------
// Player notice payload helper

/// Strips HTML tags and control characters and caps plain text to limit characters.
/proc/discord_notice_plain_text(text, limit = DISCORD_BAN_NOTICE_TEXT)
	if (!istext(text))
		return ""
	var/static/regex/tags = regex(@"<[^>]*>", "g")
	var/static/regex/controls = regex(@"[\x00-\x1F\x7F]+", "g")
	var/clean = html_decode(tags.Replace(text, ""))
	clean = trimtext(controls.Replace(clean, " "))
	if (length_char(clean) > limit)
		clean = copytext_char(clean, 1, limit + 1)
	return clean

/// Builds and validates a player_notice webhook payload, or returns null when invalid.
/proc/discord_player_notice_payload(account_key, kind, text, land = null, slot = null, list/allowed_kinds = null)
	if (!istext(account_key) || !istext(kind) || !length(kind))
		return null
	if (islist(allowed_kinds) && !(kind in allowed_kinds))
		return null
	var/static/regex/ckey_pat = regex(@"^[a-z0-9]{1,32}$")
	var/is_discord_acct = FALSE
#ifdef CORE_HAS_DISCORD_LINK
	is_discord_acct = is_discord_account_key(account_key)
#else
	var/static/regex/discord_acct_pat = regex(@"^d:[1-9][0-9]{16,19}$")
	is_discord_acct = discord_acct_pat.Find(account_key) ? TRUE : FALSE
#endif
	if (!ckey_pat.Find(account_key) && !is_discord_acct)
		return null
	var/clean_text = discord_notice_plain_text(text, DISCORD_BAN_NOTICE_TEXT)
	if (!length(clean_text))
		return null
	var/list/payload = list(
		"ckey" = account_key,
		"kind" = kind,
		"text" = clean_text,
	)
	if (istext(land) && length(land))
		var/clean_land = discord_notice_plain_text(land, DISCORD_BAN_NOTICE_LAND)
		if (length(clean_land))
			payload["land"] = clean_land
	if (!isnull(slot))
		payload["slot"] = slot
	return payload

#undef DISCORD_BAN_NAME_LEN
#undef DISCORD_BAN_TEXT_LEN
#undef DISCORD_BAN_NOTICE_TEXT
#undef DISCORD_BAN_NOTICE_LAND
