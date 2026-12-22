# Rounds and rulesets

A ruleset says how a round plays: which rules are on, its settings, how it starts and how it ends. It is kept apart
from the map, which says where the round plays, so one map can host several rulesets and one ruleset several maps.

```dm
/datum/ruleset/crew
	id = "crew"
	name = "Crew"
	min_players = 4
	rules = list("antagonists", "shift_end")
	settings = list("shuttle_vote_minutes" = 60)

/datum/ruleset/crew/setup(players)
	// pick antagonists, make teams; return a text to call the start off
	return null

/datum/ruleset/crew/check_finished()
	return shuttle_left ? "The shuttle left." : null

/datum/ruleset/extended
	id = "extended"
	name = "Extended"
	includes = list(/datum/ruleset/crew)
	rules = list("-antagonists", "-shift_end")
```

```dm
round_rules().options(players)        // ids a vote may offer
round_rules().choose("extended")      // refusal text or null
round_rules().start(players)          // refusal text or null
round_rules().start(players, TRUE)    // staff start it anyway: no player count or map check
round_rules().rule("antagonists")     // FALSE
round_rules().setting("shuttle_vote_minutes", 90)
round_rules().finish("Staff ended the round.")
round_rules().report()                // round-end lines
```

## Rules

- A ruleset with no `id` is abstract.
- `includes` lists rulesets to start from, in order. Their rules are joined, and "-name" drops one. Their settings
  are copied, and the ruleset's own settings override them.
- Rules are traits on `round_rules()`, so a game can listen for `COMSIG_TRAIT_GAINED(rule)`. Staff change them
  with `set_rule(name, on)` and settings with `set_setting(name, value)`.
- `start()` checks `min_players`, `max_players` and the game's `core_hooks().ruleset_refusal(ruleset, players)`
  (for example a map that doesn't suit the ruleset). Then it runs `setup()`, and then `started()`.
  `COMSIG_ROUND_STARTED` is sent on `round_rules()`.
- While `core_hooks().load_in_progress()` or `save_in_progress()` is TRUE, no round starts (not even a forced one) and
  a running one is not checked for its end.
- The Round rules subsystem calls `check_finished()` every `check_wait` deciseconds. A reason ends the round:
  `finished(reason)` runs, then `COMSIG_ROUND_FINISHED`.
- `reset()` clears the round, for worlds that run another round without rebooting. Persistent worlds that never
  end a round simply return null from `check_finished()`.
- Rule and setting names belong to games. The core defines none.
