// Boot smoke test: the core starts a world and its systems work end to end.
// tools/ci/smoke.py builds it with core.dme and runs it in DreamDaemon.

/world
	maxx = 4
	maxy = 4
	maxz = 2
	turf = /turf

/obj/smoke_item

/datum/smoke_entry
	var/id = null
	var/colour = null

/datum/smoke_entry/New(id, colour)
	..()
	src.id = id
	src.colour = colour

/datum/smoke_entry/proc/paint(new_colour)
	colour = new_colour
	return "painted [new_colour]"

/datum/smoke_pair
	var/datum/smoke_pair/other = null
	var/destroyed = 0
	var/saw_destroying = FALSE

/datum/smoke_pair/Destroy(force = FALSE)
	destroyed++
	saw_destroying = QDELETED(src) && QDESTROYING(src)
	qdel(other)
	return ..()

/datum/smoke_survivor/Destroy(force = FALSE)
	..()
	return QDEL_HINT_LETMELIVE

/datum/smoke_suicide/Destroy(force = FALSE)
	del(src)

/datum/smoke_now/Destroy(force = FALSE)
	..()
	return QDEL_HINT_HARDDEL_NOW

/turf/smoke_ground

/proc/smoke_slow(x)
	sleep(2)
	return x * 2

/proc/smoke_boom()
	CRASH("boom")

/datum/repository/smoke
	var/loads = 0

/datum/repository/smoke/load(id)
	if (findtext(id, "saved-") == 1)
		loads++
		return new /datum/smoke_entry(id, "saved")
	return null

/datum/unloaded_store/smoke
	var/kept_id = null

/datum/unloaded_store/smoke/has(id)
	return id == kept_id

/datum/smoke_http_store
	var/expected_token = null
	var/raw_get = FALSE
	var/raw_reply = null
	var/calls = 0
	var/last_method = null
	var/last_url = null
	var/list/objects = list()

/datum/smoke_http_store/proc/handle(method, url, body, list/headers)
	calls++
	last_method = method
	last_url = url
	if (!isnull(raw_reply))
		return raw_reply
	if (!islist(headers) || headers["X-Storage-Token"] != expected_token)
		return null
	var/marker = findtext(url, "/objects/")
	if (!marker)
		return json_encode(list("ok" = FALSE, "error" = "bad_path"))
	var/key = copytext(url, marker + 9)
	switch (method)
		if ("PUT")
			objects[key] = body
			return json_encode(list("ok" = TRUE))
		if ("GET")
			if (!(key in objects))
				return json_encode(list("ok" = FALSE, "error" = "not_found"))
			if (raw_get)
				return objects[key]
			return json_encode(list("ok" = TRUE, "payload_json" = objects[key]))
		if ("DELETE")
			if (!(key in objects))
				return json_encode(list("ok" = FALSE, "error" = "not_found"))
			objects -= key
			return json_encode(list("ok" = TRUE))
	return null

/datum/core_hooks/smoke_http
	var/datum/smoke_http_store/server = null

/datum/core_hooks/smoke_http/http_request(method, url, body = "", list/headers = null)
	return server ? server.handle(method, url, body, headers) : null

/datum/core_hooks/smoke_bridge_post
	var/posts = 0
	var/last_url = null
	var/last_body = null
	var/list/last_headers = null

/datum/core_hooks/smoke_bridge_post/http_post(url, body = "", list/headers = null)
	posts++
	last_url = url
	last_body = body
	last_headers = islist(headers) ? headers.Copy() : null
	return "{\"ok\":true}"

/datum/core_hooks/smoke_regions
	var/list/alerts = list()
	var/saving = FALSE
	var/list/gets = list()
	var/get_answer = null

/datum/core_hooks/smoke_regions/alert_staff(message)
	alerts += message

/datum/core_hooks/smoke_regions/save_in_progress()
	return saving

/datum/core_hooks/smoke_regions/http_get(url, list/headers)
	gets += url
	return get_answer

/datum/region_directory/smoke
	var/wakes = FALSE // the next poll finds the peer up
	var/list/told = list()
	var/list/polled_ids = list()

/datum/region_directory/smoke/poll_peer(id)
	polled_ids += id
	return wakes && record(id, list("group" = group, "region" = id), world.time)

/datum/region_directory/smoke/wake_told(mob/notify, id, phase, line, waited = 0)
	told += phase

/datum/transfer_agent/smoke
	var/save_during = FALSE // a save starts while the agent answers
	var/verdict = "ELSEWHERE"
	var/list/paths = null
	var/list/replayed = null
	var/load_answer = null
	// Paths whose answer never comes, and what /effect/settle says ("effect" or null).
	var/list/silent = null
	var/list/settled_effect = null
	var/next_effect = 0
	var/escrowed = null
	var/boom_reconcile = FALSE
	var/boom_poll = FALSE
	var/poll_attempts = 0

/mob/smoke_traveller

/datum/region_travel/smoke/pack(mob/M)
	return list("owner" = M.ckey, "name" = M.name)

/datum/region_travel/smoke/build(list/payload, incoming)
	var/mob/smoke_traveller/M = new(locate(2, 2, 1))
	M.name = payload["name"]
	return M

/datum/transfer_agent/smoke/reconcile_once()
	if (boom_reconcile)
		boom_reconcile = FALSE
		loaded_capture = loaded_capture ? loaded_capture.Copy() : list()
		CRASH("smoke reconcile boom")
	return ..()

/datum/transfer_agent/smoke/poll_tick()
	poll_attempts++
	if (boom_poll)
		boom_poll = FALSE
		CRASH("smoke poll boom")
	return ..()

/datum/transfer_agent/smoke/send(path, payload)
	LAZYADD(paths, path)
	if (save_during && istype(core_hooks(), /datum/core_hooks/smoke_regions))
		var/datum/core_hooks/smoke_regions/hooks = core_hooks()
		hooks.saving = TRUE
		spawn(5)
			hooks.saving = FALSE
	if (path in silent)
		return null
	switch (path)
		if ("/effect/settle")
			return json_encode(list("ok" = TRUE, "result" = list("effect" = settled_effect)))
		if ("/load")
			return load_answer
		if ("/move")
			next_effect++
			return json_encode(list("ok" = TRUE, "result" = list("effect_id" = "e[next_effect]")))
		if ("/escrow")
			next_effect++
			escrowed = payload
			return json_encode(list("ok" = TRUE, "result" = list("effect_id" = "e[next_effect]")))
		if ("/status")
			return json_encode(list("ok" = TRUE, "result" = list("pending_transfers" = list("t1", "t2"), "active" = list(list("transfer_id" = "t1", "direction" = "in"), list("transfer_id" = "t2", "direction" = "in")), "pending_kinds" = list("t1" = list("character"), "t2" = list("freight")))))
		if ("/import")
			next_effect++
			return json_encode(list("ok" = TRUE, "result" = list("effect_id" = "e[next_effect]", "payloads" = list(json_encode(list("owner" = "arriver", "name" = "Ada"))))))
		if ("/account")
			return json_encode(list("ok" = TRUE, "result" = list("verdict" = verdict, "home" = "south")))
		if ("/save")
			var/list/body = json_decode(payload)
			return json_encode(list("ok" = TRUE, "result" = list("ledger_seq" = body["ledger_seq"] + length(body["effects"]))))
	return null

/datum/region_travel/smoke
	var/boom_dest = FALSE

/datum/region_travel/smoke/destination(account, guest = FALSE)
	if (boom_dest)
		CRASH("smoke destination boom")
	return ..()

/datum/transfer_agent/smoke/replay_effect(list/entry)
	LAZYADD(replayed, entry["effect_id"])

/datum/smoke_bell

/datum/smoke_ear
	var/heard = 0
	var/saw_delete = FALSE

/datum/smoke_ear/proc/on_ring(datum/source, loudness)
	SIGNAL_HANDLER
	heard += loudness
	return 2

/datum/smoke_ear/proc/on_ring_double(datum/source, loudness)
	SIGNAL_HANDLER
	heard += loudness * 2
	return 8

/datum/smoke_ear/proc/count(tag)
	heard++

/datum/smoke_ear/proc/on_qdeleting(datum/source, force)
	SIGNAL_HANDLER
	saw_delete = TRUE

/datum/smoke_ear/proc/on_ring_badly(datum/source)
	SIGNAL_HANDLER
	CRASH("smoke bad handler")

/datum/component/smoke_heat
	var/heat = 0

/datum/component/smoke_heat/Initialize(start)
	if (!isnum(start))
		return COMPONENT_INCOMPATIBLE
	heat = start

/datum/component/smoke_heat/RegisterWithParent()
	RegisterSignal(parent, "smoke_ring", PROC_REF(on_ring))

/datum/component/smoke_heat/UnregisterFromParent()
	UnregisterSignal(parent, "smoke_ring")

/datum/component/smoke_heat/InheritComponent(datum/component/smoke_heat/other, original)
	if (other)
		heat += other.heat

/datum/component/smoke_heat/proc/on_ring(datum/source, loudness)
	SIGNAL_HANDLER
	heat++
	return 4

/datum/component/smoke_tag
	dupe_mode = COMPONENT_DUPE_ALLOWED

/datum/component/smoke_once
	dupe_mode = COMPONENT_DUPE_UNIQUE_PASSARGS
	var/times = 0

/datum/component/smoke_once/Initialize(n)
	times = n

/datum/component/smoke_once/InheritComponent(datum/component/other, original, n)
	times += n

var/global/list/smoke_init_order = null

/datum/subsystem/smoke_counter
	name = "Smoke counter"
	wait = 1
	init_order = 5

/datum/subsystem/smoke_counter/Initialize()
	LAZYADD(smoke_init_order, name)
	return SS_INIT_SUCCESS

/datum/subsystem/smoke_early
	name = "Smoke early"
	flags = SS_NO_FIRE
	init_order = 10

/datum/subsystem/smoke_early/Initialize()
	LAZYADD(smoke_init_order, name)
	return SS_INIT_SUCCESS

/datum/subsystem/smoke_no_init
	name = "Smoke no init"
	flags = SS_NO_INIT

/datum/subsystem/smoke_refuses
	name = "Smoke refuses"

/datum/subsystem/smoke_refuses/Initialize()
	return SS_INIT_FAILURE

/datum/subsystem/smoke_crash
	name = "Smoke crash"
	wait = 1

/datum/subsystem/smoke_crash/fire(resumed)
	CRASH("smoke crash")

/datum/subsystem/smoke_pauser
	name = "Smoke pauser"
	wait = 1
	var/paused_once = FALSE
	var/resumed_once = FALSE

/datum/subsystem/smoke_pauser/fire(resumed)
	if (resumed)
		resumed_once = TRUE
		return
	if (!paused_once)
		paused_once = TRUE
		pause()

// Sleeps in fire(), which nothing should.
/datum/subsystem/smoke_sleeper
	name = "Smoke sleeper"
	wait = 0
	var/returned = 0

/datum/subsystem/smoke_sleeper/fire(resumed)
	sleep(3)
	returned++

// Always has more work than its share allows.
/datum/subsystem/smoke_hog
	name = "Smoke hog"
	wait = 0
	priority = 10
	var/worst = 0

/datum/subsystem/smoke_hog/fire(resumed)
	while (TRUE)
		if (MC_TICK_CHECK)
			worst = max(worst, world.tick_usage)
			return

var/global/smoke_again_hits = 0

/proc/smoke_again()
	smoke_again_hits++
	addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_again)), 0)

var/global/list/smoke_timer_hits = null

/proc/smoke_hit(tag)
	LAZYADD(smoke_timer_hits, tag)

/proc/smoke_add(a, b)
	return a + b

/datum/smoke_reader
	var/ckey = null
	var/key = null
	var/mob/mob = null
	var/presence_key = null
	var/list/choice = list("auto", "es", "all")

/datum/chat_translator/smoke
	var/posts = 0
	var/fail = FALSE
	var/list/answers = null
	var/list/saved = null

/datum/chat_translator/smoke/reader_choice(datum/smoke_reader/C)
	return C.choice.Copy()

/datum/chat_translator/smoke/save_choice(datum/smoke_reader/C, mode, lang, scope)
	saved = list(mode, lang, scope)
	C.choice = saved.Copy()

/datum/chat_translator/smoke/deliver(C, id, source, translation)
	LAZYADD(answers, list(list(id, source, translation)))

/datum/chat_translator/smoke/post(body)
	posts++
	if (fail)
		return null
	var/list/asked = json_decode(body)
	if (asked["text"] == "hola amigos")
		return json_encode(list("source" = "es", "translation" = "hello friends"))
	return json_encode(list("source" = asked["target"], "translation" = asked["text"]))

/datum/agent_action/smoke_echo
	name = "smoke_echo"

/datum/agent_action/smoke_echo/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	if (!istext(req["say"]))
		agent_fail("bad_args", "say is required")
	return req["say"]

/datum/agent_action/smoke_throw
	name = "smoke_throw"

/datum/agent_action/smoke_throw/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	throw "not an exception"

/datum/agent_action/smoke_label
	name = "smoke_label"

/datum/agent_action/smoke_label/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	return "[api.agent_label(A)] [req["_request_id"]]"

/datum/agent_api/smoke_rate
	var/custom_rate = 2

/datum/agent_api/smoke_rate/rate_limit_for(datum/agent_identity/A)
	return custom_rate

/datum/smoke_secrets
	var/relay_token = "hush-1"
	var/webhook_address = "https://hush-2"
	var/list/session_keys = list("hush-3")
	var/api_key = null
	var/swing_token = 3
	var/author = "Ann"
	var/list/settings = list("region" = "south", "token" = "hush-4", "tokens" = list("hush-5"))

/proc/smoke_agent(datum/agent_api/api, agent, token, action, list/args, addr = "127.0.0.1:5000")
	var/list/input = list("agent" = agent, "token" = token, "action" = action, "request_id" = "r1")
	if (args)
		input["args"] = json_encode(args)
	return json_decode(api.handle(input, addr))

/datum/player_help/smoke
	var/list/answers = null
	var/list/refusals = null
	var/list/dropped = null

/datum/player_help/smoke/conversation_dropped(asker)
	LAZYADD(dropped, asker)

/datum/player_help/smoke/context_for(asker)
	return list("where" = "smoke room")

/datum/player_help/smoke/answered(asker, question, answer, answer_format, followed_up)
	LAZYADD(answers, list(list(asker, question, answer, answer_format, followed_up)))

/datum/player_help/smoke/refused(asker, notice, question, reason)
	LAZYADD(refusals, list(list(asker, notice, question, reason)))

/datum/discord_link/smoke
	var/last_body = null

/datum/discord_link/smoke/post(body)
	last_body = body
	if (findtext(body, "\"dave\""))
		throw "no HTTP library"
	var/list/asked = json_decode(body)
	if (asked["code"] == "ABCDEFGH")
		return json_encode(list("ok" = TRUE, "message" = "Linked."))
	return json_encode(list("ok" = FALSE, "message" = "Unknown code."))

/datum/world_topic/smoke_hello
	keyword = "smoke_hello"

/datum/world_topic/smoke_hello/Run(list/input, addr)
	return list("hello" = input["name"])

/datum/world_topic/smoke_logged
	keyword = "smoke_logged"
	log = TRUE

/datum/world_topic/smoke_logged/Run(list/input, addr)
	return "logged"

/datum/world_topic_router/smoke/status_extra(list/out)
	out["map_name"] = "Smoke Station"

var/global/smoke_lifecycle_token = "0123456789abcdef0123456789abcdef"

/datum/host_lifecycle/smoke
	token_path = "smoke_lifecycle_token.txt"
	revision_path = "smoke_lifecycle_revision.txt"
	var/save_ok = TRUE
	var/boom_save = FALSE
	var/is_ready = TRUE
	var/generation = "g1"
	var/saved = 0
	var/stopped = null

/datum/host_lifecycle/smoke/world_ready()
	return is_ready

/datum/host_lifecycle/smoke/save_generation()
	return generation

/datum/host_lifecycle/smoke/status_extra(list/state)
	state["map"] = "Smoke Station"

/datum/host_lifecycle/smoke/save_for_stop(operation)
	saved++
	if (boom_save)
		boom_save = FALSE
		CRASH("smoke save boom")
	return save_ok

/datum/host_lifecycle/smoke/stop_world(operation)
	stopped = operation

/datum/host_lifecycle/smoke_nomad
	default_keyword = "nomads_lifecycle"
	token_path = "smoke_lifecycle_token.txt"
	revision_path = "smoke_lifecycle_revision.txt"
	var/list/mock_players = null

/datum/host_lifecycle/smoke_nomad/players_info(list/state)
	if (islist(mock_players))
		state["players"] = mock_players.Copy()
		return
	..()

/datum/host_lifecycle/smoke_nomad/extra_action(action, list/input)
	if (action == "smoke_custom")
		return list("ok" = TRUE, "custom" = input["tag"])
	return ..()

/datum/host_countdown/smoke
	var/list/said = list()
	var/list/events = list()

/datum/host_countdown/smoke/say(kind, seconds, first = FALSE)
	said += "[kind]:[seconds]:[first]"

/datum/host_countdown/smoke/announce(event, kind, seconds, reason)
	events += event

/datum/host_action/smoke_echo
	name = "smoke_echo"
	params = list("word")

/datum/host_action/smoke_echo/perform(datum/host_lifecycle/L, list/input, list/state)
	state["echo"] = input["word"]

/proc/smoke_life(action, list/extra, addr = "127.0.0.1:5000", token = smoke_lifecycle_token)
	var/list/input = list("host_lifecycle" = "1", "token" = token, "action" = action)
	for (var/key in extra)
		input[key] = extra[key]
	return json_decode(host_lifecycle().handle(input, addr))

/datum/discord_bridge/smoke
	var/list/delivered = null
	var/list/records_seen = null
	var/list/varlen_seen = null
	var/fail_deliver = FALSE
	var/lock_record_delete = FALSE

/datum/discord_bridge/smoke/context(list/data)
	data["region"] = "smoke"
	return data

/datum/discord_bridge/smoke/deliver(query)
	if (findtext(query, "method=broken"))
		throw "no HTTP library"
	if (fail_deliver)
		return FALSE
	LAZYADD(delivered, query)
	return TRUE

/datum/discord_bridge/smoke/delete_record_file(path)
	if (lock_record_delete)
		return FALSE
	return ..()

/datum/discord_bridge/smoke/proc/took_record(closer, ckey, how)
	LAZYADD(records_seen, list(list(closer, ckey, how)))

/datum/discord_bridge/smoke/proc/took_varlen(a, b, c, d = null)
	LAZYADD(varlen_seen, list(list(a, b, c, d)))

/datum/discord_tickets/smoke
	var/list/told = null

/datum/discord_tickets/smoke/round_id()
	return "r9"

/datum/discord_tickets/smoke/staff_online()
	return 2

/datum/discord_tickets/smoke/notify_player(ckey, message)
	LAZYADD(told, "[ckey]: [message]")

/datum/discord_tickets/smoke/notify_staff(message)
	LAZYADD(told, "staff: [message]")

/obj/smoke_panel
	name = "smoke panel"
	var/speed = 0
	var/usable = TRUE

/obj/smoke_panel/mfd_pages(mob/user)
	return list("DRIVE", "MAP")

/obj/smoke_panel/mfd_usable(mob/user)
	return usable

/obj/smoke_panel/mfd_reading(page, mob/user, datum/mfd/view)
	return list("speed" = speed, "page" = page)

/obj/smoke_panel/mfd_order(page, order, value, mob/user, datum/mfd/view)
	if (order == "faster")
		speed++
		return null
	return "No."

/mob/smoke_pilot

/datum/mfd_frame/smoke
	var/list/shown = list()
	var/list/closed = list()
	var/list/pushed = list()
	var/last_html = null

/datum/mfd_frame/smoke/viewer_ok(mob/M)
	return M && !QDELETED(M)

/datum/mfd_frame/smoke/show_window(mob/M, html, window)
	shown += window
	last_html = html

/datum/mfd_frame/smoke/close_window(mob/M, window)
	closed += window

/datum/mfd_frame/smoke/push(mob/M, window, fn, text)
	pushed += "[fn]:[text]"

/obj/smoke_thing
	var/storey = 0

/obj/smoke_thing/New(loc, storey = 0)
	..()
	src.storey = storey

/obj/smoke_thing/deck/turn_swing_turns()
	return TRUE

/obj/smoke_thing/stairs

/obj/smoke_thing/hatch

var/global/smoke_flat_world = FALSE

/obj/smoke_thing/drawn
	icon = 'tests/smoke/smoke_tile.dmi'
	dir = EAST

/datum/side_view/smoke
	var/rise = 1

/datum/side_view/smoke/climb_rise(atom/A)
	return rise

/datum/side_view/smoke/fluid_share(turf/T, storey)
	return storey == -1 ? 0.5 : 0

/datum/side_view_camera/smoke
	var/watching = TRUE

/datum/side_view_camera/smoke/usable()
	return watching

var/global/list/smoke_floors = list("2,2,1,0")
var/global/list/smoke_holes = list()

/datum/core_hooks/smoke/storey_of(atom/movable/A)
	if (istype(A, /obj/smoke_thing))
		var/obj/smoke_thing/S = A
		return S.storey
	if (istype(A, /mob/smoke_traveller))
		var/mob/smoke_traveller/T = A
		return T.storey
	return 0

/mob/smoke_traveller
	var/storey = 0
	var/smoke_did = null
	var/smoke_team = null
	var/smoke_client_key = null

/datum/discord_voice/smoke/speaker_id(mob/M)
	return istype(M, /mob/smoke_traveller) ? M.name : null

/datum/discord_voice/smoke_world
	var/world_id = "smoke-world"

/datum/discord_voice/smoke_world/roster_world()
	return world_id

/datum/smoke_survivor/proc/ping()
	return

/datum/core_hooks/smoke/storey_range(turf/T)
	return T.z == 1 ? list(-1, 1) : list(0, 0)

/datum/core_hooks/smoke/storey_floor_between(turf/T, storey)
	return "[T.x],[T.y],[T.z],[storey]" in smoke_floors

/datum/core_hooks/smoke/storey_connector(atom/A, atom/other)
	if (istype(A, /obj/smoke_thing/hatch))
		return other && other.loc == A.loc
	return istype(A, /obj/smoke_thing/stairs)

/datum/core_hooks/smoke/storeys_in_use()
	return !smoke_flat_world

/datum/core_hooks/smoke/level_above(z)
	return z == 1 ? 2 : null

/datum/core_hooks/smoke/level_below(z)
	return z == 2 ? 1 : null

/datum/core_hooks/smoke/open_to_level_above(turf/T)
	return "[T.x],[T.y]" in smoke_holes

/datum/smoke_trait_ear
	var/gained = 0
	var/lost = 0

/datum/smoke_trait_ear/proc/on_gained(datum/source, trait)
	SIGNAL_HANDLER
	gained++

/datum/smoke_trait_ear/proc/on_lost(datum/source, trait)
	SIGNAL_HANDLER
	lost++

/datum/element/smoke_tag
	bespoke = TRUE

/datum/element/smoke_tag/Attach(datum/target, tag)
	. = ..()
	ADD_TRAIT(target, "tagged_[tag]", REF(src))

/datum/element/smoke_tag/Detach(datum/target)
	REMOVE_TRAITS_FROM(target, REF(src))
	return ..()

/datum/element/smoke_objects_only/Attach(datum/target)
	if (!isobj(target))
		return ELEMENT_INCOMPATIBLE
	return ..()

/datum/ruleset/smoke_crew
	id = "smoke_crew"
	name = "Smoke Crew"
	min_players = 2
	rules = list("antagonists", "shift_end")
	settings = list("vote_minutes" = 60, "crew" = "station")
	var/finish_now = null
	var/setups = 0

/datum/ruleset/smoke_crew/setup(players)
	setups++
	return null

/datum/ruleset/smoke_crew/check_finished()
	return finish_now

/datum/ruleset/smoke_extended
	id = "smoke_extended"
	name = "Smoke Extended"
	includes = list(/datum/ruleset/smoke_crew)
	rules = list("-antagonists", "sandbox")
	settings = list("vote_minutes" = 0)

/datum/ruleset/smoke_refuses
	id = "smoke_refuses"
	name = "Smoke Refuses"
	votable = TRUE

/datum/ruleset/smoke_refuses/setup(players)
	return "No crew came."

/datum/smoke_rule_ear
	var/gained = 0

/datum/smoke_rule_ear/proc/on_gained(datum/source)
	SIGNAL_HANDLER
	gained++

/datum/tech_level/smoke_stone
	id = "smoke_stone"
	name = "Stone"
	order = 0
	techs = list("knapping")

/datum/tech_level/smoke_steam
	id = "smoke_steam"
	name = "Steam"
	order = 50
	techs = list("boilers")

/datum/tech_level/smoke_iron
	id = "smoke_iron"
	name = "Iron"
	order = 20
	techs = list("smelting")

/datum/core_hooks/smoke_tech/tech_scope_of(datum/thing)
	if (istype(thing, /obj/smoke_item))
		return "land:north"
	return null

/datum/core_hooks/smoke_tech/tech_start_level(scope_key)
	return scope_key == "land:north" ? "smoke_iron" : null

/datum/smoke_tech_ear
	var/list/changes = null

/datum/smoke_tech_ear/proc/on_changed(datum/source, old_id, new_id)
	SIGNAL_HANDLER
	LAZYINITLIST(changes)
	changes += "[old_id]>[new_id]"

/datum/core_hooks/smoke_remote/remote_field_allowed(field, atom/movable/A)
	return field == "name"

var/global/list/smoke_remote_peers = null

/datum/remote_lookup/smoke_peer
	var/region_name = null
	var/list/held = null

/datum/remote_lookup/smoke_peer/local_answer(id, list/fields)
	if (held && held[id])
		var/list/stored = held[id]
		var/list/out = list()
		for (var/field in fields)
			if (core_hooks().remote_field_allowed(field, null))
				var/value = stored[field]
				out[field] = (istext(value) || isnum(value)) ? value : null
		return list("state" = "loaded", "region" = region_name, "fields" = out)
	if (forwards && forwards[id])
		return list("state" = "moved", "region" = forwards[id])
	return list("state" = "gone", "region" = region_name)

/datum/remote_lookup/smoke_home
	var/asks = 0
	var/last_address = null

/datum/remote_lookup/smoke_home/export(address, query)
	asks++
	last_address = address
	var/datum/remote_lookup/smoke_peer/P = smoke_remote_peers ? smoke_remote_peers[address] : null
	if (!P)
		return null
	return json_encode(P.topic(params2list(query), "127.0.0.1:9"))

/obj/smoke_linker
	LAZY_VAR(/obj/smoke_item, partner)
	var/tmp/obj/smoke_item/user = null
	var/obj/smoke_item/raw = null

/obj/smoke_seated
	LAZY_VAR(/obj/smoke_seat, seat)
	var/tmp/obj/smoke_seat/warm_seat = null
	var/freed = 0

/obj/smoke_seat
	var/obj/smoke_seated/sitter = null
	var/stays = FALSE

/obj/smoke_seat/Destroy(force)
	if (stays)
		return QDEL_HINT_LETMELIVE
	if (sitter)
		sitter.freed = (sitter.seat == src) + (sitter.warm_seat == src)
		sitter = null
	return ..()

/obj/smoke_floor_linker
	LAZY_VAR(/obj/smoke_thing, spot)

/datum/core_hooks/smoke_loading/load_in_progress()
	return TRUE

/datum/core_hooks/smoke_loading/storey_of(atom/movable/A)
	if (istype(A, /obj/smoke_thing))
		var/obj/smoke_thing/S = A
		return S.storey
	return 0

/mob/smoke_dancer
	icon = 'smoke_tile.dmi'
	var/dyed = null
	var/hat_colour = null
	var/hold_item = TRUE
	var/icon/held_icon = null
	var/has_filter = FALSE
	var/view_changes = 0

/mob/smoke_dancer/limbs_view_changed()
	view_changes++

var/global/smoke_active_quarters = 0
var/global/smoke_tracks_watched = FALSE

/datum/core_hooks/smoke/limb_mask_icon(mob/M)
	return istype(M, /mob/smoke_dancer) ? 'smoke_tile.dmi' : null

/datum/core_hooks/smoke/limb_active_quarters()
	return smoke_active_quarters

/datum/core_hooks/smoke/limb_tracks_watched()
	return smoke_tracks_watched

/datum/core_hooks/smoke/limb_state(mob/smoke_dancer/M)
	var/datum/limb_state/S = new
	S.body = M.icon
	var/image/shirt = image('smoke_tile.dmi')
	shirt.color = M.dyed
	S.worn = list(shirt)
	if (M.hat_colour)
		var/image/hat = image('smoke_tile.dmi')
		hat.color = M.hat_colour
		S.head = list(hat)
	if (M.hold_item)
		S.r_held = list(image(M.held_icon || 'smoke_tile.dmi'))
	if (M.has_filter)
		S.filters = filter(type = "blur", size = 1)
	return S

/obj/effect/limb_rig/smoke
	var/hidden = FALSE
	var/list/cut_events = null
	var/list/recorded_tracks = null

/obj/effect/limb_rig/smoke/watched()
	return !hidden

/mob/smoke_dancer
	var/at_ease = FALSE

/obj/effect/limb_rig/smoke/breathes()
	var/mob/smoke_dancer/M = owner
	return M?.at_ease

/// Falls of every kind: they end as they are left, on the ground, and no joint goes farther than it can.
/proc/smoke_falls()
	var/list/names = list()
	var/wrong = null
	for (var/i = 1 to 600)
		var/datum/limb_fall/F = new
		F.facing = pick(NORTH, SOUTH, EAST, WEST)
		F.kind = pick(null, "shot", "cut", "blunt", "thrown", "blast", "ram", "drop")
		F.blow = F.kind ? rand(0, 359) : null
		F.force = F.kind ? limb_fall_roll(0.3, 3) : 0
		F.part = pick(null, "head", "chest", "belly", "r_arm", "l_arm", "r_leg", "l_leg")
		F.moving = prob(50) ? rand(0, 359) : null
		F.speed = isnull(F.moving) ? 0 : pick(0.5, 1, 2)
		F.downhill = prob(40) ? rand(0, 359) : null
		F.grade = isnull(F.downhill) ? 0 : limb_fall_roll(0.2, 4)
		F.blocked = prob(30) ? list("0" = TRUE, "90" = TRUE) : null
		F.low = pick(0, 0, 0, 1, 2)
		if (prob(10))
			F.lie_as(NORTH, -90)
		F.plan()
		names[F.name] = TRUE
		var/list/P = F.rest
		var/sits = F.name == "slumped" && F.low < 3
		if (!sits && (abs(F.angle) < 35 || abs(F.angle) > 145))
			wrong = "[F.name] lies turned [F.angle]"
		if (sqrt(F.x * F.x + F.y * F.y) > 14.8)
			wrong = "[F.name] ends [F.x], [F.y] away"
		for (var/s in list("r", "l"))
			if (P["[s]_arm"] < -40 || P["[s]_arm"] > 175 || abs(P["[s]_elbow"]) > 125 || P["[s]_leg"] < -20 || P["[s]_leg"] > 110 || P["[s]_knee"] > 8 || P["[s]_knee"] < -130)
				wrong = "[F.name] bends a joint too far: [F.written()]"
		var/list/keys = F.fall_keys()
		if (!smoke_same_matrix(keys[keys.len][1], F.rest_matrix()))
			wrong = "[F.name] doesn't end where it lies"
		var/list/move = F.moves[F.moves.len]
		if (move[3] != F.rest || F.turn_after >= F.moves.len || F.time() > 30 || F.moving_time() > 30)
			wrong = "[F.name] takes [F.time()] and [F.moving_time()]"
		var/list/read = limb_fall_read(F.written())
		if (!read || read[1] != F.shown || abs(read[2] - F.angle) > 0.5 || (read[5]["r_arm"] || 0) != (P["r_arm"] || 0))
			wrong = "[F.name] is read back otherwise: [F.written()]"
	smoke_check(!wrong && names.len == 10, "falls of ten kinds end on the ground as they are left[wrong ? ": [wrong]" : ""] ([names.len] kinds)")
	// Whoever sits stays up only against something, and not when they are struck hard.
	wrong = null
	for (var/i = 1 to 40)
		var/datum/limb_fall/F = new
		F.facing = EAST
		F.low = 2
		F.blocked = i % 2 ? list("270" = TRUE) : null
		if (i > 20)
			F.kind = i % 4 > 1 ? "blast" : "shot"
			F.force = 2
			F.blow = 90
		F.plan()
		if ((F.name == "slumped") != (i <= 20 && i % 2))
			wrong = "[F.name] at [i]"
	smoke_check(!wrong, "somebody who sits sinks over, leans or is thrown[wrong ? ": [wrong]" : ""]")
	var/mob/smoke_dancer/dead = new(locate(2, 3, 1))
	dead.dir = SOUTH
	var/datum/limb_state/state = core_hooks().limb_state(dead)
	var/list/pictures = null
	for (var/i = 1 to 60)
		pictures = dead.limbs_laid(list("r_arm" = 90), NORTH, state)
		if (pictures)
			break
		sleep(1)
	sleep(5)
	smoke_check(length(pictures) >= 10 && isnull(dead.limb_rig) && dead.alpha == 255 && !length(dead.vis_contents), "a pose is drawn as still pictures without a rig ([length(pictures)])")
	qdel(dead)

/// Whoever stands about breathes, until something else moves the limbs.
/proc/smoke_breath()
	var/mob/smoke_dancer/idler = new(locate(2, 3, 1))
	idler.dir = SOUTH
	smoke_check(!idler.limbs_breathe() && isnull(idler.limb_rig), "nobody breathes whose game doesn't say so")
	idler.at_ease = TRUE
	smoke_check(idler.limbs_breathe() && idler.limb_rig.breathing && idler.limb_rig.mode == LIMBS_IDLE, "whoever stands about breathes")
	smoke_check(!idler.alpha && limbs_own_alpha(idler) == 255 && limbs_own_alpha(image(null)) == 255, "and is as solid as before to whoever asks")
	var/obj/effect/limb_rig/rig = idler.limb_rig
	var/datum/limb_joints/J = rig.joints
	var/list/still = list("r_thigh", "l_thigh", "r_shin", "l_shin", "r_skirt", "l_skirt")
	for (var/way in list(NORTH, EAST, SOUTH, WEST))
		rig.face_all(way)
		var/list/full = rig.pose_matrices(limb_breath_poses()[limb_breath_levels().Find(1)])
		for (var/joint in still)
			if (full[joint] && !smoke_same_matrix(full[joint], matrix()))
				smoke_check(FALSE, "[joint] stays where it is in a breath")
		var/list/waist = limb_put(full["torso"], J.middle, J.waist_y)
		var/list/shoulder = limb_put(full["torso"], J.middle, J.shoulder_y)
		var/list/arm = limb_put(full["r_upper"], J.hand_x("r", way), J.shoulder_y)
		var/list/neck = limb_put(full["head"], J.middle, J.neck_y)
		smoke_check(abs(waist[2] - J.waist_y) < 0.01 && shoulder[2] - J.shoulder_y > 0.5 && abs(shoulder[2] - J.shoulder_y - (arm[2] - J.shoulder_y)) < 0.01 && neck[2] - J.neck_y > 0.5, "a breath lifts the shoulders, the arms and the head from the waist up (facing [way]: [shoulder[2] - J.shoulder_y], [arm[2] - J.shoulder_y], [neck[2] - J.neck_y])")
	rig.breath_start = world.time + 5
	idler.dir = NORTH
	idler.limbs_turned()
	smoke_check(rig.breath_phase() == 0 && rig.loop_running && rig.facing == NORTH, "whoever turns while the chest still fills for the first round goes on from its first key")
	rig.breath_start = world.time
	idler.dir = EAST
	idler.limbs_turned()
	sleep(20)
	var/obj/effect/limb_rig/turned = rig.seen_from(90)
	smoke_check(rig.breathing && rig.loop_running && rig.facing == EAST && turned.breathing && turned.loop_running && !(rig.appearance_flags & KEEP_TOGETHER) == rig.cut_up, "a breath goes round and round, from every side")
	smoke_check(idler.limbs_moved("walk", 32, 0, 3) && rig.mode == LIMBS_GAIT && !rig.breathing && !turned.breathing && (rig.appearance_flags & KEEP_TOGETHER), "a step ends it")
	sleep(20)
	smoke_check(idler.limb_rig == rig && rig.breathing, "and whoever stops walking breathes again")
	idler.at_ease = FALSE
	sleep(4)
	smoke_check(QDELETED(rig) && isnull(idler.limb_rig) && idler.alpha == 255, "the limbs go once nobody should be seen to breathe")
	idler.at_ease = TRUE
	idler.limbs_breathe()
	idler.alpha = 90
	sleep(25)
	smoke_check(isnull(idler.limb_rig) || idler.limb_rig.kept_alpha == 90, "a body made faint while it breathes stays as faint")
	var/list/paces = list()
	var/list/crowd = list()
	for (var/i = 1 to 12)
		var/mob/smoke_dancer/one = new(locate(2, 3, 1))
		one.at_ease = TRUE
		one.limbs_breathe()
		paces["[one.limb_rig.breath_round]"] = TRUE
		crowd += one
	smoke_check(paces.len > 1, "a crowd doesn't breathe in step")
	crowd += idler
	for (var/mob/one in crowd)
		qdel(one)

/obj/effect/limb_rig/smoke/on_cut_state_changed(is_cut)
	LAZYADD(cut_events, is_cut)

/obj/effect/limb_rig/smoke/on_track_played(part, list/track, time, kind)
	LAZYADD(recorded_tracks, part)

/datum/core_hooks/smoke/limb_rig_type(mob/M)
	return istype(M, /mob/smoke_dancer/worker) ? /obj/effect/limb_rig/person : /obj/effect/limb_rig/smoke

/mob/smoke_dancer/worker

/datum/limb_routine/smoke
	hands_free = TRUE
	var/list/cues = list()
	var/left = 0
	var/stop_after = 2

/datum/limb_routine/smoke/round_for(obj/effect/limb_rig/R)
	return list(list(1, "in", EAST, limb_pose(ra = 90, rl = 30, rk = -60), "hit"), list(1, "out", 0, null))

/datum/limb_routine/smoke/can_go_on(obj/effect/limb_rig/R)
	return cues.len < stop_after

/datum/limb_routine/smoke/on_cue(obj/effect/limb_rig/R, cue)
	cues += cue

/datum/limb_routine/smoke/left_by(obj/effect/limb_rig/R)
	left++

/// TRUE when two transforms are the same but for rounding.
/proc/smoke_same_matrix(matrix/A, matrix/B)
	return A && B && (abs(A.a - B.a) + abs(A.b - B.b) + abs(A.c - B.c) + abs(A.d - B.d) + abs(A.e - B.e) + abs(A.f - B.f) < 0.01)

var/global/smoke_failed = FALSE

/// Stands in for a client where a test only needs its list of images.
/datum/smoke_picture_owner
	var/list/images = null
	var/list/screen = null
	var/atom/eye = null
	var/mob/mob = null
	var/view_squash = 1

/proc/smoke_check(condition, message)
	if (!condition && !smoke_failed)
		smoke_failed = TRUE
		text2file("FAIL: [message]\n", "smoke_result.txt")

/world/Error(exception/e, datum/e_src)
	smoke_check(FALSE, "runtime [e] on [e.file]:[e.line]")

/world/New()
	..()
	spawn(0)
		smoke_run()
		smoke_p3_radio_voice()
		if (!smoke_failed)
			text2file("PASS\n", "smoke_result.txt")
		del(world)

/proc/smoke_p3_radio_voice()
	// 1. Unified frequency pub-sub registry (frequency_bus.dm).
	var/datum/frequency_bus/bus = frequency_bus()
	bus.clear()
	var/obj/smoke_item/r1 = new(locate(1, 1, 1))
	var/obj/smoke_item/r2 = new(locate(2, 1, 1))
	var/obj/smoke_item/rm = new(locate(3, 1, 1))
	smoke_check(bus.subscribe(150, r1) && bus.subscribe("150", r2) && bus.subscribe_multi(rm), "frequency_bus subscribes numeric, text, and multi-freq receivers")
	smoke_check(bus.subscribe(150, rm), "frequency_bus allows receiver on both specific freq and multi set")
	var/list/subs = bus.subscribers(150)
	smoke_check(subs.len == 3 && (r1 in subs) && (r2 in subs) && (rm in subs), "frequency_bus deduplicates multi-freq subscriber present on specific freq")
	smoke_check(bus.unsubscribe(150, r1) && bus.subscribers(150).len == 2, "frequency_bus unsubscribes specific receiver cleanly")
	qdel(r2)
	var/list/pruned = bus.subscribers(150)
	smoke_check(pruned.len == 1 && pruned[1] == rm && bus.subscriber_count(150) == 1, "frequency_bus lazily prunes QDELETED receivers on read")
	qdel(rm)
	smoke_check(!bus.subscribers(150).len && bus.frequency_count() == 0 && bus.subscriber_count() == 0, "frequency_bus drops empty freq buckets and prunes QDELETED multi receivers")
	qdel(r1)
	bus.clear()

	// 2. Clientless session attachment on discord_voice (discord_voice.dm).
	var/datum/discord_voice/dv = new
	var/mob/smoke_traveller/vm = new(locate(2, 2, 1))
	var/vkey = "session_test_key_0123456789abcdef01234567"
	smoke_check(dv.attach_session("watch-1", vkey, "aliceweb", "\ref[vm]", TRUE), "discord_voice attach_session links clientless mob by session id")
	smoke_check(dv.session_key_of("watch-1") == vkey && dv.virtual_eligible(vkey), "discord_voice session_key_of and virtual_eligible reflect active session")
	smoke_check(dv.set_session_holding("watch-1", "talk", TRUE), "discord_voice set_session_holding updates PTT state")
	smoke_check(dv.detach_session("watch-1") && !dv.session_key_of("watch-1") && !dv.virtual_eligible(vkey), "discord_voice detach_session cleans up session and virtual state")
	smoke_check(!dv.attach_session("bad", "short", "aliceweb", vm, TRUE), "discord_voice attach_session rejects malformed voice keys")
	qdel(vm)
	qdel(dv)

	// 3. push_window_call & radio_music lease in discord_activity (discord_activity.dm).
	var/datum/discord_activity/da = new
	var/datum/discord_watch/dw = da.new_watch()
	var/mob/smoke_traveller/wm = new(locate(1, 2, 1))
	dw.set_target(wm)
	dw.playing = TRUE
	smoke_check(da.push_window_call(dw, "radarscope1", "upd", list("c" = list())), "discord_activity push_window_call queues call for iframe window")
	smoke_check(dw.set_radio_music(list("file" = "track_1.mp3", "started" = 10, "volume" = 80)), "discord_watch set_radio_music records active lease")
	var/list/news = da.build_play_news(dw, wm)
	smoke_check(islist(news) && islist(news["calls"]) && islist(news["calls"]["radarscope1"]) && news["calls"]["radarscope1"][1][1] == "upd", "build_play_news emits queued window calls under play.calls")
	smoke_check(islist(news["radio_music"]) && news["radio_music"]["file"] == "track_1.mp3" && news["radio_music"]["volume"] == 80, "build_play_news emits active radio_music lease")
	smoke_check(isnull(da.build_play_news(dw, wm)), "build_play_news stays quiet after draining window calls and unchanged lease")
	dw.set_radio_music(null)
	var/list/news2 = da.build_play_news(dw, wm)
	smoke_check(islist(news2) && !("radio_music" in news2) && !("calls" in news2), "build_play_news clears radio_music when lease stops")
	qdel(wm)
	qdel(dw)
	qdel(da)

/// Resting on the ground: down, over to another way of it, with busy arms, and up again.
/proc/smoke_floor()
	var/mob/smoke_dancer/worker/worker = new(locate(2, 2, 1))
	var/obj/effect/limb_rig/person/hands = worker.limbs()
	var/list/odd_rest = list()
	for (var/name in limb_floor_ways() + list("squat", "hand down", "one knee"))
		for (var/way in list(NORTH, SOUTH, EAST, WEST))
			var/list/low_pose = limb_floor_pose(name, way, hands.joints)
			if (!length(low_pose) || low_pose != limb_floor_pose(name, way, hands.joints))
				odd_rest |= name
			for (var/k in low_pose)
				if (!(k in limb_pose_numbers()))
					odd_rest |= "[name] [k]"
	smoke_check(!odd_rest.len, "each way to rest on the ground has a pose for every side ([odd_rest.Join(", ")])")
	for (var/from in limb_floor_ways() + list(null))
		for (var/goal in limb_floor_ways() + list(null))
			if (from || goal)
				var/list/route = limb_floor_route(from, goal)
				var/list/last = route[route.len]
				if (last[3] != goal)
					odd_rest |= "[from] to [goal]"
	smoke_check(!odd_rest.len, "there is a way from each to each ([odd_rest.Join(", ")])")
	smoke_check(limb_floor_pose("legs out", EAST, hands.joints)["lean"] == -limb_floor_pose("legs out", WEST, hands.joints)["lean"], "resting to the left mirrors resting to the right")
	hands.settle_down("no such way")
	smoke_check(!hands.low, "an unknown way to rest does nothing")
	hands.settle_down("cross-legged")
	smoke_check(hands.low == "cross-legged" && hands.mode == LIMBS_SITTING && length(hands.filters) == 1, "somebody goes down on the ground")
	sleep(12)
	smoke_check(hands.pose == hands.seat_pose && hands.pose_matrices(hands.pose)["torso"].f < -6, "and sits there")
	smoke_check(hands.act("eat") || hands.act("slash"), "the arms are free")
	sleep(2)
	smoke_check(hands.pose["r_leg"] == hands.seat_pose["r_leg"], "the legs stay as they are meanwhile")
	var/sewing = hands.work("sew", null)
	worker.dir = EAST
	sleep(12)
	smoke_check(hands.mode == LIMBS_WORKING && hands.facing == EAST && hands.pose["r_leg"] == limb_floor_pose("cross-legged", EAST, hands.joints)["r_leg"], "whoever turns at work on the ground sits the other way")
	hands.work_ended(sewing)
	sleep(5)
	hands.settle_down("on the back")
	sleep(30)
	smoke_check(hands.low == "on the back" && hands.pose["spin"], "they lie down")
	var/obj/effect/limb_rig/beside = hands.seen_from(90)
	smoke_check(beside != hands && beside.low && beside.pose == limb_floor_pose("on the back", turn(hands.facing, 90), hands.joints, hands.hands_full()), "a player whose map is turned sees them lie from another side")
	hands.get_up()
	smoke_check(!hands.low && hands.on_ground, "they get up")
	sleep(30)
	smoke_check(QDELETED(hands) && isnull(worker.limb_rig), "and stand")
	hands = worker.limbs()
	hands.settle_down("kneeling")
	sleep(8)
	var/obj/smoke_item/pipe = new(worker)
	pipe.icon = 'smoke_tile.dmi'
	hands.perform(new /datum/limb_routine/tune("pipe", pipe, 45), 2)
	sleep(3)
	smoke_check(hands.low == "kneeling" && hands.mode == LIMBS_ROUTINE && hands.pose["l_leg"] == hands.seat_pose["l_leg"] && hands.pose["l_arm"] != hands.seat_pose["l_arm"], "music is played on the ground")
	qdel(pipe)
	sleep(12)
	smoke_check(hands.low == "kneeling" && hands.mode == LIMBS_SITTING && hands.pose == hands.seat_pose, "and they stay there after")
	hands.leave_floor()
	hands.rest(0)
	smoke_check(!hands.low && !hands.on_ground && !length(hands.filters), "whoever jumps up is off the ground at once")
	sleep(8)
	hands = worker.limbs()
	qdel(worker)
	smoke_check(QDELETED(hands), "and the limbs go with whoever goes")

/datum/limb_joints/smoke_short
	waist_y = -6.5
	hip_y = -8.5
	knee_y = -12

/// Returns what is wrong with a gait made of steps at a speed in pixels per tenth of a second, or null. round_time stands in for the round the game works out.
/proc/smoke_step_fault(obj/effect/limb_rig/R, gait, speed, round_time)
	var/datum/limb_joints/J = R.joints
	var/list/step = limb_step_size(gait)
	var/leg = J.hip_y - J.foot_y
	var/down = limb_step_keys(step, speed, leg)
	var/length = round_time || limb_step_round(step, speed, leg, down)
	// A bad leg lands a key late and is down two keys less.
	var/bad = step["bad"] && copytext(gait, -2) != " l"
	var/lands = bad ? 3 : 2
	var/stays = bad ? down - 2 : down
	var/shoe = sqrt(leg / 11)
	var/list/keys = list()
	var/list/poses = list()
	R.gait_down = down
	for (var/i = 0 to LIMB_KEYS)
		var/list/P = R.gait_pose(gait, i * 360 / LIMB_KEYS)
		poses += list(P)
		keys += list(R.work_out_pose(P))
		if (P["r_leg"] < -32 || P["r_leg"] > 100 || P["r_knee"] < -135 || P["r_knee"] > 0 || abs(P["r_arm"]) > 70 || P["r_elbow"] < 0 || P["r_elbow"] > 125)
			return "a joint past its limit at key [i] ([P["r_leg"]], [P["r_knee"]], [P["r_arm"]], [P["r_elbow"]])"
		if (P["r_short"] < -0.15 * leg)
			return "a leg stretched too far at key [i]"
		if (i > 0)
			var/list/before = poses[i]
			if (abs(P["r_leg"] - before["r_leg"]) > 50 || abs(P["r_knee"] - before["r_knee"]) > 65 || abs(P["r_arm"] - before["r_arm"]) > 40)
				return "a joint that snaps at key [i]"
	var/list/first = keys[1]
	for (var/joint in first)
		if (!smoke_same_matrix(first[joint], keys[LIMB_KEYS + 1][joint]))
			return "a round that does not close at the [joint]"
	// Between two keys the pieces go evenly. Whichever end of the shoe is on the ground stays where it is while the body goes on.
	var/list/least = list(null, null)
	var/list/most = list(null, null)
	for (var/tenth = 0 to stays * 10)
		var/at = lands + tenth / 10
		var/key = round(at)
		var/list/one = keys[key % LIMB_KEYS + 1]
		var/list/two = keys[(key + 1) % LIMB_KEYS + 1]
		var/matrix/lowered = one["body"] // sneaking and hauling, the whole body is lower
		var/matrix/A = one["r_shin"]
		var/matrix/B = two["r_shin"]
		var/share = at - key
		var/low = null
		for (var/end = 1 to 2)
			var/x = -J.hip_back + (end == 1 ? -2 : 4) * shoe
			var/px = (A.a * x + A.b * J.foot_y + A.c) * (1 - share) + (B.a * x + B.b * J.foot_y + B.c) * share + speed * length * tenth / 10 / LIMB_KEYS
			var/py = (A.d * x + A.e * J.foot_y + A.f) * (1 - share) + (B.d * x + B.e * J.foot_y + B.f) * share - J.foot_y + lowered.f
			low = isnull(low) ? py : min(low, py)
			if (py < 0.35)
				least[end] = isnull(least[end]) ? px : min(least[end], px)
				most[end] = isnull(most[end]) ? px : max(most[end], px)
		if (abs(low) > 1.2)
			return "a foot [round(low, 0.1)] pixels off the ground at key [at]"
	for (var/end = 1 to 2)
		if (most[end] - least[end] > 0.75)
			return "a foot that slides [round(most[end] - least[end], 0.1)] pixels"

/// Returns what is wrong with the arms of a pose seen from the front or from behind, or null. side is the pose of the same moment side on.
/proc/smoke_arms_fault(obj/effect/limb_rig/R, facing, list/P, list/side)
	R.facing = facing
	var/behind = facing == NORTH
	var/datum/limb_joints/J = R.joints
	var/list/pieces = R.work_out_pose(P)
	for (var/s in list("r", "l"))
		// From behind an elbow can be bent less, so that no scrap of the hand shows over the shoulder.
		if (abs(P["[s]_ahead"] - side["[s]_arm"]) > 0.01 || P["[s]_bend"] > side["[s]_elbow"] + 0.01 || (!behind && P["[s]_bend"] < side["[s]_elbow"] - 0.01))
			return "the [s] arm is another than side on"
		if (P["[s]_bend"] < 0 || P["[s]_bend"] > 125)
			return "the [s] elbow bends past its limit"
		// The way the forearm points: up the screen, and out from the body.
		var/matrix/M = pieces["[s]_fore"]
		var/up = -M.e
		var/out = -M.b * ((s == "r") == (facing == SOUTH) ? -1 : 1)
		var/raised = P["[s]_ahead"] + P["[s]_bend"]
		if (raised > 115 ? up < (behind ? -0.2 : 0) : (raised < 65 && up > 0))
			return "the [s] forearm points the wrong way up"
		if (behind && !P["r_aim"])
			var/hand_up = M.e * ((J.hand_y + J.fist_y) / 2 - J.elbow_y)
			var/matrix/upper = pieces["[s]_upper"]
			var/over = hand_up + upper.e * (J.elbow_y - J.shoulder_y)
			if (hand_up > 0.6 && over > -1.8 && over < 1.2 && out < 0.3)
				return "a scrap of the [s] hand shows over the shoulder"
		if (P["[s]_bend"] > 45 && abs(P["[s]_arm"]) < 10 && out > 0.05)
			return "the [s] forearm folds outwards"
	return null

/// Returns what is wrong with a movement seen from one side, or null: an elbow bent backwards or drawn flat, a foot that slides, or a left hand off what both hands hold.
/proc/smoke_move_fault(obj/effect/limb_rig/R, act, facing)
	R.facing = facing
	var/datum/limb_joints/J = R.joints
	var/side = facing & (EAST | WEST)
	var/list/from = limb_pose()
	var/list/feet = null
	var/list/slid = list("r" = 0, "l" = 0)
	for (var/list/move in limb_act_moves(act, facing, FALSE) + list(list(2, "ease", limb_pose())))
		var/list/P = move[3]
		for (var/s in list("r", "l"))
			var/arm = P["[s]_arm"]
			var/elbow = P["[s]_elbow"]
			if (side ? (elbow > 150 || (elbow < -15 && arm > -60)) : (P["[s]_ahead"] || P["[s]_bend"]) ? (P["[s]_bend"] < -15 || P["[s]_bend"] > 160) : abs(elbow) > 45)
				return "an elbow bent the wrong way"
		if (findtext(act, " both") && P["r_aim"])
			// The left fist is on the line of what the right one points.
			var/list/at = R.work_out_pose(P)
			var/list/fists = list()
			for (var/s in list("r", "l"))
				var/matrix/M = at["[s]_fore"]
				var/x = J.hand_x(s, facing)
				fists += M.a * x + M.b * J.fist_y + M.c
				fists += M.d * x + M.e * J.fist_y + M.f
			var/angle = P["r_angle"]
			var/dx = side ? cos(angle) : (facing == SOUTH ? -1 : 1) * sin(angle)
			var/dy = side ? sin(angle) : (facing == SOUTH ? -1 : 1) * cos(angle)
			var/off = abs((fists[3] - fists[1]) * dy - (fists[4] - fists[2]) * dx)
			if (off > 3.5)
				return "the left hand [round(off, 0.1)] pixels off the handle"
		slid["r"] = 0
		slid["l"] = 0
		for (var/list/stage in R.move_stages(from, P, move[2], limb_move_steps(from, P, move[2])))
			var/list/now = list()
			for (var/s in list("r", "l"))
				var/matrix/M = stage["[s]_shin"]
				var/x = side ? -J.hip_back : ((s == "r") == (facing == SOUTH) ? -1 : 1) * J.hip_out
				now["[s]"] = list(M.a * x + M.b * J.foot_y + M.c, M.d * x + M.e * J.foot_y + M.f)
				if (feet && feet[s][2] < J.foot_y + 0.4 && now[s][2] < J.foot_y + 0.4)
					slid[s] += abs(now[s][1] - feet[s][1])
					if (slid[s] > 2.1)
						return "a foot that slides [round(slid[s], 0.1)] pixels"
			feet = now
		from = P

/// Steps with feet that stay where they land, and blows that go through the body joint by joint.
/proc/smoke_steps()
	var/mob/smoke_dancer/worker/walker = new(locate(2, 2, 1))
	var/obj/effect/limb_rig/person/R = walker.limbs()
	R.facing = EAST
	var/list/odd = list()
	var/datum/limb_joints/tall = R.joints
	for (var/type in list(/datum/limb_joints, /datum/limb_joints/smoke_short))
		R.joints = new type
		var/list/paces = list("walk" = list(4, 8, 11.2), "jog" = list(8, 10.7, 17.3), "sprint" = list(16, 23.4),
			"sneak" = list(4, 8), "stroll" = list(8), "wade" = list(4), "haul" = list(5), "tow" = list(8), "limp" = list(5), "limp l" = list(5))
		for (var/gait in paces)
			for (var/speed in paces[gait])
				var/fault = smoke_step_fault(R, gait, speed)
				if (fault)
					odd += "[gait] at [speed]: [fault]"
	R.joints = tall
	R.gait_down = 0
	smoke_check(!odd.len, "feet stay where they land, and joints within their limits ([odd.Join("; ")])")
	smoke_check(findtext(smoke_step_fault(R, "walk", 11.2, 5), "slides"), "a round too slow for the ground is found out")
	smoke_check(limb_step_keys(limb_step_size("walk"), 5, 11) > limb_step_keys(limb_step_size("walk"), 11.2, 11) && limb_step_keys(limb_step_size("walk"), 11.2, 11) > limb_step_keys(limb_step_size("sprint"), 23.4, 11), "the faster, the shorter a foot is down")
	// From the front and from behind, an elbow bends as it does side on.
	odd = list()
	for (var/facing in list(SOUTH, NORTH))
		for (var/gait in list("walk", "jog", "sprint", "sneak"))
			for (var/i = 0 to LIMB_KEYS - 1)
				var/fault = smoke_arms_fault(R, facing, limb_step_pose(gait, i * 360 / LIMB_KEYS, facing, 3, tall), limb_step_pose(gait, i * 360 / LIMB_KEYS, EAST, 3, tall))
				if (fault)
					odd |= "[gait]: [fault]"
		for (var/act in list("jab", "slash"))
			var/list/moves = limb_act_moves(act, facing, FALSE)
			for (var/i = 1 to moves.len)
				var/fault = smoke_arms_fault(R, facing, moves[i][3], limb_act_moves(act, EAST, FALSE)[i][3])
				if (fault)
					odd |= "[act]: [fault]"
	smoke_check(!odd.len, "elbows bend the same way from every side ([odd.Join("; ")])")
	// Hands put on a thing ahead are as far from the middle as it is wide.
	odd = list()
	var/list/pushing = limb_pose(ra = 62, re = 30, la = 74, le = 12)
	for (var/facing in list(SOUTH, NORTH))
		R.facing = facing
		for (var/apart in list(0, 3, 5.5))
			var/list/pieces = R.work_out_pose(limb_hands_apart(limb_pose(), pushing, apart, apart, facing == NORTH))
			for (var/s in list("r", "l"))
				var/matrix/M = pieces["[s]_fore"]
				var/across = M.a * R.joints.hand_x(s, facing) + M.b * R.joints.fist_y + M.c
				if (abs(across * ((s == "r") == (facing == SOUTH) ? -1 : 1) - apart) > 1.2)
					odd += "[s] at [round(across, 0.1)] for [apart]"
				var/over = M.d * R.joints.hand_x(s, facing) + M.e * R.joints.fist_y + M.f - R.joints.shoulder_y
				if (facing == NORTH && over > 0)
					odd += "[s] [round(over, 0.1)] over the shoulder"
	smoke_check(!odd.len, "hands go to the sides of what they hold ([odd.Join("; ")])")
	// The trunk rolls over the feet, and the head stays level.
	odd = list()
	for (var/facing in list(SOUTH, NORTH))
		for (var/gait in list("walk", "jog", "sprint", "sneak", "wade", "haul", "tow", "stroll"))
			for (var/i = 0 to LIMB_KEYS - 1)
				var/list/P = limb_way_pose(gait, i * 360 / LIMB_KEYS, facing, null, limb_step_pose(gait, i * 360 / LIMB_KEYS, facing, 3, tall))
				if (abs(P["lean"] + P["head"]) > 0.5)
					odd |= "[gait]"
	smoke_check(!odd.len, "the head stays level in every walk seen from the front and from behind ([odd.Join(", ")])")
	// Whatever the hem, no ground shows between it and the leg that comes out under it.
	odd = list()
	for (var/type in list(/datum/limb_joints, /datum/limb_joints/smoke_short))
		var/datum/limb_joints/J = new type
		R.joints = J
		for (var/below = 1 to 5 step 2)
			R.hem = round(16 - J.hip_y) + below
			var/row = 16 - R.hem
			for (var/facing in list(SOUTH, NORTH))
				R.facing = facing
				var/list/poses = list()
				for (var/gait in list("walk", "jog", "sprint"))
					for (var/i = 0 to LIMB_KEYS - 1)
						poses[++poses.len] = limb_step_pose(gait, i * 360 / LIMB_KEYS, facing, 2, J)
				for (var/act in list("jab", "slash"))
					for (var/list/move in limb_act_moves(act, facing, FALSE))
						poses[++poses.len] = move[3]
				for (var/list/P in poses)
					var/list/pieces = R.work_out_pose(P)
					for (var/s in list("r", "l"))
						var/matrix/skirt = pieces["[s]_skirt"]
						var/matrix/leg = pieces["[s]_[row > J.knee_y ? "thigh" : "shin"]"]
						var/x = ((s == "r") == (facing == SOUTH) ? -1 : 1) * J.hip_out
						if (skirt.e * row + skirt.f > leg.d * x + leg.e * row + leg.f + 0.3)
							odd |= "hem at [R.hem]"
	R.hem = 0
	R.joints = tall
	smoke_check(!odd.len, "a leg stays joined to the hem over it ([odd.Join("; ")])")
	var/list/seen = limb_arm_seen(0, 0, 0, 0, TRUE)
	smoke_check(!seen[1] && !seen[2] && seen[3] == 1 && seen[4] == 1, "an arm that hangs looks the same from the front")
	seen = limb_arm_seen(0, 0, 90, 0, TRUE)
	smoke_check(seen[3] < 0.5 && seen[4] < 0.7, "an arm that points at the viewer is drawn short")
	R.facing = EAST
	var/obj/effect/limb_rig/beside = R.seen_from(90)
	walker.dir = EAST
	walker.limbs_moved("walk", 32, 0, 2.85)
	smoke_check(R.gait_down == 3 && beside.gait_down == 3 && R.gait_pose("walk", 90)["steady"] == 2, "a walk is made of steps, from every side")
	var/began = R.gait_start
	walker.limbs_moved("walk", 32, 0, 3)
	smoke_check(R.gait_start == began && R.gait_round < 3.7, "a pace that wavers a little goes on")
	walker.limbs_moved("sprint", 32, 0, 1.37)
	smoke_check(R.gait == "sprint" && beside.gait == "sprint" && beside.gait_down == 2, "another gait is taken up from every side at once")
	walker.limbs_moved("sneak", 32, 0, 6)
	smoke_check(R.gait_down && R.gait_pose("sneak", 90)["steady"] == 2, "sneaking is made of steps too")
	walker.limbs_moved("crawl", 32, 0, 8)
	smoke_check(!R.gait_down && R.gait_pose("crawl", 90)["r_arm"] == 158, "and crawling is not")
	// Every kind of blow and what people do with their hands.
	odd = list()
	for (var/act in list("slash", "chop", "thrust", "stab", "bayonet", "butt", "jab", "kick", "shove", "shield bash", "parry", "great cut", "lunge", "cleave", "smash", "bash", "rap", "flail", "hook",
		"rising cut", "mow", "staff", "overhand", "spike", "crack", "round punch", "slash both", "chop both", "thrust both", "great cut both", "cleave both", "smash both", "bash both", "rap both", "flail both",
		"hook both", "rising cut both", "mow both", "staff both", "spike both", "crack both", "level", "pistol", "bow drawn", "sling", "throw", "wave", "salute", "clap", "point", "hug", "pick up", "eat",
		"open door", "pull lever", "turn wheel", "pump handle", "pull rope", "weave", "spin thread"))
		for (var/facing in list(EAST, SOUTH, NORTH))
			var/fault = smoke_move_fault(R, act, facing)
			if (fault)
				odd |= "[act]: [fault]"
	R.facing = EAST
	smoke_check(!odd.len, "movements keep to what arms and legs can do ([odd.Join("; ")])")
	// In a blow the back foot stays put, and the hips go before the arm, the arm before the elbow and the elbow before the blade.
	for (var/act in list("jab", "slash"))
		for (var/type in list(/datum/limb_joints, /datum/limb_joints/smoke_short))
			var/datum/limb_joints/J = new type
			R.joints = J
			var/list/from = list()
			var/foot = null
			var/slid = 0
			for (var/list/move in limb_act_moves(act, EAST, FALSE))
				for (var/i = 1 to 8)
					var/list/P = (move[2] in list("whip", "follow")) ? limb_pose_whipped(from, move[3], i / 8, move[2]) : limb_pose_between(from, move[3], limb_ease(i / 8, move[2]))
					var/matrix/M = R.work_out_pose(P)["r_shin"]
					var/x = M.a * -J.hip_back + M.b * J.foot_y + M.c
					foot = isnull(foot) ? x : foot
					slid = max(slid, abs(x - foot))
				from = move[3]
			smoke_check(slid < 0.75, "the back foot stays where it is in a [act] ([slid] pixels)")
		R.joints = tall
		var/list/east = limb_act_moves(act, EAST, FALSE)
		var/list/west = limb_act_moves(act, WEST, FALSE)
		for (var/i = 1 to east.len)
			var/matrix/there = R.work_out_pose(east[i][3])["torso"]
			var/matrix/mirrored = R.work_out_pose(west[i][3])["torso"]
			smoke_check(abs(there.c + mirrored.c) < 0.01 && abs(there.b + mirrored.b) < 0.01, "a [act] to the left mirrors one to the right")
	var/list/hanging = limb_pose()
	var/list/raised = limb_point(limb_pose(ra = 100, re = 100, hip = 100), 100)
	raised["twist"] = 100
	var/list/half = limb_pose_whipped(hanging, raised, 0.6, "whip")
	smoke_check(half["twist"] > half["r_arm"] && half["r_arm"] > half["r_elbow"] && half["r_elbow"] > half["r_angle"], "a whip goes from the trunk out to the hand")
	half = limb_pose_whipped(hanging, raised, 0.5, "follow")
	smoke_check(half["twist"] > half["r_arm"] && half["r_arm"] > half["r_elbow"] && half["r_elbow"] > half["r_angle"], "and comes to rest in that order")
	for (var/kind in list("whip", "follow"))
		var/list/end = limb_pose_whipped(hanging, raised, 1, kind)
		smoke_check(end["twist"] == 100 && abs(end["r_arm"] - 100) < 0.01 && abs(end["r_angle"] - 100) < 0.01, "a [kind] ends where it should")
	var/matrix/still = R.work_out_pose(limb_pose())["l_upper"]
	var/matrix/turned = R.work_out_pose(list("twist" = 30))["l_upper"]
	smoke_check(abs(turned.c - still.c - 3) < 0.01, "shoulders turn against the hips")
	smoke_check(limb_pose_other_hand(raised)["twist"] == -100 && limb_pose_mirrored(raised)["twist"] == -100, "and the other way for the other hand")
	qdel(walker)

/proc/smoke_run()
	// Lifecycle and weak references.
	var/obj/smoke_item/I = new(locate(1, 1, 1))
	var/datum/weakref/W = WEAKREF(I)
	smoke_check(W.resolve() == I, "a weak reference resolves to its live target")
	qdel(I)
	smoke_check(QDELETED(I), "qdel marks a datum deleted")
	smoke_check(isnull(W.resolve()), "a deleted datum's weak reference stops resolving")
	smoke_check(isnull(I.loc), "qdel takes a movable off the map")
	var/datum/smoke_pair/one = new
	var/datum/smoke_pair/two = new
	one.other = two
	two.other = one
	qdel(one)
	smoke_check(QDELETED(one) && QDELETED(two) && one.destroyed == 1 && two.destroyed == 1 && one.saw_destroying, "two things that destroy each other are each destroyed once")
	var/datum/smoke_survivor/survivor = new
	qdel(survivor)
	smoke_check(!QDELETED(survivor), "a datum that asks to live is not marked deleted")
	var/obj/smoke_item/box = new(locate(1, 1, 1))
	var/obj/smoke_item/boxed = new(box)
	box.tag = "smoke_box"
	var/box_ref = REF(box)
	qdel(box)
	smoke_check(QDELETED(boxed) && isnull(boxed.loc) && isnull(locate("smoke_box")), "a destroyed container destroys what it held and gives up its tag")
	box = null
	boxed = null
	sleep(1)
	smoke_check(isnull(locate(box_ref)), "BYOND frees a destroyed container")
	var/datum/smoke_suicide/suicide = new
	qdel(suicide)
	smoke_check(isnull(suicide), "a datum its Destroy() deletes natively is not touched again")
	var/datum/smoke_now/now = new
	qdel(now)
	smoke_check(isnull(now), "QDEL_HINT_HARDDEL_NOW deletes at once")
	new /turf/smoke_ground(locate(1, 4, 1))
	qdel(locate(1, 4, 1))
	var/turf/replaced = locate(1, 4, 1)
	smoke_check(replaced && replaced.type == world.turf && !QDELETED(replaced), "a destroyed turf leaves a working one in its place")
	var/obj/smoke_linker/loop = new(locate(1, 1, 1))
	loop.raw = loop
	var/datum/lazy_ref/loop_ref = lazy_ref(loop)
	loop_ref.bind(loop, "raw")
	qdel(loop)
	smoke_check(isnull(loop.raw), "something that points at itself lets go when it is destroyed")

	// Signals.
	var/datum/smoke_bell/bell = new
	var/datum/smoke_ear/ear1 = new
	var/datum/smoke_ear/ear2 = new
	smoke_check(SEND_SIGNAL(bell, "smoke_ring", 1) == 0, "a signal nobody listens to returns nothing")
	ear1.RegisterSignal(bell, "smoke_ring", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	ear2.RegisterSignal(bell, "smoke_ring", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	ear2.RegisterSignal(bell, "smoke_ring", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	ear2.RegisterSignal(bell, "smoke_ring", TYPE_PROC_REF(/datum/smoke_ear, on_ring_double))
	smoke_check(SEND_SIGNAL(bell, "smoke_ring", 3) == 2 && ear1.heard == 3 && ear2.heard == 3, "every listener's handler runs once with the signal's arguments and duplicates without override keep the original")
	var/datum/smoke_ear/deleted_ear = new
	var/datum/smoke_ear/ghost_ear = new
	deleted_ear.RegisterSignal(bell, "smoke_ghost", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	ghost_ear.RegisterSignal(bell, "smoke_ghost", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	del(deleted_ear)
	smoke_check(SEND_SIGNAL(bell, "smoke_ghost", 1) == 2 && ghost_ear.heard == 1 && bell._signal_listeners["smoke_ghost"] == ghost_ear, "a natively deleted listener is skipped and pruned by SEND_SIGNAL")
	qdel(ghost_ear)
	deleted_ear = new
	deleted_ear.RegisterSignal(bell, "smoke_ghost", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	del(deleted_ear)
	smoke_check(bell._send_signal("smoke_ghost", list(bell, 1)) == 0 && !("smoke_ghost" in bell._signal_listeners), "a lone natively deleted listener is pruned by _send_signal")
	var/datum/smoke_ear/bad_ear = new
	bad_ear.RegisterSignal(bell, "smoke_crack", TYPE_PROC_REF(/datum/smoke_ear, on_ring_badly))
	smoke_check(SEND_SIGNAL(bell, "smoke_crack") == 0, "a handler that fails doesn't stop the sender")
	ear2.RegisterSignal(bell, "smoke_crack", TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	smoke_check(SEND_SIGNAL(bell, "smoke_crack", 0) == 2, "a handler that fails doesn't stop the other handlers")
	qdel(bad_ear)
	ear2.UnregisterSignal(bell, "smoke_crack")
	ear1.UnregisterSignal(bell, "smoke_ring")
	SEND_SIGNAL(bell, "smoke_ring", 3)
	smoke_check(ear1.heard == 3 && ear2.heard == 6 && !ear1.is_registered(bell, "smoke_ring"), "an unregistered listener hears nothing more")
	qdel(ear2)
	smoke_check(isnull(bell._signal_listeners) && SEND_SIGNAL(bell, "smoke_ring", 3) == 0, "a destroyed listener is forgotten by what it listened to")

	// Components.
	var/datum/component/smoke_heat/heat = bell.AddComponent(/datum/component/smoke_heat, 5)
	smoke_check(heat && heat.parent == bell && bell.GetComponent(/datum/component/smoke_heat) == heat, "AddComponent attaches a component GetComponent finds")
	smoke_check(SEND_SIGNAL(bell, "smoke_ring", 1) == 4 && heat.heat == 6, "a component handles its parent's signals")
	smoke_check(isnull(bell.AddComponent(/datum/component/smoke_heat, "hot")) && bell.GetComponent(/datum/component/smoke_heat) == heat, "a component that refuses is not attached and the old one stays")
	var/datum/component/smoke_heat/hotter = bell.AddComponent(/datum/component/smoke_heat, 10)
	smoke_check(hotter != heat && QDELETED(heat) && hotter.heat == 16 && bell.GetComponent(/datum/component/smoke_heat) == hotter, "a new component replaces the old one after inheriting from it")
	SEND_SIGNAL(bell, "smoke_ring", 1)
	smoke_check(hotter.heat == 17 && heat.heat == 6, "a replaced component stops handling signals")
	bell.AddComponent(/datum/component/smoke_tag)
	bell.AddComponent(/datum/component/smoke_tag)
	var/list/tags = bell.GetComponents(/datum/component/smoke_tag)
	smoke_check(tags.len == 2, "components that allow duplicates are all kept")
	var/datum/component/smoke_once/once = bell.AddComponent(/datum/component/smoke_once, 2)
	smoke_check(bell.AddComponent(/datum/component/smoke_once, 3) == once && once.times == 5, "a unique component takes a second add's arguments")
	qdel(hotter)
	smoke_check(isnull(bell.GetComponent(/datum/component/smoke_heat)) && isnull(hotter.parent) && SEND_SIGNAL(bell, "smoke_ring", 1) == 0, "a destroyed component leaves its parent and its signals")
	var/datum/smoke_ear/watcher = new
	watcher.RegisterSignal(bell, COMSIG_QDELETING, TYPE_PROC_REF(/datum/smoke_ear, on_qdeleting))
	qdel(bell)
	smoke_check(watcher.saw_delete && QDELETED(once) && QDELETED(tags[1]) && isnull(bell._components) && isnull(watcher._signal_procs), "destroying a parent tells its listeners, destroys its components and forgets every registration")

	// Memory backend.
	var/datum/cache_backend/memory/M = new(5)
	M.set_value("a", 1)
	smoke_check(M.get("a") == 1 && M.count() == 1, "a memory backend keeps a value")
	sleep(6)
	smoke_check(!M.has("a") && M.count() == 0, "a memory entry expires after its time to live")
	var/datum/cache_backend/memory/capped = new(0, 2)
	capped.set_value("a", 1)
	capped.set_value("b", 2)
	capped.get("a")
	capped.set_value("c", 3)
	smoke_check(capped.has("a") && !capped.has("b") && capped.has("c"), "a capped memory backend drops the least recently used entry")

	// Repository with a load hook.
	var/datum/repository/smoke/R = repository("smoke", /datum/repository/smoke)
	smoke_check(repository("smoke") == R, "repository() makes one repository per kind")
	var/datum/smoke_entry/red = new("red-1", "red")
	R.add(red)
	// The default backend is weak, so the test holds its own reference.
	var/datum/smoke_entry/blue = new("blue-1", "blue")
	R.add(blue)
	var/list/reds = R.where("colour", "red")
	smoke_check(R.get("red-1") == red && reds.len == 1 && R.count() == 2, "add, get and where find entries")
	var/datum/smoke_entry/saved = R.fetch("saved-1")
	smoke_check(saved && R.loads == 1 && R.fetch("saved-1") == saved && R.loads == 1, "fetch loads a missing entry once and keeps it")
	smoke_check(R.remove("red-1") && !R.has("red-1"), "remove forgets an entry")

	// Lazy references and the atom repository.
	var/datum/repository/atoms/atoms = atom_repository()
	var/obj/smoke_item/target = new(locate(3, 2, 1))
	var/datum/lazy_ref/link = lazy_ref(target)
	smoke_check(link.resolve() == target && link.state() == LAZY_REF_LOADED, "a lazy reference resolves to its live target")
	smoke_check(link.last_x == 3 && link.last_y == 2, "a lazy reference records where its target was seen")
	smoke_check(atoms.get(link.target_id) == target, "the atom repository finds an object a lazy reference named")
	var/datum/unloaded_store/smoke/store = new
	lazy_ref_store = store
	var/id = link.target_id
	store.kept_id = id
	qdel(target)
	smoke_check(link.state() == LAZY_REF_UNLOADED && atoms.exists(id) && isnull(atoms.get(id)), "an object kept by the unloaded store exists but is not held here")
	store.kept_id = null
	smoke_check(link.state() == LAZY_REF_GONE && !atoms.exists(id), "an object in neither the world nor the store is gone")
	lazy_ref_store = null

	// Lazy fields, weak fields, lazy lists and the save guard.
	var/obj/smoke_linker/linker = new(locate(1, 1, 1))
	var/obj/smoke_item/far = new(locate(4, 4, 1))
	SET_LAZY_ON(linker, partner, far)
	smoke_check(linker.partner == far && linker.partner_ref && linker.partner_ref.names(far) && !issaved(linker.partner) && issaved(linker.partner_ref), "a lazy field reads as the object and saves only its reference")
	smoke_check(length(lazy_fields_of(linker)) == 1 && lazy_fields_of(linker)[1] == "partner", "lazy fields are found by their saved reference")
	var/obj/smoke_linker/restored = new(locate(1, 1, 1))
	restored.partner_ref = lazy_ref(far)
	lazy_ref_note_restored(restored)
	smoke_check(restored.partner == far, "a restored datum binds its lazy fields again")
	qdel(far)
	smoke_check(isnull(linker.partner) && isnull(restored.partner), "a lazy field clears when its target is destroyed")
	var/obj/smoke_item/living_target = new(locate(4, 4, 1))
	var/obj/smoke_linker/temp_owner = new(locate(1, 1, 1))
	SET_LAZY_ON(temp_owner, partner, living_target)
	qdel(temp_owner)
	smoke_check(isnull(living_target._signal_listeners), "destroying a bound owner unregisters its target listener")
	qdel(living_target)
	var/obj/smoke_seated/sitting = new(locate(4, 4, 1))
	var/obj/smoke_seat/seat = new(locate(4, 4, 1))
	SET_LAZY_ON(sitting, seat, seat)
	SET_WEAK_ON(sitting, warm_seat, seat)
	seat.sitter = sitting
	seat.stays = TRUE
	qdel(seat)
	smoke_check(sitting.seat == seat && sitting.warm_seat == seat, "a target that asks to live keeps the fields that point at it")
	seat.stays = FALSE
	qdel(seat)
	smoke_check(sitting.freed == 2 && isnull(sitting.seat) && isnull(sitting.warm_seat), "a target's Destroy() still finds the fields that point at it, and they clear after it")
	qdel(sitting)
	core_hooks_instance = new /datum/core_hooks/smoke_loading
	var/obj/smoke_linker/waiter = new(locate(1, 1, 1))
	var/datum/lazy_ref/late_ref = new
	late_ref.target_id = "w-late-1"
	waiter.partner_ref = late_ref
	lazy_ref_note_restored(waiter)
	var/obj/smoke_item/late = new(locate(2, 2, 1))
	late.persistent_id = "w-late-1"
	lazy_ref_register(late)
	smoke_check(waiter.partner == late, "a lazy field whose target loads later is set when it arrives")
	core_hooks_instance = new /datum/core_hooks
	SET_LAZY_ON(waiter, partner, null)
	smoke_check(isnull(waiter.partner) && isnull(waiter.partner_ref), "setting a lazy field to null clears its reference")
	var/obj/smoke_item/busy_a = new(locate(2, 2, 1))
	var/obj/smoke_item/busy_b = new(locate(2, 2, 1))
	SET_WEAK_ON(linker, user, busy_a)
	SET_WEAK_ON(linker, user, busy_b)
	qdel(busy_a)
	smoke_check(linker.user == busy_b, "a weak field that moved on ignores its old target's destruction")
	qdel(busy_b)
	smoke_check(isnull(linker.user) && !length(linker._weak_fields), "a weak field clears when its target is destroyed")
	var/misspelt_field_failed = FALSE
	try
		linker.set_weak_field("no_such_field", linker)
	catch
		misspelt_field_failed = TRUE
	smoke_check(misspelt_field_failed && !length(linker._weak_fields), "a misspelt weak field is a runtime error and notes nothing")
	var/datum/lazy_list/crowd = new
	var/obj/smoke_item/c1 = new(locate(2, 2, 1))
	var/obj/smoke_item/c2 = new(locate(2, 3, 1))
	smoke_check(crowd.add(c1) && crowd.add(c2) && !crowd.add(c1) && crowd.count() == 2 && crowd.has(c2), "a lazy list adds each thing once")
	qdel(c1)
	smoke_check(crowd.live().len == 1 && crowd.prune() == 1 && crowd.count() == 1 && crowd.remove(c2) && !crowd.count(), "a lazy list skips and prunes destroyed things")
	qdel(c2)
	var/obj/smoke_item/held = new(linker)
	var/obj/smoke_item/outside = new(locate(5, 5, 1))
	var/datum/lazy_ref_report/raw_report = lazy_ref_report()
	raw_report.path = "smoke_raw_refs.json"
	smoke_check(lazy_ref_guard(linker, "raw", held) == held && lazy_ref_guard(linker, "raw", 5) == 5 && !raw_report.entries, "the save guard keeps carried things and plain values")
	var/datum/lazy_ref/guarded = lazy_ref_guard(linker, "raw", outside)
	lazy_ref_guard(linker, "raw", outside)
	smoke_check(istype(guarded) && guarded.names(outside) && raw_report.entries.len == 1 && raw_report.entries["/obj/smoke_linker|raw"]["count"] == 2, "the save guard saves a lazy reference for a raw pointer and reports the field once")
	linker.raw = null
	smoke_check(lazy_ref_guard_restore(linker, "raw", guarded) == outside && linker.raw == outside && lazy_ref_guard_restore(linker, "partner_ref", guarded) == guarded, "the loader binds a guarded field again")
	qdel(outside)
	smoke_check(isnull(linker.raw), "a guarded field clears when its target is destroyed")
	smoke_check(raw_report.flush() && !raw_report.flush() && findtext(file2text("smoke_raw_refs.json"), "\"field\":\"raw\""), "the report is written once per change, without values")
	var/obj/smoke_item/doomed = new(locate(5, 5, 1))
	qdel(doomed)
	smoke_check(isnull(lazy_ref_guard(linker, "raw", doomed)), "a destroyed target saves as nothing")
	var/obj/smoke_item/bound_later = new(locate(5, 6, 1))
	var/obj/smoke_linker/loaded = new(locate(1, 1, 1))
	loaded.raw = lazy_ref(bound_later)
	lazy_ref_guard_restore_fields(loaded, list("raw", "partner_ref", "no_such_field"))
	smoke_check(loaded.raw == bound_later, "the loader binds every guarded field it set")
	// A field converted since the save: the loader set it straight, its reference comes when the load ends.
	core_hooks_instance = new /datum/core_hooks/smoke_loading
	var/obj/smoke_linker/converted = new(locate(1, 1, 1))
	smoke_check(lazy_field_saved_raw(converted, "partner", list("partner")) && !lazy_field_saved_raw(converted, "partner", list("partner", "partner_ref")) && !lazy_field_saved_raw(converted, "raw", list("raw")), "a save from before a field was converted is told apart")
	converted.set_link_field("raw", bound_later)
	converted.partner = bound_later
	lazy_fields_adopt(converted, list("partner"))
	smoke_check(converted.raw == bound_later && isnull(converted.partner_ref), "a converted field waits for the load to end")
	bound_later.persistent_id = "w-converted-1"
	lazy_ref_settle_waiting()
	smoke_check(converted.partner == bound_later && converted.partner_ref?.target_id == "w-converted-1", "a converted field gets its lazy reference when the load ends")
	converted.set_link_field("partner", null)
	smoke_check(isnull(converted.partner) && isnull(converted.partner_ref), "a field set by name goes through its lazy reference")
	qdel(converted)
	qdel(bound_later)
	qdel(loaded)
	var/obj/smoke_item/unnamed = new(locate(3, 3, 1))
	var/obj/smoke_item/twin_a = new(locate(4, 3, 1))
	var/obj/smoke_item/twin_b = new(locate(4, 3, 1))
	var/obj/smoke_linker/old_link = new(locate(1, 1, 1))
	var/obj/smoke_linker/twin_link = new(locate(1, 1, 1))
	var/datum/lazy_ref/old_ref = new
	old_ref.target_id = "w-old-1"
	old_ref.target_type = /obj/smoke_item
	old_ref.last_x = 3
	old_ref.last_y = 3
	old_ref.last_z = 1
	old_link.partner_ref = old_ref
	var/datum/lazy_ref/twin_ref = new
	twin_ref.target_id = "w-old-2"
	twin_ref.target_type = /obj/smoke_item
	twin_ref.last_x = 4
	twin_ref.last_y = 3
	twin_ref.last_z = 1
	twin_link.partner_ref = twin_ref
	lazy_ref_note_restored(old_link)
	lazy_ref_note_restored(twin_link)
	lazy_ref_settle_waiting()
	core_hooks_instance = new /datum/core_hooks
	smoke_check(old_link.partner == unnamed && unnamed.persistent_id == "w-old-1", "a target saved without an id is found again on its last tile")
	smoke_check(isnull(twin_link.partner) && !twin_a.persistent_id && !twin_b.persistent_id, "two candidates on the last tile bind neither")
	core_hooks_instance = new /datum/core_hooks/smoke_loading
	var/obj/smoke_item/contested = new(locate(2, 3, 1))
	var/list/claimers = list()
	for (var/claim_id in list("w-claim-1", "w-claim-2", "w-failed-1"))
		var/obj/smoke_linker/claimer = new(locate(1, 1, 1))
		var/datum/lazy_ref/claim_ref = new
		claim_ref.target_id = claim_id
		claim_ref.target_type = /obj/smoke_item
		claim_ref.last_x = 2
		claim_ref.last_y = 3
		claim_ref.last_z = 1
		claimer.partner_ref = claim_ref
		claimers += claimer
		if (claim_id != "w-failed-1")
			lazy_ref_note_restored(claimer)
	lazy_ref_settle_waiting()
	var/obj/smoke_linker/claim_a = claimers[1]
	var/obj/smoke_linker/claim_b = claimers[2]
	var/obj/smoke_linker/failed_link = claimers[3]
	smoke_check(isnull(claim_a.partner) && isnull(claim_b.partner) && !contested.persistent_id, "one object that two ids would claim binds neither")
	lazy_ref_note_restored(failed_link)
	lazy_ref_settle_waiting(FALSE)
	smoke_check(isnull(failed_link.partner) && !contested.persistent_id, "a failed load does not guess")
	core_hooks_instance = new /datum/core_hooks/smoke_loading
	var/obj/smoke_thing/floor_twin_low = new(locate(4, 1, 1), 0)
	var/obj/smoke_thing/floor_twin_high = new(locate(4, 1, 1), 1)
	var/obj/smoke_floor_linker/floor_link = new(locate(1, 1, 1))
	var/datum/lazy_ref/floor_ref = new
	floor_ref.target_id = "w-floor-1"
	floor_ref.target_type = /obj/smoke_thing
	floor_ref.last_x = 4
	floor_ref.last_y = 1
	floor_ref.last_z = 1
	floor_ref.last_storey = 1
	floor_link.spot_ref = floor_ref
	lazy_ref_note_restored(floor_link)
	lazy_ref_settle_waiting()
	smoke_check(floor_link.spot == floor_twin_high && !floor_twin_low.persistent_id, "a target is found again only on the storey it was last seen on")
	core_hooks_instance = new /datum/core_hooks
	var/obj/smoke_item/shell_target = new(locate(2, 2, 1))
	shell_target.persistent_id = "w-shell-1"
	lazy_ref_register(shell_target)
	var/obj/smoke_linker/shell_owner = new(locate(1, 1, 1))
	var/datum/lazy_ref/shell = new
	shell.bind(shell_owner, "partner")
	shell.target_id = "w-shell-1"
	lazy_ref_note_restored(shell)
	smoke_check(shell_owner.partner == shell_target, "a reference bound as an empty shell binds again once its id arrives")
	for (var/obj/smoke_linker/claimer in claimers)
		qdel(claimer)
	qdel(contested)
	qdel(shell_owner)
	qdel(shell_target)
	qdel(old_link)
	qdel(twin_link)
	qdel(unnamed)
	qdel(twin_a)
	qdel(twin_b)
	qdel(held)
	qdel(linker)
	qdel(restored)
	qdel(waiter)
	qdel(late)
	lazy_ref_report_instance = null

	// Region directory.
	var/datum/region_directory/smoke/D = new
	smoke_check(region_id_valid("north-1") && !region_id_valid("North") && region_address_valid("example.org:1714") && !region_address_valid("http://x:1") && region_address_port("10.0.0.2:4000") == 4000, "region ids and addresses validate")
	var/list/settings = list("group" = "earth", "region" = "north", "doorman" = "127.0.0.1:9000", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000"),
		list("id" = "south", "name" = "South", "kind" = "SURFACE", "address" = "play.example.org:2001"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "far.example.org:3000")))
	smoke_check(D.configure(settings) && D.enabled && D.mainland == "north" && D.start_region == "north" && D.order.len == 2, "a valid group configures")
	smoke_check(D.peer_address(D.peers["south"]) == "127.0.0.1:2001" && D.peer_address(D.peers["moon"]) == "far.example.org:3000", "a peer on this world's host is reached over loopback")
	smoke_check(D.record("south", json_encode(list("group" = "earth", "region" = "south", "players" = 4)), 10) && D.peers["south"]["state"] == "UP" && D.peers["south"]["players"] == 4, "a peer answering as itself reads as up")
	smoke_check(!D.record("moon", list("group" = "other", "region" = "moon"), 10) && D.peers["moon"]["state"] == "MISMATCH", "a world answering for another group is never shown as the region")
	smoke_check(!D.record("moon", "not json", 10) && D.peers["moon"]["state"] == "DOWN", "a garbled answer reads as down")
	smoke_check(D.record_sleeping("moon", list("state" = "asleep", "cold" = TRUE, "startable" = TRUE), 11) && D.peers["moon"]["state"] == "COLD" && D.peers["moon"]["startable"], "the doorman's sleeping states are kept")
	settings["regions"][2]["address"] = "play.example.org:2005"
	settings["regions"] += list(list("id" = "isle", "name" = "Isle", "kind" = "SURFACE", "address" = "play.example.org:2002"))
	smoke_check(D.reload(settings) == "reloaded" && D.peers["south"]["state"] == "UNKNOWN" && D.peers["moon"]["state"] == "COLD" && ("isle" in D.order), "a reload keeps what is known, forgets moved peers and adds new ones")
	settings["regions"] += list(list("id" = "deep", "name" = "Deep", "kind" = "New kind 2", "address" = "play.example.org:2003"))
	smoke_check(D.reload(settings) == "reloaded" && D.peers["deep"]["kind"] == "New kind 2", "a reload takes a region of a kind this build does not know, with every other address")
	D.order -= "deep"
	D.peers -= "deep"
	smoke_check(D.reload(list("group" = "other", "region" = "north", "regions" = list())) == "refused:another_region", "a reload for another group changes nothing")
	var/datum/region_directory/bad = new
	smoke_check(!bad.configure(list("group" = "earth", "region" = "x", "regions" = list(list("id" = "y", "name" = "Y", "kind" = "SURFACE", "address" = "h:1")))) && !bad.enabled && bad.last_error, "a group without this region is refused")
	region_directory_instance = D
	var/list/topic = region_directory_topic(list("peers" = 1))
	smoke_check(topic["group"] == "earth" && topic["region"] == "north" && topic["peers"]["moon"] == "COLD", "the topic answer describes this world and its peers")
	smoke_check(bad.peers.len == 0 && isnull(bad.poll_once()) && !bad.refresh_now(), "a world outside a group has no peers to ask")

	// Holds and sleeping peers. The hooks answer for the doorman.
	var/datum/core_hooks/old_hooks = core_hooks()
	var/datum/core_hooks/smoke_regions/region_hooks = new
	core_hooks_instance = region_hooks
	D.record("isle", list("group" = "earth", "region" = "isle", "transfers_held" = 1), 12)
	D.record("isle", list("group" = "earth", "region" = "isle", "transfers_held" = 1), 13)
	smoke_check(D.peer_transfers_held("isle") && region_hooks.alerts.len == 1, "a peer whose transfer agent is on hold is known and staff hear it once")
	smoke_check(!D.peer_wakeable("moon") && D.ask_wake("moon")["result"] == "refused" && isnull(D.doorman_entry(D.peers["moon"], "moon")) && !region_hooks.gets.len, "a remote peer never uses the local doorman")
	region_hooks.get_answer = json_encode(list("instances" = list(list("port" = 3000, "state" = "asleep"))))
	D.peers["moon"]["checked"] = 11
	D.poll_once()
	smoke_check(D.peers["moon"]["state"] == "COLD" && D.peers["moon"]["checked"] == 11, "poll_once does not apply local doorman state to a remote peer")
	D.record_sleeping("south", list("state" = "asleep", "cold" = FALSE), 12)
	D.polled_ids.Cut()
	region_hooks.get_answer = null
	D.poll_once()
	smoke_check(!D.doorman_answering && D.peers["south"]["state"] == "ASLEEP" && !("south" in D.polled_ids) && ("moon" in D.polled_ids), "poll_once never direct-polls local peers when configured doorman does not answer, while still polling remote peers")
	D.polled_ids.Cut()
	smoke_check(!D.refresh_peer("south") && D.peers["south"]["state"] == "ASLEEP" && !("south" in D.polled_ids), "refresh_peer fails closed without direct-polling local sleeping peer when doorman is down")
	D.peers["south"]["state"] = "UNKNOWN"
	region_hooks.gets.Cut()
	smoke_check(!D.peer_wakeable("south"), "an unknown peer is not wakeable")
	D.record_sleeping("south", list("state" = "asleep", "cold" = TRUE, "startable" = TRUE), 13)
	smoke_check(D.peer_wakeable("south") && !D.peer_closed("south"), "a local sleeping peer can be woken")
	region_hooks.get_answer = json_encode(list("ok" = TRUE, "eta" = 90))
	var/list/woken = D.ask_wake("south")
	smoke_check(woken["result"] == "accepted" && woken["eta"] == 90 && D.peers["south"]["state"] == "WAKING" && region_hooks.gets[1] == "http://127.0.0.1:9000/?wake=1&port=2005&start=1", "a local sleeping peer is woken through the doorman")
	D.record_sleeping("south", list("state" = "stopped", "startable" = TRUE), 14)
	region_hooks.get_answer = json_encode(list("ok" = FALSE, "error" = "kept down"))
	smoke_check(D.peer_wakeable("south") && D.ask_wake("south")["result"] == "refused" && D.peer_closed("south"), "a peer kept down on purpose is refused and reads as closed")
	region_hooks.get_answer = json_encode(list("instances" = list(list("port" = 2005, "state" = "asleep"))))
	smoke_check(!D.refresh_peer("south") && D.peers["south"]["state"] == "ASLEEP", "a refresh reads a sleeping peer from the doorman without waking it")
	region_hooks.get_answer = json_encode(list("ok" = FALSE, "error" = "low memory"))
	smoke_check(findtext(D.ready_peer("south"), "short of memory") && D.peers["south"]["state"] == "ASLEEP", "a traveller hears why a sleeping peer can't be woken")
	region_hooks.get_answer = json_encode(list("ok" = TRUE, "eta" = 1))
	D.wakes = TRUE
	D.told.Cut()
	smoke_check(isnull(D.ready_peer("south")) && D.peers["south"]["state"] == "UP" && D.told.len == 2 && D.told[2] == "ready", "a sleeping peer is woken and answers before anyone is sent there")
	D.wakes = FALSE
	region_hooks.gets.Cut()
	smoke_check(isnull(D.local_query("play.example.org:2005", "x=1")) && !region_hooks.gets.len, "only helpers on this machine are asked")
	core_hooks_instance = old_hooks
	D.record("south", list("group" = "earth", "region" = "south"), 15)
	var/datum/region_directory/bad_cfg = new
	smoke_check(!bad_cfg.configure(list("group" = "earth", "region" = "a", "doorman" = "127.0.0.1:9000", "start_region" = "missing", "regions" = list(list("id" = "a", "name" = "A", "kind" = "SURFACE", "address" = "h:1")))) && isnull(bad_cfg.doorman) && isnull(bad_cfg.mainland) && isnull(bad_cfg.start_region), "refused configure clears doorman, mainland and start_region")
	var/datum/region_directory/smoke/RL = new
	var/list/rl_settings = list("group" = "earth", "region" = "a", "regions" = list(
		list("id" = "a", "name" = "A", "kind" = "SURFACE", "address" = "h1:1"),
		list("id" = "b", "name" = "B", "kind" = "SURFACE", "address" = "h2:2")))
	RL.configure(rl_settings)
	RL.record("b", list("group" = "earth", "region" = "b", "host" = "box2"), 16)
	RL.polls_waiting = list("b" = new /datum/region_peer_poll)
	rl_settings["regions"][2]["address"] = "h2:3"
	RL.reload(rl_settings)
	smoke_check(RL.peers["b"]["host"] == "box2" && !RL.polls_waiting["b"], "reload preserves learned peer host and clears waiting poll on route change")

	// Multi-machine region directory: host ids and internal_address routing.
	var/datum/region_directory/smoke/MH = new
	var/list/mh_settings = list("group" = "earth", "region" = "north", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000", "host" = "box1"),
		list("id" = "south", "name" = "South", "kind" = "SURFACE", "address" = "play.example.org:2001", "host" = "box1"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "play.example.org:3000", "host" = "box2"),
		list("id" = "mars", "name" = "Mars", "kind" = "ORBIT", "address" = "far.example.org:3001", "host" = "box2", "internal_address" = "127.0.0.1:3001")))
	smoke_check(MH.configure(mh_settings) && MH.host == "box1" && MH.describe()["host"] == "box1" && isnull(D.describe()["host"]), "multi-host group records and describes host id without altering single-host")
	smoke_check(MH.peer_is_local("north") && MH.peer_is_local("south") && !MH.peer_is_local("moon") && !MH.peer_is_local("mars"), "peer_is_local compares host ids when set")
	smoke_check(MH.peer_address(MH.peers["south"]) == "127.0.0.1:2001" && MH.peer_address(MH.peers["moon"]) == "play.example.org:3000", "same host uses loopback; different host avoids loopback even on shared public hostname")
	smoke_check(MH.peer_address(MH.peers["mars"]) == "127.0.0.1:3001" && MH.peers["mars"]["address"] == "far.example.org:3001", "internal_address overrides routing while keeping player-facing address")
	smoke_check(MH.record("moon", list("group" = "earth", "region" = "moon"), 20) && MH.peers["moon"]["state"] == "UP", "remote peer records as up")
	mh_settings["regions"][3]["internal_address"] = "127.0.0.1:3000"
	smoke_check(MH.reload(mh_settings) == "reloaded" && MH.peer_address(MH.peers["moon"]) == "127.0.0.1:3000" && MH.peers["moon"]["state"] == "UNKNOWN", "reload adding internal_address updates routing and resets peer state")
	var/list/mh_bad_host = list("group" = "earth", "region" = "north", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000", "host" = "BAD HOST"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "play.example.org:3000", "host" = "box2")))
	smoke_check(MH.reload(mh_bad_host) == "refused:bad_region" && MH.peer_address(MH.peers["moon"]) == "127.0.0.1:3000", "reload refuses invalid host id without touching peers")
	var/list/mh_bad_internal = list("group" = "earth", "region" = "north", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000", "host" = "box1"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "play.example.org:3000", "internal_address" = "http://bad:1")))
	smoke_check(MH.reload(mh_bad_internal) == "refused:bad_address" && MH.peer_address(MH.peers["moon"]) == "127.0.0.1:3000", "reload refuses invalid internal_address without touching peers")
	var/datum/region_directory/bad_mh = new
	smoke_check(!bad_mh.configure(list("group" = "earth", "region" = "a", "host" = "BAD", "regions" = list(list("id" = "a", "name" = "A", "kind" = "SURFACE", "address" = "h:1")))) && !bad_mh.enabled, "configure refuses invalid group host id")
	smoke_check(!bad_mh.configure(list("group" = "earth", "region" = "a", "regions" = list(
		list("id" = "a", "name" = "A", "kind" = "SURFACE", "address" = "h:1", "internal_address" = "127.0.0.1:5000"),
		list("id" = "b", "name" = "B", "kind" = "SURFACE", "address" = "h:2", "internal_address" = "127.0.0.1:5000")))) && !bad_mh.enabled, "configure refuses duplicate internal_address")
	D.peers["moon"]["host"] = null
	smoke_check(D.record_sleeping("moon", list("state" = "asleep", "host" = "box9"), 21) && D.peers["moon"]["host"] == "box9", "record_sleeping records valid host id when unset")

	// Mesh tunnel routing: loopback tunnel_address and mesh_peer_id validation.
	smoke_check(region_loopback_address_valid("127.0.0.1:45200") && !region_loopback_address_valid("192.0.2.10:45200") && !region_loopback_address_valid("127.0.0.1:0") && !region_loopback_address_valid("127.0.0.1:65536") && !region_loopback_address_valid("127.0.0.1:080") && !region_loopback_address_valid("127.0.0.1:abc") && !region_loopback_address_valid("localhost:45200") && !region_loopback_address_valid("http://127.0.0.1:45200") && !region_loopback_address_valid("127.0.0.1:80:90"), "tunnel_address accepts only canonical 127.0.0.1:port loopback")
	var/overlong_peer = ""
	for (var/i in 1 to 65)
		overlong_peer += "a"
	smoke_check(region_mesh_peer_id_valid("node-01.mesh_a") && region_mesh_peer_id_valid("PeerA-1") && !region_mesh_peer_id_valid("") && !region_mesh_peer_id_valid("bad..peer") && !region_mesh_peer_id_valid("bad/peer") && !region_mesh_peer_id_valid("bad peer") && !region_mesh_peer_id_valid(overlong_peer), "mesh_peer_id validates allowed characters, length, and rejects dot-dot")
	var/datum/region_directory/smoke/TM = new
	var/list/tm_settings = list("group" = "earth", "region" = "north", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000", "host" = "box1", "tunnel_address" = "127.0.0.1:45100", "mesh_peer_id" = "node-1.mesh"),
		list("id" = "south", "name" = "South", "kind" = "SURFACE", "address" = "play.example.org:2001", "host" = "box1", "mesh_peer_id" = "node-1.mesh"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "far.example.org:3000", "host" = "box2", "internal_address" = "10.0.0.2:3000", "tunnel_address" = "127.0.0.1:45200", "mesh_peer_id" = "node-2.mesh"),
		list("id" = "mars", "name" = "Mars", "kind" = "ORBIT", "address" = "mars.example.org:3001", "host" = "box2")))
	smoke_check(TM.configure(tm_settings) && TM.mesh_peer_id == "node-1.mesh" && TM.describe()["mesh_peer_id"] == "node-1.mesh" && isnull(TM.describe()["tunnel_address"]), "mesh_peer_id is described without leaking local tunnel_address")
	smoke_check(TM.effective_address() == "127.0.0.1:45100" && TM.effective_address(TM.peers["moon"]) == "127.0.0.1:45200" && TM.effective_address(TM.peers["mars"]) == "mars.example.org:3001", "effective_address prefers valid loopback tunnel_address and falls back to address")
	smoke_check(TM.peer_address(TM.peers["moon"]) == "127.0.0.1:45200" && TM.peer_address(TM.peers["mars"]) == "mars.example.org:3001" && TM.peers["moon"]["address"] == "far.example.org:3000", "peer_address routes through tunnel_address over internal_address and address")
	TM.peers["mars"]["tunnel_address"] = "192.0.2.10:45299"
	smoke_check(TM.effective_address(TM.peers["mars"]) == "mars.example.org:3001" && TM.peer_address(TM.peers["mars"]) == "mars.example.org:3001", "mutated non-loopback tunnel_address is ignored")
	TM.peers["mars"]["tunnel_address"] = null
	smoke_check(TM.record("mars", list("group" = "earth", "region" = "mars", "mesh_peer_id" = "node-2.mesh"), 22) && TM.peers["mars"]["mesh_peer_id"] == "node-2.mesh", "record captures valid mesh_peer_id when unset")
	smoke_check(TM.record("moon", list("group" = "earth", "region" = "moon"), 22) && TM.peers["moon"]["state"] == "UP", "tunneled peer records as up")
	tm_settings["regions"][3]["tunnel_address"] = "127.0.0.1:45205"
	smoke_check(TM.reload(tm_settings) == "reloaded" && TM.effective_address(TM.peers["moon"]) == "127.0.0.1:45205" && TM.peers["moon"]["state"] == "UNKNOWN", "reload updating tunnel_address updates route and resets peer state")
	var/list/tm_bad_tunnel = list("group" = "earth", "region" = "north", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000", "tunnel_address" = "192.0.2.10:45200"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "far.example.org:3000")))
	smoke_check(TM.reload(tm_bad_tunnel) == "refused:bad_address" && TM.effective_address(TM.peers["moon"]) == "127.0.0.1:45205", "reload refuses non-loopback tunnel_address without touching peers")
	var/list/tm_bad_peer = list("group" = "earth", "region" = "north", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "far.example.org:3000", "mesh_peer_id" = "bad..id")))
	smoke_check(TM.reload(tm_bad_peer) == "refused:bad_region" && TM.peers["moon"]["mesh_peer_id"] == "node-2.mesh", "reload refuses invalid mesh_peer_id without touching peers")
	var/datum/region_directory/bad_tm = new
	smoke_check(!bad_tm.configure(tm_bad_tunnel) && !bad_tm.enabled, "configure refuses non-loopback tunnel_address")
	smoke_check(!bad_tm.configure(tm_bad_peer) && !bad_tm.enabled, "configure refuses invalid mesh_peer_id")
	smoke_check(!bad_tm.configure(list("group" = "earth", "region" = "a", "regions" = list(
		list("id" = "a", "name" = "A", "kind" = "SURFACE", "address" = "h:1", "tunnel_address" = "127.0.0.1:45200"),
		list("id" = "b", "name" = "B", "kind" = "SURFACE", "address" = "h:2", "tunnel_address" = "127.0.0.1:45200")))) && !bad_tm.enabled, "configure refuses duplicate tunnel_address")

	// Transfer agent client.
	var/token = "0123456789abcdef0123456789abcdef"
	var/datum/transfer_agent/smoke/T = new
	smoke_check(!T.configure(list("port" = 80), token) && !T.enabled(), "a transfer agent on a privileged port stays off")
	smoke_check(!T.configure(list("port" = 5000), "short") && !T.enabled(), "a transfer agent with a short token stays off")
	smoke_check(T.configure(list("port" = 5000, "poll_seconds" = 30, "peers" = list("south", "Bad", "south")), token) && T.enabled() && T.poll_interval == 300 && T.peers.len == 1, "a transfer agent configures and keeps valid peers once")
	smoke_check(!T.ready() && isnull(T.begin_effect("/move", list("who" = "a"))), "no effect is applied before reconciliation")
	var/list/saved_capture = list("generation" = "g1", "effects" = list("e0"), "ledger_seq" = 4)
	smoke_check(transfer_capture_valid(saved_capture) && !transfer_capture_valid(list("generation" = "g1", "effects" = list(), "ledger_seq" = -1)), "save captures validate")
	T.load_answer = json_encode(list("ok" = TRUE, "result" = list("ledger_seq" = 5, "replay" = list(list("effect_id" = "e0", "kind" = "credit", "payloads" = list("a")), list("effect_id" = "r1", "kind" = "remove", "payloads" = list("b")), list("effect_id" = "r2", "kind" = "mystery", "payloads" = list("c"))))))
	T.loaded(saved_capture, "g1")
	smoke_check(T.ready() && T.ledger_base == 5 && T.replayed && T.replayed.len == 2 && ("r1" in T.applied) && !("r2" in T.applied), "reconciliation sets the ledger position, replays confirmed effects and never lists one it can't apply")
	var/list/moved = T.begin_effect("/move", list("who" = "a"))
	smoke_check(moved && moved["effect_id"] == "e1" && ("e1" in T.applied), "an effect the agent recorded is listed as applied")
	var/list/cap = T.capture("g2")
	smoke_check(transfer_capture_valid(cap) && cap["ledger_seq"] == 5 && cap["effects"].len == 3, "a capture lists the effects applied since the ledger position")
	smoke_check(T.report_save(cap) && T.ledger_base == 8 && !length(T.applied), "a confirmed save advances the ledger and clears applied effects")
	core_hooks_instance = region_hooks
	region_hooks.alerts.Cut()
	T.save_during = TRUE
	smoke_check(isnull(T.begin_effect("/move", list("who" = "a"))) && !length(T.applied), "an effect a save overtakes is not applied")
	while (region_hooks.saving)
		sleep(1)
	var/list/fast = T.begin_effect("/move", list("who" = "a", "fast" = 1))
	smoke_check(fast && !region_hooks.saving && (fast["effect_id"] in T.applied), "an effect the agent confirmed at once waits for the save and is applied after it")
	T.save_during = FALSE
	T.applied = null
	// An answer that never comes.
	T.silent = list("/move")
	smoke_check(isnull(T.begin_effect("/move", list("fast" = 1))) && !("/effect/settle" in T.paths), "an agent that cannot settle is not asked to")
	T.settles = TRUE
	smoke_check(isnull(T.begin_effect("/move", list("fast" = 1))) && ("/effect/settle" in T.paths) && !T.outcome_unknown(), "a fast effect that was never recorded is refused")
	T.settled_effect = list("effect_id" = "lost1", "kind" = "remove", "payloads" = list("p"))
	var/list/delayed = T.begin_effect("/move", list("fast" = 1))
	smoke_check(delayed && delayed["effect_id"] == "lost1" && ("lost1" in T.applied), "a fast effect whose answer was lost still happens")
	T.settled_effect["effect_id"] = "lost2"
	T.silent = list("/move", "/effect/settle")
	smoke_check(isnull(T.begin_effect("/move", list("fast" = 1))) && T.outcome_unknown(), "with the agent silent the outcome is unknown")
	T.silent = null
	smoke_check(isnull(T.begin_effect("/move", list("fast" = 1))), "nothing else leaves while an outcome is unknown")
	T.replayed = null
	T.settle_lost_effects()
	T.settle_lost_effects()
	smoke_check(!T.outcome_unknown() && T.replayed && T.replayed.len == 1 && ("lost2" in T.applied), "an effect found later is applied once")
	T.settles = FALSE
	T.settled_effect = null
	T.applied = null
	smoke_check(isnull(T.begin_effect("/move", list("peer" = "isle"))), "nothing is sent to a region whose agent is on hold")
	var/datum/transfer_agent/smoke/refused = new
	refused.configure(list("port" = 5001), token)
	refused.load_answer = json_encode(list("ok" = FALSE, "held" = TRUE, "error" = "ledger mismatch"))
	refused.loaded(null, "g9")
	smoke_check(refused.held() && !refused.ready() && refused.hold_reason == "ledger mismatch" && refused.capture("g10")["generation"] == "g9", "a refused reconciliation puts transfers on hold and saves repeat the loaded capture")
	refused.request("/account", null)
	refused.request("/load", null)
	smoke_check(region_hooks.alerts.len == 1, "staff hear of a hold once, not at every refused request")
	transfer_agent_instance = refused
	smoke_check(D.describe()["transfers_held"] == 1, "peers are told that nothing can arrive here")
	core_hooks_instance = old_hooks
	var/datum/transfer_agent/smoke/off = new
	off.loaded(saved_capture, "g1")
	smoke_check(off.capture("g2")["ledger_seq"] == 4 && !off.paths, "a world without its agent carries the loaded capture and sends nothing")
	var/datum/transfer_agent/smoke/retry = new
	retry.configure(list("port" = 5002), token)
	retry.poll_interval = 1
	retry.load_answer = json_encode(list("ok" = TRUE, "result" = list("ledger_seq" = 1)))
	retry.boom_reconcile = TRUE
	retry.boom_poll = TRUE
	retry.loaded(null, "g11")
	sleep(4)
	smoke_check(!retry.reconciling && retry.ledger_base == 1 && retry.polling && retry.poll_attempts >= 2, "transfer_agent loops recover from exceptions without wedging")
	smoke_check(retry.configure(list("port" = 5002, "poll_seconds" = 0.2), token) && retry.poll_interval == 2, "transfer_agent configure accepts sub-second poll_seconds down to 0.2")
	var/before_poll_now = retry.poll_attempts
	retry.poll_busy = TRUE
	smoke_check(!retry.poll_now() && retry.poll_attempts == before_poll_now, "transfer_agent poll_now skips while poll_busy is TRUE")
	retry.poll_busy = FALSE
	smoke_check(retry.poll_now() && retry.poll_attempts == before_poll_now + 1 && !retry.poll_busy, "transfer_agent poll_now runs one immediate poll and clears poll_busy")
	retry.port = 0

	// Region travel and the gateway.
	transfer_agent_instance = T
	var/datum/region_travel/smoke/V = new
	var/mob/smoke_traveller/walker = new(locate(1, 2, 1))
	walker.name = "Bea"
	walker.key = "walker"
	smoke_check(istext(V.depart(walker, "moon")) && !QDELETED(walker), "a trip to a region the agent does not serve is refused and the body stays")
	V.leaving = list("walker")
	smoke_check(V.depart(walker, "south") == "You are already setting off." && !QDELETED(walker), "a second departure while the first is recorded is refused")
	V.leaving = null
	smoke_check(isnull(V.depart(walker, "south")) && QDELETED(walker) && findtext(T.escrowed, "Bea"), "a recorded trip removes the body after the agent holds its payload")
	smoke_check(V.poll() == 1 && V.waiting && V.waiting["arriver"] && V.waiting["arriver"].name == "Ada", "an arriving character is built and waits for its player")
	var/mob/smoke_traveller/ghost = new(locate(3, 3, 1))
	ghost.key = "ghost"
	V.replay(list("kind" = "remove", "payloads" = list(json_encode(list("owner" = "ghost")))))
	smoke_check(QDELETED(ghost), "a replayed departure removes the body again")
	V.replay(list("kind" = "return", "payloads" = list(json_encode(list("owner" = "back", "name" = "Cal")))))
	smoke_check(V.waiting["back"] && V.waiting["back"].name == "Cal", "a replayed return builds the body again")
	var/mob/back = V.waiting["back"]
	V.replay(list("kind" = "remove", "payloads" = list(json_encode(list("owner" = "back")))))
	smoke_check(QDELETED(back) && !V.waiting["back"], "a replayed departure of someone nobody claimed yet removes the waiting body")
	smoke_check(V.destination("someone")["home"] == "south" && V.player_link(null, "south") == "byond://play.example.org:2005", "the gateway finds a character's home region and its link")

	smoke_check(V.guest_key("Guest-123") && V.guest_key("Guest-W123") && V.guest_key("Guest-w123") && !V.guest_key("Guest-Star") && !V.guest_key("Val") && V.destination("guest123", TRUE)["home"] == "north", "a guest starts in the start region")
	var/datum/smoke_reader/fwd_client = new
	fwd_client.ckey = "fwd_boom"
	V.boom_dest = TRUE
	V.forward(fwd_client)
	sleep(1)
	V.boom_dest = FALSE
	smoke_check(!length(V.forwarding), "a throwing gateway forward clears the forwarding guard")
	T.verdict = "HOME"
	smoke_check(isnull(V.destination("someone")["home"]) && V.destination("someone")["wait"], "an account whose home is the gateway itself is not sent round in a circle")

	// Agent API.
	var/datum/agent_api/api = new
	var/good = "abcdefghijklmnopqrstuvwxyz012345"
	var/viewer = "zyxwvutsrqponmlkjihgfedcba543210"
	smoke_check(!api.configure("") && smoke_agent(api, "bot", good, "status")["error"] == "disabled", "an agent API without agents refuses everything")
	smoke_check(api.configure("# agents\nagent bot [good] observe,vars_read,vars_write,call_proc,bogus\nagent viewer [viewer] observe\nagent bad short observe\nallow_address 10.0.0.9\nmystery line") && api.agents.len == 2 && !("bogus" in api.agents["bot"].scopes), "valid agents and scopes are read; invalid lines are skipped")
	smoke_check(smoke_agent(api, "bot", good, "status", null, "192.0.2.1:1")["error"] == "address_not_allowed", "a request from an address not allowed is refused")
	var/list/discovered = smoke_agent(api, "bot", good, "discover")
	smoke_check(discovered["ok"] && discovered["request_id"] == "r1" && discovered["result"]["actions"]["set_var"]["allowed"] && discovered["result"]["actions"]["smoke_echo"], "discover lists core and game actions")
	smoke_check(smoke_agent(api, "bot", good, "smoke_echo", list("say" = "hi"))["result"] == "hi" && smoke_agent(api, "bot", good, "smoke_echo")["error"] == "bad_args", "a game action answers, and agent_fail() becomes an error answer")
	smoke_check(smoke_agent(api, "bot", good, "nope")["error"] == "unknown_action" && smoke_agent(api, "viewer", viewer, "set_var", list("target" = "world", "name" = "name", "value" = "x"))["error"] == "forbidden", "unknown actions and missing scopes are refused")
	var/datum/smoke_entry/subject = new("s-1", "green")
	var/list/read = smoke_agent(api, "bot", good, "get_vars", list("target" = REF(subject), "names" = list("colour", "nothing")))
	smoke_check(read["ok"] && read["result"]["vars"]["colour"] == "green" && read["result"]["vars"]["nothing"]["missing"], "get_vars reads named variables")
	var/list/wrote = smoke_agent(api, "bot", good, "set_var", list("target" = REF(subject), "name" = "colour", "value" = "blue"))
	smoke_check(wrote["ok"] && subject.colour == "blue" && wrote["result"]["old"] == "green", "set_var changes a variable and reports the old value")
	smoke_check(smoke_agent(api, "bot", good, "set_var", list("target" = REF(subject), "name" = "type", "value" = "x"))["error"] == "locked_var" && smoke_agent(api, "bot", good, "get_vars", list("target" = REF(api.agents["bot"])))["error"] == "forbidden", "locked variables and the API's own state are out of reach")
	var/obj/smoke_item/marked = new(locate(2, 3, 1))
	var/datum/lazy_ref/mark = lazy_ref(marked)
	smoke_check(smoke_agent(api, "bot", good, "get_vars", list("target" = "id:[mark.target_id]", "names" = list("x")))["result"]["vars"]["x"] == 2, "a target can be named by its persistent id")
	var/list/called = smoke_agent(api, "bot", good, "call_proc", list("proc" = "smoke_add", "arguments" = list(2, 3)))
	smoke_check(called["ok"] && called["result"]["done"] && called["result"]["result"] == 5, "call_proc runs a global proc and answers at once when it does not sleep")
	called = smoke_agent(api, "bot", good, "call_proc", list("target" = REF(subject), "proc" = "paint", "arguments" = list(list("text" = "red"))))
	smoke_check(called["result"]["result"] == "painted red" && subject.colour == "red", "call_proc runs a proc on a target with decoded arguments")
	called = smoke_agent(api, "bot", good, "call_proc", list("proc" = "smoke_boom"))
	smoke_check(called["result"]["done"] && findtext(called["result"]["error"], "boom"), "a proc that fails reports its error instead of breaking the reply")
	smoke_check(smoke_agent(api, "bot", good, "call_proc", list("proc" = "no_such_proc"))["error"] == "missing_proc" && smoke_agent(api, "bot", good, "call_proc", list("target" = REF(api), "proc" = "configure"))["error"] == "forbidden" && smoke_agent(api, "viewer", viewer, "call_proc", list("proc" = "smoke_add"))["error"] == "forbidden", "call_proc refuses missing procs, the API's own state and agents without the scope")
	var/list/slow_job = smoke_agent(api, "bot", good, "call_proc", list("proc" = "smoke_slow", "arguments" = list(21)))
	var/slow_id = slow_job["result"]["job"]
	smoke_check(slow_job["ok"] && !slow_job["result"]["done"] && slow_id && smoke_agent(api, "viewer", viewer, "job", list("job" = slow_id))["error"] == "not_found", "a sleeping call answers with a job id only its agent can follow")
	smoke_check(smoke_agent(api, "bot", good, "smoke_throw")["error"] == "runtime_error" && isnull(api.current_agent), "an action that throws plain text still gets an answer")
	var/list/labelled = json_decode(api.handle(list("agent" = "bot", "token" = good, "action" = "smoke_label", "request_id" = "r7", "args" = json_encode(list("_request_id" = "forged")), "actor" = "Val's phone<b>"), "127.0.0.1:5000"))
	smoke_check(labelled["result"] == "bot (Val's phoneb) r7" && isnull(api.current_actor), "log lines name the person behind a request, cleaned, and arguments cannot forge the request id")
	smoke_check(smoke_agent(api, "bot", good, "get_vars", list("target" = "global:agent_api_type"))["error"] == "bad_target" && smoke_agent(api, "bot", good, "get_vars", list("target" = "global:core_hooks_instance"))["ok"] && smoke_agent(api, "bot", good, "set_var", list("target" = "global", "name" = "agent_api_instance", "value" = null))["error"] == "locked_var", "global:<var> names the object a global holds, and the API itself cannot be replaced")
	var/datum/discord_link/keyed = new
	keyed.key = "secret-key"
	smoke_check(!findtext(json_encode(smoke_agent(api, "bot", good, "get_vars", list("target" = REF(keyed)))), "secret-key"), "the core's own service keys are never readable")
	// These checks ask more in one tick than the request limit allows.
	var/datum/agent_identity/bot_id = api.agents["bot"]
	bot_id.rate_count = 0
	var/datum/smoke_secrets/secrets = new
	var/list/secrets_ref = list("target" = REF(secrets))
	var/list/secrets_seen = smoke_agent(api, "bot", good, "get_vars", secrets_ref)["result"]["vars"]
	smoke_check(secrets_seen["relay_token"]["protected"] && secrets_seen["webhook_address"]["protected"] && secrets_seen["session_keys"]["protected"], "a summary says a secret is set without showing it")
	smoke_check(secrets_seen["swing_token"] == 3 && secrets_seen["author"] == "Ann" && isnull(secrets_seen["api_key"]), "counters, empty secrets and names that only look alike stay readable")
	var/list/named = smoke_agent(api, "bot", good, "get_vars", list("target" = REF(secrets), "names" = list("relay_token", "session_keys", "settings")))
	smoke_check(named["ok"] && !findtext(json_encode(named), "hush") && findtext(json_encode(named), "south"), "named reads hide secrets, also inside lists, and show the rest of the list")
	smoke_check(smoke_agent(api, "bot", good, "set_var", list("target" = REF(secrets), "name" = "relay_token", "value" = null))["error"] == "locked_var" && smoke_agent(api, "bot", good, "set_var", list("target" = REF(secrets), "name" = "api_key", "value" = "x"))["error"] == "locked_var" && smoke_agent(api, "bot", good, "set_var", list("target" = REF(secrets), "name" = "swing_token", "value" = 4))["ok"], "set_var refuses secrets, whose old value it would log, and still changes a counter")
	var/list/paged_vars = list()
	var/page_at = 0
	var/pages = 0
	while (!isnull(page_at) && ++pages < 50)
		var/list/page = smoke_agent(api, "bot", good, "get_vars", list("target" = REF(secrets), "offset" = page_at, "limit" = 4))["result"]
		smoke_check(page["total"] == length(secrets.vars) && length(page["vars"]) <= 4, "a page holds at most its limit and tells the total")
		for (var/paged_name in page["vars"])
			smoke_check(!(paged_name in paged_vars), "no variable is on two pages")
			paged_vars += paged_name
		page_at = page["next_offset"]
	smoke_check(pages > 1 && length(paged_vars) == length(secrets_seen), "pages together hold every variable of the summary")
	smoke_check(isnull(smoke_agent(api, "bot", good, "get_vars", list("target" = REF(secrets), "offset" = 9999))["result"]["next_offset"]) && smoke_agent(api, "bot", good, "get_vars", list("target" = REF(secrets), "limit" = 0))["error"] == "bad_args" && smoke_agent(api, "bot", good, "get_vars", list("target" = REF(secrets), "offset" = "x"))["error"] == "bad_args", "a page past the end is the last one, and bad paging is refused")
	bot_id.rate_count = 0
	for (var/attempt in 1 to 5)
		smoke_agent(api, "bot", "wrongwrongwrongwrongwrongwrong00", "status", null, "10.0.0.9:1")
	smoke_check(smoke_agent(api, "bot", good, "status", null, "10.0.0.9:1")["error"] == "locked_out" && smoke_agent(api, "bot", good, "status")["ok"], "five failed logins lock that address out and no other")
	smoke_check(length(api.jobs) == 1 && api.jobs[slow_id], "synchronous agent jobs are dropped immediately")
	smoke_check(smoke_agent(api, "bot", good, "get_vars", list("target" = REF(subject), "names" = list(123)))["error"] == "bad_args", "get_vars rejects non-text variable names")
	var/swift_raw = api.handle(list("agent" = "bot", "token" = good, "action" = "status", "swift" = "1"), "127.0.0.1:5000")
	var/list/swift_decoded = json_decode(swift_raw)
	smoke_check(length(swift_raw) >= 4200 && islist(swift_decoded) && swift_decoded["ok"], "swift=1 pads short replies to >= 4200 bytes while keeping valid JSON")
	var/unpadded_raw = api.handle(list("agent" = "bot", "token" = good, "action" = "status", "swift" = "0"), "127.0.0.1:5000")
	smoke_check(length(unpadded_raw) < 4200 && !api.swift, "swift=0 leaves replies unpadded and clears the swift flag")
	smoke_check(api.protected_var(keyed, "account_salt"), "protected_var protects account_salt without depending on /datum/player_help")
	var/datum/discord_voice/voiced_key = new
	voiced_key.roster_key = "secret-roster-key"
	smoke_check(api.protected_var(voiced_key, "roster_key") && api.protected_var(keyed, "roster_key") && !findtext(json_encode(smoke_agent(api, "bot", good, "get_vars", list("target" = REF(voiced_key)))), "secret-roster-key"), "roster_key is protected both directly and across datums")
	qdel(voiced_key)
	var/datum/agent_api/smoke_rate/rate_api = new
	smoke_check(!rate_api.load_config_file(null) && !rate_api.load_config_file("") && !rate_api.load_config_file("no_such_agent_config.txt"), "load_config_file refuses missing or invalid paths")
	text2file("agent rater [good] observe\n", "smoke_agent_config.txt")
	smoke_check(rate_api.load_config_file("smoke_agent_config.txt") && rate_api.enabled() && rate_api.rate_limit_for(rate_api.agents["rater"]) == 2, "load_config_file reads agent settings from disk and rate_limit_for overrides the default")
	fdel("smoke_agent_config.txt")
	smoke_check(smoke_agent(rate_api, "rater", good, "status")["ok"] && smoke_agent(rate_api, "rater", good, "status")["ok"] && smoke_agent(rate_api, "rater", good, "status")["error"] == "rate_limited", "rate_limit_for enforces a custom per-agent request limit")
	rate_api.custom_rate = 0
	var/datum/agent_identity/rater_id = rate_api.agents["rater"]
	rater_id.rate_window = -100
	rater_id.rate_count = 0
	smoke_check(smoke_agent(rate_api, "rater", good, "status")["error"] == "rate_limited", "rate_limit_for < 1 fails safe to immediate rate_limited")
	rate_api.custom_rate = -5
	rater_id.rate_window = -100
	rater_id.rate_count = 0
	smoke_check(smoke_agent(rate_api, "rater", good, "status")["error"] == "rate_limited", "negative rate_limit_for fails safe to immediate rate_limited")

	// Multi-function displays.
	mfd_frame_type = /datum/mfd_frame/smoke
	var/datum/mfd_frame/smoke/frame = mfd_frame()
	var/mob/smoke_pilot/pilot = new(locate(1, 1, 1))
	var/mob/smoke_pilot/stranger = new(locate(1, 1, 1))
	var/obj/smoke_panel/panel = new(locate(1, 1, 1))
	smoke_check(isnull(frame.open_display(pilot, panel)) && isnull(frame.open_display(pilot, panel)) && frame.open_display(pilot, panel) == "Every display is open already.", "a player opens up to the frame's number of displays")
	var/datum/mfd/mfd1 = frame.display_of(pilot, 1)
	var/datum/mfd/mfd2 = frame.display_of(pilot, 2)
	smoke_check(mfd1 && mfd2 && mfd1.page == "DRIVE" && mfd2.page == "MAP" && ("mfd1" in frame.shown) && mfd1.reading()["other"] && mfd1.reading()["d"]["page"] == "DRIVE", "a second display opens on the first page the other does not show")
	mfd1.handle(pilot, list("mfd" = "page", "v" = "MAP"))
	smoke_check(mfd1.page == "MAP" && findtext(frame.pushed[frame.pushed.len], "mfdData:") == 1, "turning a page sends a fresh reading")
	mfd1.handle(pilot, list("mfd" = "faster", "p" = "DRIVE"))
	var/speed_before = panel.speed
	mfd1.handle(pilot, list("mfd" = "faster", "p" = "MAP"))
	mfd1.handle(pilot, list("mfd" = "faster", "p" = "MAP"))
	stranger.name = "stranger"
	mfd2.handle(stranger, list("mfd" = "faster", "p" = "MAP"))
	smoke_check(speed_before == 0 && panel.speed == 1, "an order reaches the source only from its viewer, on the shown page, no faster than the order gap")
	mfd2.handle(pilot, list("mfd" = "nope", "p" = "MAP"))
	smoke_check("mfdSay:No." in frame.pushed, "a refused order shows the source's reason")
	panel.usable = FALSE
	mfd1.tick()
	smoke_check(QDELETED(mfd1) && !frame.display_of(pilot, 1) && ("mfd1" in frame.closed), "a display the viewer can no longer use closes on its next reading")
	frame.close_all(pilot)
	smoke_check(!frame.display_of(pilot, 2) && !length(frame.open), "closing all of a player's displays empties the frame")
	panel.usable = TRUE
	var/datum/mfd/follower = new
	SET_WEAK_ON(follower, source, panel)
	frame.show_display(pilot, follower, frame.slots + 1)
	smoke_check(frame.display_of(pilot, frame.slots + 1) == follower && follower.reading()["page"] == "DRIVE" && !frame.open_display(pilot, panel) && frame.display_of(pilot, 1), "a display a game shows in its own slot leaves the ordinary slots free")
	follower.handle(pilot, list("mfd" = "other"))
	smoke_check(!frame.display_of(pilot, 2) && ("mfdSay:There is no other display." in frame.pushed), "a display past F.slots refuses other without opening an ordinary slot")
	qdel(follower)
	frame.close_all(pilot)
	smoke_check(!length(frame.open), "a display in its own slot leaves the frame when it ends")

	// Places across storeys and z-levels.
	core_hooks_instance = new /datum/core_hooks/smoke
	var/turf/col_a = locate(2, 2, 1)
	var/turf/col_b = locate(3, 2, 1)
	var/obj/smoke_thing/ground = new(col_a, 0)
	var/obj/smoke_thing/loft = new(col_a, 1)
	var/obj/smoke_thing/loft2 = new(col_b, 1)
	var/obj/smoke_thing/stairs/steps = new(col_b, 0)
	var/obj/smoke_item/carried = new(loft2)
	smoke_check(storey_of(carried) == 1 && same_storey(loft, loft2) && !same_storey(ground, loft) && place_of(loft2).storey == 1, "a thing's storey follows its holder and same_storey compares floors")
	smoke_check(storey_out_of_reach(ground, loft) && in_reach(loft, loft2) && !in_reach(ground, loft2) && in_reach(steps, loft2) && !storey_out_of_reach(col_a, loft), "reach stops at another floor except through connectors, and turfs belong to every storey")
	smoke_check(!storey_open_above(col_a, 0) && storey_open_above(col_b, 0) && storey_column_open(col_b, -1, 1) && !storey_column_open(col_a, -1, 1), "a floor between storeys closes the column there and nowhere else")
	smoke_check(!places_connected(ground, loft) && places_connected(ground, loft2), "floors connect where either thing's column is open")
	var/list/on_loft = list()
	for (var/obj/smoke_thing/S in storey_contents(col_a, loft))
		on_loft += S
	smoke_check(storey_locate(/obj/smoke_thing, col_a, loft) == loft && storey_locate(/obj/smoke_thing, col_a, ground) == ground && on_loft.len == 1 && on_loft[1] == loft, "tile lookups see only the asker's storey")
	var/turf/flat = locate(2, 2, 2)
	var/obj/smoke_thing/on_flat = new(flat, 0)
	var/obj/smoke_thing/flying = new(flat, 3)
	smoke_check(storey_locate(/obj/smoke_thing, flat, ground) == on_flat && isnull(storey_locate(/obj/smoke_thing, flat, loft)) && !length(storey_contents(flat, loft)) && !(flying in storey_contents(flat, ground)), "from a loft the open ground beside it is empty, and what flies over it isn't on the ground")
	smoke_flat_world = TRUE
	smoke_check(storey_contents(flat, loft) == flat && storey_locate(/obj/smoke_thing, flat, loft) == on_flat && same_storey(ground, loft) && !same_storey(ground, on_flat) && !turf_has_storeys(col_a), "while no storeys are in use a tile is looked up as it is")
	smoke_flat_world = FALSE
	// The level above has one storey per tile, so only the open air beside a floor joins the two.
	var/turf/beside = locate(1, 2, 2)
	var/obj/smoke_thing/on_ground = new(beside, 0)
	var/obj/smoke_thing/on_floor = new(flat, 1)
	smoke_floors += "2,2,2,0"
	smoke_check(places_connected(on_ground, on_floor) && !places_connected(on_flat, on_floor), "open air beside a floor joins the two even where neither tile has storeys of its own")
	smoke_floors -= "2,2,2,0"
	var/obj/smoke_thing/hatch/hatch = new(col_a, 1)
	smoke_check(!storey_out_of_reach(ground, hatch) && !storey_out_of_reach(steps, loft) && storey_out_of_reach(hatch, on_ground), "a connector can answer for one asker and not another")
	var/obj/smoke_item/stored = new(loft2)
	var/datum/lazy_ref/stored_link = lazy_ref(stored)
	smoke_check(stored_link.last_storey == 1, "a lazy reference to a held thing remembers its holder's storey")
	qdel(on_flat)
	qdel(flying)
	qdel(on_ground)
	qdel(on_floor)
	qdel(hatch)
	qdel(stored)
	var/datum/place/up = place_above(col_b, 1)
	smoke_check(up && up.turf == locate(3, 2, 2) && up.storey == 0 && turf_below(up.turf) == col_b && !place_open_above(col_b, 1), "above the top storey is the lowest storey of the level above, closed without a hole")
	smoke_holes += "3,2"
	var/list/climb = vertical_path(col_b, -1, 5)
	var/obj/smoke_thing/upstairs = new(locate(3, 2, 2), 0)
	smoke_check(climb.len == 3 && climb[3].turf == locate(3, 2, 2) && !length(vertical_path(col_a, 0, 3)) && places_connected(loft2, upstairs) && places_connected(loft, upstairs), "a vertical walk runs up through storeys into the level above until a floor stops it")
	var/list/touched = places_in_range(loft2, 0, 2)
	var/list/nearby = places_in_range(loft2, 1)
	smoke_check((loft2 in touched) && (upstairs in touched) && !(ground in touched) && !(carried in touched) && (loft in nearby) && !(ground in nearby) && !(upstairs in nearby), "an effect reaches its own floor in range and the open floors above and below its column")

	// Side view: a cut through those storeys. Looking EAST, right is SOUTH.
	var/obj/smoke_thing/drawn/in_hold = new(col_a, -1)
	var/obj/smoke_thing/drawn/shelf = new(col_b, 1)
	var/obj/smoke_thing/drawn/bulkhead = new(locate(2, 1, 1), 1)
	bulkhead.density = TRUE
	bulkhead.opacity = TRUE
	var/obj/smoke_thing/drawn/hidden = new(locate(3, 1, 1), 1)
	var/datum/side_view/smoke/side = new(ground, EAST)
	side.left = 1
	side.right = 1
	side.depth = 1
	var/list/side_rows = side.rows()
	var/datum/place/side_top = side_rows[3]
	smoke_check(side.width() == 96 && side.height() == 120 && side_rows.len == 3 && side_top.storey == 1 && side.facing(EAST) == NORTH && side.facing(SOUTH) == EAST, "a side view has a row per storey and turns facings to the camera")
	var/list/side_picture = side.picture()
	var/list/side_spots = list()
	for (var/mutable_appearance/MA in side_picture)
		if (MA.appearance_flags & KEEP_TOGETHER)
			side_spots += "[MA.pixel_x],[MA.pixel_y]"
	smoke_check(side.copied == 3 && ("32,6" in side_spots) && ("32,86" in side_spots), "things stand on their storey's row, and a wall hides what is behind it: [json_encode(side_spots)]")
	smoke_check(side_picture.len == 3 + 1 + 3 + 1, "the cut wall is shaded, flooded rooms hold water and each lane behind has a veil ([side_picture.len])")
	steps.icon = in_hold.icon
	var/list/side_climb = list()
	for (var/rise in list(1, -2, 0))
		side.rise = rise
		var/list/climbing = side.picture()
		side_climb += climbing.len - side_picture.len
	side.rise = 1
	var/list/side_ladder = side.climbs
	smoke_check(side_climb[1] == 1 && side_climb[2] == 2 && side_climb[3] == 0 && length(side_ladder) == 1 && side.climb_picture(SIDE_VIEW_STAIRS, EAST) != side.climb_picture(SIDE_VIEW_STAIRS, WEST) && length(side_ladder) == 3, "a ladder is drawn once for each storey it climbs, and stairs by the way they face ([json_encode(side_climb)])")
	steps.icon = null
	var/datum/side_view_camera/smoke/side_camera = new(pilot, side)
	smoke_check(side_camera.screen.overlays.len == side_picture.len && side_camera.screen.icon, "a side view camera puts the picture on its screen object")
	var/side_turned = 0
	for (var/entry in side_camera.screen.overlays)
		var/mutable_appearance/MA = new(entry)
		if ((MA.appearance_flags & KEEP_TOGETHER) && MA.dir == NORTH)
			side_turned++
	smoke_check(side_turned == 2, "things keep the way they face once they are overlays ([side_turned])")
	side_camera.move_cut(1)
	smoke_check(side.cut == 1 && side.copied == 2, "moving the cut leaves out what is nearer than it")
	// Moving limbs.
	var/list/swapped = limb_pose_mirrored(limb_pose(ra = 40, lk = 7, lean = 3, nod = 2))
	smoke_check(swapped["l_arm"] == 40 && swapped["r_knee"] == 7 && swapped["lean"] == -3 && swapped["nod"] == 2, "a mirrored pose swaps sides")
	smoke_check(isnull(pilot.limbs()) && !pilot.limbs_moved("walk", 0, 32, 5), "a mob without masks has no limbs")
	var/mob/smoke_dancer/dancer = new(ground)
	dancer.alpha = 200
	dancer.dir = SOUTH
	var/obj/effect/limb_rig/rig = dancer.limbs()
	var/still = TRUE
	for (var/way in list(NORTH, SOUTH, EAST, WEST))
		rig.face_all(way)
		var/list/at_rest = rig.pose_matrices(list())
		for (var/joint in at_rest)
			if (!smoke_same_matrix(at_rest[joint], matrix()))
				still = FALSE
	smoke_check(still, "a body standing still is drawn exactly where its icon is")
	rig.face_all(SOUTH)
	var/list/crouch = rig.pose_matrices(limb_pose(rl = 50, rk = -90, ll = 50, lk = -90))
	var/matrix/crouched = crouch["torso"]
	smoke_check(crouched.f < -2 && crouched.f > -8, "bent legs lower the trunk ([crouched.f])")
	smoke_check(rig.pose_matrices(limb_pose(rl = 50, rk = -90, ll = 50, lk = -90)) == crouch, "a pose is worked out once")
	var/obj/effect/limb_rig/turned = rig.seen_from(90)
	smoke_check(turned != rig && turned.facing == turn(SOUTH, 90) && turned.render_target && rig.seen_from(90) == turned && rig.rigs().len == 2, "a player whose map is turned sees another side")
	var/walked = dancer.limbs_moved("walk", 0, 32, 5)
	smoke_check(walked && rig && rig.mode == LIMBS_GAIT && turned.mode == LIMBS_GAIT && rig.pieces.len == 16 && dancer.alpha == 0 && (rig in dancer.vis_contents), "a step swings the limbs of a mob that has them")
	smoke_check(!dancer.limbs_moved("no such gait", 0, 32, 5), "an unknown gait does nothing")
	sleep(20)
	smoke_check(QDELETED(rig) && QDELETED(turned) && isnull(dancer.limb_rig) && dancer.alpha == 200 && !dancer.vis_contents.len, "the limbs rest and go once the steps end")
	var/datum/limb_routine/smoke/routine = new
	rig = dancer.limbs()
	rig.perform(routine, 2)
	var/obj/effect/limb_piece/in_hand = rig.pieces["r_held"]
	smoke_check(rig.facing == EAST && in_hand.alpha == 0 && routine.cues.len == 1, "a routine turns the body, frees the hands and gives its cues")
	sleep(20)
	smoke_check(routine.cues.len == 2 && routine.left == 1 && QDELETED(rig), "a routine that can't go on ends and lets go of the rig ([routine.cues.len], [routine.left])")
	var/obj/effect/limb_rig/smoke/out_of_sight = dancer.limbs()
	out_of_sight.hidden = TRUE
	out_of_sight.perform(new /datum/limb_routine/smoke, 40)
	var/unmoved = out_of_sight.facing
	dancer.limbs_revealed()
	smoke_check(unmoved == SOUTH && out_of_sight.facing == EAST && !out_of_sight.unseen && out_of_sight.pose["r_arm"] == 90, "a routine nobody sees keeps its time, and is put right when somebody looks")
	qdel(out_of_sight)
	smoke_floor()
	smoke_steps()
	smoke_falls()
	smoke_breath()
	rig = dancer.limbs()
	rig.once(list(list(5, "ease", limb_pose(ra = 120))))
	smoke_check(rig.mode == LIMBS_ONCE && !dancer.limbs_moved("walk", 0, 32, 5), "a step does not break off a movement")
	// People: every kind of work has a pose for each stroke, from every side, and a tool angle for each of them.
	var/list/odd_work = list()
	for (var/kind in list("chop", "mine", "dig", "hammer", "chisel", "saw", "wrench", "pry", "weld", "crank", "grind", "churn", "haul", "climb", "scrub", "sweep", "till", "reap", "scoop", "sew", "treat", "gather", "milk", "search", "butcher", "press", "load", "drink", "eat", "pour", "read", "write", "kindle", "fish", "pray", "lift", "push", "struggle", "weave", "spin thread"))
		for (var/way in list(NORTH, SOUTH, EAST, WEST))
			var/list/strokes = limb_kept_strokes(kind, way)
			var/list/angles = limb_tool_angles(kind, way)
			if (!length(strokes) || (angles && angles.len != strokes.len))
				odd_work |= kind
			for (var/list/stroke in strokes)
				if (!islist(stroke[3]) || !(stroke[1] > 0))
					odd_work |= kind
	smoke_check(!odd_work.len, "each kind of work has its strokes and tool angles ([odd_work.Join(", ")])")
	smoke_check(limb_act_moves("slash", EAST, FALSE) == limb_act_moves("slash", EAST, FALSE) && limb_act_moves("slash", WEST, FALSE) != limb_act_moves("slash", EAST, FALSE) && isnull(limb_act_moves("no such act", EAST, FALSE)), "an act is worked out once for each facing")
	var/mob/smoke_dancer/worker/worker = new(locate(2, 2, 1))
	var/obj/effect/limb_rig/person/hands = worker.limbs()
	var/shift = hands.work("mine", locate(3, 2, 1))
	smoke_check(shift && hands.mode == LIMBS_WORKING && !hands.act("slash") && !hands.work("dig"), "work moves the limbs, and nothing breaks into it")
	hands.work_ended(shift - 1)
	smoke_check(!hands.work_over, "only its own timed action ends the work")
	hands.work_ended(shift)
	smoke_check(hands.work_over && hands.act("slash") && hands.acting && hands.mode == LIMBS_ONCE, "a blow follows work that is over")
	for (var/kind in list("fiddle", "strings", "harp", "trumpet", "fife", "pipe", "drum", "frame drum", "horn"))
		smoke_check(limb_act_moves("play [kind]", EAST, FALSE) && limb_act_moves("play [kind]", SOUTH, TRUE), "music: play [kind]")
	for (var/dance in limb_dance_names())
		var/beats = 0
		for (var/list/move in limb_dance_steps(dance))
			beats += move[1]
			smoke_check(islist(move[4]), "every step of [dance] has a pose")
		smoke_check(beats > 0 && round(beats) == beats, "a round of [dance] is whole beats")
	smoke_check(limb_sit_pose(EAST) && limb_sit_pose(SOUTH), "sitting has a pose from the side and the front")
	smoke_check(hands.take_stance("level", FALSE, 0) && hands.stance == "level" && hands.mode == LIMBS_ONCE, "a stance is taken up")
	worker.dir = EAST
	smoke_check(worker.limbs_moved("walk", 32, 0, 5) && hands.mode == LIMBS_GAIT && hands.facing == EAST && !hands.acting && hands.stance == "level", "whoever sets off in the middle of a blow or a stance turns and walks at once")
	hands.drop_stance("grip")
	smoke_check(hands.stance == "level", "only the stance named is let go")
	hands.drop_stance()
	hands.rest(0)
	smoke_check(hands.act("wave") && worker.limbs_moved("walk", 32, 0, 5) && hands.mode == LIMBS_GAIT && hands.acting, "a wave goes on over the first steps")
	hands.rest(0)
	hands.act("breathe")
	hands.act_idle = TRUE
	smoke_check(worker.limbs_moved("walk", 32, 0, 5) && hands.mode == LIMBS_GAIT && !hands.acting, "a deep breath ends with them")
	hands.rest(0)
	smoke_check(hands.work("mine", locate(3, 2, 1)) && worker.limbs_moved("walk", 32, 0, 5) && hands.mode == LIMBS_GAIT, "work ends with them")
	// An instrument is drawn at the body instead of in the hand, and only while it is played.
	var/obj/smoke_item/lute = new(worker)
	lute.icon = 'smoke_tile.dmi'
	hands.rest(0)
	var/datum/limb_routine/tune/played_tune = new("strings", lute, 45)
	hands.perform(played_tune, 2)
	var/obj/effect/limb_piece/played = hands.pieces["tune"]
	var/obj/effect/limb_piece/set_down = hands.pieces["r_held"]
	smoke_check(played?.alpha == 255 && !set_down.alpha && !smoke_same_matrix(played.transform, matrix()), "a lute is played before the body")
	hands.rest(0)
	smoke_check(!played.alpha && set_down.alpha == 255, "and is in the hand again after")
	smoke_check(isnull(played_tune.instrument), "ending a tune clears the instrument reference")
	var/datum/limb_routine/tune/active_tune = new("strings", lute, 45)
	qdel(lute)
	smoke_check(isnull(active_tune.instrument), "destroying an instrument clears the tune reference")
	qdel(active_tune)
	qdel(worker)
	smoke_check(QDELETED(hands), "a worker's limbs go with them")
	// Outfits cut once: two tiles in one picture, the higher layer on top wherever it is in the list.
	var/image/over_all = image('smoke_tile.dmi', layer = 5)
	over_all.color = "#ff0000"
	var/image/under_it = image('smoke_tile.dmi', layer = 2)
	under_it.color = "#0000ff"
	var/mutable_appearance/stack = new
	stack.overlays = list(over_all, under_it)
	var/icon/in_one = limb_drawn_flat('smoke_tile.dmi', stack.overlays, 32)
	var/top_colour = lowertext(copytext(in_one.GetPixel(16, 16, "", NORTH), 1, 8))
	smoke_check(copytext(top_colour, 4) == "0000", "an outfit is drawn into one picture for every way, the highest layer on top ([top_colour])")
	over_all.filters = filter(type = "blur", size = 1)
	stack.overlays = list(over_all)
	smoke_check(isnull(limb_drawn_flat('smoke_tile.dmi', stack.overlays, 32)), "an outfit with a filter on it stays on the masks")
	// A pack on the back, columns 1 to 4, behind the near arm, columns 5 to 8, of somebody who faces east.
	var/icon/packed = icon('smoke_tile.dmi')
	packed.DrawBox("#ff0000", 1, 1, 4, 32)
	packed.DrawBox("#00ff00", 5, 1, 8, 32)
	packed.DrawBox("#0000ff", 9, 1, 32, 32)
	var/icon/arm_masks = new
	var/list/mask_columns = list("torso" = list(1, 4), "fill" = list(6, 8), "r_upper" = list(5, 8), "r_fore" = list(5, 8), "l_upper" = list(25, 28), "l_fore" = list(25, 28))
	for (var/part in mask_columns)
		var/icon/one_mask = icon('smoke_tile.dmi')
		one_mask.DrawBox(null, 1, 1, 32, 32)
		one_mask.DrawBox("#ffffff", mask_columns[part][1], 1, mask_columns[part][2], 32)
		arm_masks.Insert(limb_four_ways(one_mask, ""), part)
	var/datum/limb_outfit/pack_outfit = new
	pack_outfit.mask_icon = fcopy_rsc(arm_masks)
	pack_outfit.joints = rig.joints
	var/icon/under_arm = pack_outfit.fill(limb_four_ways(packed, ""))
	var/list/under_colours = list()
	for (var/column in 4 to 9)
		under_colours += under_arm.GetPixel(column, 16, "", EAST) || "none"
	smoke_check(under_colours.Join(" ") == "none #ff0000 #0000ff #0000ff #0000ff none", "a pack stays on the back when the arm in front of it moves away ([under_colours.Join(" ")])")
	var/icon/with_lantern = icon(packed)
	with_lantern.DrawBox("#ffff00", 9 + rig.joints.fill_shift - 3, 1, 9 + rig.joints.fill_shift - 1, 32)
	under_arm = pack_outfit.fill(limb_four_ways(with_lantern, ""), limb_four_ways(packed, ""))
	under_colours = list()
	for (var/column in 4 to 9)
		under_colours += under_arm.GetPixel(column, 16, "", EAST) || "none"
	smoke_check(under_colours.Join(" ") == "none #ff0000 #0000ff #0000ff #0000ff none", "a lantern on the belt does not show a second time under the arm ([under_colours.Join(" ")])")
	qdel(rig)
	dancer.dyed = "#00ff00"
	dancer.dir = EAST
	rig = dancer.limbs()
	var/obj/effect/limb_piece/trunk = rig.pieces["torso"]
	var/masked = !rig.cut_up && trunk.render_source && length(trunk.filters)
	for (var/wait = 1 to 80)
		if (rig.cut_up)
			break
		sleep(1)
	var/obj/effect/limb_piece/masked_trunk = trunk
	trunk = rig.pieces["torso"]
	smoke_check(QDELETED(masked_trunk) && trunk.joint == "torso" && trunk.mask == "torso" && trunk.layer == masked_trunk.layer && trunk.dir == EAST && (trunk in rig.body.vis_contents) && rig.body.vis_contents.len == rig.active_pieces.len && !(rig.pieces["fill"] in rig.body.vis_contents) && !(rig.pieces["gear"] in rig.body.vis_contents) && !(rig.pieces["l_skirt"] in rig.body.vis_contents) && !(rig.shadow in rig.vis_contents), "the pieces of an outfit that was cut are new ones, which no move is running on, face the same way, and prune merged/empty pieces")
	smoke_check(masked && rig.cut_up && !trunk.render_source && !length(trunk.filters) && trunk.icon == rig.outfit.icon && dancer.vis_contents.len == 1, "an outfit worn for a while gets pieces of its own ([length(icon_states(rig.outfit.icon))] of them)")
	// Analytical limb_joint_matrix matches Translate -> Scale -> Turn -> Translate.
	var/matrix/jm_fast = limb_joint_matrix(3, -4, list(7, 2), 37, 0.8, 1.15)
	var/matrix/jm_ref = matrix()
	jm_ref.Translate(-3, 4)
	jm_ref.Scale(0.8, 1.15)
	jm_ref.Turn(37)
	jm_ref.Translate(7, 2)
	smoke_check(smoke_same_matrix(jm_fast, jm_ref), "analytical limb_joint_matrix matches transform chain")
	// Already-cut outfit allocates no source/bare_source and fires cut/track hooks cleanly.
	var/mob/smoke_dancer/dancer2 = new(ground)
	dancer2.dyed = "#00ff00"
	dancer2.hold_item = FALSE
	var/obj/effect/limb_rig/smoke/rig2 = dancer2.limbs()
	smoke_check(rig2.cut_up && isnull(rig2.source) && isnull(rig2.bare_source) && rig2.body.vis_contents.len == 10 && length(rig2.cut_events) == 1 && rig2.cut_events[1] == TRUE, "a fresh rig on an already-cut outfit skips source allocation and has 10 active pieces")
	// Direct vis_contents mode + auto-fallback on filter + multi-client non-direct fallback.
	rig2.to_picture(TRUE)
	smoke_check(rig2.can_direct() && rig2.to_direct(TRUE) && rig2.direct_vis && isnull(rig2.render_target) && (rig2.vis_flags & VIS_INHERIT_LAYER) && !(rig2 in dancer2.vis_contents), "a cut rig without filters enters direct vis_contents mode")
	var/vc_before = dancer2.view_changes
	rig2.seen_from(0, TRUE, FALSE)
	smoke_check(!rig2.direct_vis && rig2.render_target && (rig2 in dancer2.vis_contents) && dancer2.view_changes > vc_before && !rig2.can_direct(), "a non-direct viewer switches direct_vis back to render_target and notifies limbs_view_changed")
	rig2.direct_denied_at = -100
	smoke_check(rig2.to_direct(TRUE) && rig2.direct_vis, "direct vis_contents resumes once non-direct cooldown clears")
	dancer2.has_filter = TRUE
	dancer2.limbs_dress()
	smoke_check(!rig2.direct_vis && rig2.render_target && (rig2 in dancer2.vis_contents), "filters automatically fall back out of direct vis_contents mode")
	dancer2.has_filter = FALSE
	dancer2.limbs_dress()
	// Waking an unhung main rig via seen_from(0) mid-gait preserves the gait loop.
	dancer2.limbs_moved("walk", 0, 32, 5)
	rig2.hang(FALSE)
	rig2.seen_from(0, TRUE, FALSE)
	smoke_check(rig2.hung && rig2.mode == LIMBS_GAIT && rig2.loop_running, "waking an unhung main rig mid-gait preserves the active gait loop")
	rig2.start(LIMBS_IDLE)
	// Track observer hook records merged fill/gear notifications only when watched.
	smoke_tracks_watched = TRUE
	rig2.recorded_tracks = null
	rig2.strike(limb_pose(ra = 80, lean = 10, head = 5, hop = 6), 4, "ease")
	smoke_check(("torso" in rig2.recorded_tracks) && ("fill" in rig2.recorded_tracks) && ("head" in rig2.recorded_tracks) && ("gear" in rig2.recorded_tracks) && (rig2.shadow in rig2.vis_contents), "track observer receives merged fill/gear notifications and hop attaches shadow")
	smoke_tracks_watched = FALSE
	// Active-quarter pausing, deferred dress, and safe unpausing via rigs() and seen_from().
	var/obj/effect/limb_rig/smoke/v90 = rig2.seen_from(90)
	smoke_active_quarters = NORTH
	rig2.sync_viewed_rigs()
	smoke_check(v90.paused && !v90.hung && !(v90 in rig2.rigs()), "unviewed quarter rigs pause and leave rigs()")
	dancer2.hat_colour = "#0000ff"
	dancer2.limbs_dress()
	smoke_check(v90.needs_dress && v90.paused, "redressing marks paused quarter rigs as needs_dress")
	smoke_active_quarters = EAST
	var/list/woken_rigs = rig2.rigs()
	smoke_check((v90 in woken_rigs) && !v90.paused && !v90.needs_dress && v90.outfit == rig2.outfit, "waking a paused quarter rig applies deferred dress and resyncs")
	// An unseen depth-hidden main rig that no client ever requested (looked < 0) stays hung while tracks are watched, unhangs otherwise even when NORTH is active, and wakes cleanly via seen_from(0).
	var/mob/smoke_dancer/unseen_dancer = new(ground)
	unseen_dancer.dyed = "#00ff00"
	unseen_dancer.hold_item = FALSE
	var/obj/effect/limb_rig/smoke/unseen_rig = unseen_dancer.limbs()
	unseen_rig.to_picture(TRUE)
	smoke_active_quarters = NORTH
	smoke_tracks_watched = TRUE
	unseen_rig.sync_viewed_rigs()
	unseen_rig.rigs()
	smoke_check(unseen_rig.hung && (unseen_rig in unseen_dancer.vis_contents), "an unrequested depth-hidden main rig stays hung while limb_tracks_watched is TRUE")
	smoke_tracks_watched = FALSE
	unseen_rig.rigs()
	smoke_check(!unseen_rig.hung && !(unseen_rig in unseen_dancer.vis_contents), "an unrequested depth-hidden main rig unhangs even while NORTH is active")
	unseen_rig.seen_from(0, TRUE, TRUE)
	smoke_check(unseen_rig.hung && unseen_rig.direct_vis && unseen_rig.looked >= 0, "requesting an unhung depth-hidden main rig via seen_from(0) wakes it cleanly")
	qdel(unseen_dancer)
	smoke_active_quarters = 0
	qdel(dancer2)
	dancer.dyed = "#ffff00"
	dancer.limbs_dress()
	smoke_check(!rig.cut_up && trunk.render_source && length(trunk.filters) && !trunk.icon, "a new outfit is shown through the masks at first")
	qdel(dancer)
	smoke_check(QDELETED(rig) && isnull(rig.owner), "limbs go with their mob")

	// Turning swings: a raft of three decks and a rider comes round a quarter turn about (2, 2).
	var/obj/smoke_thing/deck/aft = new(locate(1, 2, 1))
	var/obj/smoke_thing/deck/mid = new(locate(2, 2, 1))
	var/obj/smoke_thing/deck/fore = new(locate(3, 2, 1))
	var/obj/smoke_thing/left_behind = new(locate(1, 1, 1))
	// Seen from between two quarters: a picture of somebody who stands still, and pieces once they move.
	var/mob/smoke_dancer/poser = new(locate(1, 3, 1))
	smoke_check(isnull(poser.limbs_seen_between(90)) && isnull(poser.limbs_seen_between(30)), "no view between two quarters before its pictures are made")
	var/seen_as = null
	for (var/i = 1 to 100)
		sleep(1)
		seen_as = poser.limbs_seen_between(30)
		if (seen_as)
			break
	var/obj/effect/limb_still/stood = length(poser.limb_stills) ? poser.limb_stills[1] : null
	smoke_check(seen_as && stood && stood.render_target == seen_as && stood.icon_state == "whole-[SOUTH]" && poser.limb_stills.len == 1 && ("torso-[EAST]" in icon_states(stood.icon)), "somebody who stands still is shown from between two quarters ([seen_as])")
	poser.dir = EAST
	poser.limbs_turned()
	smoke_check(stood.icon_state == "whole-[EAST]" && stood.dir == EAST, "that picture turns with them")
	poser.limbs_moved("walk", 0, 32, 5)
	seen_as = poser.limbs_seen_between(30)
	var/obj/effect/limb_between/angled = length(poser.limb_rig.betweens) ? poser.limb_rig.betweens[1] : null
	smoke_check(seen_as && angled && angled.render_target == seen_as && QDELETED(stood) && poser.limb_rig.rigs().len == 2, "and moves its limbs when they do")
	var/list/rest_pose = angled.blend(angled.first.pose_matrices(list()), angled.second.pose_matrices(list()))
	still = TRUE
	for (var/joint in rest_pose)
		if (joint != "r_held" && joint != "l_held" && !smoke_same_matrix(rest_pose[joint], matrix()))
			still = FALSE
	smoke_check(still, "at rest the limbs are where that picture has them")
	poser.limb_rig.strike_all(limb_pose(ra = 90, rl = 30, rk = -60), 4, "ease")
	var/matrix/arm_up = angled.struck["r_upper"]
	var/matrix/arm_side = angled.first.pose_matrices(angled.first.pose)["r_upper"]
	var/matrix/arm_front = angled.second.pose_matrices(angled.second.pose)["r_upper"]
	smoke_check(!angled.heard_first.len && !angled.heard_second.len && smoke_same_matrix(arm_up, angled.pose_matrices()["r_upper"]) && !smoke_same_matrix(arm_up, arm_side) && !smoke_same_matrix(arm_up, arm_front), "a movement seen from between is between the two")
	seen_as = poser.limbs_seen_between(30, 90, "one")
	smoke_check(angled.top == 0 && poser.limb_rig.betweens.len == 2, "players whose clients turn pictures by other quarters get views of their own")
	smoke_check(poser.limbs_seen_between(30, 0, "two") == angled.render_target && poser.limbs_seen_between(30, 90, "one") == seen_as && poser.limb_rig.betweens.len == 2, "and keep them")
	var/obj/effect/limb_between/own = poser.limb_rig.betweens[2]
	qdel(angled)
	own.lookers = list("one" = world.time)
	smoke_check(poser.limbs_seen_between(30, 0, "one") == seen_as && own.top == 0, "a view with one player follows their client's quarter")
	angled = own
	var/obj/effect/limb_rig/unseen_side = angled.second
	smoke_check(!unseen_side.hung && !(unseen_side in poser.vis_contents), "nobody is sent the side a view between only goes by")
	smoke_check(poser.limb_rig.seen_from(90) == unseen_side && unseen_side.hung && smoke_same_matrix(unseen_side.struck["r_upper"], unseen_side.pose_matrices(unseen_side.pose)["r_upper"]), "and it is where it should be for the first player who looks from there")
	// Between-quarter in-place retargeting, direct vis_contents mode, and immediate looker release.
	var/obj/effect/limb_between/reused = poser.limbs_between_view(120, 90, "one", TRUE)
	smoke_check(reused == own && reused.by == 120 && reused.direct_vis && isnull(reused.render_target) && (reused.vis_flags & VIS_INHERIT_LAYER) && !(reused in poser.vis_contents), "between view retargets in-place for the same sole looker and supports direct vis_contents mode")
	poser.limbs_left_between("one")
	smoke_check(reused.paused && !(reused in poser.vis_contents), "limbs_left_between pauses a view with no remaining lookers immediately")
	var/obj/effect/limb_between/reawakened = poser.limbs_between_view(30, 0, "one", FALSE)
	smoke_check(reawakened == reused && !reawakened.paused && !reawakened.direct_vis && reawakened.by == 30 && reawakened.render_target && (reawakened in poser.vis_contents), "returning to a diagonal reawakens the paused between view in-place")
	// A quarter rig pinned by an active limb_between stays in rigs() to feed tell(), while unhanging if no client views that quarter directly.
	poser.limb_rig.to_picture(TRUE)
	smoke_active_quarters = LIMB_QUARTERS_NONE
	poser.limb_rig.sync_viewed_rigs()
	var/list/pinned_rigs = poser.limb_rig.rigs()
	smoke_check(!poser.limb_rig.hung && !unseen_side.hung && !unseen_side.paused && (unseen_side in pinned_rigs) && poser.limb_rig.active_betweens == 1, "between-pinned quarter rigs unhang on LIMB_QUARTERS_NONE while staying active in rigs()")
	// Diagonal fallback guard: when a mob has no active limb_between, a freshly viewed quarter rig stays hung on LIMB_QUARTERS_NONE.
	poser.limbs_left_between("one")
	poser.limb_rig.seen_from(0, TRUE, FALSE)
	poser.limb_rig.sync_viewed_rigs()
	smoke_check(poser.limb_rig.hung && poser.limb_rig.active_betweens == 0, "diagonal fallback quarter rig stays hung on LIMB_QUARTERS_NONE when no limb_between is active")
	smoke_active_quarters = 0
	// Mid-move retarget on a multi-stretch (>=60 deg) move resumes from cached tracks without falling back to uncached blend/work_out_pose.
	var/list/wide_arm = limb_pose(ra = 150, re = 20, la = 120)
	poser.limb_rig.seen_from(90, TRUE, FALSE)
	poser.limb_rig.strike_all(list(), 1, "line")
	poser.limb_rig.strike_all(wide_arm, 10, "ease")
	sleep(1)
	reawakened = poser.limbs_between_view(30, 0, "one", FALSE)
	smoke_check(reawakened == reused && !reawakened.paused && reawakened.struck_exact && smoke_same_matrix(reawakened.struck["r_upper"], reawakened.pose_matrices()["r_upper"]), "between view mid-move take_up resumes multi-stretch moves from cached tracks")
	// blend_cached covers held items accurately and matches uncached blend().
	poser.held_icon = limb_four_ways('smoke_tile.dmi', "")
	poser.limbs_dress()
	var/list/bc_got = reawakened.blend_cached(reawakened.first.pose_matrices(wide_arm), reawakened.second.pose_matrices(wide_arm))
	var/list/bc_ref = reawakened.blend(reawakened.first.pose_matrices(wide_arm), reawakened.second.pose_matrices(wide_arm))
	smoke_check(reawakened.side.holds["r"] && smoke_same_matrix(bc_got["r_held"], bc_ref["r_held"]) && smoke_same_matrix(bc_got["r_upper"], bc_ref["r_upper"]), "blend_cached matches blend() for rigs with held items")
	// Stationary-joint fast path and constant-joint limb_loop snap.
	var/list/arm_only = limb_pose(ra = 90)
	poser.limb_rig.seen_from(0, TRUE, FALSE)
	poser.limb_rig.strike_all(list(), 2, "line")
	poser.limb_rig.strike_all(arm_only, 2, "ease")
	smoke_check(poser.limb_rig.struck_exact && smoke_same_matrix(poser.limb_rig.struck["r_upper"], poser.limb_rig.pose_matrices(arm_only)["r_upper"]) && smoke_same_matrix(poser.limb_rig.struck["l_thigh"], poser.limb_rig.pose_matrices(arm_only)["l_thigh"]), "moving-joint strike updates moved limbs and preserves stationary limbs")
	var/list/walk_keys = poser.limb_rig.gait_track("walk")
	smoke_check(!limb_loop(poser.limb_rig.body, walk_keys, "body", 0, 1), "limb_loop snaps constant joints without queuing an infinite animation")
	// Single-decode cut_between pixels_of matches legacy icon(icon, part, way) decode pixel-for-pixel across directions.
	var/datum/limb_outfit/px_outfit = poser.limb_rig.outfit
	var/icon/px_src = icon(px_outfit.icon)
	var/px_match = TRUE
	var/px_nonempty = 0
	for (var/px_dir in list(SOUTH, EAST))
		var/list/px_fast = px_outfit.pixels_of("torso", px_dir, px_src)
		var/list/px_legacy = px_outfit.pixels_of("torso", px_dir, null)
		if (px_fast.len != px_legacy.len || !px_fast.len)
			px_match = FALSE
			break
		for (var/i = 1 to px_fast.len)
			var/list/r_fast = px_fast[i]
			var/list/r_leg = px_legacy[i]
			if (!r_fast && !r_leg)
				continue
			if (!r_fast || !r_leg || r_fast.len != r_leg.len)
				px_match = FALSE
				break
			px_nonempty++
			for (var/j = 1 to r_fast.len)
				if (r_fast[j] != r_leg[j])
					px_match = FALSE
					break
			if (!px_match)
				break
	smoke_check(px_match && px_nonempty > 0, "single-decode cut_between pixels_of matches legacy per-state icon decode")
	// limb_four_ways cache returns isolated mutable copies.
	var/icon/fw_a = limb_four_ways('smoke_tile.dmi', "")
	fw_a.DrawBox("#123456", 1, 1, 1, 1)
	var/icon/fw_b = limb_four_ways('smoke_tile.dmi', "")
	smoke_check(fw_a != fw_b && lowertext(copytext(fw_b.GetPixel(1, 1, "", SOUTH), 1, 8)) != "#123456", "limb_four_ways cache returns isolated icon copies")
	// show_cuts_now notifies limbs_view_changed for depth-hidden non-direct rigs so they upgrade immediately.
	var/mob/smoke_dancer/notify_dancer = new(ground)
	notify_dancer.dyed = "#00ff00"
	notify_dancer.hold_item = FALSE
	var/obj/effect/limb_rig/smoke/notify_rig = notify_dancer.limbs()
	notify_rig.to_picture(TRUE)
	var/vc_cut = notify_dancer.view_changes
	notify_rig.show_cuts_now(TRUE)
	smoke_check(notify_dancer.view_changes > vc_cut, "show_cuts_now notifies limbs_view_changed for depth-hidden non-direct rigs")
	// Fresh quarter rig on an already-cut outfit upgrades to direct_vis without re-entrant limbs_view_changed().
	var/vc_fresh = notify_dancer.view_changes
	var/obj/effect/limb_rig/fresh_270 = notify_rig.seen_from(270, TRUE, TRUE)
	smoke_check(fresh_270.direct_vis && fresh_270.cut_up && notify_dancer.view_changes == vc_fresh, "fresh quarter rig enters direct_vis cleanly without re-entrant limbs_view_changed")
	// limb_tracks_watched() disables direct_vis on the main rig and restores real piece layers during strike/settle.
	notify_rig.seen_from(0, TRUE, TRUE)
	smoke_check(notify_rig.direct_vis, "main cut rig enters direct_vis when tracks are not watched")
	smoke_tracks_watched = TRUE
	smoke_check(!notify_rig.can_direct(), "can_direct() returns FALSE on main rig while limb_tracks_watched is TRUE")
	notify_rig.strike(limb_pose(ra = 45), 2, "ease")
	smoke_check(!notify_rig.direct_vis && notify_rig.layer == notify_rig.base_layer && notify_rig.pieces["torso"].layer > notify_rig.base_layer, "strike() drops main rig out of direct_vis and restores real layers when limb_tracks_watched is TRUE")
	smoke_tracks_watched = FALSE
	// Self-validating pose_key and holder_key_prefix stay accurate across direct subtype mutations of pose and facing.
	var/list/mut_pose_a = limb_pose(ra = 60)
	var/list/mut_pose_b = limb_pose(rl = 45, rk = -70)
	notify_rig.pose = mut_pose_a
	var/list/pm_a = notify_rig.pose_matrices(notify_rig.pose)
	notify_rig.pose = mut_pose_b
	var/list/pm_b = notify_rig.pose_matrices(notify_rig.pose)
	var/hk_before = notify_rig.pose_holder_key(mut_pose_b)
	notify_rig.facing = turn(notify_rig.facing, 90)
	var/hk_after = notify_rig.pose_holder_key(mut_pose_b)
	smoke_check(pm_a != pm_b && !smoke_same_matrix(pm_a["r_upper"], pm_b["r_upper"]) && hk_before != hk_after, "self-validating pose_key and holder_key_prefix track direct subtype mutations")
	// Half-body strike clears struck_exact so subsequent full-body strike still moves the other half.
	notify_rig.face(SOUTH)
	notify_rig.settle()
	notify_rig.strike(limb_pose(ra = 80), 2, "ease", "upper")
	smoke_check(!notify_rig.struck_exact, "half-body strike clears struck_exact")
	// Multi-client diagonal fallback stays hung & unpaused while another quarter is active, then clears immediately when its own quarter becomes active.
	smoke_active_quarters = NORTH
	var/obj/effect/limb_rig/fb_90 = notify_rig.seen_from(90, TRUE, FALSE)
	notify_rig.sync_viewed_rigs()
	smoke_check(fb_90.hung && !fb_90.paused && fb_90.fallback_until >= world.time, "multi-client diagonal fallback quarter rig stays hung and unpaused while another quarter is active")
	smoke_active_quarters = EAST
	notify_rig.sync_viewed_rigs()
	smoke_check(!fb_90.fallback_until, "fallback_until clears as soon as the quarter becomes active")
	smoke_active_quarters = SOUTH
	notify_rig.sync_viewed_rigs()
	smoke_check(!fb_90.hung && fb_90.paused, "cardinal switch after same-tick fallback unhangs and pauses immediately")
	// seen_between fast-hit branch clears fallback_until on its side rigs.
	reawakened.first.fallback_until = world.time + 15
	reawakened.second.fallback_until = world.time + 15
	poser.limbs_between_view(30, 0, "one", FALSE)
	smoke_check(!reawakened.first.fallback_until && !reawakened.second.fallback_until, "seen_between fast-hit clears fallback_until on its side rigs")
	// Mid-beat non-looping rig upgrades to cut_up + direct_vis immediately in seen_from(..., direct = TRUE) once outfit.is_ready().
	notify_rig.show_masks()
	notify_rig.moving_until = world.time + 10
	notify_rig.loop_running = FALSE
	notify_rig.seen_from(0, TRUE, TRUE)
	smoke_check(notify_rig.cut_up && notify_rig.direct_vis, "seen_from direct upgrades a mid-beat non-looping rig to cut_up and direct_vis immediately once outfit is ready")
	smoke_active_quarters = 0
	qdel(notify_dancer)
	angled = reawakened
	poser.dyed = "#ff0000"
	poser.limbs_dress()
	smoke_check(QDELETED(angled) && isnull(poser.limbs_seen_between(30)), "other clothes need pictures of their own")
	qdel(poser)
	var/mob/smoke_dancer/rower = new(locate(1, 2, 1))
	var/list/raft_was = list()
	var/list/raft_dirs = list()
	for (var/atom/movable/aboard in list(aft, mid, fore, left_behind, rower))
		aboard.dir = EAST
		raft_was[aboard] = aboard.loc
		raft_dirs[aboard] = aboard.dir
	aft.loc = locate(2, 1, 1)
	fore.loc = locate(2, 3, 1)
	rower.loc = aft.loc
	left_behind.loc = locate(4, 1, 1)
	for (var/atom/movable/aboard in list(aft, mid, fore, rower))
		aboard.dir = NORTH
	turn_swing_starts = list()
	var/list/not_swung = turn_swing_all(raft_was, raft_dirs, null, turn_swing_span(raft_was))
	var/list/aft_start = turn_swing_starts[aft]
	var/list/rower_start = turn_swing_starts[rower]
	turn_swing_starts = null
	smoke_check(turn_swing_last[1] == 2 && turn_swing_last[2] == 2 && turn_swing_last[3] == 90 && turn_swing_last[4] == 4 && turn_swing_last[5] == 3 && not_swung.len == 1 && not_swung[1] == left_behind, "a quarter turn is found, and what did not come along is left out ([json_encode(turn_swing_last)])")
	smoke_check(aft_start[1] == 32 && aft_start[2] == 64 && round(aft_start[3], 1) == 90 && rower_start[1] == 32 && rower_start[2] == 64 && !rower_start[3], "decks start where they stood, turned back, and a rider upright ([json_encode(aft_start)], [json_encode(rower_start)])")
	smoke_check(rower.turn_swing_arc && rower.own_step_animate_flags() == ANIMATION_PARALLEL && isnull(rower.turn_swing_walked()), "a rider who stands still keeps their arc")
	rower.loc = locate(2, 2, 1)
	rower.turn_swing_walked()
	smoke_check(abs(rower.turn_swing_arc[6]) < 0.01 && abs(rower.turn_swing_arc[7]) < 0.01, "and one who steps goes on from where they stand now")
	for (var/atom/movable/aboard in list(aft, mid, fore, left_behind, rower))
		qdel(aboard)

	side_camera.watching = FALSE
	side_camera.tick()
	smoke_check(QDELETED(side_camera) && QDELETED(side), "a side view nobody may watch closes")
	for (var/obj/smoke_thing/thing in list(ground, loft, loft2, steps, upstairs, in_hold, shelf, bulkhead, hidden))
		qdel(thing)
	qdel(carried)
	core_hooks_instance = new /datum/core_hooks

	// Traits and elements.
	var/datum/smoke_entry/wearer = new("w-1", "grey")
	var/datum/smoke_trait_ear/trait_ear = new
	trait_ear.RegisterSignal(wearer, COMSIG_TRAIT_GAINED("magnetic"), TYPE_PROC_REF(/datum/smoke_trait_ear, on_gained))
	trait_ear.RegisterSignal(wearer, COMSIG_TRAIT_LOST("magnetic"), TYPE_PROC_REF(/datum/smoke_trait_ear, on_lost))
	ADD_TRAIT(wearer, "magnetic", "boots")
	ADD_TRAIT(wearer, "magnetic", "belt")
	smoke_check(HAS_TRAIT(wearer, "magnetic") && HAS_TRAIT_FROM(wearer, "magnetic", "belt") && !HAS_TRAIT_FROM(wearer, "magnetic", "hat") && trait_ear.gained == 1, "a trait from two sources is gained once")
	REMOVE_TRAIT(wearer, "magnetic", "boots")
	var/kept = HAS_TRAIT(wearer, "magnetic") && trait_ear.lost == 0
	REMOVE_TRAITS_FROM(wearer, "belt")
	smoke_check(kept && !HAS_TRAIT(wearer, "magnetic") && trait_ear.lost == 1 && !length(wearer.trait_sources("magnetic")), "a trait stays while any source gives it and is lost with the last")
	var/datum/smoke_entry/tag_a = new("t-a", "red")
	var/datum/smoke_entry/tag_b = new("t-b", "red")
	var/datum/element/red_a = tag_a.AddElement(/datum/element/smoke_tag, "red")
	var/datum/element/red_b = tag_b.AddElement(/datum/element/smoke_tag, "red")
	var/datum/element/blue_a = tag_a.AddElement(/datum/element/smoke_tag, "blue")
	smoke_check(red_a && red_a == red_b && blue_a && blue_a != red_a && HAS_TRAIT(tag_a, "tagged_red") && HAS_TRAIT(tag_a, "tagged_blue"), "a bespoke element is shared per set of arguments")
	tag_a.RemoveElement(/datum/element/smoke_tag, "red")
	qdel(tag_b)
	smoke_check(!HAS_TRAIT(tag_a, "tagged_red") && HAS_TRAIT(tag_a, "tagged_blue") && !HAS_TRAIT(tag_b, "tagged_red"), "an element detaches when removed and when its target is destroyed")
	smoke_check(isnull(tag_a.AddElement(/datum/element/smoke_objects_only)) && isnull(element_instances()["[/datum/element/smoke_objects_only]"]) && new /obj/smoke_item(locate(1, 1, 1)).AddElement(/datum/element/smoke_objects_only), "an element can refuse a target without caching the refused instance")
	smoke_check(element_key(/datum/element/smoke_tag, list(list(1, 2))) != element_key(/datum/element/smoke_tag, list(list(1, 3))), "bespoke element keys distinguish list arguments")

	// Rulesets.
	var/datum/round_rules/rr = round_rules()
	var/datum/ruleset/smoke_crew/crew = rr.find("smoke_crew")
	var/datum/ruleset/smoke_extended/ext = rr.find(/datum/ruleset/smoke_extended)
	smoke_check(crew && ext && crew.id == "smoke_crew", "rulesets are found by id and by type")
	smoke_check(rr.choose("nope") && rr.start(5) == "No ruleset was chosen.", "an unknown ruleset is refused and nothing starts unchosen")
	smoke_check(!("smoke_crew" in rr.options(1)) && ("smoke_crew" in rr.options(3)) && ("smoke_refuses" in rr.options(3)), "votes offer only rulesets the player count allows")
	smoke_check(isnull(rr.choose("smoke_extended")) && !rr.rule("antagonists") && rr.rule("shift_end") && rr.rule("sandbox"), "an included ruleset's rules carry over and '-name' drops one")
	smoke_check(rr.setting("vote_minutes") == 0 && rr.setting("crew") == "station" && rr.setting("missing", 7) == 7, "own settings override included ones and missing ones fall back")
	smoke_check(isnull(rr.choose("smoke_crew")) && rr.rule("antagonists") && !rr.rule("sandbox") && rr.setting("vote_minutes") == 60, "choosing again replaces the rules and settings")
	smoke_check(rr.start(1) == "Smoke Crew needs at least 2 players." && rr.state == ROUND_NOT_STARTED && crew.setups == 0, "a ruleset refuses too few players before setting up")
	var/datum/smoke_rule_ear/rule_ear = new
	rule_ear.RegisterSignal(rr, COMSIG_ROUND_STARTED, TYPE_PROC_REF(/datum/smoke_rule_ear, on_gained))
	smoke_check(isnull(rr.start(list("a", "b"))) && rr.state == ROUND_RUNNING && crew.setups == 1 && rule_ear.gained == 1, "a round starts with a player list and tells listeners")
	smoke_check(rr.choose("smoke_extended") == "The round has already started.", "the ruleset can't change once the round runs")
	rr.check()
	smoke_check(rr.state == ROUND_RUNNING, "check() waits for check_wait")
	crew.finish_now = "The shuttle left."
	rr.next_check = 0
	rr.check()
	smoke_check(rr.state == ROUND_FINISHED && rr.finished_reason == "The shuttle left." && findtext(rr.status_text(), "The shuttle left."), "the ruleset ends the round with a reason")
	smoke_check(!rr.finish("again"), "a finished round can't finish twice")
	rr.set_rule("antagonists", FALSE)
	rr.set_rule("bonus", TRUE)
	smoke_check(!rr.rule("antagonists") && rr.rule("bonus"), "staff turn rules on and off")
	rr.reset()
	smoke_check(rr.state == ROUND_NOT_STARTED && !rr.current && !rr.rule("bonus") && !rr.rule("shift_end"), "reset clears the round")
	smoke_check(isnull(rr.choose("smoke_refuses")) && rr.start(4) == "No crew came." && rr.state == ROUND_NOT_STARTED, "setup can call the start off")
	rr.reset()
	crew.finish_now = null
	qdel(rule_ear)
	rr.choose("smoke_crew")
	core_hooks_instance = new /datum/core_hooks/smoke_loading
	smoke_check(rr.start(5, TRUE) == "The world is still loading." && rr.state == ROUND_NOT_STARTED, "no round starts while the world loads")
	core_hooks_instance = null
	smoke_check(isnull(rr.start(1, TRUE)) && rr.state == ROUND_RUNNING, "staff can start a round with too few players")
	crew.finish_now = "Everyone is gone."
	rr.next_check = 0
	core_hooks_instance = new /datum/core_hooks/smoke_loading
	rr.check()
	smoke_check(rr.state == ROUND_RUNNING, "a round doesn't end while the world loads or saves")
	core_hooks_instance = null
	rr.reset()
	crew.finish_now = null

	// Tech levels.
	core_hooks_instance = new /datum/core_hooks/smoke_tech
	var/datum/tech_levels/tl = tech_levels()
	var/list/lv = tl.levels()
	smoke_check(lv.len == 3 && lv[1] == tl.level("smoke_stone") && lv[2] == tl.level("smoke_iron") && lv[3] == tl.level("smoke_steam") && tl.compare("smoke_iron", "smoke_steam") == -1 && isnull(tl.compare("smoke_iron", "nope")), "levels sort by order and compare by id")
	var/obj/smoke_item/tool = new(locate(1, 1, 1))
	smoke_check(tl.level_of(tool) == tl.level("smoke_iron") && tl.level_of("world") == tl.lowest() && tl.scope(tool) == tl.scope("land:north"), "things map to their scope, which starts where the game says or at the lowest level")
	smoke_check(tl.reached(tool, "smoke_stone") && tl.reached(tool, "smoke_iron") && !tl.reached(tool, "smoke_steam") && !tl.reached(tool, "nope"), "reached compares a scope's level with the one asked for")
	smoke_check(tl.knows(tool, "knapping") && tl.knows(tool, "smelting") && !tl.knows(tool, "boilers") && !tl.knows("world", "smelting"), "a level brings its techs and those of every level below")
	smoke_check(!tl.raise_level(tool, "smoke_stone") && tl.level_of(tool) == tl.level("smoke_iron") && !tl.raise_level(tool, "nope"), "raise_level never moves a scope back")
	tl.unlock("world", "boilers", "books")
	tl.unlock("world", "boilers", "trader")
	tl.forget("world", "boilers", "books")
	smoke_check(tl.knows("world", "boilers") && !tl.knows(tool, "boilers"), "a scope can know a tech early, kept while any source gives it")
	tl.forget("world", "boilers", "trader")
	smoke_check(!tl.knows("world", "boilers"), "a tech is forgotten once its last source is gone")
	var/datum/smoke_tech_ear/tech_ear = new
	tech_ear.RegisterSignal(tl.scope(tool), COMSIG_TECH_LEVEL_CHANGED, TYPE_PROC_REF(/datum/smoke_tech_ear, on_changed))
	smoke_check(tl.set_level(tool, "smoke_steam") && tl.set_level(tool, "smoke_steam") && !tl.set_level(tool, "nope") && tl.knows(tool, "boilers") && length(tech_ear.changes) == 1 && tech_ear.changes[1] == "smoke_iron>smoke_steam", "setting a level tells listeners once and refuses unknown levels")
	tl.unlock(tool, "printing", "books")
	var/list/tech_saved = tl.scope(tool).save_data()
	var/datum/tech_scope/copy = new
	copy.load_data(tech_saved)
	smoke_check(copy.level_id == "smoke_steam" && HAS_TRAIT_FROM(copy, "printing", "books"), "a scope saves and loads its level and techs")
	qdel(tech_ear)
	qdel(tool)
	qdel(copy)
	tech_levels_instance = null
	core_hooks_instance = new /datum/core_hooks

	// Remote lookups.
	core_hooks_instance = new /datum/core_hooks/smoke_remote
	var/datum/region_directory/old_directory = region_directory_instance
	var/datum/region_directory/group = new
	group.region = "home"
	group.peers = list("north" = list("address" = "10.0.0.1:2001"), "south" = list("address" = "10.0.0.2:2002"), "east" = list("address" = "10.0.0.3:2003"))
	region_directory_instance = group
	var/group_token = "0123456789abcdef0123456789abcdef"
	var/datum/remote_lookup/smoke_home/home = new
	var/datum/remote_lookup/smoke_peer/north = new
	north.region_name = "north"
	var/datum/remote_lookup/smoke_peer/south = new
	south.region_name = "south"
	smoke_remote_peers = list("10.0.0.1:2001" = north, "10.0.0.2:2002" = south)
	var/obj/smoke_item/local_thing = new(locate(1, 1, 1))
	local_thing.name = "lantern"
	var/local_id = persistent_id_of(local_thing)
	var/list/found = home.read(local_id, list("name", "desc", "bad name"))
	smoke_check(found["state"] == "loaded" && found["region"] == "home" && found["fields"]["name"] == "lantern" && !("desc" in found["fields"]) && home.asks == 0, "a live thing is read here, with only the fields the game allows")
	smoke_check(isnull(home.read("north-abc-1", list("name"))) && home.asks == 0 && !home.configure("short"), "lookups stay off without a long enough group token")
	smoke_check(home.configure(group_token) && north.configure(group_token) && south.configure(group_token), "the group token turns lookups on")
	north.note_departed("north-abc-1", "south")
	south.held = list("north-abc-1" = list("name" = "Bo", "secret" = 5, "gear" = list(1)))
	found = home.read("north-abc-1", list("name", "secret"))
	smoke_check(found && found["state"] == "loaded" && found["region"] == "south" && found["fields"]["name"] == "Bo" && !("secret" in found["fields"]) && home.asks == 2, "a lookup starts at the region that made the id and follows where it went")
	smoke_check(home.where("north-abc-1") == "south" && home.asks == 3, "the region it was found in is asked first next time")
	smoke_check(home.read("north-zzz-9")["state"] == "gone" && home.read("west-abc-1") == null, "an unknown thing is gone and a lookup with no reachable region fails")
	north.note_departed("north-loop-1", "south")
	south.note_departed("north-loop-1", "north")
	var/asks_before = home.asks
	found = home.read("north-loop-1")
	smoke_check(found && found["state"] == "moved" && home.asks - asks_before == 2, "a loop of forward records stops instead of going round")
	home.note_departed("home-gone-1", "south")
	south.held["home-gone-1"] = list("name" = "Cy")
	smoke_check(home.where("home-gone-1") == "south" && home.save_data()["home-gone-1"] == "south", "a thing that left here is followed from this world's own forward record")
	var/datum/remote_lookup/reloaded = new
	reloaded.load_data(home.save_data())
	reloaded.note_arrived("home-gone-1")
	smoke_check(reloaded.forwards["north-loop-1"] == null && !reloaded.forwards["home-gone-1"] && reloaded.save_data().len == 0, "forward records save, load, and clear when the thing comes back")
	group.peers["east"] = list("address" = "10.0.0.3:2003")
	smoke_check(isnull(home.ask_region("east", "x-1", list())) && isnull(home.ask_region("nowhere", "x-1", list())), "a region that doesn't answer or isn't in the group gives no answer")
	for (var/i in 1 to 5)
		north.topic(list("id" = "north-abc-1", "token" = "wrong"), "10.9.9.9:1")
	var/list/locked = north.topic(list("id" = "north-abc-1", "token" = group_token), "10.9.9.9:1")
	var/list/other_host = north.topic(list("id" = "north-zzz-1", "token" = group_token), "10.9.9.8:1")
	smoke_check(locked["error"] == "Locked out." && other_host["state"] == "gone", "five bad tokens lock out that host only")
	north.locked_until["10.9.9.9"] = world.time - 1
	var/list/unlocked = north.topic(list("id" = "north-zzz-1", "token" = group_token), "10.9.9.9:1")
	smoke_check(unlocked["state"] == "gone" && !north.locked_until["10.9.9.9"] && !north.failures["10.9.9.9"], "a remote_lookup lockout expires and clears on a valid token")
	north.topic(list("id" = "north-zzz-1", "token" = "wrong"), "10.9.9.7:1")
	north.topic(list("id" = "north-zzz-1", "token" = group_token), "10.9.9.7:1")
	smoke_check(!north.failures["10.9.9.7"] && north.configure("  [group_token]\n") && north.token == group_token, "a valid remote_lookup token clears failures and configure trims tokens")
	smoke_check(home.clean_fields(list("name", "a b", "x;y", "name", 5)).len == 1, "field names are checked and deduplicated")
	qdel(local_thing)
	// Remote lookup routes through loopback tunnel_address when valid, keeping legacy address intact when unset.
	group.peers["north"] = list("address" = "10.0.0.1:2001", "tunnel_address" = "127.0.0.1:45200", "mesh_peer_id" = "node-n.mesh")
	smoke_remote_peers = list("127.0.0.1:45200" = north, "10.0.0.2:2002" = south)
	smoke_check(home.peer_target("north") == "127.0.0.1:45200" && home.peer_target("south") == "10.0.0.2:2002", "remote_lookup targets tunnel_address when set and keeps legacy address otherwise")
	north.held = list("north-tun-1" = list("name" = "Tunneled"))
	found = home.read("north-tun-1", list("name"))
	smoke_check(found && found["state"] == "loaded" && found["fields"]["name"] == "Tunneled" && home.last_address == "127.0.0.1:45200", "remote_lookup queries peer through loopback tunnel_address")
	group.peers["north"]["tunnel_address"] = "192.0.2.10:45200"
	smoke_check(home.peer_target("north") == "10.0.0.1:2001", "remote_lookup ignores invalid non-loopback tunnel_address")
	smoke_remote_peers = null
	region_directory_instance = old_directory
	core_hooks_instance = new /datum/core_hooks

	// Unloaded store HTTP client.
	var/store_token = "fedcba9876543210fedcba9876543210"
	var/datum/smoke_http_store/http_srv = new
	http_srv.expected_token = store_token
	var/datum/unloaded_store/http_store = new
	http_store.http_transport = CALLBACK(http_srv, TYPE_PROC_REF(/datum/smoke_http_store, handle))
	smoke_check(!http_store.is_ready() && !http_store.put_object("items/a.json", "{\"n\":1}") && isnull(http_store.get_object("items/a.json")) && !http_store.delete_object("items/a.json") && http_srv.calls == 0, "unconfigured unloaded_store fails closed without calling transport")
	smoke_check(!http_store.configure(45300, "short") && http_store.last_error == "invalid_token" && !http_store.is_ready(), "unloaded_store refuses short tokens")
	smoke_check(!http_store.configure(80, store_token) && http_store.last_error == "invalid_port", "unloaded_store refuses privileged port")
	smoke_check(!http_store.configure(45300.5, store_token) && http_store.last_error == "invalid_port", "unloaded_store refuses non-integer port")
	smoke_check(!http_store.configure(45300, store_token, 0) && http_store.last_error == "invalid_max_payload_bytes", "unloaded_store refuses zero payload cap")
	smoke_check(!http_store.configure(45300, store_token, 5000000) && http_store.last_error == "invalid_max_payload_bytes", "unloaded_store refuses oversized payload cap")
	http_store.host = "192.0.2.10"
	smoke_check(!http_store.configure(45300, store_token) && http_store.last_error == "non_loopback_host", "unloaded_store refuses non-loopback host on configure")
	http_store.host = "127.0.0.1"
	smoke_check(unloaded_store_loopback_url_valid("http://127.0.0.1:45300/objects/a") && !unloaded_store_loopback_url_valid("http://192.0.2.10:45300/objects/a") && !unloaded_store_loopback_url_valid("http://127.0.0.1.evil.example:45300/objects/a") && !unloaded_store_loopback_url_valid("http://127.0.0.1:45300@evil.example/objects/a") && !unloaded_store_loopback_url_valid("https://127.0.0.1:45300/objects/a") && !unloaded_store_loopback_url_valid("http://127.0.0.1:0/objects/a"), "unloaded_store loopback URL validation blocks non-loopback and lookalikes")
	smoke_check(http_store.configure(45300, "[store_token]\n", 64) && http_store.is_ready(), "unloaded_store configures with trimmed valid token and payload cap")
	var/overlong_key = ""
	for (var/i in 1 to 129)
		overlong_key += "k"
	var/bad_key_hit = FALSE
	for (var/bad_key in list("", "../secret", "a/../b", "/leading", "dir\\file", "Upper", "with space", overlong_key))
		if (http_store.put_object(bad_key, "{\"ok\":1}") || !isnull(http_store.get_object(bad_key)) || http_store.delete_object(bad_key))
			bad_key_hit = TRUE
	smoke_check(!bad_key_hit && http_srv.calls == 0 && http_store.last_error == "invalid_key", "unloaded_store rejects invalid and traversal keys without calling transport")
	var/big_payload = "{\"pad\":\""
	for (var/i in 1 to 64)
		big_payload += "x"
	big_payload += "\"}"
	smoke_check(!http_store.put_object("items/big.json", big_payload) && http_store.last_error == "payload_too_large" && http_srv.calls == 0, "unloaded_store rejects oversized payloads without calling transport")
	smoke_check(!http_store.put_object("items/bad.json", "not json") && http_store.last_error == "invalid_json" && !http_store.put_object("items/empty.json", "") && http_store.last_error == "invalid_payload" && http_srv.calls == 0, "unloaded_store rejects empty and invalid JSON payloads")
	http_store.host = "192.0.2.10"
	smoke_check(!http_store.is_ready() && !http_store.put_object("items/a.json", "{\"n\":1}") && http_srv.calls == 0 && http_store.last_error == "not_ready", "unloaded_store fails closed if host is changed to non-loopback after configure")
	http_store.host = "127.0.0.1"
	var/sample_payload = "{\"name\":\"crate\",\"qty\":3}"
	smoke_check(http_store.put_object("items/crate_1-v2.json", sample_payload) && http_srv.last_method == "PUT" && findtext(http_srv.last_url, "http://127.0.0.1:45300/objects/") == 1, "unloaded_store PUT stores object over loopback HTTP")
	smoke_check(http_store.get_object("items/crate_1-v2.json") == sample_payload && http_srv.last_method == "GET", "unloaded_store GET returns stored payload from envelope")
	http_srv.raw_get = TRUE
	smoke_check(http_store.get_object("items/crate_1-v2.json") == sample_payload, "unloaded_store GET accepts raw JSON body")
	http_srv.raw_get = FALSE
	smoke_check(isnull(http_store.get_object("items/missing.json")) && http_store.last_error == "request_refused", "unloaded_store GET returns null on missing key refusal")
	smoke_check(http_store.delete_object("items/crate_1-v2.json") && http_srv.last_method == "DELETE" && isnull(http_store.get_object("items/crate_1-v2.json")), "unloaded_store DELETE removes stored object")
	smoke_check(!http_store.delete_object("items/crate_1-v2.json") && !findtext(http_store.last_error, store_token) && !findtext(http_store.last_error, "crate"), "unloaded_store fails closed on missing delete without leaking token or payload")
	// Also verify default core_hooks().http_request fallback when http_transport is unset.
	var/datum/core_hooks/smoke_http/http_hooks = new
	http_hooks.server = http_srv
	core_hooks_instance = http_hooks
	http_store.http_transport = null
	smoke_check(http_store.put_object("items/hook.json", "{\"h\":1}") && http_store.get_object("items/hook.json") == "{\"h\":1}" && http_store.delete_object("items/hook.json"), "unloaded_store falls back to core_hooks().http_request when http_transport is unset")
	http_store.http_transport = CALLBACK(http_srv, TYPE_PROC_REF(/datum/smoke_http_store, handle))
	http_srv.raw_reply = ""
	smoke_check(isnull(http_store.get_object("items/empty.json")) && http_store.last_error == "transport_error", "unloaded_store GET sets transport_error on empty response")
	// Keep raw payload within 64 bytes while its JSON-encoded envelope exceeds 64 bytes.
	var/small_quoted = "{\"a\":\""
	for (var/i in 1 to 26)
		small_quoted += "\\\""
	small_quoted += "\"}"
	http_srv.raw_reply = json_encode(list("ok" = TRUE, "payload_json" = small_quoted))
	smoke_check(length(small_quoted) <= 64 && length(http_srv.raw_reply) > 64 && http_store.get_object("items/quoted.json") == small_quoted, "unloaded_store GET enforces max_payload_bytes after unwrapping envelope")
	for (var/raw_body in list("{\"ok\":true,\"v\":1}", "{\"ok\":false,\"v\":1}", "\[\"ok\",1]"))
		http_srv.raw_reply = raw_body
		smoke_check(http_store.get_object("items/raw.json") == raw_body, "unloaded_store GET returns non-envelope JSON intact ([raw_body])")
	http_srv.raw_reply = "\[\"ok\"]"
	smoke_check(!http_store.put_object("items/a.json", "{\"n\":1}") && http_store.last_error == "bad_response" && !http_store.delete_object("items/a.json") && http_store.last_error == "bad_response", "unloaded_store PUT/DELETE reject non-associative array reply as bad_response")
	http_srv.raw_reply = null
	core_hooks_instance = new /datum/core_hooks

	// Markdown.
	var/datum/markdown/md = new
	smoke_check(md.render("**bold** and *it* `a<b`") == "<p><b>bold</b> and <i>it</i> <code>a&lt;b</code></p>", "Markdown makes bold, italic and inline code, escaping inside code")
	var/md_html = md.render("<script>alert(1)</script>\nuse crude_twine here")
	smoke_check(!findtext(md_html, "<script") && findtext(md_html, "&lt;script&gt;") && findtext(md_html, "crude_twine"), "Markdown escapes raw HTML and keeps underscores inside names")
	md_html = md.render("# Title\n- one\n2. two\n```\n<b>x</b>\n```")
	smoke_check(findtext(md_html, "<h1>Title</h1>") && findtext(md_html, "&bull; one") && findtext(md_html, "2. two") && findtext(md_html, "<pre>&lt;b&gt;x&lt;/b&gt;\n</pre>"), "Markdown makes headings, list lines and escaped code blocks")
	smoke_check(md.render("\[wiki](https://example.org/a)") == "<p><a href=\"https://example.org/a\">wiki</a></p>" && !findtext(md.render("\[x](javascript:alert(1))"), "<a"), "Markdown makes web links and leaves other schemes as text")
	smoke_check(md.render("**caf\u00e9** \u2014 \u65e5") == "<p><b>caf\u00e9</b> \u2014 \u65e5</p>", "Markdown keeps accented letters and other scripts whole")
	md.link_prefixes = list("https://civ13.github.io/")
	smoke_check(!findtext(md.render("\[wiki](https://example.org/a)"), "<a") && findtext(md.render("\[wiki](https://civ13.github.io/wiki)"), "<a href"), "link prefixes keep links to the game's own sites")
	md.max_length = 10
	smoke_check(isnull(md.render("much too long for this")) && player_help().answer_markup("a & b", "plain-v1") == "<pre>a &amp; b</pre>" && findtext(player_help().answer_markup("**hi**"), "<b>hi</b>"), "over-long text is refused and help answers become safe HTML by format")

	// Ask for Help.
	var/datum/player_help/smoke/help = new
	smoke_check(help.configure("help_spool") && help.root == "help_spool/", "Ask for Help turns on with a spool folder")
	smoke_check(!help.heartbeat_fresh() && help.ask("alice", "Alice", "How do I eat?") == "The helper is unavailable right now. Try again later.", "without a beating bridge, questions are refused")
	help.elsewhere = "read the smoke guide"
	smoke_check(findtext(help.ask("alice", "Alice", "How do I eat?"), "Try again later, or read the smoke guide."), "a refusal names where else to look")
	text2file(json_encode(list("enabled" = TRUE, "sequence" = "1", "conversation_protocol" = 1)), "help_spool/health.json")
	smoke_check(!help.available(), "a first heartbeat alone does not prove the bridge is alive")
	fdel("help_spool/health.json")
	text2file(json_encode(list("enabled" = TRUE, "sequence" = "2", "conversation_protocol" = 1)), "help_spool/health.json")
	smoke_check(help.available() && help.heartbeat_fresh() && isnull(help.account_key("Guest-123")) && length(help.account_key("Alice")) == 32, "a changing heartbeat means the bridge is up; guests have no account")
	smoke_check(findtext(help.ask("guest", "Guest-123", "hi"), "Sign in") && findtext(help.ask("alice", "Alice", " "), "1 through 500"), "guests and empty questions are refused")
	smoke_check(is_guest_account("Guest-W12") && !is_guest_account("Guestbook"), "an account whose name starts with guest is not a guest")
	text2file("left over", "help_spool/1.request.json")
	text2file("left over", "help_spool/1.ready")
	smoke_check(help.ask("alice", "Alice", "How do I eat?", list(list("question" = "hi", "answer" = "hello"))) == TRUE && fexists("help_spool/1.ready"), "a question is written to a free slot")
	var/list/sent = json_decode(file2text("help_spool/1.request.json"))
	smoke_check(sent["account"] == help.account_key("Alice") && sent["game_context"]["where"] == "smoke room" && sent["conversation"]["turns"].len == 1 && !findtext(file2text("help_spool/1.request.json"), "alice"), "the request carries a hashed account, the game's context and the conversation")
	smoke_check(findtext(help.ask("alice", "Alice", "And drink?"), "still pending"), "one question at a time per account")
	text2file(json_encode(list("id" = sent["id"], "status" = "ok", "answer" = "Use your mouth.", "render_protocol" = 1, "answer_format" = "plain-v1", "conversation_protocol" = 1)), "help_spool/1.response.json")
	help.poll()
	smoke_check(help.answers && help.answers[1][1] == "alice" && help.answers[1][3] == "Use your mouth." && help.answers[1][4] == "plain-v1" && help.answers[1][5] && !fexists("help_spool/1.ready"), "an answer reaches the asker and the slot is cleared")
	smoke_check(findtext(help.ask("alice", "Alice", "And drink?"), "faster"), "an account that just asked waits out its cooldown")
	smoke_check(help.ask("bob", "Bob", "Where am I?") == TRUE, "another account can ask")
	help.pending["1"]["deadline"] = world.time - 1
	help.poll()
	smoke_check(help.refusals && help.refusals[help.refusals.len][1] == "bob" && findtext(help.refusals[help.refusals.len][2], "too long") && help.refusals[help.refusals.len][4] == "timeout", "a question with no answer in time is refused")
	smoke_check(help.ask("carol", "Carol", "First?") == TRUE, "a third account can ask")
	sent = json_decode(file2text("help_spool/1.request.json"))
	smoke_check(islist(sent["conversation"]) && !length(sent["conversation"]["turns"]), "a first question asks the bridge to start a conversation")
	help.clear_slot(1)
	var/list/long_talk = list()
	for (var/i in 1 to 5)
		long_talk += list(list("question" = "q[i]", "answer" = "a[i]"))
	smoke_check(help.ask("dora", "Dora", "And then?", long_talk) == TRUE, "a follow-up can be sent")
	sent = json_decode(file2text("help_spool/1.request.json"))
	smoke_check(length(sent["conversation"]["turns"]) == 3 && sent["conversation"]["turns"][3]["question"] == "q5", "only the newest exchanges the bridge accepts are sent")
	text2file(json_encode(list("id" = sent["id"], "status" = "ok", "answer" = "No idea what you mean.")), "help_spool/1.response.json")
	help.poll()
	smoke_check(help.answers.len == 1 && help.dropped && help.dropped[1] == "dora" && findtext(help.refusals[help.refusals.len][2], "earlier conversation") && help.refusals[help.refusals.len][4] == "conversation_dropped", "an answer that ignored the conversation is dropped and the question given back")
	help.pending["1"] = list("account" = "x", "deadline" = world.time - 1)
	help.pending["2"] = list("id" = "y", "external" = TRUE, "deadline" = world.time - 1)
	help.poll()
	smoke_check(!help.pending["1"] && help.pending["2"], "a slot reserved but never sent is freed, and one another object reads is left to it")
	help.clear_slot(2)
	smoke_check(help.request_size(list("q" = "\u4e2d")) == length("{\"q\":\"\"}") + 6, "request sizes count escaped characters as the bridge does")

	// Discord links.
	var/datum/discord_link/smoke/dl = new
	smoke_check(!dl.configure("http://example.org:5000", "key") && !dl.configure("https://bot.example.org/hook/", "") && dl.configure("http://127.0.0.1:55555/webhook/", "key") && dl.endpoint == "http://127.0.0.1:55555/webhook/discord_verify", "only https or loopback addresses with a key are used")
	var/unsafe = null
	for (var/lookalike in list("http://127.0.0.1.evil.example/webhook", "http://localhost@evil.example/x", "https://user@evil.example/x", "http://192.168.0.5:55555/webhook/x", "ftp://127.0.0.1/x", "http://127.0.0.1:55555/webhook?key=x", ""))
		if (dl.endpoint_for(lookalike))
			unsafe = lookalike
	smoke_check(isnull(unsafe) && isnull(dl.endpoint_for(null)) && dl.endpoint_for("https://bot.example.org/hook/", "voice_roster") == "https://bot.example.org/hook/voice_roster", "an address that only looks like loopback, or carries a login or a query, is refused")
	smoke_check(dl.clean_code("abcd-efgh") == "ABCDEFGH" && isnull(dl.clean_code("ABCD-EFG0")) && isnull(dl.clean_code("short")), "codes are cleaned and checked against the bot's alphabet")
	smoke_check(!dl.verify("Guest-1", "ABCDEFGH")["ok"] && !dl.verify("carol", "nope")["ok"] && isnull(dl.last_body), "guests and malformed codes never reach the bot")
	var/list/linked = dl.verify("Carol", "abcd efgh")
	smoke_check(linked["ok"] && linked["message"] == "Linked." && json_decode(dl.last_body)["ckey"] == "carol", "a good code is checked with the bot for the signed-in account")
	smoke_check(!dl.verify("dave", "ABCDEFGH")["ok"] && !("dave" in dl.busy), "a failing HTTP client reads as no answer and does not leave the account stuck")
	smoke_check(!dl.verify("carol", "ABCDEFGJ")["ok"] && findtext(dl.verify("carol", "ABCDEFGJ")["message"], "Wait"), "an account waits between codes")
	dl.set_links(list("Carol" = "123456789"))
	smoke_check(dl.linked_id("carol") == "123456789" && findtext(dl.verify("carol", "ABCDEFGH")["message"], "already linked") && !dl.parse_answer("garbage")["ok"], "the link list answers who is linked, and a bad reply never reads as success")

	// Wave 2: discord_link extensions (snowflake/account validation, approved file loader, reverse lookup).
	smoke_check(is_discord_id("123456789012345678") && !is_discord_id("01234567890123456") && !is_discord_id("1234567890123456") && !is_discord_id(null), "is_discord_id validates 17-20 digit non-zero-leading snowflakes")
	smoke_check(is_discord_account_key("d:123456789012345678") && !is_discord_account_key("123456789012345678") && !is_discord_account_key("d:01234567890123456"), "is_discord_account_key validates d:<snowflake> account keys")
	text2file("# comment\n\nAlice = 123456789012345678\nbad line\nBob = 223456789012345678", "smoke_approved.txt")
	smoke_check(dl.load_approved_file("smoke_approved.txt", FALSE, FALSE) == 2 && dl.linked_id("alice") == "123456789012345678" && dl.linked_id("bob") == "223456789012345678", "load_approved_file(strict=FALSE) skips comments and malformed lines")
	dl.links = list()
	smoke_check(dl.load_approved_file("smoke_approved.txt", FALSE, FALSE) == 0 && dl.load_approved_file("smoke_approved.txt", TRUE, FALSE) == 2 && dl.linked_id("alice") == "123456789012345678", "load_approved_file skips unchanged files unless force=TRUE")
	fdel("smoke_approved.txt")
	text2file("# comment\nCarol = 323456789012345678", "smoke_approved_strict.txt")
	smoke_check(isnull(dl.load_approved_file("smoke_approved_strict.txt", TRUE, TRUE)) && dl.linked_id("alice") == "123456789012345678", "load_approved_file(strict=TRUE) fails closed on comment/malformed row")
	fdel("smoke_approved_strict.txt")
	text2file("Carol = 323456789012345678\nDave = 323456789012345678", "smoke_approved_strict.txt")
	smoke_check(isnull(dl.load_approved_file("smoke_approved_strict.txt", TRUE, TRUE)) && dl.linked_id("alice") == "123456789012345678", "load_approved_file(strict=TRUE) fails closed on duplicate discord ids")
	fdel("smoke_approved_strict.txt")
	text2file("Carol = 323456789012345678\nDave = 423456789012345678", "smoke_approved_strict.txt")
	smoke_check(dl.load_approved_file("smoke_approved_strict.txt", FALSE, TRUE) == 2 && dl.ckey_for_discord_id("323456789012345678") == "carol" && dl.ckey_for_discord_id("d:423456789012345678") == "dave" && isnull(dl.ckey_for_discord_id("999999999999999999")), "load_approved_file(strict=TRUE) loads valid rows and ckey_for_discord_id resolves both formats")
	smoke_check(dl.resolve_account_ckey("d:323456789012345678") == "carol" && dl.resolve_account_ckey("d:999999999999999999") == "d:999999999999999999" && dl.resolve_account_ckey("Alice_1") == "alice1" && isnull(dl.resolve_account_ckey("")), "resolve_account_ckey resolves linked discord accounts and leaves unlinked ones intact")
	fdel("smoke_approved_strict.txt")

	// Discord bridge.
	var/datum/discord_bridge/smoke/br = new
	smoke_check(!br.send("oocmessage", list("ckey" = "a")) && !br.configure("http://127.0.0.1:55555/webhook/test", "") && br.configure("http://127.0.0.1:55555/webhook/test", "k&y"), "the bridge stays off without an address and key")
	smoke_check(!br.send("Bad Method!", list()) && br.send("oocmessage", list("ckey" = "alice", "message" = "a & b")), "only routable method names are sent")
	sleep(1)
	var/sent_query = length(br.delivered) ? br.delivered[1] : ""
	var/list/sent_params = params2list(copytext(sent_query, findtext(sent_query, "?") + 1))
	smoke_check(br.sent == 1 && sent_params["key"] == "k&y" && sent_params["method"] == "oocmessage", "a request carries the key and method")
	var/list/sent_data = json_decode(sent_params["data"] || "{}")
	smoke_check(sent_data["message"] == "a & b" && sent_data["region"] == "smoke", "a request carries its data and the game's context")
	br.send("broken", list())
	br.send("oocmessage", list("ckey" = "bob", "message" = "after"))
	sleep(1)
	smoke_check(!br.running && br.failed == 1 && br.sent == 2, "a request that breaks the HTTP client is lost without holding up the ones behind it")
	br.record_dir = "bridge_records/"
	br.on_record("smoke", br, TYPE_PROC_REF(/datum/discord_bridge/smoke, took_record), 3)
	text2file("Mod:::alice:::resolved\nbroken line\nAdmin:::bob:::closed:::extra[ascii2text(13)]\n", "bridge_records/discord2smoke.txt")
	smoke_check(br.poll() == 1 && br.records_seen.len == 1 && br.records_seen[1][2] == "alice" && !fexists("bridge_records/discord2smoke.txt"), "only records with the right field count reach their handler and the file is removed")
	smoke_check(br.poll() == 0, "a missing record file is nothing to do")
	// Backoff on repeated bot failures and reset on recovery.
	var/datum/discord_bridge/smoke/br_bo = new
	br_bo.configure("http://127.0.0.1:55555/webhook/test", "k&y")
	br_bo.backoff_base_ds = 2
	br_bo.backoff_max_ds = 8
	br_bo.backoff_threshold = 2
	br_bo.fail_deliver = TRUE
	br_bo.send("oocmessage", list("n" = 1))
	br_bo.send("oocmessage", list("n" = 2))
	br_bo.send("oocmessage", list("n" = 3))
	sleep(1)
	smoke_check(br_bo.consecutive_failures >= 2 && br_bo.backoff_delay() >= 2 && findtext(br_bo.summary(), "backoff"), "discord_bridge enters backoff after repeated consecutive failures")
	br_bo.fail_deliver = FALSE
	sleep(6)
	smoke_check(br_bo.consecutive_failures == 0 && br_bo.backoff_delay() == 0 && !findtext(br_bo.summary(), "backoff") && br_bo.sent >= 1, "discord_bridge clears backoff once delivery succeeds")
	// Variable-field record registration and locked-file replay protection.
	br.on_record("varlen", br, TYPE_PROC_REF(/datum/discord_bridge/smoke, took_varlen), 3, 4)
	br.lock_record_delete = TRUE
	text2file("a:::b:::c\nonly:::two\nx:::y:::z:::notice[ascii2text(13)]\n1:::2:::3:::4:::5\n", "bridge_records/discord2varlen.txt")
	smoke_check(br.poll() == 2 && length(br.varlen_seen) == 2 && br.varlen_seen[2][4] == "notice", "variable-field on_record accepts min..max fields and strips CR")
	smoke_check(br.poll() == 0 && length(br.varlen_seen) == 2, "locked record file does not replay already-delivered lines")
	text2file("p:::q:::r\n", "bridge_records/discord2varlen.txt")
	smoke_check(br.poll() == 1 && length(br.varlen_seen) == 3 && br.varlen_seen[3][1] == "p", "appended lines on a locked record file deliver once without duplicating prior lines")
	br.lock_record_delete = FALSE
	smoke_check(br.poll() == 0 && !fexists("bridge_records/discord2varlen.txt"), "unlocking deletes the consumed record file cleanly")
	br.forget_record("varlen")
	// Wave 2: discord_bans and player_notice payload helpers.
	smoke_check(discord_ban_minutes("30 mins") == 30 && discord_ban_minutes("2 hours") == 120 && discord_ban_minutes("1 day") == 1440 && discord_ban_minutes("1 week") == 10080 && discord_ban_minutes("1 month") == 43200 && discord_ban_minutes("1 year") == 525600 && discord_ban_minutes("999 years") == 0 && discord_ban_minutes("permanent") == 0 && isnull(discord_ban_minutes("bogus")) && isnull(discord_ban_minutes(null)), "discord_ban_minutes parses units, permanent bans, and rejects invalid text")
	var/datum/discord_ban_store/smoke/bs = new
	fdel(bs.path)
	smoke_check(bs.add("Alice", "1 hour", "Rule <b>1</b>", "Mod") && bs.add("Bob", "permanent", "Grief", "Admin") && !bs.add("Eve", "bad dur", "x", "Mod") && bs.invalid_seen == 1 && bs.bans_seen == 2, "discord_ban_store adds valid bans and rejects invalid durations")
	var/list/refuse_alice = bs.refusal("alice")
	var/list/refuse_bob = bs.refusal("bob")
	smoke_check(refuse_alice["reason"] == "banned" && findtext(refuse_alice["desc"], "&lt;b&gt;") && findtext(refuse_alice["desc"], "1 hour") && findtext(refuse_bob["desc"], "It is permanent."), "discord_ban_store formats refusal payloads and escapes untrusted text")
	var/datum/discord_ban_store/smoke/bs_reload = new
	smoke_check(bs_reload.load() && bs_reload.active("alice") && bs_reload.active("bob"), "discord_ban_store round-trips bans through JSON on disk")
	bs_reload.bans["alice"]["until"] = discord_ban_now() - 1
	smoke_check(isnull(bs_reload.active("alice")) && !("alice" in bs_reload.bans) && bs_reload.remove("bob", "Admin") && !bs_reload.remove("bob", "Admin") && bs_reload.unbans_seen == 1, "discord_ban_store prunes expired bans and removes active ones")
	var/datum/discord_ban_store/smoke/bs_pruned = new
	smoke_check(bs_pruned.load() && !bs_pruned.active("alice") && !bs_pruned.active("bob"), "discord_ban_store persists pruned and removed bans")
	fdel(bs.path)
	text2file("{not json", bs.path)
	var/datum/discord_ban_store/smoke/bs_bad = new
	smoke_check(!bs_bad.load() && !length(bs_bad.bans), "discord_ban_store fails closed on corrupt JSON")
	fdel(bs.path)
	smoke_check(bs.register_ban_records(br), "register_ban_records binds discord2ban and discord2unban handlers")
	text2file("Mod:::charlie:::2 days:::Spam\n", "bridge_records/discord2ban.txt")
	smoke_check(br.poll() == 1 && bs.active("charlie"), "discord2ban record adds active ban")
	text2file("Mod:::charlie\n", "bridge_records/discord2unban.txt")
	smoke_check(br.poll() == 1 && isnull(bs.active("charlie")), "discord2unban record removes active ban")
	fdel(bs.path)
	var/list/notice_a = discord_player_notice_payload("alice", "raid", "<b>Alert</b>!", "North", 2, list("raid", "trade"))
	var/list/notice_d = discord_player_notice_payload("d:123456789012345678", "raid", "Ping")
	smoke_check(notice_a && notice_a["ckey"] == "alice" && notice_a["text"] == "Alert!" && notice_a["land"] == "North" && notice_a["slot"] == 2 && notice_d && notice_d["ckey"] == "d:123456789012345678", "discord_player_notice_payload builds validated payloads for ckeys and d: keys")
	smoke_check(isnull(discord_player_notice_payload("alice", "other", "Hi", null, null, list("raid"))) && isnull(discord_player_notice_payload("Bad Key!", "raid", "Hi")) && isnull(discord_player_notice_payload("alice", "raid", "   ")), "discord_player_notice_payload rejects invalid kinds, account keys, and empty messages")
	var/datum/smoke_ear/gone_handler = new
	br.on_record("gone", gone_handler, TYPE_PROC_REF(/datum/smoke_ear, count), 1)
	del(gone_handler)
	text2file("one\n", "bridge_records/discord2gone.txt")
	smoke_check(br.poll() == 0 && fexists("bridge_records/discord2gone.txt"), "a deleted non-global record handler leaves the record file untouched")
	fdel("bridge_records/discord2gone.txt")
	br.forget_record("gone")

	// Discord tickets (over the bridge above).
	discord_bridge_instance = br
	br.delivered = null
	var/datum/discord_tickets/smoke/tk = new
	var/datum/discord_ticket/ticket = tk.note("Alice", "Alice", "ahelp", "Alice", "I'm stuck")
	smoke_check(ticket && ticket.id == "r9-1" && ticket.state == "open" && tk.note("alice", "Alice", "ahelp", "Mod", "Coming", TRUE) == ticket, "an admin help opens a ticket and replies join it")
	smoke_check(isnull(tk.note("bob", "Bob", "ahelp", "Mod", "Hi", TRUE, FALSE)), "a staff line never opens a ticket on its own")
	sleep(1)
	var/list/first_event = json_decode(params2list(copytext(br.delivered[1], findtext(br.delivered[1], "?") + 1))["data"])
	smoke_check(br.delivered.len == 2 && first_event["event"] == "open" && first_event["id"] == "r9-1" && first_event["staff_online"] == 2 && first_event["region"] == "smoke", "ticket events reach the bot with the ticket id and staff count")
	text2file("Mod:::alice:::resolved:::r9-0\n", "bridge_records/discord2ticket.txt")
	br.poll()
	smoke_check(ticket.state == "open", "a close for another ticket id is ignored")
	text2file("Mod:::alice:::resolved:::r9-1\n", "bridge_records/discord2ticket.txt")
	br.poll()
	smoke_check(ticket.state == "resolved" && ticket.closed_by == "Mod (Discord)" && br.delivered.len == 2 && length(tk.told) == 2, "a close from Discord closes its ticket, tells the player and staff, and is not echoed back")
	smoke_check(tk.note("alice", "Alice", "ahelp", "Alice", "Still stuck") == ticket && ticket.state == "open", "a player writing again soon reopens their ticket")
	ticket.last_activity = world.time - tk.idle_time - 1
	smoke_check(isnull(tk.ticket_of("alice")) && ticket.state == "expired" && !tk.close("alice", "Mod"), "an idle ticket expires and can no longer be closed")

	// Discord voice.
	var/datum/discord_voice/vc = new
	var/voice_key = "abcdefghijklmnopqrstuvwxyz012345"
	smoke_check(!vc.configure("http://example.org/webhook", "k") && vc.configure("http://127.0.0.1:55555/webhook/test", "k", "https://bot.example.org/voice") && vc.roster_url == "http://127.0.0.1:55555/webhook/test/voice_roster" && vc.token_url == "https://bot.example.org/voice", "voice rosters go only to https or loopback, beside the token address")
	smoke_check(vc.key_from_topic("civ13_voice=[voice_key]") == voice_key && isnull(vc.key_from_topic("civ13_voice=short")) && isnull(vc.key_from_topic("civ13_voice=[voice_key]!!")), "only well-formed voice keys are taken from a join link")
	smoke_check(vc.volume_at(1) == 100 && vc.volume_at(4) == 75 && vc.volume_at(10) == 30 && vc.volume_at(11) == 0, "voices get quieter with distance and stop at the range")
	smoke_check(vc.take_ids(json_encode(list("ids" = list("alice" = "123456789012345678", "Bad Key" = "1", "bob" = "x")))) && vc.ids.len == 1 && !vc.take_ids("nope") && vc.ids.len == 1, "the bot's ids are taken only when valid")
	var/datum/smoke_reader/voiced = new
	vc.attach(voiced, voice_key)
	vc.attach(voiced, "[voice_key]new")
	smoke_check(vc.key_of(voiced) == "[voice_key]new" && vc.clients_by_key.len == 1 && !vc.eligible(null), "a client that joins again with a new voice key keeps the new one")
	voiced.ckey = "alice"
	smoke_check(length(vc.roster()) == 1 && isnull(vc.roster()[1]["age"]), "a player whose join link confirms no age is listed without one")
	vc.attach(voiced, voice_key, vc.age_from_topic("civ13_voice=[voice_key]&civ13_age=1"))
	smoke_check(vc.roster()[1]["age"] == 1 && !vc.age_from_topic("civ13_age=true") && !vc.age_from_topic(null), "only civ13_age=1 confirms Discord's minimum age, and the roster passes it on")
	vc.detach(voiced)
	smoke_check(!vc.clients_by_key && !vc.keys_by_client && !vc.poll_ids && !vc.of_age, "leaving voice forgets the client")
	deltimer(vc.roster_timer)
	vc.roster_timer = null
	smoke_check(vc.handle_topic(list("civ13_voice_state" = "zz")) == "" && findtext(vc.handle_topic(list("civ13_voice_state" = vc.poll_id(voice_key))), "\"ready\":-1"), "a malformed poll gets nothing and an unknown key is told it is not attached")
	vc.roster_tick()
	sleep(1)
	smoke_check(isnull(vc.last_roster) && !vc.roster_busy, "a roster the bot did not answer is sent again on the next tick")
	var/default_body = vc.roster_body()
	smoke_check(default_body == "{\"v\":1,\"members\":\[]}" && !("world" in json_decode(default_body)), "default voice roster payload omits world")
	var/datum/discord_voice/smoke_world/wvc = new
	var/list/world_payload = json_decode(wvc.roster_body())
	wvc.world_id = ""
	smoke_check(world_payload["v"] == 1 && islist(world_payload["members"]) && world_payload["world"] == "smoke-world" && !("world" in json_decode(wvc.roster_body())), "roster_world() adds non-empty world to the voice roster payload and omits empty text")
	var/datum/core_hooks/voice_old_hooks = core_hooks_instance
	core_hooks_instance = new /datum/core_hooks/smoke
	var/datum/discord_voice/smoke/svc = new
	var/mob/smoke_traveller/listener = new(locate(2, 2, 1))
	listener.storey = 0
	var/mob/smoke_traveller/same_floor = new(locate(3, 2, 1))
	same_floor.name = "123456789012345671"
	same_floor.storey = 0
	var/mob/smoke_traveller/other_floor = new(locate(2, 2, 1))
	other_floor.name = "123456789012345672"
	other_floor.storey = 1
	var/list/heard_voice = svc.audible(listener)
	smoke_check((same_floor.name in heard_voice) && !(other_floor.name in heard_voice), "voice audible() filters speakers on another storey")
	qdel(listener)
	qdel(same_floor)
	qdel(other_floor)
	core_hooks_instance = voice_old_hooks

	// Wave 2: discord_voice controls & voice_matrix.
	var/list/default_state = json_decode(vc.state(voice_key))
	var/list/default_vc_body = json_decode(vc.roster_body())
	smoke_check(!("mode" in default_state) && !("muffle" in default_state) && !("self_mute" in default_state) && !("matrix" in default_vc_body), "discord_voice preserves default state and roster payloads when opt-in flags are FALSE")
	var/datum/discord_voice/smoke_controls/cvc = new
	cvc.configure("http://127.0.0.1:55555/webhook/test", "k")
	var/datum/smoke_reader/vc_c1 = new
	vc_c1.ckey = "alice"
	var/datum/smoke_reader/vc_c2 = new
	vc_c2.ckey = "bob"
	var/mob/smoke_traveller/vc_m1 = new(locate(1, 1, 1))
	vc_m1.smoke_did = "123456789012345671"
	vc_m1.smoke_team = "red"
	vc_m1.smoke_client_key = "[voice_key]a"
	var/mob/smoke_traveller/vc_m2 = new(locate(3, 1, 1))
	vc_m2.smoke_did = "123456789012345672"
	vc_m2.smoke_team = "red"
	vc_m2.smoke_client_key = "[voice_key]b"
	vc_c1.mob = vc_m1
	vc_c2.mob = vc_m2
	cvc.attach(vc_c1, "[voice_key]a")
	cvc.attach(vc_c2, "[voice_key]b")
	cvc.take_ids(json_encode(list("ids" = list("alice" = "123456789012345671", "bob" = "123456789012345672"))))
	smoke_check(cvc.set_mode("[voice_key]a", "whisper") && cvc.mob_speak_range(vc_m1) == DISCORD_VOICE_WHISPER_RANGE && cvc.set_mode("[voice_key]a", "shout") && cvc.mob_speak_range(vc_m1) == DISCORD_VOICE_SHOUT_RANGE && !cvc.set_mode("[voice_key]a", "yell"), "discord_voice mode controls update speak ranges and reject unknown modes")
	smoke_check(cvc.set_self_mute("[voice_key]a", TRUE) && cvc.is_self_muted("[voice_key]a") && cvc.set_self_deaf("[voice_key]a", TRUE) && cvc.is_self_deafened("[voice_key]a"), "discord_voice tracks self_mute and self_deaf")
	smoke_check(cvc.set_in_game_volume("[voice_key]a", 250) && cvc.volume_of("[voice_key]a") == 200 && cvc.set_in_game_volume("[voice_key]a", -10) && cvc.volume_of("[voice_key]a") == 0 && cvc.set_in_game_volume("[voice_key]a", 135) && cvc.volume_of("[voice_key]a") == 135, "discord_voice clamps in_game_volume to 0..200")
	// Virtual (web-client) mob voice attachment, PTT state, speaker_id, roster, and cleanup.
	var/datum/discord_voice/vvc = new
	vvc.enable_voice_controls = TRUE
	vvc.enable_voice_matrix = TRUE
	var/mob/smoke_traveller/vmob1 = new(locate(2, 2, 1))
	var/mob/smoke_traveller/vmob2 = new(locate(3, 2, 1))
	var/vkey1 = "[voice_key]v1"
	var/vkey2 = "[voice_key]v2"
	smoke_check(!vvc.attach_mob(vmob1, "bad!ckey", vkey1, TRUE) && !vvc.attach_mob(vmob1, "guest123", vkey1, TRUE) && !vvc.attach_mob(vmob1, "d12345678901234567", "short", TRUE), "attach_mob rejects malformed ckey, guest accounts, and short keys")
	smoke_check(vvc.attach_mob(vmob1, "d12345678901234567", vkey1, TRUE) && vvc.attach_mob(vmob2, "alice", vkey2, TRUE) && !vvc.attach_mob(vmob2, "bob", vkey1, TRUE), "attach_mob links distinct web mobs and rejects duplicate keys")
	vvc.take_ids(json_encode(list("ids" = list("d12345678901234567" = "123456789012345678", "alice" = "123456789012345679"))))
	smoke_check(vvc.speaker_id(vmob1) == "123456789012345678" && vvc.speaker_id(vmob2) == "123456789012345679", "speaker_id resolves virtual web mobs")
	smoke_check(vvc.set_mob_holding(vmob1, "talk", TRUE) && vvc.set_mob_holding(vmob1, "team_talk", TRUE) && !vvc.set_mob_holding(vmob1, "nope", TRUE), "set_mob_holding updates talk/team_talk flags and rejects unknown actions")
	var/list/vstate = json_decode(vvc.state(vkey1))
	smoke_check(vstate["me"] == "123456789012345678" && vstate["talk"] == 1 && vstate["hear"]["123456789012345679"] == 100, "virtual web mob state includes talk and nearby speakers")
	var/list/vroster = vvc.roster()
	smoke_check(length(vroster) == 2 && vroster[1]["age"] == 1 && length(vvc.voice_matrix()) == 2, "virtual web mobs appear in voice roster and pairwise routing matrix")
	vvc.detach_mob(vmob1)
	vvc.detach_mob(vmob2)
	smoke_check(!vvc.virtual_by_key && !vvc.virtual_keys_by_mob && !vvc.poll_ids, "detach_mob clears virtual voice tables cleanly")
	if (vvc.roster_timer)
		deltimer(vvc.roster_timer)
		vvc.roster_timer = null
	qdel(vmob1)
	qdel(vmob2)
	var/obj/smoke_item/vc_wall = new(locate(2, 1, 1))
	vc_wall.opacity = 1
	cvc.muffle_pct = 65
	cvc.radio_map = list()
	var/list/muffled_detail = cvc.audible_detailed(vc_m1)
	smoke_check(muffled_detail["muffle"]["123456789012345672"] == 65 && muffled_detail["hear"]["123456789012345672"] > 0, "discord_voice applies wall_muffle when line of sight is occluded within occluded_range")
	cvc.held_actions = list("[voice_key]a:talk" = 1, "[voice_key]a:radio_talk" = 1, "[voice_key]b:team_talk" = 1)
	var/list/opt_state = json_decode(cvc.state("[voice_key]a"))
	smoke_check(opt_state["mode"] == "shout" && opt_state["self_mute"] == 1 && opt_state["self_deaf"] == 1 && opt_state["in_game_volume"] == 135 && opt_state["radio_talk"] == 1 && opt_state["radio_freq"] == "145.9" && opt_state["muffle"]["123456789012345672"] == 65, "discord_voice emits opted-in control fields in state()")
	var/list/mat_p = cvc.voice_matrix()
	var/saw_prox_ba = FALSE
	var/saw_team_ba = FALSE
	var/saw_prox_ab = FALSE
	var/saw_team_ab = FALSE
	for (var/list/edge in mat_p)
		if (edge["s"] == "bob" && edge["l"] == "alice" && edge["c"] == "p" && edge["m"] == 65 && edge["g"] > 0)
			saw_prox_ba = TRUE
		if (edge["s"] == "bob" && edge["l"] == "alice" && edge["c"] == "t" && edge["g"] == 100)
			saw_team_ba = TRUE
		if (edge["s"] == "alice" && edge["l"] == "bob" && edge["c"] == "p" && edge["m"] == 65 && edge["g"] > 0)
			saw_prox_ab = TRUE
		if (edge["s"] == "alice" && edge["l"] == "bob" && edge["c"] == "t" && edge["g"] == 100)
			saw_team_ab = TRUE
	smoke_check(DISCORD_VOICE_MATRIX_MAX == 128 && saw_prox_ba && saw_team_ba && saw_prox_ab && saw_team_ab, "voice_matrix emits flat ckey edges for proximity and team channels simultaneously without requiring held team_talk")
	cvc.radio_map = list("123456789012345672" = 90)
	var/list/mat_body = json_decode(cvc.roster_body())
	var/list/mat_r = mat_body["matrix"]
	var/saw_radio_ba = FALSE
	var/saw_prox_with_radio_ba = FALSE
	for (var/list/edge in mat_r)
		if (edge["s"] == "bob" && edge["l"] == "alice" && edge["c"] == "r" && edge["g"] == 90)
			saw_radio_ba = TRUE
		if (edge["s"] == "bob" && edge["l"] == "alice" && edge["c"] == "p" && edge["g"] > 0)
			saw_prox_with_radio_ba = TRUE
	smoke_check(mat_body["gen"] >= 1 && saw_radio_ba && saw_prox_with_radio_ba, "voice_matrix emits radio alongside proximity in flat ckey format and roster_body includes gen")
	// Vehicle / container interior hearing via voice_turf().
	var/obj/smoke_item/vc_pod = new(locate(1, 1, 1))
	vc_m1.loc = vc_pod
	var/list/pod_hear = cvc.audible_detailed(vc_m1)
	smoke_check(pod_hear["hear"]["123456789012345672"] > 0, "audible_detailed resolves voice_turf for mobs inside vehicles or containers")
	vc_m1.loc = locate(1, 1, 1)
	qdel(vc_pod)
	// Cross-world transfer carry_link + redirect response on detach.
	cvc.attach(vc_c1, "[voice_key]a", TRUE)
	var/carried_url = cvc.carry_link(vc_c1, "byond://play.example.org:1720?foo=1")
	smoke_check(findtext(carried_url, "civ13_voice=[voice_key]a") && findtext(carried_url, "civ13_age=1"), "carry_link appends voice key and confirmed age to transfer URL")
	cvc.detach(vc_c1)
	var/list/redir_reply = json_decode(cvc.handle_topic(list("civ13_voice_state" = cvc.poll_id("[voice_key]a"))))
	smoke_check(redir_reply["ready"] == 0 && islist(redir_reply["redirect"]) && redir_reply["redirect"]["host"] == "play.example.org" && redir_reply["redirect"]["port"] == 1720, "handle_topic returns redirect target after carry_link detach")
	// Monotonic roster_gen on roster_tick() with coalescing of unchanged content.
	cvc.posted_bodies = list()
	cvc.roster_tick()
	sleep(1)
	var/first_gen = cvc.posted_bodies.len >= 1 ? json_decode(cvc.posted_bodies[1])["gen"] : 0
	cvc.roster_tick()
	sleep(1)
	var/coalesced_count = cvc.posted_bodies.len
	cvc.last_roster_at -= cvc.roster_keepalive
	cvc.roster_tick()
	sleep(1)
	var/second_gen = cvc.posted_bodies.len >= 2 ? json_decode(cvc.posted_bodies[2])["gen"] : 0
	smoke_check(coalesced_count == 1 && first_gen == 1 && second_gen == 2, "roster_tick sends strictly monotonic gen while coalescing unchanged rosters")
	deltimer(cvc.roster_timer)
	cvc.roster_timer = null
	qdel(vc_wall)
	qdel(vc_m1)
	qdel(vc_m2)

	// Topic routing.
	world_topic_router_instance = new /datum/world_topic_router/smoke
	var/datum/world_topic_router/router = world_topic_router()
	smoke_check(router.route("ping", "127.0.0.1:5000") == "pong" && router.route("smoke_hello&name=val", "127.0.0.1:5000") == "hello=val", "Topic requests reach core and game handlers by keyword")
	var/list/status = json_decode(router.route("status&format=json", "127.0.0.1:5000"))
	smoke_check(status["players"] == 0 && status["map_name"] == "Smoke Station", "the status answer has the launcher's fields and the game's")
	smoke_check(isnull(router.route("nothing_here", "127.0.0.1:5000")) && json_decode(router.route("shard_region&peers=1&format=json", "127.0.0.1:5000"))["group"] == "earth" && json_decode(router.route("region_directory=1", "127.0.0.1:5000"))["group"] == "earth", "unknown keywords get no answer and the region directory answers shard_region")
	smoke_check(json_decode(router.route(splittext(D.poll_url("h:1"), "?")[2], "127.0.0.1:5000"))["group"] == "earth", "the region directory answers what peers ask it")
	smoke_check(findtext(router.route("smoke_logged=1&host_lifecycle=1&token=x&action=status", "127.0.0.1:5000"), "unauthorized_or_disabled"), "a request carrying credentials never goes to another handler")
	host_lifecycle_instance = null
	router.max_requests = 2
	smoke_check(router.route("ping", "192.0.2.5:1") == "pong" && router.route("ping", "192.0.2.5:2") == "pong" && isnull(router.route("ping", "192.0.2.5:3")) && router.route("ping", "192.0.2.8:1") == "pong", "an untrusted address asking too often gets no answer, whatever port it asks from, and others still do")
	router.window_ends = world.time
	smoke_check(router.route("ping", "192.0.2.5:4") == "pong" && router.asked.len == 1, "it is answered again in the next window, which forgets the last one's addresses")
	var/long_request = "ping&pad="
	for (var/i in 1 to 110)
		long_request += "xxxxxxxxxx"
	smoke_check(isnull(router.route(long_request, "192.0.2.6:1")) && router.route(long_request, "127.0.0.1:1") == "pong", "only a trusted address may send an over-long request")
	agent_api_instance = api
	var/first_agent = router.route("agent_control=1&agent=bot&token=x&action=status", "192.0.2.7:1")
	var/second_agent = router.route("agent_control=1&agent=bot&token=x&action=status", "192.0.2.7:1")
	smoke_check(findtext(first_agent, "address_not_allowed") && findtext(second_agent, "address_not_allowed") && !router.asked["192.0.2.7"], "agent requests skip the flood guard and the agent API answers them")

	// Chat translation.
	var/datum/chat_translator/smoke/tr = new
	var/datum/smoke_reader/reader = new
	smoke_check(chat_translate_mark("hi", TRUE) == "<span class='chat-tr'>hi</span>" && findtext(chat_translate_mark("hi", FALSE), "chat-notr"), "player words are marked for translation unless the reader did not understand them")
	smoke_check(chat_translate_mark("hi", TRUE, "ooc_a", TRUE) == "<span class='message chat-tr' data-chat-translate-sender='ooc_a'>hi</span>" && isnull(tr.parse_reply("{\"error\":\"failed\"}", "en", "hola")), "out-of-character words keep their style, and an error answer is not a translation")
	tr.handle_topic(reader, list("chat_translate" = "1", "lang" = "en", "text" = "hola amigos"))
	smoke_check(!tr.enabled() && tr.answers.len == 1 && tr.answers[1][3] == "" && !tr.posts, "a world without a translator answers every request with no translation")
	smoke_check(tr.configure("http://127.0.0.1:5000/") && tr.url == "http://127.0.0.1:5000", "a translator service URL turns translation on")
	tr.handle_topic(reader, list("chat_translate" = "2", "lang" = "en", "text" = "where are you going now"))
	smoke_check(tr.answers[2][2] == "en" && tr.answers[2][3] == "" && !tr.posts, "a plainly English line never reaches the translator")
	tr.handle_topic(reader, list("chat_translate" = "3", "lang" = "en", "text" = "hola amigos"))
	tr.handle_topic(reader, list("chat_translate" = "4", "lang" = "en", "text" = "hola amigos"))
	smoke_check(tr.answers[3][1] == 3 && tr.answers[3][3] == "hello friends" && tr.answers[4][3] == "hello friends" && tr.posts == 1, "a foreign line is translated once and then served from the cache")
	tr.handle_topic(reader, list("chat_translate" = "0", "lang" = "en", "text" = "hola"))
	tr.handle_topic(reader, list("chat_translate" = "5", "lang" = "xx", "text" = "hola"))
	smoke_check(tr.answers.len == 4, "malformed requests are ignored")
	smoke_check(!tr.save_reader_choice(reader, "loud", "en", "all") && tr.save_reader_choice(reader, "off", "en", "") && tr.saved[1] == "off" && tr.saved[3] == "all", "a reader's valid choice is saved and keeps its scope")
	tr.handle_topic(reader, list("chat_translate" = "6", "lang" = "en", "text" = "bonjour"))
	smoke_check(tr.answers[5][3] == "" && tr.posts == 1, "a reader who turned translation off never reaches the translator")
	reader.choice[1] = "auto"
	tr.fail = TRUE
	for (var/attempt in 1 to 3)
		tr.handle_topic(reader, list("chat_translate" = "[10 + attempt]", "lang" = "en", "text" = "guten tag [attempt]"))
	smoke_check(tr.paused_until > world.time && tr.answers.len == 8 && tr.answers[8][3] == "", "three translator failures in a row pause translation and every request is still answered")

	smoke_check(trim(" \tread me [ascii2text(13)]\n") == "read me" && trim("") == "" && trim(null) == "" && trim(5) == "" && trim(ascii2text(1) + "a") == "a", "trim drops spaces, line ends and control characters from both edges, and what isn't text")

	// Host lifecycle and planned stop countdowns.
	host_lifecycle_type = /datum/host_lifecycle/smoke
	host_countdown_type = /datum/host_countdown/smoke
	text2file(smoke_lifecycle_token, "smoke_lifecycle_token.txt")
	text2file("0123456789abcdef0123456789abcdef01234567", "smoke_lifecycle_revision.txt")
	var/datum/host_lifecycle/smoke/life = host_lifecycle()
	var/datum/host_countdown/smoke/countdown = host_countdown()
	smoke_check(countdown.time_text(61) == "1 minute 1 second" && countdown.time_text(5) == "5 seconds" && isnull(countdown.status_text()), "countdown times read in words and nothing is planned at start")
	var/list/life_reply = smoke_life("status", null, "10.0.0.2:5000")
	var/list/life_reply2 = smoke_life("status", null, "127.0.0.1:5000", "ffffffffffffffffffffffffffffffff")
	smoke_check(life_reply["error"] == "unauthorized_or_disabled" && life_reply2["error"] == "unauthorized_or_disabled" && !life_reply2["session"], "the host lifecycle refuses other machines and wrong tokens without telling them anything")
	life_reply = json_decode(world_topic_router().route("host_lifecycle=1&token=[smoke_lifecycle_token]&action=status", "127.0.0.1:5000"))
	var/session = life_reply["session"]
	smoke_check(life_reply["ok"] && life_reply["map"] == "Smoke Station" && host_lifecycle_hex(session, 32) && ("smoke_echo" in life_reply["actions"]) && life_reply["ready"], "the host's status request reaches the lifecycle through Topic with the game's fields and actions")
#ifdef CORE_HAS_ASSETS
	smoke_check(islist(life_reply["assets"]) && ("streamer" in life_reply["assets"]) && ("manifest_loaded" in life_reply["assets"]), "host_lifecycle status includes assets telemetry snapshot")
#endif
	life_reply = smoke_life("smoke_echo", list("word" = "hi"))
	life_reply2 = smoke_life("smoke_echo", list("word" = "hi", "junk" = "1"))
	var/list/life_reply3 = smoke_life("smoke_echo", null)
	smoke_check(life_reply["echo"] == "hi" && life_reply2["error"] == "malformed_request" && life_reply3["error"] == "malformed_request", "a game action runs only with exactly its parameters")
	life_reply = smoke_life("planned_notice", list("seconds" = "0"))
	life_reply2 = smoke_life("cancel_notice", null)
	smoke_check(life_reply["error"] == "refused:seconds" && life_reply2["error"] == "refused:nothing_to_cancel", "a notice needs whole seconds and there is nothing to call off yet")
	life_reply = smoke_life("planned_notice", list("seconds" = "600"))
	sleep(1)
	smoke_check(life_reply["ok"] && life_reply["notice"] == "started" && life_reply["shutdown_in"] == 600 && life_reply["shutdown_kind"] == "update" && countdown.remaining() >= 599 && (countdown.status_text() in list("10:00", "9:59")) && ("update:600:1" in countdown.said), "a planned notice counts the players down to an update")
	life_reply = smoke_life("cancel_notice", null)
	smoke_check(life_reply["ok"] && isnull(life_reply["shutdown_in"]) && isnull(life_reply["shutdown_kind"]) && isnull(countdown.remaining()) && countdown.events.len == 2 && countdown.events[2] == "cancelled", "the host or staff can call a planned notice off")
	life_reply = smoke_life("players", null)
	smoke_check(life_reply["ok"] && islist(life_reply["players"]) && !length(life_reply["players"]), "players action populates default player list")
	life_reply = json_decode(world_topic_router().route("nomads_lifecycle=1&token=[smoke_lifecycle_token]&action=status", "127.0.0.1:5000"))
	smoke_check(life_reply["ok"] && life_reply["map"] == "Smoke Station", "nomads_lifecycle topic alias routes to host_lifecycle")
	var/datum/host_lifecycle/smoke_nomad/nomad = new
	var/list/nomad_status = json_decode(nomad.handle(list("nomads_lifecycle" = "1", "token" = smoke_lifecycle_token, "action" = "status"), "127.0.0.1:5000"))
	var/list/nomad_wrong_kw = json_decode(nomad.handle(list("host_lifecycle" = "1", "token" = smoke_lifecycle_token, "action" = "status"), "127.0.0.1:5000"))
	nomad.mock_players = list(list("ckey" = "alice", "key" = "Alice", "name" = "Alice"))
	var/list/nomad_players = json_decode(nomad.handle(list("nomads_lifecycle" = "1", "token" = smoke_lifecycle_token, "action" = "players"), "127.0.0.1:5000"))
	var/list/nomad_custom = json_decode(nomad.handle(list("nomads_lifecycle" = "1", "token" = smoke_lifecycle_token, "action" = "smoke_custom", "tag" = "v1"), "127.0.0.1:5000"))
	var/list/nomad_unknown = json_decode(nomad.handle(list("nomads_lifecycle" = "1", "token" = smoke_lifecycle_token, "action" = "no_such_action"), "127.0.0.1:5000"))
	smoke_check(nomad_status["ok"] && nomad_wrong_kw["error"] == "malformed_request" && length(nomad_players["players"]) == 1 && nomad_players["players"][1]["ckey"] == "alice" && nomad_custom["ok"] && nomad_custom["custom"] == "v1" && nomad_unknown["error"] == "malformed_request", "host_lifecycle supports default_keyword, players_info() override, and extra_action() hook")
	var/op1 = md5("smoke-op-1")
	life_reply = smoke_life("save_shutdown", list("session" = "0123456789abcdef0123456789abcdef", "operation" = op1))
	smoke_check(life_reply["error"] == "invalid_session_or_operation" && !life.busy, "a stop meant for another boot is refused")
	life_reply = smoke_life("save_shutdown", list("session" = session, "operation" = op1, "warn" = "0"))
	life_reply2 = smoke_life("save_shutdown", list("session" = session, "operation" = md5("smoke-op-2")))
	sleep(1)
	smoke_check(life_reply["ok"] && life_reply["busy"] && life_reply["operation"] == op1 && life_reply2["error"] == "refused:busy" && life.saved == 1 && life.stopped == op1, "a save and stop request saves through the game, then stops, and a second one is refused")
	life.finish()
	life.save_ok = FALSE
	life_reply = smoke_life("save_shutdown", list("session" = session, "operation" = op1))
	life_reply2 = smoke_life("save_shutdown", list("session" = session, "operation" = md5("smoke-op-3"), "warn" = "0"))
	smoke_check(life_reply["error"] == "operation_used" && life_reply2["ok"], "an operation id is never accepted twice")

	// Scheduler.
	var/datum/scheduler/sched = scheduler()
	smoke_check(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_add), 2).Invoke(3) == 5, "a callback calls its proc with stored and call-time arguments")
	var/timer_a = addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_hit), "a"), 2)
	var/timer_b = addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_hit), "b"), 50)
	smoke_check(timer_a && timeleft(timer_b) == 50 && deltimer(timer_b) && isnull(timeleft(timer_b)), "timers return ids and can be cancelled")
	var/datum/smoke_ear/unique_ear = new
	var/unique_id = addtimer(CALLBACK(unique_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 3, TIMER_UNIQUE)
	smoke_check(addtimer(CALLBACK(unique_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 3, TIMER_UNIQUE) == unique_id, "a unique timer is not added twice")
	var/datum/smoke_ear/loop_ear = new
	var/loop_id = addtimer(CALLBACK(loop_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 1, TIMER_LOOP)
	var/datum/smoke_ear/dead_ear = new
	addtimer(CALLBACK(dead_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 1)
	var/dead_id = addtimer(CALLBACK(dead_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 9000)
	addtimer(CALLBACK(dead_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 9000, TIMER_LOOP)
	qdel(dead_ear)
	smoke_check(isnull(timeleft(dead_id)) && isnull(dead_ear._timers), "destroying a callback's target drops its timers at once")
	var/datum/smoke_survivor/timer_survivor = new
	var/surv_id = addtimer(CALLBACK(timer_survivor, TYPE_PROC_REF(/datum/smoke_survivor, ping)), 9000)
	qdel(timer_survivor)
	smoke_check(!isnull(timeleft(surv_id)) && deltimer(surv_id), "a datum that asks to live keeps its timers")
	smoke_check(addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_hit), unique_ear), 500, TIMER_UNIQUE) != addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_hit), loop_ear), 500, TIMER_UNIQUE), "unique timers with different arguments are different timers")
	// After a stall every due time is long past: a loop runs once and carries on from now, it does not catch up.
	var/datum/subsystem/timer/stalled = new
	var/datum/smoke_ear/stalled_ear = new
	stalled.add(CALLBACK(stalled_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 2, TIMER_LOOP)
	var/datum/timer/stalled_loop = stalled.queue[1]
	stalled_loop.fire_time = world.time - 1000 * world.tick_lag
	stalled.fire()
	smoke_check(stalled_ear.heard == 1 && stalled_loop.fire_time > world.time, "a looping timer runs once after a long stall")
	var/stalled_id = stalled_loop.id
	stalled.remove(stalled_id)
	var/datum/subsystem/timer/restarted = new
	var/restarted_id = restarted.add(CALLBACK(stalled_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 9000, 0)
	smoke_check(!restarted.remove(stalled_id) && restarted.remove(restarted_id), "a timer id saved before a restart cancels nothing after it")
	smoke_check(!deltimer(null) && !deltimer(-1) && isnull(timeleft(null)) && isnull(timeleft(-1)), "no timer id is no timer")
	smoke_check(isnull(addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_hit), "never"), 1.#INF)), "an endless wait is refused")
	for (var/i in 1 to 4)
		addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_boom)), i)
	addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_hit), "after"), 5)
	addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_again)), 0)
	var/ticks_before = world.time / world.tick_lag
	sched.start()
	sched.stop()
	sched.start()
	sleep(10)
	var/ticks_passed = world.time / world.tick_lag - ticks_before
	smoke_check("after" in smoke_timer_hits, "timers that fail don't stop the ones after them")
	smoke_check(smoke_again_hits >= 3 && smoke_again_hits <= ticks_passed + 1, "a timer that starts itself again fires once a tick at most")
	smoke_check(sched.ticks <= ticks_passed + 2, "stopping and starting again leaves one loop running")
	smoke_check(("a" in smoke_timer_hits) && !("b" in smoke_timer_hits), "a timer fires after its wait and a cancelled one never does")
	smoke_check(unique_ear.heard == 1 && loop_ear.heard >= 3 && dead_ear.heard == 0, "unique timers fire once, looping timers repeat, and a destroyed target is skipped")
	smoke_check(deltimer(loop_id) && isnull(timeleft(loop_id)), "a looping timer stops when cancelled")
	var/datum/subsystem/smoke_counter/counter = sched.get(/datum/subsystem/smoke_counter)
	var/datum/subsystem/smoke_early/early = sched.get(/datum/subsystem/smoke_early)
	var/datum/subsystem/smoke_crash/crash = sched.get(/datum/subsystem/smoke_crash)
	var/datum/subsystem/smoke_pauser/pauser = sched.get(/datum/subsystem/smoke_pauser)
	var/datum/subsystem/smoke_refuses/refuses = sched.get(/datum/subsystem/smoke_refuses)
	smoke_check(sched.initialized && smoke_init_order && smoke_init_order.len == 2 && smoke_init_order[1] == "Smoke early", "subsystems initialize once, highest init_order first")
	smoke_check(counter && counter.times_fired >= 3 && early && early.times_fired == 0, "a subsystem fires every wait and a no-fire one never does")
	smoke_check(crash && !crash.can_fire && crash.failures == 3 && counter.times_fired >= 3, "a subsystem that fails three times is stopped and the rest keep running")
	smoke_check(pauser && pauser.paused_once && pauser.resumed_once, "a paused subsystem resumes next tick")
	smoke_check(refuses && !refuses.initialized && !refuses.can_fire && refuses.times_fired == 0, "a subsystem that cannot start never fires")
	smoke_check(isnull(sched.get(/datum/subsystem)), "a subsystem type without a name is never made")
	var/datum/subsystem/smoke_sleeper/sleeper = sched.get(/datum/subsystem/smoke_sleeper)
	smoke_check(sleeper.returned >= 1 && sleeper.returned <= 4 && counter.times_fired > sleeper.returned, "a fire() that sleeps holds up nobody else and is not entered twice")
	var/datum/subsystem/smoke_hog/hog = sched.get(/datum/subsystem/smoke_hog)
	smoke_check(hog.worst > 0 && loop_ear.heard >= 3, "a job that always wants more leaves the others their share")
	sleep(1)
	while (world.tick_usage < 85)
		continue
	// Due now, even when the scheduler's own loop ran first in this tick.
	counter.next_fire = 0
	var/counted = counter.times_fired
	sched.run_tick()
	smoke_check(counter.times_fired == counted + 1, "a tick that is already full still leaves the scheduler a little")
	sched.watch_wait = 3
	var/list/lost_token = list()
	sched.run_token = lost_token // the running loop ends here, as if it had died
	sched.watch(lost_token)
	sleep(2)
	var/lost_ticks = sched.ticks
	sleep(5)
	smoke_check(sched.ticks > lost_ticks && sched.run_token != lost_token, "the scheduler's loop starts again after it died")
	sched.stop()
	life_reply = smoke_life("status", null)
	smoke_check(life_reply["error"] == "save_failed" && !life_reply["busy"] && life.stopped == op1 && life.saved == 2 && isnull(countdown.remaining()), "a failed save leaves the world running and tells the host")
	life.generation = "g2"
	smoke_check(isnull(smoke_life("status", null)["error"]), "a failed save stops being news once a later one completes")
	life.is_ready = FALSE
	life_reply = smoke_life("save_shutdown", list("session" = session, "operation" = md5("smoke-op-4")))
	smoke_check(life_reply["error"] == "refused:not_ready" && life.saved == 2, "a world still starting is never saved over its good save")
	life.is_ready = TRUE
	life.save_ok = TRUE
	life.stop_wait = 2
	smoke_life("save_shutdown", list("session" = session, "operation" = md5("smoke-op-5")))
	sleep(5)
	life_reply = smoke_life("status", null)
	smoke_check(life.saved == 3 && life_reply["error"] == "stop_failed" && !life_reply["busy"], "a stop that never closes the world doesn't leave it busy")
	life.boom_save = TRUE
	smoke_life("save_shutdown", list("session" = session, "operation" = md5("smoke-op-6"), "warn" = "0"))
	sleep(1)
	life_reply = smoke_life("status", null)
	smoke_check(!life_reply["busy"] && isnull(life_reply["operation"]) && life_reply["error"] == "save_failed", "a throwing save_for_stop still clears busy and operation")
	slow_job = smoke_agent(api, "bot", good, "job", list("job" = slow_id))
	smoke_check(slow_job["ok"] && slow_job["result"]["done"] && slow_job["result"]["result"] == 42, "a job reports its result once the call finishes")

	// sidecar_http: game-neutral loopback proc-http client validation and round-trip.
	var/datum/smoke_sidecar_http_transport/sidecar_t = new
	sidecar_t.expected_token = "fedcba9876543210fedcba9876543210"
	var/datum/sidecar_http/sidecar_h = core_sidecar_http()
	sidecar_h.disable()
	smoke_check(!sidecar_h.configure(80, sidecar_t.expected_token) && sidecar_h.last_error == "invalid_port", "sidecar_http refuses privileged ports")
	smoke_check(!sidecar_h.configure(45301, "short") && sidecar_h.last_error == "invalid_token", "sidecar_http refuses short tokens")
	smoke_check(sidecar_h.configure(45301, sidecar_t.expected_token), "sidecar_http accepts valid loopback config")
	sidecar_h.http_transport = CALLBACK(sidecar_t, /datum/smoke_sidecar_http_transport/proc/handle)
	smoke_check(sidecar_h.should_route_url("https://example.invalid/webhook"), "sidecar_http routes outbound https URLs")
	smoke_check(!sidecar_h.should_route_url("http://127.0.0.1:45300/objects/a"), "sidecar_http refuses loopback recursion")
	smoke_check(!sidecar_h.should_route_url("file:///etc/passwd"), "sidecar_http refuses non-http schemes")
	smoke_check(isnull(sidecar_h.send_request("GET", "file:///etc/passwd")) && sidecar_h.last_error == "invalid_url", "sidecar_http send_request fails closed on file URL")
	var/list/sidecar_res = sidecar_h.send_request("POST", "https://example.invalid/hook", "{\"ok\":1}", list("X-Test" = "1"))
	smoke_check(islist(sidecar_res) && sidecar_res["ok"] && sidecar_res["status_code"] == 200 && sidecar_res["body"] == "routed-ok" && sidecar_res["stubbed"], "sidecar_http unwraps sink envelope")
	smoke_check(sidecar_t.last_url == "http://127.0.0.1:45301/request" && sidecar_t.calls == 1, "sidecar_http posts to loopback /request once")
	sidecar_h.disable()

	// core_http_client and fail-closed rust_g guard.
	var/datum/core_http_client/http_c = core_http_client()
	http_c.http_transport = null
	smoke_check(!core_rust_g_available() && isnull(core_hooks().rust_g_library()), "core_rust_g_available fails closed when rust_g is absent")
	if (world.system_type == UNIX)
		var/loader_path = world.GetConfig("env", "LD_LIBRARY_PATH")
		text2file("", "smoke_rust_g/librust_g.so")
		world.SetConfig("env", "LD_LIBRARY_PATH", "/nowhere::./smoke_rust_g:[loader_path]")
		smoke_check(core_hooks().rust_g_library() == "./smoke_rust_g/librust_g.so", "rust_g_library finds the library in the loader's folders")
		world.SetConfig("env", "LD_LIBRARY_PATH", loader_path)
		fdel("smoke_rust_g/")
		smoke_check(isnull(core_hooks().rust_g_library()), "rust_g_library fails closed once the loader's folders have none")
	smoke_check(isnull(http_c.request("GET", "https://example.invalid/ping")) && http_c.last_error == "rust_g_unavailable", "core_http_client fails closed without sidecar or rust_g")
	smoke_check(isnull(http_c.request("TRACE", "https://example.invalid/ping")) && http_c.last_error == "invalid_method" && isnull(http_c.request("GET", "ftp://127.0.0.1/x")) && http_c.last_error == "invalid_url", "core_http_client validates HTTP method and scheme")
	smoke_check(http_c.service_key_for("https://api.example.org:8443/v1") == "api.example.org:8443" && http_c.service_key_for("https://api.example.org/v1", "svc") == "svc", "core_http_client derives per-service bucket keys")
	http_c.abandoned_by_service = list("api.example.org" = list("1", "2"))
	http_c.capped_services = list("api.example.org" = TRUE)
	http_c.prune_abandoned("api.example.org", null)
	smoke_check(isnull(http_c.abandoned_by_service) && isnull(http_c.capped_services) && http_c.abandoned_limit == CORE_HTTP_ABANDONED_LIMIT, "core_http_client prunes stale abandoned handles and clears cap flags")
	var/datum/smoke_http_client_transport/raw_t = new
	http_c.http_transport = CALLBACK(raw_t, TYPE_PROC_REF(/datum/smoke_http_client_transport, handle))
	sidecar_t.calls = 0
	sidecar_h.configure(45301, sidecar_t.expected_token)
	sidecar_h.http_transport = CALLBACK(sidecar_t, TYPE_PROC_REF(/datum/smoke_sidecar_http_transport, handle))
	smoke_check(http_c.request("POST", "https://example.invalid/hook", "{\"ok\":1}") == "routed-ok" && sidecar_t.calls == 1 && raw_t.calls == 0, "core_http_client routes non-loopback requests through sidecar_http")
	smoke_check(http_c.request("GET", "http://127.0.0.1:45301/health") == "raw-ok" && raw_t.calls == 1 && sidecar_t.calls == 1, "core_http_client sends loopback URLs via send_raw without sidecar recursion")
	sidecar_t.force_status = 502
	smoke_check(isnull(http_c.request("GET", "https://example.invalid/down")) && http_c.last_error == "http_status_502" && raw_t.calls == 1, "sidecar 5xx failure never falls back to send_raw/rust_g")
	sidecar_t.force_status = 200
	sidecar_t.force_ok = FALSE
	smoke_check(isnull(http_c.request("GET", "https://example.invalid/refused")) && http_c.last_error == "request_refused" && raw_t.calls == 1, "sidecar refusal never falls back to send_raw/rust_g")
	sidecar_t.force_ok = TRUE
	sidecar_h.http_transport = null
	var/datum/smoke_http_client_transport/loop_sidecar_t = new
	loop_sidecar_t.reply = json_encode(list("ok" = TRUE, "status" = 200, "body" = "via-send-raw"))
	http_c.http_transport = CALLBACK(loop_sidecar_t, TYPE_PROC_REF(/datum/smoke_http_client_transport, handle))
	smoke_check(http_c.request("POST", "https://example.invalid/loop", "{}") == "via-send-raw" && loop_sidecar_t.calls == 1 && loop_sidecar_t.last_url == "http://127.0.0.1:45301/request", "sidecar_http uses core_http_client.send_raw without recursion")
	http_c.http_transport = null
	sidecar_h.disable()

	// serverdata_writer.
	var/datum/serverdata_writer/default_sd = serverdata_writer()
	smoke_check(istype(default_sd) && default_sd.should_write() && !default_sd.is_approved_only() && default_sd.has_map(), "serverdata_writer singleton initializes with default hooks")
	var/datum/serverdata_writer/smoke/sd = new
	smoke_check(sd.sanitize_field("a;b\nc[ascii2text(13)]d") == "a,b c d" && sd.sanitize_field(null) == "" && sd.sanitize_field(42) == "42", "serverdata_writer sanitizes semicolons and line breaks")
	smoke_check(sd.format_round_timer(0) == "00:00" && sd.format_round_timer(-500) == "00:00" && sd.format_round_timer(39000) == "01:05" && sd.format_round_timer(360000) == "10:00", "serverdata_writer formats round timers as hh:mm")
	sd.mock_ckeys = list("alice", "bob")
	sd.extra = list("custom=1")
	var/sd_text = sd.build()
	smoke_check(copytext(sd_text, length(sd_text)) == ";" && findtext(sd_text, "<b>Map</b>: Smoke,Map One;") && !findtext(sd_text, "<b>Approved only</b>: Enabled;") && findtext(sd_text, ";round_timer=01:05;") && findtext(sd_text, ";map=Smoke,Map One;epoch=Stone;season=Spring;") && findtext(sd_text, ";ckey_list=alice&bob;allow_vote_restart=1;custom=1;"), "serverdata_writer build emits sanitized semicolon-delimited record with trailing semicolon")
	sd.approved_only_value = TRUE
	sd.has_map_value = FALSE
	sd.extra = null
	var/sd_nomap = sd.build()
	smoke_check(findtext(sd_nomap, ";<b>Approved only</b>: Enabled;") && !findtext(sd_nomap, ";map=") && !findtext(sd_nomap, ";epoch=") && !findtext(sd_nomap, ";season="), "serverdata_writer honors is_approved_only() and has_map() hooks")
	text2file("stale-serverdata-that-must-not-be-appended\n", sd.file_path)
	var/wrote_sd = sd.write()
	var/disk_sd = file2text(sd.file_path)
	var/trimmed_sd = trim(disk_sd)
	smoke_check(wrote_sd && istext(disk_sd) && !findtext(disk_sd, "stale-serverdata") && copytext(trimmed_sd, 1, 29) == "<b>Server Status</b>: Online" && findtext(trimmed_sd, ";<b>Approved only</b>: Enabled;") && copytext(trimmed_sd, length(trimmed_sd)) == ";", "serverdata_writer write overwrites existing file via fdel instead of appending ([disk_sd])")
	sd.should_write_value = FALSE
	fdel(sd.file_path)
	text2file("keep-me", sd.file_path)
	smoke_check(!sd.write() && trim(file2text(sd.file_path)) == "keep-me", "serverdata_writer write skips disk write when should_write() is FALSE")
	fdel(sd.file_path)

	// Wave 2: launcher_presence.
	var/pkey = "abcdefghijklmnopqrstuvwxyz012345"
	var/pid = presence_poll_id(pkey)
	var/peer_id = presence_peer_id(pid)
	smoke_check(presence_key_from_topic("civ13_presence=[pkey]") == pkey && isnull(presence_key_from_topic("civ13_presence=short")) && isnull(presence_key_from_topic("civ13_presence=[pkey]!!")), "presence_key_from_topic validates launcher presence keys")
	smoke_check(length(pid) == 40 && length(peer_id) == 40 && pid != peer_id && launcher_presence_clean_ids(list(peer_id, "bad", uppertext(peer_id))).len == 1, "presence hashes and launcher_presence_clean_ids validate 40-char hex ids")
	launcher_presence_type = /datum/launcher_presence/smoke
	launcher_presence_instance = null
	var/datum/launcher_presence/smoke/lp = launcher_presence()
	var/datum/smoke_reader/lp_client = new
	lp.attach(lp_client, pkey)
	smoke_check(lp_client.presence_key == pkey && (peer_id in lp.peer_ids()) && launcher_presence_link(lp_client, "byond://127.0.0.1:2001", "south") == "byond://127.0.0.1:2001?civ13_presence=[pkey]", "launcher_presence attaches, emits peer_ids, and carries keys on travel links")
	var/list/lp_topic = json_decode(world_topic_router().route("civ13_presence=[pid]", "127.0.0.1:5000"))
	smoke_check(lp_topic["found"] == 1 && lp_topic["region"] == "Smoke Region" && lp_topic["map"] == "Smoke Map" && lp.handle(list("civ13_presence" = pid)) == "", "civ13_presence routes via world_topic_router and rate-limits rapid repeats")
	lp.detach(lp_client)
	var/list/lp_peers = list("south" = list("state" = "UP", "checked" = world.time + 10, "name" = "South", "map" = "Coast", "presence" = list(peer_id)))
	var/list/lp_resolved = lp.resolve_peer_where(pid, "north", lp_peers)
	lp.mock_peer = lp_resolved
	var/list/lp_remote = lp.where(pid)
	smoke_check(isnull(lp_client.presence_key) && lp_remote["region"] == "South" && lp_remote["map"] == "Coast", "launcher_presence detaches cleanly and resolves peers via resolve_peer_where and peer_where")
	launcher_presence_instance = null
	launcher_presence_type = /datum/launcher_presence

	// Wave 2: discord_activity (appearance table, watch delta/chunking/grace/reap, play ring/sound/modal/windows/walk).
	var/datum/discord_appearance_table/tbl = new
	var/image/img_a = image('tests/smoke/smoke_tile.dmi')
	img_a.plane = -5
	var/image/img_ov = image('tests/smoke/smoke_tile.dmi')
	img_ov.color = "#00ff00"
	img_a.overlays = list(img_ov)
	var/app1 = tbl.app_index(img_a)
	var/app2 = tbl.app_index(img_a)
	smoke_check(app1 > 0 && app2 == app1 && tbl.app_rows[app1]["plane"] == -5 && length(tbl.app_rows[app1]["overlays"]) == 1, "discord_appearance_table preserves plane, recurses overlays, and deduplicates appearances")
	tbl.blocked_planes = list(-5)
	var/image/img_blk = image('tests/smoke/smoke_tile.dmi')
	img_blk.plane = -5
	smoke_check(tbl.app_index(img_blk) == 0 && tbl.unsent_icons().len >= 1 && tbl.unsent_appearances().len == 2, "discord_appearance_table filters blocked planes and exposes unsent deltas")
	tbl.mark_sent()
	tbl.max_appearances = 1
	smoke_check(tbl.unsent_icons().len == 0 && tbl.unsent_appearances().len == 0 && tbl.needs_reset(), "discord_appearance_table mark_sent clears delta cursors and needs_reset detects cap overflow")
	tbl.reset()
	smoke_check(!tbl.needs_reset() && !tbl.app_rows.len && !tbl.icon_rows.len, "discord_appearance_table reset clears all rows")
	var/smoke_icon_path = replacetext("['tests/smoke/smoke_tile.dmi']", "\\", "/")
	var/smoke_prefix = copytext(smoke_icon_path, 1, min(length(smoke_icon_path), 6) + 1)
	tbl.standard_icon_prefix = list("icons/", smoke_prefix)
	var/pref_id = tbl.icon_index('tests/smoke/smoke_tile.dmi')
	smoke_check(pref_id == 1 && tbl.icon_rows[1]["source"] == smoke_icon_path, "discord_appearance_table accepts list standard_icon_prefix (got path=[smoke_icon_path] source=[tbl.icon_rows[1]["source"]])")
	tbl.reset()
	tbl.standard_icon_prefix = list("icons/", "other/")
	var/non_pref_id = tbl.icon_index('tests/smoke/smoke_tile.dmi')
	smoke_check(non_pref_id == 1 && isnull(tbl.icon_rows[1]["source"]), "discord_appearance_table rejects paths outside list standard_icon_prefix")
	tbl.standard_icon_prefix = null
	tbl.reset()

	var/datum/discord_activity/smoke/act = new
	var/mob/smoke_traveller/act_mob = new(locate(1, 3, 1))
	act_mob.name = "Watcher"
	act_mob.ckey = "watcher"
	var/obj/smoke_item/act_prop = new(locate(2, 3, 1))
	act_prop.name = "crate"
	act.watch_target = act_mob
	var/act_did = "123456789012345679"
	var/list/w1 = act.handle_watch(null, list("discord" = act_did))
	var/wid = w1["watch"]
	var/list/f1 = json_decode(w1["text"])
	var/datum/discord_watch/act_watch = act.get_watch(act_did, wid)
	smoke_check(wid && w1["frame"] == 1 && w1["part"] == 1 && f1["reset"] == 1 && f1["delta"] == 1 && f1["flat"] == 1 && length(f1["cells"]) >= 1 && length(f1["appearances"]) >= 1, "discord_activity handle_watch emits initial full frame")
	var/list/w_same = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	smoke_check(w_same["same"] == TRUE, "discord_activity handle_watch reports same=TRUE when nothing changed")
	sleep(2)
	act_prop.name = "open crate"
	var/list/w2 = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	var/list/f2 = istext(w2["text"]) ? json_decode(w2["text"]) : null
	smoke_check(islist(f2) && f2["reset"] == 0 && f2["names"]["[act_watch.register_thing(act_prop)]"] == "open crate", "discord_activity handle_watch emits incremental delta frame")
	// Between two looks at every tile, a thing pushed off a tile with somebody on it is told where it went.
	act_prop.loc = act_mob.loc
	act_watch.next_whole = 0
	act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	act_watch.next_whole = world.time + 100
	act_prop.loc = locate(2, 3, 1)
	var/list/w_push = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	var/list/f_push = istext(w_push["text"]) ? json_decode(w_push["text"]) : null
	var/pushed_to = null
	for (var/list/push_row as anything in f_push?["cells"])
		if (push_row.Find(act_watch.register_thing(act_prop), 8))
			pushed_to = push_row[1]
	smoke_check(!act_watch.whole && pushed_to == 2, "discord_activity keeps a pushed thing on the page (got [w_push["text"]])")
	act_watch.next_whole = 0
	// What plays once, and what gives off particles.
	var/prop_id = act_watch.register_thing(act_prop)
	discord_activity_instance = act
	show_flick("opening", act_prop)
	var/list/w_flick = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	var/list/f_flick = istext(w_flick["text"]) ? json_decode(w_flick["text"]) : null
	var/list/act_played = f_flick && f_flick["flicks"]
	smoke_check(length(act_played) == 1 && act_played[1][1] == prop_id && act_played[1][3] <= 2, "discord_activity tells the page of a show_flick() (got [json_encode(act_played)])")
	var/list/flick_looks = f_flick && f_flick["appearances"]
	smoke_check(length(flick_looks) == 1 && flick_looks[1]["icon_state"] == "opening", "discord_activity sends how a thing looks while it plays a state once")
	var/obj/smoke_item/act_far = new(locate(world.maxx, world.maxy, world.maxz))
	show_flick("opening", act_far)
	smoke_check(world.maxz > 1 && !length(act_watch.flicks), "discord_activity keeps what plays out of sight to itself")
	del(act_far)
	discord_activity_instance = null
	act_prop.particles = new /particles/smoke_test
	sleep(2)
	var/list/w_smoke = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	var/list/f_smoke = istext(w_smoke["text"]) ? json_decode(w_smoke["text"]) : null
	var/list/smoke_rows = f_smoke && f_smoke["particles"]
	var/list/smoke_row = length(smoke_rows) ? smoke_rows[1] : null
	smoke_check(f_smoke && f_smoke["giving_off"]["[prop_id]"] == 1 && length(smoke_rows) == 1 && smoke_row["spawning"] == 0.5 && smoke_row["states"][2][1] == "thin" && smoke_row["states"][2][2] == 3, "discord_activity tells what gives off particles (got [json_encode(smoke_rows)])")
	var/list/drifts = smoke_row && smoke_row["velocity"]?["of"]
	smoke_check(length(drifts) > 8 && length(drifts[1]) >= 2 && drifts[1][2] >= 1 && drifts[1][2] <= 2 && json_encode(smoke_row["gravity"]) == "\[0,1]", "discord_activity sends some of what a generator gives (got [json_encode(drifts)])")
	act_prop.particles.spawning = 0
	sleep(2)
	var/list/w_out = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	var/list/f_out = istext(w_out["text"]) ? json_decode(w_out["text"]) : null
	smoke_check(f_out && ("giving_off" in f_out) && !length(f_out["giving_off"]) && !("particles" in f_out), "discord_activity tells when a thing stops giving off particles")
	act_prop.particles = null
	var/part_buf = ""
	for (var/pi in 1 to 260)
		part_buf += "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	var/list/chunk1 = act_watch.chunk_frame(part_buf, 1)
	var/list/chunk2 = act_watch.chunk_frame(part_buf, 2)
	smoke_check(chunk1["parts"] == 2 && length(chunk1["text"]) == 24000 && chunk2["part"] == 2 && length(chunk1["text"]) + length(chunk2["text"]) == length(part_buf), "discord_watch chunk_frame splits oversized frames into 24 KB chunks")
	var/utf8_buf = ""
	for (var/ui in 1 to 10)
		utf8_buf += "a\u00e9\u4e2d"
	var/list/u1 = act_watch.chunk_frame(utf8_buf, 1, 10)
	var/utf8_joined = ""
	var/utf8_bounded = islist(u1) && u1["parts"] > 1
	var/utf8_total_chars = 0
	if (utf8_bounded)
		for (var/utf8_part in 1 to u1["parts"])
			var/list/uc = act_watch.chunk_frame(utf8_buf, utf8_part, 10)
			if (!islist(uc) || length(uc["text"]) > 10 || length(uc["text"]) < 1)
				utf8_bounded = FALSE
				break
			utf8_total_chars += length_char(uc["text"])
			utf8_joined += uc["text"]
	var/utf8_big = ""
	for (var/ubi in 1 to 4500)
		utf8_big += "a\u00e9\u4e2d"
	var/list/ub1 = act_watch.chunk_frame(utf8_big, 1)
	var/list/ub2 = act_watch.chunk_frame(utf8_big, 2)
	smoke_check(utf8_bounded && utf8_joined == utf8_buf && utf8_total_chars == length_char(utf8_buf) && ub1["parts"] == 2 && length(ub1["text"]) <= 24000 && length(ub2["text"]) <= 24000 && ub1["text"] + ub2["text"] == utf8_big, "discord_watch chunk_frame splits multi-byte UTF-8 within byte budget without splitting codepoints")
	act.part_chars = 64
	sleep(2)
	act_prop.name = "painted crate"
	var/list/wp1 = act.handle_watch(null, list("discord" = act_did, "watch" = wid))
	var/list/wp2 = act.handle_watch(null, list("discord" = act_did, "watch" = wid, "frame" = wp1["frame"], "part" = 2))
	smoke_check(wp1["parts"] > 1 && wp2["part"] == 2 && wp2["frame"] == wp1["frame"], "handle_watch serves multi-part frame continuations")
	act.part_chars = 24000

	// Walking to a clicked place: a plain click and "walkto" follow the game's route, a held key or a refusal ends it.
	var/turf/way_start = act_mob.loc
	var/turf/way_goal = locate(way_start.x, way_start.y - 2, way_start.z)
	act_watch.playing = TRUE
	act_mob.density = FALSE // others stand on the way
	var/list/way_menu = act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "menu", "x" = way_goal.x, "y" = way_goal.y))
	smoke_check(way_menu["walk"] == 1, "discord_activity menu offers to walk to a tile the game can route to")
	act.apply_play_input(act_watch, act_mob, list("do" = "walkto", "x" = way_goal.x, "y" = way_goal.y))
	for (var/way_wait in 1 to 40)
		if (!act_watch.walk_routed)
			break
		sleep(world.tick_lag)
	smoke_check(act_mob.loc == way_goal && !act_watch.walk_routed && act.ways_ended == 1, "discord_activity walks to a place step by step and ends the route on arrival")
	act.apply_play_input(act_watch, act_mob, list("do" = "click", "button" = "left", "shift" = 1, "x" = way_start.x, "y" = way_start.y))
	smoke_check(!act_watch.walk_routed, "discord_activity leaves a click with a key held to the game")
	act.apply_play_input(act_watch, act_mob, list("do" = "click", "button" = "left", "stay" = 1, "x" = way_start.x, "y" = way_start.y))
	smoke_check(!act_watch.walk_routed, "discord_activity stays put on a click when the player has walking by a click turned off")
	act.apply_play_input(act_watch, act_mob, list("do" = "click", "button" = "left", "x" = way_start.x, "y" = way_start.y))
	smoke_check(act_watch.walk_routed, "discord_activity walks where a plain click on the ground says")
	act.apply_play_input(act_watch, act_mob, list("do" = "walk", "dir" = EAST))
	smoke_check(!act_watch.walk_routed && act.ways_ended == 2, "discord_activity drops the route when a walking key is held")
	act_watch.walk_dir = 0
	sleep(3)
	act.way_blocked = TRUE
	act.apply_play_input(act_watch, act_mob, list("do" = "walkto", "x" = way_start.x, "y" = way_start.y))
	sleep(3)
	smoke_check(!act_watch.walk_routed && !act_watch.walking && act.ways_ended == 3, "discord_activity tells the game of a blocked step, which can end the route")
	act.way_blocked = FALSE
	act_mob.density = TRUE
	act_mob.loc = way_start
	act_watch.playing = FALSE

	// Active playing_count() excludes idle watches, and should_resume_playing() restores playing on reconnect.
	var/datum/discord_activity/smoke/re_act = new
	re_act.watch_target = act_mob
	var/re_did = "123456789012345699"
	var/datum/discord_watch/re_watch = re_act.get_or_create_watch(re_did, "watcher", act_mob, 0, TRUE)
	re_watch.last_seen = world.time
	smoke_check(re_act.playing_count() == 1, "discord_activity playing_count counts active playing watch")
	re_watch.last_seen = world.time - re_act.idle_timeout - 10
	smoke_check(re_act.playing_count() == 0, "discord_activity playing_count excludes watch past idle_timeout")
	re_act.resume_on_reap = TRUE
	re_act.reap_idle_watches()
	var/datum/discord_watch/re_resumed = re_act.get_or_create_watch(re_did, "watcher", act_mob, 0, FALSE)
	smoke_check(re_resumed && re_resumed.playing && (!re_act.plays_on || !re_act.plays_on[re_did]), "discord_activity resumes playing after reap when should_resume_playing returns TRUE")
	re_act.resume_on_reap = FALSE
	qdel(re_act)

#ifdef CORE_HAS_PANEL_WATCH
	var/datum/agent_api/pw_api = new
	var/datum/agent_identity/pw_id = new
	pw_id.name = "smoke-panel"
	pw_id.scopes = list("observe")
	var/datum/panel_watch_manager/pw_mgr = new
	var/datum/discord_activity/prev_da_pw = discord_activity_instance
	discord_activity_instance = act
	var/list/pw1 = pw_mgr.handle(pw_api, pw_id, list("target" = agent_ref(act_mob), "radius" = 2))
	var/list/pwf1 = istext(pw1["text"]) ? json_decode(pw1["text"]) : null
	smoke_check(pw1["watch"] == 1 && pw1["part"] == 1 && pw1["frame"] == 1 && islist(pwf1) && pwf1["reset"] == 1 && length(pwf1["cells"]) >= 1 && length(pwf1["appearances"]) >= 1, "panel_watch_manager emits initial full frame")
	var/list/pw_same = pw_mgr.handle(pw_api, pw_id, list("watch" = pw1["watch"], "target" = agent_ref(act_mob), "radius" = 2))
	smoke_check(pw_same["same"] == TRUE, "panel_watch_manager reports same=TRUE when map is unchanged")
	act_prop.step_x = 4
	var/list/pw3 = pw_mgr.handle(pw_api, pw_id, list("watch" = pw1["watch"], "target" = agent_ref(act_mob), "radius" = 2))
	var/list/pwf3 = istext(pw3["text"]) ? json_decode(pw3["text"]) : null
	smoke_check(pw3["frame"] == 3 && islist(pwf3) && pwf3["reset"] == 0 && length(pwf3["cells"]) == 1, "panel_watch_manager emits incremental delta with only changed cells")
	act_prop.step_x = 0
	discord_activity_instance = prev_da_pw
	qdel(pw_mgr)
	qdel(pw_id)
	qdel(pw_api)
#endif
	var/prop_tid = act_watch.register_thing(act_prop)
	var/menu_tid = act_watch.menu_id(act_prop)
	act_watch.frame_seq += act_watch.recent_window + 1
	smoke_check(act_watch.resolve_thing(menu_tid) == act_prop && menu_tid == prop_tid, "menu_id extends thing resolution past recent_window")
	act_watch.shown_at[prop_tid] = act_watch.frame_seq - act_watch.recent_window - 1
	smoke_check(isnull(act_watch.resolve_thing(prop_tid)), "resolve_thing expires atoms older than recent_window")

	var/list/p_start = act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "start"))
	smoke_check(p_start["ok"] && act_watch.playing, "handle_play op=start activates play mode")
	act_watch.max_lines = 3
	for (var/li in 1 to 5)
		act_watch.push_line("line-[li]")
	var/sound/snd = new
	snd.file = "smoke_beep.ogg"
	snd.volume = 80
	snd.channel = 2
	act_watch.hear_file(snd)
	act_watch.hear_loop(3, "smoke_loop.ogg", 50)
	act.open_classic_window(act_watch, "<title>Card &amp; 1</title><p>Body</p>", "window=card&size=320x240")
	act.open_modern_window(act_watch, "tgui_1", "Panel", 400, 300, "", list("hp" = 10))
	act.update_window_data(act_watch, "tgui_1", list("hp" = 8))
	act_watch.show_picture("tile_pic", "tests/smoke/smoke_tile.dmi", "tile")
	var/list/news = act.build_play_news(act_watch, act_mob)
	smoke_check(news && length(news["lines"]) == 3 && news["lines"][1] == "line-3" && length(news["sounds"]) == 1 && news["loops"]["3"][1] == "smoke_loop.ogg" && news["pages"]["card"]["title"] == "Card & 1" && news["data"]["tgui_1"]["hp"] == 8 && news["pictures"]["tile_pic"][2] == "tile", "play news bundles ring-buffered lines, sound serials, loops, virtual windows, and pictures")
	act_watch.hear_loop(3, null, 0)
	var/list/close_res = act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "input", "inputs" = list(list("do" = "close", "window" = "card"))))
	smoke_check(close_res["ok"] && close_res["applied"] == 1 && !("card" in act_watch.pages), "handle_play input close removes virtual window")
	var/modal_answer = null
	act.modal_result = null
	spawn(0)
		act.modal_result = act_watch.answer_prompt("Pick one", "Modal", "a", "anything", list("a", "b"), TRUE)
	sleep(1)
	var/ask_key = null
	for (var/ak in act_watch.asks)
		ask_key = ak
		break
	var/list/ans_res = act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "input", "inputs" = list(list("do" = "answer", "ask" = ask_key, "value" = 2))))
	sleep(3)
	modal_answer = act.modal_result
	smoke_check(ans_res["ok"] && ans_res["applied"] == 1 && modal_answer == "b", "handle_play input answer resolves pending modal prompt (ok=[ans_res["ok"]] applied=[ans_res["applied"]] ask=[ask_key] modal=[modal_answer] asks=[act_watch.asks.len])")
	var/start_x = act_mob.x
	act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "input", "inputs" = list(list("do" = "walk", "dir" = EAST))))
	sleep(3)
	act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "input", "inputs" = list(list("do" = "walk", "dir" = 0))))
	sleep(2)
	smoke_check(act_mob.x > start_x && !act_watch.walking, "handle_play walk stepper moves clientless mob and stops when cleared")
	var/list/p_stop = act.handle_play(null, list("discord" = act_did, "watch" = wid, "op" = "stop"))
	smoke_check(p_stop["ok"] && !act_watch.playing, "handle_play op=stop exits play mode")
	act_watch.last_seen = world.time - act.idle_timeout - 1
	act.reap_idle_watches()
	smoke_check(act.reaped_count == 1 && isnull(act.get_watch(act_did, wid)) && !act.has_watchers(), "reap_idle_watches expires idle watches and closes windows")
	qdel(act_prop)
	qdel(act_mob)

	// Wave 3: async_files (fail-closed when savestream library is absent, fallback file2text, watch).
	smoke_check(!async_files_ready() && isnull(async_file_call("savestream_version", list())) && async_file_result("1") == "ERR:no answer", "async_files fails closed when savestream native library is absent")
	smoke_check(isnull(async_file_copy("smoke_missing_src.txt", "smoke_missing_dst.txt")) && isnull(async_file_text("smoke_missing_src.txt")) && isnull(async_file_text(null)), "async_file_copy and async_file_text fail safely on missing library or paths")
	text2file("async-smoke-line", "smoke_async.txt")
	smoke_check(trim(async_file_text("smoke_async.txt")) == "async-smoke-line", "async_file_text falls back to file2text when async_files_ready() is FALSE")
	var/datum/async_file_watch/afw = new("smoke_async.txt")
	smoke_check(!afw.look() && !afw.looking() && !afw.changed(), "async_file_watch refuses look() and reports idle when savestream library is absent")
	fdel("smoke_async.txt")

	// Wave 3: save_stream (scratch dir hook, normalization, put_savefile_text, fail-closed without shim/helper).
	smoke_check(persistence_normalize_scratch_dir("C:\\tmp\\smoke\\") == "C:/tmp/smoke/" && persistence_normalize_scratch_dir("/tmp/smoke///") == "/tmp/smoke/", "persistence_normalize_scratch_dir normalizes valid absolute paths")
	smoke_check(isnull(persistence_normalize_scratch_dir("relative/path")) && isnull(persistence_normalize_scratch_dir("/tmp/../etc")) && isnull(persistence_normalize_scratch_dir("/tmp/bad\"path")) && isnull(persistence_normalize_scratch_dir("//unc/share")) && isnull(persistence_normalize_scratch_dir("")), "persistence_normalize_scratch_dir rejects relative, traversal, UNC, and invalid paths")
	var/datum/core_hooks/ss_old_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_scratch/ss_hooks = new
	ss_hooks.scratch_dir = "relative/rejected"
	core_hooks_instance = ss_hooks
	persistence_scratch_base = null
	persistence_scratch_run = null
	smoke_check(persistence_scratch_root() == "data/scratch-saves/", "persistence_scratch_root falls back to default when hook returns invalid path")
	var/env_temp = world.GetConfig("env", "TEMP") || world.GetConfig("env", "TMP")
	if (istext(env_temp) && length(env_temp))
		var/custom_dir = "[persistence_normalize_scratch_dir(env_temp)]"
		ss_hooks.scratch_dir = custom_dir
		persistence_scratch_base = null
		persistence_scratch_run = null
		smoke_check(persistence_scratch_root() == custom_dir && findtext(persistence_scratch_dir(), custom_dir) == 1, "persistence_scratch_root honors valid writable persistence_scratch_dir() hook")
	persistence_scratch_base = null
	persistence_scratch_run = null
	core_hooks_instance = ss_old_hooks

	var/datum/save_stream/bad_ss = new("missing_savestream.dll", "missing_helper.exe")
	smoke_check(!bad_ss.available() && findtext(bad_ss.last_error, "missing") && !bad_ss.probe() && !bad_ss.open_write("out.stream") && !bad_ss.open_read("out.stream") && isnull(bad_ss.stats()), "save_stream fails closed when shim or helper is missing")
	smoke_check(bad_ss.failed("ERR:boom") && bad_ss.last_error == "boom" && bad_ss.failed(null) && bad_ss.last_error == "no reply", "save_stream failed() parses ERR: prefixes and null replies")
	smoke_check(save_stream_child_name("foo = 1\n") == "foo" && isnull(save_stream_child_name("\"quoted\"")) && isnull(save_stream_child_name("a/b")), "save_stream_child_name extracts plain child names and rejects escaped/path names")
	var/tok_list = bad_ss.encode(list("k" = 5))
	var/list/dec_list = bad_ss.decode(tok_list, list(1))
	smoke_check(bad_ss.encode(null) == "N" && islist(dec_list) && dec_list["k"] == 5 && bad_ss.decode_number("inf") == 1.#INF && bad_ss.decode_number("-inf") == -1.#INF && bad_ss.decode_number("42") == 42, "save_stream encode/decode round-trips lists and special numbers")
	var/list/inline_app = bad_ss.decode_inline_appearance(". = mutable_appearance(alpha = 128, name = \"Ghost\")")
	smoke_check(islist(inline_app) && inline_app.len == 1, "save_stream decode_inline_appearance rebuilds plain mutable_appearance text")

	var/datum/save_stream/buf_ss = new("missing_savestream.dll", "missing_helper.exe")
	buf_ss.id = "smoke-1"
	buf_ss.mode = "write"
	buf_ss.batch_limit = 99999999
	var/savefile/sf_text = new
	sf_text["/a/x"] << 42
	sf_text["/a/label"] << "hi"
	smoke_check(buf_ss.put_savefile_text(sf_text, "/a") && buf_ss.text_pieces == 1 && buf_ss.records == 1 && buf_ss.batch.len == 1 && copytext(buf_ss.batch[1], 1, 2) == "T" && sf_text.cd == "/", "save_stream put_savefile_text emits a single T token when subtree fits max_text")
	buf_ss.batch.Cut()
	buf_ss.batch_bytes = 0
	buf_ss.text_pieces = 0
	sf_text["/b/c1"] << "alpha"
	sf_text["/b/c2"] << "beta"
	sf_text["/b/c3"] << "gamma"
	sf_text["/b/c4"] << "delta"
	smoke_check(buf_ss.put_savefile_text(sf_text, "/b", 40) && buf_ss.text_pieces >= 2 && buf_ss.batch.len >= 2 && sf_text.cd == "/", "save_stream put_savefile_text splits oversized subtrees across multiple T tokens")
	buf_ss.id = null
	buf_ss.mode = null

	// Milestone 1: Binary min-heap timers (200-timer ordering, FIFO ties, mid/tail/deferred deltimer,
	// TIMER_LOOP self-cancel, TIMER_UNIQUE + TIMER_OVERRIDE, qdel cleanup, next_seq wrap).
	var/datum/subsystem/timer/heap_ss = new
	var/list/heap_ids = new/list(200)
	smoke_heap_log = list()
	for (var/hi in 1 to 200)
		var/hw = ((hi * 37) % 20) + 1
		heap_ids[hi] = heap_ss.add(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_heap_record), "[hw]|[hi]"), hw, 0)
	var/heap_ok = (heap_ss.queue.len == 200)
	if (heap_ok)
		for (var/hk in 1 to heap_ss.queue.len)
			var/datum/timer/ht = heap_ss.queue[hk]
			if (ht.heap_index != hk)
				heap_ok = FALSE
				break
			if (hk > 1 && heap_ss._timer_before(ht, heap_ss.queue[hk >> 1]))
				heap_ok = FALSE
				break
	smoke_check(heap_ok, "200-timer binary min-heap maintains heap_index and ordering on scrambled inserts")

	// Cancel tail, mid-heap (two positions to exercise both sift_up and sift_down), and verify invariant.
	var/del_tail_id = heap_ss.queue[heap_ss.queue.len].id
	var/del_mid1_id = heap_ss.queue[100].id
	var/del_mid2_id = heap_ss.queue[37].id
	smoke_check(heap_ss.remove(del_tail_id) && heap_ss.remove(del_mid1_id) && heap_ss.remove(del_mid2_id) && !heap_ss.remove(del_mid1_id), "heap remove cancels tail and mid-heap timers")
	var/heap_after_del_ok = (heap_ss.queue.len == 197)
	if (heap_after_del_ok)
		for (var/hk in 1 to heap_ss.queue.len)
			var/datum/timer/ht = heap_ss.queue[hk]
			if (ht.heap_index != hk)
				heap_after_del_ok = FALSE
				break
			if (hk > 1 && heap_ss._timer_before(ht, heap_ss.queue[hk >> 1]))
				heap_after_del_ok = FALSE
				break
	smoke_check(heap_after_del_ok, "200-timer heap invariant and heap_index stay valid after tail and mid-heap deletes")

	// Drain all 197 remaining timers and verify non-decreasing wait and FIFO sequence within equal waits.
	for (var/datum/timer/ht in heap_ss.queue)
		ht.fire_time -= 25 * world.tick_lag
	var/saved_share_for_heap = scheduler_share_limit
	scheduler_share_limit = 100000
	heap_ss.fire(FALSE)
	var/order_ok = (smoke_heap_log.len == 197)
	var/prev_w = -1
	var/prev_seq = -1
	for (var/entry in smoke_heap_log)
		var/sep = findtext(entry, "|")
		var/cw = text2num(copytext(entry, 1, sep))
		var/ci = text2num(copytext(entry, sep + 1))
		if (cw < prev_w || (cw == prev_w && ci <= prev_seq))
			order_ok = FALSE
			break
		prev_w = cw
		prev_seq = ci
	smoke_check(order_ok && !length(heap_ss.queue) && isnull(heap_ss.by_id), "binary min-heap drains in strict fire_time and FIFO tie-break order")

	// TIMER_LOOP self-cancel inside fire() (when loop timer sits in deferred_queue).
	var/datum/smoke_heap_loop/self_loop = new
	self_loop.stop_at = 3
	self_loop.host = heap_ss
	self_loop.timer_id = heap_ss.add(CALLBACK(self_loop, TYPE_PROC_REF(/datum/smoke_heap_loop, tick)), 1, TIMER_LOOP)
	for (var/round_i in 1 to 4)
		for (var/datum/timer/ht in heap_ss.queue)
			ht.fire_time = world.time
		heap_ss.fire(FALSE)
	smoke_check(self_loop.fires == 3 && !length(heap_ss.queue) && isnull(heap_ss.deferred_queue) && (!heap_ss.by_id || !heap_ss.by_id[self_loop.timer_id]), "TIMER_LOOP self-cancel inside callback removes deferred re-enqueue cleanly")

	// Also test public addtimer/deltimer TIMER_LOOP self-cancel through timer_subsystem().
	var/datum/smoke_heap_loop/pub_loop = new
	pub_loop.stop_at = 2
	pub_loop.use_public = TRUE
	pub_loop.timer_id = addtimer(CALLBACK(pub_loop, TYPE_PROC_REF(/datum/smoke_heap_loop, tick)), world.tick_lag, TIMER_LOOP)
	for (var/round_i in 1 to 3)
		sleep(world.tick_lag)
		timer_subsystem().fire(FALSE)
	smoke_check(pub_loop.fires == 2 && isnull(timeleft(pub_loop.timer_id)), "public addtimer/deltimer TIMER_LOOP self-cancel stops cleanly")

	// Regression: TIMER_LOOP re-enqueue gets a fresh monotonic seq so an earlier oneshot at the same fire_time runs first.
	smoke_heap_log = list()
	var/fifo_loop_id = heap_ss.add(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_heap_record), "loop"), world.tick_lag, TIMER_LOOP)
	heap_ss.add(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_heap_record), "oneshot"), world.tick_lag * 2, 0)
	sleep(world.tick_lag)
	heap_ss.fire(FALSE)
	sleep(world.tick_lag)
	heap_ss.fire(FALSE)
	heap_ss.remove(fifo_loop_id)
	smoke_check(smoke_heap_log.len == 3 && smoke_heap_log[1] == "loop" && smoke_heap_log[2] == "oneshot" && smoke_heap_log[3] == "loop", "TIMER_LOOP re-enqueue preserves FIFO ordering behind earlier oneshot at equal fire_time")

	// Same-round deferral, deferred deltimer, deferred TIMER_UNIQUE + TIMER_OVERRIDE, and qdel during fire().
	var/datum/smoke_heap_defer_target/defer_host = new
	defer_host.ss = heap_ss
	heap_ss.add(CALLBACK(defer_host, TYPE_PROC_REF(/datum/smoke_heap_defer_target, trigger)), 1, 0)
	heap_ss.queue[1].fire_time = world.time
	heap_ss.fire(FALSE)
	smoke_check(!heap_ss.firing && isnull(heap_ss.deferred_queue) && defer_host.fired == 0 && length(heap_ss.queue) == 2 && defer_host.kept_override_id && defer_host.kept_defer_id, "timers queued during fire() defer to next round and support deferred deltimer, TIMER_OVERRIDE, and qdel")
	for (var/datum/timer/ht in heap_ss.queue)
		ht.fire_time = world.time
	heap_ss.fire(FALSE)
	scheduler_share_limit = saved_share_for_heap
	smoke_check(defer_host.fired == 2 && defer_host.last_tag == "same-key" && !length(heap_ss.queue), "deferred timers flush into heap and execute with override semantics")
	qdel(defer_host)

	// Float32 next_seq wrap guard (> 16777215) preserves relative seq order and heap invariant.
	var/datum/timer/wrap_pre = null
	var/pre_id = heap_ss.add(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_heap_record), "wrap_pre"), 10, 0)
	wrap_pre = heap_ss.by_id[pre_id]
	var/pre_old_seq = wrap_pre.seq
	heap_ss.next_seq = 16777214
	var/wrap_id1 = heap_ss.add(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_heap_record), "wrap_1"), 10, 0)
	var/wrap_id2 = heap_ss.add(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(smoke_heap_record), "wrap_2"), 10, 0)
	var/datum/timer/wt1 = heap_ss.by_id[wrap_id1]
	var/datum/timer/wt2 = heap_ss.by_id[wrap_id2]
	smoke_check(pre_old_seq > 0 && heap_ss.next_seq <= 10 && wrap_pre.seq < wt1.seq && wt1.seq < wt2.seq && heap_ss.queue[1] == wrap_pre, "next_seq wrap guard re-keys active timers in relative seq order")
	heap_ss.remove(pre_id)
	heap_ss.remove(wrap_id1)
	heap_ss.remove(wrap_id2)

	// Milestone 1: core_profile_snapshot(FALSE) vs core_profile_snapshot(TRUE) + PROFILE_STOP cleanup.
	var/list/snap_proc_only = core_profile_snapshot(FALSE)
	smoke_check(islist(snap_proc_only) && istext(snap_proc_only["procs"]) && isnull(snap_proc_only["sendmaps"]), "core_profile_snapshot(FALSE) returns procs JSON and omits sendmaps")
	world.Profile(PROFILE_START)
	world.Profile(PROFILE_START, "sendmaps")
	var/list/snap_both = core_profile_snapshot(TRUE)
	world.Profile(PROFILE_STOP)
	world.Profile(PROFILE_STOP, "sendmaps")
	smoke_check(islist(snap_both) && istext(snap_both["procs"]) && istext(snap_both["sendmaps"]) && islist(json_decode(snap_both["procs"])) && islist(json_decode(snap_both["sendmaps"])), "core_profile_snapshot(TRUE) captures both procs and sendmaps JSON cleanly")

	// Milestone 1: Scheduler overrun counter vs cooperative MC_TICK_CHECK yield.
	var/saved_tick_lim = scheduler_tick_limit
	var/saved_share_lim = scheduler_share_limit
	sleep(1)
	var/base_u = world.tick_usage
	scheduler_share_limit = base_u + 5
	scheduler_tick_limit = base_u + 40
	var/datum/subsystem/smoke_yield_probe/yield_probe = new
	yield_probe.name = "Smoke yield"
	yield_probe.state = SS_RUNNING
	yield_probe.ignite(FALSE)
	smoke_check(yield_probe.state == SS_PAUSED && yield_probe.overruns == 0 && !findtext(yield_probe.stat_entry(), "(overruns:"), "cooperative MC_TICK_CHECK yield within tick_limit does not increment overruns")

	sleep(1)
	base_u = world.tick_usage
	scheduler_share_limit = base_u + 5
	scheduler_tick_limit = base_u + 40
	var/datum/subsystem/smoke_overrun_probe/overrun_probe = new
	overrun_probe.name = "Smoke overrun"
	overrun_probe.target_usage = base_u + 10
	overrun_probe.state = SS_RUNNING
	overrun_probe.ignite(FALSE)
	smoke_check(overrun_probe.overruns == 1 && findtext(overrun_probe.stat_entry(), "(overruns: 1)"), "unpaused share-budget breach increments overruns and displays in stat_entry")

	sleep(1)
	base_u = world.tick_usage
	scheduler_share_limit = base_u + 15
	scheduler_tick_limit = base_u + 5
	var/datum/subsystem/smoke_yield_probe/limit_probe = new
	limit_probe.name = "Smoke limit"
	limit_probe.state = SS_RUNNING
	limit_probe.ignite(FALSE)
	smoke_check(limit_probe.overruns == 1, "exceeding scheduler_tick_limit on exit increments overruns even after pause")

	scheduler_tick_limit = saved_tick_lim
	scheduler_share_limit = saved_share_lim

	// Free-view PR 1 foundation: helper tiles, map_turn pure geometry/controller, and creature_depth.
	var/icon/fv_tiles = icon('core/icons/free_view_tiles.dmi')
	var/list/fv_states = icon_states(fv_tiles)
	smoke_check(("" in fv_states) && ("white" in fv_states) && ("light" in fv_states) && ("ramp" in fv_states), "free_view_tiles.dmi contains blank, white, light, and ramp states")
	smoke_check(isnull(fv_tiles.GetPixel(16, 16, "")) && lowertext(copytext(fv_tiles.GetPixel(16, 16, "white"), 1, 8)) == "#ffffff", "free_view_tiles.dmi blank and white states have expected pixels")
	smoke_check(!isnull(fv_tiles.GetPixel(16, 16, "light")) && !isnull(fv_tiles.GetPixel(16, 16, "ramp")), "free_view_tiles.dmi light and ramp LUT states are opaque")

	smoke_check(map_turn_angle_norm(-90) == 270 && map_turn_fold(270) == -90 && map_turn_fold(180) == 180 && map_turn_fold(-180) == 180, "map_turn angle normalization and folding wrap correctly")
	smoke_check(map_turn_dir2angle(EAST) == 90 && map_turn_dir2angle(SOUTH) == 180 && map_turn_dir2angle(WEST) == 270 && map_turn_angle2dir(134) == EAST && map_turn_angle2dir(136) == SOUTH, "map_turn cardinal dir/angle conversions round-trip")
	smoke_check(map_turn_same_view(7, "15x15") && !map_turn_same_view(7, "17x15"), "map_turn_same_view matches numeric and WxH views")
	var/fv_grown = map_turn_grown_view("15x15")
	var/fv_grown_tilt = map_turn_grown_view("15x15", null, TILT_SQUASH)
	smoke_check(fv_grown == "25x25" && fv_grown_tilt == "33x33" && map_turn_grown_from(fv_grown, "15x15") && isnull(map_turn_grown_view("41x41")), "map_turn_grown_view computes odd/even parity diagonal views and enforces caps")
	smoke_check(map_turn_grown_view("41x41", null, 1, MAP_TURN_SPARE, MAP_TURN_VIEW_MAX, MAP_TURN_VIEW_TILT_MAX, TRUE) == "49x49" && map_turn_grown_view("40x30", null, TILT_SQUASH, MAP_TURN_SPARE, MAP_TURN_VIEW_MAX, MAP_TURN_VIEW_TILT_MAX, TRUE) == "58x58", "map_turn_grown_view clamp_max preserves parity up to cap")
	var/list/fv_tile_sq = map_turn_tile(48, 48 + round(32 * TILT_SQUASH), "3x3", 0, 0, 0, 0, 0, 0, 0, TILT_SQUASH)
	smoke_check(fv_tile_sq[1] == 0 && fv_tile_sq[2] == 1, "map_turn_tile un-squashes vertical offset when tilted")
	var/list/fv_pad = map_turn_pad("15x15", fv_grown)
	smoke_check(fv_pad[1] == 160 && fv_pad[2] == 160, "map_turn_pad returns per-side pixel padding")
	smoke_check(abs(map_turn_zoom("15x15", "960x960", "960x960") - 2) < 0.001 && map_turn_pane("960x480", 32)[1] == 30, "map_turn_zoom and map_turn_pane compute stretch zoom and visible tiles")
	smoke_check(map_turn_loc_shift("WEST+1:8,SOUTH+2:4", 160, 160) == "WEST+5:40,SOUTH+6:36" && map_turn_loc_shift("CENTER,NORTHWEST", 160, 160) == "CENTER,NORTHWEST", "map_turn_loc_shift shifts edge words inward and ignores CENTER/NORTHWEST")
	smoke_check(map_turn_loc_shift("TOP,LEFT", 64, 32) == "TOP-2:32,LEFT+1:32" && map_turn_loc_shift("EAST-4,TOP:-232", 64, 32) == "EAST-7:32,TOP-10:56" && map_turn_loc_shift("TOPLEFT,BOTTOMRIGHT", 64, 32) == "TOPLEFT,BOTTOMRIGHT", "map_turn_loc_shift shifts tg TOP/LEFT/RIGHT/BOTTOM edge words and skips corner names")
	smoke_check(map_turn_loc_shift("WEST,SOUTH to EAST,SOUTH", 64, 32) == "WEST+1:32,SOUTH+0:32 to EAST-3:32,SOUTH+0:32", "map_turn_loc_shift handles strip ranges")
	smoke_check(map_turn_loc_tiles("5:4,7", 3, 2, "15x15") == "8:4,9" && map_turn_loc_tiles("14,14", 5, 5, "15x15") == "15,15" && map_turn_loc_tiles("WEST+1,SOUTH", 3, 2, "15x15") == "WEST+1,SOUTH", "map_turn_loc_tiles shifts and clamps numeric screen_locs only")
	var/list/fv_mpx = map_turn_parse_mouse_pixels("icon-x=4&screen-loc=3:10,2:5")
	var/list/fv_mpx_map = map_turn_parse_mouse_pixels("screen-loc=mapwindow.map:3:10,2:5")
	var/list/fv_mpx_nopx = map_turn_parse_mouse_pixels("screen-loc=mapwindow.map:3,2")
	smoke_check(fv_mpx && fv_mpx[1] == 74 && fv_mpx[2] == 37 && fv_mpx_map && fv_mpx_map[1] == 74 && fv_mpx_map[2] == 37 && fv_mpx_nopx && fv_mpx_nopx[1] == 80 && fv_mpx_nopx[2] == 48, "map_turn_parse_mouse_pixels decodes plain and map-prefixed screen-loc coordinates")
	var/matrix/fv_mat = map_turn_matrix(90, 10, 0, 10, 0)
	smoke_check(abs(fv_mat.a) < 0.01 && abs(fv_mat.b - 1) < 0.01 && abs(fv_mat.c - 10) < 0.01 && abs(fv_mat.f - 10) < 0.01, "map_turn_matrix rotates clockwise about pivot")

	// Turned click math & resolution on the 4x4 smoke map.
	var/turf/mt_eye = locate(2, 2, 1)
	var/turf/mt_east = locate(3, 2, 1)
	var/turf/mt_north = locate(2, 3, 1)
	var/obj/smoke_item/mt_item = new(mt_north)
	mt_item.mouse_opacity = 1
	mt_item.layer = MOB_LAYER
	// In a 3x3 view centered on (2,2), screen pixel (80, 48) is tile (3,2) = (+1, 0) when square; turned 90 deg CW it maps to (0, +1) = (2,3).
	var/list/mt_res = map_turn_resolve(null, mt_eye, "3x3", 90, "auto", 0, 0, mt_east, 80, 48)
	smoke_check(mt_res["seen"] == mt_north && mt_res["flat"] == mt_east && mt_res["verdict"] == "flat" && mt_res["target"] == mt_item && mt_res["moved"], "map_turn_resolve remaps flat-resolved clicks onto the rotated tile target")
	var/list/mt_res_client = map_turn_resolve(null, mt_eye, "3x3", 90, "client", 0, 0, mt_east, 80, 48)
	smoke_check(mt_res_client["target"] == mt_east && !mt_res_client["moved"], "map_turn_resolve leaves clicks untouched in client mode")
	var/turf/mt_south = locate(2, 1, 1)
	var/turf/mt_west = locate(1, 2, 1)
	// Screen pixel (80, 48) is (+1, 0) from center in screen space.
	smoke_check(map_turn_turf(mt_eye, 80, 48, "3x3", 0, 0, 0, 0, 0, 0, 0, 1, 0) == mt_east && map_turn_turf(mt_eye, 80, 48, "3x3", 0, 0, 0, 0, 0, 0, 0, 1, 90) == mt_south && map_turn_turf(mt_eye, 80, 48, "3x3", 0, 0, 0, 0, 0, 0, 0, 1, 180) == mt_west && map_turn_turf(mt_eye, 80, 48, "3x3", 0, 0, 0, 0, 0, 0, 0, 1, 270) == mt_north, "map_turn_turf maps screen offsets back to world turfs across all four quarters")
	qdel(mt_item)

	// /datum/map_turn controller: plane masters (/atom/movable), HUD shift/restore, press/take_pressed ref safety, Destroy cleanup.
	var/datum/map_turn/smoke/mt = new(null)
	var/atom/movable/smoke_plane_host/existing_master = new(null)
	existing_master.plane = 0
	var/atom/movable/smoke_plane_host/mask_master = new(null)
	mask_master.plane = -2
	mask_master.render_target = "*mask-test"
	mt.mock_existing["0"] = existing_master
	mt.mock_existing["-2"] = mask_master
	var/list/mt_masters = mt.masters(null)
	smoke_check((existing_master in mt_masters) && !(mask_master in mt_masters) && mt_masters.len == 2 && istype(mt.own["-1"], /atom/movable/map_turn_plane) && mt.own["-1"].blend_mode == BLEND_ADD, "map_turn masters() reuses existing /atom/movable masters, skips * masks and >= hud_plane, and creates fallback planes")
	smoke_check(mt.draw(null, 45, 0) && mt.angle == 45 && mt.angle_now() == 45, "map_turn draw() applies rotation across active masters")
	var/atom/movable/map_turn_plane/mt_pruned = mt.own["-1"]
	mt.mock_planes = list(-2, 0, 20)
	mt_masters = mt.masters(null)
	smoke_check(QDELETED(mt_pruned) && isnull(mt.own["-1"]) && mt_masters.len == 1, "map_turn masters() prunes stale owned plane masters when turned_planes() shrinks")
	mt.mock_planes = list(-2, 20)
	mt.mock_rest = 64
	mt.draw(null, 45, 0)
	smoke_check(!(existing_master in mt.turned) && existing_master.transform.a == 64 && existing_master.transform.b == 0, "map_turn draw() gives a master that left turned_planes() its unturned_matrix()")
	mt.mock_rest = 1
	mt.mock_planes = list(-2, -1, 0, 20)
	mt.draw(null, 45, 0)
	smoke_check((existing_master in mt.turned) && abs(existing_master.transform.a - cos(45)) < 0.01, "map_turn draw() turns a master again once its plane is back in turned_planes()")
	mt.masters(null)
	var/atom/movable/smoke_plane_host/hud_edge = new(null)
	hud_edge.screen_loc = "WEST+1:4,SOUTH+1:2"
	var/atom/movable/smoke_plane_host/hud_tg = new(null)
	hud_tg.screen_loc = "TOP,LEFT"
	var/atom/movable/smoke_plane_host/hud_pin = new(null)
	hud_pin.screen_loc = "4,5"
	mt.base_view = "15x15"
	mt.pad_x = 64
	mt.pad_y = 32
	mt.pinned_atom = hud_pin
	smoke_check(mt.shift_hud(list(hud_edge, hud_tg, hud_pin)) == 3 && hud_edge.screen_loc == "WEST+2:36,SOUTH+1:34" && hud_tg.screen_loc == "TOP-2:32,LEFT+1:32" && hud_pin.screen_loc == "6,6", "map_turn shift_hud() shifts Civ13, tg TOP/LEFT, and tile-pinned objects")
	mt.restore_hud(list(hud_edge, hud_tg, hud_pin))
	smoke_check(hud_edge.screen_loc == "WEST+1:4,SOUTH+1:2" && hud_tg.screen_loc == "TOP,LEFT" && hud_pin.screen_loc == "4,5", "map_turn restore_hud() restores original screen_locs")
	var/obj/smoke_item/drag_real = new(mt_north)
	var/obj/smoke_item/drag_rep = new(mt_east)
	mt.pressed = WEAKREF(drag_real)
	mt.pressed_as = WEAKREF(drag_rep)
	smoke_check(mt.take_pressed(drag_rep) == drag_real && isnull(mt.pressed), "map_turn take_pressed() resolves recorded drag target via WEAKREF")
	mt.pressed = WEAKREF(drag_real)
	mt.pressed_as = WEAKREF(drag_rep)
	qdel(drag_real)
	smoke_check(mt.take_pressed(drag_rep) == drag_rep, "map_turn take_pressed() falls back cleanly when target was qdeleted")
	qdel(drag_rep)
	var/atom/movable/map_turn_plane/mt_owned_plane = mt.own["-1"]
	qdel(mt)
	smoke_check(QDELETED(mt_owned_plane), "map_turn Destroy() cleans up owned fallback plane masters")
	qdel(existing_master)
	qdel(mask_master)
	qdel(hud_edge)
	qdel(hud_tg)
	qdel(hud_pin)

	// Per-screen creature_depth foundation: depth key/layer math, lazy after overlay, hide/set_layer/keep_together/show round-trip.
	var/mob/smoke_dancer/cd_mob = new(locate(2, 3, 1))
	cd_mob.layer = MOB_LAYER + 0.01
	cd_mob.appearance_flags &= ~KEEP_TOGETHER
	smoke_check(creature_depth_key(cd_mob, NORTH) == -3 && creature_depth_key(cd_mob, SOUTH) == 3 && creature_depth_key(cd_mob, EAST) == -2 && creature_depth_key(cd_mob, WEST) == 2, "creature_depth_key orders rows/columns for all four cardinals")
	smoke_check(core_hooks().creature_depth_fits(cd_mob), "creature_depth_fits accepts a standard game-plane mob")
	var/mutable_appearance/cd_after = creature_depth_after(cd_mob.icon)
	smoke_check(cd_after && (cd_after.appearance_flags & KEEP_APART) && cd_after.plane == FLOAT_PLANE && cd_after.layer == FLOAT_LAYER, "creature_depth_after creates a KEEP_APART terminator without hardcoded dmi paths")
	cd_mob.creature_depth_hide()
	creature_depth_hidden_mobs()[cd_mob] = TRUE
	smoke_check(cd_mob.creature_depth_hidden && cd_mob.layer == FLOAT_LAYER && cd_mob.render_target == "*creature-\ref[cd_mob]" && (cd_mob.appearance_flags & KEEP_TOGETHER) && cd_mob.creature_depth_loose && abs(creature_depth_true_layer(cd_mob) - (MOB_LAYER + 0.01)) < 0.0001, "creature_depth_hide switches mob to FLOAT_LAYER render_target and preserves true layer")
	cd_mob.creature_depth_set_layer(MOB_LAYER + 0.02)
	smoke_check(cd_mob.layer == FLOAT_LAYER && abs(creature_depth_true_layer(cd_mob) - (MOB_LAYER + 0.02)) < 0.0001, "creature_depth_set_layer updates kept layer while hidden")
	var/mob/smoke_dancer/cd_mob_south = new(locate(2, 2, 1))
	cd_mob_south.layer = MOB_LAYER + 0.02
	cd_mob_south.creature_depth_hide()
	var/image/cd_img_n = cd_mob.creature_depth_image(NORTH)
	var/image/cd_img_s = cd_mob.creature_depth_image(SOUTH)
	var/image/cd_south_n = cd_mob_south.creature_depth_image(NORTH)
	var/image/cd_south_s = cd_mob_south.creature_depth_image(SOUTH)
	smoke_check(cd_img_n && cd_img_s && cd_img_n != cd_img_s && cd_img_n.render_source == cd_mob.render_target && (cd_img_n.appearance_flags & (RESET_COLOR | RESET_ALPHA | RESET_TRANSFORM | KEEP_TOGETHER | KEEP_APART)) && cd_south_n.layer > cd_img_n.layer && cd_img_s.layer > cd_south_s.layer, "creature_depth_image creates per-direction live depth images with proper sorting")
	cd_mob_south.creature_depth_show()
	qdel(cd_mob_south)
	cd_mob.creature_depth_keep_together(TRUE)
	cd_mob.creature_depth_show()
	smoke_check(!cd_mob.creature_depth_hidden && isnull(cd_mob.render_target) && abs(cd_mob.layer - (MOB_LAYER + 0.02)) < 0.0001 && (cd_mob.appearance_flags & KEEP_TOGETHER) && isnull(cd_mob.creature_depth_images) && !(cd_mob in creature_depth_hidden_mobs()), "creature_depth_show restores direct rendering, true layer, KEEP_TOGETHER, and prunes hidden list")
	cd_mob.step_y = -16
	smoke_check(creature_depth_inside(cd_mob, NORTH) > 0 && creature_depth_inside(cd_mob, SOUTH) < 0 && order_inside(cd_mob, 0, 1) > 0, "creature_depth_inside and order_inside break sub-tile step ties toward the viewer")
	qdel(cd_mob)

	// Free-view PR 2 core 2.5D renderer: pure geometry, shader collapse, sprite slicing, and /datum/free_view lifecycle.
	smoke_check(free_view_blend_rgb("#fe8040", "#000000", 0.5) == "#7f4020" && tilt_lit("#ff8040", "#808080") == "#804020", "free_view_blend_rgb and tilt_lit blend and multiply hex colors")
	var/list/fv_so = free_view_screen_offset(10, 20, 90)
	smoke_check(fv_so[1] == -20 && fv_so[2] == 10 && free_view_quarter(134) == 90 && free_view_quarter(136) == 180, "free_view_screen_offset and free_view_quarter match quarter projections")
	var/matrix/fv_up = free_view_upright(0, 0, null, TILT_SQUASH, 32)
	smoke_check(abs(fv_up.e - (1 / TILT_SQUASH)) < 0.01 && abs(fv_up.f - (32 / TILT_SQUASH)) < 0.01, "free_view_upright counter-squashes height and lifts vertically")
	var/matrix/fv_bm = free_view_beam(90, 0, list(4, 8), 0, TILT_SQUASH, 16)
	smoke_check(abs(fv_bm.b + 1) < 0.01 && abs(fv_bm.d - 1) < 0.01 && abs(fv_bm.c - 4) < 0.01 && abs(fv_bm.f - 38.4) < 0.05, "free_view_beam aligns beam transform with quarter and emitter anchor")
	var/list/fv_sub = free_view_between(list(matrix(), matrix(1, 0, 10, 0, 1, 20)), 2)
	smoke_check(fv_sub.len == 3 && abs(fv_sub[2].c - 5) < 0.01 && abs(fv_sub[2].f - 10) < 0.01, "free_view_between subdivides consecutive transforms linearly")
	smoke_check(free_view_step_at(list(1, 2), 3) == 5 && free_view_step_time(list(1, 2), 3) == 2 && free_view_steps(list(3, 1, 1)).len == 2, "order.dm step timing helpers aggregate scalar and list durations")
	var/list/fv_pan = free_view_pan_at(list(0, 32, 160, 0, 100, 4, SINE_EASING), 101)
	var/list/fv_pan_out = free_view_pan_at(list(0, 0, 100, 0, 100, 3, SINE_EASING | EASE_OUT), 101)
	smoke_check(fv_pan[1] == 23 && fv_pan[2] == 27 && fv_pan_out[1] == 50 && free_view_pan_at(list(0, 0, 64, 0, 100, 4, LINEAR_EASING), 103)[1] == 48, "free_view_pan_at follows an eased move of the client's pixel offset")
	smoke_check(order_rows_left(list(-32, 0), 0.8, 0.6) == order_rows_left(list(-32, 4), 0.8, 0.6) && order_rows_left(list(-32, 0), 0.8, 0.6) > 0.79 && !order_rows_left(list(0, 32), 0.8, 0.6), "order.dm a step round a corner is ordered by the whole tile it leaves")
	var/list/fv_flat_m = list(0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1, 0.5, 0.25, 0.75, 0)
	var/list/fv_grad_m = list(0.2,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1, 0.5, 0.25, 0.75, 0)
	smoke_check(tilt_uniform_rgb(fv_flat_m) == "#7f3fbf" && isnull(tilt_uniform_rgb(fv_grad_m)), "tilt_uniform_rgb collapses flat 20-float matrices and preserves visible gradients")
	var/image/free_view_picture/fv_sh = new('core/icons/free_view_tiles.dmi', null, "light")
	tilt_shade(fv_sh, fv_flat_m, 'core/icons/free_view_tiles.dmi')
	smoke_check(fv_sh.icon_state == "white" && fv_sh.color == "#7f3fbf", "tilt_shade collapses flat plain face to 1-pass white tint")
	tilt_shade(fv_sh, fv_grad_m, 'core/icons/free_view_tiles.dmi')
	smoke_check(fv_sh.icon_state == "light" && islist(fv_sh.color), "tilt_shade switches back to 20-float light LUT on gradient")
	var/list/fv_art = tilt_art('core/icons/free_view_tiles.dmi', "white", SOUTH)
	smoke_check(fv_art && fv_art[1] == 1 && fv_art[2] == 32 && fv_art[3] == 1 && fv_art[4] == 32 && lowertext(fv_art[6]) == "#ffffff" && !isnull(tilt_back(fv_art)), "tilt_art and tilt_back extract bounds, side texture, lid color, and back face")
	var/list/fv_tbl_art = tilt_table_art('core/icons/free_view_tiles.dmi', "white", SOUTH, 5, "white")
	smoke_check(fv_tbl_art && fv_tbl_art[1] && fv_tbl_art[2] && fv_tbl_art[3] == 16, "tilt_table_art slices table top, skirt, and edge reach")
	var/list/fv_seat = tilt_seat_art(icon('core/icons/free_view_tiles.dmi', "white", SOUTH, 1), icon('core/icons/free_view_tiles.dmi', "white", SOUTH, 1))
	smoke_check(fv_seat && fv_seat.len == 7 && fv_seat[6] == 32, "tilt_seat_art slices chair front, seat, back, and rear")
	var/turf/fv_turf = locate(3, 3, 1)
	var/obj/fv_box = new(fv_turf)
	fv_box.icon = 'core/icons/free_view_tiles.dmi'
	fv_box.icon_state = "white"
	var/list/fv_sofa = tilt_sofa_art(fv_box)
	smoke_check(fv_sofa && fv_sofa["seat"] && fv_sofa["back"] && fv_sofa["rear"], "tilt_sofa_art slices generic sofa faces without hardcoded sofa types")
	var/datum/free_view/fv = new(null)
	fv.fv_tiles_ic = 'core/icons/free_view_tiles.dmi'
	fv.centre = fv_turf
	fv.depth_update(45)
	var/list/fv_rp = fv.raised_piece(fv_turf, null, "#808080", "front", 0, TILT_STOREY, TILT_FACE, 0, TRUE)
	var/image/free_view_picture/fv_rpi = fv_rp[1]
	smoke_check(istype(fv_rpi) && fv_rpi.plain_pos && fv_rpi.tilt_key == "front,0,[TILT_STOREY]" && fv_rpi.icon_state == "white" && fv_rpi.plane == fv.tilt_plane, "raised_piece builds 1-pass uniform face with draw_raised_fast metadata")
	var/list/fv_sp_box = fv.solid_pieces(fv_box, TILT_SHAPE_BOX, NORTH | SOUTH | EAST | WEST)
	var/list/fv_sp_chair = fv.solid_pieces(fv_box, TILT_SHAPE_CHAIR, NORTH | SOUTH | EAST | WEST)
	var/list/fv_sp_sofa = fv.solid_pieces(fv_box, TILT_SHAPE_SOFA, NORTH | SOUTH | EAST | WEST)
	var/list/fv_sp_face = fv.solid_pieces(fv_box, TILT_SHAPE_FACE, SOUTH | EAST)
	smoke_check(fv_sp_box.len >= 5 && fv_sp_chair.len >= 5 && fv_sp_sofa.len >= 5 && fv_sp_face.len == 1, "solid_pieces builds 3D faces for BOX, CHAIR, SOFA, and FACE shapes")
	var/list/fv_kept = fv.raised_keep(list(fv_rp), list(fv.raised_piece(fv_turf, null, "#808080", "front", 0, TILT_STOREY, TILT_FACE, 0, TRUE)), FALSE)
	smoke_check(fv_kept[fv_rpi], "raised_keep reuses identical raised wall images")
	var/list/fv_skeep = fv.solid_keep(fv_sp_face, fv.solid_pieces(fv_box, TILT_SHAPE_FACE, SOUTH | EAST))
	smoke_check(fv_skeep[fv_sp_face[1][1]], "solid_keep reuses identical solid furniture images")
	smoke_check(!free_view_area_lift(null) && free_view_area_lift(fv_turf) * 8192 == fv_turf.y + fv_turf.x / 32, "free_view_area_lift tells how much higher the client draws what an area wears")
	var/turf/fv_pond = locate(3, 2, 1)
	var/fv_ground_layer = fv_pond.layer
	fv.mirror_wets = list()
	fv_pond.layer = FREE_VIEW_MIRROR_LAYER - 0.01
	smoke_check(fv.mirror_wet(fv_turf, 0) == 2 && fv.mirror_wet(fv_turf, 180) == 0 && fv.mirror_wet(fv_pond, 0) & 1, "mirror_wet finds the water before a thing, whichever way the view faces")
	fv_pond.layer = fv_ground_layer
	var/icon/fv_ripples = free_view_rippled('core/icons/free_view_tiles.dmi', "white", SOUTH)
	smoke_check(fv_ripples && free_view_rippled('core/icons/free_view_tiles.dmi', "white", SOUTH) == fv_ripples, "free_view_rippled makes the moving picture of a look once")
	smoke_check(!fv.text_plane_wanted() && !fv.text_plane_on, "the plane of overhead text rests while nobody talks")
	fv.text_plane_use()
	smoke_check(fv.text_plane_wanted(), "text_plane_use keeps it turned for a while")
	fv.fade_in(fv_rpi)
	smoke_check(fv.fades[fv_rpi] && fv_rpi.alpha == 0, "fade_in registers active fade starting at alpha 0")
	var/image/fv_stand_in = image(null, fv_box)
	fv.person_replaced(fv_box, fv_stand_in)
	var/fv_stood_in = fv_stand_in.override
	fv.person_replaced(fv_box, fv_stand_in, TRUE)
	var/fv_own_seen = !fv_stand_in.override
	fv.fades[fv_stand_in] = TRUE
	fv.person_replaced(fv_box, fv_stand_in)
	smoke_check(fv_stood_in && fv_own_seen && !fv_stand_in.override, "person_replaced has a person drawn once, but both of them while one fades")
	fv.fades -= fv_stand_in
	fv.tip_from = 0
	fv.tip_to = 1
	fv.tip_start = world.time
	fv.tip_time = 10
	smoke_check(abs(fv.tip_at(world.time + 5) - 0.75) < 0.01, "tip_at applies quadratic ease-out interpolation")
	var/list/fv_gm = fv.straight_gm_of(list(matrix(), matrix()), list(free_view_ground_matrix(0, TILT_SQUASH), free_view_ground_matrix(15, TILT_SQUASH)))
	smoke_check(fv_gm.len == 2 && fv_gm[1].len == 10 && abs(fv_gm[1][5] - TILT_SQUASH) < 0.01, "straight_gm_of pre-multiplies ground and picture matrices")
	fv.frustum_active = TRUE
	fv.frustum_vecs = list(list(0, 1, 3, 3))
	fv.clear_raised(FALSE)
	smoke_check(!fv.frustum_active && isnull(fv.frustum_vecs), "clear_raised(FALSE) clears frustum_active and frustum_vecs")
	var/list/fv_dw_piece = fv.raised_piece(fv_box, null, "#808080", "top", TILT_STOREY, 0, TILT_TOP, 0, TRUE)
	fv.raised[fv_turf] = list("", list(fv_dw_piece), null, 0, 99, 0, 0)
	fv.raised_from = fv_turf
	var/list/fv_dw_gone = list()
	fv.door_wall_anew(fv_box, fv_dw_gone)
	smoke_check(!fv.raised[fv_turf] && isnull(fv.raised_from) && fv_dw_gone.len == 1, "door_wall_anew drops existing wall on shut door turf so wall redraws after door blank")
	var/fv_later = world.time + 600
	fv.scanned = list()
	fv.scanned[fv_turf] = fv_later
	fv.raised_from = fv_turf
	fv.tile_changed(fv_turf)
	var/fv_tc_bare = fv.scanned[fv_turf] < fv_later && fv.raised_from == fv_turf
	fv.scanned[fv_turf] = fv_later
	fv.sites[fv_turf] = list(list(), list(), list(), 0, null, list())
	fv.tile_changed(fv_turf)
	smoke_check(fv_tc_bare && fv.scanned[fv_turf] <= world.time && isnull(fv.raised_from), "tile_changed has a tile with something raised drawn at the next look, and bare ground only read again")
	fv.sites[fv_turf] = list(list("0" = fv_box), list(), list(), 0, null, null, list())
	var/fv_hides = 0
	var/fv_shows = 0
	for (var/list/fv_face in fv.raised_pieces(fv_turf, 99))
		var/image/fv_face_image = fv_face[1]
		if (fv_face_image.loc != fv_box)
			continue
		if (fv_face_image.override)
			fv_hides += fv_face_image.icon || fv_face_image.overlays.len ? 100 : 1
		else
			fv_shows++
	smoke_check(fv_hides == 1 && fv_shows, "raised_pieces hides a built wall, door or window by an empty picture of its own ([fv_hides] hide, [fv_shows] show)")
	var/list/fv_cuts_were = fv.cuts
	var/list/fv_look_tiles = list(fv_turf, get_step(fv_turf, EAST))
	fv.cuts = list()
	fv.cuts[fv_turf] = 0
	fv.cuts[fv_look_tiles[2]] = 99
	fv.cuts_kept(fv_look_tiles)
	fv.cuts = list()
	fv.cuts[fv_look_tiles[2]] = 0
	var/list/fv_cuts_kept = fv.cuts_kept(fv_look_tiles)
	smoke_check(fv_cuts_kept[fv_turf] == 0 && !isnull(fv_cuts_kept[fv_turf]) && fv_cuts_kept[fv_look_tiles[2]] == 0, "cuts_kept still knows where a tile was cut after a look that did not ask about it")
	fv.cuts = fv_cuts_were
	fv.cuts_known = null
	smoke_check(fv.drawn_for_quarter(list("F,0", list(), null, 0, 0, 0, fv.quarter + 90, 0), TRUE) && !fv.drawn_for_quarter(list("0,0", list(), null, 0, 0, 0, fv.quarter + 90, 0), FALSE), "drawn_for_quarter takes a floor made in another quarter, and no wall")
	var/list/fv_fade_was = list(fv.raised_piece(fv_turf, null, "#808080", "top", 8, 0, TILT_TOP, 0, TRUE))
	var/list/fv_fade_now = list(fv.raised_piece(fv_turf, null, "#808080", "top", TILT_STOREY, 0, TILT_TOP, 0, TRUE))
	var/image/fv_fade_out = fv_fade_was[1][1]
	var/image/fv_fade_in = fv_fade_now[1][1]
	fv.run_later = TRUE
	fv.swap_pieces(fv_fade_was, fv_fade_now, null, 0, 99, list())
	fv.run_later = FALSE
	smoke_check(fv.leaving[fv_fade_out] && !fv_fade_out.override && fv_fade_in.override, "swap_pieces leaves the hiding of a wall to the picture that fades in")
	fv.leaving = list()
	fv.fades = list()
	var/fv_wide = world.maxx
	world.maxx = 20
	for (var/fv_x = 6 to 18)
		var/turf/fv_pane = locate(fv_x, 3, 1)
		fv.scanned[fv_pane] = world.time + 600
		fv.sites[fv_pane] = list(list(), list("0" = fv_box), list(), 0, null, null, list())
	var/obj/fv_far_wall = new(locate(19, 3, 1))
	fv_far_wall.density = TRUE
	fv_far_wall.opacity = TRUE
	smoke_check(fv.wall_along(locate(6, 3, 1), 0) == fv_far_wall && isnull(fv.wall_along(locate(6, 3, 1), 1)), "wall_along finds the wall at the far end of a long row of windows")
	del(fv_far_wall)
	world.maxx = fv_wide
	fv.scanned = list()
	fv.sites = list()
	var/datum/smoke_picture_owner/fv_far = new
	var/image/free_view_picture/fv_far_a = new
	var/image/free_view_picture/fv_far_b = new
	var/image/fv_far_other = image('core/icons/free_view_tiles.dmi', fv_box)
	fv_far_a.loc = fv_box
	fv_far_b.loc = fv_box
	fv_far.images = list(fv_far_a, fv_far_b, fv_far_other)
	fv.owner = fv_far
	fv.fades[fv_far_b] = TRUE
	fv.tip_time = 0
	fv.late = list(world.time + 600)
	var/fv_late_early = !fv.send_late() && fv_far.images[1] == fv_far_a && fv.late.len == 1
	fv.late = list(world.time)
	var/fv_late_sent = !fv.send_late() && fv_far.images[1] == fv_far_b && fv_far.images[3] == fv_far_a && !fv.late.len
	fv.late = list(world.time)
	fv.turn_start = world.time
	fv.turn_time = 5
	var/fv_late_waits = !fv.send_late() && fv.late.len == 1
	fv.turn_time = 600
	smoke_check(fv_late_early && fv_late_sent && fv_late_waits && fv.send_late(), "send_late sends the pictures of things once more after a jump, never a fading one, and has them made afresh in a long turn")
	fv.turn_time = 0
	fv.fades = list()
	fv.owner = null

	// Free-view PR 3 opt-in sub-modules: hills, climb, rising, lying, swinging, carried, follow, filming.
	var/matrix/fv_hm = tilt_hill_matrix(12, 6, 0, 0, 0, 1, 0, TILT_SQUASH, 1)
	var/list/fv_hc = tilt_hill_colour(0, TILT_SQUASH, 1)
	smoke_check(abs(fv_hm.f - (12 / TILT_SQUASH)) < 0.05 && fv_hc.len == 20 && abs(fv_hc[2] - 1) < 0.01, "hills.dm tilt_hill_matrix and tilt_hill_colour compute displacement ramps")
	fv.ground_base = 0
	var/list/fv_hp = fv.hill_pieces(fv_turf, list(0, 12, 0, 12))
	smoke_check(fv_hp.len == 1 && istype(fv_hp[1][1], /image/free_view_picture), "hills.dm hill_pieces builds heightmap ramp images")
	var/image/fv_hpi = fv_hp[1][1]
	smoke_check(fv_hpi.appearance_flags & NO_CLIENT_COLOR, "hills.dm a tinted screen leaves the ramps' heights alone")
	fv.ground_base = null
	var/icon/fv_wdg = tilt_wedge('core/icons/free_view_tiles.dmi')
	smoke_check(istype(fv_wdg) && isnull(fv_wdg.GetPixel(1, 32)) && !isnull(fv_wdg.GetPixel(32, 1)), "climb.dm tilt_wedge creates lower-right triangular ramp wedge")
	var/list/fv_cl_steps = fv.fv_climb_pieces(fv_box, list(CLIMB_STEPS, 0, TILT_STOREY, NORTH, TRUE), NORTH | SOUTH | EAST | WEST, 0, 0)
	var/list/fv_cl_slope = fv.fv_climb_pieces(fv_box, list(CLIMB_SLOPE, 0, TILT_STOREY, EAST, TRUE), NORTH | SOUTH | EAST | WEST, 0, 0)
	var/list/fv_cl_ladder = fv.fv_climb_pieces(fv_box, list(CLIMB_LADDER, 0, TILT_STOREY, NORTH, TRUE), NORTH | SOUTH | EAST | WEST, 0, 0)
	var/list/fv_cl_floor = fv.fv_climb_pieces(fv_box, list(CLIMB_FLOOR, 16, 16, 0, TRUE), NORTH | SOUTH | EAST | WEST, 0, 0)
	smoke_check(fv_cl_steps.len >= 12 && fv_cl_slope.len >= 3 && fv_cl_ladder.len == 1 && fv_cl_floor.len >= 5, "climb.dm builds 3D stairs, slope, ladder, and raised floor pieces")
	var/list/fv_risen = fv.risen_matrices(fv_rpi, list(matrix()), list(0), list(list(0, 0, 16), list(0, 0, 32)))
	smoke_check(fv_risen.len == 2 && abs(fv_risen[2].f - 32) < 0.05, "rising.dm risen_matrices offsets pictures across climb waypoints")
	var/matrix/fv_rot45 = matrix()
	fv_rot45.Turn(45)
	var/matrix/fv_skew = matrix(1, 0, 0, 0, 2, 0)
	smoke_check(free_view_rides(fv_rot45) && !free_view_rides(fv_skew), "lying.dm free_view_rides accepts uniform rotation and rejects non-uniform scale")
	var/list/fv_tp = tilt_place_turned(list(0, -16, 1, 0), 90)
	smoke_check(abs(fv_tp[1] + 16) < 0.05 && abs(fv_tp[2]) < 0.05 && tilt_faces_viewer(list(0, -16, 1, 0), 0) && !tilt_faces_viewer(list(0, 16, -1, 0), 0), "swinging.dm tilt_place_turned and tilt_faces_viewer rotate and cull upright faces")
	fv_box.transform = fv_rot45
	smoke_check(abs(tilt_lean(fv_box) - 45) < 0.5, "swinging.dm tilt_lean extracts clockwise rotation angle")
	fv_box.transform = null
	var/turf/fv_turf2 = locate(4, 3, 1)
	var/list/fv_ca_src = list()
	fv_ca_src[fv_turf] = "carried-val"
	var/list/fv_ca_goes = list()
	fv_ca_goes[fv_turf] = fv_turf2
	var/list/fv_ca_out = free_view_take_along(fv_ca_src, fv_ca_goes)
	smoke_check(fv_ca_out[fv_turf2] == "carried-val" && isnull(fv_ca_src[fv_turf]), "carried.dm free_view_take_along transfers keyed turf entries cleanly")
	fv.solids[fv_box] = list(fv_box.appearance, "", fv_sp_face, fv_box.density)
	var/image/free_view_picture/fv_sl_img = fv_sp_face[1][1]
	var/fv_sl_old_key = fv_sl_img.tilt_key
	fv_box.transform = fv_rot45
	fv.run_later = TRUE
	fv.solid_leaned(list(0), 0)
	fv.run_later = FALSE
	fv_box.transform = null
	smoke_check(fv_sp_face[1][2] == fv_sl_img.tilt_key && fv_sl_img.tilt_key != fv_sl_old_key && findtext(fv_sl_img.tilt_key, ",[fv_sp_face[1][3]],[fv_sp_face[1][4]]"), "carried.dm solid_leaned updates piece key with up/tall and syncs tilt_key")
	fv.solids -= fv_box
	var/list/fv_nodes = fv.follow_swing_nodes(10, 4)
	smoke_check(fv_nodes.len >= 5 && fv_nodes[1] == 0 && fv_nodes[fv_nodes.len] == 10, "follow.dm follow_swing_nodes builds monotonic segment timeline")
	var/list/fv_fparts = film_turn_parts(90, 8, 1)
	var/fv_ftotal = 0
	for (var/list/fp in fv_fparts)
		fv_ftotal += fp[1]
	smoke_check(fv_fparts.len == 9 && abs(fv_ftotal - 90) < 0.05, "filming.dm film_turn_parts ramps in/out and sums to exact target degrees")
	var/datum/film_camera/fc = new(null)
	qdel(fc)
	smoke_check(QDELETED(fc), "filming.dm /datum/film_camera constructs and destroys cleanly")
	var/icon/fv_puff_icon = icon('core/icons/free_view_tiles.dmi', "white")
	fv_puff_icon.Scale(96, 96)
	var/obj/fv_puff = new(fv_turf)
	fv_puff.icon = fv_puff_icon
	fv_puff.pixel_x = -32
	fv_puff.pixel_y = -32
	var/client/fv_was_owner = fv.owner
	fv.owner = new /datum/smoke_picture_owner
	var/list/fv_puff_pic = fv.standing_picture(fv_puff)
	var/image/fv_puff_img = fv_puff_pic[1]
	smoke_check(!fv_puff_pic[5] && fv_puff_img.pixel_y == 32 && fv_puff_img.pixel_z == -32, "free_view.dm a picture centred on its tile stands about the middle of it")
	fv_puff.pixel_y = 0
	fv_puff_pic = fv.standing_picture(fv_puff)
	fv_puff_img = fv_puff_pic[1]
	smoke_check(fv_puff_pic[5] == 32 && !fv_puff_img.pixel_y, "free_view.dm a tall picture stands on its foot")
	fv.owner = fv_was_owner
	qdel(fv_puff)
	// Free-view #10602/#10603 sync hooks: wheels_off, sides_seen(lean), order_shift 4th element, creature_light.
	var/image/free_view_picture/fv_wo_old = new
	var/image/free_view_picture/fv_wo_new = new
	fv_wo_new.wheels_off = TRUE
	free_view_repaint(fv_wo_old, list(fv_wo_new))
	smoke_check(fv_wo_old.wheels_off == TRUE, "free_view.dm free_view_repaint copies wheels_off")
	smoke_check(!fv.floor_edge && !fv.fv_open_air(fv_turf, 1) && !fv.floor_ends(fv_turf, list(list(), list(), list("1" = fv_box))) && !length(fv.edge_pieces(fv_turf, fv_box, 64, 1, TRUE, TRUE)), "tilt.dm floors have no edges until a game says where there is open air")
	smoke_check(fv.sides_seen(0) == SOUTH && (fv.sides_seen(45) & (SOUTH | EAST)) == (SOUTH | EAST), "solid.dm sides_seen(lean) shifts visible sides for leaning vehicles")
	var/mob/smoke_traveller/fv_cl_mob = new(fv_turf)
	fv.lights[fv_turf] = "#c0d0e0"
	smoke_check(fv.creature_light(fv_cl_mob) == "#c0d0e0", "tilt.dm creature_light resolves cached tile lighting")
	// Free-view #10597 sync: creature_depth_unseen withholding fresh while keeping shown, and tilt_wall_fit 32px slicing.
	smoke_check(isnull(core_hooks().creature_depth_unseen(null)), "creature_depth_unseen defaults to null")
	var/image/cd_u_img = image(null, fv_cl_mob)
	var/list/cd_want = list()
	cd_want[fv_cl_mob] = cd_u_img
	var/list/cd_unseen = list()
	cd_unseen[fv_cl_mob] = TRUE
	var/list/cd_d_hid = creature_depth_refresh_delta(null, cd_want, cd_unseen)
	var/list/cd_d_vis = creature_depth_refresh_delta(null, cd_want, null)
	smoke_check(isnull(cd_d_hid[2]) && cd_want[fv_cl_mob] == cd_u_img && islist(cd_d_vis[2]) && (cd_u_img in cd_d_vis[2]), "creature_depth_refresh_delta withholds unseen mobs from fresh while retaining want entry")
	var/icon/fv_wall64 = icon('core/icons/free_view_tiles.dmi', "white", SOUTH, 1)
	fv_wall64.Scale(32, 64)
	for (var/list/fv_span in list(list(0, TILT_STOREY), list(TILT_DOOR, TILT_STOREY - TILT_DOOR), list(0, 8)))
		for (var/mutable_appearance/fv_laid in list(tilt_wall_overlay("", fv_span[1], fv_span[2], fv_wall64), tilt_wall_direct_overlay("", fv_span[1], fv_span[2], fv_wall64)))
			var/fv_reached = 0
			var/fv_fits = fv_laid && fv_laid.overlays.len > 0
			for (var/image/fv_part as anything in fv_laid.overlays)
				var/matrix/fv_pm = matrix(fv_part.transform)
				var/icon/fv_pcut = icon(fv_part.icon)
				if (fv_pcut.Height() != 32)
					fv_fits = FALSE
				var/fv_foot = 16 + fv_pm.e * -16 + fv_pm.f
				if (abs(fv_foot - fv_reached) > 0.01)
					fv_fits = FALSE
				fv_reached = fv_foot + 32 * fv_pm.e
			smoke_check(fv_fits && fv_reached >= 31.99, "tilt_wall_fit tiles wall overlay cleanly across full 32px face for span [fv_span[1]]..[fv_span[2]]")
	// 2.5D rotation regression checks: client.dir sync, >45 deg quarter jump, pending stop(), seen_changed wall side rebuild, and 12-elem raised_keep tilt_key.
	var/datum/smoke_fv_owner/rot_owner = new
	rot_owner.mob = fv_cl_mob
	rot_owner.eye = fv_cl_mob
	var/datum/free_view/smoke_rot/rot_fv = new(null)
	rot_fv.owner = rot_owner
	rot_fv.fv_tiles_ic = 'core/icons/free_view_tiles.dmi'
	rot_fv.centre = fv_turf
	rot_fv.planes = list()
	rot_fv.quarter = 0
	rot_fv.goal = 180
	rot_fv.start_leg(180)
	smoke_check(rot_fv.quarter == 180 && rot_owner.dir == SOUTH, "free_view start_leg jumps quarter directly for >45 deg and fv_on_leg_drawn updates owner.dir ([rot_fv.quarter], [rot_owner.dir])")
	rot_fv.quarter = 0
	rot_fv.turn_from = 0
	rot_fv.turn_to = 0
	rot_fv.turn_time = 0
	rot_fv.goal = 180
	rot_fv.held = 1
	rot_fv.leg_timer = addtimer(CALLBACK(rot_fv, TYPE_PROC_REF(/datum/free_view, next_leg)), 10, TIMER_STOPPABLE)
	rot_fv.stop()
	smoke_check(!rot_fv.held && !rot_fv.leg_timer && rot_fv.goal == 0, "free_view stop() cancels pending pre-leg timer and clears goal")
	// Wall side face rebuild on seen_changed when rotating out of square quarter (0 -> 45).
	var/turf/rot_wall = locate(fv_turf.x + 1, fv_turf.y, fv_turf.z)
	var/rot_was_dense = rot_wall.density
	var/rot_was_op = rot_wall.opacity
	rot_wall.density = TRUE
	rot_wall.opacity = TRUE
	rot_fv.tile_changed(rot_wall)
	rot_fv.quarter = 0
	rot_fv.turn_from = 0
	rot_fv.turn_to = 0
	rot_fv.goal = 0
	rot_fv.turn_time = 0
	rot_fv.looks = 1
	rot_fv.raised_from = fv_turf
	rot_fv.look_over(TRUE)
	var/rot_has_left_sq = FALSE
	if (rot_fv.raised[rot_wall])
		for (var/list/rp in rot_fv.raised[rot_wall][2])
			if (rp[2] == "left")
				rot_has_left_sq = TRUE
	// Now start a clockwise leg from 0 -> 45 while looks % 12 != 0.
	rot_fv.looks = 2
	rot_fv.turn_from = 0
	rot_fv.turn_to = 45
	rot_fv.goal = 45
	rot_fv.turn_start = world.time
	rot_fv.turn_time = 10
	rot_fv.look_over(FALSE)
	var/rot_has_left_turn = FALSE
	if (rot_fv.raised[rot_wall])
		for (var/list/rp in rot_fv.raised[rot_wall][2])
			if (rp[2] == "left")
				rot_has_left_turn = TRUE
	smoke_check(!rot_has_left_sq && rot_has_left_turn, "free_view look_over rebuilds newly visible raised wall side faces immediately on seen_changed ([rot_has_left_sq], [rot_has_left_turn])")
	rot_wall.density = rot_was_dense
	rot_wall.opacity = rot_was_op
	// raised_keep preserves piece[2] as tilt_key for 12-element solid pieces.
	var/list/rk_old = rot_fv.solid_piece(fv_box, 'core/icons/free_view_tiles.dmi', "white", "#ffffff", list(0, 0, 1, 0, 0, 1), 8, 0, 0, 0)
	var/list/rk_new = rot_fv.solid_piece(fv_box, 'core/icons/free_view_tiles.dmi', "white", "#ffffff", list(0, 0, 0, -1, 1, 0), 8, 0, 0, 0)
	var/list/rk_kept = rot_fv.raised_keep(list(rk_old), list(rk_new), TRUE)
	var/image/free_view_picture/rk_img = rk_new[1]
	smoke_check(rk_kept[rk_img] && rk_img.tilt_key == rk_new[2], "tilt.dm raised_keep preserves full key on 12-element solid pieces ([rk_img.tilt_key] vs [rk_new[2]])")
	// tilt_matrix keeps side-wall faces non-singular (det > 0) at 0 deg so Dream Seeker animate() does not blow up.
	var/matrix/tm_left = tilt_matrix("left", 0, TILT_SQUASH, 0, TILT_STOREY)
	var/matrix/tm_right = tilt_matrix("right", 0, TILT_SQUASH, 0, TILT_STOREY)
	var/det_left = tm_left.a * tm_left.e - tm_left.b * tm_left.d
	var/det_right = tm_right.a * tm_right.e - tm_right.b * tm_right.d
	smoke_check(det_left > 0 && det_right > 0, "tilt_matrix side faces stay non-singular at 0 deg (left=[det_left], right=[det_right])")
	// tilt_floor_picture handles null-icon floor atoms without throwing bad icon operation.
	var/obj/null_floor = new(fv_turf)
	null_floor.icon = null
	var/icon/null_floor_pic = tilt_floor_picture(null_floor, 'core/icons/free_view_tiles.dmi')
	smoke_check(isicon(null_floor_pic), "tilt_floor_picture returns dark backing icon for null-icon floor atoms")
	qdel(null_floor)
	// frustum_prepare uses max(size, T.pane) and adds look-ahead for non-held turns.
	var/datum/map_turn/frustum_mt = new(null)
	frustum_mt.grown_view = "25x25"
	frustum_mt.pane = list(21, 15)
	rot_fv.centre = fv_turf
	rot_fv.held = 0
	rot_fv.turn_from = 0
	rot_fv.turn_to = 2.4
	rot_fv.goal = 45
	rot_fv.turn_start = world.time
	rot_fv.turn_time = 0.4
	rot_fv.frustum_prepare(list(0, 2.4), 0, list(15, 15), frustum_mt)
	smoke_check(rot_fv.frustum_active && rot_fv.frustum_hw >= 12.5 && length(rot_fv.frustum_vecs) >= 4, "frustum_prepare covers T.pane width and non-held turn look-ahead (hw=[rot_fv.frustum_hw], vecs=[length(rot_fv.frustum_vecs)])")
	qdel(frustum_mt)
	// Side-wall pieces hide at 0 deg and fade alpha on legs entering/leaving 0 deg without interpolating into near-singular det.
	var/image/free_view_picture/edge_img = new('core/icons/free_view_tiles.dmi', fv_turf, "white")
	edge_img.plane = rot_fv.tilt_plane
	edge_img.plain_pos = TRUE
	edge_img.alpha = 255
	edge_img.tilt_key = "right,0,[TILT_STOREY]"
	var/list/edge_piece = list(edge_img, "right", 0, TILT_STOREY, TILT_FACE, 0, "#ffffff", fv_turf, "#ffffff")
	rot_fv.raised = list()
	rot_fv.raised[fv_turf] = list("edge", list(edge_piece), 0, 0, 0)
	rot_fv.solids = list()
	rot_fv.fades = list()
	rot_fv.quarter = 0
	rot_fv.straight = TRUE
	rot_fv.straight_x = fv_turf.x * 32
	rot_fv.straight_y = fv_turf.y * 32
	rot_fv.draw_raised_fast(list(0), 0, list())
	smoke_check(edge_img.alpha == 0, "draw_raised_fast hides edge-on side wall at static 0 deg (alpha=[edge_img.alpha])")
	rot_fv.draw_raised_fast(list(-1.8, 0), 0.4, list())
	var/matrix/edge_m = edge_img.transform
	var/edge_det = istype(edge_m) ? (edge_m.a * edge_m.e - edge_m.b * edge_m.d) : 0
	smoke_check(edge_img.alpha == 0 && edge_det > 0.01, "draw_raised_fast fades side wall into 0 deg while holding non-singular transform (alpha=[edge_img.alpha], det=[edge_det])")
	rot_fv.draw_raised_fast(list(-10, -7.6), 0.4, list())
	smoke_check(edge_img.alpha == 255, "draw_raised_fast restores side wall alpha away from 0 deg (alpha=[edge_img.alpha])")
	rot_fv.raised = list()
	rot_owner.dir = SOUTH
	qdel(rot_fv)
	smoke_check(rot_owner.dir == NORTH, "free_view Destroy resets owner.dir to NORTH ([rot_owner.dir])")
	qdel(rot_owner)
	qdel(fv_cl_mob)
	qdel(fv)
	qdel(fv_box)

	smoke_run_env_sim()
	smoke_run_env_ocean_weather()
	smoke_run_mfd_v2_and_assembly()
	smoke_run_assets()

/datum/core_hooks/smoke_env
	var/enabled = TRUE
	var/default_ambient_id = ENV_AMBIENT_EARTH
	var/list/sealed_cells = null
	var/list/exterior_cells = null
	var/list/ambient_overrides = null
	var/hull_rating = 1000
	var/starts_aired = TRUE
	var/cell_rad_shield = 0
	var/datum/env_rad_profile/rad_prof = null
	var/gravity_base = null
	var/traction_on = FALSE
	var/breach_pulls = 0
	var/atom/movable/last_pulled = null

/datum/core_hooks/smoke_env/New()
	..()
	sealed_cells = list()
	exterior_cells = list()
	ambient_overrides = list()

/datum/core_hooks/smoke_env/env_sim_enabled(z = 0)
	return enabled

/datum/core_hooks/smoke_env/env_ambient_id_at(turf/T, storey = 0)
	if (!T)
		return default_ambient_id
	var/key = "[T.x],[T.y],[T.z]"
	if (ambient_overrides && ambient_overrides[key])
		return ambient_overrides[key]
	return default_ambient_id

/datum/core_hooks/smoke_env/env_cell_sealed(turf/T, storey = 0)
	if (!T)
		return TRUE
	var/key = "[T.x],[T.y],[T.z]"
	if (sealed_cells && sealed_cells[key])
		return TRUE
	return T.density ? TRUE : FALSE

/datum/core_hooks/smoke_env/env_cell_is_exterior(turf/T, storey = 0)
	if (!T)
		return FALSE
	var/key = "[T.x],[T.y],[T.z]"
	return (exterior_cells && exterior_cells[key]) ? TRUE : FALSE

/datum/core_hooks/smoke_env/env_zone_starts_aired(turf/T, storey = 0)
	return starts_aired

/datum/core_hooks/smoke_env/env_cell_has_floor(turf/T, storey = 0)
	return !env_cell_is_exterior(T, storey)

/datum/core_hooks/smoke_env/env_cell_hull_rating_kpa(turf/T, storey = 0)
	return hull_rating

/datum/core_hooks/smoke_env/env_cell_rad_shield(turf/T, storey = 0)
	if (!T || env_cell_is_exterior(T, storey))
		return 0
	return cell_rad_shield

/datum/core_hooks/smoke_env/env_cell_rad_wall_atten(turf/T, storey = 0)
	return env_cell_sealed(T, storey) ? 0.5 : 0

/datum/core_hooks/smoke_env/env_atom_breach_pull(atom/movable/AM, turf/toward, delta_kpa)
	breach_pulls++
	last_pulled = AM
	if (AM && toward)
		AM.loc = toward
		return TRUE
	return FALSE

/datum/core_hooks/smoke_env/env_rad_profile_at(z)
	return rad_prof

/datum/core_hooks/smoke_env/env_gravity_base_at(turf/T, storey = 0)
	return gravity_base

/datum/core_hooks/smoke_env/env_movable_has_traction(atom/movable/AM, turf/T)
	return traction_on

/proc/smoke_run_env_sim()
	var/datum/core_hooks/prev_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_env/eh = new
	core_hooks_instance = eh

	// 1. Ambient profiles: all 10 profiles exist as lazy singletons with 0 per-turf allocations.
	var/list/all_ids = list(
		ENV_AMBIENT_EARTH, ENV_AMBIENT_ORBIT_VACUUM, ENV_AMBIENT_LUNAR_VACUUM,
		ENV_AMBIENT_MARS_THIN, ENV_AMBIENT_TOXIC_PLANET, ENV_AMBIENT_CRYO_PLANET,
		ENV_AMBIENT_OCEAN_SHELF, ENV_AMBIENT_OCEAN_OPEN, ENV_AMBIENT_OCEAN_DEEP, ENV_AMBIENT_OCEAN_ABYSS,
	)
	for (var/pid in all_ids)
		var/datum/env_ambient_profile/P = env_ambient_profile(pid)
		smoke_check(istype(P) && P.id == pid && env_ambient_profile(pid) == P, "ambient profile [pid] resolves to a singleton")
	var/datum/env_ambient_profile/p_earth = env_ambient_profile(ENV_AMBIENT_EARTH)
	var/datum/env_ambient_profile/p_orbit = env_ambient_profile(ENV_AMBIENT_ORBIT_VACUUM)
	var/datum/env_ambient_profile/p_lunar = env_ambient_profile(ENV_AMBIENT_LUNAR_VACUUM)
	var/datum/env_ambient_profile/p_mars = env_ambient_profile(ENV_AMBIENT_MARS_THIN)
	var/datum/env_ambient_profile/p_shelf = env_ambient_profile(ENV_AMBIENT_OCEAN_SHELF)
	var/datum/env_ambient_profile/p_deep = env_ambient_profile(ENV_AMBIENT_OCEAN_DEEP)
	smoke_check(abs(p_earth.pressure_kpa - ENV_ONE_ATM_KPA) < 1 && p_earth.gravity_g == ENV_GRAVITY_EARTH && !p_earth.is_liquid, "Earth ambient profile has 1 atm and 1.0 G")
	smoke_check(p_orbit.pressure_kpa == 0 && p_orbit.gravity_g == 0 && abs(p_lunar.gravity_g - ENV_GRAVITY_MOON) < 0.01 && abs(p_mars.gravity_g - ENV_GRAVITY_MARS) < 0.01 && p_mars.co2_frac > 0.9, "vacuum, lunar and Mars ambient profiles match physics targets")
	smoke_check(p_shelf.is_liquid && p_shelf.hydrostatic_kpa >= 250 && p_deep.is_liquid && p_deep.hydrostatic_kpa >= 2500, "ocean ambient profiles are liquid with hydrostatic depth pressure")

	// Build a 2x2 room at (2..3, 2..3, 2) with sealed perimeter walls; (1,1,2) is isolated exterior.
	for (var/x in 1 to 4)
		for (var/y in 1 to 4)
			if (x == 1 || x == 4 || y == 1 || y == 4)
				eh.sealed_cells["[x],[y],2"] = TRUE
	eh.sealed_cells -= "1,1,2"
	eh.exterior_cells["1,1,2"] = TRUE

	var/turf/ext_t = locate(1, 1, 2)
	var/turf/r_sw = locate(2, 2, 2)
	var/turf/r_se = locate(3, 2, 2)
	var/turf/r_nw = locate(2, 3, 2)
	var/turf/r_ne = locate(3, 3, 2)
	var/turf/hull_e = locate(4, 3, 2)

	smoke_check(isnull(env_zone_at(ext_t, 0, TRUE)) && isnull(ext_t.env_zone) && env_profile_at(ext_t, 0) == p_earth, "exterior turf returns null zone with 0 allocations")

	// 2. Sealed room zone build, molar/thermal conservation, split & merge, to_list/from_list, steady-state sleep.
	var/datum/env_zone/Z = env_zone_at(r_sw, 0, TRUE)
	smoke_check(istype(Z) && Z.tile_count == 4 && Z.sealed && abs(Z.pressure_kpa() - ENV_ONE_ATM_KPA) < 1, "sealed 2x2 room builds a 4-tile zone at 1 atm")
	// Unpressurized zone start hook + breach_portals() accessor.
	qdel(Z)
	eh.starts_aired = FALSE
	eh.default_ambient_id = ENV_AMBIENT_MARS_THIN
	eh.sealed_cells -= "4,3,2"
	eh.exterior_cells["4,3,2"] = TRUE
	var/datum/env_zone/Z_vac = env_zone_at(r_sw, 0, TRUE)
	var/list/bp = Z_vac ? Z_vac.breach_portals() : list()
	smoke_check(istype(Z_vac) && Z_vac.total_moles() == 0 && abs(Z_vac.temp_k - p_mars.temp_k) < 0.1 && !Z_vac.sealed && length(bp) == 1 && bp[1][1] == hull_e && bp[1][2] == 0, "env_zone_starts_aired=FALSE starts unpressurized at ambient temp and exposes breach_portals()")
	qdel(Z_vac)
	eh.exterior_cells -= "4,3,2"
	eh.sealed_cells["4,3,2"] = TRUE
	eh.default_ambient_id = ENV_AMBIENT_EARTH
	eh.starts_aired = TRUE
	Z = env_zone_at(r_sw, 0, TRUE)
	var/moles_start = Z.total_moles()
	Z.add_gas(5, 10, 1, 0, ENV_T20C)
	smoke_check(abs(Z.total_moles() - (moles_start + 16)) < 0.01, "add_gas conserves exact moles")
	var/list/removed = Z.remove_gas(16)
	smoke_check(islist(removed) && abs(Z.total_moles() - moles_start) < 0.05, "remove_gas returns removed moles and conserves mass")
	Z.apply_thermal(-99999)
	smoke_check(Z.temp_k >= ENV_TCMB, "apply_thermal clamps lower temperature at ENV_TCMB")
	Z.apply_thermal(99999)
	smoke_check(Z.temp_k <= ENV_MAX_TEMP_K, "apply_thermal clamps upper temperature at ENV_MAX_TEMP_K")
	Z.temp_k = ENV_T20C

	var/list/saved = Z.to_list()
	var/saved_json = json_encode(saved)
	smoke_check(istext(saved_json) && length(saved_json) > 10, "env_zone to_list produces pure-scalar JSON-safe data")
	var/datum/env_zone/Z_copy = new
	Z_copy.from_list(saved)
	smoke_check(abs(Z_copy.mol_o2 - Z.mol_o2) < 0.01 && abs(Z_copy.mol_n2 - Z.mol_n2) < 0.01 && abs(Z_copy.temp_k - Z.temp_k) < 0.01 && Z_copy.tile_count == Z.tile_count, "env_zone from_list restores exact molar and thermal state")
	qdel(Z_copy)

	// Split 2x2 room into two 1-tile zones (2,2) and (3,3) by sealing (3,2) and (2,3).
	var/datum/subsystem/env_atmos/SSa = env_atmos_ss()
	eh.sealed_cells["3,2,2"] = TRUE
	eh.sealed_cells["2,3,2"] = TRUE
	env_atmos_barrier_changed(r_se, 0)
	env_atmos_barrier_changed(r_nw, 0)
	SSa.step_once(1)
	var/datum/env_zone/Za = env_zone_at(r_sw, 0, TRUE)
	var/datum/env_zone/Zb = env_zone_at(r_ne, 0, TRUE)
	smoke_check(Za && Zb && Za != Zb && Za.tile_count == 1 && Zb.tile_count == 1, "sealing interior partition splits room into two distinct zones")

	// Enrich Za, then open (2,3) to merge Za + Zb into one 3-tile zone conserving moles.
	Za.add_gas(10, 0, 0, 0, ENV_T20C + 40)
	var/moles_ab = Za.total_moles() + Zb.total_moles()
	eh.sealed_cells -= "2,3,2"
	env_atmos_barrier_changed(r_nw, 0)
	SSa.step_once(1)
	var/datum/env_zone/Zm = env_zone_at(r_sw, 0, TRUE)
	smoke_check(Zm && Zm == env_zone_at(r_ne, 0, TRUE) && Zm.tile_count == 3 && Zm.total_moles() >= moles_ab - 0.1, "unsealing partition merges zones and conserves total moles")

	// Steady-state sleep check: converged sealed room goes inactive (0 active ticks).
	for (var/i in 1 to 10)
		SSa.step_once(1)
	var/atmos_idle_ticks = SSa.ticks_active
	smoke_check(!Zm.active && !(Zm in SSa.active_zones) && SSa.step_once(1) == 0 && SSa.ticks_active == atmos_idle_ticks, "converged sealed zone sleeps at 0 active ticks")

	// Re-open (3,2) back to full 4-tile room.
	eh.sealed_cells -= "3,2,2"
	env_atmos_barrier_changed(r_se, 0)
	SSa.step_once(1)
	Z = env_zone_at(r_sw, 0, TRUE)
	smoke_check(Z && Z.tile_count == 4, "re-opening returns full 4-tile room")

	// 3. Orbital vacuum breach depressurization + bounded breach pull + pipe net + 7-state airlock FSM.
	eh.default_ambient_id = ENV_AMBIENT_ORBIT_VACUUM
	var/p_before_breach = Z.pressure_kpa()
	var/obj/smoke_item/loose_box = new(r_ne)
	eh.sealed_cells -= "4,3,2"
	eh.exterior_cells["4,3,2"] = TRUE
	env_atmos_barrier_changed(hull_e, 0)
	for (var/step_i in 1 to 20)
		SSa.step_once(1)
	Z = env_zone_at(r_sw, 0, TRUE)
	smoke_check(Z && Z.pressure_kpa() < p_before_breach * 0.5, "orbital vacuum hull breach depressurizes room")
	smoke_check(eh.breach_pulls > 0, "orbital hull breach triggers bounded breach pull hook")
	qdel(loose_box)

	// Re-seal hull breach and restore breathable air.
	eh.exterior_cells -= "4,3,2"
	eh.sealed_cells["4,3,2"] = TRUE
	env_atmos_barrier_changed(hull_e, 0)
	SSa.step_once(1)
	Z = env_zone_at(r_sw, 0, TRUE)

	// Pipe net equalization with strict molar conservation.
	var/datum/env_pipe_net/pipe = new
	pipe.volume_m3 = 5
	pipe.add_gas(210, 790, 0, 0, ENV_T20C)
	var/combined_moles = pipe.total_moles() + Z.total_moles()
	var/z_p_before_pipe = Z.pressure_kpa()
	pipe.equalize_with_zone(Z, 0.5, 1)
	smoke_check(Z.pressure_kpa() > z_p_before_pipe && abs((pipe.total_moles() + Z.total_moles()) - combined_moles) < 0.05, "pipe net equalizes into zone with strict molar conservation")
	qdel(pipe)

	// Airlock 7-state FSM: vacuum mode and wet/dry mode.
	var/datum/env_zone/lock_ch = new
	lock_ch.tile_count = 1
	lock_ch.add_gas(21.83, 82.10, 0, 0, ENV_T20C)
	var/datum/env_airlock_fsm/vac_fsm = new
	vac_fsm.mode = "vacuum"
	vac_fsm.target_pressure_kpa = ENV_ONE_ATM_KPA
	vac_fsm.chamber = lock_ch
	vac_fsm.request_cycle(TRUE)
	var/act_vac1 = vac_fsm.step_fsm(1, 0, FALSE)
	smoke_check((act_vac1 & ENV_AIRLOCK_ACT_PUMP_OUT) && vac_fsm.state == ENV_AIRLOCK_CYCLING_OUT, "vacuum airlock FSM pumps chamber down when cycling to vacuum")
	lock_ch.remove_gas(lock_ch.total_moles())
	var/act_vac2 = vac_fsm.step_fsm(1, 0, FALSE)
	smoke_check((act_vac2 & ENV_AIRLOCK_ACT_OPEN_OUT) && vac_fsm.state == ENV_AIRLOCK_OPEN_OUT, "vacuum airlock FSM opens outer door once depressurized")
	vac_fsm.request_cycle(FALSE)
	var/act_vac3 = vac_fsm.step_fsm(1, 0, FALSE)
	smoke_check((act_vac3 & ENV_AIRLOCK_ACT_PUMP_IN) && vac_fsm.state == ENV_AIRLOCK_CYCLING_IN, "vacuum airlock FSM pressurizes chamber when cycling in")
	lock_ch.add_gas(21.83, 82.10, 0, 0, ENV_T20C)
	var/act_vac4 = vac_fsm.step_fsm(1, 0, FALSE)
	smoke_check((act_vac4 & ENV_AIRLOCK_ACT_OPEN_IN) && vac_fsm.state == ENV_AIRLOCK_OPEN_IN, "vacuum airlock FSM opens inner door once pressurized")

	var/datum/env_airlock_fsm/wet_fsm = new
	wet_fsm.mode = "wet_dry"
	wet_fsm.target_pressure_kpa = ENV_ONE_ATM_KPA
	wet_fsm.chamber = lock_ch
	wet_fsm.request_cycle(TRUE)
	var/act_wet1 = wet_fsm.step_fsm(1, 300, TRUE)
	smoke_check((act_wet1 & ENV_AIRLOCK_ACT_FLOOD) && wet_fsm.state == ENV_AIRLOCK_FLOODING, "wet/dry airlock FSM floods chamber when cycling out to ocean")
	lock_ch.add_water(1, 285)
	var/act_wet2 = wet_fsm.step_fsm(1, 300, TRUE)
	smoke_check((act_wet2 & ENV_AIRLOCK_ACT_OPEN_OUT) && wet_fsm.state == ENV_AIRLOCK_OPEN_OUT, "wet/dry airlock FSM opens outer hatch once flooded")
	wet_fsm.request_cycle(FALSE)
	var/act_wet3 = wet_fsm.step_fsm(1, 300, TRUE)
	smoke_check((act_wet3 & ENV_AIRLOCK_ACT_DRAIN) && wet_fsm.state == ENV_AIRLOCK_DRAINING, "wet/dry airlock FSM drains chamber when cycling back in")
	lock_ch.remove_water(1)
	var/act_wet4 = wet_fsm.step_fsm(1, 300, TRUE)
	smoke_check((act_wet4 & ENV_AIRLOCK_ACT_OPEN_IN) && wet_fsm.state == ENV_AIRLOCK_OPEN_IN, "wet/dry airlock FSM opens inner hatch once drained")
	qdel(vac_fsm)
	qdel(wet_fsm)
	qdel(lock_ch)

	// 4. Underwater shelf/deep hydrostatic pressure + hull crush leak + air-pocket compression + draining.
	eh.default_ambient_id = ENV_AMBIENT_OCEAN_SHELF
	var/hyd_shelf = env_hydrostatic_kpa(ext_t, 0)
	eh.default_ambient_id = ENV_AMBIENT_OCEAN_DEEP
	var/hyd_deep = env_hydrostatic_kpa(ext_t, 0)
	smoke_check(hyd_shelf >= 250 && hyd_deep >= 2500 && hyd_deep > hyd_shelf, "env_hydrostatic_kpa returns shelf and deep hydrostatic pressures")

	// Direct air-pocket compression & draining check on sealed zone.
	Z.remove_water(Z.water_tiles)
	Z.remove_gas(Z.total_moles())
	Z.add_gas(85, 320, 0, 0, ENV_T20C)
	var/p_dry = Z.pressure_kpa()
	var/v_dry = Z.air_volume_m3()
	Z.add_water(2, 280)
	smoke_check(Z.air_volume_m3() < v_dry * 0.6 && Z.pressure_kpa() > p_dry * 1.8, "water ingress shrinks air volume and compresses trapped air pocket")
	Z.remove_water(2)
	smoke_check(Z.water_tiles <= ENV_EPSILON_WATER && abs(Z.pressure_kpa() - p_dry) < 1, "draining water restores dry volume and pressure")

	// Hull crush breach leak: sealed zone under deep ocean (3000 kPa > hull_rating 1000 kPa) springs a structural leak automatically!
	eh.hull_rating = 1000
	Z.hull_rating_kpa = 1000
	Z.ambient_profile_id = ENV_AMBIENT_OCEAN_DEEP
	Z.wake()
	for (var/uw_i in 1 to 10)
		SSa.step_once(1)
	smoke_check(istype(Z.hull_leak_portal) && Z.water_tiles > 0 && Z.pressure_kpa() > p_dry, "deep ocean hydrostatic pressure crushes over-depth hull, creating leak and compressing trapped air pocket")
	eh.default_ambient_id = ENV_AMBIENT_EARTH
	Z.ambient_profile_id = ENV_AMBIENT_EARTH
	Z.wake()
	SSa.step_once(1)
	Z.remove_water(Z.water_tiles)

	// 5. Solar wind baseline + CME flare escalation + cached roof/water shielding + local inverse-square source + dosimeter smoothing.
	eh.default_ambient_id = ENV_AMBIENT_ORBIT_VACUUM
	var/datum/env_rad_profile/rprof = new
	rprof.base_solar_flux = 10
	rprof.cme_multiplier = 8
	rprof.mag_shield = 0
	rprof.atmo_shield = 0
	eh.rad_prof = rprof
	var/datum/subsystem/env_radiation/SSr = env_radiation_ss()
	SSr.force_solar_state(ENV_SOLAR_CALM, 100)
	var/list/s_calm = env_rad_sample_at(ext_t, 0)
	SSr.force_solar_state(ENV_SOLAR_CME_STORM, 100)
	var/list/s_storm = env_rad_sample_at(ext_t, 0)
	smoke_check(s_calm["solar_rate"] > 0 && s_storm["solar_state"] == ENV_SOLAR_CME_STORM && s_storm["solar_rate"] > s_calm["solar_rate"] * 2, "CME storm escalates solar wind radiation rate above calm baseline")

	eh.cell_rad_shield = 0.8
	env_rad_compute_zone_shield(Z)
	var/list/s_roof = env_rad_sample_at(r_sw, 0)
	smoke_check(Z.rad_shield_factor >= 0.75 && s_roof["solar_rate"] < s_storm["solar_rate"] * 0.35, "cached zone roof shielding attenuates solar radiation")

	eh.default_ambient_id = ENV_AMBIENT_OCEAN_SHELF
	var/list/s_water = env_rad_sample_at(ext_t, 0)
	smoke_check(s_water["solar_rate"] < s_storm["solar_rate"] * 0.1, "water column exponentially attenuates solar radiation")

	eh.default_ambient_id = ENV_AMBIENT_ORBIT_VACUUM
	eh.cell_rad_shield = 0
	SSr.force_solar_state(ENV_SOLAR_CALM, 0)
	var/datum/env_rad_source/rsrc = new
	rsrc.x = 2
	rsrc.y = 2
	rsrc.z = 2
	rsrc.storey = 0
	rsrc.intensity = 100
	rsrc.radius = 6
	rsrc.active = TRUE
	env_rad_register_source(rsrc)
	var/r_at0 = env_rad_sample_at(r_sw, 0)["local_rate"]
	var/r_at1 = env_rad_sample_at(r_se, 0)["local_rate"]
	eh.sealed_cells -= "4,2,2"
	var/r_at2_open = env_rad_sample_at(locate(4, 2, 2), 0)["local_rate"]
	eh.sealed_cells["3,2,2"] = TRUE
	var/r_at2_walled = env_rad_sample_at(locate(4, 2, 2), 0)["local_rate"]
	smoke_check(r_at0 > r_at1 && r_at1 > r_at2_open && r_at2_open > 0 && r_at2_walled < r_at2_open, "localized rad source follows inverse-square falloff and wall attenuation")
	eh.sealed_cells -= "3,2,2"
	eh.sealed_cells["4,2,2"] = TRUE
	env_rad_unregister_source(rsrc)
	smoke_check(env_rad_sample_at(r_sw, 0)["local_rate"] == 0, "unregistered rad source contributes 0 local radiation")
	qdel(rsrc)

	var/g_sm1 = env_rad_geiger_smooth(0, 100, 1)
	var/g_sm2 = env_rad_geiger_smooth(g_sm1, 100, 1)
	smoke_check(g_sm1 > 0 && g_sm1 < 100 && g_sm2 > g_sm1 && g_sm2 < 100, "env_rad_geiger_smooth smoothly tracks radiation target")

	// 6. Gravity resolver (0.0, 0.16, 0.38, 1.0, zone/z overrides) + demand-driven zero-G drift + traction auto-stop + idle-at-0.
	eh.gravity_base = null
	env_gravity_set_z(2, null)
	env_gravity_set_zone(Z, null)
	eh.default_ambient_id = ENV_AMBIENT_ORBIT_VACUUM
	smoke_check(env_gravity_at(null, ext_t, 0) == 0, "orbit vacuum resolves to 0.0 G")
	eh.default_ambient_id = ENV_AMBIENT_LUNAR_VACUUM
	smoke_check(abs(env_gravity_at(null, ext_t, 0) - ENV_GRAVITY_MOON) < 0.01, "lunar vacuum resolves to 0.16 G")
	eh.default_ambient_id = ENV_AMBIENT_MARS_THIN
	smoke_check(abs(env_gravity_at(null, ext_t, 0) - ENV_GRAVITY_MARS) < 0.01, "Mars thin resolves to 0.38 G")
	eh.default_ambient_id = ENV_AMBIENT_EARTH
	smoke_check(abs(env_gravity_at(null, ext_t, 0) - ENV_GRAVITY_EARTH) < 0.01, "Earth resolves to 1.0 G")

	env_gravity_set_z(2, 0.5)
	smoke_check(abs(env_gravity_at(null, r_sw, 0) - 0.5) < 0.01, "z-level gravity override takes precedence over ambient")
	env_gravity_set_zone(Z, 1.5)
	smoke_check(abs(env_gravity_at(null, r_sw, 0) - 1.5) < 0.01, "zone gravity override takes precedence over z-level override")
	env_gravity_set_zone(Z, null)
	env_gravity_set_z(2, null)

	eh.default_ambient_id = ENV_AMBIENT_ORBIT_VACUUM
	eh.traction_on = FALSE
	var/datum/subsystem/env_gravity/SSg = env_gravity_ss()
	var/obj/smoke_item/drifter = new(r_sw)
	env_gravity_start_drift(drifter, EAST)
	SSg.step_once()
	smoke_check(drifter.x == 3 && drifter.y == 2, "zero-G drift moves unanchored movable step by step")
	eh.traction_on = TRUE
	SSg.step_once()
	var/g_ticks_idle = SSg.ticks_active
	smoke_check(!length(SSg.drifters) && SSg.step_once() == 0 && SSg.ticks_active == g_ticks_idle, "traction auto-stops zero-G drift and idles queue at 0")
	qdel(drifter)

	// Restore previous hooks cleanly.
	eh.rad_prof = null
	qdel(rprof)
	core_hooks_instance = prev_hooks
	qdel(eh)

/datum/core_hooks/smoke_env_ow
	parent_type = /datum/core_hooks/smoke_env
	var/ocean_enabled = FALSE
	var/ocean_wrap_x = FALSE
	var/list/ocean_water_overrides = null
	var/default_water_frac = 1.0
	var/list/base_current_vec = null
	var/list/ocean_wind_val = null
	var/weather_enabled = FALSE
	var/weather_wrap_x = FALSE
	var/list/weather_target_val = null
	var/list/weather_cell_targets = null

/datum/core_hooks/smoke_env_ow/New()
	..()
	ocean_water_overrides = list()
	weather_cell_targets = list()

/datum/core_hooks/smoke_env_ow/env_ocean_enabled(z = 0)
	return ocean_enabled && (!z || z == 2)

/datum/core_hooks/smoke_env_ow/env_ocean_wrap_x(z = 0)
	return ocean_wrap_x

/datum/core_hooks/smoke_env_ow/env_ocean_cell_water_frac(cx, cy, z, cell_size)
	var/key = "[cx],[cy]"
	if (ocean_water_overrides && (key in ocean_water_overrides))
		return ocean_water_overrides[key]
	return default_water_frac

/datum/core_hooks/smoke_env_ow/env_ocean_base_current(cx, cy, z, cell_size)
	return base_current_vec

/datum/core_hooks/smoke_env_ow/env_ocean_wind_at(cx, cy, z, cell_size)
	return ocean_wind_val

/datum/core_hooks/smoke_env_ow/env_weather_enabled(z = 0)
	return weather_enabled && (!z || z == 2)

/datum/core_hooks/smoke_env_ow/env_weather_wrap_x(z = 0)
	return weather_wrap_x

/datum/core_hooks/smoke_env_ow/env_weather_cell_target(cx, cy, z, cell_size)
	var/key = "[cx],[cy]"
	if (weather_cell_targets && weather_cell_targets[key])
		return weather_cell_targets[key]
	return weather_target_val

/proc/smoke_run_env_ocean_weather()
	var/datum/core_hooks/prev_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_env_ow/eh = new
	core_hooks_instance = eh

	// 1. SSenv_ocean & /datum/env_ocean_grid.
	var/datum/subsystem/env_ocean/SSo = env_ocean_ss()
	eh.ocean_enabled = FALSE
	var/ocean_idle_ticks = SSo.ticks_active
	smoke_check(isnull(env_ocean_grid_for(2, TRUE)) && SSo.step_once(2) == 0 && SSo.ticks_active == ocean_idle_ticks, "SSenv_ocean idles at O(0) when disabled")

	// Multi-cell 4x4 ocean grid for resumable survey_slice/step_slice, Ekman drift, fetch build-up, lee sheltering, and wrap_x.
	eh.ocean_enabled = TRUE
	eh.ocean_wrap_x = FALSE
	eh.default_water_frac = 1.0
	eh.ocean_water_overrides["2,2"] = 0
	eh.base_current_vec = list("x" = 0.12, "y" = 0)
	eh.ocean_wind_val = list("wind_x" = 12, "wind_y" = 0, "pressure_hpa" = ENV_OCEAN_REF_PRESSURE_HPA)

	var/datum/env_ocean_grid/og = new(2, 1, 4, 4, FALSE)
	smoke_check(!og.survey_done && og.cols == 4 && og.rows == 4, "env_ocean_grid starts unsurveyed with 4x4 cells")
	og.survey_slice(4)
	smoke_check(!og.survey_done && og.survey_cursor > 1, "env_ocean_grid survey_slice resumes incrementally")
	for (var/si in 1 to 6)
		if (og.survey_done)
			break
		og.survey_slice(4)
	smoke_check(og.survey_done && og.active_ocean_cells == 15, "env_ocean_grid survey_slice finishes 4x4 grid with 15 ocean cells and 1 land cell")

	// Resumable step_slice, base current + Ekman wind drift, fetch/duration wave build-up, and lee-shore sheltering.
	og.step_slice(2, 4)
	smoke_check(og.step_cursor > 1 && og.step_cursor <= og.cols * og.rows, "env_ocean_grid step_slice yields mid-grid with resumable cursor")
	for (var/st in 1 to 3)
		og.step_slice(2, 4)
	var/idx_open = og.index(3, 4)
	var/idx_lee = og.index(3, 2)
	var/idx_land = og.index(2, 2)
	var/wh_early = og.wave_h[idx_open]
	for (var/pass in 1 to 8)
		og.step_slice(4, 64)
	var/wh_later = og.wave_h[idx_open]
	var/wh_lee = og.wave_h[idx_lee]
	smoke_check(og.cur_x[idx_open] > 0.12 && abs(og.cur_y[idx_open]) > 0.001, "env_ocean_grid blends geographic base current with Ekman wind drift")
	smoke_check(wh_early > 0 && wh_later > wh_early && wh_later <= ENV_OCEAN_MAX_WAVE_H, "env_ocean_grid builds wave height over duration and fetch")
	smoke_check(og.wave_h[idx_land] == 0 && wh_lee < wh_later * 0.85, "env_ocean_grid shelters lee-shore cell behind water_frac=0 land cell")

	// E-W periodic wrap_x swell advection across east/west boundary.
	eh.ocean_water_overrides = list()
	eh.base_current_vec = list("x" = 0, "y" = 0)
	eh.ocean_wind_val = list("wind_x" = 0, "wind_y" = 0, "pressure_hpa" = ENV_OCEAN_REF_PRESSURE_HPA)
	var/datum/env_ocean_grid/og_wrap = new(2, 1, 4, 4)
	og_wrap.wrap_x = TRUE
	og_wrap.survey_slice(64)
	var/datum/env_ocean_grid/og_nowrap = new(2, 1, 4, 4)
	og_nowrap.wrap_x = FALSE
	og_nowrap.survey_slice(64)
	var/idx_east = og_wrap.index(4, 2)
	var/idx_west = og_wrap.index(1, 2)
	og_wrap.wave_h[idx_east] = 4.0
	og_wrap.swell_x[idx_east] = 4.0
	og_nowrap.wave_h[idx_east] = 4.0
	og_nowrap.swell_x[idx_east] = 4.0
	og_wrap.step_slice(2, 64)
	og_nowrap.step_slice(2, 64)
	smoke_check(og_wrap.wave_h[idx_west] > 0.05 && og_wrap.wave_h[idx_west] > og_nowrap.wave_h[idx_west] + 0.05, "env_ocean_grid wrap_x advects swell across E-W periodic boundary")

	// Pure-scalar JSON to_list()/from_list() exact roundtrip.
	var/list/og_saved = og.to_list()
	var/og_json = json_encode(og_saved)
	smoke_check(istext(og_json) && length(og_json) > 20, "env_ocean_grid to_list produces JSON-safe scalar payload")
	var/datum/env_ocean_grid/og_copy = new
	smoke_check(og_copy.from_list(json_decode(og_json)), "env_ocean_grid from_list restores serialized state")
	var/og_rt_ok = (og_copy.cols == og.cols && og_copy.rows == og.rows && og_copy.cell_size == og.cell_size)
	og_rt_ok = og_rt_ok && (abs(og_copy.wave_h[idx_open] - og.wave_h[idx_open]) < 0.001)
	og_rt_ok = og_rt_ok && (abs(og_copy.cur_x[idx_open] - og.cur_x[idx_open]) < 0.001)
	og_rt_ok = og_rt_ok && (abs(og_copy.cur_y[idx_open] - og.cur_y[idx_open]) < 0.001)
	og_rt_ok = og_rt_ok && (abs(og_copy.surge_m[idx_open] - og.surge_m[idx_open]) < 0.001)
	smoke_check(og_rt_ok, "env_ocean_grid to_list/from_list preserves exact ocean fields")
	var/list/og_s = og.sample_at(2.4, 2.7)
	var/og_s_ok = abs(og_s["water_frac"] - og.bilinear(og.water_frac, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["cur_x"] - og.bilinear(og.cur_x, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["cur_y"] - og.bilinear(og.cur_y, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["wave_h"] - og.bilinear(og.wave_h, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["wave_period"] - og.bilinear(og.wave_period, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["swell_x"] - og.bilinear(og.swell_x, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["swell_y"] - og.bilinear(og.swell_y, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og_s["surge_m"] - og.bilinear(og.surge_m, 2.4, 2.7)) < 0.0001
	og_s_ok = og_s_ok && abs(og.current_speed_at(2.4, 2.7) - og_s["cur_speed"]) < 0.0001
	smoke_check(og_s_ok, "env_ocean_grid sample_at and current_speed_at match bilinear() exactly")
	qdel(og_copy)
	qdel(og_wrap)
	qdel(og_nowrap)
	qdel(og)

	// Storm surge surge_m -> live env_hydrostatic_kpa() increase in env_underwater.dm.
	var/turf/ext_t = locate(1, 1, 2)
	eh.default_ambient_id = ENV_AMBIENT_OCEAN_SHELF
	eh.ocean_enabled = FALSE
	var/hyd_calm = env_hydrostatic_kpa(ext_t, 0)
	eh.ocean_enabled = TRUE
	eh.default_water_frac = 1.0
	eh.ocean_wind_val = list("wind_x" = 20, "wind_y" = 0, "pressure_hpa" = 940)
	var/datum/env_ocean_grid/live_og = env_ocean_grid_for(2, TRUE)
	for (var/si2 in 1 to 6)
		SSo.step_once(4)
	var/live_surge = env_ocean_surge_at(ext_t)
	var/hyd_surge = env_hydrostatic_kpa(ext_t, 0)
	var/datum/env_ambient_profile/p_shelf = env_ambient_profile(ENV_AMBIENT_OCEAN_SHELF)
	var/expected_delta_kpa = env_water_column_kpa(live_surge, p_shelf.gravity_g)
	var/list/live_sample = env_ocean_sample_at(ext_t)
	var/list/live_cur = env_ocean_current_at(ext_t)
	var/list/live_wave = env_ocean_wave_at(ext_t)
	smoke_check(istype(live_og) && islist(live_sample) && islist(live_cur) && islist(live_wave) && live_surge > 0.2 && hyd_surge > hyd_calm && abs((hyd_surge - hyd_calm) - expected_delta_kpa) < 0.05, "SSenv_ocean storm surge increases live env_hydrostatic_kpa in env_underwater.dm")
	eh.ocean_enabled = FALSE
	SSo.unregister_grid(2)
	qdel(live_og)

	// 2. SSenv_weather & /datum/env_field_grid.
	var/datum/subsystem/env_weather/SSw = env_weather_ss()
	eh.weather_enabled = FALSE
	var/weather_idle_ticks = SSw.ticks_active
	smoke_check(isnull(env_weather_grid_for(2, TRUE)) && SSw.step_once(2) == 0 && SSw.ticks_active == weather_idle_ticks, "SSenv_weather idles at O(0) when disabled")

	// Resumable survey_slice/step_slice, bilinear interpolation, and wrap_x periodic wrap.
	eh.weather_enabled = TRUE
	eh.weather_wrap_x = FALSE
	eh.weather_target_val = list(
		"temp_c" = 20,
		"dew_c" = 10,
		"pressure_hpa" = ENV_WEATHER_SEA_LEVEL_HPA,
		"cloud" = 0.2,
		"wind_x" = 4,
		"wind_y" = 0,
		"precip_rate" = 0,
		"precip_kind" = ENV_PRECIP_NONE,
		"water_frac" = 0,
		"elevation" = 0,
	)
	var/datum/env_field_grid/fg = new(2, 16, 16, 4, FALSE)
	smoke_check(!fg.survey_done && fg.cols == 4 && fg.rows == 4, "env_field_grid starts unsurveyed with 4x4 cells")
	fg.survey_slice(4)
	smoke_check(!fg.survey_done && fg.survey_cursor > 1, "env_field_grid survey_slice resumes incrementally")
	for (var/wsi in 1 to 6)
		if (fg.survey_done)
			break
		fg.survey_slice(4)
	smoke_check(fg.survey_done, "env_field_grid survey_slice completes 4x4 grid")
	fg.step_slice(2, 4)
	smoke_check(fg.step_cursor > 1 && fg.step_cursor <= fg.cols * fg.rows, "env_field_grid step_slice yields mid-grid with resumable cursor")
	for (var/wst in 1 to 3)
		fg.step_slice(2, 4)
	smoke_check(fg.steps >= 1, "env_field_grid step_slice completes full pass and increments steps")

	// Bilinear interpolation across cell centers (cell_size = 4, cols = 4 -> centers at 2.5, 6.5, 10.5, 14.5).
	for (var/cy in 1 to 4)
		for (var/cx in 1 to 4)
			var/fi = fg.index(cx, cy)
			fg.temp_c[fi] = (cx == 1) ? 10 : ((cx == 2) ? 30 : ((cx == 4) ? 50 : 20))
			fg.pressure_hpa[fi] = (cx == 1) ? 1000 : 1020
			fg.soil_moisture[fi] = (cx == 1) ? 0.2 : 0.8
			fg.wind_x[fi] = (cx == 1) ? 2 : 10
			fg.wind_y[fi] = (cy == 1) ? 0 : 4
	var/bt = fg.temp_at(5, 2)
	var/bp = fg.pressure_hpa_at(5, 2)
	var/bs = fg.soil_moisture_at(5, 2)
	var/list/bw = fg.wind_at(5, 2)
	smoke_check(bt > 10 && bt < 30 && bp > 1000 && bp < 1020 && bs > 0.2 && bs < 0.8 && islist(bw) && bw["x"] > 2 && bw["x"] < 10, "env_field_grid bilinear readers interpolate smoothly between cells")

	// wrap_x = TRUE periodic boundary wrap vs wrap_x = FALSE clamped edge.
	fg.wrap_x = FALSE
	var/t_edge_clamp = fg.temp_at(1, 2)
	var/list/fg_s_nw = fg.sample_at(5, 3)
	var/fg_s_ok = abs(fg_s_nw["temp_c"] - fg.bilinear(fg.temp_c, 5, 3)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["dew_c"] - fg.bilinear(fg.dew_c, 5, 3)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["pressure_hpa"] - fg.bilinear(fg.pressure_hpa, 5, 3)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["cloud"] - clamp(fg.bilinear(fg.cloud, 5, 3), 0, 1)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["wind_x"] - fg.bilinear(fg.wind_x, 5, 3)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["wind_y"] - fg.bilinear(fg.wind_y, 5, 3)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["precip_rate"] - clamp(fg.bilinear(fg.precip_rate, 5, 3), 0, 1)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["soil_moisture"] - clamp(fg.bilinear(fg.soil_moisture, 5, 3), 0, 1)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["water_frac"] - clamp(fg.bilinear(fg.water_frac, 5, 3), 0, 1)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_nw["elevation"] - fg.bilinear(fg.elevation, 5, 3)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg.wind_speed_at(5, 3) - sqrt(fg_s_nw["wind_x"] * fg_s_nw["wind_x"] + fg_s_nw["wind_y"] * fg_s_nw["wind_y"])) < 0.0001
	fg.wrap_x = TRUE
	var/t_edge_wrap = fg.temp_at(1, 2)
	var/list/fg_s_w = fg.sample_at(1, 2)
	fg_s_ok = fg_s_ok && abs(fg_s_w["temp_c"] - fg.bilinear(fg.temp_c, 1, 2)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_w["wind_x"] - fg.bilinear(fg.wind_x, 1, 2)) < 0.0001
	fg_s_ok = fg_s_ok && abs(fg_s_w["wind_y"] - fg.bilinear(fg.wind_y, 1, 2)) < 0.0001
	smoke_check(abs(t_edge_clamp - 10) < 0.5 && t_edge_wrap > t_edge_clamp + 5, "env_field_grid wrap_x periodically wraps across east/west boundary")
	smoke_check(fg_s_ok, "env_field_grid sample_at and wind_speed_at match bilinear() with wrap_x FALSE and TRUE")
	fg.wrap_x = FALSE
	fg.glaze_cells_active = 0
	var/gl_idx = fg.cell_of(5, 3)
	fg.glaze_epoch[gl_idx] = 0
	smoke_check(!fg.is_glazed_at(5, 3), "env_field_grid is_glazed_at short-circuits FALSE when glaze_cells_active is 0")
	fg.glaze_epoch[gl_idx] = 1
	fg.glaze_cells_active = 1
	smoke_check(fg.is_glazed_at(5, 3), "env_field_grid is_glazed_at returns TRUE on a glazed cell")
	fg.glaze_epoch[gl_idx] = 0
	fg.glaze_cells_active = 0

	// Soil moisture rain wetting + warm/sunny drying curve clamped 0..1.
	var/sm_idx = fg.index(1, 1)
	fg.soil_moisture[sm_idx] = 0.1
	eh.weather_target_val = list(
		"temp_c" = 14,
		"dew_c" = 13,
		"pressure_hpa" = 1002,
		"cloud" = 0.9,
		"wind_x" = 3,
		"wind_y" = 0,
		"precip_rate" = 1.0,
		"precip_kind" = ENV_PRECIP_RAIN,
		"water_frac" = 0,
		"elevation" = 0,
	)
	for (var/rw in 1 to 6)
		fg.step_slice(2, 64)
	var/sm_wet = fg.soil_moisture[sm_idx]
	for (var/rw2 in 1 to 20)
		fg.step_slice(4, 64)
	var/sm_max = fg.soil_moisture[sm_idx]
	eh.weather_target_val = list(
		"temp_c" = 36,
		"dew_c" = 5,
		"pressure_hpa" = 1022,
		"cloud" = 0,
		"wind_x" = 10,
		"wind_y" = 0,
		"precip_rate" = 0,
		"precip_kind" = ENV_PRECIP_NONE,
		"water_frac" = 0,
		"elevation" = 0,
	)
	for (var/rd in 1 to 6)
		fg.step_slice(2, 64)
	var/sm_drying = fg.soil_moisture[sm_idx]
	for (var/rd2 in 1 to 80)
		fg.step_slice(5, 64)
	var/sm_min = fg.soil_moisture[sm_idx]
	smoke_check(sm_wet > 0.1 && sm_max <= 1 && sm_drying < sm_max && sm_min >= 0 && sm_min < sm_drying, "env_field_grid soil_moisture wets in rain, dries in warm sun, and clamps 0..1")

	// Pure-scalar JSON to_list()/from_list() exact roundtrip.
	fg.soil_moisture[sm_idx] = 0.42
	var/list/fg_saved = fg.to_list()
	var/fg_json = json_encode(fg_saved)
	smoke_check(istext(fg_json) && length(fg_json) > 20, "env_field_grid to_list produces JSON-safe scalar payload")
	var/datum/env_field_grid/fg_copy = new
	smoke_check(fg_copy.from_list(json_decode(fg_json)), "env_field_grid from_list restores serialized state")
	var/fg_rt_ok = (fg_copy.cols == fg.cols && fg_copy.rows == fg.rows && fg_copy.cell_size == fg.cell_size)
	fg_rt_ok = fg_rt_ok && (abs(fg_copy.temp_c[sm_idx] - fg.temp_c[sm_idx]) < 0.001)
	fg_rt_ok = fg_rt_ok && (abs(fg_copy.pressure_hpa[sm_idx] - fg.pressure_hpa[sm_idx]) < 0.001)
	fg_rt_ok = fg_rt_ok && (abs(fg_copy.soil_moisture[sm_idx] - fg.soil_moisture[sm_idx]) < 0.001)
	smoke_check(fg_rt_ok, "env_field_grid to_list/from_list preserves exact weather fields")
	qdel(fg_copy)
	qdel(fg)

	// Live exterior env_portal _step_zone_to_ambient() pressure & temperature coupling into SSenv_atmos.
	for (var/x in 1 to 4)
		for (var/y in 1 to 4)
			if (x == 1 || x == 4 || y == 1 || y == 4)
				eh.sealed_cells["[x],[y],2"] = TRUE
	eh.sealed_cells -= "1,1,2"
	eh.exterior_cells["1,1,2"] = TRUE
	eh.default_ambient_id = ENV_AMBIENT_EARTH
	eh.weather_enabled = TRUE
	eh.weather_target_val = list(
		"temp_c" = -15,
		"dew_c" = -20,
		"pressure_hpa" = 920,
		"cloud" = 0.8,
		"wind_x" = 15,
		"wind_y" = 0,
		"precip_rate" = 0.5,
		"precip_kind" = ENV_PRECIP_SNOW,
		"water_frac" = 0,
		"elevation" = 0,
	)
	var/datum/env_field_grid/live_fg = env_weather_grid_for(2, TRUE)
	for (var/ws_live in 1 to 30)
		SSw.step_once(4)
	var/turf/r_sw = locate(2, 2, 2)
	var/turf/hull_e = locate(4, 3, 2)
	var/datum/env_zone/Z_live = env_zone_at(r_sw, 0, TRUE)
	Z_live.remove_water(Z_live.water_tiles)
	Z_live.remove_gas(Z_live.total_moles())
	Z_live.add_gas(87.3, 328.4, 0, 0, ENV_T20C)
	var/p_before = Z_live.pressure_kpa()
	var/t_before = Z_live.temp_k
	var/datum/env_portal/ext_portal = new(Z_live, null, env_ambient_profile(ENV_AMBIENT_EARTH), hull_e, 0, ENV_PORTAL_OPEN, 1.0)
	var/datum/subsystem/env_atmos/SSa = env_atmos_ss()
	for (var/as_i in 1 to 15)
		SSa.step_once(1)
	smoke_check(istype(live_fg) && Z_live.pressure_kpa() < p_before - 4 && Z_live.temp_k < t_before - 5, "SSenv_weather live exterior pressure and temperature couple into SSenv_atmos via env_portal")
	qdel(ext_portal)
	eh.weather_enabled = FALSE
	SSw.unregister_grid(2)
	qdel(live_fg)

	core_hooks_instance = prev_hooks
	qdel(eh)

/datum/smoke_http_client_transport
	var/calls = 0
	var/last_method = null
	var/last_url = null
	var/reply = "raw-ok"

/datum/smoke_http_client_transport/proc/handle(method, url, body, list/headers)
	calls++
	last_method = method
	last_url = url
	return reply

/datum/serverdata_writer/smoke
	file_path = "smoke_serverdata.txt"
	var/title_value = "Smoke;Map\nOne"
	var/mode_value = "Classic"
	var/epoch_value = "Stone"
	var/season_value = "Spring"
	var/elapsed_value = 39000
	var/vote_restart_value = TRUE
	var/approved_only_value = FALSE
	var/has_map_value = TRUE
	var/should_write_value = TRUE
	var/list/mock_ckeys = null
	var/list/extra = null

/datum/serverdata_writer/smoke/server_title()
	return title_value

/datum/serverdata_writer/smoke/gamemode()
	return mode_value

/datum/serverdata_writer/smoke/epoch()
	return epoch_value

/datum/serverdata_writer/smoke/season()
	return season_value

/datum/serverdata_writer/smoke/elapsed_ds()
	return elapsed_value

/datum/serverdata_writer/smoke/allow_vote_restart()
	return vote_restart_value

/datum/serverdata_writer/smoke/is_approved_only()
	return approved_only_value

/datum/serverdata_writer/smoke/has_map()
	return has_map_value

/datum/serverdata_writer/smoke/should_write()
	return should_write_value

/datum/serverdata_writer/smoke/ckey_list()
	return islist(mock_ckeys) ? mock_ckeys.Copy() : ..()

/datum/serverdata_writer/smoke/extra_fields(list/fields)
	if (islist(extra))
		for (var/item in extra)
			fields += item

/datum/smoke_sidecar_http_transport
	var/expected_token = ""
	var/last_url = ""
	var/calls = 0
	var/force_ok = TRUE
	var/force_status = 200

/datum/smoke_sidecar_http_transport/proc/handle(method, url, body, list/headers)
	calls++
	last_url = url
	if (method != "POST" || url != "http://127.0.0.1:45301/request")
		return json_encode(list("ok" = FALSE, "error" = "bad_target"))
	if (!islist(headers) || headers["X-Service-Token"] != expected_token)
		return json_encode(list("ok" = FALSE, "error" = "unauthorized"))
	if (!force_ok)
		return json_encode(list("ok" = FALSE, "error" = "refused"))
	return json_encode(list("ok" = TRUE, "stubbed" = TRUE, "status" = force_status, "body" = "routed-ok"))

/datum/discord_ban_store/smoke
	path = "smoke_discord_bans.json"
	var/bans_seen = 0
	var/unbans_seen = 0
	var/invalid_seen = 0

/datum/discord_ban_store/smoke/log_error(message)
	return

/datum/discord_ban_store/smoke/on_ban(key, duration, reason, admin, list/entry)
	bans_seen++

/datum/discord_ban_store/smoke/on_unban(key, admin)
	unbans_seen++

/datum/discord_ban_store/smoke/on_invalid_duration(key, duration, admin)
	invalid_seen++

/datum/discord_voice/smoke_controls
	enable_voice_controls = TRUE
	enable_voice_matrix = TRUE
	var/list/held_actions = null
	var/list/radio_map = null
	var/muffle_pct = 0
	var/list/posted_bodies = null

/datum/discord_voice/smoke_controls/post(body)
	if (islist(posted_bodies))
		posted_bodies += body
		return json_encode(list("ids" = list("alice" = "123456789012345671", "bob" = "123456789012345672")))
	return ..()

/datum/discord_voice/smoke_controls/speaker_id(mob/M)
	if (istype(M, /mob/smoke_traveller))
		var/mob/smoke_traveller/T = M
		return T.smoke_did
	return null

/datum/discord_voice/smoke_controls/mob_speak_range(mob/M)
	if (istype(M, /mob/smoke_traveller))
		var/mob/smoke_traveller/T = M
		if (T.smoke_client_key)
			return speak_range_tiles(mode_of(T.smoke_client_key))
	return ..()

/datum/discord_voice/smoke_controls/team_of(mob/M)
	return istype(M, /mob/smoke_traveller) ? M:smoke_team : null

/datum/discord_voice/smoke_controls/holding(client/C, action)
	var/k = key_of(C)
	return k && held_actions && held_actions["[k]:[action]"] ? TRUE : FALSE

/datum/discord_voice/smoke_controls/wall_muffle(mob/listener, mob/speaker)
	return muffle_pct

/datum/discord_voice/smoke_controls/radio_audible(mob/listener)
	return islist(radio_map) ? radio_map : list()

/datum/discord_voice/smoke_controls/radio_state(mob/M, list/answer)
	answer["radio_freq"] = "145.9"

/datum/launcher_presence/smoke
	var/list/mock_peer = null

/datum/launcher_presence/smoke/display_region()
	return "Smoke Region"

/datum/launcher_presence/smoke/display_map()
	return "Smoke Map"

/datum/launcher_presence/smoke/peer_where(poll_id)
	return mock_peer

/particles/smoke_test
	icon = 'tests/smoke/smoke_tile.dmi'
	icon_state = list("thick" = 1, "thin" = 3)
	width = 100
	height = 100
	count = 10
	spawning = 0.5
	lifespan = 10
	gravity = list(0, 1)
	velocity = generator("box", list(-1, 1), list(1, 2))

/datum/discord_activity/smoke
	var/mob/smoke_traveller/watch_target = null
	var/reaped_count = 0
	var/modal_result = null
	var/resume_on_reap = FALSE

/datum/discord_activity/smoke/resolve_watch_mob(datum/A, discord_id, list/req)
	return watch_target

/datum/discord_activity/smoke/on_watch_reaped(datum/discord_watch/W)
	reaped_count++
	..()

/datum/discord_activity/smoke/should_resume_playing(datum/discord_watch/W)
	return resume_on_reap

/datum/discord_activity/smoke/can_walk(datum/discord_watch/W, mob/M, d)
	return TRUE

/datum/discord_activity/smoke
	var/turf/way_to = null
	var/way_blocked = FALSE
	var/ways_ended = 0

/datum/discord_activity/smoke/start_walk_to(datum/discord_watch/W, mob/M, atom/A)
	way_to = isturf(A) ? A : A.loc
	return W.follow_route(src)

/datum/discord_activity/smoke/click_walks(datum/discord_watch/W, mob/M, atom/A)
	return isturf(A)

/datum/discord_activity/smoke/offers_walk_to(datum/discord_watch/W, mob/M, atom/A)
	return isturf(A)

/datum/discord_activity/smoke/walk_to_next(datum/discord_watch/W, mob/M)
	return way_to && M.loc != way_to ? get_dir(M, way_to) : 0

/datum/discord_activity/smoke/walk_step(datum/discord_watch/W, mob/M, d)
	return way_blocked ? FALSE : ..()

/datum/discord_activity/smoke/walk_to_blocked(datum/discord_watch/W, mob/M, d)
	W.end_route(src)

/datum/discord_activity/smoke/walk_to_end(datum/discord_watch/W, mob/M)
	way_to = null
	ways_ended++

/datum/core_hooks/smoke_scratch
	var/scratch_dir = null

/datum/core_hooks/smoke_scratch/persistence_scratch_dir()
	return scratch_dir

var/global/list/smoke_heap_log = null

/proc/smoke_heap_record(tag)
	LAZYADD(smoke_heap_log, tag)

/datum/smoke_heap_loop
	var/datum/subsystem/timer/host = null
	var/use_public = FALSE
	var/timer_id = null
	var/fires = 0
	var/stop_at = 3

/datum/smoke_heap_loop/proc/tick()
	fires++
	if (fires >= stop_at && timer_id)
		if (use_public)
			deltimer(timer_id)
		else
			host.remove(timer_id)

/datum/smoke_heap_defer_target
	var/datum/subsystem/timer/ss = null
	var/fired = 0
	var/last_tag = null
	var/kept_defer_id = null
	var/kept_override_id = null

/datum/smoke_heap_defer_target/proc/record(tag)
	fired++
	last_tag = tag

/datum/smoke_heap_defer_target/proc/trigger()
	// 1) Queue a deferred timer and keep it
	kept_defer_id = ss.add(CALLBACK(src, PROC_REF(record), "deferred-kept"), 1, 0)
	// 2) Queue a deferred timer and cancel it immediately while firing == TRUE
	var/cancelled_id = ss.add(CALLBACK(src, PROC_REF(record), "deferred-cancelled"), 1, 0)
	ss.remove(cancelled_id)
	// 3) Queue a unique timer and override it with identical timer_key while firing == TRUE
	var/uk1 = ss.add(CALLBACK(src, PROC_REF(record), "same-key"), 5, TIMER_UNIQUE)
	var/uk2 = ss.add(CALLBACK(src, PROC_REF(record), "same-key"), 1, TIMER_UNIQUE | TIMER_OVERRIDE)
	if (uk1 != uk2 && !ss.by_id?[uk1])
		kept_override_id = uk2
	// 4) Attach a timer to a disposable datum and qdel it while firing == TRUE
	var/datum/smoke_ear/temp_target = new
	ss.add(CALLBACK(temp_target, TYPE_PROC_REF(/datum/smoke_ear, count), 1), 1, 0)
	qdel(temp_target)

/datum/subsystem/smoke_yield_probe
	name = null

/datum/subsystem/smoke_yield_probe/fire(resumed)
	while (world.tick_usage <= scheduler_share_limit)
		continue
	if (MC_TICK_CHECK)
		return

/datum/subsystem/smoke_overrun_probe
	name = null
	var/target_usage = 0

/datum/subsystem/smoke_overrun_probe/fire(resumed)
	while (world.tick_usage < target_usage)
		continue

/atom/movable/smoke_plane_host

/datum/map_turn/smoke
	var/mock_rest = 1 // how much an unturned master is enlarged
	var/list/mock_existing = null
	var/list/mock_planes = null
	var/atom/movable/pinned_atom = null

/datum/map_turn/smoke/New(client/C)
	mock_existing = list()
	mock_planes = list(-2, -1, 0, 20)
	..()

/datum/map_turn/smoke/Destroy(force = FALSE)
	mock_existing = null
	mock_planes = null
	pinned_atom = null
	return ..()

/datum/map_turn/smoke/turned_planes()
	return mock_planes

/datum/map_turn/smoke/unturned_matrix(atom/movable/P)
	return matrix(mock_rest, 0, 0, 0, mock_rest, 0)

/datum/map_turn/smoke/hud_plane()
	return 20

/datum/map_turn/smoke/existing_plane_master(mob/M, plane_num)
	return mock_existing["[plane_num]"]

/datum/map_turn/smoke/configure_own_plane(atom/movable/map_turn_plane/P, plane_num)
	if (plane_num == -1)
		P.blend_mode = BLEND_ADD

/datum/map_turn/smoke/is_hud_tile_pinned(atom/movable/A)
	return A == pinned_atom

// ---------------------------------------------------------------------------
// Asset streaming smoke tests (core/modules/assets/)

/datum/smoke_asset_client
	var/ckey = null
	var/preload_rsc = 1
	var/list/preload_history = null
	var/list/load_history = null
	var/list/browse_history = null

/datum/smoke_asset_client/New(ck)
	..()
	ckey = ck
	preload_history = list()
	load_history = list()
	browse_history = list()

/datum/core_hooks/smoke_assets
	var/cdn_url = null
	var/policy = 1
	var/manifest_file = null
	var/ui_mode_override = null
	var/list/client_ctx = null
	var/list/pack_override = null
	var/list/pack_files = null

/datum/core_hooks/smoke_assets/asset_cdn_base_url()
	return cdn_url

/datum/core_hooks/smoke_assets/asset_preload_policy()
	return policy

/datum/core_hooks/smoke_assets/asset_manifest_path()
	return manifest_file

/datum/core_hooks/smoke_assets/asset_ui_mode(C, group_id)
	return ui_mode_override

/datum/core_hooks/smoke_assets/asset_client_context(C)
	return islist(client_ctx) ? client_ctx.Copy() : null

/datum/core_hooks/smoke_assets/asset_pack_ids_for_context(C, list/context)
	return islist(pack_override) ? pack_override.Copy() : null

/datum/core_hooks/smoke_assets/asset_files_for_pack(pack_id)
	return (islist(pack_files) && (pack_id in pack_files)) ? pack_files[pack_id] : null

/datum/asset_ui_group/smoke_tgui
	id = "smoke_tgui"
	files = list(
		"smoke-ui.js" = "console.log('smoke-js');",
		"smoke-tile.dmi" = 'tests/smoke/smoke_tile.dmi',
	)

/datum/asset_ui_registry/smoke/send_browse_rsc(C, file_ref, filename)
	if (istype(C, /datum/smoke_asset_client))
		var/datum/smoke_asset_client/SC = C
		SC.browse_history += filename
		return TRUE
	return ..()

/datum/asset_streamer/smoke/apply_preload_rsc(C, value)
	if (istype(C, /datum/smoke_asset_client))
		var/datum/smoke_asset_client/SC = C
		SC.preload_rsc = value
		SC.preload_history += value
		return TRUE
	return ..()

/datum/asset_streamer/smoke/send_load_resource(C, file_ref, keep_time = ASSET_PREFETCH_DEFAULT_KEEP)
	if (istype(C, /datum/smoke_asset_client))
		var/datum/smoke_asset_client/SC = C
		SC.load_history += list(list("[file_ref]", keep_time))
		return TRUE
	return ..()

/proc/smoke_run_assets()
#ifndef CORE_HAS_ASSETS
	smoke_check(FALSE, "CORE_HAS_ASSETS must be defined in core.dme")
	return
#endif
	var/datum/core_hooks/prev_hooks = core_hooks_instance
	var/datum/asset_manifest/prev_manifest = asset_manifest_instance
	var/datum/asset_ui_registry/prev_ui = asset_ui_instance
	var/datum/asset_streamer/prev_streamer = asset_streamer_instance

	// 0. asset_telemetry() must not eagerly allocate dormant singletons.
	asset_manifest_instance = null
	asset_ui_instance = null
	asset_streamer_instance = null
	var/list/idle_tel = asset_telemetry()
	smoke_check(islist(idle_tel) && !idle_tel["active"] && !idle_tel["manifest_loaded"] && !asset_manifest_instance && !asset_ui_instance && !asset_streamer_instance && idle_tel["streamer"]["total_sent"] == 0, "asset_telemetry returns zeroed snapshot without allocating singletons")

	var/datum/core_hooks/smoke_assets/ah = new
	var/datum/asset_manifest/M = new
	var/datum/asset_ui_registry/smoke/UI = new
	var/datum/asset_streamer/smoke/ST = new
	core_hooks_instance = ah
	asset_manifest_instance = M
	asset_ui_instance = UI
	asset_streamer_instance = ST

	// 1. Path and URL validators.
	smoke_check(asset_normalize_base_url("https://cdn.example.invalid/game///") == "https://cdn.example.invalid/game", "asset_normalize_base_url strips trailing slashes")
	smoke_check(isnull(asset_normalize_base_url("ftp://cdn.example.invalid/game")) && isnull(asset_normalize_base_url("https://cdn.example.invalid/a?b=1")), "asset_normalize_base_url rejects non-http(s) and query URLs")
	smoke_check(asset_rel_path_valid("packs/base_12345678.zip") && !asset_rel_path_valid("../escape.zip") && !asset_rel_path_valid("a\\b.zip"), "asset_rel_path_valid blocks traversal and backslashes")
	smoke_check(asset_versioned_name("ui/app.js", "deadbeef") == "ui/app.deadbeef.js" && asset_versioned_name("plain", "v1") == "plain.v1", "asset_versioned_name inserts version before extension")

	// 2. Manifest loading, validation, atomic failure, and selector matching.
	var/valid_json = json_encode(list(
		"schema" = ASSET_MANIFEST_SCHEMA,
		"base_url" = "https://cdn.example.invalid/civ/",
		"starter_pack" = "base",
		"packs" = list(
			"base" = list(
				"file" = "packs/base_1111aaaa.zip",
				"sha256" = "1111aaaa",
				"sha8" = "1111aaaa",
				"size_bytes" = 2048,
				"file_count" = 2,
				"priority" = 100,
				"keep_time" = -1,
				"selectors" = list(),
				"entries" = list("tests/smoke/smoke_tile.dmi"),
			),
			"north_iron" = list(
				"file" = "packs/north_iron_2222bbbb.zip",
				"priority" = 80,
				"keep_time" = 600,
				"selectors" = list(
					"regions" = list("north"),
					"tech_levels" = list("iron", "steam"),
				),
				"entries" = list("tests/smoke/smoke_tile.dmi"),
			),
			"ruleset_survival" = list(
				"file" = "packs/ruleset_survival_3333cccc.zip",
				"priority" = 70,
				"keep_time" = 300,
				"selectors" = list(
					"rulesets" = list("survival"),
				),
			),
			"zone_tundra" = list(
				"file" = "packs/zone_tundra_4444dddd.zip",
				"priority" = 90,
				"keep_time" = 450,
				"selectors" = list(
					"zones" = list("tundra"),
				),
			),
		),
		"ui_groups" = list(
			"smoke_tgui" = list(
				"version" = "abcdef123456",
				"files" = list(
					"smoke-ui.js" = "ui/smoke_tgui/smoke-ui.abcdef123456.js",
					"smoke-tile.dmi" = "ui/smoke_tgui/smoke-tile.fedcba654321.dmi",
				),
			),
		),
	))

	// Write and load from file path via core_hooks().asset_manifest_path().
	var/mpath = "smoke_assets_manifest.json"
	fdel(mpath)
	text2file(valid_json, mpath)
	ah.manifest_file = mpath
	smoke_check(M.starter_pack_id() == "base" && M.loaded, "asset_manifest lazily loads from asset_manifest_path()")
	smoke_check(M.starter_pack_url() == "https://cdn.example.invalid/civ/packs/base_1111aaaa.zip", "asset_manifest resolves starter_pack_url()")

	// Bad manifest fails atomically without corrupting loaded state.
	smoke_check(!M.load_json(json_encode(list("schema" = 999))), "manifest rejects unsupported schema version")
	smoke_check(!M.load_json(json_encode(list("schema" = 1, "packs" = list("bad" = list("file" = "../evil.zip"))))), "manifest rejects path traversal pack file")
	smoke_check(!M.load_json(json_encode(list("schema" = 1, "packs" = list("bad" = list("file" = "packs/not_zip.txt"))))), "manifest rejects non-zip pack file")
	smoke_check(!M.load_json(json_encode(list("schema" = 1, "starter_pack" = "missing", "packs" = list()))), "manifest rejects unknown starter_pack")
	smoke_check(M.loaded && M.starter_pack_id() == "base", "failed manifest reloads preserve previous valid state")

	// CDN hook override and explicit disable ("").
	ah.cdn_url = "https://mirror.example.invalid/assets/"
	smoke_check(M.starter_pack_url() == "https://mirror.example.invalid/assets/packs/base_1111aaaa.zip", "asset_cdn_base_url() overrides manifest base_url")
	ah.cdn_url = ""
	smoke_check(isnull(M.starter_pack_url()), "empty asset_cdn_base_url() explicitly disables CDN URLs")
	ah.cdn_url = null

	// Selector matching: priority order and multi-axis AND.
	var/list/m_north_stone = M.match_packs(list("region" = "north", "tech_level" = "stone", "ruleset" = "survival"))
	smoke_check(length(m_north_stone) == 1 && m_north_stone[1] == "ruleset_survival", "multi-axis selector requires all axes to match")
	var/list/m_full = M.match_packs(list("region" = "north", "tech_level" = "iron", "ruleset" = "survival", "zone" = "tundra"))
	smoke_check(length(m_full) == 3 && m_full[1] == "zone_tundra" && m_full[2] == "north_iron" && m_full[3] == "ruleset_survival", "match_packs sorts matches by priority descending")

	// 3. UI asset delivery: webroot mode vs browse_rsc fallback + dedup.
	var/datum/smoke_asset_client/C1 = new("alice")
	var/datum/smoke_asset_client/C2 = new("bob")
	smoke_check(UI.delivery_mode(C1, "smoke_tgui") == ASSET_UI_MODE_WEBROOT, "asset_ui auto-selects webroot mode when CDN and manifest ui_group exist")
	smoke_check(UI.ensure_group(C1, "smoke_tgui") == 0 && !length(C1.browse_history), "webroot mode emits 0 browse_rsc calls")
	smoke_check(UI.url_for(C1, "smoke_tgui", "smoke-ui.js") == "https://cdn.example.invalid/civ/ui/smoke_tgui/smoke-ui.abcdef123456.js", "webroot url_for returns content-hashed CDN URL")
	smoke_check(UI.version_of(C1, "smoke_tgui") == "abcdef123456", "webroot version_of returns manifest group version")

	// Force browse_rsc fallback mode: lazy versioned browse_rsc + dedup + clear_client.
	ah.ui_mode_override = ASSET_UI_MODE_BROWSE_RSC
	smoke_check(UI.delivery_mode(C1, /datum/asset_ui_group/smoke_tgui) == ASSET_UI_MODE_BROWSE_RSC, "asset_ui_mode hook forces browse_rsc fallback")
	var/sent_ui = UI.ensure_group(C1, /datum/asset_ui_group/smoke_tgui)
	var/ui_ver = UI.version_of(C1, "smoke_tgui")
	smoke_check(sent_ui == 2 && istext(ui_ver) && length(ui_ver) == 12 && length(C1.browse_history) == 2, "browse_rsc fallback sends versioned UI assets lazily")
	smoke_check(UI.url_for(C1, "smoke_tgui", "smoke-tile.dmi") == "smoke-tile.[ui_ver].dmi", "browse_rsc url_for returns matching versioned filename")
	smoke_check(UI.ensure_group(C1, "smoke_tgui") == 0 && UI.browse_dedup_count >= 2, "repeat ensure_group deduplicates already-sent UI files")
	UI.clear_client(C1)
	smoke_check(UI.ensure_file(C1, "smoke_tgui", "smoke-ui.js") && !UI.ensure_file(C1, "smoke_tgui", "smoke-ui.js"), "clear_client resets UI cache and ensure_file deduplicates single files")
	ah.ui_mode_override = null

	// 4. World streaming: preload_rsc fallback policy when CDN disabled.
	ah.cdn_url = ""
	ah.policy = ASSET_PRELOAD_NONE
	var/list/s_local = ST.sync_client(C2)
	smoke_check(C2.preload_rsc == ASSET_PRELOAD_NONE && s_local["preload_changed"], "sync_client falls back to asset_preload_policy() when CDN is disabled")
	ST.clear_client(C2)
	C2.preload_history = list()
	ah.cdn_url = null
	ah.policy = ASSET_PRELOAD_COMPILED

	// 5. Starter pack on join + dynamic context pack switching + oscillation guard.
	ah.pack_files = list(
		"base" = list('tests/smoke/smoke_tile.dmi'),
		"north_iron" = list("smoke_north_a", "smoke_north_b"),
		"zone_tundra" = list("smoke_tundra_a"),
		"ruleset_survival" = list("smoke_surv_a"),
	)
	var/list/s_join = ST.sync_client(C1, list("region" = "north", "tech_level" = "stone"))
	smoke_check(C1.preload_rsc == "https://cdn.example.invalid/civ/packs/base_1111aaaa.zip" && s_join["preload_changed"] && s_join["queued"] == 1, "initial join applies starter pack URL and queues starter warm-up")

	// Switching to a matching region/ruleset/tech/zone advances preload_rsc to the new pack URL.
	var/list/s_reg = ST.on_region_change(C1, "north")
	smoke_check(!s_reg["preload_changed"], "on_region_change updates region context without premature switch before tech matches")
	var/list/s_rule = ST.on_ruleset_change(C1, "survival")
	smoke_check(C1.preload_rsc == "https://cdn.example.invalid/civ/packs/ruleset_survival_3333cccc.zip" && s_rule["preload_changed"], "on_ruleset_change switches preload_rsc to ruleset pack")
	var/list/s_tech = ST.on_tech_level_change(C1, "iron")
	smoke_check(C1.preload_rsc == "https://cdn.example.invalid/civ/packs/north_iron_2222bbbb.zip" && s_tech["preload_changed"], "on_tech_level_change switches preload_rsc to region+tech pack")
	var/list/s_zone = ST.on_zone_change(C1, "tundra")
	smoke_check(C1.preload_rsc == "https://cdn.example.invalid/civ/packs/zone_tundra_4444dddd.zip" && s_zone["preload_changed"], "on_zone_change switches preload_rsc to zone pack")

	// Oscillation guard: returning to a previously applied pack or an unmatched zone does NOT churn preload_rsc.
	var/switches_before = length(C1.preload_history)
	var/list/s_empty = ST.on_zone_change(C1, "empty_void")
	var/list/s_back = ST.on_zone_change(C1, "tundra")
	smoke_check(!s_empty["preload_changed"] && !s_back["preload_changed"] && length(C1.preload_history) == switches_before, "oscillation guard avoids redundant preload_rsc reassignments and never bounces back to 1")
	smoke_check(ST.broadcast_context_change(list(C1, C2), ASSET_CTX_RULESET, "survival") == 2, "broadcast_context_change updates every target client")

	// 6. Prefetch queue: priority order, in-queue upgrade, per-tick cap, rate interval, keep_time upgrade, expiry, queue cap, round-robin, cleanup.
	ST.clear_client(C1)
	ST.clear_client(C2)
	C1.load_history = list()
	C2.load_history = list()
	ST.per_tick_client = 2
	ST.per_tick_global = 3
	ST.min_interval_ds = 0
	ST.queue_max = 3

	smoke_check(ST.prefetch_file(C1, "res_low", 100, ASSET_PRIORITY_LOW), "prefetch_file enqueues low-priority item")
	smoke_check(ST.prefetch_file(C1, "res_mid", 200, ASSET_PRIORITY_NORMAL), "prefetch_file enqueues normal-priority item")
	smoke_check(ST.prefetch_file(C1, "res_high", 300, ASSET_PRIORITY_HIGH), "prefetch_file enqueues high-priority item")
	// Duplicate queued item upgrades keep_time and priority in place.
	smoke_check(!ST.prefetch_file(C1, "res_low", ASSET_PREFETCH_FOREVER, ASSET_PRIORITY_HIGH + 10), "duplicate queued item is deduplicated while upgrading priority and keep_time")
	// Queue cap = 3: lower-priority rejected, higher-priority evicts tail ("res_mid").
	smoke_check(!ST.prefetch_file(C1, "res_drop", 100, ASSET_PRIORITY_LOW), "queue cap drops lower-priority overflow")
	smoke_check(ST.prefetch_file(C1, "res_urgent", 500, ASSET_PRIORITY_HIGH + 20), "queue cap lets strictly higher priority displace tail")
	// Round-robin fairness with C2.
	smoke_check(ST.prefetch_file(C2, "res_c2_a", 300, ASSET_PRIORITY_NORMAL) && ST.prefetch_file(C2, "res_c2_b", 300, ASSET_PRIORITY_NORMAL), "prefetch_file enqueues second client")

	var/pumped1 = ST.process_queue()
	smoke_check(pumped1 == 3 && length(C1.load_history) == 2 && length(C2.load_history) == 1, "process_queue enforces per_tick_client and per_tick_global with round-robin fairness")
	smoke_check(C1.load_history[1][1] == "res_urgent" && C1.load_history[2][1] == "res_low" && C1.load_history[2][2] == ASSET_PREFETCH_FOREVER, "queue dispatches highest priority first and preserves upgraded keep_time")
	var/pumped2 = ST.process_queue()
	smoke_check(pumped2 == 2 && length(C1.load_history) == 3 && length(C2.load_history) == 2, "second process_queue drains remaining items")
	smoke_check(ST.process_queue() == 0, "idle process_queue emits 0 sends")

	// Sent dedup + keep_time upgrade + finite window expiry.
	smoke_check(!ST.prefetch_file(C1, "res_low", 600), "forever-kept sent resource is never re-queued")
	smoke_check(!ST.prefetch_file(C1, "res_urgent", 300), "shorter keep_time on active sent resource is deduplicated")
	smoke_check(ST.prefetch_file(C1, "res_urgent", ASSET_PREFETCH_FOREVER), "stronger keep_time upgrades active sent resource")
	ST.process_queue()
	smoke_check(C1.load_history[length(C1.load_history)][1] == "res_urgent" && C1.load_history[length(C1.load_history)][2] == ASSET_PREFETCH_FOREVER, "upgraded keep_time is emitted on next pump")

	// Simulate expiry of finite sent window (res_high had keep_time = 300s = 3000ds).
	var/datum/asset_client_state/S1 = ST.state_for(C1)
	S1.sent_at["res_high"] = world.time - 4000
	smoke_check(ST.prefetch_file(C1, "res_high", 300), "expired finite keep_time allows re-prefetching")

	// Per-client minimum interval gate.
	ST.min_interval_ds = 50
	S1.last_send_time = world.time
	smoke_check(ST.process_queue() == 0, "min_interval_ds gates bursts before interval elapses")
	S1.last_send_time = world.time - 60
	smoke_check(ST.process_queue() == 1, "min_interval_ds resumes after interval elapses")

#ifdef CORE_HAS_SCHEDULER
	// Exercise /datum/subsystem/asset_prefetch/fire() and core_sound_file() lazy runtime cache end to end.
	ST.min_interval_ds = 0
	var/datum/subsystem/asset_prefetch/ss_ap = new
	ss_ap.on_scheduler_ready()
	smoke_check(ss_ap.next_fire >= SS_IDLE_NEXT_FIRE, "idle asset_prefetch subsystem sleeps at SS_IDLE_NEXT_FIRE")
	smoke_check(ST.prefetch_file(C1, "res_ss_fire", 300, ASSET_PRIORITY_NORMAL), "prefetch_file enqueues item for scheduler subsystem")
	smoke_check(ss_ap.next_fire <= world.time, "prefetch_file wakes sleeping asset_prefetch subsystem immediately")
	var/before_ss = length(C1.load_history)
	ss_ap.fire(FALSE)
	ss_ap.schedule_next_fire()
	smoke_check(length(C1.load_history) == before_ss + 1 && C1.load_history[before_ss + 1][1] == "res_ss_fire" && ss_ap.next_fire >= SS_IDLE_NEXT_FIRE, "asset_prefetch subsystem fire() pumps queued prefetches and returns to sleep when empty")
	qdel(ss_ap)
#endif
	core_sound_cache_clear()
	var/snd_path = "tests/smoke/smoke_tile.dmi"
	var/snd_loads_before = core_sound_cache_loads
	var/snd_hits_before = core_sound_cache_hits
	var/snd_f1 = core_sound_file(snd_path)
	var/snd_f2 = core_sound_file("./tests\\smoke\\smoke_tile.dmi")
	var/snd_missing = core_sound_file("tests/smoke/no_such_sound.ogg")
	var/snd_trav = core_sound_file("../escape.ogg")
	var/list/snd_tel = asset_telemetry()
	smoke_check(!istext(snd_f1) && snd_f1 == snd_f2 && core_sound_cache_loads == snd_loads_before + 1 && core_sound_cache_hits == snd_hits_before + 1 && snd_missing == "tests/smoke/no_such_sound.ogg" && snd_trav == "../escape.ogg" && snd_tel["sound_cache"]["entries"] == 1, "core_sound_file lazily resolves, normalizes, and caches runtime sound files while rejecting missing or traversal paths")
	smoke_check(core_sound_cache_clear() == 1 && !length(core_sound_file_cache), "core_sound_cache_clear releases cached runtime file handles")

	var/list/st_stats = ST.stats()
	smoke_check(st_stats["clients"] == 2 && st_stats["total_sent"] > 0 && st_stats["total_dedup_skipped"] > 0, "asset_streamer stats() reports live counters")

	ST.clear_client(C1)
	ST.clear_client(C2)
	smoke_check(!length(ST.clients) && !length(ST.queued_clients), "clear_client frees all per-client streaming state")

	fdel(mpath)
	qdel(C1)
	qdel(C2)
	qdel(ST)
	qdel(UI)
	qdel(M)
	core_hooks_instance = prev_hooks
	asset_manifest_instance = prev_manifest
	asset_ui_instance = prev_ui
	asset_streamer_instance = prev_streamer
	qdel(ah)

// ---------------------------------------------------------------------------
// MFD v2 and Assembly Core smoke test helpers

/datum/smoke_mfd_source
	var/title_text = "Pure Datum"
	var/kind_text = "smoke_datum"
	var/usable = TRUE
	var/counter = 0
	var/srev = 1
	var/static_calls = 0
	var/last_value = null
	var/list/last_payload = null

/datum/smoke_mfd_source/mfd_pages(mob/user)
	return list("MAIN", "DIAG")

/datum/smoke_mfd_source/mfd_kind()
	return kind_text

/datum/smoke_mfd_source/mfd_title(mob/user)
	return title_text

/datum/smoke_mfd_source/mfd_usable(mob/user)
	return usable

/datum/smoke_mfd_source/mfd_reading(page, mob/user, datum/mfd/view)
	return list("page" = page, "counter" = counter)

/datum/smoke_mfd_source/mfd_static_revision(page, mob/user, datum/mfd/view)
	return page == "MAIN" ? srev : null

/datum/smoke_mfd_source/mfd_static(page, mob/user, datum/mfd/view)
	static_calls++
	return list("schema" = srev, "layout" = "grid")

/datum/smoke_mfd_source/mfd_order(page, order, value, mob/user, datum/mfd/view)
	if (order == "set_val")
		last_value = value
		counter++
		return null
	return "Unknown order."

/datum/smoke_mfd_source/mfd_order_payload(page, order, list/payload, value, mob/user, datum/mfd/view)
	if (order == "set_struct")
		last_payload = payload.Copy()
		counter++
		return null
	return ..()

/datum/mfd_page_provider/smoke_prov
	var/tag_val = "a"
	var/orders_seen = 0

/datum/mfd_page_provider/smoke_prov/New(pid, prio, list/pgs, tag_v)
	..()
	provider_id = pid
	priority = prio
	pages = pgs
	tag_val = tag_v

/datum/mfd_page_provider/smoke_prov/provider_reading(datum/source, page, mob/user, datum/mfd/view)
	return list("provider" = provider_id, "tag" = tag_val, "page" = page)

/datum/mfd_page_provider/smoke_prov/provider_order(datum/source, page, order, value, mob/user, datum/mfd/view)
	if (order == "ping")
		orders_seen++
		return null
	return "Provider refused."

/datum/smoke_mfd_composed
	var/list/provs = null

/datum/smoke_mfd_composed/mfd_title(mob/user)
	return "Composed Source"

/datum/smoke_mfd_composed/mfd_kind()
	return "composed"

/datum/smoke_mfd_composed/mfd_usable(mob/user)
	return TRUE

/datum/smoke_mfd_composed/mfd_providers(mob/user)
	return provs

/datum/free_view/smoke_hills
	var/hills_on = TRUE
	var/ridge_x = -1

/datum/free_view/smoke_hills/fv_hills_enabled()
	return hills_on

/datum/free_view/smoke_hills/fv_terrain_height_at(x, y, z)
	return x == ridge_x ? 3 : 0

/datum/smoke_fv_owner
	var/mob/mob = null
	var/atom/eye = null
	var/dir = NORTH
	var/view = "15x15"
	var/view_squash = TILT_SQUASH
	var/film_camera = null
	var/pixel_x = 0
	var/pixel_y = 0
	var/ckey = "smoke_rot"
	var/list/images = list()
	var/list/screen = list()
	var/list/creature_depth_shown = null
	var/datum/free_view/free_view = null

/datum/smoke_fv_owner/proc/creature_depth_refresh()
	return

/datum/free_view/smoke_rot

/datum/free_view/smoke_rot/fv_make_turner()
	return null

/datum/free_view/smoke_rot/fv_get_turner()
	return null

/datum/free_view/smoke_rot/fv_shown_view()
	return "15x15"

/datum/free_view/smoke_rot/fv_raw_view()
	return "15x15"

/datum/free_view/smoke_rot/draw()
	return

/datum/smoke_assembly_ear
	var/mutated_count = 0
	var/last_reason = null
	var/installed_count = 0
	var/removed_count = 0
	var/saved_count = 0

/datum/smoke_assembly_ear/proc/on_mutated(datum/source, reason, detail)
	SIGNAL_HANDLER
	mutated_count++
	last_reason = reason

/datum/smoke_assembly_ear/proc/on_installed(datum/source, slot_type, datum/part)
	SIGNAL_HANDLER
	installed_count++

/datum/smoke_assembly_ear/proc/on_removed(datum/source, slot_type, datum/part)
	SIGNAL_HANDLER
	removed_count++

/datum/smoke_assembly_ear/proc/on_plan_saved(datum/source, datum/design_plan/P, mob/user)
	SIGNAL_HANDLER
	saved_count++

/datum/assembly_part/smoke_survivor/Destroy(force = FALSE)
	if (!force)
		..()
		return QDEL_HINT_LETMELIVE
	return ..()

/proc/smoke_run_mfd_v2_and_assembly()
	// 1. MFD v2: /datum sources, escaping (<, U+2028, U+2029), MD5 digest, ready handshake,
	//    revisioned static payloads, TIMER_LOOP, configurable max value & payload, close_all extra slots.
	var/datum/mfd_frame/smoke/frame = mfd_frame()
	var/mob/smoke_pilot/pilot = new(locate(1, 1, 1))
	var/mob/smoke_pilot/other_mob = new(locate(1, 1, 1))
	var/u2028 = json_decode("\"\\u2028\"")
	var/u2029 = json_decode("\"\\u2029\"")

	var/datum/smoke_mfd_source/dsrc = new
	dsrc.title_text = "Deck <script>a[u2028]b[u2029]c"
	smoke_check(isnull(frame.open_display(pilot, dsrc)), "MFD v2 opens pure /datum sources without needing an /atom")
	var/datum/mfd/dm = frame.display_of(pilot, 1)
	smoke_check(dm && dm.source == dsrc && dm.page == "MAIN", "MFD v2 display binds pure /datum source on first page")
	smoke_check(findtext(frame.last_html, "\\u003cscript>") && !findtext(frame.last_html, "<script>") && findtext(frame.last_html, "\\u2028") && findtext(frame.last_html, "\\u2029") && !findtext(frame.last_html, u2028) && !findtext(frame.last_html, u2029), "MFD v2 escapes <, U+2028 and U+2029 in embedded initial JSON")
	smoke_check(istext(dm.last_reading_digest) && length(dm.last_reading_digest) == 32 && dsrc.static_calls == 1, "show_display initializes 32-char md5 digest and embeds initial static payload once")

	// First poll tick must NOT duplicate-push when nothing changed, and must keep the same TIMER_LOOP id.
	var/loop_tid = dm.timer
	var/pushes_before = frame.pushed.len
	dm.tick()
	smoke_check(frame.pushed.len == pushes_before && dm.timer == loop_tid && !isnull(timeleft(loop_tid)), "first tick skips duplicate push via md5 digest and reuses single TIMER_LOOP")

	// Before client_ready, a dynamic tick must NOT re-attach unchanged static payload.
	dsrc.counter++
	dm.tick()
	smoke_check(frame.pushed.len == pushes_before + 1 && dsrc.static_calls == 1 && !findtext(frame.pushed[frame.pushed.len], "\"static\""), "pre-ready dynamic tick pushes without re-attaching unchanged static payload")

	// Before client_ready, exceeding frame.repeat triggers a recovery resend WITH static payload.
	pushes_before = frame.pushed.len
	dm.last_reading_sent = world.time - frame.repeat - 10
	dm.tick()
	smoke_check(frame.pushed.len == pushes_before + 1 && dsrc.static_calls == 2 && findtext(frame.pushed[frame.pushed.len], "\"static\""), "pre-ready repeat resend recovers dropped initial static payload")

	// Client-ready handshake via mfd_ready stops perpetual repeat rebroadcasts forever on stationary displays.
	dm.handle(pilot, list("mfd" = "mfd_ready"))
	smoke_check(dm.client_ready == TRUE, "mfd_ready action completes client-ready handshake")
	pushes_before = frame.pushed.len
	dm.last_reading_sent = world.time - frame.repeat - 100
	dm.tick()
	smoke_check(frame.pushed.len == pushes_before, "ready stationary display stops perpetual repeat rebroadcasts")

	// Dynamic change pushes immediately WITHOUT re-sending unchanged static payload.
	dsrc.counter++
	dm.tick()
	smoke_check(frame.pushed.len == pushes_before + 1 && dsrc.static_calls == 2 && !findtext(frame.pushed[frame.pushed.len], "\"static\""), "dynamic change pushes immediately without resending unchanged static payload")

	// Static revision bump pushes immediately WITH fresh static payload.
	dsrc.srev++
	pushes_before = frame.pushed.len
	dm.tick()
	smoke_check(frame.pushed.len == pushes_before + 1 && dsrc.static_calls == 3 && findtext(frame.pushed[frame.pushed.len], "\"static\""), "static revision bump pushes updated static payload")

	// Explicit ready sync forces static resend.
	pushes_before = frame.pushed.len
	dm.handle(pilot, list("mfd" = "mfd_ready", "sync" = "1"))
	smoke_check(frame.pushed.len == pushes_before + 1 && dsrc.static_calls == 4 && findtext(frame.pushed[frame.pushed.len], "\"static\""), "mfd_ready with sync=1 forces a full reading including static payload")

	// Configurable max_value_length (> 60 default) and structured JSON payload support.
	var/long_val = "destination_sector_north_ridge_harbour_channel_approach_vector_0123456789_abcdef"
	dm.last_order = -100
	dm.handle(pilot, list("mfd" = "set_val", "p" = "MAIN", "v" = long_val))
	smoke_check(length(long_val) > 60 && dsrc.last_value == long_val, "MFD v2 accepts values longer than 60 chars within configurable max_value_length")
	var/too_long = long_val + long_val + long_val + long_val
	dm.last_order = -100
	dm.handle(pilot, list("mfd" = "set_val", "p" = "MAIN", "v" = too_long))
	smoke_check(dsrc.last_value == long_val, "MFD v2 rejects values exceeding max_value_length")
	dm.last_order = -100
	dm.handle(pilot, list("mfd" = "set_struct", "p" = "MAIN", "payload" = json_encode(list("target" = "pad_3", "speed" = 18))))
	smoke_check(islist(dsrc.last_payload) && dsrc.last_payload["target"] == "pad_3" && dsrc.last_payload["speed"] == 18, "MFD v2 decodes structured JSON payload into mfd_order_payload")
	dm.last_order = -100
	var/cnt_before_bad = dsrc.counter
	dm.handle(pilot, list("mfd" = "set_struct", "p" = "MAIN", "payload" = "{bad-json"))
	dm.handle(pilot, list("mfd" = list("set_val", "set_val"), "p" = "MAIN", "v" = "dup"))
	smoke_check(dsrc.counter == cnt_before_bad, "MFD v2 safely drops malformed JSON payload and duplicate non-text mfd order params")

	// show_display() on an occupied extra slot qdels the prior display and cancels its TIMER_LOOP.
	var/datum/mfd/ctx_old = new
	SET_WEAK_ON(ctx_old, source, dsrc)
	frame.show_display(pilot, ctx_old, frame.slots + 1)
	var/ctx_old_tid = ctx_old.timer
	var/datum/mfd/ctx_slot = new
	SET_WEAK_ON(ctx_slot, source, dsrc)
	frame.show_display(pilot, ctx_slot, frame.slots + 1)
	var/ctx_tid = ctx_slot.timer
	smoke_check(QDELETED(ctx_old) && isnull(timeleft(ctx_old_tid)) && frame.display_of(pilot, frame.slots + 1) == ctx_slot, "show_display replaces any existing display in the same slot without leaking its TIMER_LOOP")
	smoke_check(isnull(frame.open_display(other_mob, dsrc)), "second mob can hold its own display")
	frame.close_all(pilot, dsrc)
	smoke_check(QDELETED(dm) && QDELETED(ctx_slot) && isnull(timeleft(loop_tid)) && isnull(timeleft(ctx_tid)) && !frame.display_of(pilot, 1) && !frame.display_of(pilot, frame.slots + 1) && frame.display_of(other_mob, 1), "close_all closes ordinary and extra slots for the target mob, cancels TIMER_LOOP timers, and spares other mobs")
	frame.close_all(other_mob)
	smoke_check(!length(frame.open), "closing remaining mob empties frame.open")

	// Composable /datum/mfd_page_provider protocol: priority sorting, dedup, reading and order routing.
	var/datum/mfd_page_provider/smoke_prov/p_late = new("late", 20, list("GUN", "DUP"), "L")
	var/datum/mfd_page_provider/smoke_prov/p_early = new("early", 5, list("HELM", "DUP"), "E")
	var/datum/smoke_mfd_composed/comp = new
	comp.provs = list(p_late, p_early)
	var/list/c_pages = comp.mfd_pages(pilot)
	smoke_check(c_pages.len == 3 && c_pages[1] == "HELM" && c_pages[2] == "DUP" && c_pages[3] == "GUN" && comp.mfd_reading("DUP", pilot, null)["provider"] == "early" && comp.mfd_reading("GUN", pilot, null)["provider"] == "late", "mfd_page_provider composes pages sorted by priority, deduplicating overlapping page ids")
	smoke_check(isnull(comp.mfd_order("GUN", "ping", null, pilot, null)) && p_late.orders_seen == 1 && p_early.orders_seen == 0, "mfd_page_provider routes orders to the owning provider")
	qdel(comp)
	qdel(p_late)
	qdel(p_early)
	qdel(dsrc)

	// 2. Assembly Core: slot_host.dm
	var/datum/smoke_bell/sh_host = new
	var/datum/smoke_assembly_ear/ear = new
	ear.RegisterSignal(sh_host, COMSIG_ASSEMBLY_MUTATED, TYPE_PROC_REF(/datum/smoke_assembly_ear, on_mutated))
	ear.RegisterSignal(sh_host, COMSIG_SLOT_INSTALLED, TYPE_PROC_REF(/datum/smoke_assembly_ear, on_installed))
	ear.RegisterSignal(sh_host, COMSIG_SLOT_REMOVED, TYPE_PROC_REF(/datum/smoke_assembly_ear, on_removed))
	var/datum/component/slot_host/sh = sh_host.AddComponent(/datum/component/slot_host, list("powerplant" = 1, "utility" = 2), list("powerplant" = 1))
	smoke_check(istype(sh) && !sh.is_healthy() && ("missing_slot:powerplant:0/1" in sh.faults()), "slot_host reports missing required slots deterministically")
	var/datum/assembly_part/eng = new("engine_v6", "powerplant", "steel", "factory_a", 120)
	eng.capabilities = list("propulsion", "power_w" = 300)
	var/datum/assembly_part/eng2 = new("engine_i4", "powerplant", "steel", null, 80)
	var/datum/assembly_part/rad = new("radio_mk1", "utility", "alloy", null, 10)
	rad.capabilities = list("comms", "power_w" = 25)
	var/datum/assembly_part/lamp = new("lamp_mk1", "utility", "glass", null, 5)
	lamp.capabilities = list("lighting", "power_w" = 15)
	smoke_check(sh.install_part(eng) && !sh.install_part(eng2) && sh.can_install(eng2) == "No free powerplant slot.", "slot_host enforces typed slot capacity")
	smoke_check(sh.install_part(rad) && sh.install_part(lamp) && sh.is_healthy(), "slot_host installs multiple parts up to capacity and clears required fault")
	smoke_check(sh.has_capability("propulsion") && sh.has_capability("comms") && sh.capability_total("power_w") == 340 && sh.total_mass() == 135, "slot_host aggregates flag and numeric capabilities and total mass")
	smoke_check(ear.installed_count == 3 && ear.mutated_count == 3, "slot_host emits COMSIG_SLOT_INSTALLED and COMSIG_ASSEMBLY_MUTATED")
	rad.hp = 40
	smoke_check("damaged:radio_mk1" in sh.faults(), "slot_host reports deterministic part faults")
	qdel(lamp)
	smoke_check(sh.count_in("utility") == 1 && sh.capability_total("power_w") == 325 && ear.removed_count == 1, "slot_host auto-removes qdel'd parts via COMSIG_QDELETED")
	var/datum/assembly_part/smoke_survivor/surv = new("surv_mod", "utility", "alloy", null, 8)
	smoke_check(sh.install_part(surv) && sh.count_in("utility") == 2, "slot_host installs QDEL_HINT_LETMELIVE part")
	qdel(surv)
	smoke_check(!QDELETED(surv) && sh.slot_of(surv) == "utility" && sh.count_in("utility") == 2, "slot_host keeps surviving QDEL_HINT_LETMELIVE part installed")
	qdel(surv, TRUE)
	smoke_check(QDELETED(surv) && isnull(sh.slot_of(surv)) && sh.count_in("utility") == 1, "slot_host detaches part once truly QDELETED")
	qdel(eng)
	qdel(eng2)
	qdel(rad)
	qdel(sh_host)

	// 3. Assembly Core: bus_graph.dm
	var/datum/assembly_bus_graph/bg = new
	bg.add_node(ASSEMBLY_BUS_POWER, "gen", 100, 0, "0,0,0")
	bg.add_node(ASSEMBLY_BUS_POWER, "relay", 0, 0, "0,1,0")
	bg.add_node(ASSEMBLY_BUS_POWER, "turret", 0, 50, "0,2,0")
	bg.add_edge(ASSEMBLY_BUS_POWER, "gen", "relay", FALSE, 30, 0, list("0,1,0"), "pwr_main_a")
	bg.add_edge(ASSEMBLY_BUS_POWER, "relay", "turret", FALSE, 30, 0, list("0,2,0"), "pwr_main_b")
	bg.add_edge(ASSEMBLY_BUS_POWER, "gen", "turret", FALSE, 25, 0, list("1,1,0"), "pwr_bypass")
	bg.add_node(ASSEMBLY_BUS_TORQUE, "motor", 400, 0, "0,0,0")
	bg.add_node(ASSEMBLY_BUS_TORQUE, "axle", 0, 200, "0,2,0")
	bg.add_edge(ASSEMBLY_BUS_TORQUE, "motor", "axle", TRUE, 350, 0, list("0,1,0"))
	bg.add_node(ASSEMBLY_BUS_FUEL, "tank", 50, 0, "0,0,0")
	bg.add_node(ASSEMBLY_BUS_FUEL, "burn", 0, 20, "0,0,0")
	bg.add_edge(ASSEMBLY_BUS_FUEL, "tank", "burn", TRUE, 40)
	bg.add_node(ASSEMBLY_BUS_FLUID, "pump", 30, 0, "0,0,0")
	bg.add_node(ASSEMBLY_BUS_FLUID, "cool", 0, 15, "0,1,0")
	bg.add_edge(ASSEMBLY_BUS_FLUID, "pump", "cool", FALSE, 30)
	bg.add_node(ASSEMBLY_BUS_SIGNAL, "helm", 1, 0, "0,0,0")
	bg.add_node(ASSEMBLY_BUS_SIGNAL, "rudder", 0, 1, "0,2,0")
	bg.add_edge(ASSEMBLY_BUS_SIGNAL, "helm", "rudder", TRUE, 1)
	bg.add_node(ASSEMBLY_BUS_LOAD, "pillar", 200, 0, "0,0,0")
	bg.add_node(ASSEMBLY_BUS_LOAD, "deck", 0, 120, "0,0,1")
	bg.add_edge(ASSEMBLY_BUS_LOAD, "pillar", "deck", TRUE, 200)

	var/list/sp = bg.shortest_path(ASSEMBLY_BUS_POWER, "gen", "turret")
	smoke_check(bg.can_reach(ASSEMBLY_BUS_POWER, "gen", "turret") && sp.len == 2 && bg.max_flow(ASSEMBLY_BUS_POWER, "gen", "turret") == 55, "bus_graph computes reachability, shortest path, and parallel max_flow")
	smoke_check(bg.can_reach(ASSEMBLY_BUS_TORQUE, "motor", "axle") && !bg.can_reach(ASSEMBLY_BUS_TORQUE, "axle", "motor"), "bus_graph respects directed edges")
	var/list/pbal = bg.bus_balance(ASSEMBLY_BUS_POWER)
	smoke_check(!pbal["overloaded"] && pbal["served_demand"] == 50 && bg.bus_types().len == 6 && !length(bg.faults()), "bus_graph balances all 6 typed buses with zero faults when intact")
	smoke_check(bg.sever_cell("0,1,0") >= 3, "sever_cell severs nodes and via_cells conduits crossing the damaged cell")
	smoke_check(!bg.can_reach(ASSEMBLY_BUS_TORQUE, "motor", "axle") && bg.max_flow(ASSEMBLY_BUS_POWER, "gen", "turret") == 25, "cell severing cuts routed torque shaft and drops parallel power capacity to bypass branch")
	var/list/pbal_dmg = bg.bus_balance(ASSEMBLY_BUS_POWER)
	var/list/tbal_dmg = bg.bus_balance(ASSEMBLY_BUS_TORQUE)
	smoke_check(pbal_dmg["overloaded"] && pbal_dmg["served_demand"] == 25 && tbal_dmg["overloaded"] && ("axle" in tbal_dmg["unserved_nodes"]), "bus_balance detects overloaded and unserved consumers after damage")
	bg.repair_cell("0,1,0")
	smoke_check(bg.can_reach(ASSEMBLY_BUS_TORQUE, "motor", "axle") && bg.max_flow(ASSEMBLY_BUS_POWER, "gen", "turret") == 55 && !length(bg.faults()), "repair_cell restores severed buses cleanly")
	var/datum/assembly_bus_graph/bg_copy = new
	bg_copy.from_list(bg.to_list())
	smoke_check(bg_copy.max_flow(ASSEMBLY_BUS_POWER, "gen", "turret") == 55 && bg_copy.bus_types().len == 6, "bus_graph to_list/from_list roundtrips cleanly")
	qdel(bg_copy)
	qdel(bg)

	// Shared-trunk bottleneck test: two 25-demand consumers behind one 30-cap trunk must serve 30 (overloaded), not 50.
	var/datum/assembly_bus_graph/bg_trunk = new
	bg_trunk.add_node(ASSEMBLY_BUS_POWER, "gen", 100, 0)
	bg_trunk.add_node(ASSEMBLY_BUS_POWER, "hub", 0, 0)
	bg_trunk.add_node(ASSEMBLY_BUS_POWER, "c1", 0, 25)
	bg_trunk.add_node(ASSEMBLY_BUS_POWER, "c2", 0, 25)
	bg_trunk.add_edge(ASSEMBLY_BUS_POWER, "gen", "hub", FALSE, 30)
	bg_trunk.add_edge(ASSEMBLY_BUS_POWER, "hub", "c1", FALSE, 30)
	bg_trunk.add_edge(ASSEMBLY_BUS_POWER, "hub", "c2", FALSE, 30)
	var/list/tbal = bg_trunk.bus_balance(ASSEMBLY_BUS_POWER)
	smoke_check(tbal["served_demand"] == 30 && tbal["overloaded"] && length(tbal["unserved_nodes"]) == 1 && abs(tbal["ratio"] - 0.6) < 0.001, "bus_balance enforces shared trunk bottleneck capacity via multi-source/multi-sink max-flow")
	qdel(bg_trunk)

	// 4. Assembly Core: blueprint.dm (3D multi-storey, skinned edges, BOM, stages, C13ASM/2, diff)
	var/datum/assembly_blueprint/bp = new
	bp.name = "Modular Utility Rig"
	bp.domain = "vehicle"
	bp.body_kind = ASSEMBLY_BODY_MOBILE_GRID
	bp.skin = "industrial_olive"

	var/datum/assembly_cell_spec/c_hold = bp.set_cell(0, 0, -1, "hull", "steel", "industrial_olive", 60)
	c_hold.set_undercarriage("skid", "steel", null, FALSE, 20)
	var/datum/assembly_cell_spec/c_front = bp.set_cell(0, 0, 0, "frame", "steel", "industrial_olive", 50)
	c_front.set_edge("N", "windshield", "glass", "industrial_olive", 5, 35, 10)
	c_front.set_edge("W", "door_glazed", "steel", "industrial_olive", 10, 40, 15)
	c_front.set_roof("roof_plate", "steel", "industrial_olive", 2, 20)
	c_front.set_undercarriage("wheel_heavy", "rubber", null, TRUE, 25)
	c_front.set_slot_capacity("powerplant", 1)
	c_front.set_slot_capacity("seat", 1)
	c_front.add_slot_part("powerplant", "engine_diesel", "steel", "industrial_olive", 100, list("propulsion", "power_w" = 250))
	c_front.add_slot_part("seat", "driver_seat", "cloth", null, 20, list("seats" = 1))
	var/datum/assembly_cell_spec/c_wing = bp.set_cell(1, 0, 0, "frame", "steel", "industrial_olive", 40)
	c_wing.set_edge("E", "panel_armour", "steel", "industrial_olive", 25, 80, 30)
	var/datum/assembly_cell_spec/c_top = bp.set_cell(0, 0, 1, "deck", "aluminium", "industrial_olive", 30)
	c_top.add_slot_part("turret", "mount_light", "steel", null, 40, list("turret" = 1))
	bp.add_bus_node(ASSEMBLY_BUS_POWER, "alt", 250, 0, "0,0,0")
	bp.add_bus_node(ASSEMBLY_BUS_POWER, "turret_drive", 0, 100, "0,0,1")
	bp.add_bus_edge(ASSEMBLY_BUS_POWER, "alt", "turret_drive", TRUE, 200, 0, list("0,0,0", "0,0,1"))

	var/list/bnds = bp.cell_bounds()
	smoke_check(bnds["count"] == 4 && bnds["min_storey"] == -1 && bnds["max_storey"] == 1 && bnds["max_x"] == 1, "blueprint tracks 3D non-rectangular bounds across negative and positive storeys")
	var/list/bom = bp.compile_bom()
	smoke_check(bom["total_parts"] == 14 && bom["materials"]["steel"] >= 8, "blueprint compiles deterministic BOM totals")
	var/list/stages = bp.compile_stages()
	smoke_check(stages.len == 6 && stages[1]["stage"] == "base" && stages[1]["steps"][1]["storey"] == -1 && stages[1]["steps"][stages[1]["steps"].len]["storey"] == 1 && stages[6]["stage"] == "buses", "blueprint compiles topological build stages with lower storeys before upper storeys")
	var/code_a = bp.encode()
	smoke_check(findtext(code_a, "C13ASM/2:") == 1, "blueprint encodes with C13ASM/2 canonical prefix")
	var/list/dec_errs = list()
	var/datum/assembly_blueprint/bp_dec = assembly_blueprint_decode(code_a, dec_errs)
	smoke_check(istype(bp_dec) && !dec_errs.len && bp_dec.encode() == code_a && bp.diff_against(bp_dec)["identical"], "C13ASM/2 decode roundtrips byte-for-byte identically")
	// Tampering check: altering payload triggers checksum failure.
	var/tampered = replacetext(code_a, "Modular Utility Rig", "Tampered Utility Rig")
	var/list/bad_errs = list()
	smoke_check(isnull(assembly_blueprint_decode(tampered, bad_errs)) && bad_errs.len >= 1, "C13ASM/2 decoder rejects tampered payload checksums")

	// Insertion-order invariance: reverse cell/edge/slot insertion yields identical canonical encoding.
	var/datum/assembly_blueprint/bp_rev = new
	bp_rev.name = bp.name
	bp_rev.domain = bp.domain
	bp_rev.body_kind = bp.body_kind
	bp_rev.skin = bp.skin
	var/datum/assembly_cell_spec/r_top = bp_rev.set_cell(0, 0, 1, "deck", "aluminium", "industrial_olive", 30)
	r_top.add_slot_part("turret", "mount_light", "steel", null, 40, list("turret" = 1))
	var/datum/assembly_cell_spec/r_wing = bp_rev.set_cell(1, 0, 0, "frame", "steel", "industrial_olive", 40)
	r_wing.set_edge("E", "panel_armour", "steel", "industrial_olive", 25, 80, 30)
	var/datum/assembly_cell_spec/r_front = bp_rev.set_cell(0, 0, 0, "frame", "steel", "industrial_olive", 50)
	r_front.set_edge("W", "door_glazed", "steel", "industrial_olive", 10, 40, 15)
	r_front.set_edge("N", "windshield", "glass", "industrial_olive", 5, 35, 10)
	r_front.set_roof("roof_plate", "steel", "industrial_olive", 2, 20)
	r_front.set_undercarriage("wheel_heavy", "rubber", null, TRUE, 25)
	r_front.set_slot_capacity("seat", 1)
	r_front.set_slot_capacity("powerplant", 1)
	r_front.add_slot_part("seat", "driver_seat", "cloth", null, 20, list("seats" = 1))
	r_front.add_slot_part("powerplant", "engine_diesel", "steel", "industrial_olive", 100, list("propulsion", "power_w" = 250))
	var/datum/assembly_cell_spec/r_hold = bp_rev.set_cell(0, 0, -1, "hull", "steel", "industrial_olive", 60)
	r_hold.set_undercarriage("skid", "steel", null, FALSE, 20)
	bp_rev.add_bus_node(ASSEMBLY_BUS_POWER, "turret_drive", 0, 100, "0,0,1")
	bp_rev.add_bus_node(ASSEMBLY_BUS_POWER, "alt", 250, 0, "0,0,0")
	bp_rev.add_bus_edge(ASSEMBLY_BUS_POWER, "alt", "turret_drive", TRUE, 200, 0, list("0,0,0", "0,0,1"))
	smoke_check(bp_rev.encode() == code_a, "C13ASM/2 canonical encoding is independent of cell, edge, slot, and bus insertion order")
	qdel(bp_rev)
	qdel(bp_dec)

	// Undirected bus edge endpoint canonicalization: (b, a) encodes identically to (a, b).
	var/datum/assembly_blueprint/bp_u1 = new
	bp_u1.set_cell(0, 0, 0, "frame", "steel")
	bp_u1.add_bus_edge(ASSEMBLY_BUS_POWER, "alpha", "beta", FALSE, 50, 0, list("0,0,0", "1,0,0"))
	var/datum/assembly_blueprint/bp_u2 = new
	bp_u2.set_cell(0, 0, 0, "frame", "steel")
	bp_u2.add_bus_edge(ASSEMBLY_BUS_POWER, "beta", "alpha", FALSE, 50, 0, list("1,0,0", "0,0,0"))
	smoke_check(bp_u1.encode() == bp_u2.encode(), "C13ASM/2 canonicalizes reversed undirected bus endpoints and via_cells identically")
	qdel(bp_u1)
	qdel(bp_u2)

	// 5. Assembly Core: assembly.dm (5 body kinds, instantiate/survey parity, dirty cache, MFD + virtual preview)
	for (var/bk in list(ASSEMBLY_BODY_STATIC, ASSEMBLY_BODY_MOBILE_GRID, ASSEMBLY_BODY_RAIL_CONSIST, ASSEMBLY_BODY_TURF_HULL, ASSEMBLY_BODY_SINGLE_ATOM))
		var/datum/assembly_body/btest = assembly_body_for_kind(bk)
		smoke_check(istype(btest) && btest.body_kind == bk, "assembly_body_for_kind builds [bk] body")
		qdel(btest)

	var/datum/assembly/asm = assembly_instantiate(bp)
	smoke_check(istype(asm) && asm.body.body_kind == ASSEMBLY_BODY_MOBILE_GRID && asm.body.mobile, "assembly_instantiate builds runtime assembly matching blueprint body kind")
	var/datum/assembly_blueprint/surveyed = asm.survey_blueprint()
	smoke_check(surveyed.encode() == code_a && asm.diff_against_blueprint()["identical"], "assembly instantiate -> survey roundtrips losslessly with zero diff")
	qdel(surveyed)

	// Dirty-cached mass, 3D CoM, and capabilities via COMSIG_ASSEMBLY_MUTATED.
	var/m0 = asm.total_mass()
	var/list/com0 = asm.center_of_mass()
	var/recomp1 = asm.stats_recomputes
	var/m0_again = asm.total_mass()
	var/list/caps0 = asm.capabilities()
	smoke_check(m0 == 460 && m0_again == 460 && asm.stats_recomputes == recomp1 && caps0["power_w"] == 250 && caps0["seats"] == 1 && com0["lx"] > 0, "assembly caches mass, 3D CoM, and capabilities without recomputing on steady reads")
	asm.set_extra_mass("cargo", 140, 2, 0, 1)
	var/m1 = asm.total_mass()
	var/list/com1 = asm.center_of_mass()
	smoke_check(m1 == 600 && asm.stats_recomputes == recomp1 + 1 && com1["lx"] > com0["lx"] && com1["storey"] > com0["storey"], "assembly invalidates and recomputes mass and 3D CoM on COMSIG_ASSEMBLY_MUTATED")
	asm.clear_extra_mass("cargo")

	// Component-contributed MFD page provider on live assembly.
	var/datum/mfd_page_provider/smoke_prov/turret_prov = new("turret_ctrl", 30, list("TURRET"), "T")
	var/datum/assembly_cell/live_top = asm.get_cell(0, 0, 1)
	var/datum/assembly_part/live_mount = live_top.slot_host.first_in("turret")
	live_mount.mfd_providers = list(turret_prov)
	smoke_check(isnull(frame.open_display(pilot, asm)), "live /datum/assembly opens directly in MFD v2")
	var/datum/mfd/asm_mfd = frame.display_of(pilot, 1)
	var/list/asm_pages = asm_mfd.pages()
	var/list/asm_read = asm_mfd.reading()
	smoke_check(("STATUS" in asm_pages) && ("BUSES" in asm_pages) && ("TURRET" in asm_pages) && asm_read["d"]["mass"] == 460 && asm_read["d"]["healthy"] && !isnull(asm_read["static_rev"]), "assembly automatically composes default overview and installed component MFD page providers")
	frame.close_all(pilot)

	// Mutating live assembly (removing an edge and severing a bus cell) shows exact lossless diff.
	var/datum/assembly_cell/live_front = asm.get_cell(0, 0, 0)
	live_front.clear_edge("W")
	asm.bus_graph.sever_cell("0,0,1")
	var/list/diff = asm.diff_against_blueprint()
	smoke_check(!diff["identical"] && diff["missing_edges"].len == 1 && diff["missing_edges"][1]["side"] == "W" && diff["damaged_buses"].len >= 1, "diff_against_blueprint reports exact missing edges and damaged bus links against live state")

	// Virtual blueprint MFD preview adapter.
	var/datum/assembly_blueprint_preview/prev = new(bp)
	smoke_check(isnull(frame.open_display(pilot, prev)), "virtual blueprint preview adapter opens directly in MFD v2")
	var/datum/mfd/prev_mfd = frame.display_of(pilot, 1)
	var/list/prev_read = prev_mfd.reading()
	var/datum/mfd_page_provider/prev_prov = prev.mfd_provider_for_page("STATUS", pilot)
	var/list/prev_sorted = prev.mfd_sorted_providers(pilot)
	smoke_check(istype(prev_prov, /datum/mfd_page_provider/assembly_overview) && islist(prev_sorted) && prev_sorted.len >= 1, "virtual blueprint preview delegates mfd_provider_for_page and mfd_sorted_providers to virtual assembly")
	smoke_check(findtext(prev_read["title"], "(Preview)") && prev_read["d"]["preview"] == TRUE && prev_read["d"]["mass"] == 460 && prev.mfd_order("STATUS", "anything", null, pilot, prev_mfd) == "Blueprint preview is read-only.", "virtual blueprint MFD preview renders live provider schema in read-only preview mode")
	frame.close_all(pilot)
	qdel(prev)

	// Removing an owned_part from a cell's slot_host relinquishes ownership so qdel(asm) spares it.
	smoke_check(live_top.slot_host.remove_part(live_mount), "removing a blueprint-instantiated part from slot_host succeeds")
	qdel(asm)
	smoke_check(!QDELETED(live_mount), "removed blueprint-instantiated part survives assembly_cell/Destroy()")
	qdel(live_mount)
	qdel(turret_prov)

	// 6. Assembly Core: design_plan.dm (piece_plan, design_plan, design_session)
	var/datum/piece_plan/pp = bp.to_piece_plan()
	var/pp_int_costs = TRUE
	for (var/list/st in pp.stages)
		var/list/sc = st["cost"]
		for (var/mk in sc)
			if (!isnum(sc[mk]) || sc[mk] != round(sc[mk]))
				pp_int_costs = FALSE
	smoke_check(istype(pp) && pp.total_pieces() == bom["total_parts"] && pp_int_costs && json_encode(pp.total_cost()) == json_encode(bom["materials"]) && !pp.is_complete(0) && pp.is_complete(pp.total_pieces()), "blueprint compiles cleanly to /datum/piece_plan with exact integer per-piece costs matching BOM")
	var/datum/piece_plan/pp_custom = new
	pp_custom.name = "Workshop Jig"
	pp_custom.add_stage("Chassis", 2, list("steel" = 3), "frame", "frame")
	pp_custom.add_stage("Finish", 1, list("glass" = 2), "glass", "pane")
	var/list/paid = list()
	var/list/pay1 = pp_custom.apply_payment(0, paid, "steel", 2)
	var/list/pay2 = pp_custom.apply_payment(0, paid, "steel", 5)
	smoke_check(pp_custom.total_pieces() == 3 && pp_custom.total_cost()["steel"] == 6 && pay1["taken"] == 2 && !pay1["complete"] && pay2["taken"] == 1 && pay2["complete"] && pp_custom.index_of(pp_custom.next_piece(2)) == 2 && pp_custom.stage_progress(2)["1"] == 2 && findtext(pp_custom.progress_text(2, list()), "Stage 2 of 2"), "piece_plan handles payments, stage progress, and readable progress text")
	var/datum/piece_plan/pp_restored = new
	pp_restored.from_list(pp_custom.to_list())
	smoke_check(pp_restored.name == "Workshop Jig" && pp_restored.total_pieces() == 3, "piece_plan to_list/from_list roundtrips cleanly")
	qdel(pp_restored)
	qdel(pp_custom)
	qdel(pp)

	var/datum/design_plan/dplan = new
	dplan.kind = "vehicle"
	ear.RegisterSignal(dplan, COMSIG_DESIGN_PLAN_SAVED, TYPE_PROC_REF(/datum/smoke_assembly_ear, on_plan_saved))
	dplan.set_blueprint(bp, FALSE)
	dplan.set_site_binding(list("x" = 2, "y" = 2, "z" = 1, "dir" = NORTH))
	var/list/figs = dplan.figures()
	smoke_check(dplan.is_valid() && dplan.has_site_binding() && figs["mass"] == 460 && figs["stages"] == 6, "design_plan exposes validation, structured figures, and unified site bindings")

	var/datum/design_session/sess = design_sessions().open_session(pilot, dplan, "vehicle", null, "planner_win")
	smoke_check(istype(sess) && design_sessions().get_session(pilot, "vehicle") == sess && !sess.is_dirty(), "design_sessions registry opens and tracks session cleanly")
	smoke_check(sess.snapshot_undo(), "design_session snapshots undo state")
	bp.set_cell(2, 0, 0, "frame", "steel", null, 30)
	smoke_check(sess.is_dirty(), "design_session detects unsaved plan edits")
	smoke_check(sess.undo(pilot) && !sess.is_dirty() && isnull(dplan.blueprint.get_cell(2, 0, 0)), "design_session undo restores prior blueprint state")
	smoke_check(sess.redo(pilot) && sess.is_dirty() && istype(dplan.blueprint.get_cell(2, 0, 0), /datum/assembly_cell_spec), "design_session redo reapplies undone blueprint state")
	smoke_check(sess.save(pilot) && !sess.is_dirty() && ear.saved_count == 1, "design_session save emits COMSIG_DESIGN_PLAN_SAVED and clears dirty state")
	var/datum/assembly_blueprint_preview/plan_prev = dplan.create_mfd_preview()
	smoke_check(istype(plan_prev) && plan_prev.mfd_usable(pilot), "design_plan creates a virtual MFD preview directly")
	qdel(plan_prev)
	smoke_check(design_sessions().close_all_for(pilot) == 1 && !length(design_sessions().sessions_of(pilot)), "design_sessions close_all_for cleans up all sessions for viewer")

	qdel(dplan)
	qdel(bp)
	qdel(ear)
	qdel(pilot)
	qdel(other_mob)

	// 7. Unified bucket-wheel runechat scheduler (core/modules/chat/runechat.dm)
	var/datum/runechat_wheel/rw = new(16, 2)
	rw.max_per_speaker = 2
	rw.max_total = 3
	rw.wrap_cache_limit = 4
	var/datum/smoke_entry/sp1 = new("sp1", "red")
	var/datum/smoke_entry/sp2 = new("sp2", "blue")
	var/datum/chat_caption/c1 = rw.add_caption(sp1, "hello world from the wheel", 4, "#FFFFFF", null, null, 100, 12)
	var/datum/chat_caption/c2 = rw.add_caption(sp1, "hello world from the wheel", 6, "#EEEEEE", null, null, 100, 12)
	smoke_check(istype(c1) && istype(c2) && rw.wrap_hits == 1 && rw.wrap_misses == 1 && findtext(c1.wrapped_text, "\n"), "runechat wheel wraps captions and reuses pre-wrapped text cache")
	var/datum/chat_caption/c3 = rw.add_caption(sp1, "third line evicts first", 6, "#DDDDDD", null, null, 100, 20)
	smoke_check(istype(c3) && rw.captions_for(sp1).len == 2 && rw.evicted_total == 1, "runechat wheel enforces per-speaker caption cap")
	rw.add_caption(sp2, "speaker two first", 6, "#AAAAFF", null, null, 100, 20)
	rw.add_caption(sp2, "speaker two second", 6, "#8888FF", null, null, 100, 20)
	smoke_check(rw.active_count == 3 && rw.evicted_total == 2, "runechat wheel enforces global active caption cap")
	var/list/exp1 = rw.tick(106)
	smoke_check(exp1.len == 3 && rw.active_count == 0 && rw.expired_total == 3, "runechat wheel expires due captions without spawn coroutines")
	rw.add_caption(sp1, "cleanup test", 10, "#FFFFFF", null, null, 110, 20)
	smoke_check(rw.clear_speaker(sp1) == 1 && rw.active_count == 0, "runechat wheel clear_speaker removes speaker captions")
	qdel(rw)
	qdel(sp1)
	qdel(sp2)

	// 8. Discord bridge opt-in authenticated POST mode (core/modules/discord/discord_bridge.dm)
	var/datum/core_hooks/prev_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_bridge_post/post_hooks = new
	core_hooks_instance = post_hooks
	var/datum/discord_bridge/pb = new
	pb.use_post = TRUE
	pb.configure("http://127.0.0.1:9999/webhook", "secret-key-123")
	smoke_check(pb.send("chat_say", list("msg" = "hi")), "discord_bridge queues authenticated POST payload when use_post = TRUE")
	sleep(1)
	smoke_check(post_hooks.posts == 1 && post_hooks.last_url == "http://127.0.0.1:9999/webhook" && !findtext(post_hooks.last_url, "secret-key-123") && islist(post_hooks.last_headers) && post_hooks.last_headers["X-Webhook-Key"] == "secret-key-123" && post_hooks.last_headers["Content-Type"] == "application/json", "discord_bridge POST sends X-Webhook-Key header with no key in URL")
	var/list/decoded_post = json_decode(post_hooks.last_body)
	smoke_check(islist(decoded_post) && decoded_post["method"] == "chat_say" && decoded_post["data"]["msg"] == "hi", "discord_bridge POST body contains method and data JSON")
	core_hooks_instance = prev_hooks
	qdel(pb)
	qdel(post_hooks)

	// 9. Signal fast paths, deadline-driven timer wakeups, event-driven MFDs, and flat-ground hill timer gating.
	var/datum/smoke_bell/sig_hub = new
	var/datum/smoke_ear/sig_a = new
	var/datum/smoke_ear/sig_b = new
	sig_a.RegisterSignal(sig_hub, list("multi_1", "multi_2"), TYPE_PROC_REF(/datum/smoke_ear, on_ring))
	sig_b.RegisterSignal(sig_hub, "multi_1", TYPE_PROC_REF(/datum/smoke_ear, on_ring_double))
	sig_hub.RegisterSignal(sig_hub, "self_sig", TYPE_PROC_REF(/datum/smoke_bell, Destroy))
	sig_hub.UnregisterSignal(sig_hub, "self_sig")
	smoke_check(SEND_SIGNAL(sig_hub, "multi_1", 2) == 10 && SEND_SIGNAL(sig_hub, "multi_2", 5) == 2 && sig_a.heard == 7 && sig_b.heard == 4, "scalar and list signal registrations dispatch and combine bitmask results identically")
	sig_a.UnregisterSignal(sig_hub, list("multi_2"))
	smoke_check(SEND_SIGNAL(sig_hub, "multi_2", 5) == 0 && sig_a.is_registered(sig_hub, "multi_1") && !sig_a.is_registered(sig_hub, "multi_2"), "list UnregisterSignal removes selected signals cleanly")
	qdel(sig_hub)
	smoke_check(isnull(sig_a._signal_procs) && isnull(sig_b._signal_procs) && isnull(sig_hub._signal_listeners) && isnull(sig_hub._signal_procs), "in-place _clear_signals unlinks all single and multi-listener maps without residue")
	qdel(sig_a)
	qdel(sig_b)

	// Deadline-driven /datum/subsystem/timer skips idle ignite() calls when next timer is in the future.
	var/datum/scheduler/opt_sched = scheduler()
	var/datum/subsystem/timer/opt_timer = timer_subsystem()
	smoke_check(opt_timer && opt_sched.timer_ss == opt_timer, "timer_subsystem caches O(1) scheduler pointer")
	var/saved_next = list()
	for (var/datum/subsystem/S in opt_sched.subsystems)
		if (S != opt_timer)
			saved_next[S] = S.next_fire
			S.next_fire = world.time + 100000
	var/list/saved_timers = opt_timer.queue ? opt_timer.queue.Copy() : null
	var/list/saved_f_times = list()
	for (var/datum/timer/ET in saved_timers)
		saved_f_times[ET] = ET.fire_time
		ET.fire_time = world.time + 50000
	opt_timer._sync_next_fire()
	var/datum/smoke_ear/far_ear = new
	var/far_tid = addtimer(CALLBACK(far_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 40000)
	var/fires_at_idle_start = opt_timer.times_fired
	for (var/idle_i in 1 to 5)
		opt_sched.run_tick()
	smoke_check(opt_timer.times_fired == fires_at_idle_start, "deadline-driven timer subsystem performs zero fires across idle scheduler ticks")
	var/soon_tid = addtimer(CALLBACK(far_ear, TYPE_PROC_REF(/datum/smoke_ear, count)), 1)
	smoke_check(soon_tid && opt_timer.next_fire <= world.time + world.tick_lag, "enqueueing an earlier timer lowers timer.next_fire immediately")
	sleep(world.tick_lag)
	opt_sched.run_tick()
	smoke_check(far_ear.heard == 1 && length(opt_timer.pool) >= 1, "due timer wakes on schedule and recycles its retired /datum/timer into the bounded pool")
	deltimer(far_tid)
	qdel(far_ear)
	for (var/datum/timer/ET in saved_timers)
		ET.fire_time = saved_f_times[ET]
	opt_timer._sync_next_fire()
	for (var/datum/subsystem/S in saved_next)
		S.next_fire = saved_next[S]

	// Event-driven subsystems sleep at SS_IDLE_NEXT_FIRE when idle, wake on demand, and reusable scratch queues keep SS_PAUSED ahead of earlier SS_IDLE subsystems.
	var/datum/subsystem/env_atmos/idle_atmos = env_atmos_ss()
	var/list/prev_atmos_active = idle_atmos.active_zones
	var/list/prev_atmos_dirty = idle_atmos.dirty_cells
	idle_atmos.active_zones = null
	idle_atmos.dirty_cells = null
	idle_atmos._sync_next_fire()
	smoke_check(idle_atmos.next_fire >= SS_IDLE_NEXT_FIRE, "idle SSenv_atmos sleeps at SS_IDLE_NEXT_FIRE with zero scheduler fires")
	idle_atmos.mark_dirty(locate(1, 1, 1), 1)
	smoke_check(idle_atmos.next_fire <= world.time, "SSenv_atmos.mark_dirty wakes subsystem immediately")
	idle_atmos.dirty_cells = prev_atmos_dirty
	idle_atmos.active_zones = prev_atmos_active
	idle_atmos._sync_next_fire()
	var/datum/subsystem/env_gravity/idle_grav = env_gravity_ss()
	var/list/prev_drifters = idle_grav.drifters
	idle_grav.drifters = null
	idle_grav._sync_next_fire()
	smoke_check(idle_grav.next_fire >= SS_IDLE_NEXT_FIRE, "idle SSenv_gravity sleeps at SS_IDLE_NEXT_FIRE")
	idle_grav.drifters = prev_drifters
	idle_grav._sync_next_fire()
	var/datum/subsystem/env_radiation/idle_rad = env_radiation_ss()
	idle_rad.force_solar_state(ENV_SOLAR_CALM, 0)
	idle_rad.set_auto_cycle(FALSE)
	smoke_check(idle_rad.next_fire >= SS_IDLE_NEXT_FIRE, "idle SSenv_radiation sleeps at SS_IDLE_NEXT_FIRE")
	idle_rad.force_solar_state(ENV_SOLAR_ELEVATED, 50)
	smoke_check(idle_rad.next_fire <= world.time, "timed solar state wakes SSenv_radiation immediately")
	idle_rad.force_solar_state(ENV_SOLAR_CALM, 0)
	opt_sched.run_tick()
	smoke_check(islist(opt_sched._tick_queue), "scheduler retains reusable _tick_queue scratch buffer across ticks")

	// Event-driven MFD retires polling TIMER_LOOP after mfd_ready, coalesces bursts, and closes immediately on source qdel.
	var/mob/smoke_pilot/ev_pilot = new(locate(1, 1, 1))
	var/datum/assembly_blueprint/ev_bp = new
	ev_bp.name = "Event Driven Rig"
	ev_bp.domain = "vehicle"
	ev_bp.set_cell(0, 0, 0, "frame", "steel", null, 50)
	var/datum/assembly/ev_asm = assembly_instantiate(ev_bp)
	qdel(ev_bp)
	smoke_check(ev_asm.mfd_event_driven(), "assembly with event-driven providers opts into event-driven MFD mode")
	smoke_check(isnull(frame.open_display(ev_pilot, ev_asm, 1)), "event-driven assembly opens in MFD")
	var/datum/mfd/ev_mfd = frame.display_of(ev_pilot, 1)
	smoke_check(ev_mfd && ev_mfd.event_driven && !isnull(ev_mfd.timer), "event-driven MFD keeps pre-ready recovery timer until mfd_ready")
	ev_mfd.handle(ev_pilot, list("mfd" = "mfd_ready"))
	smoke_check(ev_mfd.client_ready && isnull(ev_mfd.timer), "event-driven MFD retires its polling TIMER_LOOP once client_ready")
	var/ev_pushes = frame.pushed.len
	ev_asm.set_extra_mass("box_a", 10, 0, 0, 0)
	ev_asm.set_extra_mass("box_b", 20, 0, 0, 0)
	ev_asm.add_cell(1, 0, 0, "frame", "steel", null, 30)
	smoke_check(!isnull(ev_mfd.dirty_timer) && frame.pushed.len == ev_pushes, "multiple same-tick assembly mutations coalesce into one pending dirty_timer")
	deltimer(ev_mfd.dirty_timer)
	ev_mfd.flush_dirty()
	smoke_check(isnull(ev_mfd.dirty_timer) && frame.pushed.len == ev_pushes + 1 && findtext(frame.pushed[frame.pushed.len], "\"mass\":110"), "flush_dirty pushes one coalesced reading with updated assembly mass")
	var/datum/mfd_page_provider/smoke_prov/legacy_prov = new("legacy_poll", 40, list("LEGACY"), "LP")
	ev_asm.add_mfd_provider(legacy_prov)
	smoke_check(!ev_asm.mfd_event_driven(), "adding a non-event-driven page provider falls back to polling eligibility safely")
	ev_asm.remove_mfd_provider(legacy_prov)
	qdel(legacy_prov)
	var/ev_win = ev_mfd.window()
	frame.closed.Cut()
	qdel(ev_asm)
	smoke_check(QDELETED(ev_mfd) && (ev_win in frame.closed) && !frame.display_of(ev_pilot, 1), "destroying an open MFD source closes and qdels the display immediately without waiting for a poll tick")
	qdel(ev_pilot)

	// Demand-driven 2.5D hill walk_timer stays off on flat ground and activates only when non-flat hills are visible.
	var/datum/smoke_picture_owner/fake_hill_owner = new
	fake_hill_owner.images = list()
	fake_hill_owner.screen = list()
	var/datum/free_view/smoke_hills/hfv = new(null)
	if (hfv.look_timer)
		deltimer(hfv.look_timer)
		hfv.look_timer = null
	hfv.fv_tiles_ic = 'core/icons/free_view_tiles.dmi'
	hfv.owner = fake_hill_owner
	var/turf/hc = locate(2, 2, 1)
	fake_hill_owner.eye = hc
	fake_hill_owner.view_squash = 0.7
	hfv.centre = hc
	var/list/htiles = list(locate(1, 1, 1), locate(2, 2, 1), locate(3, 2, 1))
	smoke_check(hfv.fv_hill_rebase() && isnull(hfv.walk_timer), "fv_hill_rebase defers starting walk_timer until terrain scan finds hills")
	hfv.fv_look_hills(htiles, list(0), 1)
	smoke_check(isnull(hfv.walk_timer) && !length(hfv.hills), "flat terrain keeps 10 Hz hill walk_timer stopped")
	hfv.ridge_x = 3
	hfv.hill_from = null
	hfv.fv_look_hills(htiles, list(0), 1)
	smoke_check(!isnull(hfv.walk_timer) && length(hfv.hills) > 0, "visible sloped terrain starts walk_timer on demand")
	hfv.ridge_x = -1
	for (var/turf/HT as anything in hfv.hills)
		hfv.hills[HT][3] = world.time - 1
	hfv.hill_from = null
	hfv.fv_look_hills(htiles, list(0), 1)
	smoke_check(isnull(hfv.walk_timer) && !length(hfv.hills), "returning to flat terrain cancels walk_timer immediately")
	hfv.owner = null
	qdel(hfv)

	// Gameplay recording, rolling ring buffer, Overwatch deathcams, ticket attachments, and GitHub upload.
	smoke_test_recording()

	// Generic sparse saver: ground, uniform, generated, authored baselines, plain RLE templates, link closure, and /savefile.
	smoke_test_sparse_saver()

	// Sparse Bubble Atlas: VIRTUAL 4-corner 19,968 x 16,128 bubble packing, O(1) translation, re-center, merge, multi-slot compaction, shrink, and OVERLAY env dormancy.
	smoke_test_sparse_atlas()

	// Area-driven Lazy Daylight: O(#areas) daylight images, on-demand turf light/unlight, and population-scaled overlay pool trimming.
	smoke_test_lazy_daylight()

/datum/core_hooks/smoke_recording
	var/player_opt_in = FALSE
	var/deathcam_on = FALSE
	var/list/saved_manifests = null
	var/list/deathcam_ready = null
	var/list/deathcam_saved = null
	var/list/rigmesh_jobs = null
	var/list/bridge_posts = null

/datum/core_hooks/smoke_recording/recording_storage_dir()
	return "smoke_recordings/"

/datum/core_hooks/smoke_recording/recording_player_allowed(ckey, mob/M)
	return player_opt_in

/datum/core_hooks/smoke_recording/recording_deathcam_enabled(mob/victim, mob/killer)
	return deathcam_on

/datum/core_hooks/smoke_recording/recording_viewer_url(clip_id)
	return "https://replay.example.com/view?id=[clip_id]"

/datum/core_hooks/smoke_recording/recording_on_evidence_saved(list/manifest)
	LAZYADD(saved_manifests, list(manifest))

/datum/core_hooks/smoke_recording/recording_on_deathcam_ready(victim_ckey, list/manifest)
	LAZYADD(deathcam_ready, list(list("ckey" = victim_ckey, "id" = manifest["id"])))

/datum/core_hooks/smoke_recording/recording_on_deathcam_saved(victim_ckey, list/result)
	LAZYADD(deathcam_saved, list(result))

/datum/core_hooks/smoke_recording/recording_dispatch_rigmesh(list/job_spec)
	LAZYADD(rigmesh_jobs, list(job_spec))
	return TRUE

/datum/core_hooks/smoke_recording/http_post(url, body, list/headers = null)
	LAZYADD(bridge_posts, list(list("url" = url, "body" = body)))
	return "{\"ok\":true}"

/datum/smoke_github_transport
	var/calls = 0
	var/fail_first_422 = FALSE
	var/list/last_headers = null
	var/last_url = null

/datum/smoke_github_transport/proc/send(method, url, body, list/headers)
	calls++
	last_url = url
	last_headers = headers
	if (fail_first_422 && calls == 1)
		core_http_client().last_error = "http_status_422"
		return null
	return json_encode(list("content" = list("download_url" = "https://raw.githubusercontent.com/org/shots/main/screens/test.png?token=ABC")))

/mob/smoke_rec_mob

/proc/smoke_test_recording()
	var/datum/core_hooks/prev_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_recording/H = new
	core_hooks_instance = H

	var/mob/smoke_rec_mob/suspect = new(locate(1, 1, 1))
	suspect.ckey = "suspect1"
	var/mob/smoke_rec_mob/victim = new(locate(2, 1, 1))
	victim.ckey = "victim1"
	var/mob/smoke_rec_mob/ghost_admin = new(locate(1, 2, 1))
	ghost_admin.invisibility = 60

	// 1. Staff recording + events + finalize + manifest/stream on disk
	var/datum/recording_session/staff_s = gameplay_recorder().start_staff(suspect, "mod_alice", "aim check", 3, 2, "round-7")
	smoke_check(istype(staff_s) && staff_s.frames_sampled >= 1, "start_staff captures initial keyframe")
	smoke_check(gameplay_recorder().record_event("combat", suspect, list("damage" = 30)) >= 1, "record_event appends authoritative event")
	var/list/staff_manifest = gameplay_recorder().stop(staff_s.id, "mod_alice", "done")
	smoke_check(islist(staff_manifest) && staff_manifest["schema"] == RECORDING_SCHEMA && staff_manifest["finalized"] && staff_manifest["event_count"] >= 1, "staff recording finalizes tamper-evident manifest")
	smoke_check(fexists(staff_manifest["stream_path"]) && fexists(staff_manifest["manifest_path"]), "staff recording writes stream.jsonl and manifest.json")

	// 2. Player opt-in recording respects hook and enforces see_invisible = 0
	smoke_check(isnull(gameplay_recorder().start_player(victim)), "start_player refuses when recording_player_allowed is FALSE")
	H.player_opt_in = TRUE
	smoke_check(!H.recording_should_include_movable(ghost_admin, victim, 101, RECORDING_MODE_PLAYER), "player mode hides invisible staff/ghosts")
	var/datum/recording_session/ply_s = gameplay_recorder().start_player(victim, 200, 2)
	smoke_check(istype(ply_s) && ply_s.mode == RECORDING_MODE_PLAYER, "start_player succeeds when opted in")
	gameplay_recorder().stop(ply_s.id, "victim1", "done")

	// 3. Rolling ring buffer + retroactive clip + Overwatch deathcam + Discord mail vs ingame-only delivery
	var/datum/recording_session/ring_s = gameplay_recorder().start_ring(suspect, 60, "system", 3, 2)
	smoke_check(istype(ring_s) && ring_s.mode == RECORDING_MODE_RING && length(ring_s.ring_entries) >= 1, "start_ring initializes rolling ring buffer")
	gameplay_recorder().record_event("combat", suspect, list("kill" = "victim1"))
	var/list/clip_m = gameplay_recorder().clip_ring("suspect1", 30, "mod_alice", "cheat report", "round-9")
	smoke_check(islist(clip_m) && clip_m["event_count"] >= 1 && fexists(clip_m["manifest_path"]), "clip_ring writes retroactive bundle from ring buffer")

	// Deathcam disabled by default, enabled via hook
	smoke_check(isnull(gameplay_recorder().trigger_deathcam(victim, suspect)), "trigger_deathcam stays off when hook returns FALSE")
	H.deathcam_on = TRUE
	var/list/dcam = gameplay_recorder().trigger_deathcam(victim, suspect, 10)
	smoke_check(islist(dcam) && dcam["mode"] == RECORDING_MODE_DEATHCAM && dcam["pov"] == "killer" && length(H.deathcam_ready) == 1, "trigger_deathcam clips killer POV and notifies hook")

	// Unlinked player save_deathcam stays strictly in-game (no Discord bridge send)
	discord_bridge().use_post = TRUE
	discord_bridge().configure("https://bot.example.com/webhook", "secret_key_for_smoke_test_123456")
	var/list/unlinked_save = gameplay_recorder().save_deathcam("victim1", dcam["id"])
	smoke_check(islist(unlinked_save) && unlinked_save["delivery"] == "ingame_only" && !unlinked_save["discord_linked"], "unlinked player deathcam save stays ingame_only")

	// Linked player save_deathcam routes to Discord #mail private thread pinging the member
	discord_link().set_links(list("victim1" = "123456789012345678"))
	var/list/linked_save = gameplay_recorder().save_deathcam("victim1", dcam["id"], "https://cdn.example.com/dcam.mp4")
	smoke_check(islist(linked_save) && linked_save["delivery"] == "discord_mail" && linked_save["discord_id"] == "123456789012345678", "linked player deathcam save queues discord_mail private thread")

	// Overwatch report enforces clip ownership and attaches evidence to Discord ticket
	smoke_check(!gameplay_recorder().report_deathcam("otherplayer", dcam["id"], "hijack"), "report_deathcam rejects non-owner")
	smoke_check(gameplay_recorder().report_deathcam("victim1", dcam["id"], "obvious wallhack"), "report_deathcam accepts victim owner and attaches to ticket")

	// 4. Rigmesh live capture dispatch
	var/list/rig_spec = gameplay_recorder().request_rigmesh_capture("suspect1", 20, "mod_alice", "live check", "round-9")
	smoke_check(islist(rig_spec) && rig_spec["schema"] == RECORDING_RIGMESH_SCHEMA && rig_spec["dispatched"] && fexists(rig_spec["spool_path"]), "request_rigmesh_capture dispatches and spools job spec")

	// 5. Evidence uploader GitHub PUT + 422 collision retry + whitespace-cleaned base64 + fallback token
	var/datum/smoke_github_transport/gh_tr = new
	gh_tr.fail_first_422 = TRUE
	var/datum/callback/prev_tr = core_http_client().http_transport
	core_http_client().http_transport = CALLBACK(gh_tr, TYPE_PROC_REF(/datum/smoke_github_transport, send))
	var/list/err = list()
	var/uploaded_url = evidence_uploader().upload_github_file(
		"Civ13/bug-report-screenshots",
		"",
		"screens/2026-12/test.png",
		"iVBORw0K\n\tGgoAAAANSUhEUgAA",
		"Smoke upload",
		err,
		"github_pat_fallback_token_1234567890",
	)
	core_http_client().http_transport = prev_tr
	smoke_check(uploaded_url == "https://raw.githubusercontent.com/org/shots/main/screens/test.png" && gh_tr.calls == 2, "evidence_uploader retries 422 collision, strips base64 whitespace, uses fallback token, and strips query token from raw URL")

	// Cleanup
	gameplay_recorder().stop(ring_s.id, "system", "smoke_done")
	qdel(suspect)
	qdel(victim)
	qdel(ghost_admin)
	core_hooks_instance = prev_hooks

// ---------------------------------------------------------------------------
// Generic sparse saver smoke suite

/area/smoke_sparse_rock
/area/smoke_sparse_station
/area/smoke_sparse_space

/turf/smoke_sparse_rock
/turf/smoke_sparse_dirt
	var/nutrition = 10
/turf/smoke_sparse_plating
/turf/smoke_sparse_wood
/turf/smoke_sparse_hull
	density = TRUE
/turf/smoke_sparse_space

/obj/smoke_sparse_crate
	name = "shipped crate"
	var/tag_note = "default"
	var/tmp/rebuilt_wire = 0
	var/runtime_stamp = 0
	LAZY_VAR(/obj/smoke_sparse_beacon, linked_beacon)
	var/after_loaded = FALSE

/obj/smoke_sparse_crate/New(loc)
	..()
	// Constructor randomization that omitted pixel_x / default contents must not drift on load.
	pixel_x = 5
	new /obj/smoke_sparse_note(src)

/obj/smoke_sparse_crate/sparse_runtime_var(name)
	return name == "runtime_stamp"

/obj/smoke_sparse_crate/sparse_map_rebuilt_var(name)
	return name == "rebuilt_wire"

/obj/smoke_sparse_crate/sparse_after_load()
	after_loaded = TRUE

/obj/smoke_sparse_note
	name = "note"
	var/info = "starter"

/obj/smoke_sparse_beacon
	name = "beacon"
	var/code = 1

/datum/sparse_baseline/uniform/smoke_space
	turf_type = /turf/smoke_sparse_space
	area_type = /area/smoke_sparse_space

/datum/sparse_baseline/generated/smoke_gen/proc/lot(x, y)
	return ((seed * 31 + x * 17 + y * 13) % 256)

/datum/sparse_baseline/generated/smoke_gen/cell_type(x, y)
	return lot(x, y) < 128 ? /turf/smoke_sparse_rock : /turf/smoke_sparse_dirt

/datum/sparse_baseline/generated/smoke_gen/cell_fields(x, y)
	var/l = lot(x, y)
	return l < 128 ? null : list("nutrition" = 20 + (l % 30))

/datum/core_hooks/smoke_sparse
	var/mode = "ground"
	var/gen_seed = 4242
	var/can_record = TRUE
	var/settled = 0
	var/list/loaded_levels = null
	var/list/extra_tags = null

/datum/core_hooks/smoke_sparse/sparse_saved_levels()
	return list(1)

/datum/core_hooks/smoke_sparse/sparse_seed(z)
	return gen_seed

/datum/core_hooks/smoke_sparse/sparse_can_record_authored()
	return can_record

/datum/core_hooks/smoke_sparse/sparse_settle_map()
	settled++

/datum/core_hooks/smoke_sparse/sparse_level_loaded(z)
	LAZYADD(loaded_levels, z)

/datum/core_hooks/smoke_sparse/sparse_baselines(z)
	switch (mode)
		if ("ground")
			return list(/datum/sparse_baseline/ground)
		if ("generated")
			return list(/datum/sparse_baseline/generated/smoke_gen)
		if ("authored")
			return list(/datum/sparse_baseline/authored, /datum/sparse_baseline/uniform/smoke_space)
		if ("uniform")
			return list(/datum/sparse_baseline/uniform/smoke_space)
		if ("full")
			return list()
	return null

/datum/core_hooks/smoke_sparse/sparse_atom_extra_save(atom/A)
	if (extra_tags && extra_tags[A])
		return list("mat" = extra_tags[A])
	return null

/datum/core_hooks/smoke_sparse/sparse_atom_extra_load(atom/A, list/extra)
	if (islist(extra) && extra["mat"])
		LAZYSET(extra_tags, A, extra["mat"])

/proc/smoke_sparse_clear_level(z, turf_path, area_path)
	var/area/A = sparse_area_instance(area_path)
	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/turf/T = locate(x, y, z)
			for (var/atom/movable/M in T.contents.Copy())
				if (M.loc == T && !ismob(M))
					qdel(M)
			if (T.type != turf_path)
				new turf_path(T)
				T = locate(x, y, z)
			sparse_assign_area(T, A)
			T.name = initial(T.name)

/proc/smoke_sparse_build_authored(version)
	smoke_sparse_clear_level(1, /turf/smoke_sparse_plating, /area/smoke_sparse_station)
	// Outer row y=4 is hull wall
	for (var/x in 1 to world.maxx)
		var/turf/WT = locate(x, 4, 1)
		new /turf/smoke_sparse_hull(WT)
		sparse_assign_area(locate(x, 4, 1), sparse_area_instance(/area/smoke_sparse_station))
	// Shipped crate at (1,1) with specific note
	var/obj/smoke_sparse_crate/C1 = new(locate(1, 1, 1))
	C1.pixel_x = 0
	var/obj/smoke_sparse_note/N1 = locate() in C1
	N1.info = "one"
	// Linked pair: crate at (2,1) pointing to beacon on untouched cell (3,1)
	var/obj/smoke_sparse_beacon/B = new(locate(3, 1, 1))
	B.code = 77
	var/obj/smoke_sparse_crate/C2 = new(locate(2, 1, 1))
	C2.pixel_x = 0
	SET_LAZY_ON(C2, linked_beacon, B)
	// Untouched cell (4,2) that v2 upgrades on the map
	if (version == 2)
		var/turf/U = locate(4, 2, 1)
		new /turf/smoke_sparse_wood(U)
		sparse_assign_area(locate(4, 2, 1), sparse_area_instance(/area/smoke_sparse_station))
		// Map v2 also changes (1,1) to wood, which player changes must override on load
		var/turf/ChangedByMap = locate(1, 1, 1)
		for (var/atom/movable/AM in ChangedByMap.contents.Copy())
			qdel(AM)
		new /turf/smoke_sparse_wood(ChangedByMap)
		sparse_assign_area(locate(1, 1, 1), sparse_area_instance(/area/smoke_sparse_station))

/proc/smoke_test_sparse_saver()
	var/datum/core_hooks/prev_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_sparse/H = new
	core_hooks_instance = H
	var/datum/sparse_saver/SS = sparse_saver()
	SS.clear_authored_prints()
	SS.level_overrides = null

	// 1. Ground baseline + plain-cell RLE templates + /savefile helper
	H.mode = "ground"
	smoke_sparse_clear_level(1, /turf/smoke_sparse_rock, /area/smoke_sparse_rock)
	var/list/untouched_ground = SS.save_world("smoke_sparse_ground_0/")
	smoke_check(islist(untouched_ground) && untouched_ground["total_cells"] == 0 && untouched_ground["kinds"]["1"] == "ground", "untouched ground level writes 0 full cells")
	// Add two plain dirt cells (compressed via RLE template, 0 full cells) and one crate cell (1 full cell)
	new /turf/smoke_sparse_dirt(locate(2, 2, 1))
	sparse_assign_area(locate(2, 2, 1), sparse_area_instance(/area/smoke_sparse_rock))
	var/turf/smoke_sparse_dirt/D2 = new /turf/smoke_sparse_dirt(locate(3, 2, 1))
	sparse_assign_area(D2, sparse_area_instance(/area/smoke_sparse_rock))
	D2.nutrition = 55
	var/obj/smoke_sparse_crate/GC = new(locate(4, 3, 1))
	GC.pixel_x = 0
	GC.tag_note = "mined"
	GC.runtime_stamp = 9999
	H.extra_tags = list()
	H.extra_tags[GC] = "iron"
	var/list/ground_sum = SS.save_world("smoke_sparse_ground/")
	smoke_check(islist(ground_sum) && ground_sum["total_cells"] == 1, "ground level stores empty dirt tiles as plain RLE templates and only crate tile in full")

	var/savefile/SF = new("smoke_sparse_z1.sav")
	smoke_check(SS.write_level_savefile(SF, 1), "write_level_savefile writes level 1 sparse savefile")
	var/list/sf_hdr = SS.read_savefile_header(SF)
	smoke_check(islist(sf_hdr) && sf_hdr["kind"] == "ground" && sf_hdr["cells"] == 1 && sf_hdr["plain"] == TRUE, "read_savefile_header inspects /sparse header cleanly")

	// Wipe world to space and restore from atomic folder save
	smoke_sparse_clear_level(1, /turf/smoke_sparse_space, /area/smoke_sparse_space)
	smoke_check(SS.load_world("smoke_sparse_ground/"), "load_world restores ground level ([SS.last_error])")
	var/turf/restored_rock = locate(1, 1, 1)
	var/turf/smoke_sparse_dirt/restored_dirt = locate(3, 2, 1)
	var/obj/smoke_sparse_crate/restored_gc = locate() in locate(4, 3, 1)
	smoke_check(istype(restored_rock, /turf/smoke_sparse_rock) && istype(restored_rock.loc, /area/smoke_sparse_rock), "untouched ground cell regenerated from baseline")
	smoke_check(istype(restored_dirt) && restored_dirt.nutrition == 55, "plain RLE cell restored turf type and scalar field")
	smoke_check(istype(restored_gc) && restored_gc.tag_note == "mined" && restored_gc.pixel_x == 0 && restored_gc.runtime_stamp == 0 && restored_gc.after_loaded && H.extra_tags[restored_gc] == "iron", "full cell restored crate, omitted pixel_x reset, excluded runtime var, ran sparse_after_load and extra hooks")

	// Also verify /savefile single-level restore
	smoke_sparse_clear_level(1, /turf/smoke_sparse_space, /area/smoke_sparse_space)
	smoke_check(SS.read_level_savefile(SF, 1), "read_level_savefile restores level 1 from /savefile")
	del(SF)
	fdel("smoke_sparse_z1.sav")

	// 2. Generated baseline: untouched = 0 cells, seed verification & refusal
	H.mode = "generated"
	H.gen_seed = 8080
	H.extra_tags = null
	smoke_sparse_clear_level(1, /turf/smoke_sparse_rock, /area/smoke_sparse_rock)
	var/datum/sparse_baseline/generated/smoke_gen/GB = new
	GB.seed = H.gen_seed
	var/area/gen_area = sparse_area_instance(/area/smoke_sparse_rock)
	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/gt = GB.cell_type(x, y)
			new gt(locate(x, y, 1))
			var/turf/GT = locate(x, y, 1)
			sparse_assign_area(GT, gen_area)
			var/list/gf = GB.cell_fields(x, y)
			for (var/gk in gf)
				GT.vars[gk] = gf[gk]
	var/list/gen_untouched = SS.save_world("smoke_sparse_gen_0/")
	smoke_check(islist(gen_untouched) && gen_untouched["total_cells"] == 0 && gen_untouched["kinds"]["1"] == "generated", "untouched generated level writes 0 cells")
	new /obj/smoke_sparse_beacon(locate(2, 3, 1))
	var/list/gen_changed = SS.save_world("smoke_sparse_gen/")
	smoke_check(islist(gen_changed) && gen_changed["total_cells"] == 1, "generated level writes only the 1 modified cell")
	// Seed mismatch fails closed without touching the world
	H.gen_seed = 9999
	smoke_sparse_clear_level(1, /turf/smoke_sparse_space, /area/smoke_sparse_space)
	smoke_check(!SS.load_world("smoke_sparse_gen/") && findtext(SS.last_error, "another seed"), "generated baseline refuses load when seed differs ([SS.last_error])")
	smoke_check(istype(locate(1, 1, 1), /turf/smoke_sparse_space), "failed seed preflight leaves world untouched")
	// Matching seed rebuilds all untouched generated cells + nutrition values + saved beacon
	H.gen_seed = 8080
	smoke_check(SS.load_world("smoke_sparse_gen/"), "generated baseline loads when seed matches ([SS.last_error])")
	var/gen_mismatch = 0
	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/turf/CT = locate(x, y, 1)
			if (CT.type != GB.cell_type(x, y))
				gen_mismatch++
			var/list/exp_f = GB.cell_fields(x, y)
			if (exp_f && CT.vars["nutrition"] != exp_f["nutrition"])
				gen_mismatch++
	smoke_check(gen_mismatch == 0 && (locate(/obj/smoke_sparse_beacon) in locate(2, 3, 1)), "generated baseline rebuilds per-cell types/fields and overlays saved cell")

	// 3. Authored (shipped-map) baseline + secondary uniform space baseline + link closure + map v2 upgrade + dirty-server refusal
	H.mode = "authored"
	H.can_record = TRUE
	SS.clear_authored_prints()
	smoke_sparse_build_authored(1)
	smoke_check(SS.record_authored_map(), "record_authored_map snapshots shipped v1 map")
	// Map-rebuilt var change does not dirty an untouched cell
	var/obj/smoke_sparse_crate/shipped_c1 = locate() in locate(1, 1, 1)
	shipped_c1.rebuilt_wire = 42
	var/list/auth_untouched = SS.save_world("smoke_sparse_auth_0/")
	smoke_check(islist(auth_untouched) && auth_untouched["total_cells"] == 0, "untouched authored map writes 0 cells (ignoring sparse_map_rebuilt_var)")

	// Player edits:
	// - Put an extra note inside crate at (1,1)
	var/obj/smoke_sparse_note/added_note = new(shipped_c1)
	added_note.info = "player log"
	// - Modify crate at (2,1) which holds LAZY_VAR to beacon on untouched (3,1) -> must promote BOTH (2,1) and (3,1)!
	var/obj/smoke_sparse_crate/shipped_c2 = locate() in locate(2, 1, 1)
	shipped_c2.tag_note = "linked edit"
	// - Breach hull wall at (2,4) to open space (/turf/smoke_sparse_space in /area/smoke_sparse_space) -> matched by secondary uniform baseline (plain RLE, NOT full cell!)
	new /turf/smoke_sparse_space(locate(2, 4, 1))
	sparse_assign_area(locate(2, 4, 1), sparse_area_instance(/area/smoke_sparse_space))

	var/list/auth_saved = SS.save_world("smoke_sparse_auth/")
	// Full cells should be (1,1), (2,1), and promoted (3,1) = 3 full cells; breached (2,4) is a secondary-baseline plain template!
	smoke_check(islist(auth_saved) && auth_saved["total_cells"] == 3, "authored save writes (1,1), (2,1), and link-promoted (3,1) as 3 full cells while RLE-templating breached space tile (got [auth_saved ? auth_saved["total_cells"] : "null"])")

	// Dirty server refusal: mutate untouched cell (4,1) on running server, attempt load -> refused with "Restart the server"
	var/turf/dirty_t = locate(4, 1, 1)
	dirty_t.name = "played on"
	smoke_check(!SS.load_world("smoke_sparse_auth/") && findtext(SS.last_error, "Restart the server"), "authored load refuses server whose untouched cells changed ([SS.last_error])")

	// Fresh boot with Map Version 2: untouched (4,2) upgraded to wood, while (1,1) also changed on map v2
	SS.clear_authored_prints()
	smoke_sparse_build_authored(2)
	smoke_check(SS.record_authored_map(), "record_authored_map snapshots shipped v2 map")
	H.loaded_levels = null
	smoke_check(SS.load_world("smoke_sparse_auth/"), "authored save loads cleanly onto upgraded v2 map ([SS.last_error])")
	smoke_check(istype(locate(4, 2, 1), /turf/smoke_sparse_wood), "untouched cell (4,2) adopts v2 map's new wood floor")
	smoke_check(istype(locate(2, 4, 1), /turf/smoke_sparse_space) && istype(locate(2, 4, 1):loc, /area/smoke_sparse_space), "breached hull at (2,4) restores to open space from secondary baseline")
	var/obj/smoke_sparse_crate/loaded_c1 = locate() in locate(1, 1, 1)
	var/note_count = 0
	if (loaded_c1)
		for (var/obj/smoke_sparse_note/N in loaded_c1.contents)
			note_count++
	smoke_check(istype(locate(1, 1, 1), /turf/smoke_sparse_plating) && loaded_c1 && note_count == 2, "player-edited cell (1,1) preserves player crate and notes over v2 map edit")
	var/obj/smoke_sparse_crate/loaded_c2 = locate() in locate(2, 1, 1)
	var/obj/smoke_sparse_beacon/loaded_b = locate() in locate(3, 1, 1)
	smoke_check(loaded_c2 && loaded_b && loaded_c2.linked_beacon == loaded_b && loaded_b.code == 77, "cross-cell LAZY_VAR link between (2,1) and promoted (3,1) resolves without duplication")
	smoke_check(islist(H.loaded_levels) && (1 in H.loaded_levels), "sparse_level_loaded hook fires after level restore")

	// 4. Per-chunk dirty tracking fast-path: skips clean chunks in O(1) while preserving link promotion and catching raw .loc moves.
	SS.clear_authored_prints()
	smoke_sparse_build_authored(1)
	smoke_check(SS.record_authored_map() && SS.enable_dirty_tracking(1, 2), "enable_dirty_tracking snapshots clean 2x2 chunks on authored level")
	var/list/fast_clean_sum = SS.save_world("smoke_sparse_fast_0/")
	smoke_check(islist(fast_clean_sum) && fast_clean_sum["total_cells"] == 0 && SS.fast_clean_cells == 16, "clean dirty-tracked authored map fast-skips all 16 cells in O(1) (fast=[SS.fast_clean_cells])")
	// Mutate crate at (2,1) and mark its turf dirty -> chunk (1,1) (covering 1..2, 1..2) re-evaluates while untouched (3,1) in clean chunk (2,1) still link-promotes via recorded authored_leads!
	var/obj/smoke_sparse_crate/fc2 = locate() in locate(2, 1, 1)
	fc2.tag_note = "fast tracked"
	SS.mark_turf_dirty(fc2)
	// Also perform a raw .loc move onto (4,4) WITHOUT calling mark_turf_dirty -> snapshot count guard must still detect it!
	var/obj/smoke_sparse_note/raw_moved = new(locate(4, 4, 1))
	raw_moved.info = "unhooked raw move"
	var/list/fast_dirty_sum = SS.save_world("smoke_sparse_fast_1/")
	smoke_check(islist(fast_dirty_sum) && fast_dirty_sum["total_cells"] == 3 && SS.fast_clean_cells >= 8, "dirty-chunk tracking saves dirty (2,1), link-promoted clean-chunk (3,1), and unhooked raw-move (4,4) while fast-skipping remaining clean chunks (cells=[fast_dirty_sum ? fast_dirty_sum["total_cells"] : "null"], fast=[SS.fast_clean_cells])")
	fdel("smoke_sparse_fast_0/")
	fdel("smoke_sparse_fast_1/")

	// Cleanup scratch folders and restore world turf defaults
	for (var/dir_name in list("smoke_sparse_ground_0/", "smoke_sparse_ground/", "smoke_sparse_gen_0/", "smoke_sparse_gen/", "smoke_sparse_auth_0/", "smoke_sparse_auth/"))
		if (fexists(dir_name))
			fdel(dir_name)
	SS.clear_authored_prints()
	smoke_sparse_clear_level(1, /turf, /area)
	core_hooks_instance = prev_hooks

/obj/smoke_atlas_marker
	var/logical_tag = ""

/datum/core_hooks/smoke_atlas
	var/atlas_mode = SPARSE_ATLAS_MODE_VIRTUAL
	var/log_w = 19968
	var/log_h = 16128
	var/list/interests = null
	var/hibernate_env = TRUE
	var/cull_dormant = TRUE
	var/relocations = 0

/datum/core_hooks/smoke_atlas/sparse_atlas_mode(z = 1)
	return z == 1 ? atlas_mode : SPARSE_ATLAS_MODE_DISABLED

/datum/core_hooks/smoke_atlas/sparse_atlas_logical_size(z = 1)
	return list(log_w, log_h)

/datum/core_hooks/smoke_atlas/sparse_atlas_interest_points(z = 1)
	return interests

/datum/core_hooks/smoke_atlas/sparse_atlas_hibernates_env(z = 1)
	return hibernate_env

/datum/core_hooks/smoke_atlas/sparse_atlas_cull_dormant_env(z = 1)
	return cull_dormant

/datum/core_hooks/smoke_atlas/env_weather_enabled(z = 0)
	return z == 1

/datum/core_hooks/smoke_atlas/env_weather_cell_target(cx, cy, z, cell_size)
	return list("temp_c" = 10 + cx, "dew_c" = 5, "pressure_hpa" = 1013, "cloud" = 0.25)

/datum/core_hooks/smoke_atlas/sparse_atlas_relocate_square(z, cx, cy, old_px0, old_py0, new_px0, new_py0, sq_size)
	relocations++
	for (var/dy in 0 to sq_size - 1)
		for (var/dx in 0 to sq_size - 1)
			var/turf/src_t = locate(old_px0 + dx, old_py0 + dy, z)
			var/turf/dst_t = locate(new_px0 + dx, new_py0 + dy, z)
			if (!src_t || !dst_t)
				continue
			for (var/atom/movable/AM as anything in src_t.contents.Copy())
				if (AM.loc == src_t)
					AM.loc = dst_t

/proc/smoke_test_sparse_atlas()
	var/prev_hooks = core_hooks_instance
	var/saved_maxx = world.maxx
	var/saved_maxy = world.maxy
	var/datum/core_hooks/smoke_atlas/H = new
	core_hooks_instance = H

	// Use compact 8-tile squares and 6-square slots (48x48 tiles/slot) in smoke so resize + shift tests finish in milliseconds
	// while exercising the full 19,968 x 16,128 logical coordinate space (2,496 x 2,016 squares).
	var/datum/sparse_bubble_atlas/A = new /datum/sparse_bubble_atlas(1, SPARSE_ATLAS_MODE_VIRTUAL, 19968, 16128, 8, 6, 1, 8)
	A.merge_gap_squares = 3
	A.pad_squares = 1
	A.grid_step = 64
	A.grid_rim = 16
	sparse_atlas_ss().register_atlas(A)
	smoke_check(A.is_idle(), "fresh virtual atlas starts idle with zero bubbles")

	// 1. Four simultaneous players in all four extreme corners of 19,968 x 16,128!
	var/list/corners = list(
		list(20, 20, "SW"),
		list(19950, 20, "SE"),
		list(20, 16110, "NW"),
		list(19950, 16110, "NE"),
	)
	var/list/markers = list()
	for (var/list/c as anything in corners)
		var/cx = A._div_floor(c[1] - 1, 8)
		var/cy = A._div_floor(c[2] - 1, 8)
		var/datum/atlas_bubble/B = A.ensure_bubble_for_square(cx, cy, TRUE)
		var/turf/T = A.turf_at_world(c[1], c[2], FALSE)
		smoke_check(B && isturf(T), "corner [c[3]] ([c[1]],[c[2]]) resolves to a physical bubble turf")
		if (T)
			var/obj/smoke_atlas_marker/M = new(T)
			M.logical_tag = c[3]
			markers[c[3]] = M

	smoke_check(A.bubble_count() == 4 && A.pinned_square_count() == 4, "4 corner players allocate 4 distinct bubbles (got [A.bubble_count()])")
	smoke_check(world.maxx <= 256 && world.maxy <= 256, "4 corners of 19,968 x 16,128 pack into <= 256 x 256 physical grid ([world.maxx] x [world.maxy])")

	// O(1) bidirectional translation and void gutter isolation.
	for (var/list/c as anything in corners)
		var/obj/smoke_atlas_marker/M = markers[c[3]]
		smoke_check(M && sparse_atlas_world_x(M) == c[1] && sparse_atlas_world_y(M) == c[2], "O(1) sparse_atlas_world_x/y round-trips [c[3]] ([sparse_atlas_world_x(M)],[sparse_atlas_world_y(M)])")
	smoke_check(isnull(A.bubble_at_phys_tile(1, 1)) && isnull(A.phys_to_world_xy(1, 1)), "reserved southwest corner (1,1) stays isolated in void gutter")

	// Coarse weather sampling on a virtualized turf reads logical (19950, 16110), not physical (T.x, T.y).
	var/datum/env_field_grid/WG = env_weather_ss().ensure_grid(1, 19968, 16128, 144)
	while (WG && !WG.survey_done)
		WG.survey_slice(4096)
	var/obj/smoke_atlas_marker/ne_m = markers["NE"]
	var/obj/smoke_atlas_marker/sw_m = markers["SW"]
	if (WG && ne_m && sw_m)
		var/turf/ne_turf = ne_m.loc
		var/turf/sw_turf = sw_m.loc
		var/ne_t = env_weather_temp_c_at(ne_turf)
		var/sw_t = env_weather_temp_c_at(sw_turf)
		smoke_check(ne_t > sw_t + 100, "env_weather_temp_c_at samples logical coordinates across virtualized bubbles (SW=[sw_t], NE=[ne_t])")
	env_weather_ss().unregister_grid(1)

	// 2. In-slot re-centering without physical grid growth: walk SW player east inside its 1x1 slot.
	var/max_before_walk = world.maxx
	A.unpin_square(2, 2)
	qdel(markers["SW"])
	A.ensure_bubble_for_square(7, 2, TRUE)
	A.unpin_square(7, 2)
	A.ensure_bubble_for_square(9, 2, TRUE)
	var/obj/smoke_atlas_marker/walker = new(A.turf_at_world(9 * 8 + 3, 20, FALSE))
	// Stepping east to square 11 exceeds log_cx2 (9) while staying within merge_gap (3) and 6-square slot capacity -> in-place re-center!
	var/datum/atlas_bubble/wb = A.ensure_bubble_for_square(11, 2, TRUE)
	smoke_check(wb && H.relocations >= 1 && A.recenters >= 1 && sparse_atlas_world_x(walker) == 9 * 8 + 3 && world.maxx == max_before_walk, "wandering player re-centers bubble in-place and preserves logical atom coordinates without growing world.maxx (wx=[sparse_atlas_world_x(walker)], relocs=[H.relocations])")

	// 3. Off-screen bubble merge: place another isolated bubble at square 17 (distance 6 > merge_gap 3), then step to square 14 (within 3 of both).
	var/datum/atlas_bubble/east_b = A.ensure_bubble_for_square(17, 2, TRUE)
	var/obj/smoke_atlas_marker/peer = new(A.turf_at_world(17 * 8 + 5, 20, FALSE))
	smoke_check(east_b && east_b != wb, "distant player at square 17 starts in a separate bubble")
	var/merges_before = A.merges
	var/datum/atlas_bubble/merged_b = A.ensure_bubble_for_square(14, 2, TRUE)
	smoke_check(A.merges > merges_before && A.bubble_for_logical_square(9, 2) == merged_b && A.bubble_for_logical_square(17, 2) == merged_b, "approaching bubbles merge off-screen into one shared Euclidean coordinate space")
	smoke_check(sparse_atlas_world_x(walker) == 9 * 8 + 3 && sparse_atlas_world_x(peer) == 17 * 8 + 5 && (peer.x - walker.x) == (17 * 8 + 5) - (9 * 8 + 3), "merged players have exact relative Euclidean tile distance on z ([peer.x - walker.x])")
	smoke_check(merged_b.slot_x2 > merged_b.slot_x1, "merged wide span occupies a multi-slot rectangle ([merged_b.slot_x1]..[merged_b.slot_x2])")

	// 3b. Multi-slot -> 1x1 micro-slot compaction when a dispersed party leaves only one active player square.
	qdel(peer)
	A.unpin_square(17, 2)
	A.unpin_square(14, 2)
	A.unpin_square(11, 2)
	var/comp_before = A.compactions
	A.maintain_virtual_bubbles()
	smoke_check(A.compactions > comp_before && merged_b.slot_x1 == merged_b.slot_x2 && merged_b.slot_y1 == merged_b.slot_y2 && sparse_atlas_world_x(walker) == 9 * 8 + 3, "dispersed multi-slot bubble compacts back into a 1x1 micro-slot and preserves walker coordinates")

	// 4. Unpin everything and shrink back to min_grid (8 x 8).
	qdel(walker)
	qdel(markers["SE"])
	qdel(markers["NW"])
	qdel(markers["NE"])
	if (A.square_to_bubble)
		for (var/skey in A.square_to_bubble.Copy())
			var/comma = findtext(skey, ",")
			A.unpin_square(text2num(copytext(skey, 1, comma)), text2num(copytext(skey, comma + 1)))
	smoke_check(A.prune_and_shrink(TRUE) && A.is_idle() && world.maxx == 8 && world.maxy == 8, "emptied virtual atlas frees all bubbles and shrinks world.maxx x world.maxy back to min_grid ([world.maxx]x[world.maxy])")
	sparse_atlas_ss().unregister_atlas(1)

	// 5. SPARSE_ATLAS_MODE_OVERLAY: 1:1 interest coalescing, idle env hibernation, and dormant cell background stride.
	world.maxx = 64
	world.maxy = 64
	H.atlas_mode = SPARSE_ATLAS_MODE_OVERLAY
	H.log_w = 64
	H.log_h = 64
	H.interests = null
	sparse_atlas_ss().step_once()
	var/datum/sparse_bubble_atlas/OA = sparse_atlas_for(1, FALSE)
	smoke_check(OA && OA.mode == SPARSE_ATLAS_MODE_OVERLAY && OA.is_idle(), "OVERLAY atlas auto-registers and reports idle with no interest points")
	var/datum/env_field_grid/OG = env_weather_ss().ensure_grid(1, 64, 64, 8)
	smoke_check(OG && env_weather_ss().step_once(2) == 0, "SSenv_weather hibernates (0 grids stepped) while OVERLAY atlas is idle")
	// Add two nearby points (coalesced into 1 bubble) and one far corner point (2nd bubble).
	H.interests = list(list(8, 8, 8), list(14, 10, 8), list(60, 60, 4))
	sparse_atlas_ss().step_once()
	smoke_check(!OA.is_idle() && OA.bubble_count() == 2, "nearby OVERLAY interest boxes coalesce while distant box stays separate (bubbles=[OA.bubble_count()])")
	smoke_check(OA.has_bubble_near(10, 9, 0) && !OA.has_bubble_near(36, 36, 0), "has_bubble_near distinguishes active settlements from empty wilderness")
	var/turf/active_t = locate(10, 9, 1)
	var/turf/dormant_t = locate(36, 36, 1)
	smoke_check(sparse_atlas_atom_active(active_t) && !sparse_atlas_atom_active(dormant_t), "sparse_atlas_atom_active distinguishes active bubble turfs from dormant wilderness")
	var/dormant_ticks = 0
	for (var/si in 0 to SPARSE_ATLAS_DORMANT_STRIDE - 1)
		if (sparse_atlas_should_tick_ambient(dormant_t, si, SPARSE_ATLAS_DORMANT_STRIDE))
			dormant_ticks++
	smoke_check(sparse_atlas_should_tick_ambient(active_t, 0, SPARSE_ATLAS_DORMANT_STRIDE) && dormant_ticks == 1, "sparse_atlas_should_tick_ambient runs every tick in active bubbles and 1-in-stride in dormant wilderness (got [dormant_ticks])")
	while (OG && !OG.survey_done)
		OG.survey_slice(256)
	smoke_check(env_weather_ss().step_once(2) == 1, "SSenv_weather resumes stepping immediately once an OVERLAY bubble becomes active")

	env_weather_ss().unregister_grid(1)
	sparse_atlas_ss().unregister_atlas(1)
	world.maxy = saved_maxy
	world.maxx = saved_maxx
	core_hooks_instance = prev_hooks

/obj/smoke_lazy_overlay

/datum/core_hooks/smoke_lazy_day
	var/tod_key = "Midday"
	var/visitors = 0
	var/list/lit_turfs = null

/datum/core_hooks/smoke_lazy_day/lazy_daylight_enabled(z = 1)
	return z == 1

/datum/core_hooks/smoke_lazy_day/lazy_daylight_state_key()
	return tod_key

/datum/core_hooks/smoke_lazy_day/lazy_daylight_active_visitors()
	return visitors

/datum/core_hooks/smoke_lazy_day/lazy_daylight_make_area_image(area/A)
	var/image/I = image('tests/smoke/smoke_tile.dmi', layer = 2)
	I.mouse_opacity = 0
	return I

/datum/core_hooks/smoke_lazy_day/lazy_daylight_update_area_image(area/A, image/I)
	I.color = (tod_key == "Night") ? "#101020" : "#ffffff"
	I.alpha = 255

/datum/core_hooks/smoke_lazy_day/lazy_daylight_light_turf(turf/T, datum/lazy_daylight/controller)
	if (!lit_turfs)
		lit_turfs = list()
	if (lit_turfs[T])
		return FALSE
	var/atom/movable/O = controller.take_overlay() || new /obj/smoke_lazy_overlay
	O.loc = T
	lit_turfs[T] = O
	return TRUE

/datum/core_hooks/smoke_lazy_day/lazy_daylight_unlight_turf(turf/T, datum/lazy_daylight/controller)
	if (!lit_turfs || !lit_turfs[T])
		return FALSE
	var/atom/movable/O = lit_turfs[T]
	lit_turfs -= T
	controller.park_overlay(O)
	return TRUE

/proc/smoke_test_lazy_daylight()
	var/prev_hooks = core_hooks_instance
	var/datum/core_hooks/smoke_lazy_day/H = new
	core_hooks_instance = H

	smoke_check(isnull(lazy_daylight_controller(FALSE)), "lazy_daylight_controller stays null until opted in")
	var/datum/lazy_daylight/LD = lazy_daylight_controller(TRUE)
	LD.min_pool = 2
	LD.per_visitor_pool = 4
	LD.max_pool = 10
	var/synced = LD.sync_world_areas()
	smoke_check(synced >= 1 && LD.manages_z(1) && !LD.manages_z(2), "lazy_daylight sync_world_areas lights dynamic areas on managed z-level 1 (synced=[synced])")
	smoke_check(!LD.follow_daylight(FALSE), "lazy_daylight skips redraw when state key is unchanged")
	H.tod_key = "Night"
	smoke_check(LD.follow_daylight(FALSE) && LD.daylight_redraws == 1, "lazy_daylight redraws area images when state key changes to Night")

	var/turf/T1 = locate(1, 1, 1)
	var/turf/T2 = locate(2, 1, 1)
	var/turf/T3 = locate(3, 1, 1)
	H.visitors = 1 // pool_cap = 2 + 4 = 6
	smoke_check(LD.pool_cap() == 6, "lazy_daylight pool_cap scales with active visitors (got [LD.pool_cap()])")
	smoke_check(LD.light_tile(T1) && LD.light_tile(T2) && LD.light_tile(T3) && LD.tiles_lit == 3, "lazy_daylight materializes overlays on demand for lit turfs")
	smoke_check(LD.unlight_tile(T1) && LD.unlight_tile(T2) && LD.unlight_tile(T3) && length(LD.spare_overlays) == 3, "extinguished turfs return overlays to population-scaled spare pool")
	smoke_check(LD.light_tile(T1) && LD.pool_hits == 1 && length(LD.spare_overlays) == 2, "next lit turf reuses pooled overlay without allocating")
	LD.unlight_tile(T1)
	// Coalesced unlight queue deduplicates multi-corner updates and cancels if re-lit before flush.
	LD.light_tile(T1)
	LD.light_tile(T2)
	smoke_check(LD.queue_unlight(T1) && LD.queue_unlight(T1) && LD.queue_unlight(T1) && LD.queue_unlight(T2) && LD.unlights_coalesced == 2 && length(LD.pending_unlights) == 2, "queue_unlight coalesces repeated corner unlight requests per turf")
	// Re-lighting T1 cancels its pending unlight; flush_unlights() reclaims only T2.
	LD.unlight_tile(T1)
	LD.queue_unlight(T1)
	LD.light_tile(T1)
	smoke_check(LD.flush_unlights() == 1 && H.lit_turfs[T1] && !H.lit_turfs[T2] && !length(LD.pending_unlights), "flush_unlights reclaims queued extinguished turfs once and spares re-lit turfs")
	LD.unlight_tile(T1)
	H.visitors = 0 // pool_cap drops to min_pool = 2 -> follow_daylight trims excess overlays
	H.tod_key = "Morning"
	LD.follow_daylight(FALSE)
	smoke_check(length(LD.spare_overlays) == 2 && LD.pool_trimmed >= 1, "lazy_daylight trims excess pooled overlays when visitor count drops")

	qdel(LD)
	smoke_check(isnull(lazy_daylight_controller(FALSE)), "destroying lazy_daylight clears singleton and detaches area images")
	core_hooks_instance = prev_hooks
