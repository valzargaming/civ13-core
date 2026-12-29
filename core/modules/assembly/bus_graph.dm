// Typed internal bus graph (/datum/assembly_bus_graph) for multi-component assemblies.
// Supports power, fuel, torque, fluid, signal, and structural load buses with directed or
// undirected edges, reachability, shortest path, max-flow, load/balance analysis, and damage
// severing by node, edge, or 3D local cell coordinate.

#define ASSEMBLY_BUS_INF_CAP 1000000000

/// Returns a fresh list of the six standard Assembly Core bus types.
/proc/assembly_default_bus_types()
	return list(
		ASSEMBLY_BUS_POWER,
		ASSEMBLY_BUS_FUEL,
		ASSEMBLY_BUS_TORQUE,
		ASSEMBLY_BUS_FLUID,
		ASSEMBLY_BUS_SIGNAL,
		ASSEMBLY_BUS_LOAD,
	)

/// Canonical internal lookup key for a node inside a bus graph.
/proc/assembly_bus_node_key(bus_type, id)
	return "[bus_type]:[id]"

/// Canonical default edge id for a bus edge.
/proc/assembly_bus_edge_id(bus_type, from_id, to_id, directed = FALSE)
	if (!directed && sorttextEx(from_id, to_id) < 0)
		return "[bus_type]:[to_id]--[from_id]"
	return "[bus_type]:[from_id][directed ? "->" : "--"][to_id]"

// ---------------------------------------------------------------------------
// Bus node and edge datums

/datum/assembly_bus_node
	var/bus_type = ASSEMBLY_BUS_POWER
	var/id = null
	var/cell_key = null // optional "lx,ly,storey" anchor for cell-level damage severing
	var/supply = 0
	var/demand = 0
	var/enabled = TRUE
	var/damaged = FALSE
	var/list/meta = null

/datum/assembly_bus_node/Destroy(force = FALSE)
	meta = null
	return ..()

/// TRUE when this node can conduct or serve on its bus.
/datum/assembly_bus_node/proc/is_active()
	return enabled && !damaged && !QDELETED(src)

/// Pure-scalar serialization suitable for blueprints and saves.
/datum/assembly_bus_node/proc/to_list()
	var/list/out = list(
		"bus" = bus_type,
		"id" = id,
	)
	if (supply)
		out["supply"] = supply
	if (demand)
		out["demand"] = demand
	if (cell_key)
		out["cell"] = cell_key
	if (!enabled)
		out["enabled"] = FALSE
	if (damaged)
		out["damaged"] = TRUE
	if (islist(meta) && meta.len)
		out["meta"] = meta.Copy()
	return out

/datum/assembly_bus_edge
	var/id = null
	var/bus_type = ASSEMBLY_BUS_POWER
	var/from_id = null
	var/to_id = null
	var/directed = FALSE
	var/capacity = 0 // <= 0 means unlimited (ASSEMBLY_BUS_INF_CAP)
	var/loss = 0 // fractional attenuation 0..1 applied to edge throughput
	var/enabled = TRUE
	var/severed = FALSE
	var/list/via_cells = null // optional list of "lx,ly,storey" keys traversed by this conduit

/datum/assembly_bus_edge/Destroy(force = FALSE)
	via_cells = null
	return ..()

/// TRUE when this edge currently conducts.
/datum/assembly_bus_edge/proc/is_active()
	return enabled && !severed && !QDELETED(src)

/// Effective flow capacity along this edge, accounting for fractional loss.
/datum/assembly_bus_edge/proc/effective_capacity()
	if (!is_active())
		return 0
	var/keep = 1 - clamp(isnum(loss) ? loss : 0, 0, 1)
	if (keep <= 0)
		return 0
	if (!isnum(capacity) || capacity <= 0)
		return ASSEMBLY_BUS_INF_CAP
	return capacity * keep

/// Pure-scalar serialization suitable for blueprints and saves.
/datum/assembly_bus_edge/proc/to_list()
	var/list/out = list(
		"bus" = bus_type,
		"from" = from_id,
		"to" = to_id,
	)
	if (directed)
		out["directed"] = TRUE
	if (capacity > 0)
		out["capacity"] = capacity
	if (loss > 0)
		out["loss"] = loss
	if (islist(via_cells) && via_cells.len)
		out["via"] = via_cells.Copy()
	if (id && id != assembly_bus_edge_id(bus_type, from_id, to_id, directed))
		out["id"] = id
	if (!enabled)
		out["enabled"] = FALSE
	if (severed)
		out["severed"] = TRUE
	return out

// ---------------------------------------------------------------------------
// Bus graph

/datum/assembly_bus_graph
	// "[bus_type]:[id]" -> /datum/assembly_bus_node
	var/list/nodes = null
	// edge_id -> /datum/assembly_bus_edge
	var/list/edges = null
	// "[bus_type]:[id]" -> list of incident /datum/assembly_bus_edge usable outgoing from that node
	var/list/adj_out = null
	// cell_key -> list of /datum/assembly_bus_node and /datum/assembly_bus_edge touching that cell
	var/list/by_cell = null
	var/revision = 0

/datum/assembly_bus_graph/Destroy(force = FALSE)
	clear(TRUE)
	return ..()

/// Removes and destroys all nodes and edges in the graph.
/datum/assembly_bus_graph/proc/clear(silent = FALSE)
	if (edges)
		var/list/old_edges = edges
		edges = null
		for (var/eid in old_edges)
			var/datum/assembly_bus_edge/E = old_edges[eid]
			if (!QDELETED(E))
				qdel(E)
	if (nodes)
		var/list/old_nodes = nodes
		nodes = null
		for (var/nk in old_nodes)
			var/datum/assembly_bus_node/N = old_nodes[nk]
			if (!QDELETED(N))
				qdel(N)
	adj_out = null
	by_cell = null
	if (!silent)
		_mutated("bus_cleared", null)

/datum/assembly_bus_graph/proc/_mutated(reason, detail)
	revision++
	SEND_SIGNAL(src, COMSIG_ASSEMBLY_MUTATED, reason, detail)

/datum/assembly_bus_graph/proc/_index_cell(cell_key, datum/entry)
	if (!istext(cell_key) || !length(cell_key) || !entry)
		return
	LAZYINITLIST(by_cell)
	var/list/bucket = by_cell[cell_key]
	if (!bucket)
		bucket = list()
		by_cell[cell_key] = bucket
	if (!(entry in bucket))
		bucket += entry

/datum/assembly_bus_graph/proc/_unindex_cell(cell_key, datum/entry)
	if (!by_cell || !istext(cell_key) || !islist(by_cell[cell_key]))
		return
	var/list/bucket = by_cell[cell_key]
	bucket -= entry
	if (!bucket.len)
		LAZYREMOVE(by_cell, cell_key)

/datum/assembly_bus_graph/proc/_index_adj(node_key, datum/assembly_bus_edge/E)
	LAZYINITLIST(adj_out)
	var/list/bucket = adj_out[node_key]
	if (!bucket)
		bucket = list()
		adj_out[node_key] = bucket
	if (!(E in bucket))
		bucket += E

/datum/assembly_bus_graph/proc/_unindex_adj(node_key, datum/assembly_bus_edge/E)
	if (!adj_out || !islist(adj_out[node_key]))
		return
	var/list/bucket = adj_out[node_key]
	bucket -= E
	if (!bucket.len)
		LAZYREMOVE(adj_out, node_key)

/// Adds or updates a typed bus node. Returns the /datum/assembly_bus_node or null on invalid args.
/datum/assembly_bus_graph/proc/add_node(bus_type, id, supply = 0, demand = 0, cell_key = null, enabled = TRUE, list/meta = null, damaged = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_bus_node // checked by DreamChecker; nothing at compile time
#endif
	if (!istext(bus_type) || !length(bus_type) || !istext(id) || !length(id))
		return null
	var/nkey = assembly_bus_node_key(bus_type, id)
	var/datum/assembly_bus_node/N = nodes ? nodes[nkey] : null
	if (N)
		if (N.cell_key && N.cell_key != cell_key)
			_unindex_cell(N.cell_key, N)
	else
		N = new /datum/assembly_bus_node
		N.bus_type = bus_type
		N.id = id
		LAZYSET(nodes, nkey, N)
	N.supply = isnum(supply) ? max(0, supply) : 0
	N.demand = isnum(demand) ? max(0, demand) : 0
	N.cell_key = (istext(cell_key) && length(cell_key)) ? cell_key : null
	N.enabled = enabled ? TRUE : FALSE
	N.damaged = damaged ? TRUE : FALSE
	N.meta = islist(meta) ? meta.Copy() : null
	if (N.cell_key)
		_index_cell(N.cell_key, N)
	_mutated("bus_node_added", nkey)
	return N

/// Returns the node for (bus_type, id), or null.
/datum/assembly_bus_graph/proc/get_node(bus_type, id)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_bus_node // checked by DreamChecker; nothing at compile time
#endif
	if (!nodes || !istext(bus_type) || !istext(id))
		return null
	return nodes[assembly_bus_node_key(bus_type, id)]

/// Removes a node and every edge incident to it. Returns TRUE if the node existed.
/datum/assembly_bus_graph/proc/remove_node(bus_type, id)
	var/datum/assembly_bus_node/N = get_node(bus_type, id)
	if (!N)
		return FALSE
	var/nkey = assembly_bus_node_key(bus_type, id)
	if (edges)
		var/list/to_remove = list()
		for (var/eid in edges)
			var/datum/assembly_bus_edge/E = edges[eid]
			if (E && E.bus_type == bus_type && (E.from_id == id || E.to_id == id))
				to_remove += eid
		for (var/eid in to_remove)
			remove_edge(eid, TRUE)
	if (N.cell_key)
		_unindex_cell(N.cell_key, N)
	LAZYREMOVE(nodes, nkey)
	qdel(N)
	_mutated("bus_node_removed", nkey)
	return TRUE

/// Updates optional mutable fields on an existing node. Returns TRUE if found.
/datum/assembly_bus_graph/proc/set_node_state(bus_type, id, enabled = null, damaged = null, supply = null, demand = null)
	var/datum/assembly_bus_node/N = get_node(bus_type, id)
	if (!N)
		return FALSE
	var/changed = FALSE
	if (!isnull(enabled) && N.enabled != (enabled ? TRUE : FALSE))
		N.enabled = enabled ? TRUE : FALSE
		changed = TRUE
	if (!isnull(damaged) && N.damaged != (damaged ? TRUE : FALSE))
		N.damaged = damaged ? TRUE : FALSE
		changed = TRUE
	if (isnum(supply) && N.supply != max(0, supply))
		N.supply = max(0, supply)
		changed = TRUE
	if (isnum(demand) && N.demand != max(0, demand))
		N.demand = max(0, demand)
		changed = TRUE
	if (changed)
		_mutated("bus_node_state", assembly_bus_node_key(bus_type, id))
	return TRUE

/// Adds or replaces an edge between from_id and to_id on bus_type. Missing endpoint nodes are
/// auto-created with 0 supply/demand so blueprint loading works in any order.
/datum/assembly_bus_graph/proc/add_edge(bus_type, from_id, to_id, directed = FALSE, capacity = 0, loss = 0, list/via_cells = null, edge_id = null, enabled = TRUE, severed = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_bus_edge // checked by DreamChecker; nothing at compile time
#endif
	if (!istext(bus_type) || !length(bus_type) || !istext(from_id) || !length(from_id) || !istext(to_id) || !length(to_id))
		return null
	if (from_id == to_id)
		return null
	if (!directed && sorttextEx(from_id, to_id) < 0)
		var/tmp_id = from_id
		from_id = to_id
		to_id = tmp_id
	if (!get_node(bus_type, from_id))
		add_node(bus_type, from_id)
	if (!get_node(bus_type, to_id))
		add_node(bus_type, to_id)
	var/eid = (istext(edge_id) && length(edge_id)) ? edge_id : assembly_bus_edge_id(bus_type, from_id, to_id, directed)
	if (edges && edges[eid])
		remove_edge(eid, TRUE)
	var/datum/assembly_bus_edge/E = new /datum/assembly_bus_edge
	E.id = eid
	E.bus_type = bus_type
	E.from_id = from_id
	E.to_id = to_id
	E.directed = directed ? TRUE : FALSE
	E.capacity = isnum(capacity) ? max(0, capacity) : 0
	E.loss = isnum(loss) ? clamp(loss, 0, 1) : 0
	E.enabled = enabled ? TRUE : FALSE
	E.severed = severed ? TRUE : FALSE
	if (islist(via_cells) && via_cells.len)
		E.via_cells = list()
		for (var/ck in via_cells)
			if (istext(ck) && length(ck) && !(ck in E.via_cells))
				E.via_cells += ck
				_index_cell(ck, E)
	LAZYSET(edges, eid, E)
	var/from_key = assembly_bus_node_key(bus_type, from_id)
	var/to_key = assembly_bus_node_key(bus_type, to_id)
	_index_adj(from_key, E)
	if (!E.directed)
		_index_adj(to_key, E)
	_mutated("bus_edge_added", eid)
	return E

/// Returns the edge with edge_id, or null.
/datum/assembly_bus_graph/proc/get_edge(edge_id)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_bus_edge // checked by DreamChecker; nothing at compile time
#endif
	return (edges && istext(edge_id)) ? edges[edge_id] : null

/// Removes an edge by id. Returns TRUE if it existed.
/datum/assembly_bus_graph/proc/remove_edge(edge_id, silent = FALSE)
	var/datum/assembly_bus_edge/E = get_edge(edge_id)
	if (!E)
		return FALSE
	var/from_key = assembly_bus_node_key(E.bus_type, E.from_id)
	var/to_key = assembly_bus_node_key(E.bus_type, E.to_id)
	_unindex_adj(from_key, E)
	if (!E.directed)
		_unindex_adj(to_key, E)
	if (E.via_cells)
		for (var/ck in E.via_cells)
			_unindex_cell(ck, E)
	LAZYREMOVE(edges, edge_id)
	qdel(E)
	if (!silent)
		_mutated("bus_edge_removed", edge_id)
	return TRUE

/// Updates optional mutable fields on an existing edge. Returns TRUE if found.
/datum/assembly_bus_graph/proc/set_edge_state(edge_id, enabled = null, severed = null, capacity = null)
	var/datum/assembly_bus_edge/E = get_edge(edge_id)
	if (!E)
		return FALSE
	var/changed = FALSE
	if (!isnull(enabled) && E.enabled != (enabled ? TRUE : FALSE))
		E.enabled = enabled ? TRUE : FALSE
		changed = TRUE
	if (!isnull(severed) && E.severed != (severed ? TRUE : FALSE))
		E.severed = severed ? TRUE : FALSE
		changed = TRUE
	if (isnum(capacity) && E.capacity != max(0, capacity))
		E.capacity = max(0, capacity)
		changed = TRUE
	if (changed)
		_mutated("bus_edge_state", edge_id)
	return TRUE

/// Severs an edge (marks it damaged/non-conducting).
/datum/assembly_bus_graph/proc/sever_edge(edge_id)
	return set_edge_state(edge_id, null, TRUE)

/// Repairs a severed edge.
/datum/assembly_bus_graph/proc/repair_edge(edge_id)
	return set_edge_state(edge_id, null, FALSE)

/// Marks a node damaged (non-conducting).
/datum/assembly_bus_graph/proc/sever_node(bus_type, id)
	return set_node_state(bus_type, id, null, TRUE)

/// Repairs a damaged node.
/datum/assembly_bus_graph/proc/repair_node(bus_type, id)
	return set_node_state(bus_type, id, null, FALSE)

/// Severs every node anchored in cell_key and every edge routed through cell_key
/// (optionally filtered to one bus_type). Returns the number of nodes and edges newly severed.
/datum/assembly_bus_graph/proc/sever_cell(cell_key, bus_type = null)
	if (!by_cell || !istext(cell_key) || !islist(by_cell[cell_key]))
		return 0
	var/affected = 0
	for (var/datum/entry in by_cell[cell_key])
		if (istype(entry, /datum/assembly_bus_node))
			var/datum/assembly_bus_node/N = entry
			if ((!bus_type || N.bus_type == bus_type) && !N.damaged)
				N.damaged = TRUE
				affected++
		else if (istype(entry, /datum/assembly_bus_edge))
			var/datum/assembly_bus_edge/E = entry
			if ((!bus_type || E.bus_type == bus_type) && !E.severed)
				E.severed = TRUE
				affected++
	if (affected)
		_mutated("bus_cell_severed", cell_key)
	return affected

/// Repairs every damaged node and severed edge anchored in or routed through cell_key.
/// Returns the number of nodes and edges repaired.
/datum/assembly_bus_graph/proc/repair_cell(cell_key, bus_type = null)
	if (!by_cell || !istext(cell_key) || !islist(by_cell[cell_key]))
		return 0
	var/affected = 0
	for (var/datum/entry in by_cell[cell_key])
		if (istype(entry, /datum/assembly_bus_node))
			var/datum/assembly_bus_node/N = entry
			if ((!bus_type || N.bus_type == bus_type) && N.damaged)
				N.damaged = FALSE
				affected++
		else if (istype(entry, /datum/assembly_bus_edge))
			var/datum/assembly_bus_edge/E = entry
			if ((!bus_type || E.bus_type == bus_type) && E.severed)
				E.severed = FALSE
				affected++
	if (affected)
		_mutated("bus_cell_repaired", cell_key)
	return affected

/// Returns the deterministic list of active node ids reachable from start_id on bus_type.
/datum/assembly_bus_graph/proc/reachable_from(bus_type, start_id)
	var/list/found = list()
	var/datum/assembly_bus_node/start = get_node(bus_type, start_id)
	if (!start || !start.is_active())
		return found
	var/list/queue = list(start_id)
	var/list/seen = list()
	seen[start_id] = TRUE
	var/head = 1
	while (head <= queue.len)
		var/cur = queue[head++]
		found += cur
		var/list/out_edges = adj_out ? adj_out[assembly_bus_node_key(bus_type, cur)] : null
		if (!islist(out_edges))
			continue
		for (var/datum/assembly_bus_edge/E in out_edges)
			if (!E.is_active())
				continue
			var/next_id = (E.from_id == cur) ? E.to_id : E.from_id
			if (seen[next_id])
				continue
			var/datum/assembly_bus_node/next_node = get_node(bus_type, next_id)
			if (!next_node || !next_node.is_active())
				continue
			seen[next_id] = TRUE
			queue += next_id
	return found

/// TRUE when to_id is reachable from from_id along active nodes and edges of bus_type.
/datum/assembly_bus_graph/proc/can_reach(bus_type, from_id, to_id)
	if (!istext(from_id) || !istext(to_id))
		return FALSE
	return (to_id in reachable_from(bus_type, from_id)) ? TRUE : FALSE

/// Returns the shortest active path of node ids from from_id to to_id on bus_type, or null.
/datum/assembly_bus_graph/proc/shortest_path(bus_type, from_id, to_id)
	var/datum/assembly_bus_node/start = get_node(bus_type, from_id)
	var/datum/assembly_bus_node/goal = get_node(bus_type, to_id)
	if (!start || !goal || !start.is_active() || !goal.is_active())
		return null
	if (from_id == to_id)
		return list(from_id)
	var/list/queue = list(from_id)
	var/list/prev = list()
	prev[from_id] = ""
	var/head = 1
	while (head <= queue.len)
		var/cur = queue[head++]
		var/list/out_edges = adj_out ? adj_out[assembly_bus_node_key(bus_type, cur)] : null
		if (!islist(out_edges))
			continue
		for (var/datum/assembly_bus_edge/E in out_edges)
			if (!E.is_active())
				continue
			var/next_id = (E.from_id == cur) ? E.to_id : E.from_id
			if (!isnull(prev[next_id]))
				continue
			var/datum/assembly_bus_node/next_node = get_node(bus_type, next_id)
			if (!next_node || !next_node.is_active())
				continue
			prev[next_id] = cur
			if (next_id == to_id)
				var/list/rev = list(to_id)
				var/walk = cur
				while (walk != "")
					rev += walk
					walk = prev[walk]
				var/list/path = list()
				for (var/i = rev.len; i >= 1; i--)
					path += rev[i]
				return path
			queue += next_id
	return null

/// Computes maximum flow from source_id to sink_id on bus_type using Edmonds-Karp over active
/// nodes and edges (using each edge's effective_capacity()). Pass cap_by_supply = TRUE to cap
/// flow at source.supply.
/datum/assembly_bus_graph/proc/max_flow(bus_type, source_id, sink_id, cap_by_supply = FALSE)
	var/datum/assembly_bus_node/src_node = get_node(bus_type, source_id)
	var/datum/assembly_bus_node/snk_node = get_node(bus_type, sink_id)
	if (!src_node || !snk_node || !src_node.is_active() || !snk_node.is_active())
		return 0
	if (source_id == sink_id)
		return cap_by_supply ? src_node.supply : ASSEMBLY_BUS_INF_CAP
	var/supply_cap = cap_by_supply ? src_node.supply : ASSEMBLY_BUS_INF_CAP
	if (supply_cap <= 0)
		return 0
	// Build residual capacity map: "u->v" -> remaining capacity, and adjacency list of neighbor ids.
	var/list/res = list()
	var/list/neighbors = list()
	if (edges)
		for (var/eid in edges)
			var/datum/assembly_bus_edge/E = edges[eid]
			if (!E || E.bus_type != bus_type || !E.is_active())
				continue
			var/datum/assembly_bus_node/u = get_node(bus_type, E.from_id)
			var/datum/assembly_bus_node/v = get_node(bus_type, E.to_id)
			if (!u || !v || !u.is_active() || !v.is_active())
				continue
			var/cap = E.effective_capacity()
			if (cap <= 0)
				continue
			var/fwd = "[E.from_id]->[E.to_id]"
			var/rev = "[E.to_id]->[E.from_id]"
			res[fwd] = min(ASSEMBLY_BUS_INF_CAP, (res[fwd] || 0) + cap)
			if (!E.directed)
				res[rev] = min(ASSEMBLY_BUS_INF_CAP, (res[rev] || 0) + cap)
			else if (isnull(res[rev]))
				res[rev] = 0
			LAZYINITLIST(neighbors[E.from_id])
			if (!(E.to_id in neighbors[E.from_id]))
				neighbors[E.from_id] += E.to_id
			LAZYINITLIST(neighbors[E.to_id])
			if (!(E.from_id in neighbors[E.to_id]))
				neighbors[E.to_id] += E.from_id
	var/total = 0
	while (total < supply_cap)
		// BFS for an augmenting path in the residual network.
		var/list/queue = list(source_id)
		var/list/parent_of = list()
		parent_of[source_id] = ""
		var/head = 1
		var/found = FALSE
		while (head <= queue.len && !found)
			var/cur = queue[head++]
			var/list/nbs = neighbors[cur]
			if (!islist(nbs))
				continue
			for (var/nxt in nbs)
				if (!isnull(parent_of[nxt]))
					continue
				if ((res["[cur]->[nxt]"] || 0) <= 0)
					continue
				parent_of[nxt] = cur
				if (nxt == sink_id)
					found = TRUE
					break
				queue += nxt
		if (!found)
			break
		var/bottle = supply_cap - total
		var/walk = sink_id
		while (walk != source_id)
			var/p = parent_of[walk]
			var/avail = res["[p]->[walk]"] || 0
			if (avail < bottle)
				bottle = avail
			walk = p
		if (bottle <= 0)
			break
		walk = sink_id
		while (walk != source_id)
			var/p = parent_of[walk]
			res["[p]->[walk]"] = max(0, (res["[p]->[walk]"] || 0) - bottle)
			res["[walk]->[p]"] = min(ASSEMBLY_BUS_INF_CAP, (res["[walk]->[p]"] || 0) + bottle)
			walk = p
		total += bottle
	return total

/// Evaluates supply, demand, reachability, and overload status across bus_type.
/// Returns a pure-scalar summary associative list.
/datum/assembly_bus_graph/proc/bus_balance(bus_type)
	var/active_nodes = 0
	var/damaged_nodes = 0
	var/total_supply = 0
	var/total_demand = 0
	var/edge_count = 0
	var/severed_edges = 0
	var/list/suppliers = list()
	var/list/consumers = list()
	if (nodes)
		var/list/nkeys = list()
		for (var/nk in nodes)
			var/datum/assembly_bus_node/N = nodes[nk]
			if (N && N.bus_type == bus_type)
				nkeys += nk
		for (var/nk in assembly_sort_texts(nkeys))
			var/datum/assembly_bus_node/N = nodes[nk]
			if (N.damaged)
				damaged_nodes++
			if (!N.is_active())
				continue
			active_nodes++
			if (N.supply > 0)
				total_supply += N.supply
				suppliers += N.id
			if (N.demand > 0)
				total_demand += N.demand
				consumers += N.id
	if (edges)
		for (var/eid in edges)
			var/datum/assembly_bus_edge/E = edges[eid]
			if (!E || E.bus_type != bus_type)
				continue
			edge_count++
			if (E.severed)
				severed_edges++
	// Solve multi-source / multi-sink maximum flow in one pass so shared trunk bottlenecks
	// are never double-counted across consumers. Internal keys use "n:<id>" so no user node id
	// can collide with "__SRC__" or "__SNK__".
	var/served_demand = 0
	var/list/unserved_nodes = list()
	var/overloaded = FALSE
	if (consumers.len && !suppliers.len)
		unserved_nodes = consumers.Copy()
		overloaded = TRUE
	else if (consumers.len && suppliers.len)
		var/super_src = "__SRC__"
		var/super_snk = "__SNK__"
		var/list/res = list()
		var/list/neighbors = list()
		for (var/sid in suppliers)
			var/datum/assembly_bus_node/SN = get_node(bus_type, sid)
			var/ks = "n:[sid]"
			res["[super_src]->[ks]"] = SN.supply
			res["[ks]->[super_src]"] = 0
			LAZYINITLIST(neighbors[super_src])
			neighbors[super_src] += ks
			LAZYINITLIST(neighbors[ks])
			neighbors[ks] += super_src
		for (var/cid in consumers)
			var/datum/assembly_bus_node/CN = get_node(bus_type, cid)
			var/kc = "n:[cid]"
			res["[kc]->[super_snk]"] = CN.demand
			res["[super_snk]->[kc]"] = 0
			LAZYINITLIST(neighbors[kc])
			neighbors[kc] += super_snk
			LAZYINITLIST(neighbors[super_snk])
			neighbors[super_snk] += kc
		if (edges)
			var/list/ekeys = list()
			for (var/eid in edges)
				var/datum/assembly_bus_edge/E = edges[eid]
				if (E && E.bus_type == bus_type && E.is_active())
					ekeys += eid
			for (var/eid in assembly_sort_texts(ekeys))
				var/datum/assembly_bus_edge/E = edges[eid]
				var/datum/assembly_bus_node/u = get_node(bus_type, E.from_id)
				var/datum/assembly_bus_node/v = get_node(bus_type, E.to_id)
				if (!u || !v || !u.is_active() || !v.is_active())
					continue
				var/cap = E.effective_capacity()
				if (cap <= 0)
					continue
				var/ku = "n:[E.from_id]"
				var/kv = "n:[E.to_id]"
				var/fwd = "[ku]->[kv]"
				var/rev = "[kv]->[ku]"
				res[fwd] = min(ASSEMBLY_BUS_INF_CAP, (res[fwd] || 0) + cap)
				if (!E.directed)
					res[rev] = min(ASSEMBLY_BUS_INF_CAP, (res[rev] || 0) + cap)
				else if (isnull(res[rev]))
					res[rev] = 0
				LAZYINITLIST(neighbors[ku])
				if (!(kv in neighbors[ku]))
					neighbors[ku] += kv
				LAZYINITLIST(neighbors[kv])
				if (!(ku in neighbors[kv]))
					neighbors[kv] += ku
		// Edmonds-Karp augmenting-path loop from super_src to super_snk.
		// Theoretical upper bound is O(V * E); enforce an explicit finite cap so
		// floating-point residual drift cannot spin indefinitely.
		var/max_augments = max(64, (neighbors.len + 2) * max(1, edge_count + neighbors.len + 2))
		for (var/augment_iter = 0, augment_iter < max_augments, augment_iter++)
			var/list/queue = list(super_src)
			var/list/parent_of = list()
			parent_of[super_src] = ""
			var/head = 1
			var/found = FALSE
			while (head <= queue.len && !found)
				var/cur = queue[head++]
				var/list/nbs = neighbors[cur]
				if (!islist(nbs))
					continue
				for (var/nxt in nbs)
					if (!isnull(parent_of[nxt]))
						continue
					if ((res["[cur]->[nxt]"] || 0) <= 0)
						continue
					parent_of[nxt] = cur
					if (nxt == super_snk)
						found = TRUE
						break
					queue += nxt
			if (!found)
				break
			var/bottle = ASSEMBLY_BUS_INF_CAP
			var/walk = super_snk
			var/walk_steps = 0
			var/max_walk_steps = neighbors.len + 2
			while (walk != super_src && walk_steps++ < max_walk_steps)
				var/p = parent_of[walk]
				if (!p)
					bottle = 0
					break
				var/avail = res["[p]->[walk]"] || 0
				if (avail < bottle)
					bottle = avail
				walk = p
			if (bottle <= 0 || walk != super_src)
				break
			walk = super_snk
			walk_steps = 0
			while (walk != super_src && walk_steps++ < max_walk_steps)
				var/p = parent_of[walk]
				if (!p)
					break
				res["[p]->[walk]"] = max(0, (res["[p]->[walk]"] || 0) - bottle)
				res["[walk]->[p]"] = min(ASSEMBLY_BUS_INF_CAP, (res["[walk]->[p]"] || 0) + bottle)
				walk = p
		for (var/cid in consumers)
			var/datum/assembly_bus_node/CN = get_node(bus_type, cid)
			var/got = res["[super_snk]->n:[cid]"] || 0
			served_demand += got
			if (got + 0.0001 < CN.demand)
				unserved_nodes += cid
				overloaded = TRUE
	return list(
		"bus_type" = bus_type,
		"nodes" = active_nodes,
		"damaged_nodes" = damaged_nodes,
		"edges" = edge_count,
		"severed_edges" = severed_edges,
		"total_supply" = total_supply,
		"total_demand" = total_demand,
		"served_demand" = served_demand,
		"unserved_nodes" = unserved_nodes,
		"overloaded" = overloaded,
		"ratio" = total_demand > 0 ? clamp(served_demand / total_demand, 0, 1) : 1,
	)

/// Returns the deterministic sorted list of bus types present in this graph.
/datum/assembly_bus_graph/proc/bus_types()
	var/list/seen = list()
	if (nodes)
		for (var/nk in nodes)
			var/datum/assembly_bus_node/N = nodes[nk]
			if (N && N.bus_type && !(N.bus_type in seen))
				seen += N.bus_type
	if (edges)
		for (var/eid in edges)
			var/datum/assembly_bus_edge/E = edges[eid]
			if (E && E.bus_type && !(E.bus_type in seen))
				seen += E.bus_type
	return assembly_sort_texts(seen)

/// Returns a deterministic list of fault codes across all buses in this graph.
/datum/assembly_bus_graph/proc/faults()
	var/list/out = list()
	if (nodes)
		var/list/nkeys = list()
		for (var/nk in nodes)
			nkeys += nk
		for (var/nk in assembly_sort_texts(nkeys))
			var/datum/assembly_bus_node/N = nodes[nk]
			if (N && N.damaged)
				out += "damaged_bus_node:[N.bus_type]:[N.id]"
	if (edges)
		var/list/ekeys = list()
		for (var/ek in edges)
			ekeys += ek
		for (var/ek in assembly_sort_texts(ekeys))
			var/datum/assembly_bus_edge/E = edges[ek]
			if (E && E.severed)
				out += "severed_bus_edge:[E.bus_type]:[E.id]"
	for (var/bt in bus_types())
		var/list/bal = bus_balance(bt)
		var/list/unserved = bal["unserved_nodes"]
		if (islist(unserved))
			for (var/uid in unserved)
				out += "unserved_bus:[bt]:[uid]"
	return out

/// Serializes the graph to pure-scalar deterministic lists ("nodes", "edges").
/datum/assembly_bus_graph/proc/to_list()
	var/list/n_rows = list()
	if (nodes)
		var/list/nkeys = list()
		for (var/nk in nodes)
			nkeys += nk
		for (var/nk in assembly_sort_texts(nkeys))
			var/datum/assembly_bus_node/N = nodes[nk]
			if (N)
				n_rows += list(N.to_list())
	var/list/e_rows = list()
	if (edges)
		var/list/ekeys = list()
		for (var/ek in edges)
			ekeys += ek
		for (var/ek in assembly_sort_texts(ekeys))
			var/datum/assembly_bus_edge/E = edges[ek]
			if (E)
				e_rows += list(E.to_list())
	return list("nodes" = n_rows, "edges" = e_rows)

/// Loads pure-scalar node and edge rows produced by to_list(). Returns TRUE on valid data.
/datum/assembly_bus_graph/proc/from_list(list/data)
	if (!islist(data))
		return FALSE
	clear(TRUE)
	var/list/n_rows = data["nodes"]
	if (islist(n_rows))
		for (var/list/row in n_rows)
			if (!islist(row))
				continue
			add_node(
				row["bus"],
				row["id"],
				isnum(row["supply"]) ? row["supply"] : 0,
				isnum(row["demand"]) ? row["demand"] : 0,
				row["cell"],
				isnull(row["enabled"]) ? TRUE : (row["enabled"] ? TRUE : FALSE),
				row["meta"],
				row["damaged"] ? TRUE : FALSE,
			)
	var/list/e_rows = data["edges"]
	if (islist(e_rows))
		for (var/list/row in e_rows)
			if (!islist(row))
				continue
			add_edge(
				row["bus"],
				row["from"],
				row["to"],
				row["directed"] ? TRUE : FALSE,
				isnum(row["capacity"]) ? row["capacity"] : 0,
				isnum(row["loss"]) ? row["loss"] : 0,
				row["via"],
				row["id"],
				isnull(row["enabled"]) ? TRUE : (row["enabled"] ? TRUE : FALSE),
				row["severed"] ? TRUE : FALSE,
			)
	_mutated("bus_loaded", null)
	return TRUE

#undef ASSEMBLY_BUS_INF_CAP
