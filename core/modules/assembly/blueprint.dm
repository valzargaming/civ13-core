// Universal 3D Assembly Blueprint (/datum/assembly_blueprint + /datum/assembly_cell_spec).
// Models arbitrary 3D local cell topologies (lx, ly, storey) with layered base, skinned modular
// perimeter edges (N/S/E/W), roof, undercarriage, typed component slots, and typed internal buses.
// Provides deterministic BOM & topological stage compilation, canonical C13ASM/2 text encoding/
// decoding with MD5 integrity verification, and lossless diffing against live assembly state.

/// Canonical 3D local coordinate key "lx,ly,storey".
/proc/assembly_cell_key(lx, ly, storey = 0)
	return "[round(isnum(lx) ? lx : 0)],[round(isnum(ly) ? ly : 0)],[round(isnum(storey) ? storey : 0)]"

/// Parses a "lx,ly,storey" key into list(lx, ly, storey), or null when malformed.
/proc/assembly_parse_cell_key(key)
	if (!istext(key) || !length(key))
		return null
	var/list/parts = splittext(key, ",")
	if (parts.len != 3)
		return null
	var/lx = text2num(parts[1])
	var/ly = text2num(parts[2])
	var/st = text2num(parts[3])
	if (!isnum(lx) || !isnum(ly) || !isnum(st))
		return null
	return list(round(lx), round(ly), round(st))

/// Normalizes an edge side ("N", "S", "E", "W" or NORTH/SOUTH/EAST/WEST) to canonical text, or null.
/proc/assembly_normalize_edge_side(side)
	if (isnum(side))
		switch (side)
			if (NORTH)
				return ASSEMBLY_EDGE_N
			if (SOUTH)
				return ASSEMBLY_EDGE_S
			if (EAST)
				return ASSEMBLY_EDGE_E
			if (WEST)
				return ASSEMBLY_EDGE_W
		return null
	if (!istext(side))
		return null
	var/u = uppertext(trim(side))
	if (u == ASSEMBLY_EDGE_N || u == ASSEMBLY_EDGE_S || u == ASSEMBLY_EDGE_E || u == ASSEMBLY_EDGE_W)
		return u
	return null

/// Returns canonical perimeter edge sides in deterministic order (N, S, E, W).
/proc/assembly_edge_sides()
	return list(ASSEMBLY_EDGE_N, ASSEMBLY_EDGE_S, ASSEMBLY_EDGE_E, ASSEMBLY_EDGE_W)

/// Deterministic comparator for two "lx,ly,storey" keys: storey ASC, ly ASC, lx ASC.
/proc/_assembly_cell_key_after(key_a, key_b)
	var/list/a = assembly_parse_cell_key(key_a)
	var/list/b = assembly_parse_cell_key(key_b)
	if (!a || !b)
		return sorttextEx("[key_a]", "[key_b]") < 0
	if (a[3] != b[3])
		return a[3] > b[3]
	if (a[2] != b[2])
		return a[2] > b[2]
	return a[1] > b[1]

/// Sorts a list of "lx,ly,storey" cell keys in deterministic (storey, ly, lx) order.
/proc/assembly_sort_cell_keys(list/keys)
	if (!islist(keys) || !keys.len)
		return list()
	var/list/out = keys.Copy()
	var/n = out.len
	if (n <= 1)
		return out
	for (var/i in 2 to n)
		var/key = out[i]
		var/j = i - 1
		while (j >= 1 && _assembly_cell_key_after(out[j], key))
			out[j + 1] = out[j]
			j--
		out[j + 1] = key
	return out

/// Canonical signature key for one slot spec entry used for deterministic sorting and diffing.
/proc/_assembly_slot_signature(list/entry)
	if (!islist(entry))
		return ""
	return "[entry["slot"]]|[entry["part"]]|[entry["material"] || ""]|[entry["skin"] || ""]"

/// Sorts slot spec entries deterministically by (slot, part, material, skin).
/proc/_assembly_sort_slot_entries(list/entries)
	if (!islist(entries) || !entries.len)
		return list()
	var/list/out = list()
	for (var/list/e in entries)
		if (!islist(e))
			continue
		var/list/copy = e.Copy()
		var/sig = _assembly_slot_signature(copy)
		var/pos = out.len + 1
		for (var/i in 1 to out.len)
			if (sorttextEx(_assembly_slot_signature(out[i]), sig) < 0)
				pos = i
				break
		out.Insert(pos, list(copy))
	return out

/// Returns a shallow copy of an associative list with keys sorted lexicographically.
/proc/_assembly_sorted_assoc(list/src_map)
	var/list/out = list()
	if (!islist(src_map) || !src_map.len)
		return out
	var/list/keys = list()
	for (var/k in src_map)
		keys += k
	for (var/k in assembly_sort_texts(keys))
		out[k] = src_map[k]
	return out

// ---------------------------------------------------------------------------
// One 3D cell specification

/datum/assembly_cell_spec
	var/lx = 0
	var/ly = 0
	var/storey = 0
	var/base_kind = null
	var/base_material = null
	var/base_skin = null
	var/mass = 0
	// "N"|"S"|"E"|"W" -> assoc list("part", "material", "skin", "armour", "max_hp", "mass", ...)
	var/list/edges = null
	// Optional assoc list("part", "material", "skin", "load_tier", "mass")
	var/list/roof = null
	// Optional assoc list("part", "material", "skin", "driven", "mass")
	var/list/undercarriage = null
	// Optional slot_type -> max_count
	var/list/slot_caps = null
	// Indexed list of assoc slot entries ("slot", "part", "material", "skin", "mass", "capabilities", "meta")
	var/list/slots = null
	var/list/meta = null

/datum/assembly_cell_spec/New(lx = 0, ly = 0, storey = 0)
	..()
	src.lx = round(isnum(lx) ? lx : 0)
	src.ly = round(isnum(ly) ? ly : 0)
	src.storey = round(isnum(storey) ? storey : 0)

/datum/assembly_cell_spec/Destroy(force = FALSE)
	edges = null
	roof = null
	undercarriage = null
	slot_caps = null
	slots = null
	meta = null
	return ..()

/// Canonical "lx,ly,storey" key of this cell spec.
/datum/assembly_cell_spec/proc/coord_key()
	return assembly_cell_key(lx, ly, storey)

/// Configures a skinned modular perimeter edge on side (N, S, E, W). Returns TRUE on valid side.
/datum/assembly_cell_spec/proc/set_edge(side, part_id, material = null, skin = null, armour = 0, max_hp = 0, mass = 0, list/extra = null)
	var/norm = assembly_normalize_edge_side(side)
	if (!norm || !istext(part_id) || !length(part_id))
		return FALSE
	var/list/entry = list("part" = part_id)
	if (istext(material) && length(material))
		entry["material"] = material
	if (istext(skin) && length(skin))
		entry["skin"] = skin
	if (isnum(armour) && armour > 0)
		entry["armour"] = armour
	if (isnum(max_hp) && max_hp > 0)
		entry["max_hp"] = max_hp
	if (isnum(mass) && mass > 0)
		entry["mass"] = mass
	if (islist(extra) && extra.len)
		for (var/k in extra)
			if (!(k in entry) && !isnull(extra[k]))
				entry[k] = extra[k]
	LAZYSET(edges, norm, entry)
	return TRUE

/// Returns the edge spec on side (N, S, E, W), or null.
/datum/assembly_cell_spec/proc/get_edge(side)
	var/norm = assembly_normalize_edge_side(side)
	return (norm && edges) ? edges[norm] : null

/// Removes the perimeter edge on side.
/datum/assembly_cell_spec/proc/clear_edge(side)
	var/norm = assembly_normalize_edge_side(side)
	if (norm && edges)
		LAZYREMOVE(edges, norm)

/// Configures the roof / overhead layer on this cell.
/datum/assembly_cell_spec/proc/set_roof(part_id, material = null, skin = null, load_tier = 0, mass = 0)
	if (!istext(part_id) || !length(part_id))
		roof = null
		return FALSE
	var/list/entry = list("part" = part_id)
	if (istext(material) && length(material))
		entry["material"] = material
	if (istext(skin) && length(skin))
		entry["skin"] = skin
	if (isnum(load_tier) && load_tier > 0)
		entry["load_tier"] = load_tier
	if (isnum(mass) && mass > 0)
		entry["mass"] = mass
	roof = entry
	return TRUE

/// Configures the undercarriage / ground-water-air interface layer on this cell.
/datum/assembly_cell_spec/proc/set_undercarriage(part_id, material = null, skin = null, driven = FALSE, mass = 0)
	if (!istext(part_id) || !length(part_id))
		undercarriage = null
		return FALSE
	var/list/entry = list("part" = part_id)
	if (istext(material) && length(material))
		entry["material"] = material
	if (istext(skin) && length(skin))
		entry["skin"] = skin
	if (driven)
		entry["driven"] = TRUE
	if (isnum(mass) && mass > 0)
		entry["mass"] = mass
	undercarriage = entry
	return TRUE

/// Declares typed slot capacity on this cell.
/datum/assembly_cell_spec/proc/set_slot_capacity(slot_type, cap)
	if (!istext(slot_type) || !length(slot_type) || !isnum(cap) || cap < 0)
		return FALSE
	LAZYSET(slot_caps, slot_type, round(cap))
	return TRUE

/// Adds a typed slot component specification to this cell.
/datum/assembly_cell_spec/proc/add_slot_part(slot_type, part_id, material = null, skin = null, mass = 0, list/capabilities = null, list/slot_meta = null)
	if (!istext(slot_type) || !length(slot_type) || !istext(part_id) || !length(part_id))
		return FALSE
	var/list/entry = list(
		"slot" = slot_type,
		"part" = part_id,
	)
	if (istext(material) && length(material))
		entry["material"] = material
	if (istext(skin) && length(skin))
		entry["skin"] = skin
	if (isnum(mass) && mass != 0)
		entry["mass"] = mass
	if (islist(capabilities) && capabilities.len)
		entry["capabilities"] = _assembly_sorted_assoc(capabilities)
	if (islist(slot_meta) && slot_meta.len)
		entry["meta"] = _assembly_sorted_assoc(slot_meta)
	LAZYINITLIST(slots)
	slots += list(entry)
	var/have = 0
	for (var/list/se in slots)
		if (islist(se) && se["slot"] == slot_type)
			have++
	if (!slot_caps || !isnum(slot_caps[slot_type]) || slot_caps[slot_type] < have)
		LAZYSET(slot_caps, slot_type, have)
	return TRUE

/// Canonical pure-scalar serialization for C13ASM/2 encoding.
/datum/assembly_cell_spec/proc/to_list()
	var/list/out = list(
		"lx" = lx,
		"ly" = ly,
		"s" = storey,
	)
	if (base_kind || base_material || base_skin)
		var/list/b = list()
		if (base_kind)
			b["kind"] = base_kind
		if (base_material)
			b["material"] = base_material
		if (base_skin)
			b["skin"] = base_skin
		out["base"] = b
	if (isnum(mass) && mass != 0)
		out["mass"] = mass
	if (islist(edges) && edges.len)
		var/list/ce = list()
		for (var/side in assembly_edge_sides())
			if (islist(edges[side]))
				ce[side] = _assembly_sorted_assoc(edges[side])
		if (ce.len)
			out["edges"] = ce
	if (islist(roof) && roof.len)
		out["roof"] = _assembly_sorted_assoc(roof)
	if (islist(undercarriage) && undercarriage.len)
		out["under"] = _assembly_sorted_assoc(undercarriage)
	if (islist(slot_caps) && slot_caps.len)
		out["slot_caps"] = _assembly_sorted_assoc(slot_caps)
	if (islist(slots) && slots.len)
		var/list/sorted_slots = _assembly_sort_slot_entries(slots)
		var/list/clean_slots = list()
		for (var/list/e in sorted_slots)
			clean_slots += list(_assembly_sorted_assoc(e))
		out["slots"] = clean_slots
	if (islist(meta) && meta.len)
		out["meta"] = _assembly_sorted_assoc(meta)
	return out

/// Loads pure-scalar cell data produced by to_list(). Returns TRUE on valid data.
/datum/assembly_cell_spec/proc/from_list(list/data)
	if (!islist(data) || !isnum(data["lx"]) || !isnum(data["ly"]))
		return FALSE
	var/st = isnull(data["s"]) ? 0 : data["s"]
	if (!isnum(st))
		return FALSE
	lx = round(data["lx"])
	ly = round(data["ly"])
	storey = round(st)
	base_kind = null
	base_material = null
	base_skin = null
	mass = isnum(data["mass"]) ? data["mass"] : 0
	edges = null
	roof = null
	undercarriage = null
	slot_caps = null
	slots = null
	meta = null
	var/list/b = data["base"]
	if (islist(b))
		if (istext(b["kind"]) && length(b["kind"]))
			base_kind = b["kind"]
		if (istext(b["material"]) && length(b["material"]))
			base_material = b["material"]
		if (istext(b["skin"]) && length(b["skin"]))
			base_skin = b["skin"]
	var/list/raw_edges = data["edges"]
	if (islist(raw_edges))
		for (var/side in raw_edges)
			var/norm = assembly_normalize_edge_side(side)
			if (!norm)
				return FALSE
			var/list/ed = raw_edges[side]
			if (!islist(ed) || !istext(ed["part"]) || !length(ed["part"]))
				return FALSE
			LAZYSET(edges, norm, ed.Copy())
	var/list/raw_roof = data["roof"]
	if (islist(raw_roof) && istext(raw_roof["part"]))
		roof = raw_roof.Copy()
	var/list/raw_under = data["under"]
	if (islist(raw_under) && istext(raw_under["part"]))
		undercarriage = raw_under.Copy()
	if (islist(data["slot_caps"]))
		for (var/st_key in data["slot_caps"])
			var/cap = data["slot_caps"][st_key]
			if (istext(st_key) && isnum(cap) && cap >= 0)
				LAZYSET(slot_caps, st_key, round(cap))
	if (islist(data["slots"]))
		var/list/slot_counts = list()
		for (var/list/se in data["slots"])
			if (!islist(se) || !istext(se["slot"]) || !istext(se["part"]))
				return FALSE
			LAZYINITLIST(slots)
			slots += list(se.Copy())
			slot_counts[se["slot"]] = (slot_counts[se["slot"]] || 0) + 1
		for (var/st_key in slot_counts)
			if (!slot_caps || !isnum(slot_caps[st_key]) || slot_caps[st_key] < slot_counts[st_key])
				LAZYSET(slot_caps, st_key, slot_counts[st_key])
	var/list/raw_meta = data["meta"]
	if (islist(raw_meta) && length(raw_meta))
		meta = raw_meta.Copy()
	return TRUE

/// Returns an independent deep copy of this cell spec.
/datum/assembly_cell_spec/proc/clone()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_cell_spec // checked by DreamChecker; nothing at compile time
#endif
	var/datum/assembly_cell_spec/C = new
	C.from_list(to_list())
	return C

// ---------------------------------------------------------------------------
// Universal Assembly Blueprint

/datum/assembly_blueprint
	var/format_version = ASSEMBLY_BLUEPRINT_VERSION
	var/name = "Untitled"
	var/domain = "generic"
	var/body_kind = ASSEMBLY_BODY_STATIC
	var/preset_id = null
	var/skin = null
	var/paint = null
	var/list/meta = null
	// "lx,ly,storey" -> /datum/assembly_cell_spec
	var/list/cells = null
	// Pure-scalar bus node specs (matching /datum/assembly_bus_node/to_list())
	var/list/bus_nodes = null
	// Pure-scalar bus edge specs (matching /datum/assembly_bus_edge/to_list())
	var/list/bus_edges = null

/datum/assembly_blueprint/Destroy(force = FALSE)
	if (cells)
		for (var/ck in cells)
			var/datum/assembly_cell_spec/C = cells[ck]
			if (!QDELETED(C))
				qdel(C)
		cells = null
	bus_nodes = null
	bus_edges = null
	meta = null
	return ..()

/// Creates or updates the cell spec at (lx, ly, storey) and returns it.
/datum/assembly_blueprint/proc/set_cell(lx, ly, storey = 0, base_kind = null, base_material = null, base_skin = null, mass = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_cell_spec // checked by DreamChecker; nothing at compile time
#endif
	var/ck = assembly_cell_key(lx, ly, storey)
	var/datum/assembly_cell_spec/C = cells ? cells[ck] : null
	if (!C)
		C = new /datum/assembly_cell_spec(lx, ly, storey)
		LAZYSET(cells, ck, C)
	if (!isnull(base_kind))
		C.base_kind = base_kind
	if (!isnull(base_material))
		C.base_material = base_material
	if (!isnull(base_skin))
		C.base_skin = base_skin
	if (isnum(mass) && mass != 0)
		C.mass = mass
	return C

/// Returns the cell spec at (lx, ly, storey), or null.
/datum/assembly_blueprint/proc/get_cell(lx, ly, storey = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_cell_spec // checked by DreamChecker; nothing at compile time
#endif
	return cells ? cells[assembly_cell_key(lx, ly, storey)] : null

/// Removes and destroys the cell spec at (lx, ly, storey).
/datum/assembly_blueprint/proc/remove_cell(lx, ly, storey = 0)
	var/ck = assembly_cell_key(lx, ly, storey)
	var/datum/assembly_cell_spec/C = cells ? cells[ck] : null
	if (!C)
		return FALSE
	LAZYREMOVE(cells, ck)
	qdel(C)
	return TRUE

/// Returns all cell coordinate keys sorted deterministically by (storey, ly, lx).
/datum/assembly_blueprint/proc/sorted_cell_keys()
	if (!cells)
		return list()
	var/list/keys = list()
	for (var/ck in cells)
		keys += ck
	return assembly_sort_cell_keys(keys)

/// Returns the 3D bounding box and cell count of this blueprint, or null when empty.
/datum/assembly_blueprint/proc/cell_bounds()
	if (!cells || !cells.len)
		return null
	var/first = TRUE
	var/min_x = 0
	var/max_x = 0
	var/min_y = 0
	var/max_y = 0
	var/min_s = 0
	var/max_s = 0
	for (var/ck in cells)
		var/datum/assembly_cell_spec/C = cells[ck]
		if (!C)
			continue
		if (first)
			min_x = C.lx
			max_x = C.lx
			min_y = C.ly
			max_y = C.ly
			min_s = C.storey
			max_s = C.storey
			first = FALSE
		else
			min_x = min(min_x, C.lx)
			max_x = max(max_x, C.lx)
			min_y = min(min_y, C.ly)
			max_y = max(max_y, C.ly)
			min_s = min(min_s, C.storey)
			max_s = max(max_s, C.storey)
	return list(
		"min_x" = min_x,
		"max_x" = max_x,
		"min_y" = min_y,
		"max_y" = max_y,
		"min_storey" = min_s,
		"max_storey" = max_s,
		"count" = cells.len,
	)

/// Declares a typed internal bus node in this blueprint.
/datum/assembly_blueprint/proc/add_bus_node(bus_type, id, supply = 0, demand = 0, cell_key = null, enabled = TRUE, list/node_meta = null)
	if (!istext(bus_type) || !length(bus_type) || !istext(id) || !length(id))
		return FALSE
	var/list/row = list("bus" = bus_type, "id" = id)
	if (isnum(supply) && supply > 0)
		row["supply"] = supply
	if (isnum(demand) && demand > 0)
		row["demand"] = demand
	if (istext(cell_key) && length(cell_key))
		row["cell"] = cell_key
	if (!enabled)
		row["enabled"] = FALSE
	if (islist(node_meta) && node_meta.len)
		row["meta"] = _assembly_sorted_assoc(node_meta)
	LAZYINITLIST(bus_nodes)
	// Replace existing node with same (bus, id) for idempotency.
	for (var/i in 1 to bus_nodes.len)
		var/list/existing = bus_nodes[i]
		if (islist(existing) && existing["bus"] == bus_type && existing["id"] == id)
			bus_nodes[i] = row
			return TRUE
	bus_nodes += list(row)
	return TRUE

/// Declares a typed internal bus edge in this blueprint.
/datum/assembly_blueprint/proc/add_bus_edge(bus_type, from_id, to_id, directed = FALSE, capacity = 0, loss = 0, list/via_cells = null, edge_id = null, enabled = TRUE)
	if (!istext(bus_type) || !length(bus_type) || !istext(from_id) || !length(from_id) || !istext(to_id) || !length(to_id))
		return FALSE
	if (from_id == to_id)
		return FALSE
	if (!directed && sorttextEx(from_id, to_id) < 0)
		var/tmp_id = from_id
		from_id = to_id
		to_id = tmp_id
	var/eid = (istext(edge_id) && length(edge_id)) ? edge_id : assembly_bus_edge_id(bus_type, from_id, to_id, directed)
	var/list/row = list("bus" = bus_type, "from" = from_id, "to" = to_id)
	if (directed)
		row["directed"] = TRUE
	if (isnum(capacity) && capacity > 0)
		row["capacity"] = capacity
	if (isnum(loss) && loss > 0)
		row["loss"] = clamp(loss, 0, 1)
	if (islist(via_cells) && via_cells.len)
		row["via"] = directed ? via_cells.Copy() : assembly_sort_cell_keys(via_cells)
	if (eid != assembly_bus_edge_id(bus_type, from_id, to_id, directed))
		row["id"] = eid
	if (!enabled)
		row["enabled"] = FALSE
	LAZYINITLIST(bus_edges)
	for (var/i in 1 to bus_edges.len)
		var/list/existing = bus_edges[i]
		if (!islist(existing))
			continue
		var/ex_id = existing["id"] || assembly_bus_edge_id(existing["bus"], existing["from"], existing["to"], existing["directed"] ? TRUE : FALSE)
		if (ex_id == eid)
			bus_edges[i] = row
			return TRUE
	bus_edges += list(row)
	return TRUE

/// Instantiates a fresh /datum/assembly_bus_graph from this blueprint's bus declarations.
/datum/assembly_blueprint/proc/build_bus_graph()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_bus_graph // checked by DreamChecker; nothing at compile time
#endif
	var/datum/assembly_bus_graph/G = new
	G.from_list(list("nodes" = bus_nodes ? bus_nodes : list(), "edges" = bus_edges ? bus_edges : list()))
	return G

/// Helper: resolves material cost for one part line from optional cost_catalog.
/datum/assembly_blueprint/proc/_resolve_cost(layer, part_key, material, list/cost_catalog)
	var/list/cost = list()
	if (islist(cost_catalog))
		var/full_key = material ? "[layer]:[part_key]:[material]" : "[layer]:[part_key]"
		var/list/entry = cost_catalog[full_key] || cost_catalog["[layer]:[part_key]"] || cost_catalog[part_key]
		if (islist(entry))
			for (var/mk in entry)
				if (isnum(entry[mk]) && entry[mk] > 0)
					cost[mk] = entry[mk]
			return _assembly_sorted_assoc(cost)
	if (istext(material) && length(material))
		cost[material] = 1
	else if (istext(part_key) && length(part_key))
		cost["[layer]:[part_key]"] = 1
	return _assembly_sorted_assoc(cost)

/datum/assembly_blueprint/proc/_accumulate_cost(list/into, list/add)
	if (!islist(add))
		return
	for (var/k in add)
		if (isnum(add[k]))
			into[k] = (into[k] || 0) + add[k]

/// Compiles a deterministic Bill of Materials: returns list("items", "materials", "total_parts").
/datum/assembly_blueprint/proc/compile_bom(list/cost_catalog = null)
	var/list/items = list()
	var/list/materials = list()
	var/total_parts = 0
	for (var/ck in sorted_cell_keys())
		var/datum/assembly_cell_spec/C = cells[ck]
		if (!C)
			continue
		if (C.base_kind)
			var/bkey = C.base_material ? "base:[C.base_kind]:[C.base_material]" : "base:[C.base_kind]"
			items[bkey] = (items[bkey] || 0) + 1
			total_parts++
			_accumulate_cost(materials, _resolve_cost("base", C.base_kind, C.base_material, cost_catalog))
		if (islist(C.undercarriage) && C.undercarriage["part"])
			var/up = C.undercarriage["part"]
			var/um = C.undercarriage["material"]
			var/ukey = um ? "undercarriage:[up]:[um]" : "undercarriage:[up]"
			items[ukey] = (items[ukey] || 0) + 1
			total_parts++
			_accumulate_cost(materials, _resolve_cost("undercarriage", up, um, cost_catalog))
		if (islist(C.edges))
			for (var/side in assembly_edge_sides())
				var/list/ed = C.edges[side]
				if (!islist(ed) || !ed["part"])
					continue
				var/ep = ed["part"]
				var/em = ed["material"]
				var/ekey = em ? "edge:[ep]:[em]" : "edge:[ep]"
				items[ekey] = (items[ekey] || 0) + 1
				total_parts++
				_accumulate_cost(materials, _resolve_cost("edge", ep, em, cost_catalog))
		if (islist(C.roof) && C.roof["part"])
			var/rp = C.roof["part"]
			var/rm = C.roof["material"]
			var/rkey = rm ? "roof:[rp]:[rm]" : "roof:[rp]"
			items[rkey] = (items[rkey] || 0) + 1
			total_parts++
			_accumulate_cost(materials, _resolve_cost("roof", rp, rm, cost_catalog))
		if (islist(C.slots))
			for (var/list/se in _assembly_sort_slot_entries(C.slots))
				var/sp = se["part"]
				var/sm = se["material"]
				var/skey = sm ? "slot:[se["slot"]]:[sp]:[sm]" : "slot:[se["slot"]]:[sp]"
				items[skey] = (items[skey] || 0) + 1
				total_parts++
				_accumulate_cost(materials, _resolve_cost("slot", sp, sm, cost_catalog))
	if (islist(bus_edges))
		for (var/list/be in bus_edges)
			if (!islist(be) || !be["bus"])
				continue
			var/bus_key = "bus:[be["bus"]]"
			items[bus_key] = (items[bus_key] || 0) + 1
			total_parts++
			_accumulate_cost(materials, _resolve_cost("bus", be["bus"], null, cost_catalog))
	return list(
		"items" = _assembly_sorted_assoc(items),
		"materials" = _assembly_sorted_assoc(materials),
		"total_parts" = total_parts,
	)

/// Compiles this blueprint into deterministic topological build stages:
/// base (lowest storey first) -> undercarriage -> edges -> roof -> slots -> buses.
/datum/assembly_blueprint/proc/compile_stages(list/cost_catalog = null)
	var/list/base_steps = list()
	var/list/base_cost = list()
	var/list/under_steps = list()
	var/list/under_cost = list()
	var/list/edge_steps = list()
	var/list/edge_cost = list()
	var/list/roof_steps = list()
	var/list/roof_cost = list()
	var/list/slot_steps = list()
	var/list/slot_cost = list()
	var/list/bus_steps = list()
	var/list/bus_cost = list()

	for (var/ck in sorted_cell_keys())
		var/datum/assembly_cell_spec/C = cells[ck]
		if (!C)
			continue
		if (C.base_kind)
			var/list/sc = _resolve_cost("base", C.base_kind, C.base_material, cost_catalog)
			_accumulate_cost(base_cost, sc)
			base_steps += list(list("kind" = "base", "cell" = ck, "storey" = C.storey, "key" = C.base_kind, "material" = C.base_material, "skin" = C.base_skin, "cost" = sc))
		if (islist(C.undercarriage) && C.undercarriage["part"])
			var/list/sc = _resolve_cost("undercarriage", C.undercarriage["part"], C.undercarriage["material"], cost_catalog)
			_accumulate_cost(under_cost, sc)
			under_steps += list(list("kind" = "undercarriage", "cell" = ck, "storey" = C.storey, "key" = C.undercarriage["part"], "spec" = C.undercarriage.Copy(), "cost" = sc))
		if (islist(C.edges))
			for (var/side in assembly_edge_sides())
				var/list/ed = C.edges[side]
				if (!islist(ed) || !ed["part"])
					continue
				var/list/sc = _resolve_cost("edge", ed["part"], ed["material"], cost_catalog)
				_accumulate_cost(edge_cost, sc)
				edge_steps += list(list("kind" = "edge", "cell" = ck, "storey" = C.storey, "side" = side, "key" = ed["part"], "spec" = ed.Copy(), "cost" = sc))
		if (islist(C.roof) && C.roof["part"])
			var/list/sc = _resolve_cost("roof", C.roof["part"], C.roof["material"], cost_catalog)
			_accumulate_cost(roof_cost, sc)
			roof_steps += list(list("kind" = "roof", "cell" = ck, "storey" = C.storey, "key" = C.roof["part"], "spec" = C.roof.Copy(), "cost" = sc))
		if (islist(C.slots))
			for (var/list/se in _assembly_sort_slot_entries(C.slots))
				var/list/sc = _resolve_cost("slot", se["part"], se["material"], cost_catalog)
				_accumulate_cost(slot_cost, sc)
				slot_steps += list(list("kind" = "slot", "cell" = ck, "storey" = C.storey, "slot" = se["slot"], "key" = se["part"], "spec" = se.Copy(), "cost" = sc))

	if (islist(bus_edges) && bus_edges.len)
		// Sort bus edges deterministically by canonical edge id.
		var/list/by_eid = list()
		var/list/eids = list()
		for (var/list/be in bus_edges)
			if (!islist(be) || !be["bus"])
				continue
			var/eid = be["id"] || assembly_bus_edge_id(be["bus"], be["from"], be["to"], be["directed"] ? TRUE : FALSE)
			by_eid[eid] = be
			eids += eid
		for (var/eid in assembly_sort_texts(eids))
			var/list/be = by_eid[eid]
			var/list/sc = _resolve_cost("bus", be["bus"], null, cost_catalog)
			_accumulate_cost(bus_cost, sc)
			bus_steps += list(list("kind" = "bus", "key" = eid, "bus" = be["bus"], "spec" = be.Copy(), "cost" = sc))

	var/list/stages = list()
	var/list/present = list()
	if (base_steps.len)
		present["base"] = TRUE
		stages += list(list("stage" = "base", "name" = "Structure", "order" = ASSEMBLY_STAGE_BASE, "depends_on" = list(), "steps" = base_steps, "count" = base_steps.len, "cost" = _assembly_sorted_assoc(base_cost)))
	if (under_steps.len)
		present["undercarriage"] = TRUE
		stages += list(list("stage" = "undercarriage", "name" = "Undercarriage", "order" = ASSEMBLY_STAGE_UNDERCARRIAGE, "depends_on" = present["base"] ? list("base") : list(), "steps" = under_steps, "count" = under_steps.len, "cost" = _assembly_sorted_assoc(under_cost)))
	if (edge_steps.len)
		present["edges"] = TRUE
		stages += list(list("stage" = "edges", "name" = "Perimeter", "order" = ASSEMBLY_STAGE_EDGES, "depends_on" = present["base"] ? list("base") : list(), "steps" = edge_steps, "count" = edge_steps.len, "cost" = _assembly_sorted_assoc(edge_cost)))
	if (roof_steps.len)
		present["roof"] = TRUE
		var/list/rdeps = list()
		if (present["base"])
			rdeps += "base"
		if (present["edges"])
			rdeps += "edges"
		stages += list(list("stage" = "roof", "name" = "Roof", "order" = ASSEMBLY_STAGE_ROOF, "depends_on" = rdeps, "steps" = roof_steps, "count" = roof_steps.len, "cost" = _assembly_sorted_assoc(roof_cost)))
	if (slot_steps.len)
		present["slots"] = TRUE
		stages += list(list("stage" = "slots", "name" = "Components", "order" = ASSEMBLY_STAGE_SLOTS, "depends_on" = present["base"] ? list("base") : list(), "steps" = slot_steps, "count" = slot_steps.len, "cost" = _assembly_sorted_assoc(slot_cost)))
	if (bus_steps.len)
		var/list/bdeps = list()
		if (present["base"])
			bdeps += "base"
		if (present["slots"])
			bdeps += "slots"
		stages += list(list("stage" = "buses", "name" = "Buses", "order" = ASSEMBLY_STAGE_BUSES, "depends_on" = bdeps, "steps" = bus_steps, "count" = bus_steps.len, "cost" = _assembly_sorted_assoc(bus_cost)))
	return stages

/// Compiles this blueprint into a /datum/piece_plan for staged piece-by-piece construction.
/// Steps within each topological stage are grouped by identical cost profile so every piece has
/// exact integer material costs and total_cost() matches `compile_bom()["materials"]` exactly.
/datum/assembly_blueprint/proc/to_piece_plan(list/cost_catalog = null)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/piece_plan // checked by DreamChecker; nothing at compile time
#endif
	var/datum/piece_plan/P = new
	P.name = name
	P.blurb = "Assembly blueprint ([domain])"
	for (var/list/st in compile_stages(cost_catalog))
		var/list/steps = st["steps"]
		if (!islist(steps) || !steps.len)
			continue
		var/list/group_order = list()
		var/list/group_counts = list()
		var/list/group_costs = list()
		for (var/list/step in steps)
			var/list/sc = islist(step["cost"]) ? _assembly_sorted_assoc(step["cost"]) : list()
			var/sig = json_encode(sc)
			if (isnull(group_counts[sig]))
				group_order += sig
				group_counts[sig] = 0
				group_costs[sig] = sc
			group_counts[sig]++
		var/multi = group_order.len > 1
		for (var/sig in group_order)
			var/list/gcost = group_costs[sig]
			var/gcount = group_counts[sig]
			var/label = multi ? "[st["name"]] ([P.cost_summary_text(gcost)])" : st["name"]
			P.add_stage(label, gcount, gcost, st["stage"], "piece", list("stage_id" = st["stage"], "depends_on" = st["depends_on"]))
	return P

/// Canonical pure-scalar serialization for C13ASM/2 encoding.
/datum/assembly_blueprint/proc/to_list()
	var/list/out = list(
		"v" = format_version,
		"name" = name,
		"domain" = domain,
		"body" = body_kind,
	)
	if (preset_id)
		out["preset"] = preset_id
	if (skin)
		out["skin"] = skin
	if (paint)
		out["paint"] = paint
	if (islist(meta) && meta.len)
		out["meta"] = _assembly_sorted_assoc(meta)
	var/list/cell_rows = list()
	for (var/ck in sorted_cell_keys())
		var/datum/assembly_cell_spec/C = cells[ck]
		if (C)
			cell_rows += list(C.to_list())
	out["cells"] = cell_rows
	if (islist(bus_nodes) && bus_nodes.len)
		var/list/n_by_key = list()
		var/list/n_keys = list()
		for (var/list/row in bus_nodes)
			if (!islist(row) || !row["bus"] || !row["id"])
				continue
			var/nk = assembly_bus_node_key(row["bus"], row["id"])
			n_by_key[nk] = _assembly_sorted_assoc(row)
			n_keys += nk
		var/list/sorted_nodes = list()
		for (var/nk in assembly_sort_texts(n_keys))
			sorted_nodes += list(n_by_key[nk])
		if (sorted_nodes.len)
			out["bus_nodes"] = sorted_nodes
	if (islist(bus_edges) && bus_edges.len)
		var/list/e_by_key = list()
		var/list/e_keys = list()
		for (var/list/row in bus_edges)
			if (!islist(row) || !row["bus"] || !row["from"] || !row["to"])
				continue
			var/list/norm_row = row.Copy()
			var/is_dir = norm_row["directed"] ? TRUE : FALSE
			if (!is_dir && sorttextEx(norm_row["from"], norm_row["to"]) < 0)
				var/tmp_from = norm_row["from"]
				norm_row["from"] = norm_row["to"]
				norm_row["to"] = tmp_from
			if (!is_dir && islist(norm_row["via"]) && length(norm_row["via"]))
				norm_row["via"] = assembly_sort_cell_keys(norm_row["via"])
			var/eid = norm_row["id"] || assembly_bus_edge_id(norm_row["bus"], norm_row["from"], norm_row["to"], is_dir)
			e_by_key[eid] = _assembly_sorted_assoc(norm_row)
			e_keys += eid
		var/list/sorted_edges = list()
		for (var/eid in assembly_sort_texts(e_keys))
			sorted_edges += list(e_by_key[eid])
		if (sorted_edges.len)
			out["bus_edges"] = sorted_edges
	return out

/// Loads pure-scalar blueprint data produced by to_list(). Returns TRUE on valid data.
/datum/assembly_blueprint/proc/from_list(list/data, list/errors = null)
	if (!islist(data))
		if (islist(errors))
			errors += "Blueprint payload must be an object."
		return FALSE
	if (data["v"] != ASSEMBLY_BLUEPRINT_VERSION)
		if (islist(errors))
			errors += "Unsupported blueprint version."
		return FALSE
	if (cells)
		for (var/ck in cells)
			var/datum/assembly_cell_spec/old = cells[ck]
			if (!QDELETED(old))
				qdel(old)
		cells = null
	bus_nodes = null
	bus_edges = null
	meta = null
	name = (istext(data["name"]) && length(data["name"])) ? data["name"] : "Untitled"
	domain = (istext(data["domain"]) && length(data["domain"])) ? data["domain"] : "generic"
	body_kind = (istext(data["body"]) && length(data["body"])) ? data["body"] : ASSEMBLY_BODY_STATIC
	preset_id = (istext(data["preset"]) && length(data["preset"])) ? data["preset"] : null
	skin = (istext(data["skin"]) && length(data["skin"])) ? data["skin"] : null
	paint = (istext(data["paint"]) && length(data["paint"])) ? data["paint"] : null
	var/list/raw_meta = data["meta"]
	if (islist(raw_meta) && length(raw_meta))
		meta = raw_meta.Copy()
	var/list/cell_rows = data["cells"]
	if (!islist(cell_rows))
		if (islist(errors))
			errors += "Blueprint is missing cells list."
		return FALSE
	for (var/list/crow in cell_rows)
		var/datum/assembly_cell_spec/C = new
		if (!C.from_list(crow))
			qdel(C)
			if (islist(errors))
				errors += "Invalid cell specification in blueprint."
			return FALSE
		var/ck = C.coord_key()
		if (cells && cells[ck])
			qdel(cells[ck])
		LAZYSET(cells, ck, C)
	if (islist(data["bus_nodes"]))
		for (var/list/nrow in data["bus_nodes"])
			if (!islist(nrow) || !istext(nrow["bus"]) || !istext(nrow["id"]))
				if (islist(errors))
					errors += "Invalid bus node entry in blueprint."
				return FALSE
			LAZYINITLIST(bus_nodes)
			bus_nodes += list(nrow.Copy())
	if (islist(data["bus_edges"]))
		for (var/list/erow in data["bus_edges"])
			if (!islist(erow) || !istext(erow["bus"]) || !istext(erow["from"]) || !istext(erow["to"]))
				if (islist(errors))
					errors += "Invalid bus edge entry in blueprint."
				return FALSE
			LAZYINITLIST(bus_edges)
			bus_edges += list(erow.Copy())
	return TRUE

/// Encodes this blueprint into canonical C13ASM/2 text with an 8-hex MD5 integrity check.
/datum/assembly_blueprint/proc/encode()
	var/payload = json_encode(to_list())
	var/check = copytext(md5(payload), 1, 9)
	return "[ASSEMBLY_BLUEPRINT_PREFIX]:[check]:[payload]"

/// Returns the deterministic MD5 digest of this blueprint's canonical encoding.
/datum/assembly_blueprint/proc/digest()
	return md5(encode())

/// Helper: compares two pure-scalar layer dicts canonically.
/proc/_assembly_layer_equal(list/a, list/b)
	if (!islist(a) && !islist(b))
		return TRUE
	if (!islist(a) || !islist(b))
		return FALSE
	return json_encode(_assembly_sorted_assoc(a)) == json_encode(_assembly_sorted_assoc(b))

/// Lossless diff comparing this target blueprint against a live /datum/assembly or another
/// /datum/assembly_blueprint. Returns structured diff lists plus "identical" and "summary".
/datum/assembly_blueprint/proc/diff_against(datum/target)
	var/datum/assembly_blueprint/live = null
	var/owned_live = FALSE
	if (istype(target, /datum/assembly_blueprint))
		live = target
	else if (istype(target, /datum/assembly))
		var/datum/assembly/A = target
		live = A.survey_blueprint()
		owned_live = TRUE

	var/list/missing_cells = list()
	var/list/extra_cells = list()
	var/list/changed_bases = list()
	var/list/missing_edges = list()
	var/list/extra_edges = list()
	var/list/changed_edges = list()
	var/list/changed_roofs = list()
	var/list/changed_undercarriages = list()
	var/list/missing_slots = list()
	var/list/extra_slots = list()
	var/list/missing_buses = list()
	var/list/extra_buses = list()
	var/list/damaged_buses = list()

	var/list/all_keys = list()
	for (var/ck in sorted_cell_keys())
		all_keys |= ck
	if (live)
		for (var/ck in live.sorted_cell_keys())
			all_keys |= ck
	all_keys = assembly_sort_cell_keys(all_keys)

	for (var/ck in all_keys)
		var/datum/assembly_cell_spec/exp = cells ? cells[ck] : null
		var/datum/assembly_cell_spec/act = (live && live.cells) ? live.cells[ck] : null
		if (exp && !act)
			missing_cells += ck
			continue
		if (!exp && act)
			extra_cells += ck
			continue
		// Compare base layer.
		if (exp.base_kind != act.base_kind || exp.base_material != act.base_material || exp.base_skin != act.base_skin)
			changed_bases += list(list(
				"cell" = ck,
				"expected" = list("kind" = exp.base_kind, "material" = exp.base_material, "skin" = exp.base_skin),
				"actual" = list("kind" = act.base_kind, "material" = act.base_material, "skin" = act.base_skin),
			))
		// Compare perimeter edges (N, S, E, W).
		for (var/side in assembly_edge_sides())
			var/list/ee = exp.get_edge(side)
			var/list/ae = act.get_edge(side)
			if (ee && !ae)
				missing_edges += list(list("cell" = ck, "side" = side, "expected" = ee.Copy()))
			else if (!ee && ae)
				extra_edges += list(list("cell" = ck, "side" = side, "actual" = ae.Copy()))
			else if (ee && ae && !_assembly_layer_equal(ee, ae))
				changed_edges += list(list("cell" = ck, "side" = side, "expected" = ee.Copy(), "actual" = ae.Copy()))
		// Compare roof and undercarriage.
		if (!_assembly_layer_equal(exp.roof, act.roof))
			changed_roofs += list(list("cell" = ck, "expected" = exp.roof ? exp.roof.Copy() : null, "actual" = act.roof ? act.roof.Copy() : null))
		if (!_assembly_layer_equal(exp.undercarriage, act.undercarriage))
			changed_undercarriages += list(list("cell" = ck, "expected" = exp.undercarriage ? exp.undercarriage.Copy() : null, "actual" = act.undercarriage ? act.undercarriage.Copy() : null))
		// Compare installed slots as multisets keyed by (slot, part, material, skin).
		var/list/exp_counts = list()
		var/list/exp_sample = list()
		for (var/list/se in _assembly_sort_slot_entries(exp.slots))
			var/sig = _assembly_slot_signature(se)
			exp_counts[sig] = (exp_counts[sig] || 0) + 1
			exp_sample[sig] = se
		var/list/act_counts = list()
		var/list/act_sample = list()
		for (var/list/se in _assembly_sort_slot_entries(act.slots))
			var/sig = _assembly_slot_signature(se)
			act_counts[sig] = (act_counts[sig] || 0) + 1
			act_sample[sig] = se
		var/list/sigs = list()
		for (var/sig in exp_counts)
			sigs |= sig
		for (var/sig in act_counts)
			sigs |= sig
		for (var/sig in assembly_sort_texts(sigs))
			var/ec = exp_counts[sig] || 0
			var/ac = act_counts[sig] || 0
			if (ec > ac)
				var/list/s = exp_sample[sig]
				for (var/k in 1 to (ec - ac))
					missing_slots += list(list("cell" = ck, "slot" = s["slot"], "part" = s["part"], "material" = s["material"], "skin" = s["skin"]))
			else if (ac > ec)
				var/list/s = act_sample[sig]
				for (var/k in 1 to (ac - ec))
					extra_slots += list(list("cell" = ck, "slot" = s["slot"], "part" = s["part"], "material" = s["material"], "skin" = s["skin"]))

	// Compare bus nodes.
	var/list/exp_nodes = list()
	if (islist(bus_nodes))
		for (var/list/nr in bus_nodes)
			if (islist(nr) && nr["bus"] && nr["id"])
				exp_nodes[assembly_bus_node_key(nr["bus"], nr["id"])] = nr
	var/list/act_nodes = list()
	if (live && islist(live.bus_nodes))
		for (var/list/nr in live.bus_nodes)
			if (islist(nr) && nr["bus"] && nr["id"])
				act_nodes[assembly_bus_node_key(nr["bus"], nr["id"])] = nr
	var/list/all_nkeys = list()
	for (var/nk in exp_nodes)
		all_nkeys |= nk
	for (var/nk in act_nodes)
		all_nkeys |= nk
	for (var/nk in assembly_sort_texts(all_nkeys))
		var/list/en = exp_nodes[nk]
		var/list/an = act_nodes[nk]
		if (en && !an)
			missing_buses += list(list("kind" = "node", "bus" = en["bus"], "id" = en["id"]))
		else if (!en && an)
			extra_buses += list(list("kind" = "node", "bus" = an["bus"], "id" = an["id"]))
		else if (an && an["damaged"])
			damaged_buses += list(list("kind" = "node", "bus" = an["bus"], "id" = an["id"]))

	// Compare bus edges.
	var/list/exp_edges = list()
	if (islist(bus_edges))
		for (var/list/er in bus_edges)
			if (islist(er) && er["bus"] && er["from"] && er["to"])
				var/eid = er["id"] || assembly_bus_edge_id(er["bus"], er["from"], er["to"], er["directed"] ? TRUE : FALSE)
				exp_edges[eid] = er
	var/list/act_edges = list()
	if (live && islist(live.bus_edges))
		for (var/list/er in live.bus_edges)
			if (islist(er) && er["bus"] && er["from"] && er["to"])
				var/eid = er["id"] || assembly_bus_edge_id(er["bus"], er["from"], er["to"], er["directed"] ? TRUE : FALSE)
				act_edges[eid] = er
	var/list/all_ekeys = list()
	for (var/ek in exp_edges)
		all_ekeys |= ek
	for (var/ek in act_edges)
		all_ekeys |= ek
	for (var/ek in assembly_sort_texts(all_ekeys))
		var/list/ee = exp_edges[ek]
		var/list/ae = act_edges[ek]
		if (ee && !ae)
			missing_buses += list(list("kind" = "edge", "bus" = ee["bus"], "id" = ek))
		else if (!ee && ae)
			extra_buses += list(list("kind" = "edge", "bus" = ae["bus"], "id" = ek))
		else if (ae && ae["severed"])
			damaged_buses += list(list("kind" = "edge", "bus" = ae["bus"], "id" = ek))

	if (owned_live && live)
		qdel(live)

	var/missing_total = missing_cells.len + missing_edges.len + missing_slots.len + missing_buses.len
	var/extra_total = extra_cells.len + extra_edges.len + extra_slots.len + extra_buses.len
	var/changed_total = changed_bases.len + changed_edges.len + changed_roofs.len + changed_undercarriages.len
	var/damaged_total = damaged_buses.len
	var/total = missing_total + extra_total + changed_total + damaged_total

	return list(
		"identical" = (total == 0),
		"missing_cells" = missing_cells,
		"extra_cells" = extra_cells,
		"changed_bases" = changed_bases,
		"missing_edges" = missing_edges,
		"extra_edges" = extra_edges,
		"changed_edges" = changed_edges,
		"changed_roofs" = changed_roofs,
		"changed_undercarriages" = changed_undercarriages,
		"missing_slots" = missing_slots,
		"extra_slots" = extra_slots,
		"missing_buses" = missing_buses,
		"extra_buses" = extra_buses,
		"damaged_buses" = damaged_buses,
		"summary" = list(
			"missing" = missing_total,
			"extra" = extra_total,
			"changed" = changed_total,
			"damaged" = damaged_total,
			"total" = total,
		),
	)

// ---------------------------------------------------------------------------
// Global codec helpers

/// Encodes BP into canonical C13ASM/2 text, or returns null if BP is invalid.
/proc/assembly_blueprint_encode(datum/assembly_blueprint/BP)
	if (!istype(BP) || QDELETED(BP))
		return null
	return BP.encode()

/// Decodes a canonical C13ASM/2 string into a new /datum/assembly_blueprint, or null on error.
/// When errors is passed as a list, appends human-readable validation failure messages to it.
/proc/assembly_blueprint_decode(code, list/errors = null)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_blueprint // checked by DreamChecker; nothing at compile time
#endif
	if (!istext(code) || !length(code))
		if (islist(errors))
			errors += "Empty blueprint code."
		return null
	var/trimmed = trim(code)
	var/prefix = "[ASSEMBLY_BLUEPRINT_PREFIX]:"
	var/plen = length(prefix)
	if (copytext(trimmed, 1, plen + 1) != prefix)
		if (islist(errors))
			errors += "Blueprint code must start with [prefix]."
		return null
	var/rest = copytext(trimmed, plen + 1)
	var/sep = findtext(rest, ":")
	if (sep != 9)
		if (islist(errors))
			errors += "Malformed blueprint checksum header."
		return null
	var/check = lowertext(copytext(rest, 1, sep))
	var/payload = copytext(rest, sep + 1)
	if (!length(payload))
		if (islist(errors))
			errors += "Empty blueprint payload."
		return null
	if (copytext(md5(payload), 1, 9) != check)
		if (islist(errors))
			errors += "Blueprint checksum mismatch."
		return null
	var/decoded = null
	try
		decoded = json_decode(payload)
	catch
		if (islist(errors))
			errors += "Malformed blueprint JSON."
		return null
	var/datum/assembly_blueprint/BP = new
	if (!BP.from_list(decoded, errors))
		qdel(BP)
		return null
	return BP
