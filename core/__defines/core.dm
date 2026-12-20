// Core defines. Games may add their own; they never redefine these.

// Destroy() return values (core/datums/datum.dm).
#define QDEL_HINT_QUEUE 0 // forget the datum; BYOND frees it once nothing refers to it
#define QDEL_HINT_LETMELIVE 1 // keep the datum alive after Destroy()

#define QDELING(X) (X.gc_destroyed)
#define QDELETED(X) (!X || QDELING(X))

// States of a lazy reference (core/datums/lazy_ref.dm).
#define LAZY_REF_GONE 0 // destroyed for good, or never existed
#define LAZY_REF_LOADED 1 // a live object in this world
#define LAZY_REF_UNLOADED 2 // kept by the unloaded-object store, not in the world now

// A string reference to a datum, usable with locate().
#define REF(thing) ("\ref[thing]")

// Lists made on first use.
#define LAZYADD(L, I) if(!L) { L = list(); } L += I
#define LAZYSET(L, K, V) if(!L) { L = list(); } L[K] = V
#define LAZYREMOVE(L, I) if(L) { L -= I; if(!length(L)) { L = null; } }
#define LAZYINITLIST(L) if (!L) { L = list(); }

// Proc references for signals and callbacks, checked by the compiler.
#define PROC_REF(X) (nameof(.proc/##X))
#define TYPE_PROC_REF(TYPE, X) (nameof(##TYPE.proc/##X))
#define GLOBAL_PROC_REF(X) (/proc/##X)
