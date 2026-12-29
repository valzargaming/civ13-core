// Unified runtime Assembly (/datum/assembly), Body interface (/datum/assembly_body),
// live 3D cells (/datum/assembly_cell), dirty-cached telemetry via COMSIG_ASSEMBLY_MUTATED,
// composable MFD page-provider aggregation, and read-only virtual blueprint MFD preview adapter.

// ---------------------------------------------------------------------------
// Assembly body interface (static, mobile_grid, rail_consist, turf_hull, single_atom)

/datum/assembly_body
	var/body_kind = ASSEMBLY_BODY_STATIC
	var/tmp/datum/assembly/assembly = null
	var/dir = NORTH
	var/mobile = FALSE
	// "lx,ly,storey" -> live world /atom or /turf bound to that cell.
	var/tmp/list/footprint_cells = null

/datum/assembly_body/Destroy(force = FALSE)
	SET_WEAK(assembly, null)
	footprint_cells = null
	return ..()

/// Binds this body to its owning assembly via a weak reference.
/datum/assembly_body/proc/bind_assembly(datum/assembly/A)
	SET_WEAK(assembly, A)

/// Associates local cell key ck with a live world atom or turf.
/datum/assembly_body/proc/bind_cell(cell_key, atom/target)
	if (!istext(cell_key) || !length(cell_key))
		return FALSE
	if (!target)
		unbind_cell(cell_key)
		return TRUE
	LAZYSET(footprint_cells, cell_key, target)
	return TRUE

/// Removes any world atom binding for local cell key ck.
/datum/assembly_body/proc/unbind_cell(cell_key)
	if (footprint_cells && istext(cell_key))
		LAZYREMOVE(footprint_cells, cell_key)

/// Returns the world atom/turf bound to cell_key, or null.
/datum/assembly_body/proc/cell_target(cell_key)
	if (!footprint_cells || !istext(cell_key))
		return null
	var/atom/A = footprint_cells[cell_key]
	return (A && !QDELETED(A)) ? A : null

/// TRUE when this body is able to translate to dest (overridden by mobile game bodies).
/datum/assembly_body/proc/can_move_to(turf/dest, new_dir = null)
	return mobile && isturf(dest)

/// Moves this body to dest. Base returns FALSE for static bodies; games override with movement logic.
/datum/assembly_body/proc/move_to(turf/dest, new_dir = null)
	if (!can_move_to(dest, new_dir))
		return FALSE
	if (isnum(new_dir))
		dir = new_dir
	return TRUE

/// Turns this body to face new_dir. Base returns FALSE for static bodies.
/datum/assembly_body/proc/turn_to(new_dir)
	if (!mobile || !isnum(new_dir))
		return FALSE
	dir = new_dir
	return TRUE

/// TRUE when movable M rides rigidly with this body during moves and turns.
/datum/assembly_body/proc/rigid_carry(atom/movable/M)
	return FALSE

/// Pure-scalar body summary for telemetry and MFD output.
/datum/assembly_body/proc/describe()
	return list(
		"kind" = body_kind,
		"mobile" = mobile ? TRUE : FALSE,
		"dir" = dir,
		"bound_cells" = length(footprint_cells),
	)

/datum/assembly_body/static_body
	body_kind = ASSEMBLY_BODY_STATIC
	mobile = FALSE

/datum/assembly_body/mobile_grid
	body_kind = ASSEMBLY_BODY_MOBILE_GRID
	mobile = TRUE

/datum/assembly_body/rail_consist
	body_kind = ASSEMBLY_BODY_RAIL_CONSIST
	mobile = TRUE
	var/list/coupled_ids = null

/datum/assembly_body/rail_consist/Destroy(force = FALSE)
	coupled_ids = null
	return ..()

/datum/assembly_body/rail_consist/describe()
	var/list/D = ..()
	D["coupled"] = length(coupled_ids)
	return D

/datum/assembly_body/turf_hull
	body_kind = ASSEMBLY_BODY_TURF_HULL
	mobile = TRUE

/datum/assembly_body/single_atom
	body_kind = ASSEMBLY_BODY_SINGLE_ATOM
	mobile = FALSE
	var/tmp/atom/host_atom = null

/datum/assembly_body/single_atom/Destroy(force = FALSE)
	SET_WEAK(host_atom, null)
	return ..()

/// Binds the single host atom via a weak reference.
/datum/assembly_body/single_atom/proc/bind_host(atom/A)
	SET_WEAK(host_atom, A)

/// Factory returning a fresh /datum/assembly_body matching body_kind.
/proc/assembly_body_for_kind(kind)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_body // checked by DreamChecker; nothing at compile time
#endif
	switch (kind)
		if (ASSEMBLY_BODY_MOBILE_GRID)
			return new /datum/assembly_body/mobile_grid
		if (ASSEMBLY_BODY_RAIL_CONSIST)
			return new /datum/assembly_body/rail_consist
		if (ASSEMBLY_BODY_TURF_HULL)
			return new /datum/assembly_body/turf_hull
		if (ASSEMBLY_BODY_SINGLE_ATOM)
			return new /datum/assembly_body/single_atom
	return new /datum/assembly_body/static_body

// ---------------------------------------------------------------------------
// Live 3D assembly cell

/datum/assembly_cell
	var/lx = 0
	var/ly = 0
	var/storey = 0
	var/base_kind = null
	var/base_material = null
	var/base_skin = null
	var/base_mass = 0
	// "N"|"S"|"E"|"W" -> edge descriptor dict
	var/list/edges = null
	var/list/roof = null
	var/list/undercarriage = null
	var/list/meta = null
	var/tmp/datum/assembly/assembly = null
	var/tmp/datum/component/slot_host/slot_host = null
	// Track parts instantiated by load_from_blueprint so Destroy() frees them cleanly.
	var/tmp/list/owned_parts = null

/datum/assembly_cell/New(lx = 0, ly = 0, storey = 0)
	..()
	src.lx = round(isnum(lx) ? lx : 0)
	src.ly = round(isnum(ly) ? ly : 0)
	src.storey = round(isnum(storey) ? storey : 0)
	RegisterSignal(src, COMSIG_SLOT_REMOVED, PROC_REF(_on_cell_slot_removed))

/datum/assembly_cell/proc/_on_cell_slot_removed(datum/source, slot_type, datum/part)
	SIGNAL_HANDLER
	if (owned_parts && part)
		LAZYREMOVE(owned_parts, part)

/datum/assembly_cell/Destroy(force = FALSE)
	if (owned_parts)
		var/list/old_parts = owned_parts
		owned_parts = null
		for (var/datum/P in old_parts)
			if (!QDELETED(P))
				qdel(P)
	SET_WEAK(assembly, null)
	slot_host = null
	edges = null
	roof = null
	undercarriage = null
	meta = null
	return ..()

/// Canonical "lx,ly,storey" coordinate key.
/datum/assembly_cell/proc/coord_key()
	return assembly_cell_key(lx, ly, storey)

/// Ensures this cell has a /datum/component/slot_host component and returns it.
/datum/assembly_cell/proc/ensure_slot_host(list/caps = null, list/required = null)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/component/slot_host // checked by DreamChecker; nothing at compile time
#endif
	if (!slot_host || QDELETED(slot_host))
		slot_host = AddComponent(/datum/component/slot_host, caps, required)
	else
		if (islist(caps))
			for (var/st in caps)
				slot_host.set_slot_capacity(st, max(slot_host.slot_capacity(st), caps[st]))
		if (islist(required))
			for (var/st in required)
				slot_host.set_required_slot(st, required[st])
	return slot_host

/// Sets or replaces a perimeter edge on side (N, S, E, W) and emits COMSIG_ASSEMBLY_MUTATED.
/datum/assembly_cell/proc/set_edge(side, list/edge_spec)
	var/norm = assembly_normalize_edge_side(side)
	if (!norm)
		return FALSE
	if (!islist(edge_spec))
		clear_edge(norm)
		return TRUE
	LAZYSET(edges, norm, edge_spec.Copy())
	SEND_SIGNAL(src, COMSIG_ASSEMBLY_MUTATED, "edge_changed", list("cell" = coord_key(), "side" = norm))
	return TRUE

/// Removes the perimeter edge on side and emits COMSIG_ASSEMBLY_MUTATED.
/datum/assembly_cell/proc/clear_edge(side)
	var/norm = assembly_normalize_edge_side(side)
	if (!norm || !edges || !edges[norm])
		return FALSE
	LAZYREMOVE(edges, norm)
	SEND_SIGNAL(src, COMSIG_ASSEMBLY_MUTATED, "edge_removed", list("cell" = coord_key(), "side" = norm))
	return TRUE

/// Sets or clears this cell's roof spec and emits COMSIG_ASSEMBLY_MUTATED.
/datum/assembly_cell/proc/set_roof(list/roof_spec)
	roof = islist(roof_spec) ? roof_spec.Copy() : null
	SEND_SIGNAL(src, COMSIG_ASSEMBLY_MUTATED, "roof_changed", coord_key())

/// Sets or clears this cell's undercarriage spec and emits COMSIG_ASSEMBLY_MUTATED.
/datum/assembly_cell/proc/set_undercarriage(list/under_spec)
	undercarriage = islist(under_spec) ? under_spec.Copy() : null
	SEND_SIGNAL(src, COMSIG_ASSEMBLY_MUTATED, "undercarriage_changed", coord_key())

/// Total mass of this cell: base + edges + roof + undercarriage + installed slot parts.
/datum/assembly_cell/proc/cell_mass()
	var/m = isnum(base_mass) ? base_mass : 0
	if (islist(edges))
		for (var/side in edges)
			var/list/ed = edges[side]
			if (islist(ed) && isnum(ed["mass"]))
				m += ed["mass"]
	if (islist(roof) && isnum(roof["mass"]))
		m += roof["mass"]
	if (islist(undercarriage) && isnum(undercarriage["mass"]))
		m += undercarriage["mass"]
	if (slot_host && !QDELETED(slot_host))
		m += slot_host.total_mass()
	return m

/// Converts this live cell back into an exact /datum/assembly_cell_spec for lossless survey.
/datum/assembly_cell/proc/to_cell_spec()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_cell_spec // checked by DreamChecker; nothing at compile time
#endif
	var/datum/assembly_cell_spec/S = new(lx, ly, storey)
	S.base_kind = base_kind
	S.base_material = base_material
	S.base_skin = base_skin
	S.mass = base_mass
	if (islist(edges))
		for (var/side in assembly_edge_sides())
			var/list/edge_data = edges[side]
			if (islist(edge_data))
				LAZYSET(S.edges, side, edge_data.Copy())
	if (islist(roof))
		S.roof = roof.Copy()
	if (islist(undercarriage))
		S.undercarriage = undercarriage.Copy()
	if (islist(meta) && meta.len)
		S.meta = meta.Copy()
	if (slot_host && !QDELETED(slot_host))
		if (islist(slot_host.slot_caps) && slot_host.slot_caps.len)
			S.slot_caps = slot_host.slot_caps.Copy()
		for (var/datum/part in slot_host.all_parts())
			var/stype = slot_host.slot_of(part)
			if (!stype)
				continue
			var/list/pmeta = null
			if (istype(part, /datum/assembly_part))
				var/datum/assembly_part/AP = part
				pmeta = AP.meta
			S.add_slot_part(
				stype,
				part.assembly_part_id(),
				part.assembly_part_material(),
				part.assembly_skin_id(),
				part.assembly_mass(),
				part.assembly_capabilities(),
				pmeta,
			)
	return S

// ---------------------------------------------------------------------------
// Unified Runtime Assembly (/datum/assembly)

/datum/assembly
	var/id = null
	var/name = "Assembly"
	var/domain = "generic"
	var/preset_id = null
	var/skin = null
	var/paint = null
	var/list/meta = null
	// Attached canonical C13ASM/2 blueprint code and digest for live repair outlines / diffing.
	var/blueprint_code = null
	var/blueprint_digest = null
	var/datum/assembly_body/body = null
	var/datum/assembly_bus_graph/bus_graph = null
	// "lx,ly,storey" -> /datum/assembly_cell
	var/list/cells = null
	// Optional dynamic mass entries (cargo, riders): key -> list("mass", "lx", "ly", "storey")
	var/list/extra_mass_items = null
	// Optional extra /datum/mfd_page_provider instances attached directly to this assembly.
	var/list/custom_providers = null
	var/use_default_providers = TRUE

	// Dirty-cached telemetry invalidated via COMSIG_ASSEMBLY_MUTATED.
	var/tmp/stats_dirty = TRUE
	var/tmp/stats_recomputes = 0
	var/tmp/cached_mass = 0
	var/tmp/cached_com_x = 0
	var/tmp/cached_com_y = 0
	var/tmp/cached_com_storey = 0
	var/tmp/list/cached_capabilities = null
	var/tmp/list/cached_faults = null
	var/tmp/revision = 0
	var/tmp/_emitting_mutated = FALSE
#ifdef CORE_HAS_MFD_V2
	var/tmp/datum/mfd_page_provider/assembly_overview/default_provider = null
#endif

/datum/assembly/New(body_kind = ASSEMBLY_BODY_STATIC)
	..()
	body = assembly_body_for_kind(body_kind)
	body.bind_assembly(src)
	bus_graph = new /datum/assembly_bus_graph
	RegisterSignal(bus_graph, COMSIG_ASSEMBLY_MUTATED, PROC_REF(on_sub_mutated))
	RegisterSignal(src, COMSIG_ASSEMBLY_MUTATED, PROC_REF(on_self_mutated))

/datum/assembly/Destroy(force = FALSE)
	clear_cells(TRUE)
	if (bus_graph && !QDELETED(bus_graph))
		qdel(bus_graph)
	bus_graph = null
	if (body && !QDELETED(body))
		qdel(body)
	body = null
#ifdef CORE_HAS_MFD_V2
	if (default_provider && !QDELETED(default_provider))
		qdel(default_provider)
	default_provider = null
#endif
	custom_providers = null
	extra_mass_items = null
	cached_capabilities = null
	cached_faults = null
	meta = null
	return ..()

/// Clears and destroys all live cells in this assembly.
/datum/assembly/proc/clear_cells(silent = FALSE)
	if (cells)
		var/list/old = cells
		cells = null
		for (var/ck in old)
			var/datum/assembly_cell/C = old[ck]
			if (!QDELETED(C))
				qdel(C)
	if (!silent)
		mark_dirty("cells_cleared", null)

/// Marks cached mass, center of mass, capabilities, and faults dirty and emits COMSIG_ASSEMBLY_MUTATED.
/datum/assembly/proc/mark_dirty(reason = "mutated", detail = null)
	stats_dirty = TRUE
	revision++
	if (!_emitting_mutated && !QDELETED(src))
		_emitting_mutated = TRUE
		SEND_SIGNAL(src, COMSIG_ASSEMBLY_MUTATED, reason, detail)
#ifdef CORE_HAS_MFD_V2
		SEND_SIGNAL(src, COMSIG_MFD_DIRTY)
#endif
		_emitting_mutated = FALSE

/datum/assembly/proc/on_sub_mutated(datum/source, reason, detail)
	SIGNAL_HANDLER
	mark_dirty(reason, detail)

/datum/assembly/proc/on_self_mutated(datum/source, reason, detail)
	SIGNAL_HANDLER
	if (_emitting_mutated)
		return
	stats_dirty = TRUE
	revision++
#ifdef CORE_HAS_MFD_V2
	SEND_SIGNAL(src, COMSIG_MFD_DIRTY)
#endif

/// Adds or updates a live 3D cell at (lx, ly, storey) and returns it.
/datum/assembly/proc/add_cell(lx, ly, storey = 0, base_kind = null, base_material = null, base_skin = null, base_mass = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_cell // checked by DreamChecker; nothing at compile time
#endif
	var/ck = assembly_cell_key(lx, ly, storey)
	var/datum/assembly_cell/C = cells ? cells[ck] : null
	if (!C)
		C = new /datum/assembly_cell(lx, ly, storey)
		SET_WEAK_ON(C, assembly, src)
		LAZYSET(cells, ck, C)
		RegisterSignal(C, COMSIG_ASSEMBLY_MUTATED, PROC_REF(on_sub_mutated))
	if (!isnull(base_kind))
		C.base_kind = base_kind
	if (!isnull(base_material))
		C.base_material = base_material
	if (!isnull(base_skin))
		C.base_skin = base_skin
	if (isnum(base_mass) && base_mass != 0)
		C.base_mass = base_mass
	mark_dirty("cell_added", ck)
	return C

/// Returns the live cell at (lx, ly, storey), or null.
/datum/assembly/proc/get_cell(lx, ly, storey = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_cell // checked by DreamChecker; nothing at compile time
#endif
	return cells ? cells[assembly_cell_key(lx, ly, storey)] : null

/// Removes and destroys the live cell at (lx, ly, storey) and severs any bus entries anchored there.
/datum/assembly/proc/remove_cell(lx, ly, storey = 0, sever_buses = TRUE)
	var/ck = assembly_cell_key(lx, ly, storey)
	var/datum/assembly_cell/C = cells ? cells[ck] : null
	if (!C)
		return FALSE
	LAZYREMOVE(cells, ck)
	qdel(C)
	if (body)
		body.unbind_cell(ck)
	if (sever_buses && bus_graph)
		bus_graph.sever_cell(ck)
	mark_dirty("cell_removed", ck)
	return TRUE

/// Returns sorted live cell keys in deterministic (storey, ly, lx) order.
/datum/assembly/proc/sorted_cell_keys()
	if (!cells)
		return list()
	var/list/keys = list()
	for (var/ck in cells)
		keys += ck
	return assembly_sort_cell_keys(keys)

/// Sets a dynamic mass contribution (such as cargo or passengers) at local coordinates.
/datum/assembly/proc/set_extra_mass(key, mass, lx = 0, ly = 0, storey = 0)
	if (!istext(key) || !length(key) || !isnum(mass))
		return FALSE
	if (mass <= 0)
		return clear_extra_mass(key)
	LAZYSET(extra_mass_items, key, list("mass" = mass, "lx" = lx, "ly" = ly, "storey" = storey))
	mark_dirty("extra_mass", key)
	return TRUE

/// Clears a dynamic mass contribution by key.
/datum/assembly/proc/clear_extra_mass(key)
	if (!extra_mass_items || isnull(extra_mass_items[key]))
		return FALSE
	LAZYREMOVE(extra_mass_items, key)
	mark_dirty("extra_mass_cleared", key)
	return TRUE

/// Merges a capability map into acc (summing numeric totals and flag counts).
/datum/assembly/proc/_merge_capabilities(list/acc, list/src_caps)
	if (!islist(src_caps))
		return
	for (var/k in src_caps)
		var/v = src_caps[k]
		if (isnum(v))
			acc[k] = (isnum(acc[k]) ? acc[k] : 0) + v
		else if (!isnull(v))
			acc[k] = v

/// Recomputes cached total mass, weighted 3D center of mass, aggregated capabilities, and faults.
/// No-op when stats_dirty is FALSE unless force is TRUE.
/datum/assembly/proc/recompute_stats(force = FALSE)
	if (!force && !stats_dirty)
		return FALSE
	var/mass_sum = 0
	var/sum_mx = 0
	var/sum_my = 0
	var/sum_ms = 0
	var/list/caps = list()
	var/list/all_faults = list()

	var/datum/component/slot_host/root_sh = GetComponent(/datum/component/slot_host)
	if (root_sh && !QDELETED(root_sh))
		var/rm = root_sh.total_mass()
		if (rm > 0)
			mass_sum += rm
		_merge_capabilities(caps, root_sh.capabilities())
		for (var/f in root_sh.faults())
			if (!(f in all_faults))
				all_faults += f

	for (var/ck in sorted_cell_keys())
		var/datum/assembly_cell/C = cells[ck]
		if (!C || QDELETED(C))
			continue
		var/cm = C.cell_mass()
		if (cm > 0)
			mass_sum += cm
			sum_mx += C.lx * cm
			sum_my += C.ly * cm
			sum_ms += C.storey * cm
		if (C.slot_host && !QDELETED(C.slot_host))
			_merge_capabilities(caps, C.slot_host.capabilities())
			for (var/f in C.slot_host.faults())
				var/tagged = "[ck]:[f]"
				if (!(tagged in all_faults))
					all_faults += tagged

	if (islist(extra_mass_items))
		for (var/ek in extra_mass_items)
			var/list/em = extra_mass_items[ek]
			if (!islist(em) || !isnum(em["mass"]) || em["mass"] <= 0)
				continue
			var/m = em["mass"]
			mass_sum += m
			sum_mx += (isnum(em["lx"]) ? em["lx"] : 0) * m
			sum_my += (isnum(em["ly"]) ? em["ly"] : 0) * m
			sum_ms += (isnum(em["storey"]) ? em["storey"] : 0) * m

	if (bus_graph && !QDELETED(bus_graph))
		for (var/bf in bus_graph.faults())
			if (!(bf in all_faults))
				all_faults += bf

	cached_mass = mass_sum
	if (mass_sum > 0)
		cached_com_x = sum_mx / mass_sum
		cached_com_y = sum_my / mass_sum
		cached_com_storey = sum_ms / mass_sum
	else
		cached_com_x = 0
		cached_com_y = 0
		cached_com_storey = 0
	cached_capabilities = _assembly_sorted_assoc(caps)
	cached_faults = all_faults
	stats_dirty = FALSE
	stats_recomputes++
	return TRUE

/// Cached total mass of the assembly (recomputes only if dirty).
/datum/assembly/proc/total_mass()
	if (stats_dirty)
		recompute_stats()
	return cached_mass

/// Cached 3D center of mass list("lx", "ly", "storey") (recomputes only if dirty).
/datum/assembly/proc/center_of_mass()
	if (stats_dirty)
		recompute_stats()
	return list("lx" = cached_com_x, "ly" = cached_com_y, "storey" = cached_com_storey)

/// Cached aggregated capabilities across root and cell slot hosts (recomputes only if dirty).
/datum/assembly/proc/capabilities()
	if (stats_dirty)
		recompute_stats()
	return cached_capabilities ? cached_capabilities.Copy() : list()

/// TRUE when the assembly currently has capability cap_name.
/datum/assembly/proc/has_capability(cap_name)
	var/list/caps = capabilities()
	return caps[cap_name] ? TRUE : FALSE

/// Numeric total for capability cap_name across all installed parts.
/datum/assembly/proc/capability_total(cap_name)
	var/list/caps = capabilities()
	var/val = caps[cap_name]
	return isnum(val) ? val : 0

/// Cached deterministic list of faults across slot hosts and internal bus graph.
/datum/assembly/proc/faults()
	if (stats_dirty)
		recompute_stats()
	return cached_faults ? cached_faults.Copy() : list()

/// Subtype hook: creates a live part datum from one blueprint slot entry.
/datum/assembly/proc/instantiate_slot_part(datum/assembly_cell/C, list/slot_spec)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_part // checked by DreamChecker; nothing at compile time
#endif
	var/datum/assembly_part/P = new(
		slot_spec["part"],
		slot_spec["slot"],
		slot_spec["material"],
		slot_spec["skin"],
		isnum(slot_spec["mass"]) ? slot_spec["mass"] : 0,
	)
	var/list/slot_caps_val = slot_spec["capabilities"]
	if (islist(slot_caps_val))
		P.capabilities = slot_caps_val.Copy()
	var/list/slot_meta_val = slot_spec["meta"]
	if (islist(slot_meta_val))
		P.meta = slot_meta_val.Copy()
	return P

/// Populates this assembly cleanly from BP (the canonical single-compiler path).
/datum/assembly/proc/load_from_blueprint(datum/assembly_blueprint/BP)
	if (!istype(BP) || QDELETED(BP))
		return FALSE
	clear_cells(TRUE)
	if (bus_graph)
		bus_graph.clear(TRUE)
	name = BP.name
	domain = BP.domain
	preset_id = BP.preset_id
	skin = BP.skin
	paint = BP.paint
	meta = islist(BP.meta) ? BP.meta.Copy() : null
	blueprint_code = BP.encode()
	blueprint_digest = BP.digest()
	if (!body || body.body_kind != BP.body_kind)
		if (body && !QDELETED(body))
			qdel(body)
		body = assembly_body_for_kind(BP.body_kind)
		body.bind_assembly(src)

	for (var/ck in BP.sorted_cell_keys())
		var/datum/assembly_cell_spec/CS = BP.cells[ck]
		if (!CS)
			continue
		var/datum/assembly_cell/C = new(CS.lx, CS.ly, CS.storey)
		SET_WEAK_ON(C, assembly, src)
		C.base_kind = CS.base_kind
		C.base_material = CS.base_material
		C.base_skin = CS.base_skin
		C.base_mass = CS.mass
		if (islist(CS.edges))
			for (var/side in assembly_edge_sides())
				var/list/cs_edge = CS.edges[side]
				if (islist(cs_edge))
					LAZYSET(C.edges, side, cs_edge.Copy())
		if (islist(CS.roof))
			C.roof = CS.roof.Copy()
		if (islist(CS.undercarriage))
			C.undercarriage = CS.undercarriage.Copy()
		if (islist(CS.meta) && CS.meta.len)
			C.meta = CS.meta.Copy()
		LAZYSET(cells, ck, C)
		RegisterSignal(C, COMSIG_ASSEMBLY_MUTATED, PROC_REF(on_sub_mutated))

		if ((islist(CS.slot_caps) && CS.slot_caps.len) || (islist(CS.slots) && CS.slots.len))
			var/list/caps = islist(CS.slot_caps) ? CS.slot_caps.Copy() : list()
			if (islist(CS.slots))
				var/list/needed = list()
				for (var/list/se in CS.slots)
					if (islist(se) && istext(se["slot"]))
						needed[se["slot"]] = (needed[se["slot"]] || 0) + 1
				for (var/st in needed)
					if (!isnum(caps[st]) || caps[st] < needed[st])
						caps[st] = needed[st]
			var/datum/component/slot_host/sh = C.ensure_slot_host(caps)
			if (islist(CS.slots))
				for (var/list/se in _assembly_sort_slot_entries(CS.slots))
					var/datum/part = instantiate_slot_part(C, se)
					if (part && sh.install_part(part, se["slot"]))
						LAZYADD(C.owned_parts, part)
					else if (part)
						qdel(part)

	if (bus_graph)
		bus_graph.from_list(list(
			"nodes" = islist(BP.bus_nodes) ? BP.bus_nodes : list(),
			"edges" = islist(BP.bus_edges) ? BP.bus_edges : list(),
		))
	mark_dirty("blueprint_loaded", BP.name)
	return TRUE

/// Losslessly surveys this live assembly back into a canonical /datum/assembly_blueprint.
/datum/assembly/proc/survey_blueprint()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_blueprint // checked by DreamChecker; nothing at compile time
#endif
	var/datum/assembly_blueprint/BP = new
	BP.name = name
	BP.domain = domain
	BP.body_kind = body ? body.body_kind : ASSEMBLY_BODY_STATIC
	BP.preset_id = preset_id
	BP.skin = skin
	BP.paint = paint
	if (islist(meta) && meta.len)
		BP.meta = meta.Copy()
	for (var/ck in sorted_cell_keys())
		var/datum/assembly_cell/C = cells[ck]
		if (!C || QDELETED(C))
			continue
		LAZYSET(BP.cells, ck, C.to_cell_spec())
	if (bus_graph && !QDELETED(bus_graph))
		var/list/bg = bus_graph.to_list()
		if (islist(bg["nodes"]) && length(bg["nodes"]))
			BP.bus_nodes = bg["nodes"]
		if (islist(bg["edges"]) && length(bg["edges"]))
			BP.bus_edges = bg["edges"]
	return BP

/// Diffs this live assembly against expected (or its own attached blueprint_code when expected is null).
/datum/assembly/proc/diff_against_blueprint(datum/assembly_blueprint/expected = null)
	var/datum/assembly_blueprint/target = expected
	var/owned = FALSE
	if (!target && istext(blueprint_code) && length(blueprint_code))
		target = assembly_blueprint_decode(blueprint_code)
		owned = TRUE
	if (!target)
		return null
	var/list/diff = target.diff_against(src)
	if (owned)
		qdel(target)
	return diff

/// Canonical factory: instantiates a /datum/assembly from BP.
/proc/assembly_instantiate(datum/assembly_blueprint/BP, assembly_type = /datum/assembly)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly // checked by DreamChecker; nothing at compile time
#endif
	if (!istype(BP) || QDELETED(BP) || !ispath(assembly_type, /datum/assembly))
		return null
	var/datum/assembly/A = new assembly_type(BP.body_kind)
	if (!A.load_from_blueprint(BP))
		qdel(A)
		return null
	return A

// ---------------------------------------------------------------------------
// Composable MFD integration and Virtual Blueprint Preview Adapter

#ifdef CORE_HAS_MFD_V2

/// Default MFD page provider for /datum/assembly exposing STATUS (with revisioned static metadata)
/// and BUSES (live bus balance and fault diagnostics).
/datum/mfd_page_provider/assembly_overview
	provider_id = "assembly_overview"
	priority = 10
	pages = list("STATUS", "BUSES")

/datum/mfd_page_provider/assembly_overview/provider_event_driven(datum/source)
	return TRUE

/datum/mfd_page_provider/assembly_overview/provider_pages(datum/source, mob/user)
	var/datum/assembly/A = source
	if (!istype(A))
		return list()
	var/list/out = list("STATUS")
	if (A.bus_graph && length(A.bus_graph.bus_types()))
		out += "BUSES"
	return out

/datum/mfd_page_provider/assembly_overview/provider_static_revision(datum/source, page, mob/user, datum/mfd/view)
	var/datum/assembly/A = source
	if (!istype(A) || page != "STATUS")
		return null
	return "[A.blueprint_digest || "live"]:[length(A.cells)]:[A.body ? A.body.body_kind : "none"]"

/datum/mfd_page_provider/assembly_overview/provider_static(datum/source, page, mob/user, datum/mfd/view)
	var/datum/assembly/A = source
	if (!istype(A) || page != "STATUS")
		return null
	return list(
		"body" = A.body ? A.body.describe() : null,
		"cell_count" = length(A.cells),
		"blueprint_digest" = A.blueprint_digest,
		"domain" = A.domain,
	)

/datum/mfd_page_provider/assembly_overview/provider_reading(datum/source, page, mob/user, datum/mfd/view)
	var/datum/assembly/A = source
	if (!istype(A))
		return list()
	if (page == "STATUS")
		var/list/flts = A.faults()
		return list(
			"name" = A.name,
			"domain" = A.domain,
			"mass" = A.total_mass(),
			"com" = A.center_of_mass(),
			"capabilities" = A.capabilities(),
			"faults" = flts,
			"healthy" = !flts.len,
			"revision" = A.revision,
		)
	if (page == "BUSES")
		var/list/buses = list()
		if (A.bus_graph)
			for (var/bt in A.bus_graph.bus_types())
				buses[bt] = A.bus_graph.bus_balance(bt)
		return list(
			"buses" = buses,
			"faults" = A.bus_graph ? A.bus_graph.faults() : list(),
		)
	return list()

/datum/assembly/mfd_kind()
	return domain ? "assembly:[domain]" : "assembly"

/datum/assembly/mfd_title(mob/user)
	return "[name]"

/datum/assembly/mfd_usable(mob/user)
	return user && !QDELETED(user)

/datum/assembly/mfd_event_driven()
	var/list/provs = mfd_providers(null)
	if (!islist(provs) || !provs.len)
		return FALSE
	for (var/datum/mfd_page_provider/P in provs)
		if (!P.provider_event_driven(src))
			return FALSE
	return TRUE

/// Aggregates MFD page providers from default overview, custom_providers, root slot_host, and
/// every cell's slot_host in deterministic order.
/datum/assembly/mfd_providers(mob/user)
	var/list/out = list()
	if (use_default_providers)
		if (!default_provider || QDELETED(default_provider))
			default_provider = new /datum/mfd_page_provider/assembly_overview
		out += default_provider
	if (islist(custom_providers))
		for (var/datum/mfd_page_provider/P in custom_providers)
			if (istype(P) && !QDELETED(P) && !(P in out))
				out += P
	var/datum/component/slot_host/root_sh = GetComponent(/datum/component/slot_host)
	if (root_sh && !QDELETED(root_sh))
		for (var/datum/mfd_page_provider/P in root_sh.collect_mfd_providers(src, user))
			if (istype(P) && !QDELETED(P) && !(P in out))
				out += P
	for (var/ck in sorted_cell_keys())
		var/datum/assembly_cell/C = cells[ck]
		if (!C || !C.slot_host || QDELETED(C.slot_host))
			continue
		for (var/datum/mfd_page_provider/P in C.slot_host.collect_mfd_providers(src, user))
			if (istype(P) && !QDELETED(P) && !(P in out))
				out += P
	return out.len ? out : null

/// Attaches an extra /datum/mfd_page_provider directly to this assembly.
/datum/assembly/proc/add_mfd_provider(datum/mfd_page_provider/P)
	if (!istype(P) || QDELETED(P))
		return FALSE
	LAZYINITLIST(custom_providers)
	if (!(P in custom_providers))
		custom_providers += P
		SEND_SIGNAL(src, COMSIG_MFD_DIRTY)
	return TRUE

/// Removes an attached /datum/mfd_page_provider from this assembly.
/datum/assembly/proc/remove_mfd_provider(datum/mfd_page_provider/P)
	if (!custom_providers)
		return FALSE
	var/was_len = custom_providers.len
	LAZYREMOVE(custom_providers, P)
	if (length(custom_providers) != was_len)
		SEND_SIGNAL(src, COMSIG_MFD_DIRTY)
	return TRUE

/// Read-only virtual MFD preview adapter for any /datum/assembly_blueprint.
/// Runs the exact same /datum/assembly and /datum/mfd_page_provider stack against an isolated
/// virtual assembly so planned blueprints preview with zero schema drift before construction.
/datum/assembly_blueprint_preview
	var/tmp/datum/assembly_blueprint/blueprint = null
	var/tmp/datum/assembly/virtual_assembly = null
	var/tmp/built_digest = null
	var/assembly_type = /datum/assembly
	var/list/extra_providers = null

/datum/assembly_blueprint_preview/New(datum/assembly_blueprint/BP = null, list/providers = null, assembly_type = /datum/assembly)
	..()
	if (ispath(assembly_type, /datum/assembly))
		src.assembly_type = assembly_type
	if (islist(providers))
		extra_providers = providers.Copy()
	if (istype(BP))
		set_blueprint(BP)

/datum/assembly_blueprint_preview/Destroy(force = FALSE)
	if (virtual_assembly && !QDELETED(virtual_assembly))
		qdel(virtual_assembly)
	virtual_assembly = null
	SET_WEAK(blueprint, null)
	extra_providers = null
	built_digest = null
	return ..()

/// Points this preview adapter at BP (using a weak reference so the preview never retains it).
/datum/assembly_blueprint_preview/proc/set_blueprint(datum/assembly_blueprint/BP)
	SET_WEAK(blueprint, BP)
	built_digest = null

/// Ensures virtual_assembly matches blueprint's current canonical digest and returns it.
/datum/assembly_blueprint_preview/proc/sync_virtual()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly // checked by DreamChecker; nothing at compile time
#endif
	if (!blueprint || QDELETED(blueprint))
		return null
	var/dig = blueprint.digest()
	if (virtual_assembly && !QDELETED(virtual_assembly) && built_digest == dig)
		return virtual_assembly
	if (virtual_assembly && !QDELETED(virtual_assembly))
		qdel(virtual_assembly)
	virtual_assembly = assembly_instantiate(blueprint, assembly_type)
	if (virtual_assembly && islist(extra_providers))
		for (var/datum/mfd_page_provider/P in extra_providers)
			virtual_assembly.add_mfd_provider(P)
	built_digest = dig
	return virtual_assembly

/datum/assembly_blueprint_preview/mfd_kind()
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_kind() : "assembly"

/datum/assembly_blueprint_preview/mfd_title(mob/user)
	var/datum/assembly/A = sync_virtual()
	return A ? "[A.mfd_title(user)] (Preview)" : "Blueprint Preview"

/datum/assembly_blueprint_preview/mfd_usable(mob/user)
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_usable(user) : FALSE

/datum/assembly_blueprint_preview/mfd_providers(mob/user)
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_providers(user) : null

/datum/assembly_blueprint_preview/mfd_sorted_providers(mob/user)
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_sorted_providers(user) : null

/datum/assembly_blueprint_preview/mfd_provider_for_page(page, mob/user)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/mfd_page_provider // checked by DreamChecker; nothing at compile time
#endif
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_provider_for_page(page, user) : null

/datum/assembly_blueprint_preview/mfd_pages(mob/user)
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_pages(user) : null

/datum/assembly_blueprint_preview/mfd_static_revision(page, mob/user, datum/mfd/view)
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_static_revision(page, user, view) : null

/datum/assembly_blueprint_preview/mfd_static(page, mob/user, datum/mfd/view)
	var/datum/assembly/A = sync_virtual()
	return A ? A.mfd_static(page, user, view) : null

/datum/assembly_blueprint_preview/mfd_reading(page, mob/user, datum/mfd/view)
	var/datum/assembly/A = sync_virtual()
	if (!A)
		return list()
	var/list/raw = A.mfd_reading(page, user, view)
	var/list/R = islist(raw) ? raw.Copy() : list()
	R["preview"] = TRUE
	return R

/datum/assembly_blueprint_preview/mfd_order(page, order, value, mob/user, datum/mfd/view)
	return "Blueprint preview is read-only."

/datum/assembly_blueprint_preview/mfd_order_payload(page, order, list/payload, value, mob/user, datum/mfd/view)
	return "Blueprint preview is read-only."

#endif
