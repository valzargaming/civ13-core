# Tech levels

The tech level service answers "has this group reached that level?" and "does it know that tech?" by name, so game
code never compares era numbers.

```dm
/datum/tech_level/iron
	id = "iron"
	name = "Iron Age"
	order = 20
	techs = list("smelting")

/datum/tech_level/steam
	id = "steam"
	name = "Steam Age"
	order = 50
	techs = list("boilers")
```

```dm
tech_levels().reached(user, "iron")            // the user's scope is at Iron or further
tech_levels().knows(user, "smelting")          // from its level or unlocked early
tech_levels().unlock("land:north", "printing", "books")
tech_levels().set_level("land:north", "steam") // sends COMSIG_TECH_LEVEL_CHANGED on the scope
tech_levels().raise_level("land:north", "iron") // FALSE: it is past Iron, and this never moves a scope back
tech_levels().compare("iron", "steam")         // -1
```

## Rules

- Levels sort by `order`. A level without an `id` is abstract.
- A scope is any group that progresses on its own: the whole world, a land, a faction or a team.
  `core_hooks().tech_scope_of(thing)` gives a thing's scope key ("world" by default). Text passed in place of a thing
  is used as the key.
- A new scope starts at `core_hooks().tech_start_level(key)`, or at the lowest level when that returns null.
- A scope knows the techs of its level and of every level below it. It can also know single techs early: those are
  traits on the scope, each with its sources (`unlock(thing, tech, source)`, `forget(thing, tech, source)`), so a
  tech stays known while any source still gives it.
- `scope(thing).save_data()` and `load_data(data)` give the game a plain list to store with its own saves.
- Level and tech names belong to games. The core defines none.
