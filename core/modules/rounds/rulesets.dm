// Rulesets: how a round plays, kept apart from the map (where it plays). A map can host several
// rulesets and a ruleset can run on several maps.
//
//   /datum/ruleset/crew
//       id = "crew"
//       name = "Crew"
//       rules = list("antagonists", "shift_end")
//       settings = list("shuttle_vote_minutes" = 60)
//
//   /datum/ruleset/extended
//       id = "extended"
//       name = "Extended"
//       includes = list(/datum/ruleset/crew)
//       rules = list("-antagonists", "-shift_end")
//
//   round_rules().choose("extended")
//   round_rules().start(players)
//   if (round_rules().rule("antagonists")) ...
//   round_rules().setting("shuttle_vote_minutes", 90)
//
// Rules are traits on round_rules() (core/datums/traits.dm), so games can listen for
// COMSIG_TRAIT_GAINED(rule) when staff turn one on mid-round. Settings are plain values. A ruleset
// starts from the rules and settings of the rulesets it includes; "-name" drops an included rule.
// Rule and setting names belong to games: the core defines none.

/datum/ruleset
	// Unique id; a ruleset without one is abstract (a base for others).
	var/id = null
	var/name = null
	var/description = null
	// Ruleset types whose rules and settings this one starts from, in order.
	var/list/includes = null
	// Rule names this ruleset turns on; "-name" turns off one it included.
	var/list/rules = null
	// Setting name -> value; overrides the included rulesets' values.
	var/list/settings = null
	// Players needed to start; 0 = no limit.
	var/min_players = 0
	var/max_players = 0
	// Offered in round votes.
	var/votable = TRUE
	// Deciseconds between check_finished() calls while running.
	var/check_wait = 100

/// Why ruleset can't start here with players (for example the map doesn't suit it), or null.
/datum/core_hooks/proc/ruleset_refusal(datum/ruleset/ruleset, players)
	return null

/// Why this ruleset can't start with players (a count or a list), or null when it can.
/datum/ruleset/proc/refusal(players)
	var/count = islist(players) ? length(players) : (isnum(players) ? players : 0)
	if (min_players && count < min_players)
		return "[name] needs at least [min_players] players."
	if (max_players && count > max_players)
		return "[name] allows at most [max_players] players."
	return core_hooks().ruleset_refusal(src, players)

/// Prepares the round (roles, teams, objectives). Returns a refusal text to call the start off.
/datum/ruleset/proc/setup(players)
	return null

/// Called once the round is running.
/datum/ruleset/proc/started()
	return

/// A reason when the round is over (a team won, the shuttle left), else null. Called every check_wait.
/datum/ruleset/proc/check_finished()
	return null

/// Called once when the round finishes.
/datum/ruleset/proc/finished(reason)
	return

/// Lines for the round-end report.
/datum/ruleset/proc/report(reason)
	return reason ? list("[name]: [reason]") : list("[name]")

/// The rule names this ruleset turns on, after its includes.
/datum/ruleset/proc/resolved_rules(list/seen = null)
	if (!seen)
		seen = list()
	if (type in seen)
		return list()
	seen += type
	var/list/out = list()
	for (var/path in includes)
		var/datum/ruleset/other = round_rules().find(path)
		if (other)
			out |= other.resolved_rules(seen)
	for (var/rule in rules)
		if (copytext(rule, 1, 2) == "-")
			out -= copytext(rule, 2)
		else
			out |= rule
	return out

/// Setting name -> value for this ruleset, after its includes.
/datum/ruleset/proc/resolved_settings(list/seen = null)
	if (!seen)
		seen = list()
	if (type in seen)
		return list()
	seen += type
	var/list/out = list()
	for (var/path in includes)
		var/datum/ruleset/other = round_rules().find(path)
		if (other)
			var/list/theirs = other.resolved_settings(seen)
			for (var/key in theirs)
				out[key] = theirs[key]
	for (var/key in settings)
		out[key] = settings[key]
	return out

// The round's rules service. A game may subtype it and set round_rules_type before world start-up.

#ifndef ROUND_NOT_STARTED
#define ROUND_NOT_STARTED "not started"
#define ROUND_SETTING_UP "setting up"
#define ROUND_RUNNING "running"
#define ROUND_FINISHED "finished"
#define COMSIG_ROUND_STARTED "round_started"
#define COMSIG_ROUND_FINISHED "round_finished"
#define RULE_SOURCE_RULESET "ruleset"
#define RULE_SOURCE_STAFF "staff"
#endif

var/global/round_rules_type = /datum/round_rules
var/global/datum/round_rules/round_rules_instance = null
#ifdef CORE_HAS_SCHEDULER
var/global/datum/subsystem/round_rules/SSround_rules
#endif

/// The round's rules, made on first use.
/proc/round_rules()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/round_rules // checked by DreamChecker; nothing at compile time
#endif
	if (!round_rules_instance)
		round_rules_instance = new round_rules_type
	return round_rules_instance

/datum/round_rules
	var/state = ROUND_NOT_STARTED
	var/datum/ruleset/current = null
	var/started_at = 0
	var/finished_reason = null
	var/next_check = 0
	// Setting name -> value for this round (the ruleset's, then staff changes).
	var/list/values = null
#ifndef CORE_HAS_TRAITS
	// Fallback rule name -> source list when core/datums/traits.dm is not included.
	var/list/active_rules = null
#endif
	// id -> ruleset, made on first use.
	var/list/by_id = null
	var/list/by_type = null

/datum/round_rules/proc/build()
	by_id = list()
	by_type = list()
	for (var/path in typesof(/datum/ruleset))
		var/datum/ruleset/R = new path
		by_type[path] = R
		if (R.id)
			by_id[R.id] = R

/// The ruleset with id or type key, or null.
/datum/round_rules/proc/find(key)
	if (!by_id)
		build()
	if (istype(key, /datum/ruleset))
		return key
	if (ispath(key))
		return by_type[key]
	return by_id["[key]"]

/// Every ruleset with an id.
/datum/round_rules/proc/rulesets()
	if (!by_id)
		build()
	var/list/out = list()
	for (var/id in by_id)
		out += by_id[id]
	return out

/// Ids of the rulesets a vote may offer for players.
/datum/round_rules/proc/options(players)
	var/list/out = list()
	for (var/datum/ruleset/R in rulesets())
		if (R.votable && !R.refusal(players))
			out += R.id
	return out

/// Picks the ruleset for the next round. Returns a refusal text, or null.
/datum/round_rules/proc/choose(key)
	if (state != ROUND_NOT_STARTED)
		return "The round has already started."
	var/datum/ruleset/R = find(key)
	if (!R || !R.id)
		return "There is no ruleset called [key]."
#ifdef CORE_HAS_TRAITS
	if (current)
		_remove_traits_from(RULE_SOURCE_RULESET)
	current = R
	for (var/rule in R.resolved_rules())
		_add_trait(rule, RULE_SOURCE_RULESET)
#else
	if (current && active_rules)
		for (var/rule_name in active_rules.Copy())
			var/list/sources = active_rules[rule_name]
			if (islist(sources))
				sources -= RULE_SOURCE_RULESET
				if (!sources.len)
					active_rules -= rule_name
			else if (sources == RULE_SOURCE_RULESET)
				active_rules -= rule_name
	current = R
	for (var/rule in R.resolved_rules())
		if (!active_rules)
			active_rules = list()
		var/list/sources = active_rules[rule]
		if (!islist(sources))
			sources = list()
			active_rules[rule] = sources
		sources |= RULE_SOURCE_RULESET
#endif
	values = R.resolved_settings()
	return null

/// Why no round can start right now, whatever the ruleset, or null.
/datum/round_rules/proc/not_now()
	if (state != ROUND_NOT_STARTED)
		return "The round has already started."
	if (!current)
		return "No ruleset was chosen."
	if (core_hooks().load_in_progress())
		return "The world is still loading."
	if (core_hooks().save_in_progress())
		return "The world is being saved."
	return null

/// Starts the round with players (a count or a list). force skips the ruleset's and the game's own checks (too
/// few players, say), for staff who start it anyway. Returns a refusal text, or null.
/datum/round_rules/proc/start(players, force = FALSE)
	var/refused = not_now()
	if (refused)
		return refused
	if (!force)
		refused = current.refusal(players)
		if (refused)
			return refused
		// The checks may sleep; another start, a load or a save may have begun meanwhile.
		refused = not_now()
		if (refused)
			return refused
	state = ROUND_SETTING_UP
	refused = current.setup(players)
	if (refused)
		state = ROUND_NOT_STARTED
		return refused
	state = ROUND_RUNNING
	started_at = world.time
	next_check = world.time + current.check_wait
#ifdef CORE_HAS_SCHEDULER
	if (SSround_rules && !QDELETED(SSround_rules))
		SSround_rules.wake(current.check_wait)
	else if (scheduler_instance && scheduler_instance.subsystems)
		var/datum/subsystem/round_rules/found = scheduler_instance.get(/datum/subsystem/round_rules)
		if (found && !QDELETED(found))
			SSround_rules = found
			SSround_rules.wake(current.check_wait)
#endif
	core_hooks().log_core("Round started: [current.name] ([current.id]).")
	current.started()
#ifdef SEND_SIGNAL
	SEND_SIGNAL(src, COMSIG_ROUND_STARTED, current)
#endif
	return null

/// Asks the ruleset whether the round is over, once every check_wait. The Round rules subsystem calls it.
/datum/round_rules/proc/check()
	if (state != ROUND_RUNNING || world.time < next_check)
		return
	// The world is not itself during a load or a save: a team may look dead because nobody is in yet.
	if (core_hooks().load_in_progress() || core_hooks().save_in_progress())
		return
	next_check = world.time + current.check_wait
	var/reason = current.check_finished()
	if (reason)
		finish(reason)

/// Finishes the running round. Returns FALSE when no round is running.
/datum/round_rules/proc/finish(reason)
	if (state != ROUND_RUNNING)
		return FALSE
	state = ROUND_FINISHED
	finished_reason = reason
	core_hooks().log_core("Round finished: [current.name][reason ? " - [reason]" : ""].")
	current.finished(reason)
#ifdef SEND_SIGNAL
	SEND_SIGNAL(src, COMSIG_ROUND_FINISHED, current, reason)
#endif
	return TRUE

/// Clears the round so another can be chosen (for worlds that run rounds without rebooting).
/datum/round_rules/proc/reset()
#ifdef CORE_HAS_TRAITS
	_remove_traits_from(RULE_SOURCE_RULESET)
	_remove_traits_from(RULE_SOURCE_STAFF)
#else
	active_rules = null
#endif
	state = ROUND_NOT_STARTED
	current = null
	started_at = 0
	finished_reason = null
	values = null

/// TRUE when rule is on this round.
/datum/round_rules/proc/rule(name)
#ifdef CORE_HAS_TRAITS
	return HAS_TRAIT(src, name) ? TRUE : FALSE
#else
	return active_rules && active_rules[name] ? TRUE : FALSE
#endif

/// Staff turn a rule on or off for this round. Turning off also drops the ruleset's source.
/datum/round_rules/proc/set_rule(name, on)
#ifdef CORE_HAS_TRAITS
	if (on)
		ADD_TRAIT(src, name, RULE_SOURCE_STAFF)
	else
		REMOVE_TRAIT(src, name, RULE_SOURCE_STAFF)
		REMOVE_TRAIT(src, name, RULE_SOURCE_RULESET)
#else
	if (on)
		if (!active_rules)
			active_rules = list()
		var/list/sources = active_rules[name]
		if (!islist(sources))
			sources = list()
			active_rules[name] = sources
		sources |= RULE_SOURCE_STAFF
	else if (active_rules)
		active_rules -= name
#endif

/// A setting for this round, or fallback when the ruleset doesn't set it.
/datum/round_rules/proc/setting(name, fallback = null)
	if (values && (name in values))
		return values[name]
	return fallback

/// Staff change a setting for this round.
/datum/round_rules/proc/set_setting(name, value)
	if (!values)
		values = list()
	values[name] = value

/// Deciseconds the round has run, or 0.
/datum/round_rules/proc/elapsed()
	return (state == ROUND_RUNNING || state == ROUND_FINISHED) && started_at ? world.time - started_at : 0

/// One line for staff panels and status pages.
/datum/round_rules/proc/status_text()
	if (!current)
		return "No ruleset chosen"
	var/text = "[current.name]: [state]"
	if (state == ROUND_RUNNING)
		text += " for [round(elapsed() / 600)] min"
	else if (state == ROUND_FINISHED && finished_reason)
		text += " ([finished_reason])"
	return text

/// The round-end report lines.
/datum/round_rules/proc/report()
	return current ? current.report(finished_reason) : list()

#ifdef CORE_HAS_SCHEDULER
/datum/subsystem/round_rules
	name = "Round rules"
	wait = 10
	flags = SS_NO_INIT

/datum/subsystem/round_rules/New()
	..()
	SSround_rules = src
	next_fire = SS_IDLE_NEXT_FIRE

/datum/subsystem/round_rules/on_scheduler_ready()
	SSround_rules = src
	sync_next_fire()

/datum/subsystem/round_rules/schedule_next_fire()
	sync_next_fire()

/datum/subsystem/round_rules/proc/sync_next_fire()
	if (round_rules_instance && round_rules_instance.state == ROUND_RUNNING && round_rules_instance.current)
		next_fire = max(world.time + world.tick_lag, round_rules_instance.next_check)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/datum/subsystem/round_rules/fire(resumed)
	if (round_rules_instance)
		round_rules_instance.check()
#endif
