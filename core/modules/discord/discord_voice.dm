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

#ifndef DISCORD_VOICE_KEY_MIN
#define DISCORD_VOICE_KEY_MIN 32
#endif
#ifndef DISCORD_VOICE_KEY_MAX
#define DISCORD_VOICE_KEY_MAX 64
#endif
#ifndef DISCORD_VOICE_WHISPER_RANGE
#define DISCORD_VOICE_WHISPER_RANGE 3
#endif
#ifndef DISCORD_VOICE_NORMAL_RANGE
#define DISCORD_VOICE_NORMAL_RANGE 10
#endif
#ifndef DISCORD_VOICE_SHOUT_RANGE
#define DISCORD_VOICE_SHOUT_RANGE 18
#endif
#ifndef DISCORD_VOICE_OCCLUDED_RANGE
#define DISCORD_VOICE_OCCLUDED_RANGE 3
#endif
#ifndef DISCORD_VOICE_WALL_MUFFLE
#define DISCORD_VOICE_WALL_MUFFLE 65
#endif
#ifndef DISCORD_VOICE_DEFAULT_VOLUME
#define DISCORD_VOICE_DEFAULT_VOLUME 100
#endif
#ifndef DISCORD_VOICE_MIN_VOLUME
#define DISCORD_VOICE_MIN_VOLUME 0
#endif
#ifndef DISCORD_VOICE_MAX_VOLUME
#define DISCORD_VOICE_MAX_VOLUME 200
#endif
#ifndef DISCORD_VOICE_MATRIX_MAX
#define DISCORD_VOICE_MATRIX_MAX 128
#endif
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
	/// Tiles a normal voice carries.
	var/range = DISCORD_VOICE_NORMAL_RANGE
	/// Tiles a whispered voice carries.
	var/whisper_range = DISCORD_VOICE_WHISPER_RANGE
	/// Tiles a shouted voice carries.
	var/shout_range = DISCORD_VOICE_SHOUT_RANGE
	/// Tiles a muffled voice carries through walls when wall_muffle() opts in.
	var/occluded_range = DISCORD_VOICE_OCCLUDED_RANGE
	/// Opt-in: include speak mode, muffle, radio, self-mute/deaf, and in-game volume in state().
	var/enable_voice_controls = FALSE
	/// Opt-in: include the pairwise routing matrix in roster_body().
	var/enable_voice_matrix = FALSE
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
	var/tmp/list/virtual_by_key = null // voice key -> list("mob", "ckey", "talk", "team_talk", "radio_talk")
	var/tmp/list/virtual_keys_by_mob = null // REF(mob) -> voice key
	var/tmp/list/of_age = null // voice key -> TRUE when its join link confirmed Discord's minimum age
	var/tmp/list/poll_ids = null // poll id -> voice key
	var/tmp/list/answers = null // voice key -> list("at", "gen", "hear", ...)
	var/tmp/list/poll_next = null // voice key -> world.time of the next answered poll
	var/tmp/list/generations = null // voice key -> list("gen", "mob", "alive")
	var/tmp/list/ids = null // ckey -> Discord user id, from the bot
	var/tmp/list/modes_by_key = null // voice key -> "whisper" | "normal" | "shout"
	var/tmp/list/self_mute_by_key = null // voice key -> TRUE
	var/tmp/list/self_deaf_by_key = null // voice key -> TRUE
	var/tmp/list/volume_by_key = null // voice key -> 0..200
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

/// TRUE while C holds the key for action ("talk", "team_talk", or "radio_talk").
/datum/discord_voice/proc/holding(client/C, action)
	return FALSE

/// Opt-in hook: muffle percentage (0-100) for a speaker within occluded_range not in direct sight, or 0 to block.
/datum/discord_voice/proc/wall_muffle(mob/listener, mob/speaker)
	return 0

/// Opt-in hook: Discord id -> volume (0-100) for every voice player transmitting over a radio listener can receive.
/datum/discord_voice/proc/radio_audible(mob/listener)
	return list()

/// Opt-in hook: adds game-specific radio fields (for example "radio_freq") to state()'s answer list for M.
/datum/discord_voice/proc/radio_state(mob/M, list/answer)
	return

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

/// TRUE when key is a well-formed 32-64 char URL-safe voice secret.
/datum/discord_voice/proc/valid_key(key)
	if (!istext(key) || length(key) < DISCORD_VOICE_KEY_MIN || length(key) > DISCORD_VOICE_KEY_MAX)
		return FALSE
	var/static/regex/urlsafe = regex(@"^[A-Za-z0-9_-]+$")
	return urlsafe.Find(key) ? TRUE : FALSE

/// The voice key in a join link's topic text, or null. Anything malformed is ignored.
/datum/discord_voice/proc/key_from_topic(topic)
	if (!istext(topic) || !length(topic) || length(topic) > 2048)
		return null
	var/key = params2list(topic)["civ13_voice"]
	return valid_key(key) ? key : null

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

/// Proximity range in tiles for speak mode ("whisper", "normal", or "shout").
/datum/discord_voice/proc/speak_range_tiles(mode)
	switch (mode)
		if ("whisper")
			return whisper_range
		if ("shout")
			return shout_range
	return range

/// 0-100: how loud a speaker this many tiles away sounds within max_range.
/datum/discord_voice/proc/volume_at(distance, max_range = null)
	if (isnull(max_range))
		max_range = range
	if (!isnum(distance) || distance < 0 || !isnum(max_range) || max_range <= 0 || distance > max_range)
		return 0
	if (max_range == DISCORD_VOICE_NORMAL_RANGE)
		if (distance <= 2)
			return 100
		if (distance <= 5)
			return 75
		if (distance <= 8)
			return 50
		return 30
	var/frac = distance / max_range
	if (frac <= 0.2)
		return 100
	if (frac <= 0.5)
		return 75
	if (frac <= 0.8)
		return 50
	return 30

// ---------------------------------------------------------------------------
// Clients

/// Links voice key to C unless another client or virtual player already holds it. age_confirmed is
/// age_from_topic() of the same join link. TRUE when linked.
/datum/discord_voice/proc/attach(client/C, key, age_confirmed = FALSE)
	if (!C || !valid_key(key))
		return FALSE
	if (clients_by_key && clients_by_key[key] && clients_by_key[key] != C)
		return FALSE
	if (virtual_by_key && virtual_by_key[key])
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
	ensure_roster_timer()
	return TRUE

/// Links voice key to a non-client mob M (for example a web-client play session) under account_ckey.
/// account_ckey must normalize to 1-30 lowercase alphanumerics matching the bot roster contract.
/datum/discord_voice/proc/attach_mob(mob/M, account_ckey, key, age_confirmed = FALSE)
	if (!ismob(M) || QDELETED(M) || M.client || !valid_key(key) || !istext(account_ckey))
		return FALSE
	var/clean = lowertext(account_ckey)
	var/static/regex/valid_ckey = regex(@"^[a-z0-9]{1,30}$")
	if (!valid_ckey.Find(clean) || is_guest_account(clean))
		return FALSE
	if (clients_by_key && clients_by_key[key])
		return FALSE
	var/list/existing = virtual_by_key ? virtual_by_key[key] : null
	if (islist(existing) && existing["mob"] != M)
		return FALSE
	empty_ack_at = null
	sent_empty = FALSE
	var/old = virtual_keys_by_mob ? virtual_keys_by_mob[REF(M)] : null
	if (old && old != key)
		forget(old)
	LAZYSET(virtual_by_key, key, list("mob" = M, "ckey" = clean, "talk" = FALSE, "team_talk" = FALSE, "radio_talk" = FALSE))
	LAZYSET(virtual_keys_by_mob, REF(M), key)
	LAZYSET(poll_ids, poll_id(key), key)
	if (age_confirmed)
		LAZYSET(of_age, key, TRUE)
	else
		LAZYREMOVE(of_age, key)
	ensure_roster_timer()
	return TRUE

/datum/discord_voice/proc/ensure_roster_timer()
	if (!roster_timer)
#ifdef TIMER_STOPPABLE
		roster_timer = addtimer(CALLBACK(src, PROC_REF(roster_tick)), roster_interval, TIMER_LOOP | TIMER_STOPPABLE)
#else
		roster_timer = addtimer(CALLBACK(src, PROC_REF(roster_tick)), roster_interval, TIMER_LOOP)
#endif

/// Unlinks C and forgets its voice state.
/datum/discord_voice/proc/detach(client/C)
	var/key = key_of(C)
	if (!key)
		return
	forget(key)

/// Unlinks a virtual (non-client) mob M and forgets its voice state.
/datum/discord_voice/proc/detach_mob(mob/M)
	if (!M || !virtual_keys_by_mob)
		return
	var/key = virtual_keys_by_mob[REF(M)]
	if (!key)
		return
	forget(key)

/// Updates held talk state ("talk", "team_talk", or "radio_talk") for a virtual mob voice participant.
/datum/discord_voice/proc/set_mob_holding(mob/M, action, held)
	if (!M || !virtual_keys_by_mob || !(action in list("talk", "team_talk", "radio_talk")))
		return FALSE
	var/key = virtual_keys_by_mob[REF(M)]
	var/list/entry = key && virtual_by_key ? virtual_by_key[key] : null
	if (!islist(entry) || entry["mob"] != M)
		return FALSE
	entry[action] = held ? TRUE : FALSE
	return TRUE

/// Drops everything kept for voice key, also when its client or mob is already gone. A client or mob
/// that has attached another key since keeps that one.
/datum/discord_voice/proc/forget(key)
	LAZYREMOVE(clients_by_key, key)
	for (var/ref in keys_by_client)
		if (keys_by_client[ref] == key)
			LAZYREMOVE(keys_by_client, ref)
			break
	LAZYREMOVE(virtual_by_key, key)
	for (var/mref in virtual_keys_by_mob)
		if (virtual_keys_by_mob[mref] == key)
			LAZYREMOVE(virtual_keys_by_mob, mref)
			break
	LAZYREMOVE(poll_ids, poll_id(key))
	LAZYREMOVE(of_age, key)
	LAZYREMOVE(answers, key)
	LAZYREMOVE(generations, key)
	LAZYREMOVE(poll_next, key)
	LAZYREMOVE(modes_by_key, key)
	LAZYREMOVE(self_mute_by_key, key)
	LAZYREMOVE(self_deaf_by_key, key)
	LAZYREMOVE(volume_by_key, key)

/// Returns the speak mode ("whisper", "normal", or "shout") for voice key.
/datum/discord_voice/proc/mode_of(key)
	var/mode = key && modes_by_key ? modes_by_key[key] : null
	if (mode == "whisper" || mode == "shout")
		return mode
	return "normal"

/// Sets the speak mode for voice key and clears its cached hearing answer.
/datum/discord_voice/proc/set_mode(key, mode)
	if (!key || !(mode in list("whisper", "normal", "shout")))
		return FALSE
	LAZYSET(modes_by_key, key, mode)
	LAZYREMOVE(answers, key)
	return TRUE

/// Returns whether voice key is self-muted in game.
/datum/discord_voice/proc/is_self_muted(key)
	return key && self_mute_by_key && self_mute_by_key[key] ? TRUE : FALSE

/// Sets self-mute state for voice key.
/datum/discord_voice/proc/set_self_mute(key, muted)
	if (!key)
		return FALSE
	if (muted)
		LAZYSET(self_mute_by_key, key, TRUE)
	else
		LAZYREMOVE(self_mute_by_key, key)
	LAZYREMOVE(answers, key)
	return TRUE

/// Returns whether voice key is self-deafened in game.
/datum/discord_voice/proc/is_self_deafened(key)
	return key && self_deaf_by_key && self_deaf_by_key[key] ? TRUE : FALSE

/// Sets self-deafen state for voice key.
/datum/discord_voice/proc/set_self_deaf(key, deaf)
	if (!key)
		return FALSE
	if (deaf)
		LAZYSET(self_deaf_by_key, key, TRUE)
	else
		LAZYREMOVE(self_deaf_by_key, key)
	LAZYREMOVE(answers, key)
	return TRUE

/// Returns the player's in-game voice volume percentage (0-200).
/datum/discord_voice/proc/volume_of(key)
	if (!key || !volume_by_key || isnull(volume_by_key[key]))
		return DISCORD_VOICE_DEFAULT_VOLUME
	return volume_by_key[key]

/// Sets the player's in-game voice volume percentage, clamped to 0-200.
/datum/discord_voice/proc/set_in_game_volume(key, value)
	if (!key || !isnum(value))
		return FALSE
	var/clamped = max(DISCORD_VOICE_MIN_VOLUME, min(DISCORD_VOICE_MAX_VOLUME, round(value)))
	LAZYSET(volume_by_key, key, clamped)
	LAZYREMOVE(answers, key)
	return TRUE

/// Returns the active voice key for mob M (client or virtual session), or null.
/datum/discord_voice/proc/mob_key_of(mob/M)
	if (!M)
		return null
	if (M.client)
		return key_of(M.client)
	return virtual_keys_by_mob ? virtual_keys_by_mob[REF(M)] : null

/// Returns the speak range in tiles for mob M based on its chosen mode.
/datum/discord_voice/proc/mob_speak_range(mob/M)
	return speak_range_tiles(mode_of(mob_key_of(M)))

/// The voice key C joined with, or null.
/datum/discord_voice/proc/key_of(client/C)
	return C && keys_by_client ? keys_by_client[REF(C)] : null

/// TRUE when C joined with a voice key and has a stable BYOND key (guest keys change every connect).
/datum/discord_voice/proc/eligible(client/C)
	var/key = key_of(C)
	return key && clients_by_key && clients_by_key[key] == C && !is_guest_account(C.ckey) ? TRUE : FALSE

/// TRUE when virtual voice key still refers to a live, un-cliented mob.
/datum/discord_voice/proc/virtual_eligible(key)
	var/list/entry = key && virtual_by_key ? virtual_by_key[key] : null
	if (!islist(entry))
		return FALSE
	var/mob/M = entry["mob"]
	return M && !QDELETED(M) && !M.client && virtual_keys_by_mob && virtual_keys_by_mob[REF(M)] == key && istext(entry["ckey"]) && length(entry["ckey"]) ? TRUE : FALSE

/// The Discord user id C is heard as, or null until the bot has answered with one.
/datum/discord_voice/proc/voice_id(client/C)
	if (!eligible(C) || !ids)
		return null
	var/id = ids[C.ckey]
	return is_discord_id(id) ? id : null

/// The Discord user id a virtual voice key is heard as, or null until the bot has answered.
/datum/discord_voice/proc/virtual_voice_id(key)
	if (!virtual_eligible(key) || !ids)
		return null
	var/list/entry = virtual_by_key[key]
	var/id = ids[entry["ckey"]]
	return is_discord_id(id) ? id : null

/// The Discord user id M's player is heard as, or null when nobody using voice plays it.
/datum/discord_voice/proc/speaker_id(mob/M)
	if (!M)
		return null
	if (M.client)
		return voice_id(M.client)
	var/key = virtual_keys_by_mob ? virtual_keys_by_mob[REF(M)] : null
	return key ? virtual_voice_id(key) : null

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

/// Generation for a voice key + mob, growing when their body changes or dies.
/datum/discord_voice/proc/generation_for(key, mob/M)
	var/list/entry = generations ? generations[key] : null
	var/alive = can_hear(M) ? TRUE : FALSE
	if (!entry)
		entry = list("gen" = 1, "mob" = M, "alive" = alive)
		LAZYSET(generations, key, entry)
	else if (entry["mob"] != M || entry["alive"] != alive)
		entry["gen"] = entry["gen"] + 1
		entry["mob"] = M
		entry["alive"] = alive
	return entry["gen"]

/// C's generation, which grows when their body changes or dies, so the launcher drops old volumes at once.
/datum/discord_voice/proc/generation(client/C)
	return generation_for(key_of(C), C.mob)

/// Direct LOS hearing ("hear") and short-range muffled wall occlusion ("muffle") for listener.
/datum/discord_voice/proc/audible_detailed(mob/listener)
	var/list/hear_map = list()
	var/list/muffle_map = list()
	if (!can_hear(listener) || !isturf(listener.loc))
		return list("hear" = hear_map, "muffle" = muffle_map)
	var/scan_range = (enable_voice_controls || length(modes_by_key)) ? max(range, shout_range) : range
	for (var/mob/M in hearers(scan_range, listener)) // any storey: filtered by can_hear_storey below
		if (M == listener || !can_hear_storey(listener, M) || !can_speak(M))
			continue
		var/id = speaker_id(M)
		if (!id)
			continue
		var/speaker_range = mob_speak_range(M)
		var/dist = get_dist(listener, M)
		if (dist > speaker_range)
			continue
		var/volume = volume_at(dist, speaker_range)
		if (volume > hear_map[id])
			hear_map[id] = volume
	if (occluded_range > 0)
		for (var/mob/M in orange(occluded_range, listener))
			if (M == listener || !can_hear_storey(listener, M) || !can_speak(M))
				continue
			var/id = speaker_id(M)
			if (!id || hear_map[id])
				continue
			var/speaker_range = mob_speak_range(M)
			var/dist = get_dist(listener, M)
			if (dist > speaker_range)
				continue
			var/muffle = wall_muffle(listener, M)
			if (!isnum(muffle) || muffle <= 0)
				continue
			var/base_vol = volume_at(dist, speaker_range)
			var/muffled_vol = max(15, round(base_vol * 0.45))
			hear_map[id] = muffled_vol
			muffle_map[id] = muffle
	return list("hear" = hear_map, "muffle" = muffle_map)

/// Discord id -> volume for every voice player listener can see.
/datum/discord_voice/proc/audible(mob/listener)
	return audible_detailed(listener)["hear"]

/// Builds the bounded pairwise routing matrix:
/// listener_id -> speaker_id -> list("gain" = 0..100, "muffle" = 0..100, "channel" = "p"|"r"|"t").
/datum/discord_voice/proc/voice_matrix()
	var/list/matrix = list()
	if (!clients_by_key && !virtual_by_key)
		return matrix
	var/list/members = list()
	for (var/key in clients_by_key)
		var/client/C = clients_by_key[key]
		if (!eligible(C))
			continue
		var/id = voice_id(C)
		if (!id)
			continue
		members += list(list("key" = key, "client" = C, "virtual" = null, "id" = id, "mob" = C.mob, "team" = can_hear(C.mob) ? team_of(C.mob) : null))
		if (members.len >= DISCORD_VOICE_MATRIX_MAX)
			break
	if (members.len < DISCORD_VOICE_MATRIX_MAX)
		for (var/vkey in virtual_by_key)
			if (!virtual_eligible(vkey))
				continue
			var/vid = virtual_voice_id(vkey)
			if (!vid)
				continue
			var/list/ventry = virtual_by_key[vkey]
			var/mob/vmob = ventry["mob"]
			members += list(list("key" = vkey, "client" = null, "virtual" = ventry, "id" = vid, "mob" = vmob, "team" = can_hear(vmob) ? team_of(vmob) : null))
			if (members.len >= DISCORD_VOICE_MATRIX_MAX)
				break
	for (var/list/L in members)
		var/mob/lmob = L["mob"]
		var/lid = L["id"]
		if (!can_hear(lmob))
			continue
		var/lteam = L["team"]
		var/list/detail = audible_detailed(lmob)
		var/list/hear_map = detail["hear"]
		var/list/muffle_map = detail["muffle"]
		var/list/radio_map = radio_audible(lmob)
		var/list/row = list()
		for (var/list/S in members)
			var/sid = S["id"]
			if (sid == lid || !can_speak(S["mob"]))
				continue
			var/team_held = S["client"] ? holding(S["client"], "team_talk") : (islist(S["virtual"]) && S["virtual"]["team_talk"])
			if (radio_map && radio_map[sid])
				row[sid] = list("gain" = 100, "muffle" = 0, "channel" = "r")
			else if (lteam && S["team"] == lteam && team_held)
				row[sid] = list("gain" = 100, "muffle" = 0, "channel" = "t")
			else if (hear_map && hear_map[sid])
				row[sid] = list("gain" = hear_map[sid], "muffle" = muffle_map && muffle_map[sid] ? muffle_map[sid] : 0, "channel" = "p")
		if (length(row))
			matrix[lid] = row
	return matrix

/// The launcher's answer for voice key, as JSON text.
/datum/discord_voice/proc/state(key)
	var/client/C = clients_by_key ? clients_by_key[key] : null
	var/list/ventry = !C && virtual_by_key ? virtual_by_key[key] : null
	var/is_ready = C ? eligible(C) : virtual_eligible(key)
	var/id = C ? voice_id(C) : virtual_voice_id(key)
	if (!id)
		var/list/waiting = list("v" = 1, "gen" = 0, "ready" = is_ready ? 0 : -1)
		if (is_ready && token_url)
			waiting["token_url"] = token_url
		return json_encode(waiting)
	var/mob/M = C ? C.mob : ventry["mob"]
	var/list/cached = answers ? answers[key] : null
	if (!cached || world.time < cached["at"] || world.time >= cached["at"] + state_cache)
		if (enable_voice_controls)
			var/list/detail = audible_detailed(M)
			var/list/radio_hear = radio_audible(M)
			cached = list("at" = world.time, "gen" = generation_for(key, M), "hear" = detail["hear"], "muffle" = detail["muffle"], "radio_hear" = islist(radio_hear) ? radio_hear : list())
		else
			cached = list("at" = world.time, "gen" = generation_for(key, M), "hear" = audible(M))
		LAZYSET(answers, key, cached)
	var/speak = can_speak(M)
	var/talk_held = C ? holding(C, "talk") : (ventry["talk"] ? TRUE : FALSE)
	var/radio_held = C ? holding(C, "radio_talk") : (ventry["radio_talk"] ? TRUE : FALSE)
	var/team_held = C ? holding(C, "team_talk") : (ventry["team_talk"] ? TRUE : FALSE)
	var/list/answer = list("v" = 1, "gen" = cached["gen"], "me" = id, "hear" = cached["hear"])
	if (enable_voice_controls)
		answer["muffle"] = cached["muffle"]
		answer["radio_hear"] = cached["radio_hear"]
	answer["speak"] = speak ? 1 : 0
	if (enable_voice_controls)
		answer["mode"] = mode_of(key)
		answer["talk"] = speak && talk_held ? 1 : 0
		answer["radio_talk"] = speak && radio_held ? 1 : 0
		radio_state(M, answer)
		answer["self_mute"] = is_self_muted(key) ? 1 : 0
		answer["self_deaf"] = is_self_deafened(key) ? 1 : 0
		answer["in_game_volume"] = volume_of(key)
	else
		answer["talk"] = speak && talk_held ? 1 : 0
	if (token_url)
		answer["token_url"] = token_url
	var/team = team_of(M)
	if (team && can_hear(M))
		answer["team"] = team
		answer["team_talk"] = speak && team_held ? 1 : 0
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
	var/list/entries = list()
	for (var/key in clients_by_key)
		var/client/C = clients_by_key[key]
		if (!eligible(C))
			continue
		entries += list(list("key" = key, "ckey" = C.ckey, "mob" = C.mob))
	for (var/vkey in virtual_by_key)
		if (!virtual_eligible(vkey))
			continue
		var/list/ventry = virtual_by_key[vkey]
		entries += list(list("key" = vkey, "ckey" = ventry["ckey"], "mob" = ventry["mob"]))
	for (var/list/entry in entries)
		var/key = entry["key"]
		var/mob/M = entry["mob"]
		var/team = can_hear(M) ? team_of(M) : null
		var/list/member = list("ckey" = entry["ckey"], "key" = key, "team" = team ? team : "")
		if (of_age && of_age[key])
			member["age"] = 1
		. += list(member)

/// Encodes the roster payload sent to the bot.
/datum/discord_voice/proc/roster_body()
	var/list/payload = list("v" = 1, "members" = roster())
	var/world_id = roster_world()
	if (istext(world_id) && length(world_id))
		payload["world"] = world_id
	if (enable_voice_matrix)
		payload["matrix"] = voice_matrix()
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

/// Drops stale clients and virtual sessions, and sends the roster when it is due. Stops once nobody
/// is left and the bot has emptied its lobbies.
/datum/discord_voice/proc/roster_tick()
	set waitfor = FALSE
	if (clients_by_key)
		for (var/key in clients_by_key.Copy())
			var/client/C = clients_by_key[key]
			if (!C || key_of(C) != key)
				forget(key)
	if (virtual_by_key)
		for (var/vkey in virtual_by_key.Copy())
			if (!virtual_eligible(vkey))
				forget(vkey)
	if (roster_busy || !roster_url || !roster_key)
		return
	var/body = roster_body()
	if (!roster_due(body, world.time))
		return
	roster_busy = TRUE
	last_roster = body
	var/sent_at = world.time
	last_roster_at = sent_at
	sent_empty = !length(clients_by_key) && !length(virtual_by_key)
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
	if (sent_empty && !length(clients_by_key) && !length(virtual_by_key) && empty_delivery_done(sent_at, world.time) && roster_timer)
		deltimer(roster_timer)
		roster_timer = null
		empty_ack_at = null

#undef DISCORD_VOICE_KEY_MIN
#undef DISCORD_VOICE_KEY_MAX
