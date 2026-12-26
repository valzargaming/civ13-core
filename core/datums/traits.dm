// Traits: named facts about a datum ("no breathing", "magnetic boots on") given by sources, so
// several things can give one trait and it only goes when the last of them takes it back.
//
//   ADD_TRAIT(mob, "no_slip", REF(boots))
//   if (HAS_TRAIT(mob, "no_slip")) ...
//   REMOVE_TRAIT(mob, "no_slip", REF(boots))
//
// The first source sends COMSIG_TRAIT_GAINED(trait), the last one gone COMSIG_TRAIT_LOST(trait).
// Trait names are a game's own; the core defines none. Modelled on tg's traits; the storage is
// one lazy list per datum.

#define CORE_HAS_TRAITS 1

/datum
	// trait -> list of sources.
	var/tmp/list/_traits = null

/datum/proc/_add_trait(trait, source)
	if (isnull(trait) || isnull(source))
		return
	LAZYINITLIST(_traits)
	var/list/sources = _traits[trait]
	if (!sources)
		_traits[trait] = list(source)
		SEND_SIGNAL(src, COMSIG_TRAIT_GAINED(trait), trait)
		return
	sources |= source

/datum/proc/_remove_trait(trait, source)
	var/list/sources = _traits ? _traits[trait] : null
	if (!sources || !(source in sources))
		return
	sources -= source
	if (sources.len)
		return
	_traits -= trait
	if (!_traits.len)
		_traits = null
	SEND_SIGNAL(src, COMSIG_TRAIT_LOST(trait), trait)

/datum/proc/_remove_traits_from(source)
	if (!_traits)
		return
	for (var/trait in _traits.Copy())
		_remove_trait(trait, source)

/// The sources giving src trait (a copy), empty when it has none.
/datum/proc/trait_sources(trait)
	var/list/sources = _traits ? _traits[trait] : null
	return sources ? sources.Copy() : list()
