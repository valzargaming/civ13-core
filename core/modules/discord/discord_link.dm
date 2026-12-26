// Discord account links: players link their BYOND account to Discord from inside the game.
//
// In Discord the bot gives the player a private single-use code. They type it in game; BYOND has
// already signed them in, so the world vouches for the ckey and the code vouches for the Discord
// account. The world POSTs both to the bot's <address>/discord_verify (the key in an
// X-Webhook-Key header, never in the URL) and shows the bot's answer. The bot does the actual
// registration; the link reaches the world with its next copy of the link list (set_links()).
//
// The address must be https, or http on loopback, because the request carries a live code.
// Ported from Civ13's Verify Discord (code/modules/client/discord_verify.dm).

#define DISCORD_LINK_COOLDOWN 100
#define CORE_HAS_DISCORD_LINK 1

var/global/discord_link_type = /datum/discord_link
var/global/datum/discord_link/discord_link_instance = null

/// Returns the Discord link service, made on first use.
/proc/discord_link()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/discord_link // checked by DreamChecker; nothing at compile time
#endif
	if (!discord_link_instance)
		discord_link_instance = new discord_link_type
	return discord_link_instance

/// TRUE when account (a key or a ckey) is a BYOND guest, whose key changes every connect. An account whose
/// own name merely starts with "guest" is not one.
/proc/is_guest_account(account)
	var/static/regex/guest = regex(@"^guestw?[0-9]*$")
	return guest.Find(ckey(account)) ? TRUE : FALSE

/// TRUE when id is a Discord snowflake (17-20 digits, non-zero first digit).
/proc/is_discord_id(id)
	if (!istext(id))
		return FALSE
	var/static/regex/snowflake = regex(@"^[1-9][0-9]{16,19}$")
	return snowflake.Find(id) ? TRUE : FALSE

/// TRUE when key is a Discord-only account identifier ("d:<17-20 digit snowflake>").
/proc/is_discord_account_key(key)
	if (!istext(key))
		return FALSE
	var/static/regex/pattern = regex(@"^d:[1-9][0-9]{16,19}$")
	return pattern.Find(key) ? TRUE : FALSE

/datum/discord_link
	var/tmp/endpoint = null
	var/tmp/key = null
	// ckey -> Discord id, from the bot's link list.
	var/tmp/list/links = null
	var/tmp/approved_file_text = null
	var/tmp/list/next_try = null // ckey -> world.time
	var/tmp/list/busy = null

/// Sends the request body to the bot and returns its reply text, or null. Sleeps.
/datum/discord_link/proc/post(body)
	return core_hooks().http_post(endpoint, body, list("Content-Type" = "application/json", "X-Webhook-Key" = key))

/// Points the service at the bot's webhook address with its key. TRUE when the address is safe to use.
/datum/discord_link/proc/configure(address, webhook_key)
	endpoint = endpoint_for(address)
	if (!endpoint && istext(address) && length(address))
		core_hooks().log_core("Discord links: the bot's address is neither https nor loopback, so linking in game stays off.")
	key = istext(webhook_key) && length(webhook_key) ? webhook_key : null
	return enabled()

/datum/discord_link/proc/enabled()
	return endpoint && key ? TRUE : FALSE

/// <address>/<path> when the address is https or loopback http, otherwise null.
/datum/discord_link/proc/endpoint_for(address, path = "discord_verify")
	if (!istext(address) || length(address) > 2048)
		return null
	var/regex/safe = regex(@"^(https:/{2}[^\s/?#@]+|http:/{2}(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?)(/[^\s?#]*)?$", "i")
	if (!safe.Find(address))
		return null
	var/regex/trailing = regex(@"/+$")
	return "[trailing.Replace(address, "")]/[path]"

/// "abcd efgh" or "ABCD-EFGH" as "ABCDEFGH", or null when it cannot be a code (the bot's alphabet has no 0, O, 1 or I).
/datum/discord_link/proc/clean_code(code)
	if (!istext(code) || length(code) > 32)
		return null
	var/clean = uppertext(replacetext(replacetext(replacetext(code, " ", ""), "-", ""), "\t", ""))
	var/regex/valid = regex(@"^[A-HJ-NP-Z2-9]{8}$")
	return valid.Find(clean) ? clean : null

/// The bot's answer as list("ok", "message"). Never null.
/datum/discord_link/proc/parse_answer(body)
	var/list/answer = null
	if (istext(body) && length(body) <= 4096)
		try
			answer = json_decode(body)
		catch
			answer = null
	if (!islist(answer) || !istext(answer["message"]) || !length(answer["message"]))
		return list("ok" = FALSE, "message" = "The Discord bot did not answer. Try again in a minute.")
	return list("ok" = answer["ok"] ? TRUE : FALSE, "message" = copytext_char(answer["message"], 1, 401))

/// Replaces the link list with ckey -> Discord id pairs from the bot.
/datum/discord_link/proc/set_links(list/pairs)
	links = list()
	for (var/account in pairs)
		var/id = pairs[account]
		if (istext(account) && istext(id) && length(id))
			links[ckey(account)] = id
	return links.len

/// The Discord id linked to account, or null.
/datum/discord_link/proc/linked_id(account)
	return links ? links[ckey(account)] : null

/// Resolves a Discord snowflake (or "d:<id>" account key) to its linked BYOND ckey, or null.
/datum/discord_link/proc/ckey_for_discord_id(discord_id)
	if (!istext(discord_id) || !length(discord_id) || !islist(links))
		return null
	if (is_discord_account_key(discord_id))
		discord_id = copytext(discord_id, 3)
	else if (!is_discord_id(discord_id))
		return null
	for (var/account in links)
		if ("[links[account]]" == discord_id)
			return ckey(account)
	return null

/// Resolves a "d:<id>" account key to its linked BYOND ckey (or returns account_key unchanged if
/// unlinked), or normalizes a BYOND key/ckey via ckey(). Returns null for invalid input.
/datum/discord_link/proc/resolve_account_ckey(account_key)
	if (!istext(account_key) || !length(account_key))
		return null
	if (is_discord_account_key(account_key))
		var/linked = ckey_for_discord_id(account_key)
		return linked ? linked : account_key
	var/normalized = ckey(account_key)
	return length(normalized) ? normalized : null

/// Loads ckey = discord_id pairs from path, skipping re-parse when unchanged unless force is TRUE.
/// When strict is TRUE, fails closed (returning null without overwriting links) unless every row
/// matches the approved-list contract and there are no duplicate ckeys or Discord IDs.
/// When strict is FALSE, skips comments, blank lines, and malformed lines and returns links.len.
/datum/discord_link/proc/load_approved_file(path, force = FALSE, strict = FALSE)
	if (!istext(path) || !length(path) || !fexists(path))
		return strict ? null : 0
	var/raw = null
	try
		raw = file2text(path)
	catch
		return strict ? null : 0
	if (!istext(raw))
		return strict ? null : 0
	if (!force && raw == approved_file_text)
		return links ? links.len : 0
	var/list/pairs = list()
	if (strict)
		if (!length(raw))
			return null
		if (raw != "\n")
			var/normalized = replacetext(raw, ascii2text(13) + "\n", "\n")
			if (normalized == "\n" || findtext(normalized, ascii2text(13)))
				return null
			if (copytext(normalized, length(normalized)) != "\n")
				return null
			var/list/rows = splittext(normalized, "\n")
			var/list/seen_ids = list()
			var/static/regex/row_format = regex(@"^[A-Za-z0-9_ \t]+=[ \t]*[1-9][0-9]{16,19}[ \t]*$")
			var/static/regex/key_format = regex(@"^[a-z0-9]{1,256}$")
			var/row_index = 0
			for (var/row in rows)
				row_index++
				if (row_index == rows.len && row == "")
					continue
				if (!row_format.Find(row))
					return null
				var/list/fields = splittext(row, "=")
				var/account = ckey(fields[1])
				var/discord_id = trimtext(fields[2])
				if (!key_format.Find(account) || !is_discord_id(discord_id))
					return null
				if ((account in pairs) || (discord_id in seen_ids))
					return null
				pairs[account] = discord_id
				seen_ids += discord_id
	else
		for (var/line in splittext(replacetext(raw, ascii2text(13), ""), "\n"))
			var/trimmed = trimtext(line)
			if (!length(trimmed) || copytext(trimmed, 1, 2) == "#")
				continue
			var/sep = findtext(trimmed, "=")
			if (!sep)
				continue
			var/account = ckey(copytext(trimmed, 1, sep))
			var/discord_id = trimtext(copytext(trimmed, sep + 1))
			if (length(account) && is_discord_id(discord_id))
				pairs[account] = discord_id
	set_links(pairs)
	approved_file_text = raw
	return links.len

/// Checks code for account with the bot. Returns list("ok", "message") for the player; the message is
/// plain text from the bot, so escape it before showing it as HTML. Sleeps.
/datum/discord_link/proc/verify(account, code)
	account = ckey(account)
	if (!length(account) || is_guest_account(account))
		return list("ok" = FALSE, "message" = "Guest accounts cannot be linked. Sign in to BYOND first.")
	if (linked_id(account))
		return list("ok" = FALSE, "message" = "This BYOND account is already linked to Discord.")
	if (!enabled())
		return list("ok" = FALSE, "message" = "This server is not connected to the Discord bot.")
	var/clean = clean_code(code)
	if (!clean)
		return list("ok" = FALSE, "message" = "That is not a verification code. Codes are eight letters and digits, like ABCD-EFGH.")
	LAZYINITLIST(next_try)
	if (account in busy)
		return list("ok" = FALSE, "message" = "Your last code is still being checked.")
	if (world.time < next_try[account])
		return list("ok" = FALSE, "message" = "Wait a few seconds before trying another code.")
	next_try[account] = world.time + DISCORD_LINK_COOLDOWN
	LAZYADD(busy, account)
	var/reply = null
	// Whatever goes wrong in the game's HTTP client, the account must not stay "being checked".
	try
		reply = post(json_encode(list("ckey" = account, "code" = clean)))
	catch (var/e)
		core_hooks().log_core("Discord links: the request failed: [e].")
	var/list/answer = parse_answer(reply)
	LAZYREMOVE(busy, account)
	core_hooks().log_core("[account] tried to link Discord: [answer["ok"] ? "linked" : "refused"].")
	return answer

#undef DISCORD_LINK_COOLDOWN
