// The subsystem scheduler (core/controllers/scheduler.dm).

#define CORE_HAS_SCHEDULER 1

// Subsystem flags.
#define SS_NO_INIT (1<<0) // Initialize() is never called
#define SS_NO_FIRE (1<<1) // fire() is never called
#define SS_BACKGROUND (1<<2) // runs after every other due subsystem, only with tick time to spare
#define SS_KEEP_TIMING (1<<3) // the next fire is a wait after the last planned one, not after the last real one

// Subsystem states.
#define SS_IDLE 0
#define SS_RUNNING 1
#define SS_PAUSING 2 // fire() called pause() and returns now
#define SS_PAUSED 3 // resumes first next tick
#define SS_SLEEPING 4 // fire() slept, which it never should; not fired again until it returns

// Initialize() results.
#define SS_INIT_SUCCESS 1
#define SS_INIT_FAILURE 2
#define SS_INIT_NO_NEED 3

/// Far-future next_fire sentinel for event-driven subsystems that sleep at zero scheduler cost while idle.
#define SS_IDLE_NEXT_FIRE 1e30

/// In a subsystem's fire(): TRUE (after pausing it) once its share of this tick is spent. Use `if (MC_TICK_CHECK) return`.
#define MC_TICK_CHECK (world.tick_usage > scheduler_share_limit ? share_spent() : FALSE)
/// Anywhere that may sleep: waits for a tick with time left once this tick's share is spent.
#define CHECK_TICK if (world.tick_usage > (scheduler_instance?.initialized ? scheduler_tick_limit : scheduler_init_tick_limit)) { wait_for_tick(); }

// addtimer() flags (core/controllers/subsystems/timer.dm).
#define TIMER_UNIQUE (1<<0) // a second timer for the same callback (target, proc and arguments) is refused while the first waits
#define TIMER_OVERRIDE (1<<1) // with TIMER_UNIQUE: the new timer replaces the waiting one
#define TIMER_LOOP (1<<2) // fires every wait until deltimer()
#define TIMER_STOPPABLE (1<<3) // kept for ported code: every timer returns an id
#define TIMER_NO_HASH_WAIT 0 // kept for ported code: the wait never tells two unique timers apart
