// Signals and components (core/datums/signals.dm, core/datums/components.dm).
// The names follow tg's, so code ported from tg needs few edits; the implementation is the core's own.

/// Sends signal sigtype from target to everything registered for it. Returns the listeners' results OR'd together.
#define SEND_SIGNAL(target, sigtype, arguments...) ( !target._signal_listeners || !target._signal_listeners[sigtype] ? 0 : target._send_signal(sigtype, list(target, ##arguments)) )

// Checked by DreamChecker (SpacemanDMM); nothing at compile time otherwise.
#ifdef SPACEMAN_DMM
#define SHOULD_NOT_SLEEP(X) set SpacemanDMM_should_not_sleep = X
#else
#define SHOULD_NOT_SLEEP(X)
#endif

/// Every proc passed to RegisterSignal must have this: a signal handler never sleeps.
#define SIGNAL_HANDLER SHOULD_NOT_SLEEP(TRUE)

// Core signals. A game names its own with its own prefix.
#define COMSIG_QDELETING "qdeleting" // (force): sent by qdel() before Destroy()
#define COMSIG_QDELETED "qdeleted" // (force): sent by qdel() after Destroy(), unless that asked to live
#define COMSIG_COMPONENT_ADDED "component_added" // (datum/component/C): after C is attached
#define COMSIG_COMPONENT_REMOVING "component_removing" // (datum/component/C): before C is detached
#define COMSIG_MFD_DIRTY "mfd_dirty" // (): sent by an event-driven MFD source when its reading or pages changed

// /datum/component/var/dupe_mode: what AddComponent does when the parent has one already.
#define COMPONENT_DUPE_HIGHLANDER 0 // the new component replaces the old one (InheritComponent(old) first)
#define COMPONENT_DUPE_ALLOWED 1 // both are kept
#define COMPONENT_DUPE_UNIQUE 2 // the old one stays and no new one is made
#define COMPONENT_DUPE_UNIQUE_PASSARGS 3 // the old one stays and gets the new arguments (InheritComponent(null, ...))

/// Initialize() returns this to refuse a parent; AddComponent then returns null.
#define COMPONENT_INCOMPATIBLE 1
