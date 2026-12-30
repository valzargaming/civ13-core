// Ask for Help: players ask a helper (a language model run by a bridge outside the world) about
// the game, and the answer comes back to them.
//
// The world never makes the model call itself. It writes each question to a spool folder and a
// bridge process answers there (Civ13's scripts/player_help_bridge.py is one):
//   <root>health.json        {"enabled": true, "sequence": "<changes every beat>",
//                             "conversation_protocol": 1, "request_timeout_seconds": n}
//   <root>limits.json        optional overrides of the limits below
//   <root><slot>.request.json, <root><slot>.ready     written by the world
//   <root><slot>.response.json {"id", "status": ok|rate_limited|busy|failed, "answer", ...}
// The helper counts as up only while health.json keeps changing.
//
// Accounts are salted hashes of the ckey, so the bridge never sees who asked. Each account has a
// cooldown, a burst cap and a window cap; the world has a global cap and up to 8 questions in
// flight.
//
// Game-neutral: the game supplies the question's context (what the character carries, where it
// is) and shows answers and refusals through hooks. answer_markup() turns an answer into safe HTML
// for the game's own window.
// Ported from Civ13's Ask for Help (code/game/mob/player_help.dm).

#define PLAYER_HELP_SLOTS 8
#define PLAYER_HELP_MAX_REQUEST 16384
#define PLAYER_HELP_MAX_TURNS 3
#define PLAYER_HELP_MAX_TURN_ANSWER 3000
#define PLAYER_HELP_MAX_HISTORY 4096

var/global/player_help_type = /datum/player_help
var/global/datum/player_help/player_help_instance = null
#ifdef CORE_HAS_SCHEDULER
var/global/datum/subsystem/player_help/SSplayer_help
#endif

/// Returns the Ask for Help service, made on first use.
/proc/player_help()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/player_help // checked by DreamChecker; nothing at compile time
#endif
	if (!player_help_instance)
		player_help_instance = new player_help_type
	return player_help_instance

/datum/player_help
	// The spool folder, ending in "/"; null while Ask for Help is off.
	var/root = null
	// Where else to look, added to "try again" notices, such as "use the player wiki"; null to add nothing.
	var/elsewhere = null
	var/list/limits = list("cooldown_seconds" = 10, "burst_requests" = 5, "burst_seconds" = 120, "window_requests" = 10, "window_seconds" = 600, "global_requests" = 30, "global_seconds" = 60, "max_accounts" = 2048, "queue_slots" = 8)
	var/tmp/list/pending = null // "slot" -> entry
	var/tmp/list/accounts = null // account -> ask times
	var/tmp/list/global_times = null
	var/tmp/sequence = null
	var/tmp/heartbeat_confirmed = FALSE
	var/tmp/heartbeat_time = -1000
	var/tmp/conversation_supported = FALSE
	var/tmp/request_timeout_seconds = 60
	var/tmp/account_salt = null
	var/tmp/serial = 0

// ---------------------------------------------------------------------------
// Game hooks

/// What the helper should know about the asker's situation (a list of plain values).
/datum/player_help/proc/context_for(asker)
	return list()

/// Delivers an answer. answer_format is "plain-v1" or "markdown-basic-v1"; followed_up is TRUE when the
/// helper takes conversations, so the game may send this exchange along with the next question.
/datum/player_help/proc/answered(asker, question, answer, answer_format, followed_up)
	return

/// Tells the asker why their question was not answered, giving the question back. reason is "rate_limited",
/// "busy", "failed", "timeout" or "conversation_dropped".
/datum/player_help/proc/refused(asker, notice, question, reason)
	return

/// The helper answered without the earlier conversation it was sent, so its answer was dropped. The game
/// forgets that conversation here; refused() then gives the question back.
/datum/player_help/proc/conversation_dropped(asker)
	return

/// TRUE while asker is still waiting where it asked (connected, same character).
/datum/player_help/proc/still_there(asker, list/entry)
	return !isnull(asker)

// ---------------------------------------------------------------------------
// Settings and limits

/// Turns Ask for Help on with the spool folder spool_root, or off when it is empty.
/datum/player_help/proc/configure(spool_root)
	root = null
	if (istext(spool_root) && length(spool_root))
		root = copytext(spool_root, -1) == "/" ? spool_root : "[spool_root]/"
#ifdef CORE_HAS_SCHEDULER
	if (root)
		if (SSplayer_help && !QDELETED(SSplayer_help))
			SSplayer_help.wake()
		else if (scheduler_instance && scheduler_instance.subsystems)
			var/datum/subsystem/player_help/found = scheduler_instance.get(/datum/subsystem/player_help)
			if (found && !QDELETED(found))
				SSplayer_help = found
				SSplayer_help.wake()
#endif
	return root ? TRUE : FALSE

/// The salted hash the bridge knows an account by, or null for guests.
/datum/player_help/proc/account_key(key)
	key = ckey(key)
	if (!length(key))
		return null
#ifdef CORE_HAS_DISCORD_LINK
	if (is_guest_account(key))
		return null
#else
	var/static/regex/guest = regex(@"^guestw?[0-9]*$")
	if (guest.Find(key))
		return null
#endif
	if (!account_salt)
		account_salt = "[world.realtime]-[rand(1, 1000000000)]"
	return md5("[account_salt]:[key]")

/datum/player_help/proc/read_json(path, limit)
	var/raw = fexists(path) ? file2text(path) : null
	if (!istext(raw) || length(raw) > limit)
		return null
	var/list/data = null
	try
		data = json_decode(raw)
	catch
		return null
	return data

/datum/player_help/proc/refresh_limits()
	var/list/settings = read_json("[root]limits.json", 1024)
	if (!islist(settings))
		return
	for (var/key in limits)
		var/value = settings[key]
		var/ceiling = key == "queue_slots" ? PLAYER_HELP_SLOTS : (findtext(key, "seconds") ? 86400 : 4096)
		if (isnum(value) && value == round(value) && value >= 1 && value <= ceiling)
			limits[key] = value

/// TRUE while the bridge is beating. Reads health.json; poll() calls it twice a second.
/datum/player_help/proc/available()
	if (!root)
		return FALSE
	refresh_limits()
	conversation_supported = FALSE
	var/list/health = read_json("[root]health.json", 256)
	if (!islist(health) || health["enabled"] != TRUE || !istext(health["sequence"]))
		return FALSE
	conversation_supported = health["conversation_protocol"] == 1
	if (isnum(health["request_timeout_seconds"]))
		request_timeout_seconds = clamp(health["request_timeout_seconds"], 60, 600)
	if (sequence != health["sequence"])
		if (sequence)
			heartbeat_confirmed = TRUE
		sequence = health["sequence"]
		heartbeat_time = world.time
	return heartbeat_fresh()

/// TRUE when the last poll found the bridge beating. Reads no file.
/datum/player_help/proc/heartbeat_fresh()
	return root && heartbeat_confirmed && world.time - heartbeat_time < 100 ? TRUE : FALSE

/// "Try again" and when, with where else to look when the game names a place.
/datum/player_help/proc/try_again(when)
	return "Try again [when][elsewhere ? ", or [elsewhere]" : ""]."

/// Takes a queue slot for account. Returns the slot number, or text saying why not. Never sleeps.
/datum/player_help/proc/reserve(account)
	if (!istext(account) || length(account) != 32)
		return "Sign in to a BYOND account to ask for help. Guests cannot use it."
	LAZYINITLIST(accounts)
	LAZYINITLIST(global_times)
	LAZYINITLIST(pending)
	var/now = world.time
	var/retention = max(limits["cooldown_seconds"], limits["burst_seconds"], limits["window_seconds"]) * 10
	for (var/key in accounts.Copy())
		var/list/times = accounts[key]
		while (times.len && now - times[1] >= retention)
			times.Cut(1, 2)
		if (!times.len)
			accounts -= key
	while (global_times.len && now - global_times[1] >= limits["global_seconds"] * 10)
		global_times.Cut(1, 2)
	var/slot = 0
	for (var/i in 1 to PLAYER_HELP_SLOTS)
		var/list/entry = pending["[i]"]
		if (entry && entry["account"] == account)
			return "Your previous question is still pending. Wait for its answer, then ask again."
		if (!entry && !slot && i <= limits["queue_slots"])
			slot = i
	var/list/history = accounts[account]
	if (history)
		var/retry = 0
		var/list/caps = list(1, limits["burst_requests"], limits["window_requests"])
		var/list/spans = list(limits["cooldown_seconds"], limits["burst_seconds"], limits["window_seconds"])
		for (var/index in 1 to 3)
			var/count = 0
			var/first = 0
			for (var/stamp in history)
				if (now - stamp < spans[index] * 10)
					if (!count)
						first = stamp
					count++
			if (count >= caps[index])
				retry = max(retry, spans[index] * 10 - (now - first))
		if (retry)
			return "You are asking faster than the helper allows. Wait [round(retry / 10) + 1] seconds, then ask again."
	if (!slot || global_times.len >= limits["global_requests"] || (!history && accounts.len >= limits["max_accounts"]))
		return "The helper is busy with other questions. Wait a few seconds, then ask again."
	if (!history)
		history = list()
		accounts[account] = history
	history += now
	global_times += now
	pending["[slot]"] = list("account" = account, "deadline" = now + request_timeout_seconds * 10)
	return slot

// ---------------------------------------------------------------------------
// Questions and answers

/// The newest exchanges of turns the bridge accepts, as a new list: at most three, 4096 bytes in all, each
/// answer cut to 3000 bytes. A bridge refuses a question whose conversation is over its limits.
/datum/player_help/proc/fit_turns(list/turns)
	. = list()
	var/size = 0
	for (var/index = length(turns), index >= 1 && length(.) < PLAYER_HELP_MAX_TURNS, index--)
		var/list/turn = turns[index]
		var/answer = turn["answer"]
		if (length(answer) > PLAYER_HELP_MAX_TURN_ANSWER)
			// Cut between characters; length() counts bytes.
			var/end = 1
			while (end <= length(answer))
				var/bytes = length(ascii2text(text2ascii(answer, end)))
				if (end + bytes - 1 > PLAYER_HELP_MAX_TURN_ANSWER)
					break
				end += bytes
			answer = copytext(answer, 1, end)
		size += length(turn["question"]) + length(answer)
		if (size > PLAYER_HELP_MAX_HISTORY)
			break
		. = list(list("question" = turn["question"], "answer" = answer)) + .

/// Bytes request takes as ASCII JSON, which is how the bridge measures it: \u escapes and all.
/datum/player_help/proc/request_size(list/request)
	var/encoded = json_encode(request)
	. = 0
	var/i = 1
	while (i <= length(encoded))
		var/codepoint = text2ascii(encoded, i)
		. += codepoint > 65535 ? 12 : (codepoint > 127 ? 6 : 1)
		i += length(ascii2text(codepoint))

/// Writes request for a reserved slot and marks it ready. entry is what poll() needs to deliver the
/// answer; with "external" TRUE in entry, poll() leaves the answer to whoever sent the request
/// (matching_response(), then clear_slot()) and only frees a slot nobody came back for. Returns the
/// request's id, or null (with the slot freed) when it was too large or could not be written.
/datum/player_help/proc/send(slot, account, list/request, list/entry)
	var/id = "[world.realtime]-[rand(1, 999999)]-[++serial]"
	request["id"] = id
	request["account"] = account
	if (request_size(request) > PLAYER_HELP_MAX_REQUEST)
		clear_slot(slot)
		return null
	// text2file() appends, so files a stopped world left behind would spoil the new ones.
	for (var/stale in list("[root][slot].ready", "[root][slot].request.json", "[root][slot].response.json"))
		if (fexists(stale) && !fdel(stale))
			clear_slot(slot)
			return null
	if (!text2file(json_encode(request), "[root][slot].request.json") || !text2file(id, "[root][slot].ready"))
		clear_slot(slot)
		return null
	entry["id"] = id
	entry["account"] = account
	entry["deadline"] = world.time + request_timeout_seconds * 10
	pending["[slot]"] = entry
	return id

/// The response in slot when it answers request id, or null.
/datum/player_help/proc/matching_response(slot, id)
	var/list/response = id ? read_json("[root][slot].response.json", 24000) : null
	return islist(response) && response["id"] == id ? response : null

/// Sends a question from asker (whatever the game uses: a client, a mob) for account key.
/// turns is the earlier conversation, a list of list("question", "answer"); its oldest exchanges are left
/// out when the request would be too large, unless keep_turns is TRUE (a question about one chosen
/// exchange must never lose it). Returns TRUE when sent, or text saying why not.
/datum/player_help/proc/ask(asker, key, question, list/turns = null, keep_turns = FALSE)
	if (!available())
		return "The helper is unavailable right now. [try_again("later")]"
	question = trim(question)
	if (!istext(question) || !length(question) || length(question) > 500)
		return "Please keep your question to 1 through 500 characters."
	if (length(turns) && !conversation_supported)
		return "This helper cannot carry follow-up context. Start a new conversation, then ask again."
	var/account = account_key(key)
	var/slot = reserve(account)
	if (!isnum(slot))
		return slot
	// The id and account are placeholders of full length here, so the size below is the final one;
	// send() fills them in.
	var/list/request = list("id" = "[world.realtime]-999999-[serial + 1]", "account" = account, "question" = question, "game_context" = context_for(asker), "render_contract" = list("version" = 1, "capabilities" = list("markdown-basic-v1")))
	// The conversation field is sent even when empty: it asks a bridge that can to answer as the first
	// turn of one.
	var/list/sent_turns = conversation_supported ? fit_turns(turns) : null
	if (sent_turns)
		request["conversation"] = list("version" = 1, "turns" = sent_turns)
	if (keep_turns && request_size(request) > PLAYER_HELP_MAX_REQUEST)
		clear_slot(slot)
		return "The selected exchange and your character's details are too large to send together. Try a shorter question or start a new conversation."
	// Keep the newest complete exchanges when the request would be too large.
	while (length(sent_turns) && request_size(request) > PLAYER_HELP_MAX_REQUEST)
		sent_turns.Cut(1, 2)
	if (request_size(request) > PLAYER_HELP_MAX_REQUEST)
		clear_slot(slot)
		return "That question and your character's details are too long to send together. Try a shorter question."
	if (!send(slot, account, request, list("asker" = asker, "question" = question, "conversation" = sent_turns ? TRUE : FALSE, "had_history" = length(sent_turns) ? TRUE : FALSE)))
		return "The helper could not send your question. Try again in a moment."
	return TRUE

/datum/player_help/proc/clear_slot(slot)
	fdel("[root][slot].ready")
	fdel("[root][slot].request.json")
	fdel("[root][slot].response.json")
	if (pending)
		pending -= "[slot]"

/// The answer format a response names, or null when it is not one the world can show.
/datum/player_help/proc/response_format(list/response)
	if (!("render_protocol" in response) && !("answer_format" in response))
		return "markdown-basic-v1"
	if (response["render_protocol"] != 1)
		return null
	return (response["answer_format"] in list("plain-v1", "markdown-basic-v1")) ? response["answer_format"] : null

/// An answer as safe HTML for the game's window: plain answers are escaped whole, Markdown goes
/// through markdown_to_html() (core/datums/markdown.dm). The only place model output becomes HTML.
/datum/player_help/proc/answer_markup(answer, answer_format = "markdown-basic-v1")
	if (!istext(answer) || length(answer) > 4000)
		return "<p>The helper's answer could not be shown.</p>"
	if (answer_format == "plain-v1")
		return "<pre>[html_encode(answer)]</pre>"
	if (answer_format == "markdown-basic-v1")
#ifdef CORE_HAS_MARKDOWN
		return markdown_to_html(answer)
#else
		return html_encode(answer)
#endif
	return null

/// Collects answers and timeouts for every question in flight.
/datum/player_help/proc/poll()
	if (!root)
		return
	available()
	for (var/i in 1 to PLAYER_HELP_SLOTS)
		var/list/entry = pending ? pending["[i]"] : null
		if (!islist(entry))
			continue
		// Someone else reads this answer; free the slot only when they never came back for it. A slot
		// that was reserved but never sent (its context failed) is freed at its deadline too.
		if (entry["external"] || !entry["id"])
			if (world.time >= entry["deadline"] + (entry["external"] ? 100 : 0))
				clear_slot(i)
			continue
		var/asker = entry["asker"]
		if (!still_there(asker, entry))
			asker = null
		var/question = entry["question"]
		var/list/response = matching_response(i, entry["id"])
		if (!response)
			if (world.time >= entry["deadline"])
				clear_slot(i)
				if (asker)
					refused(asker, "The helper took too long to answer. [try_again("in a moment")]", question, "timeout")
			continue
		// The slot goes first: a game hook that fails must not deliver the same answer again next time.
		clear_slot(i)
		var/answer_format = response_format(response)
		var/answer = response["answer"]
		if (!asker)
			// Gone before the answer came: nothing to show.
		else if (response["status"] == "ok" && entry["had_history"] && response["conversation_protocol"] != 1)
			// Answered without the conversation the question refers to: such an answer would mislead.
			conversation_dropped(asker)
			refused(asker, "The helper did not accept the earlier conversation, so it was cleared. Ask your question again.", question, "conversation_dropped")
		else if (response["status"] == "ok" && answer_format && istext(answer) && length(answer) && length(answer) <= 4000)
			answered(asker, question, answer, answer_format, entry["conversation"] && response["conversation_protocol"] == 1)
		else if (response["status"] == "rate_limited")
			refused(asker, "You are asking faster than the helper allows. Wait [clamp(text2num("[response["retry_seconds"]]"), 1, 86400)] seconds, then ask again.", question, "rate_limited")
		else if (response["status"] == "busy" || response["status"] == "pending")
			refused(asker, "The helper is busy with other questions. Wait [clamp(text2num("[response["retry_seconds"]]"), 1, 86400)] seconds, then ask again.", question, "busy")
		else
			refused(asker, "The helper could not answer that. [try_again("in a moment")]", question, "failed")

#ifdef CORE_HAS_SCHEDULER
/// Polls the spool twice a second while Ask for Help is on, sleeping while unconfigured.
/datum/subsystem/player_help
	name = "Ask for Help"
	wait = 5
	priority = 20
	flags = SS_NO_INIT | SS_BACKGROUND

/datum/subsystem/player_help/New()
	..()
	SSplayer_help = src
	next_fire = SS_IDLE_NEXT_FIRE

/datum/subsystem/player_help/on_scheduler_ready()
	SSplayer_help = src
	sync_next_fire()

/datum/subsystem/player_help/schedule_next_fire()
	sync_next_fire()

/datum/subsystem/player_help/proc/sync_next_fire()
	if (player_help_instance && player_help_instance.root)
		next_fire = max(round_started + wait, world.time)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/datum/subsystem/player_help/fire(resumed)
	if (player_help_instance && player_help_instance.root)
		player_help_instance.poll()
#endif

#undef PLAYER_HELP_SLOTS
#undef PLAYER_HELP_MAX_REQUEST
#undef PLAYER_HELP_MAX_TURNS
#undef PLAYER_HELP_MAX_TURN_ANSWER
#undef PLAYER_HELP_MAX_HISTORY
