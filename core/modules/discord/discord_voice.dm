// Discord voice: proximity and team voice through the launcher and Discord Social SDK lobbies.
//
// The launcher joins with byond://host:port?civ13_voice=<key>, a random per-connection secret only
// that launcher and this world know. The game, not the player, decides who hears whom:
// - Voice identity is the BYOND key. Every roster POST lists ckey, voice key and team. The bot gives
//   each ckey a Discord provisional account (or the player's linked account), hands the launcher its
//   token when it shows the voice key, and answers with the Discord user id of every ckey.
// - The bot keeps one voice lobby per world and one per team, with members set from that roster.
// - In the world call a player hears only the voice players their character can see, louder when
//   closer. The launcher polls with the civ13_voice_state topic (sha1 of a label and its key, so the
//   key never crosses the network again) and sets each participant's volume.
// - In the team call everyone on the same team hears the speaker's team key.
// - Discord's social features only go to players who meet its minimum age. The launcher asks the player and,
//   only when they confirm, adds civ13_age=1 to the join link. The roster then sends "age": 1 for them and
//   leaves the field out for everyone else; the bot refuses a member without it.
// Volume is presentation, not confidentiality: a modified client can still play the whole call.
//
// Game-neutral: the game says who can speak, hear and which team they are on, and whether a client
// holds its talk keys, through the hooks below; the core keeps the keys, the roster lease with the
// bot and the launcher's answers. Ported from Civ13's voice chat (code/modules/voice/voice_chat.dm).

#define DISCORD_VOICE_KEY_MIN 32
#define DISCORD_VOICE_KEY_MAX 64
#define CORE_HAS_DISCORD_VOICE 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/discord_voice_type = /datum/discord_voice
var/global/datum/discord_voice/discord_voice_instance = null

/// Returns the voice service, made on first use.
/proc/discord_voice()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/discord_voice // checked by DreamChecker; nothing at compile time
#endif
	if (!discord_voice_instance)
		discord_voice_instance = new discord_voice_type
	return discord_voice_instance

/datum/discord_voice
	/// Tiles a voice carries.
	var/range = 10
	/// Deciseconds a listener's in-sight list is reused.
	var/state_cache = 5
	/// Deciseconds between answered polls per voice key.
	var/poll_interval = 1
	/// Deciseconds between roster checks.
	var/roster_interval = 50
	/// Deciseconds after which an unchanged roster is sent again, shorter than the bot's lease.
	var/roster_keepalive = 200
	/// Deciseconds empty rosters keep going out after the last player leaves, so the bot empties its lobbies.
	var/empty_linger = 600
	var/tmp/roster_url = null
	var/tmp/roster_key = null
	var/tmp/token_url = null
	var/tmp/list/clients_by_key = null // voice key -> client
	var/tmp/list/keys_by_client = null // REF(client) -> voice key
	var/tmp/list/of_age = null // voice key -> TRUE when its join link confirmed Discord's minimum age
	var/tmp/list/poll_ids = null // poll id -> voice key
	var/tmp/list/answers = null // voice key -> list("at", "gen", "hear")
	var/tmp/list/poll_next = null // voice key -> world.time of the next answered poll
	var/tmp/list/generations = null // voice key -> list("gen", "mob", "alive")
	var/tmp/list/ids = null // ckey -> Discord user id, from the bot
	var/tmp/last_roster = null
	var/tmp/last_roster_at = -100000
	var/tmp/roster_busy = FALSE
	var/tmp/roster_timer = null
	var/tmp/empty_ack_at = null
	var/tmp/sent_empty = FALSE

// ---------------------------------------------------------------------------
// Game hooks

/// TRUE when M can talk (for example a conscious person).
/datum/discord_voice/proc/can_speak(mob/M)
	return ismob(M)

/// TRUE when M can hear (for example any living person, even knocked out).
/datum/discord_voice/proc/can_hear(mob/M)
	return ismob(M)

/// TRUE when listener and speaker are on the same storey (or z-level when places.dm is not included).
/datum/discord_voice/proc/can_hear_storey(mob/listener, mob/speaker)
#ifdef CORE_HAS_PLACES
	return same_storey(listener, speaker)
#else
	var/turf/tl = get_step(listener, 0)
	var/turf/tm = get_step(speaker, 0)
	return tl && tm && tl.z == tm.z
#endif

/// M's team call, as short text, or null for none.
/datum/discord_voice/proc/team_of(mob/M)
	return null

/// Optional world identifier included in roster payloads for multi-world bots, or null to omit it.
/datum/discord_voice/proc/roster_world()
	return null

/// TRUE while C holds the key for action ("talk" or "team_talk").
/datum/discord_voice/proc/holding(client/C, action)
	return FALSE

/// Sends a roster to the bot and returns its reply text, or null. Sleeps.
/datum/discord_voice/proc/post(body)
	return core_hooks().http_post(roster_url, body, list("Content-Type" = "application/json", "X-Webhook-Key" = roster_key))

// ---------------------------------------------------------------------------
// Set-up

/// Points voice at the bot: rosters go to <address>/voice_roster (https or loopback only, it carries
/// the webhook key) and launchers fetch their token from token_address. TRUE when rosters can be sent.
/datum/discord_voice/proc/configure(address, webhook_key, token_address = null)
	roster_url = discord_link().endpoint_for(address, "voice_roster")
	roster_key = istext(webhook_key) && length(webhook_key) ? webhook_key : null
	token_url = valid_token_url(token_address)
	return roster_url && roster_key ? TRUE : FALSE

/// url when it is a short http(s) address, otherwise null.
/datum/discord_voice/proc/valid_token_url(url)
	if (!istext(url) || length(url) > 512)
		return null
	var/static/regex/web = regex(@"^https?:/{2}[^\s/?#@]+(/[^\s?#]*)?$", "i")
	return web.Find(url) ? url : null

/// The voice key in a join link's topic text, or null. Anything malformed is ignored.
/datum/discord_voice/proc/key_from_topic(topic)
	if (!istext(topic) || !length(topic) || length(topic) > 2048)
		return null
	var/key = params2list(topic)["civ13_voice"]
	if (!istext(key) || length(key) < DISCORD_VOICE_KEY_MIN || length(key) > DISCORD_VOICE_KEY_MAX)
		return null
	var/static/regex/urlsafe = regex(@"^[A-Za-z0-9_-]+$")
	return urlsafe.Find(key) ? key : null

/// TRUE when a join link's topic text confirms Discord's minimum age. Only the exact value "1" counts.
/datum/discord_voice/proc/age_from_topic(topic)
	if (!istext(topic) || !length(topic) || length(topic) > 2048)
		return FALSE
	var/age = params2list(topic)["civ13_age"]
	return istext(age) && age == "1" ? TRUE : FALSE

/// The id a launcher polls with for key.
/datum/discord_voice/proc/poll_id(key)
	return sha1("civ13-voice-state:[key]")

/// TRUE when id looks like a Discord user id.
/datum/discord_voice/proc/is_discord_id(id)
	if (!istext(id))
		return FALSE
	var/static/regex/snowflake = regex(@"^[1-9][0-9]{16,19}$")
	return snowflake.Find(id) ? TRUE : FALSE

/// 0-100: how loud a speaker this many tiles away sounds.
/datum/discord_voice/proc/volume_at(distance)
	if (!isnum(distance) || distance < 0 || distance > range)
		return 0
	if (distance <= 2)
		return 100
	if (distance <= 5)
		return 75
	if (distance <= 8)
		return 50
	return 30

// ---------------------------------------------------------------------------
// Clients

/// Links voice key to C unless another client already holds it. age_confirmed is age_from_topic() of the
/// same join link. TRUE when linked.
/datum/discord_voice/proc/attach(client/C, key, age_confirmed = FALSE)
	if (!C || !key)
		return FALSE
	if (clients_by_key && clients_by_key[key] && clients_by_key[key] != C)
		return FALSE
	empty_ack_at = null
	sent_empty = FALSE
	LAZYSET(clients_by_key, key, C)
	var/old = key_of(C)
	if (old && old != key)
		forget(old)
	LAZYSET(keys_by_client, REF(C), key)
	LAZYSET(poll_ids, poll_id(key), key)
	if (age_confirmed)
		LAZYSET(of_age, key, TRUE)
	else
		LAZYREMOVE(of_age, key)
	if (!roster_timer)
#ifdef TIMER_STOPPABLE
		roster_timer = addtimer(CALLBACK(src, PROC_REF(roster_tick)), roster_interval, TIMER_LOOP | TIMER_STOPPABLE)
#else
		roster_timer = addtimer(CALLBACK(src, PROC_REF(roster_tick)), roster_interval, TIMER_LOOP)
#endif
	return TRUE

/// Unlinks C and forgets its voice state.
/datum/discord_voice/proc/detach(client/C)
	var/key = key_of(C)
	if (!key)
		return
	forget(key)

/// Drops everything kept for voice key, also when its client is already gone. A client that has joined
/// with another key since keeps that one.
/datum/discord_voice/proc/forget(key)
	LAZYREMOVE(clients_by_key, key)
	for (var/ref in keys_by_client)
		if (keys_by_client[ref] == key)
			LAZYREMOVE(keys_by_client, ref)
			break
	LAZYREMOVE(poll_ids, poll_id(key))
	LAZYREMOVE(of_age, key)
	LAZYREMOVE(answers, key)
	LAZYREMOVE(generations, key)
	LAZYREMOVE(poll_next, key)

/// The voice key C joined with, or null.
/datum/discord_voice/proc/key_of(client/C)
	return C && keys_by_client ? keys_by_client[REF(C)] : null

/// TRUE when C joined with a voice key and has a stable BYOND key (guest keys change every connect).
/datum/discord_voice/proc/eligible(client/C)
	var/key = key_of(C)
	return key && clients_by_key && clients_by_key[key] == C && !is_guest_account(C.ckey) ? TRUE : FALSE

/// The Discord user id C is heard as, or null until the bot has answered with one.
/datum/discord_voice/proc/voice_id(client/C)
	if (!eligible(C) || !ids)
		return null
	var/id = ids[C.ckey]
	return is_discord_id(id) ? id : null

/// The Discord user id M's player is heard as, or null when nobody using voice plays it.
/datum/discord_voice/proc/speaker_id(mob/M)
	return M && M.client ? voice_id(M.client) : null

/// Reads the bot's roster answer: {"ids": {ckey: Discord user id}}. TRUE when it was valid.
/datum/discord_voice/proc/take_ids(body)
	if (!istext(body) || length(body) > 262144)
		return FALSE
	var/list/answer = null
	try
		answer = json_decode(body)
	catch
		return FALSE
	if (!islist(answer) || !islist(answer["ids"]))
		return FALSE
	var/list/fresh = list()
	var/list/given = answer["ids"]
	for (var/account in given)
		var/id = given[account]
		if (istext(account) && ckey(account) == account && is_discord_id(id))
			fresh[account] = id
	ids = fresh
	answers = null
	return TRUE

/// C's generation, which grows when their body changes or dies, so the launcher drops old volumes at once.
/datum/discord_voice/proc/generation(client/C)
	var/key = key_of(C)
	var/list/entry = generations ? generations[key] : null
	var/mob/M = C.mob
	var/alive = can_hear(M) ? TRUE : FALSE
	if (!entry)
		entry = list("gen" = 1, "mob" = M, "alive" = alive)
		LAZYSET(generations, key, entry)
	else if (entry["mob"] != M || entry["alive"] != alive)
		entry["gen"] = entry["gen"] + 1
		entry["mob"] = M
		entry["alive"] = alive
	return entry["gen"]

/// Discord id -> volume for every voice player listener can see.
/datum/discord_voice/proc/audible(mob/listener)
	. = list()
	if (!can_hear(listener) || !isturf(listener.loc))
		return
	for (var/mob/M in hearers(range, listener)) // any storey: filtered by can_hear_storey below
		if (M == listener || !can_hear_storey(listener, M) || !can_speak(M))
			continue
		var/id = speaker_id(M)
		if (!id)
			continue
		var/volume = volume_at(get_dist(listener, M))
		if (volume > .[id])
			.[id] = volume

/// The launcher's answer for voice key, as JSON text.
/datum/discord_voice/proc/state(key)
	var/client/C = clients_by_key ? clients_by_key[key] : null
	var/id = voice_id(C)
	if (!id)
		var/list/waiting = list("v" = 1, "gen" = 0, "ready" = eligible(C) ? 0 : -1)
		if (eligible(C) && token_url)
			waiting["token_url"] = token_url
		return json_encode(waiting)
	var/list/cached = answers ? answers[key] : null
	if (!cached || world.time < cached["at"] || world.time >= cached["at"] + state_cache)
		cached = list("at" = world.time, "gen" = generation(C), "hear" = audible(C.mob))
		LAZYSET(answers, key, cached)
	var/speak = can_speak(C.mob)
	var/list/answer = list("v" = 1, "gen" = cached["gen"], "me" = id, "hear" = cached["hear"], "speak" = speak ? 1 : 0)
	answer["talk"] = speak && holding(C, "talk") ? 1 : 0
	if (token_url)
		answer["token_url"] = token_url
	var/team = team_of(C.mob)
	if (team && can_hear(C.mob))
		answer["team"] = team
		answer["team_talk"] = speak && holding(C, "team_talk") ? 1 : 0
	return json_encode(answer)

/// Answers a launcher's civ13_voice_state poll. Faster polls for one key get nothing back, never a ban.
/datum/discord_voice/proc/handle_topic(list/input)
	var/id = input["civ13_voice_state"]
	var/static/regex/hex40 = regex(@"^[0-9a-f]{40}$")
	if (!istext(id) || !hex40.Find(id))
		return ""
	var/key = poll_ids ? poll_ids[id] : null
	if (!key)
		return "{\"v\":1,\"gen\":0,\"ready\":-1}"
	var/next = poll_next ? poll_next[key] : null
	if (isnum(next) && world.time < next && world.time >= next - poll_interval)
		return ""
	LAZYSET(poll_next, key, world.time + poll_interval)
	return state(key)

// ---------------------------------------------------------------------------
// Roster

/// Every eligible voice player: ckey, voice key (so the bot can hand that launcher its token), team, and
/// "age" = 1 only when their join link confirmed it.
/datum/discord_voice/proc/roster()
	. = list()
	for (var/key in clients_by_key)
		var/client/C = clients_by_key[key]
		if (!eligible(C))
			continue
		var/team = can_hear(C.mob) ? team_of(C.mob) : null
		var/list/member = list("ckey" = C.ckey, "key" = key, "team" = team ? team : "")
		if (of_age && of_age[key])
			member["age"] = 1
		. += list(member)

/// Encodes the roster payload sent to the bot.
/datum/discord_voice/proc/roster_body()
	var/list/payload = list("v" = 1, "members" = roster())
	var/world_id = roster_world()
	if (istext(world_id) && length(world_id))
		payload["world"] = world_id
	return json_encode(payload)

/// TRUE when the roster changed or the keep-alive time has passed.
/datum/discord_voice/proc/roster_due(body, now)
	return body != last_roster || now < last_roster_at || now >= last_roster_at + roster_keepalive

/// Tracks the bot's acknowledgements of empty rosters. TRUE once empties have lingered long enough.
/datum/discord_voice/proc/empty_delivery_done(sent_at, received_at)
	if (isnull(empty_ack_at) || sent_at < empty_ack_at || received_at < sent_at)
		empty_ack_at = received_at
		return FALSE
	return sent_at >= empty_ack_at + empty_linger

/// Drops stale clients and sends the roster when it is due. Stops once nobody is left and the bot has
/// emptied its lobbies.
/datum/discord_voice/proc/roster_tick()
	set waitfor = FALSE
	if (clients_by_key)
		for (var/key in clients_by_key.Copy())
			var/client/C = clients_by_key[key]
			if (!C || key_of(C) != key)
				forget(key)
	if (roster_busy || !roster_url || !roster_key)
		return
	var/body = roster_body()
	if (!roster_due(body, world.time))
		return
	roster_busy = TRUE
	last_roster = body
	var/sent_at = world.time
	last_roster_at = sent_at
	sent_empty = !length(clients_by_key)
	var/reply = null
	// A failing HTTP client is an unanswered roster: it must not hold every later one back.
	try
		reply = post(body)
	catch (var/e)
		core_hooks().log_core("Discord voice: the roster request failed: [e].")
	roster_busy = FALSE
	if (!take_ids(reply))
		last_roster = null // retry on the next tick
		return
	if (sent_empty && !length(clients_by_key) && empty_delivery_done(sent_at, world.time) && roster_timer)
		deltimer(roster_timer)
		roster_timer = null
		empty_ack_at = null

#undef DISCORD_VOICE_KEY_MIN
#undef DISCORD_VOICE_KEY_MAX
