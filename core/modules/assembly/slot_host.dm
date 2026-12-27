// Typed slot container component (/datum/component/slot_host) and polymorphic part hooks.
// Any datum or atom can host typed component slots with capacity limits, capability aggregation,
// deterministic fault reporting, install/remove lifecycle hooks, and COMSIG_ASSEMBLY_MUTATED signals.

/// Deterministic lexicographical sort of a list of text keys (returns a new list).
/proc/assembly_sort_texts(list/items)
	if (!islist(items) || !items.len)
		return list()
	var/list/out = items.Copy()
	var/n = out.len
	if (n <= 1)
		return out
	for (var/i in 2 to n)
		var/key = out[i]
		var/j = i - 1
		while (j >= 1 && sorttextEx(out[j], key) < 0)
			out[j + 1] = out[j]
			j--
		out[j + 1] = key
	return out

// ---------------------------------------------------------------------------
// Polymorphic part hooks on /datum (any datum or atom can be installed in a slot)

/// Default slot type this datum fits into, or null when it does not declare one.
/datum/proc/assembly_slot_type()
	return null

/// Canonical part identifier used for blueprint compilation and live-state diffing.
/datum/proc/assembly_part_id()
	return "[type]"

/// Optional material tag of this part, or null.
/datum/proc/assembly_part_material()
	return null

/// Optional cosmetic skin identifier of this part (decouples appearance from part type).
/datum/proc/assembly_skin_id()
	return null

/// Numeric mass contribution of this part.
/datum/proc/assembly_mass()
	return 0

/// Capabilities granted by this part: a list of capability names and/or key = numeric pairs.
/datum/proc/assembly_capabilities()
	return null

/// Fault strings currently reported by this part on host, or null when healthy.
/datum/proc/assembly_faults(datum/host)
	return null

/// Optional /datum/mfd_page_provider instances contributed by this part to host for user.
/datum/proc/assembly_mfd_providers(datum/host, mob/user)
	return null

/// Lifecycle hook called right after this part is installed into slot_type on host.
/datum/proc/on_slot_installed(datum/host, slot_type)
	return

/// Lifecycle hook called right after this part is removed from slot_type on host.
/datum/proc/on_slot_removed(datum/host, slot_type)
	return

// ---------------------------------------------------------------------------
// Optional stock part datum for pure-datum or virtual assemblies

/datum/assembly_part
	var/part_id = null
	var/slot_type = null
	var/material = null
	var/skin_id = null
	var/mass = 0
	var/hp = 100
	var/max_hp = 100
	var/enabled = TRUE
	var/list/capabilities = null
	var/list/part_faults = null
	var/list/mfd_providers = null
	var/list/meta = null

/datum/assembly_part/New(part_id = null, slot_type = null, material = null, skin_id = null, mass = 0)
	..()
	if (!isnull(part_id))
		src.part_id = part_id
	if (!isnull(slot_type))
		src.slot_type = slot_type
	if (!isnull(material))
		src.material = material
	if (!isnull(skin_id))
		src.skin_id = skin_id
	if (isnum(mass))
		src.mass = mass

/datum/assembly_part/Destroy(force = FALSE)
	capabilities = null
	part_faults = null
	mfd_providers = null
	meta = null
	return ..()

/datum/assembly_part/assembly_slot_type()
	return slot_type

/datum/assembly_part/assembly_part_id()
	return part_id ? part_id : "[type]"

/datum/assembly_part/assembly_part_material()
	return material

/datum/assembly_part/assembly_skin_id()
	return skin_id

/datum/assembly_part/assembly_mass()
	return isnum(mass) ? mass : 0

/datum/assembly_part/assembly_capabilities()
	return enabled ? capabilities : null

/datum/assembly_part/assembly_faults(datum/host)
	var/list/out = list()
	if (hp <= 0)
		out += "broken:[assembly_part_id()]"
	else if (max_hp > 0 && hp < max_hp)
		out += "damaged:[assembly_part_id()]"
	if (!enabled)
		out += "disabled:[assembly_part_id()]"
	if (islist(part_faults))
		for (var/f in part_faults)
			if (istext(f) && length(f) && !(f in out))
				out += f
	return out.len ? out : null

/datum/assembly_part/assembly_mfd_providers(datum/host, mob/user)
	return mfd_providers

// ---------------------------------------------------------------------------
// Slot host component

/datum/component/slot_host
	dupe_mode = COMPONENT_DUPE_UNIQUE
	// slot_type -> integer capacity (>= 0).
	var/list/slot_caps = null
	// slot_type -> minimum required count for deterministic faults().
	var/list/required_slots = null
	// slot_type -> ordered list of installed /datum parts.
	var/list/installed = null
	// installed /datum -> slot_type.
	var/list/part_to_slot = null
	// Lazy aggregated capability cache, invalidated on every mutation.
	var/tmp/list/cached_capabilities = null
	var/tmp/capabilities_dirty = TRUE

/datum/component/slot_host/Initialize(list/caps = null, list/required = null)
	if (islist(caps))
		for (var/slot_type in caps)
			var/cap = caps[slot_type]
			if (istext(slot_type) && length(slot_type) && isnum(cap) && cap >= 0)
				LAZYSET(slot_caps, slot_type, round(cap))
	if (islist(required))
		for (var/slot_type in required)
			var/req = required[slot_type]
			if (istext(slot_type) && length(slot_type) && isnum(req) && req > 0)
				LAZYSET(required_slots, slot_type, round(req))
	return 0

/datum/component/slot_host/Destroy(force = FALSE)
	if (part_to_slot)
		for (var/datum/part in part_to_slot.Copy())
			if (!QDELETED(part))
				UnregisterSignal(part, COMSIG_QDELETING)
		part_to_slot = null
	installed = null
	slot_caps = null
	required_slots = null
	cached_capabilities = null
	return ..()

/// Sets the maximum capacity for slot_type and emits COMSIG_ASSEMBLY_MUTATED if it changed.
/datum/component/slot_host/proc/set_slot_capacity(slot_type, cap)
	if (!istext(slot_type) || !length(slot_type) || !isnum(cap))
		return FALSE
	var/clean = max(0, round(cap))
	var/prev = slot_capacity(slot_type)
	LAZYSET(slot_caps, slot_type, clean)
	if (prev != clean)
		capabilities_dirty = TRUE
		if (parent && !QDELETED(parent))
			SEND_SIGNAL(parent, COMSIG_ASSEMBLY_MUTATED, "slot_capacity", slot_type)
	return TRUE

/// Returns the configured capacity for slot_type (0 when undeclared).
/datum/component/slot_host/proc/slot_capacity(slot_type)
	return (slot_caps && !isnull(slot_caps[slot_type])) ? slot_caps[slot_type] : 0

/// Sets the minimum required count for slot_type used by faults(). Passing <= 0 removes the rule.
/datum/component/slot_host/proc/set_required_slot(slot_type, min_count = 1)
	if (!istext(slot_type) || !length(slot_type) || !isnum(min_count))
		return FALSE
	var/clean = round(min_count)
	if (clean <= 0)
		if (required_slots && !isnull(required_slots[slot_type]))
			LAZYREMOVE(required_slots, slot_type)
			if (parent && !QDELETED(parent))
				SEND_SIGNAL(parent, COMSIG_ASSEMBLY_MUTATED, "required_slot", slot_type)
	else
		LAZYSET(required_slots, slot_type, clean)
		if (parent && !QDELETED(parent))
			SEND_SIGNAL(parent, COMSIG_ASSEMBLY_MUTATED, "required_slot", slot_type)
	return TRUE

/// Returns sorted slot types configured on this host.
/datum/component/slot_host/proc/slot_types()
	if (!slot_caps)
		return list()
	var/list/keys = list()
	for (var/k in slot_caps)
		keys += k
	return assembly_sort_texts(keys)

/// Returns the installed parts in slot_type (a fresh copy).
/datum/component/slot_host/proc/parts_in(slot_type)
	var/list/L = installed ? installed[slot_type] : null
	return islist(L) ? L.Copy() : list()

/// Returns the first installed part in slot_type, or null.
/datum/component/slot_host/proc/first_in(slot_type)
	var/list/L = installed ? installed[slot_type] : null
	return (islist(L) && L.len) ? L[1] : null

/// Returns how many parts are currently installed in slot_type.
/datum/component/slot_host/proc/count_in(slot_type)
	var/list/L = installed ? installed[slot_type] : null
	return islist(L) ? L.len : 0

/// Returns remaining free capacity in slot_type.
/datum/component/slot_host/proc/free_in(slot_type)
	return max(0, slot_capacity(slot_type) - count_in(slot_type))

/// Returns the slot type a part is installed in, or null.
/datum/component/slot_host/proc/slot_of(datum/part)
	return (part && part_to_slot) ? part_to_slot[part] : null

/// Returns every installed part in deterministic slot-key then installation order.
/datum/component/slot_host/proc/all_parts()
	var/list/out = list()
	if (!installed)
		return out
	var/list/keys = list()
	for (var/k in installed)
		keys += k
	for (var/slot_type in assembly_sort_texts(keys))
		var/list/L = installed[slot_type]
		if (!islist(L))
			continue
		for (var/datum/part in L)
			if (!QDELETED(part))
				out += part
	return out

/// Subtype hook for domain-specific install validation. Return null to allow or a refusal string.
/datum/component/slot_host/proc/validate_install(datum/part, slot_type, mob/user = null)
	return null

/// Checks whether part can be installed in slot_type. Returns null when allowed, or a refusal text.
/datum/component/slot_host/proc/can_install(datum/part, slot_type = null, mob/user = null)
	if (!istype(part) || QDELETED(part))
		return "Invalid part."
	var/resolved = slot_type || part.assembly_slot_type()
	if (!istext(resolved) || !length(resolved))
		return "Part declares no slot type."
	if (part_to_slot && part_to_slot[part])
		return "Part is already installed."
	var/cap = slot_capacity(resolved)
	if (cap <= 0)
		return "Host has no [resolved] slot."
	if (count_in(resolved) >= cap)
		return "No free [resolved] slot."
	return validate_install(part, resolved, user)

/// Hook called after a part is installed.
/datum/component/slot_host/proc/on_installed(datum/part, slot_type, mob/user = null)
	return

/// Hook called after a part is removed.
/datum/component/slot_host/proc/on_removed(datum/part, slot_type, mob/user = null)
	return

/// Installs part into slot_type (defaults to part.assembly_slot_type()). Returns TRUE on success.
/datum/component/slot_host/proc/install_part(datum/part, slot_type = null, mob/user = null)
	var/resolved = slot_type || (istype(part) ? part.assembly_slot_type() : null)
	if (!isnull(can_install(part, resolved, user)))
		return FALSE
	LAZYINITLIST(installed)
	var/list/bucket = installed[resolved]
	if (!bucket)
		bucket = list()
		installed[resolved] = bucket
	bucket += part
	LAZYSET(part_to_slot, part, resolved)
	RegisterSignal(part, COMSIG_QDELETING, PROC_REF(on_part_qdeleting), TRUE)
	capabilities_dirty = TRUE
	part.on_slot_installed(parent, resolved)
	on_installed(part, resolved, user)
	if (parent && !QDELETED(parent))
		SEND_SIGNAL(parent, COMSIG_SLOT_INSTALLED, resolved, part)
		SEND_SIGNAL(parent, COMSIG_ASSEMBLY_MUTATED, "slot_installed", list("slot" = resolved, "part" = part))
	return TRUE

/// Removes an installed part from this host. Returns TRUE if it was installed and removed.
/datum/component/slot_host/proc/remove_part(datum/part, mob/user = null, silent = FALSE)
	if (!part || !part_to_slot || !part_to_slot[part])
		return FALSE
	var/slot_type = part_to_slot[part]
	LAZYREMOVE(part_to_slot, part)
	if (installed && islist(installed[slot_type]))
		var/list/bucket = installed[slot_type]
		bucket -= part
		if (!bucket.len)
			LAZYREMOVE(installed, slot_type)
	if (!QDELETED(part))
		UnregisterSignal(part, COMSIG_QDELETING)
	capabilities_dirty = TRUE
	if (!QDELETED(part))
		part.on_slot_removed(parent, slot_type)
	on_removed(part, slot_type, user)
	if (!silent && parent && !QDELETED(parent))
		SEND_SIGNAL(parent, COMSIG_SLOT_REMOVED, slot_type, part)
		SEND_SIGNAL(parent, COMSIG_ASSEMBLY_MUTATED, "slot_removed", list("slot" = slot_type, "part" = part))
	return TRUE

/datum/component/slot_host/proc/on_part_qdeleting(datum/source, force)
	SIGNAL_HANDLER
	remove_part(source, null, FALSE)

/// Invalidates cached capabilities and emits COMSIG_ASSEMBLY_MUTATED when an installed part changes.
/datum/component/slot_host/proc/notify_part_mutated(datum/part = null, reason = "part_mutated")
	capabilities_dirty = TRUE
	if (parent && !QDELETED(parent))
		SEND_SIGNAL(parent, COMSIG_ASSEMBLY_MUTATED, reason, part)

/// Aggregates capabilities across all installed parts. Flag entries count occurrences; numeric
/// key = value entries are summed. Cached until the next mutation.
/datum/component/slot_host/proc/capabilities()
	if (!capabilities_dirty && cached_capabilities)
		return cached_capabilities.Copy()
	var/list/agg = list()
	for (var/datum/part in all_parts())
		var/list/pcaps = part.assembly_capabilities()
		if (!islist(pcaps))
			continue
		for (var/cap_key in pcaps)
			if (!istext(cap_key) || !length(cap_key))
				continue
			var/val = pcaps[cap_key]
			if (isnull(val))
				agg[cap_key] = (isnum(agg[cap_key]) ? agg[cap_key] : 0) + 1
			else if (isnum(val))
				agg[cap_key] = (isnum(agg[cap_key]) ? agg[cap_key] : 0) + val
			else
				agg[cap_key] = val
	// Rebuild in deterministic key order.
	var/list/ordered = list()
	var/list/keys = list()
	for (var/k in agg)
		keys += k
	for (var/k in assembly_sort_texts(keys))
		ordered[k] = agg[k]
	cached_capabilities = ordered
	capabilities_dirty = FALSE
	return cached_capabilities.Copy()

/// TRUE when at least one installed part grants capability cap_name.
/datum/component/slot_host/proc/has_capability(cap_name)
	var/list/caps = capabilities()
	return caps[cap_name] ? TRUE : FALSE

/// Numeric total for capability cap_name, or 0 when absent or non-numeric.
/datum/component/slot_host/proc/capability_total(cap_name)
	var/list/caps = capabilities()
	var/val = caps[cap_name]
	return isnum(val) ? val : 0

/// Total mass contributed by all installed parts.
/datum/component/slot_host/proc/total_mass()
	. = 0
	for (var/datum/part in all_parts())
		var/m = part.assembly_mass()
		if (isnum(m))
			. += m

/// Subtype hook to append additional deterministic fault codes to out.
/datum/component/slot_host/proc/collect_faults(list/out)
	return

/// Returns a deterministic list of fault strings across missing required slots, over-capacity
/// slots, and installed part faults.
/datum/component/slot_host/proc/faults()
	var/list/out = list()
	if (required_slots)
		var/list/rkeys = list()
		for (var/k in required_slots)
			rkeys += k
		for (var/slot_type in assembly_sort_texts(rkeys))
			var/need = required_slots[slot_type]
			var/have = count_in(slot_type)
			if (have < need)
				out += "missing_slot:[slot_type]:[have]/[need]"
	if (slot_caps)
		for (var/slot_type in slot_types())
			var/cap = slot_capacity(slot_type)
			var/have = count_in(slot_type)
			if (have > cap)
				out += "over_capacity:[slot_type]:[have]/[cap]"
	for (var/datum/part in all_parts())
		var/list/pf = part.assembly_faults(parent)
		if (!islist(pf))
			continue
		for (var/code in pf)
			if (istext(code) && length(code) && !(code in out))
				out += code
	collect_faults(out)
	return out

/// TRUE when faults() is empty.
/datum/component/slot_host/proc/is_healthy()
	return !length(faults())

/// Collects MFD page providers contributed by installed parts in deterministic order.
/datum/component/slot_host/proc/collect_mfd_providers(datum/host = null, mob/user = null)
	var/list/out = list()
	var/datum/target = host || parent
	for (var/datum/part in all_parts())
		var/list/provs = part.assembly_mfd_providers(target, user)
		if (!islist(provs))
			continue
		for (var/datum/P in provs)
			if (P && !QDELETED(P) && !(P in out))
				out += P
	return out
