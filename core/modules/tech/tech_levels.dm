// Tech levels: what a world, land, faction or other group has reached, asked by name instead of
// by era numbers spread through the code.
//
//   /datum/tech_level/iron
//       id = "iron"
//       name = "Iron Age"
//       order = 20
//       techs = list("smelting")
//
//   if (tech_levels().reached(user, "iron")) ...
//   if (tech_levels().knows(user, "printing")) ...
//   tech_levels().unlock("land:north", "printing", "books")
//
// A game declares its levels as /datum/tech_level subtypes, ordered by `order`. A scope is any
// group that progresses on its own: the game maps a thing to its scope key with
// core_hooks().tech_scope_of(thing) ("world" by default). Each scope has one level and may know
// single techs early (traits from sources, core/datums/traits.dm); a level also brings the techs of
// every level at or below it. Level and tech names belong to games: the core defines none.

/datum/tech_level
	// Unique id; a level without one is abstract.
	var/id = null
	var/name = null
	var/description = null
	// Higher is further along. Levels sort by it.
	var/order = 0
	// Techs every scope at or past this level knows.
	var/list/techs = null

/datum/tech_scope
	var/key = null
	var/level_id = null

/// Data to save for this scope: list("level" = id, "techs" = list(tech = list(sources))).
/datum/tech_scope/proc/save_data()
	var/list/known = list()
	for (var/tech in _traits)
		known[tech] = trait_sources(tech)
	return list("level" = level_id, "techs" = known)

/// Restores save_data() output. Unknown level ids are kept out.
/datum/tech_scope/proc/load_data(list/data)
	if (!islist(data))
		return
	var/datum/tech_level/L = tech_levels().level(data["level"])
	if (L)
		level_id = L.id
	var/list/known = data["techs"]
	if (islist(known))
		for (var/tech in known)
			var/list/sources = known[tech]
			for (var/source in (islist(sources) ? sources : list("saved")))
				_add_trait(tech, source)

var/global/tech_levels_type = /datum/tech_levels
var/global/datum/tech_levels/tech_levels_instance = null

/// The tech level service, made on first use.
/proc/tech_levels()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/tech_levels // checked by DreamChecker; nothing at compile time
#endif
	if (!tech_levels_instance)
		tech_levels_instance = new tech_levels_type
	return tech_levels_instance

/datum/tech_levels
	// Ordered levels and id -> level, made on first use.
	var/list/ordered = null
	var/list/by_id = null
	// Scope key -> /datum/tech_scope, made on first use.
	var/list/scopes = null

/datum/tech_levels/proc/build()
	ordered = list()
	by_id = list()
	for (var/path in typesof(/datum/tech_level) - /datum/tech_level)
		var/datum/tech_level/L = new path
		if (!L.id)
			continue
		by_id[L.id] = L
		var/at = ordered.len + 1
		for (var/i in 1 to ordered.len)
			var/datum/tech_level/other = ordered[i]
			if (L.order < other.order)
				at = i
				break
		ordered.Insert(at, L)

/// Every level, lowest first.
/datum/tech_levels/proc/levels()
	if (!ordered)
		build()
	return ordered.Copy()

/// The level with id (or the level itself), or null.
/datum/tech_levels/proc/level(id)
	if (!by_id)
		build()
	if (istype(id, /datum/tech_level))
		return id
	return isnull(id) ? null : by_id["[id]"]

/// The lowest level, or null when the game declares none.
/datum/tech_levels/proc/lowest()
	if (!ordered)
		build()
	return length(ordered) ? ordered[1] : null

/// The scope key of a thing, or the key itself when given text.
/datum/tech_levels/proc/scope_key(thing)
	if (istext(thing))
		return thing
	return core_hooks().tech_scope_of(thing) || "world"

/// The scope for a thing or key, made on first use at the game's starting level.
/datum/tech_levels/proc/scope(thing)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/tech_scope
#endif
	var/key = scope_key(thing)
	if (!scopes)
		scopes = list()
	var/datum/tech_scope/S = scopes[key]
	if (!S)
		S = new
		S.key = key
		var/datum/tech_level/start = level(core_hooks().tech_start_level(key)) || lowest()
		S.level_id = start ? start.id : null
		scopes[key] = S
	return S

/// The level a thing or scope key has reached, or null.
/datum/tech_levels/proc/level_of(thing)
	var/datum/tech_scope/S = scope(thing)
	return level(S.level_id)

/// Sets a scope's level. Returns FALSE for an unknown level.
/datum/tech_levels/proc/set_level(thing, id)
	var/datum/tech_level/L = level(id)
	if (!L)
		return FALSE
	var/datum/tech_scope/S = scope(thing)
	var/old = S.level_id
	if (old == L.id)
		return TRUE
	S.level_id = L.id
	SEND_SIGNAL(S, COMSIG_TECH_LEVEL_CHANGED, old, L.id)
	return TRUE

/// Moves a scope up to level id, never back: for floors, and for scopes that follow another one that may be
/// behind them. Returns TRUE when it moved.
/datum/tech_levels/proc/raise_level(thing, id)
	return level(id) && !reached(thing, id) ? set_level(thing, id) : FALSE

/// TRUE when a thing or scope key has reached level id (or further).
/datum/tech_levels/proc/reached(thing, id)
	var/datum/tech_level/need = level(id)
	var/datum/tech_level/have = level_of(thing)
	if (!need || !have)
		return FALSE
	return have.order >= need.order

/// -1, 0 or 1 as level a is below, at or above level b; null when either is unknown.
/datum/tech_levels/proc/compare(a, b)
	var/datum/tech_level/A = level(a)
	var/datum/tech_level/B = level(b)
	if (!A || !B)
		return null
	return A.order < B.order ? -1 : (A.order > B.order ? 1 : 0)

/// TRUE when a thing or scope key knows tech, from its level or unlocked on its own.
/datum/tech_levels/proc/knows(thing, tech)
	var/datum/tech_scope/S = scope(thing)
	if (HAS_TRAIT(S, tech))
		return TRUE
	var/datum/tech_level/have = level(S.level_id)
	if (!have)
		return FALSE
	for (var/datum/tech_level/L in ordered)
		if (L.order > have.order)
			break
		if (tech in L.techs)
			return TRUE
	return FALSE

/// A scope learns tech from source (a text or a datum's REF()).
/datum/tech_levels/proc/unlock(thing, tech, source = "unlocked")
	ADD_TRAIT(scope(thing), tech, source)

/// A scope forgets tech from source; it stays known while another source or its level gives it.
/datum/tech_levels/proc/forget(thing, tech, source = "unlocked")
	REMOVE_TRAIT(scope(thing), tech, source)
