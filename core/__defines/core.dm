// Core defines. Games may add their own; they never redefine these.

// Destroy() return values (core/datums/datum.dm).
#define QDEL_HINT_QUEUE 0 // forget the datum; BYOND frees it once nothing refers to it
#define QDEL_HINT_LETMELIVE 1 // keep the datum alive after Destroy()
#define QDEL_HINT_IWILLGC 2 // the datum frees itself; a game's collector need not check it
#define QDEL_HINT_HARDDEL 3 // a game's collector should delete it natively later; the core's only drops it
#define QDEL_HINT_HARDDEL_NOW 4 // delete it natively at once

#define GC_CURRENTLY_BEING_QDELETED -2 // gc_destroyed while Destroy() runs

#define QDELING(X) (X.gc_destroyed)
#define QDELETED(X) (!X || QDELING(X))
#define QDESTROYING(X) (!X || X.gc_destroyed == GC_CURRENTLY_BEING_QDELETED)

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

// Lazy fields (core/datums/lazy_fields.dm).

/// Declares a field that points at something elsewhere in the world. Code reads `name` as usual;
/// `name` itself is not saved, `name_ref` (a /datum/lazy_ref) is, and brings the field back after a load.
#define LAZY_VAR(T, name) var{tmp##T/name = null; datum/lazy_ref/name##_ref = null}
/// Sets a LAZY_VAR field on src.
#define SET_LAZY(name, value) src.set_lazy_field(#name, value)
/// Sets a LAZY_VAR field on another datum.
#define SET_LAZY_ON(target, name, value) target.set_lazy_field(#name, value)
/// Sets a tmp field that must let go when its target is destroyed.
#define SET_WEAK(name, value) src.set_weak_field(#name, value)
#define SET_WEAK_ON(target, name, value) target.set_weak_field(#name, value)
