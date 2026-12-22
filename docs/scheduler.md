# Subsystem scheduler

Runs every subsystem's periodic work inside a share of each tick. It is modelled on tg's master controller but written for the core.

```dm
/datum/subsystem/weather
	name = "Weather"
	wait = 50 // deciseconds between fires
	priority = 40 // higher fires first within a tick
	init_order = 10 // higher initializes first
	var/list/queue = null

/datum/subsystem/weather/Initialize()
	queue = list()
	return SS_INIT_SUCCESS

/datum/subsystem/weather/fire(resumed)
	while (length(queue))
		var/datum/front = queue[1]
		queue.Cut(1, 2)
		front.process_weather()
		if (MC_TICK_CHECK)
			return // fire(TRUE) carries on next tick
```

The game starts the scheduler once its world is ready: `scheduler().start()`.

## Rules

- Every subtype of `/datum/subsystem` that has a `name` is made at start-up. A type without a name is abstract.
- `Initialize()` runs once, highest `init_order` first, before anything fires. It returns one of these:
  - `SS_INIT_SUCCESS`;
  - `SS_INIT_NO_NEED`;
  - `SS_INIT_FAILURE`, which means the subsystem never fires and staff are told.
- Each tick, the order is:
  1. subsystems that paused last tick resume first;
  2. then due subsystems run, highest `priority` first;
  3. `SS_BACKGROUND` subsystems run last.

- The scheduler fills a tick up to `scheduler_tick_limit` (70% by default), or less while sending the map is expensive
  (`95 - world.map_cpu`, at least 40%). When the tick is already busy as it wakes, it still gets
  `scheduler_minimum_share` (10%), so nothing starves on a server that is always busy.
- Each subsystem gets a share of that by its `priority`: a long job can't keep the others from running. Time the others
  leave goes to those that spent their share, still in the same tick.
- `wait` counts from the start of one round of work to the start of the next, pauses included. A `wait` of 0 fires every
  tick.
- `fire()` never sleeps. For long work, check `MC_TICK_CHECK`, which pauses the subsystem when its share is spent. One that
  sleeps anyway is logged and holds up nobody else; it fires again once it has returned. Staff are told when it takes
  longer than a minute.
- If a `fire()` throws an error, it goes to `core_hooks().caught_error()`. After `failure_limit` failures in a row (3; 0 =
  no limit) the subsystem stops and staff are told; the others keep running.
- A second loop looks every ten seconds whether the scheduler still counts ticks, and restarts its loop if not.
  `stop()` and `start()` can be used at any time: subsystems initialize only once, and an earlier loop ends.
- Flags:

  | Flag | Effect |
  | --- | --- |
  | `SS_NO_INIT` | No `Initialize()` call. |
  | `SS_NO_FIRE` | No `fire()` calls. |
  | `SS_BACKGROUND` | Runs after all other due subsystems. |
  | `SS_KEEP_TIMING` | The next fire is scheduled from the last planned time, not the last actual one. |

- A game turns a subsystem off with `can_fire = FALSE`.
- `scheduler().report()` gives one line per subsystem for staff panels.
- `CHECK_TICK` is for code that may sleep, such as start-up loops: once the share is spent it waits for a tick with time
  left, up to seven ticks.

## Callbacks and timers

```dm
var/datum/callback/C = CALLBACK(src, PROC_REF(open), TRUE)
C.Invoke()        // src.open(TRUE)
C.Invoke("extra") // src.open(TRUE, "extra")

var/id = addtimer(CALLBACK(src, PROC_REF(close)), 50) // in 5 seconds
timeleft(id) // deciseconds left, or null
deltimer(id)
```

- Timers fire from the Timers subsystem, so nothing fires until `scheduler().start()`.
- Destroying a callback's target drops its timers at once, so a long timer never keeps a destroyed thing in memory.
- A wait is rounded up to whole ticks and is one tick at least, also for a loop or a timer that starts itself again.
- A callback that fails is logged through `core_hooks().caught_error()`; the other timers go on.
- Flags:

  | Flag | Effect |
  | --- | --- |
  | `TIMER_UNIQUE` | While one timer for the same target, proc and arguments is waiting, a second is refused and returns the first one's id. The wait makes no difference. |
  | `TIMER_UNIQUE` with `TIMER_OVERRIDE` | The new timer replaces the waiting one. |
  | `TIMER_LOOP` | Fires every wait until `deltimer()`. |

- Every timer returns an id. `TIMER_STOPPABLE` and `TIMER_NO_HASH_WAIT` are accepted so ported code compiles. There are
  no client-time timers.

## Differences from tg

- Timers live in one queue ordered by fire time, with no buckets. That is plenty for core-sized loads; a game that needs tg's bucket wheel can replace the subsystem.
- One flat queue per tick. There are no runlevels and no tick-drift compensation.
- Subsystems are found by type with `scheduler().get(path)`, not through globals named `SSfoo`.
- A failing subsystem is stopped and reported; when the scheduler's loop dies, it restarts with the same subsystems.
