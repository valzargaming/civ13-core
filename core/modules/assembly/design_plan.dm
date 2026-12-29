// Game-neutral planning and staged-construction base datums:
//   - /datum/piece_plan: staged piece-by-piece progress and material payment accounting
//   - /datum/design_plan: polymorphic plan container with blueprint backing, validation,
//     structured figures, site/peg metadata, and COMSIG_DESIGN_PLAN_SAVED hook
//   - /datum/design_session + /proc/design_sessions(): unified lazy editing session registry
//     with bounded undo/redo history and weak viewer/plan references

// ---------------------------------------------------------------------------
// Staged piece-by-piece plan (/datum/piece_plan)

/datum/piece_plan
	var/name = "project"
	var/node = null // optional tech/research gate key checked by the game
	var/blurb = ""
	// Ordered stages: each list("name", "pieces", "cost" = material -> per piece,
	// "part" = stage subject, "verb" = unit label, "meta" = optional assoc list).
	var/list/stages = null

/datum/piece_plan/New()
	..()
	stages = list()

/datum/piece_plan/Destroy(force = FALSE)
	stages = null
	return ..()

/// Appends one stage to this plan when pieces > 0. Returns TRUE when added.
/datum/piece_plan/proc/add_stage(stage_name, pieces, list/cost = null, part = null, verb = "piece", list/stage_meta = null)
	if (!isnum(pieces) || pieces <= 0)
		return FALSE
	LAZYINITLIST(stages)
	var/list/entry = list(
		"name" = istext(stage_name) ? stage_name : "Stage [stages.len + 1]",
		"pieces" = round(pieces),
		"cost" = islist(cost) ? cost.Copy() : list(),
		"part" = part,
		"verb" = istext(verb) ? verb : "piece",
	)
	if (islist(stage_meta) && stage_meta.len)
		entry["meta"] = stage_meta.Copy()
	stages += list(entry)
	return TRUE

/// Total number of pieces across all stages of the plan.
/datum/piece_plan/proc/total_pieces()
	. = 0
	for (var/list/stage in stages)
		if (islist(stage) && isnum(stage["pieces"]))
			. += stage["pieces"]

/// TRUE when done pieces satisfy the entire plan.
/datum/piece_plan/proc/is_complete(done)
	return isnum(done) && done >= total_pieces()

/// Total materials required across all stages: material -> total amount.
/datum/piece_plan/proc/total_cost()
	var/list/totals = list()
	for (var/list/stage in stages)
		if (!islist(stage))
			continue
		var/list/cost = stage["cost"]
		var/n = isnum(stage["pieces"]) ? stage["pieces"] : 0
		if (!islist(cost) || n <= 0)
			continue
		for (var/key in cost)
			if (isnum(cost[key]))
				totals[key] = (totals[key] || 0) + cost[key] * n
	return _assembly_sorted_assoc(totals)

/// Returns list(stage_index, piece_index_in_stage) (both 1-based) for the piece after done,
/// or null when finished.
/datum/piece_plan/proc/next_piece(done)
	var/left = isnum(done) ? max(0, round(done)) : 0
	if (!islist(stages))
		return null
	for (var/i in 1 to stages.len)
		var/list/stage = stages[i]
		var/n = islist(stage) && isnum(stage["pieces"]) ? stage["pieces"] : 0
		if (left < n)
			return list(i, left + 1)
		left -= n
	return null

/// Returns the zero-based overall piece index corresponding to next = list(stage_idx, piece_idx).
/datum/piece_plan/proc/index_of(list/next)
	if (!islist(next) || next.len < 2)
		return 0
	. = next[2] - 1
	for (var/i in 1 to next[1] - 1)
		var/list/stage = stages[i]
		if (islist(stage) && isnum(stage["pieces"]))
			. += stage["pieces"]

/// Returns materials still needed for the piece after done given paid: material -> remaining.
/datum/piece_plan/proc/still_needed(done, list/paid)
	var/list/need = list()
	var/list/next = next_piece(done)
	if (!next)
		return need
	var/list/stage = stages[next[1]]
	var/list/cost = stage["cost"]
	if (!islist(cost))
		return need
	for (var/key in cost)
		var/left = cost[key] - ((islist(paid) && isnum(paid[key])) ? paid[key] : 0)
		if (left > 0)
			need[key] = left
	return _assembly_sorted_assoc(need)

/// Applies up to amount of material toward the next piece, updating paid in place.
/// Returns list("taken" = amount_consumed, "complete" = TRUE/FALSE).
/datum/piece_plan/proc/apply_payment(done, list/paid, material, amount)
	if (!istext(material) || !isnum(amount) || amount <= 0 || !islist(paid))
		return list("taken" = 0, "complete" = FALSE)
	var/list/need = still_needed(done, paid)
	var/req = need[material]
	if (!isnum(req) || req <= 0)
		return list("taken" = 0, "complete" = FALSE)
	var/taken = min(amount, req)
	paid[material] = (isnum(paid[material]) ? paid[material] : 0) + taken
	var/list/after = still_needed(done, paid)
	return list("taken" = taken, "complete" = !after.len)

/// Returns completed piece counts per stage: "stage_index" -> completed_count.
/datum/piece_plan/proc/stage_progress(done)
	var/list/out = list()
	var/left = isnum(done) ? max(0, round(done)) : 0
	if (!islist(stages))
		return out
	for (var/i in 1 to stages.len)
		var/list/stage = stages[i]
		var/n = islist(stage) && isnum(stage["pieces"]) ? stage["pieces"] : 0
		var/fit = min(left, n)
		out["[i]"] = fit
		left -= fit
	return out

/// Formats a material -> amount cost map as plain readable text ("4 steel, 2 glass").
/datum/piece_plan/proc/cost_summary_text(list/cost)
	if (!islist(cost) || !cost.len)
		return "nothing"
	var/list/parts = list()
	for (var/key in cost)
		parts += "[cost[key]] [key]"
	return jointext(parts, ", ")

/// Returns a plain progress summary for done pieces and paid materials, or null when finished.
/datum/piece_plan/proc/progress_text(done, list/paid)
	var/list/next = next_piece(done)
	if (!next)
		return null
	var/list/stage = stages[next[1]]
	return "Building [name]: [done] of [total_pieces()] pieces fitted. Stage [next[1]] of [stages.len], [stage["name"]]: next [stage["verb"]] ([next[2]] of [stage["pieces"]]) needs [cost_summary_text(still_needed(done, paid))]."

/// Pure-scalar serialization for persistence.
/datum/piece_plan/proc/to_list()
	var/list/s_rows = list()
	for (var/list/stage in stages)
		if (islist(stage))
			s_rows += list(stage.Copy())
	return list(
		"name" = name,
		"node" = node,
		"blurb" = blurb,
		"stages" = s_rows,
	)

/// Restores pure-scalar state produced by to_list().
/datum/piece_plan/proc/from_list(list/data)
	if (!islist(data))
		return FALSE
	name = istext(data["name"]) ? data["name"] : "project"
	node = data["node"]
	blurb = istext(data["blurb"]) ? data["blurb"] : ""
	stages = list()
	if (islist(data["stages"]))
		for (var/list/st in data["stages"])
			if (islist(st) && isnum(st["pieces"]) && st["pieces"] > 0)
				stages += list(st.Copy())
	return TRUE

// ---------------------------------------------------------------------------
// Polymorphic Design Plan (/datum/design_plan)

/datum/design_plan
	var/plan_id = null
	var/kind = "generic"
	var/name = "Untitled"
	var/code = ""
	var/revision = 0
	var/datum/assembly_blueprint/blueprint = null
	var/owns_blueprint = TRUE
	// Unified site / peg binding metadata (replaces per-planner peg/site var families).
	var/list/site_meta = null
	var/list/meta = null

/datum/design_plan/Destroy(force = FALSE)
	if (owns_blueprint && blueprint && !QDELETED(blueprint))
		qdel(blueprint)
	blueprint = null
	site_meta = null
	meta = null
	return ..()

/// Attaches BP as this plan's backing assembly blueprint and synchronizes code/name/revision.
/datum/design_plan/proc/set_blueprint(datum/assembly_blueprint/BP, take_ownership = TRUE)
	if (owns_blueprint && blueprint && blueprint != BP && !QDELETED(blueprint))
		qdel(blueprint)
	blueprint = BP
	owns_blueprint = take_ownership ? TRUE : FALSE
	if (istype(BP))
		name = BP.name
		code = BP.encode()
	revision++
	return TRUE

/// Returns this plan's canonical serialized design code.
/datum/design_plan/proc/export_code()
	if (blueprint && !QDELETED(blueprint))
		code = blueprint.encode()
	return code

/// Imports raw_code into this plan. Base handles canonical C13ASM/2; subtypes may handle other
/// formats while sharing the same session, validation, and save hooks.
/datum/design_plan/proc/import_code(raw_code, list/errors = null)
	if (!istext(raw_code) || !length(raw_code))
		if (islist(errors))
			errors += "Empty design code."
		return FALSE
	var/datum/assembly_blueprint/BP = assembly_blueprint_decode(raw_code, errors)
	if (!BP)
		return FALSE
	set_blueprint(BP, TRUE)
	return TRUE

/// Validates this plan and returns structured finding dicts ordered by severity:
/// list("level" = "error"|"warning"|"note", "code", "text", "cell", "storey").
/datum/design_plan/proc/validate()
	var/list/findings = list()
	if (!blueprint || QDELETED(blueprint))
		if (!length(code))
			findings += list(list("level" = "error", "code" = "empty_plan", "text" = "Plan has no blueprint or code.", "cell" = null, "storey" = 0))
		return findings
	if (!blueprint.cells || !blueprint.cells.len)
		findings += list(list("level" = "error", "code" = "empty_blueprint", "text" = "Blueprint has no cells.", "cell" = null, "storey" = 0))
	var/datum/assembly_bus_graph/G = blueprint.build_bus_graph()
	for (var/bf in G.faults())
		findings += list(list("level" = "warning", "code" = bf, "text" = "Bus fault: [bf]", "cell" = null, "storey" = 0))
	qdel(G)
	collect_validation_findings(findings)
	return findings

/// Subtype hook to append domain-specific validation findings to findings.
/datum/design_plan/proc/collect_validation_findings(list/findings)
	return

/// TRUE when validate() reports no error-level findings.
/datum/design_plan/proc/is_valid()
	for (var/list/f in validate())
		if (islist(f) && f["level"] == "error")
			return FALSE
	return TRUE

/// Returns structured pure-scalar figures for UI panels without scraping prose text.
/datum/design_plan/proc/figures(list/cost_catalog = null)
	var/list/out = list(
		"kind" = kind,
		"name" = name,
		"revision" = revision,
		"valid" = is_valid(),
	)
	if (blueprint && !QDELETED(blueprint))
		out["bounds"] = blueprint.cell_bounds()
		out["bom"] = blueprint.compile_bom(cost_catalog)
		out["stages"] = length(blueprint.compile_stages(cost_catalog))
		out["digest"] = blueprint.digest()
		var/datum/assembly/A = assembly_instantiate(blueprint)
		if (A)
			out["mass"] = A.total_mass()
			out["com"] = A.center_of_mass()
			out["capabilities"] = A.capabilities()
			qdel(A)
	return out

/// Compiles a staged /datum/piece_plan from this plan's blueprint, or null when unbacked.
/datum/design_plan/proc/compile_piece_plan(list/cost_catalog = null)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/piece_plan // checked by DreamChecker; nothing at compile time
#endif
	if (!blueprint || QDELETED(blueprint))
		return null
	return blueprint.to_piece_plan(cost_catalog)

/// Binds unified site / peg metadata to this plan.
/datum/design_plan/proc/set_site_binding(list/binding)
	site_meta = islist(binding) ? binding.Copy() : null

/// Clears any site / peg metadata on this plan.
/datum/design_plan/proc/clear_site_binding()
	site_meta = null

/// TRUE when this plan currently holds a site / peg binding.
/datum/design_plan/proc/has_site_binding()
	return islist(site_meta) && site_meta.len > 0

/// Called when this plan is saved by a session or editor. Refreshes code, increments revision,
/// and emits COMSIG_DESIGN_PLAN_SAVED so listeners update immediately without polling.
/datum/design_plan/proc/on_saved(mob/user = null)
	export_code()
	revision++
	SEND_SIGNAL(src, COMSIG_DESIGN_PLAN_SAVED, src, user)

#ifdef CORE_HAS_MFD_V2
/// Creates a read-only /datum/assembly_blueprint_preview MFD adapter for this plan's blueprint.
/datum/design_plan/proc/create_mfd_preview(list/extra_providers = null, assembly_type = /datum/assembly)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/assembly_blueprint_preview // checked by DreamChecker; nothing at compile time
#endif
	if (!blueprint || QDELETED(blueprint))
		return null
	return new /datum/assembly_blueprint_preview(blueprint, extra_providers, assembly_type)
#endif

/// Pure-scalar serialization for persistence.
/datum/design_plan/proc/to_list()
	return list(
		"plan_id" = plan_id,
		"kind" = kind,
		"name" = name,
		"code" = export_code(),
		"revision" = revision,
		"site_meta" = islist(site_meta) ? site_meta.Copy() : null,
		"meta" = islist(meta) ? meta.Copy() : null,
	)

/// Restores pure-scalar state produced by to_list().
/datum/design_plan/proc/from_list(list/data, list/errors = null)
	if (!islist(data))
		return FALSE
	plan_id = data["plan_id"]
	kind = istext(data["kind"]) ? data["kind"] : "generic"
	name = istext(data["name"]) ? data["name"] : "Untitled"
	var/list/raw_site_meta = data["site_meta"]
	site_meta = islist(raw_site_meta) ? raw_site_meta.Copy() : null
	var/list/raw_meta = data["meta"]
	meta = islist(raw_meta) ? raw_meta.Copy() : null
	var/raw_code = data["code"]
	if (istext(raw_code) && length(raw_code))
		if (copytext(raw_code, 1, length(ASSEMBLY_BLUEPRINT_PREFIX) + 2) == "[ASSEMBLY_BLUEPRINT_PREFIX]:")
			if (!import_code(raw_code, errors))
				return FALSE
		else
			code = raw_code
	if (isnum(data["revision"]))
		revision = round(data["revision"])
	return TRUE

// ---------------------------------------------------------------------------
// Unified Design Session & Lazy Registry (/datum/design_session)

var/global/design_session_registry_type = /datum/design_session_registry
var/global/datum/design_session_registry/design_session_registry_instance = null

/// Returns the global design session registry, created lazily on first use.
/proc/design_sessions()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/design_session_registry // checked by DreamChecker; nothing at compile time
#endif
	if (!design_session_registry_instance)
		design_session_registry_instance = new design_session_registry_type
	return design_session_registry_instance

/datum/design_session
	var/session_id = null
	var/kind = "generic"
	var/window_id = null
	var/read_only = FALSE
	var/max_undo = 32
	var/last_saved_code = null
	var/tmp/mob/viewer = null
	var/tmp/datum/design_plan/plan = null
	var/tmp/datum/holder = null
	var/tmp/registry_key = null
	var/tmp/closed = FALSE
	var/tmp/list/undo_stack = null
	var/tmp/list/redo_stack = null

/datum/design_session/Destroy(force = FALSE)
	closed = TRUE
	if (design_session_registry_instance && registry_key)
		design_session_registry_instance._forget(src)
	SET_WEAK(viewer, null)
	SET_WEAK(plan, null)
	SET_WEAK(holder, null)
	undo_stack = null
	redo_stack = null
	return ..()

/// TRUE while M is permitted to mutate this session's plan.
/datum/design_session/proc/can_edit(mob/M = null)
	var/mob/actor = M || viewer
	if (closed || read_only || !actor || actor != viewer)
		return FALSE
	return !QDELETED(viewer) && !QDELETED(plan)

/// Pushes the plan's current serialized code onto the bounded undo stack and clears redo.
/datum/design_session/proc/snapshot_undo()
	if (!plan || QDELETED(plan))
		return FALSE
	var/snap = plan.export_code()
	if (!istext(snap) || !length(snap))
		return FALSE
	LAZYINITLIST(undo_stack)
	if (undo_stack.len && undo_stack[undo_stack.len] == snap)
		return FALSE
	undo_stack += snap
	while (undo_stack.len > max(1, max_undo))
		undo_stack.Cut(1, 2)
	redo_stack = null
	return TRUE

/// Restores the previous snapshot from undo_stack. Returns TRUE on success.
/datum/design_session/proc/undo(mob/M = null)
	if (!can_edit(M) || !islist(undo_stack) || !undo_stack.len)
		return FALSE
	var/prev = undo_stack[undo_stack.len]
	var/cur = plan.export_code()
	if (!plan.import_code(prev))
		return FALSE
	undo_stack.len--
	if (!undo_stack.len)
		undo_stack = null
	if (istext(cur) && length(cur))
		LAZYINITLIST(redo_stack)
		redo_stack += cur
	return TRUE

/// Re-applies the most recently undone snapshot from redo_stack. Returns TRUE on success.
/datum/design_session/proc/redo(mob/M = null)
	if (!can_edit(M) || !islist(redo_stack) || !redo_stack.len)
		return FALSE
	var/next_code = redo_stack[redo_stack.len]
	var/cur = plan.export_code()
	if (!plan.import_code(next_code))
		return FALSE
	redo_stack.len--
	if (!redo_stack.len)
		redo_stack = null
	if (istext(cur) && length(cur))
		LAZYINITLIST(undo_stack)
		undo_stack += cur
	return TRUE

/// TRUE when the plan's current code differs from last_saved_code.
/datum/design_session/proc/is_dirty()
	if (!plan || QDELETED(plan))
		return FALSE
	return plan.export_code() != last_saved_code

/// Saves the plan through plan.on_saved(), updating last_saved_code and notifying listeners.
/datum/design_session/proc/save(mob/M = null)
	var/mob/actor = M || viewer
	if (!can_edit(actor))
		return FALSE
	plan.on_saved(actor)
	last_saved_code = plan.export_code()
	return TRUE

/// Subtype hook called just before the session is closed and destroyed.
/datum/design_session/proc/on_close()
	return

/// Closes and destroys this session cleanly.
/datum/design_session/proc/close()
	if (closed)
		return
	closed = TRUE
	on_close()
	qdel(src)

/datum/design_session_registry
	// "\ref[viewer]|[kind]" -> /datum/design_session
	var/tmp/list/sessions = null
	var/tmp/next_id = 0

/datum/design_session_registry/Destroy(force = FALSE)
	if (sessions)
		var/list/all = list()
		for (var/k in sessions)
			all += sessions[k]
		sessions = null
		for (var/datum/design_session/S in all)
			if (!QDELETED(S))
				qdel(S)
	return ..()

/datum/design_session_registry/proc/_session_key(mob/viewer, kind)
	return "\ref[viewer]|[kind]"

/datum/design_session_registry/proc/_forget(datum/design_session/S)
	if (sessions && S.registry_key && sessions[S.registry_key] == S)
		LAZYREMOVE(sessions, S.registry_key)

/// Opens a design session for viewer editing plan (replacing any prior session of the same kind
/// for viewer). Returns the new /datum/design_session, or null on invalid arguments.
/datum/design_session_registry/proc/open_session(mob/viewer, datum/design_plan/plan, kind = null, datum/holder = null, window_id = null, read_only = FALSE, session_type = /datum/design_session)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/design_session // checked by DreamChecker; nothing at compile time
#endif
	if (!viewer || QDELETED(viewer) || !istype(plan) || QDELETED(plan) || !ispath(session_type, /datum/design_session))
		return null
	var/resolved_kind = (istext(kind) && length(kind)) ? kind : plan.kind
	var/key = _session_key(viewer, resolved_kind)
	var/datum/design_session/old = sessions ? sessions[key] : null
	if (old && !QDELETED(old))
		old.close()
	var/datum/design_session/S = new session_type
	next_id++
	S.session_id = "ds-[next_id]"
	S.kind = resolved_kind
	S.window_id = window_id
	S.read_only = read_only ? TRUE : FALSE
	S.registry_key = key
	SET_WEAK_ON(S, viewer, viewer)
	SET_WEAK_ON(S, plan, plan)
	if (holder)
		SET_WEAK_ON(S, holder, holder)
	S.last_saved_code = plan.export_code()
	LAZYSET(sessions, key, S)
	return S

/// Returns viewer's active session for kind, or null.
/datum/design_session_registry/proc/get_session(mob/viewer, kind)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/design_session // checked by DreamChecker; nothing at compile time
#endif
	if (!viewer || !sessions || !istext(kind))
		return null
	var/datum/design_session/S = sessions[_session_key(viewer, kind)]
	return (S && !QDELETED(S)) ? S : null

/// Returns all active sessions belonging to viewer across all kinds.
/datum/design_session_registry/proc/sessions_of(mob/viewer)
	var/list/out = list()
	if (!viewer || !sessions)
		return out
	var/prefix = "\ref[viewer]|"
	var/plen = length(prefix)
	for (var/k in sessions)
		var/datum/design_session/S = sessions[k]
		if (!S || QDELETED(S))
			continue
		if (S.viewer == viewer || copytext(k, 1, plen + 1) == prefix)
			out += S
	return out

/// Closes viewer's active session for kind. Returns TRUE if one was open.
/datum/design_session_registry/proc/close_session(mob/viewer, kind)
	var/datum/design_session/S = get_session(viewer, kind)
	if (!S)
		return FALSE
	S.close()
	return TRUE

/// Closes every active design session belonging to viewer. Returns count closed.
/datum/design_session_registry/proc/close_all_for(mob/viewer)
	var/closed_count = 0
	for (var/datum/design_session/S in sessions_of(viewer))
		if (!QDELETED(S))
			S.close()
			closed_count++
	return closed_count
