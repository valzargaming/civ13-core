// Traits and elements (core/datums/traits.dm, core/datums/elements.dm).

/// TRUE when target has trait from any source.
#define HAS_TRAIT(target, trait) (target._traits && target._traits[trait])
/// TRUE when target has trait from source.
#define HAS_TRAIT_FROM(target, trait, source) (target._traits && target._traits[trait] && (source in target._traits[trait]))
/// Gives target trait from source (a source text or a datum's REF()). Several sources may give one trait.
#define ADD_TRAIT(target, trait, source) target._add_trait(trait, source)
/// Takes trait from source away from target; the trait stays while another source still gives it.
#define REMOVE_TRAIT(target, trait, source) target._remove_trait(trait, source)
/// Takes away every trait source gave target.
#define REMOVE_TRAITS_FROM(target, source) target._remove_traits_from(source)

// Sent when a datum first gains a trait or loses its last source of it: (trait).
#define COMSIG_TRAIT_GAINED(trait) "trait_gained [trait]"
#define COMSIG_TRAIT_LOST(trait) "trait_lost [trait]"

/// /datum/element/Attach() returns this to refuse a target; AddElement then returns null.
#define ELEMENT_INCOMPATIBLE 1
