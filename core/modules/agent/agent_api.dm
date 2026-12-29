// The agent API: authenticated control of a world over world/Topic, for LLM players, staff tools
// and bots.
//
// Every request names an agent and its secret token, comes from an allowed address (loopback
// unless the settings name another) and may only use the scopes that agent was granted. Tokens
// never reach a log. Failed logins lock the address out for ten minutes after five tries; each
// agent may make 30 requests a second. Changes are logged and staff are told; reads are logged.
//
// Settings (configure(text), one per line, # for comments):
//   agent <name> <token> <scope,scope,...>
//   allow_address <ip>
// Other lines go to the read_line() hook.
//
// A request is the Topic list: agent, token, action, args (a JSON object), request_id and actor. The
// answer is JSON: {"ok": true, "action", "result"} or {"ok": false, "error", "detail"}. actor names
// the person a shared client acts for (a phone panel, a bot user): it only labels log lines and
// grants nothing.
//
// Text and lists under a name that says they are a secret (secret_name()) answer {"protected": true}
// wherever get_vars meets them, also inside lists, and set_var refuses them.
//
// Actions are /datum/agent_action subtypes with a name, a scope and perform(); a game adds its own by
// subtyping. The core has discover, status, get_vars and set_var, and call_proc and job
// (agent_jobs.dm).
// Ported from Civ13's agent control (code/modules/agent_control/agent_control.dm).

#define AGENT_API_MAX_RESPONSE 60000
#define AGENT_API_MAX_FAILURES 5
#define AGENT_API_LOCKOUT 6000
#define AGENT_API_RATE_PER_SECOND 30
#define AGENT_API_MAX_TEXT 4096
#define AGENT_API_MAX_LIST 200
#define AGENT_API_PAGE 200
#define AGENT_API_MAX_PAGE 500
// BYOND holds replies <= 4096 bytes for ~100ms before sending; swift=1 pads short replies with trailing spaces.
#define AGENT_API_SWIFT_BYTES 4200
#define CORE_HAS_AGENT_API 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/agent_api_type = /datum/agent_api
var/global/datum/agent_api/agent_api_instance = null

/// Returns the agent API, made on first use.
/proc/agent_api()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/agent_api // checked by DreamChecker; nothing at compile time
#endif
	if (!agent_api_instance)
		agent_api_instance = new agent_api_type
	return agent_api_instance

#ifndef CORE_AGENT_API_EXTERNAL_TOPIC
/datum/world_topic/agent_control
	keyword = "agent_control"
	private = TRUE

/datum/world_topic/agent_control/Run(list/input, addr)
	return agent_api().handle(input, addr)
#endif

/// Stops the current request with an error code and detail; handle() turns it into {"ok": false}.
/proc/agent_fail(code, detail = "")
	var/exception/E = new("agent_api_error")
	E.desc = "[code]:[detail]"
	throw E

/proc/agent_valid_name(name)
	if (!istext(name) || length(name) < 1 || length(name) > 32)
		return FALSE
	var/static/regex/allowed = regex(@"^[A-Za-z0-9_-]+$")
	return allowed.Find(name) ? TRUE : FALSE

/proc/agent_valid_token(token)
	if (!istext(token) || length(token) < 32 || length(token) > 128)
		return FALSE
	var/static/regex/allowed = regex(@"^[A-Za-z0-9_-]+$")
	return allowed.Find(token) ? TRUE : FALSE

/// Compares every character, so the time taken says nothing about where a guess went wrong.
/proc/agent_token_matches(supplied, expected)
	if (!istext(supplied) || !istext(expected) || length(supplied) != length(expected))
		return FALSE
	var/diff = 0
	for (var/i in 1 to length(expected))
		if (text2ascii(supplied, i) != text2ascii(expected, i))
			diff++
	return diff == 0

/proc/agent_ref(datum/D)
	return REF(D)

/// value cut to 40 letters, digits, spaces and - _ . ' for a log line, or null when nothing is left.
/proc/agent_clean_actor(value)
	if (!istext(value))
		return null
	var/static/regex/unwanted = regex(@"[^A-Za-z0-9 _.'-]", "g")
	var/out = trim(copytext(unwanted.Replace(copytext(value, 1, 400), ""), 1, 41))
	return length(out) ? out : null

/// Text without tags, cut to 1024 characters, for logs and answers.
/proc/agent_plain_text(message)
	var/static/regex/tags = regex(@"<[^>]*>", "g")
	var/text = html_decode(tags.Replace("[message]", ""))
	return length_char(text) > 1024 ? copytext_char(text, 1, 1025) : text

/datum/agent_identity
	var/name = null
	var/tmp/token = null
	var/list/scopes = null
	var/tmp/rate_window = 0
	var/tmp/rate_count = 0

/datum/agent_identity/proc/has_scope(scope)
	return ("*" in scopes) || (scope in scopes)

/datum/agent_action
	// The action's name in requests; a subtype without one is abstract.
	var/name = null
	var/scope = "observe"
	// TRUE when the action only reads. Changes are logged for staff.
	var/reads_only = TRUE

/// Runs the action for agent A with the decoded request req and returns its result. Use agent_fail() to refuse.
/datum/agent_action/proc/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	agent_fail("unknown_action")

/datum/agent_api
	var/tmp/config_text = null
	var/tmp/list/agents = null
	var/tmp/list/allowed_addresses = null
	var/tmp/list/failures = null
	var/tmp/list/locked_until = null
	var/tmp/list/action_table = null
	var/tmp/datum/agent_identity/current_agent = null
	// Who is behind the current request (its actor field), for the logs.
	var/tmp/current_actor = null
	var/tmp/swift = FALSE
	var/tmp/swift_blanks = null

// ---------------------------------------------------------------------------
// Game hooks

/// Reads a settings line the core does not know. Returns TRUE when the game used it.
/datum/agent_api/proc/read_line(list/words, line_number)
	return FALSE

/// The game's own scopes, added to the core's.
/datum/agent_api/proc/extra_scopes()
	return list()

/// Called for every agent read from the settings. words is its whole line, so a game may read more
/// columns; previous is the same agent before the settings changed, or null, to carry its state over.
/datum/agent_api/proc/agent_added(datum/agent_identity/A, list/words, datum/agent_identity/previous)
	return

/// Why agent A may not use action, or null when it may. The base asks for the action's scope; a game
/// overrides it for credentials with rules of their own.
/datum/agent_api/proc/refusal(datum/agent_identity/A, datum/agent_action/action, list/req)
	return A.has_scope(action.scope) ? null : "Requires scope [action.scope]."

/// Adds the game's fields to the discover action's answer.
/datum/agent_api/proc/discover_extra(datum/agent_identity/A, list/out)
	return

/// The mob of a player who is not connected, or null. Games with a list of their mobs override it.
/datum/agent_api/proc/away_mob(key)
	for (var/mob/M in world)
		if (M.ckey == key)
			return M
	return null

/// Adds the game's fields to the status action's answer.
/datum/agent_api/proc/status_extra(list/out)
	return

/// Called before an action that changes the world runs (a persistent world may note it was played).
/datum/agent_api/proc/before_change(datum/agent_identity/A, action)
	return

/// Maximum requests per second allowed for agent A. Return < 1 to refuse requests immediately.
/datum/agent_api/proc/rate_limit_for(datum/agent_identity/A)
	return AGENT_API_RATE_PER_SECOND

/// TRUE when an agent may not read or change the variable name on target. Keys and tokens of the
/// core's own services are never readable.
/datum/agent_api/proc/protected_var(target, name)
	if (name in list("token", "config_text", "agents", "current_agent", "computer_id", "lastKnownIP", "address", "agent_api_instance", "agent_api_type", "account_salt", "roster_key", "upload_token", "fallback_token", "bug_report_github_token", "bug_report_screenshot_token"))
		return TRUE
#ifdef CORE_HAS_DISCORD_BRIDGE
	if (istype(target, /datum/discord_bridge))
		return name in list("key", "queue")
#else
	if (name in list("key", "queue"))
		var/bridge_type = text2path("/datum/discord_bridge")
		if (bridge_type && istype(target, bridge_type))
			return TRUE
#endif
#ifdef CORE_HAS_DISCORD_LINK
	if (istype(target, /datum/discord_link))
		return name == "key"
#else
	if (name == "key")
		var/link_type = text2path("/datum/discord_link")
		if (link_type && istype(target, link_type))
			return TRUE
#endif
#ifdef CORE_HAS_DISCORD_VOICE
	if (istype(target, /datum/discord_voice))
		return name in list("roster_key", "last_roster", "clients_by_key", "keys_by_client", "virtual_by_key", "virtual_keys_by_mob", "poll_ids", "poll_next", "answers", "generations")
#else
	if (name in list("roster_key", "last_roster", "clients_by_key", "keys_by_client", "virtual_by_key", "virtual_keys_by_mob", "poll_ids", "poll_next", "answers", "generations"))
		var/voice_type = text2path("/datum/discord_voice")
		if (voice_type && istype(target, voice_type))
			return TRUE
#endif
	return FALSE

/// TRUE when a variable or list key called name says that it holds a secret: a token, password, webhook
/// or service key. Matches whole words, so "author" and "keyboard" stay readable. Games add their own names.
/datum/agent_api/proc/secret_name(name)
	var/static/regex/secret = regex(@"(^|_)(tokens?|secrets?|passwords?|passwd|passphrases?|credentials?|webhooks?|api_?keys?|(access|bot|comms|presence|private|relay|roster|session|topic)_keys?)(_|$)", "i")
	return istext(name) && secret.Find(name) ? TRUE : FALSE

/// TRUE when value must not be shown under name. Counters, flags, objects and empty values may be.
/datum/agent_api/proc/conceals(name, value)
	return ((istext(value) || islist(value)) && length(value) && secret_name(name)) ? TRUE : FALSE

/// TRUE when an agent may read the variable name on target but not change it.
/datum/agent_api/proc/locked_var(target, name)
	return name in list("type", "parent_type", "vars", "ckey", "key", "gc_destroyed", "weak_reference")

// ---------------------------------------------------------------------------
// Settings

/datum/agent_api/proc/scopes()
	return list("*", "observe", "vars_read", "vars_write", "call_proc") + extra_scopes()

/// Reads the settings text. Invalid lines are skipped and reported by line number, never by content.
/datum/agent_api/proc/configure(text)
	if (!istext(text))
		text = ""
	if (text == config_text)
		return enabled()
	config_text = text
	var/list/old_agents = agents
	agents = list()
	allowed_addresses = list("127.0.0.1")
	var/list/known_scopes = scopes()
	var/line_number = 0
	for (var/raw in splittext(text, "\n"))
		line_number++
		var/line = trim(replacetext(raw, ascii2text(13), ""))
		if (!length(line) || copytext(line, 1, 2) == "#")
			continue
		var/list/words = list()
		for (var/part in splittext(line, " "))
			if (length(part))
				words += part
		switch (lowertext(words[1]))
			if ("agent")
				if (words.len < 4 || !agent_valid_name(words[2]) || !agent_valid_token(words[3]))
					core_hooks().log_core("agent-api: ignored invalid agent line [line_number]")
					continue
				var/datum/agent_identity/A = new
				A.name = words[2]
				A.token = words[3]
				A.scopes = list()
				for (var/scope in splittext(lowertext(words[4]), ","))
					if (scope in known_scopes)
						A.scopes += scope
				agent_added(A, words, old_agents ? old_agents[A.name] : null)
				agents[A.name] = A
			if ("allow_address")
				if (words.len >= 2)
					allowed_addresses |= words[2]
			else
				if (!read_line(words, line_number))
					core_hooks().log_core("agent-api: ignored unknown line [line_number]")
	return enabled()

/// Reads settings from path and configures the API. Returns TRUE when enabled.
/datum/agent_api/proc/load_config_file(path = "config/agent-control.txt")
	if (!istext(path) || !length(path) || !fexists(path))
		return FALSE
	var/raw = file2text(path)
	if (!istext(raw))
		return FALSE
	return configure(raw)

/datum/agent_api/proc/enabled()
	return length(agents) > 0

/// Action name -> action, made on first use.
/datum/agent_api/proc/actions()
	if (!action_table)
		action_table = list()
		for (var/path in typesof(/datum/agent_action))
			var/datum/agent_action/T = path
			if (initial(T.name))
				var/datum/agent_action/action = new path
				action_table[action.name] = action
	return action_table

// ---------------------------------------------------------------------------
// Requests

/datum/agent_api/proc/respond(list/payload, request_id)
	if (request_id)
		payload["request_id"] = request_id
	var/text = json_encode(payload)
	if (length(text) > AGENT_API_MAX_RESPONSE)
		var/list/short = list("ok" = FALSE, "error" = "response_too_large", "detail" = "Narrow the request.")
		if (request_id)
			short["request_id"] = request_id
		text = json_encode(short)
	if (swift && length(text) < AGENT_API_SWIFT_BYTES)
		if (!swift_blanks)
			swift_blanks = jointext(new /list(AGENT_API_SWIFT_BYTES + 1), " ")
		text += copytext(swift_blanks, length(text) + 1)
	swift = FALSE
	return text

/datum/agent_api/proc/error(code, detail, request_id)
	var/list/payload = list("ok" = FALSE, "error" = code)
	if (detail)
		payload["detail"] = "[detail]"
	return respond(payload, request_id)

/// Handles one request from world/Topic (input is the decoded Topic list, addr the caller). Returns JSON text.
/datum/agent_api/proc/handle(list/input, addr)
	var/request_id = input["request_id"]
	if (!istext(request_id) || length(request_id) > 64)
		request_id = null
	swift = (input["swift"] && input["swift"] != "0") ? TRUE : FALSE
	if (!enabled())
		return error("disabled", null, request_id)
	var/list/peer = istext(addr) ? splittext(addr, ":") : list("")
	var/host = peer[1]
	if (!(host in allowed_addresses))
		return error("address_not_allowed", null, request_id)
	LAZYINITLIST(failures)
	LAZYINITLIST(locked_until)
	if (locked_until[host] && world.time < locked_until[host])
		return error("locked_out", "Too many failed logins; try again later.", request_id)
	var/datum/agent_identity/A = agents[input["agent"]]
	if (!A || !agent_token_matches(input["token"], A.token))
		failures[host] = (failures[host] || 0) + 1
		core_hooks().log_core("AGENT: failed login from [host] (attempt [failures[host]]).")
		if (failures[host] >= AGENT_API_MAX_FAILURES)
			locked_until[host] = world.time + AGENT_API_LOCKOUT
			failures -= host
			core_hooks().alert_staff("AGENT: logins from [host] are locked out after repeated failures.")
		if (failures.len > 256)
			failures.Cut(1, 2)
		if (locked_until.len > 256)
			locked_until.Cut(1, 2)
		return error("unauthorized", null, request_id)
	failures -= host
	var/rate_limit = rate_limit_for(A)
	if (!isnum(rate_limit))
		rate_limit = AGENT_API_RATE_PER_SECOND
	else if (rate_limit < 1)
		rate_limit = 0
	var/now = world.timeofday
	if (now - A.rate_window >= 10 || now < A.rate_window)
		A.rate_window = now
		A.rate_count = 0
	if (++A.rate_count > rate_limit)
		return error("rate_limited", null, request_id)
	var/action_name = input["action"]
	var/list/req = list()
	if (istext(input["args"]) && length(input["args"]))
		try
			req = json_decode(input["args"])
		catch
			return error("invalid_args", "args must be a JSON object", request_id)
		if (!islist(req))
			return error("invalid_args", "args must be a JSON object", request_id)
	var/datum/agent_action/action = actions()[action_name]
	if (!action)
		return error("unknown_action", "Use the discover action for the catalog.", request_id)
	var/refused = refusal(A, action, req)
	if (refused)
		core_hooks().log_core("AGENT [A.name] denied [action_name]: [refused]")
		return error("forbidden", refused, request_id)
	if (!action.reads_only)
		before_change(A, action_name)
	// The request id comes from the request itself, never from the action's own arguments.
	req["_request_id"] = request_id
	current_agent = A
	current_actor = agent_clean_actor(input["actor"])
	var/result = null
	try
		result = action.perform(src, A, req)
	catch (var/exception/E)
		current_agent = null
		current_actor = null
		// throw takes any value, so what arrives may not be an exception.
		if (!istype(E))
			core_hooks().log_core("AGENT [A.name] [action_name] raised [E].")
			return error("runtime_error", "[E]", request_id)
		if (E.name == "agent_api_error")
			var/split = findtext(E.desc, ":")
			return error(copytext(E.desc, 1, split), copytext(E.desc, split + 1), request_id)
		core_hooks().log_core("AGENT [A.name] [action_name] raised [E.name] ([E.file]:[E.line]).")
		return error("runtime_error", "[E.name] ([E.file]:[E.line])", request_id)
	current_agent = null
	current_actor = null
	return respond(list("ok" = TRUE, "action" = action_name, "result" = result), request_id)

/// A's name for the logs, with the person behind the current request when the client named one.
/datum/agent_api/proc/agent_label(datum/agent_identity/A)
	return current_actor && A == current_agent ? "[A.name] ([current_actor])" : "[A.name]"

/// Logs a change an agent made and tells staff, or only logs it when notify_staff is FALSE. The line
/// is plain text with words from the request in it: a game escapes it before showing it as HTML.
/datum/agent_api/proc/audit(datum/agent_identity/A, action, detail, notify_staff = TRUE)
	var/line = "AGENT [agent_label(A)]: [action][detail ? " - [detail]" : ""]"
	if (notify_staff)
		core_hooks().alert_staff(line)
	else
		core_hooks().log_core(line)

/// Logs something an agent read.
/datum/agent_api/proc/audit_read(datum/agent_identity/A, action, detail)
	core_hooks().log_core("AGENT [agent_label(A)]: [action][detail ? " - [detail]" : ""]")

// ---------------------------------------------------------------------------
// Values in and out

/// value as JSON-safe data, bounded in size and depth.
/datum/agent_api/proc/encode(value, depth = 0)
	if (isnull(value))
		return null
	if (isnum(value))
		if (value != value)
			return "NaN"
		if (value == 1.#INF || value == -1.#INF)
			return value > 0 ? "Infinity" : "-Infinity"
		return value
	if (istext(value))
		return length_char(value) > AGENT_API_MAX_TEXT ? copytext_char(value, 1, AGENT_API_MAX_TEXT + 1) : value
	if (ispath(value))
		return list("type" = "[value]")
	if (value == world)
		return list("ref" = "world", "type" = "/world")
	if (istype(value, /client))
		var/client/C = value
		return list("ref" = agent_ref(C), "type" = "/client", "ckey" = C.ckey)
	if (istype(value, /datum))
		var/datum/D = value
		var/list/out = list("ref" = agent_ref(D), "type" = "[D.type]")
		if (istype(D, /atom))
			var/atom/At = D
			out["name"] = At.name
			var/turf/T = get_step(At, 0)
			if (T)
				out["x"] = T.x
				out["y"] = T.y
				out["z"] = T.z
#ifdef CORE_HAS_LAZY_REF
			if (ismovable(At))
				var/atom/movable/AM = At
				if (AM.persistent_id)
					out["id"] = AM.persistent_id
#endif
		return out
	if (islist(value))
		var/list/L = value
		if (depth >= 2)
			return list("list_len" = L.len)
		var/assoc = FALSE
		var/list/pairs = list()
		var/count = 0
		for (var/key in L)
			if (++count > AGENT_API_MAX_LIST)
				break
			var/assoc_value = isnum(key) ? null : L[key]
			if (!isnull(assoc_value))
				assoc = TRUE
			pairs += list(list(encode(key, depth + 1), conceals(key, assoc_value) ? list("protected" = TRUE) : encode(assoc_value, depth + 1)))
		var/list/flat = list()
		for (var/list/pair in pairs)
			flat += list(assoc ? pair : pair[1])
		var/list/out = list("list_len" = L.len, "truncated" = L.len > AGENT_API_MAX_LIST)
		out[assoc ? "assoc" : "list"] = flat
		return out
	return "[value]"

/// A value from a request: scalars as they are; {"ref"}, {"id"}, {"type"}, {"ckey"},
/// {"turf": x, y, z}, {"text"} and {"list"} objects resolved.
/datum/agent_api/proc/decode(value)
	if (!islist(value))
		return value
	var/list/L = value
	if (istext(L["ref"]))
		return resolve(L["ref"])
	if (istext(L["id"]))
		return resolve("id:[L["id"]]")
	if (istext(L["type"]))
		var/path = text2path(L["type"])
		if (!path)
			agent_fail("bad_type", L["type"])
		return path
	if (istext(L["ckey"]))
		return resolve("ckey:[L["ckey"]]")
	if (islist(L["turf"]))
		var/list/c = L["turf"]
		var/turf/T = c.len == 3 ? locate(c[1], c[2], c[3]) : null
		if (!T)
			agent_fail("bad_turf", "turf needs \[x, y, z] on the map")
		return T
	if ("text" in L)
		return "[L["text"]]"
	if (islist(L["list"]))
		var/list/out = list()
		for (var/item in L["list"])
			out += list(decode(item))
		return out
	agent_fail("bad_value", "Objects must be ref, id, type, ckey, turf, text or list.")

/// The thing a target names: world, global, global:<var> (the object in that global), a ref,
/// id:<persistent id> (atom_repository()), client:<ckey>, ckey:<ckey> (that player's mob, also while
/// they are away) or turf:x,y,z.
/datum/agent_api/proc/resolve(target)
	if (!istext(target) || !length(target))
		agent_fail("bad_target", "target is required")
	if (target == "world")
		return world
	if (target == "global")
		return "global"
	if (copytext(target, 1, 8) == "global:")
		var/global_name = copytext(target, 8)
		if (!(global_name in global.vars))
			agent_fail("bad_target", "no global [global_name]")
		var/datum/held = global.vars[global_name]
		if (!istype(held))
			agent_fail("bad_target", "global [global_name] is not an object")
		return held
	if (copytext(target, 1, 4) == "id:")
#ifdef CORE_HAS_LAZY_REF
		var/datum/D = atom_repository().get(copytext(target, 4))
		if (!D)
			agent_fail("not_found", "nothing live with id [copytext(target, 4)]")
		return D
#else
		agent_fail("unsupported", "persistent ids are not enabled in this world")
#endif
	if (copytext(target, 1, 6) == "ckey:" || copytext(target, 1, 8) == "client:")
		var/is_client = copytext(target, 1, 8) == "client:"
		var/key = ckey(copytext(target, is_client ? 8 : 6))
		for (var/client/C)
			if (C.ckey == key)
				if (is_client)
					return C
				if (C.mob)
					return C.mob
		var/mob/away = is_client ? null : away_mob(key)
		if (away)
			return away
		agent_fail("not_found", "no [is_client ? "client" : "mob"] for [key]")
	if (copytext(target, 1, 6) == "turf:")
		var/list/c = splittext(copytext(target, 6), ",")
		var/turf/T = c.len == 3 ? locate(text2num(c[1]), text2num(c[2]), text2num(c[3])) : null
		if (!T)
			agent_fail("not_found", "no turf there")
		return T
	if (copytext(target, 1, 4) == "\[0x")
		var/datum/D = locate(target)
		if (!D || (istype(D) && QDELETED(D)))
			agent_fail("not_found", "ref [target] no longer exists")
		return D
	agent_fail("bad_target", "Use world, global, global:<var>, a ref, id:, client:, ckey: or turf:x,y,z")

/// The variables of target (global.vars for "global"). The agent API's own state is never reachable.
/datum/agent_api/proc/vars_of(target)
	if (target == "global")
		return global.vars
	if (protected_target(target))
		agent_fail("forbidden", "the agent API's own state is not reachable")
	var/datum/D = target
	return D.vars

/// TRUE for the agent API's own state, which no agent may read, change or call. Games add the bodies
/// their agents act through.
/datum/agent_api/proc/protected_target(target)
	if (istype(target, /datum/agent_api) || istype(target, /datum/agent_identity) || istype(target, /datum/agent_action))
		return TRUE
#ifdef CORE_HAS_AGENT_JOBS
	if (istype(target, /datum/agent_job))
		return TRUE
#else
	var/job_type = text2path("/datum/agent_job")
	if (job_type && istype(target, job_type))
		return TRUE
#endif
	return FALSE

// ---------------------------------------------------------------------------
// Core actions

/datum/agent_action/discover
	name = "discover"

/datum/agent_action/discover/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/list/available = list()
	var/list/table = api.actions()
	for (var/action_name in table)
		var/datum/agent_action/action = table[action_name]
		available[action_name] = list("scope" = action.scope, "allowed" = A.has_scope(action.scope) ? TRUE : FALSE, "reads_only" = action.reads_only ? TRUE : FALSE)
	var/list/out = list("agent" = A.name, "scopes" = A.scopes.Copy(), "actions" = available)
	api.discover_extra(A, out)
	return out

/datum/agent_action/status
	name = "status"

/datum/agent_action/status/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	api.audit_read(A, "status")
	var/players = 0
	for (var/client/C)
		players++
	var/list/out = list("world" = list("name" = world.name, "port" = world.port, "time" = world.time, "timeofday" = world.timeofday, "realtime" = world.realtime, "cpu" = world.cpu, "tick_usage" = world.tick_usage, "tick_lag" = world.tick_lag, "fps" = world.fps, "maxx" = world.maxx, "maxy" = world.maxy, "maxz" = world.maxz), "players" = players)
#ifdef CORE_HAS_SCHEDULER
	if (scheduler_instance)
		out["subsystems"] = scheduler_instance.report()
#endif
#ifdef CORE_HAS_ASSETS
	out["assets"] = asset_telemetry()
#endif
	api.status_extra(out)
	return out

/datum/agent_action/get_vars
	name = "get_vars"
	scope = "vars_read"

/// args: target, and either names (at most 100) or nothing for a summary of every variable. A summary too
/// large for one answer is read in pages: offset (variables to skip) and limit (1 to 500, 200 when left out).
/// A page also answers with total and next_offset, which is null on the last one.
/datum/agent_action/get_vars/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/target = api.resolve(req["target"])
	var/list/V = api.vars_of(target)
	var/list/names = req["names"]
	api.audit_read(A, "get_vars", "[req["target"]] [islist(names) ? jointext(names, ",") : "all"]")
	var/list/out = list()
	if (islist(names))
		if (names.len > 100)
			agent_fail("bad_args", "at most 100 names")
		for (var/var_name in names)
			if (!istext(var_name))
				agent_fail("bad_args", "variable names must be text")
			if (api.protected_var(target, var_name))
				out[var_name] = list("protected" = TRUE)
			else if (!(var_name in V))
				out[var_name] = list("missing" = TRUE)
			else
				var/value = V[var_name]
				out[var_name] = api.conceals(var_name, value) ? list("protected" = TRUE) : api.encode(value)
		return list("target" = target == "global" ? "global" : api.encode(target), "vars" = out)
	var/paged = !isnull(req["offset"]) || !isnull(req["limit"])
	var/first = 0
	var/last = length(V)
	if (paged)
		var/offset = isnull(req["offset"]) ? 0 : req["offset"]
		var/limit = isnull(req["limit"]) ? AGENT_API_PAGE : req["limit"]
		if (!isnum(offset) || !isnum(limit) || offset < 0 || limit < 1 || limit > AGENT_API_MAX_PAGE)
			agent_fail("bad_args", "offset must be 0 or more and limit 1 to [AGENT_API_MAX_PAGE]")
		first = round(offset)
		last = min(last, first + round(limit))
	var/at = 0
	for (var/var_name in V)
		if (++at <= first)
			continue
		if (at > last)
			break
		if (api.protected_var(target, var_name))
			continue
		var/value = V[var_name]
		if (api.conceals(var_name, value))
			out[var_name] = list("protected" = TRUE)
		else
			out[var_name] = islist(value) ? list("list_len" = length(value)) : api.encode(value, 2)
	var/list/answer = list("target" = target == "global" ? "global" : api.encode(target), "vars" = out)
	if (paged)
		answer["total"] = length(V)
		answer["next_offset"] = last < length(V) ? last : null
	return answer

/datum/agent_action/set_var
	name = "set_var"
	scope = "vars_write"
	reads_only = FALSE

/datum/agent_action/set_var/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/target = api.resolve(req["target"])
	var/var_name = req["name"]
	if (!istext(var_name))
		agent_fail("bad_args", "name is required")
	if (api.protected_var(target, var_name) || api.locked_var(target, var_name))
		agent_fail("locked_var", "[var_name] cannot be edited by agents")
	var/list/V = api.vars_of(target)
	if (!(var_name in V))
		agent_fail("missing_var", "no variable [var_name]")
	if (!("value" in req))
		agent_fail("bad_args", "value is required (null is allowed)")
	var/value = api.decode(req["value"])
	var/old = V[var_name]
	// The answer and the log carry both values.
	if (api.conceals(var_name, old) || api.conceals(var_name, value))
		agent_fail("locked_var", "[var_name] cannot be edited by agents")
	V[var_name] = value
	api.audit(A, "set_var", "[target == "global" ? "global" : "[target] ([agent_ref(target)])"].[var_name]: [agent_plain_text("[old]")] -> [agent_plain_text("[value]")]")
	return list("name" = var_name, "old" = api.encode(old), "new" = api.encode(V[var_name]))

#undef AGENT_API_MAX_RESPONSE
#undef AGENT_API_MAX_FAILURES
#undef AGENT_API_LOCKOUT
#undef AGENT_API_RATE_PER_SECOND
#undef AGENT_API_MAX_TEXT
#undef AGENT_API_MAX_LIST
#undef AGENT_API_PAGE
#undef AGENT_API_MAX_PAGE
#undef AGENT_API_SWIFT_BYTES
