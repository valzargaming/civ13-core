# Signals and components

The core's composition layer. The names follow tg (`RegisterSignal`, `SEND_SIGNAL`, `AddComponent`, `GetComponent`), so code ported from tg needs few edits, but the implementation belongs to the core and can change where that helps.

## Signals

```dm
/datum/alarm/proc/watch(datum/door/D)
	RegisterSignal(D, COMSIG_DOOR_OPENED, PROC_REF(on_opened))

/datum/alarm/proc/on_opened(datum/door/source, mob/opener)
	SIGNAL_HANDLER
	ring()

// in the door:
SEND_SIGNAL(src, COMSIG_DOOR_OPENED, opener)
```

- A handler gets the sender first, then the signal's arguments.
- `SEND_SIGNAL` returns every handler's result OR'd together, so handlers can return flags the sender checks.
- One handler per listener, target and signal. Registering again logs a warning unless `override` is set.
- Handlers never sleep. `SIGNAL_HANDLER` makes DreamChecker check that.
- A handler that fails goes to `core_hooks().caught_error()`; the sender and the other handlers go on.
- `qdel()` sends `COMSIG_QDELETING` before `Destroy()` and `COMSIG_QDELETED` after it, then drops every registration to and from the datum.
- A game names its signals with its own prefix. The core only defines `COMSIG_QDELETING`, `COMSIG_QDELETED`, `COMSIG_COMPONENT_ADDED` and `COMSIG_COMPONENT_REMOVING`.

## Components

```dm
/datum/component/burning
	var/heat = 0

/datum/component/burning/Initialize(start_heat)
	if (!isatom(parent))
		return COMPONENT_INCOMPATIBLE
	heat = start_heat

/datum/component/burning/RegisterWithParent()
	RegisterSignal(parent, COMSIG_WATER_SPLASHED, PROC_REF(on_splashed))

/datum/component/burning/UnregisterFromParent()
	UnregisterSignal(parent, COMSIG_WATER_SPLASHED)

thing.AddComponent(/datum/component/burning, 40)
```

- `AddComponent(type, args...)` passes the arguments straight to `Initialize()`. It returns the component, or null if the component refused.
- `dupe_mode` decides what happens when the parent already has one:

  | Mode | Result |
  | --- | --- |
  | `COMPONENT_DUPE_HIGHLANDER` (default) | The new component replaces the old one, after `InheritComponent(old, FALSE)`. |
  | `COMPONENT_DUPE_ALLOWED` | Both are kept. |
  | `COMPONENT_DUPE_UNIQUE` | The old one stays. |
  | `COMPONENT_DUPE_UNIQUE_PASSARGS` | The old one stays and gets `InheritComponent(null, TRUE, args...)`. |

- `qdel(component)` detaches it. Destroying the parent destroys all its components.

## Differences from tg

- Components are filed under their `dupe_key`, which is their own type unless set. `GetComponent` is one lookup and never walks parent types; give related components the same `dupe_key` when one should stand in for another.
- `AddComponent` takes plain arguments, with no wrapper list.
- There are no signal sources yet. They will be added when a game needs them.

## Elements

An element is one shared datum that gives the same behaviour to many targets. Use one when the behaviour keeps no
state per target; a component costs one datum per target.

```dm
/datum/element/slippery
	bespoke = TRUE

/datum/element/slippery/Attach(datum/target, strength)
	. = ..()
	RegisterSignal(target, COMSIG_MOVABLE_CROSSED, PROC_REF(on_crossed)) // a signal the game defines

thing.AddElement(/datum/element/slippery, 4)
thing.RemoveElement(/datum/element/slippery, 4)
```

- A plain element has one instance and ignores later arguments. A `bespoke` element has one instance per set of
  arguments, so its arguments are part of its key.
- `Attach()` returns `ELEMENT_INCOMPATIBLE` to refuse a target; `AddElement` then returns null.
- A destroyed target is detached on its own (the base `Attach()` listens for `COMSIG_QDELETING`, so call `..()`).

## Traits

A trait is a named flag on any datum, given by one or more sources. It stays while any source still gives it.

```dm
ADD_TRAIT(mob, "magnetic", "belt")
ADD_TRAIT(mob, "magnetic", REF(boots))
HAS_TRAIT(mob, "magnetic")                 // TRUE
REMOVE_TRAIT(mob, "magnetic", "belt")      // still magnetic from the boots
REMOVE_TRAITS_FROM(mob, REF(boots))        // gone
```

- A source is a text or a datum's `REF()`; `trait_sources(trait)` lists them.
- `COMSIG_TRAIT_GAINED(trait)` is sent when the first source gives a trait and `COMSIG_TRAIT_LOST(trait)` when the
  last one takes it away, so listeners never see the same change twice.
- Trait names belong to games. The core defines none.
