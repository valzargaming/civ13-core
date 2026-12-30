// Generic sparse saver: per-level untouched-tile baselines, plain-cell RLE
// templates, cross-cell link closure, and atomic directory or /savefile output.
//
// A saved level writes only the cells that differ from what an untouched cell of
// that level is. A baseline (/datum/sparse_baseline) says what an untouched cell
// is. The game names its levels' baselines through core_hooks().sparse_baselines(z),
// in the order a cell is checked against them:
//
// - A cell the first baseline calls untouched is left out of the save.
// - A cell a later baseline calls untouched costs one template number in the
//   level's run-length plain-cell grid.
// - Every other empty turf whose changed fields are plain scalars also goes into
//   the plain-cell template grid (up to 255 templates per level).
// - Every remaining changed cell (contents, non-scalar fields, or template cap
//   reached) is written in full, along with any untouched authored cell that a
//   saved movable points to or from.
//
// Built-in baseline kinds:
// - /datum/sparse_baseline/uniform   (kind = "uniform"): explicit turf_type (+ optional area_type)
// - /datum/sparse_baseline/ground    (kind = "ground"): auto-samples the most common unchanged turf + area
// - /datum/sparse_baseline/generated (kind = "generated"): deterministic cell_type(x, y) / cell_fields(x, y) + seed
// - /datum/sparse_baseline/authored  (kind = "authored"): startup cell prints of the shipped map; keeps untouched cells
//
// See docs/sparse-saver.md.

#define CORE_HAS_SPARSE_SAVER 1

/datum/core_hooks/load_in_progress()
	return (sparse_saver_instance && sparse_saver_instance.loading) || ..()

/datum/core_hooks/save_in_progress()
	return (sparse_saver_instance && sparse_saver_instance.saving) || ..()

#define SPARSE_SAVER_FORMAT 1
#define SPARSE_PLAIN_MARKER "plain"
#define SPARSE_PLAIN_TEMPLATE_LIMIT 255
#define SPARSE_MAX_DEPTH 24

#ifndef SPARSE_TICK_CHECK
#ifdef CORE_HAS_SCHEDULER
#define SPARSE_TICK_CHECK CHECK_TICK
#else
#define SPARSE_TICK_CHECK if (world.tick_usage > 70) { sleep(world.tick_lag); }
#endif
#endif

var/global/sparse_saver_type = /datum/sparse_saver
var/global/datum/sparse_saver/sparse_saver_instance = null

/// Returns the generic sparse saver service, made on first use.
/proc/sparse_saver()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/sparse_saver // checked by DreamChecker; nothing at compile time
#endif
	if (!sparse_saver_instance)
		sparse_saver_instance = new sparse_saver_type
	return sparse_saver_instance

/// Optional per-atom hook: TRUE when field name is runtime-only and must never be saved or printed.
/atom/proc/sparse_runtime_var(name)
	return FALSE

/// Optional per-atom hook: TRUE when field name is rebuilt by the map after a load (for example cable joins)
/// and should be ignored by authored map prints.
/atom/proc/sparse_map_rebuilt_var(name)
	return FALSE

/// Optional per-atom hook invoked right before the sparse saver inspects or serializes src.
/atom/proc/sparse_before_save()
	return

/// Optional per-atom hook invoked once a restored atom's saved fields and contents are in place.
/atom/proc/sparse_after_load()
	return

/// Structural, visual-internal, and session vars that the generic sparse saver never serializes as fields.
/proc/sparse_structural_var(name)
	var/static/list/skipped = null
	if (!skipped)
		skipped = list(
			"type" = TRUE,
			"parent_type" = TRUE,
			"vars" = TRUE,
			"verbs" = TRUE,
			"loc" = TRUE,
			"locs" = TRUE,
			"pixloc" = TRUE,
			"x" = TRUE,
			"y" = TRUE,
			"z" = TRUE,
			"contents" = TRUE,
			"overlays" = TRUE,
			"underlays" = TRUE,
			"vis_contents" = TRUE,
			"vis_locs" = TRUE,
			"appearance" = TRUE,
			"filters" = TRUE,
			"transform" = TRUE,
			"client" = TRUE,
			"key" = TRUE,
			"ckey" = TRUE,
			"tag" = TRUE,
			"gc_destroyed" = TRUE,
			"weak_reference" = TRUE,
			"_weak_fields" = TRUE,
			"_signal_procs" = TRUE,
			"_listen_lookup" = TRUE,
			"_datum_components" = TRUE,
			"_comp_lookup" = TRUE,
			"_traits" = TRUE,
			"render_target" = TRUE,
			"render_source" = TRUE,
			"bound_x" = TRUE,
			"bound_y" = TRUE,
			"bound_width" = TRUE,
			"bound_height" = TRUE,
			"step_x" = TRUE,
			"step_y" = TRUE,
			"step_size" = TRUE,
			"glide_size" = TRUE,
			"animate_movement" = TRUE,
			"screen_loc" = TRUE,
			"maptext" = TRUE,
		)
	return skipped[name] ? TRUE : FALSE

/// TRUE for finite numbers, strings, type paths, or null.
/proc/sparse_is_plain_scalar(value)
	if (isnull(value) || istext(value) || ispath(value))
		return TRUE
	if (isnum(value))
		return value == value && value <= 1e30 && value >= -1e30
	return FALSE

/// Finds or creates the unique global /area instance of area_path.
/proc/sparse_area_instance(area_path)
	if (!ispath(area_path, /area))
		return null
	var/area/A = locate(area_path)
	if (!A)
		A = new area_path
	return A

/// Moves turf T into area A when A is a valid area other than T.loc.
/proc/sparse_assign_area(turf/T, area/A)
	if (!isturf(T) || !isarea(A) || T.loc == A)
		return
	A.contents += T

// ===========================================================================
// Per-level untouched-tile baselines

/datum/sparse_baseline
	// Stable identifier written into the level header. Never rename one that saves already use.
	var/kind = null
	var/datum/sparse_saver/saver = null
	var/z = 0
	// Baseline turf type when every untouched cell shares one turf type; per_cell baselines override cell_type().
	var/turf_type = null
	// Optional baseline area path or live /area resolved during prepare().
	var/area_type = null
	var/area/area = null
	// TRUE when untouched cells vary by (x, y) via cell_type(x, y) / cell_fields(x, y).
	var/per_cell = FALSE
	// TRUE when untouched cells stay as the running map built them instead of being cleared on load.
	var/keeps_map = FALSE
	// Optional global proc path (or string path) taking (turf/T) that fast-paths unconstructed bare cells.
	var/cell_asleep = null
	// TRUE when changed empty scalar-only cells are compressed into the RLE plain-cell template grid.
	var/plain_cells = TRUE
	// Generator seed written to the header and verified before rebuild.
	var/seed = null

/// Readies this baseline to save level_z. Returns FALSE when the level has no baseline and must be saved in full.
/datum/sparse_baseline/proc/prepare(datum/sparse_saver/S, level_z)
	saver = S
	z = level_z
	var/resolved_turf = find_turf()
	if (istext(resolved_turf))
		resolved_turf = text2path(resolved_turf)
	if (!ispath(resolved_turf, /turf))
		turf_type = null
		return FALSE
	turf_type = resolved_turf
	if (!area)
		area = find_area()
	return TRUE

/// Readies this baseline from a saved header during load.
/datum/sparse_baseline/proc/prepare_for_load(datum/sparse_saver/S, level_z, list/header)
	saver = S
	z = level_z
	var/saved_turf = header["turf"]
	if (istext(saved_turf))
		saved_turf = text2path(saved_turf)
	turf_type = ispath(saved_turf, /turf) ? saved_turf : null
	var/saved_area = header["area"]
	if (istext(saved_area))
		saved_area = text2path(saved_area)
	if (ispath(saved_area, /area))
		area_type = saved_area
		area = sparse_area_instance(saved_area)

/// Returns the turf type standing for untouched cells, or null when none applies.
/datum/sparse_baseline/proc/find_turf()
	return istext(turf_type) ? text2path(turf_type) : turf_type

/// Returns the area shared by untouched cells on level z, or null when areas vary across cells.
/datum/sparse_baseline/proc/find_area()
	if (area)
		return area
	var/configured = istext(area_type) ? text2path(area_type) : area_type
	if (ispath(configured, /area))
		return sparse_area_instance(configured)
	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/turf/T = locate(x, y, z)
			if (!T || !isarea(T.loc))
				continue
			if (T.type == cell_type(x, y) && saver.turf_at_baseline(T, cell_fields(x, y)))
				return T.loc
		SPARSE_TICK_CHECK
	return null

/// Untouched turf type at (x, y) on level z.
/datum/sparse_baseline/proc/cell_type(x, y)
	return turf_type

/// Non-default saved field values expected on an untouched cell at (x, y), or null.
/datum/sparse_baseline/proc/cell_fields(x, y)
	return null

/// Untouched area expected at (x, y), or null when area is not constrained by the baseline.
/datum/sparse_baseline/proc/cell_area(x, y)
	return area

/// TRUE when turf T matches this baseline and may be omitted (first baseline) or RLE-templated (later baseline).
/datum/sparse_baseline/proc/untouched(turf/T)
	return saver.baseline_cell_matches(T, cell_type(T.x, T.y), cell_area(T.x, T.y), cell_fields(T.x, T.y))

/// Validates that every kept (untouched) cell on a keeps_map level still matches the freshly booted map.
/// Returns null when valid, or a refusal message string to abort loading before any cell is mutated.
/datum/sparse_baseline/proc/check_kept(list/kept)
	return null

// ---------------------------------------------------------------------------
// Built-in baselines

/// Uniform baseline: every untouched cell has an explicit turf_type (and optional area_type).
/// Suitable for open air, bare space/orbit vacuum, unformed rock fill, or test fixtures.
/datum/sparse_baseline/uniform
	kind = "uniform"

/// Ground baseline: samples a 1-in-16 grid (4x4 stride) of level z to pick the most common unchanged
/// (turf.type, turf.loc) pair, falling back to a full scan on tiny maps when the sample finds none.
/datum/sparse_baseline/ground
	kind = "ground"
	plain_cells = TRUE

/datum/sparse_baseline/ground/find_turf()
	area = null
	var/turf/best = sample_dominant_turf(4)
	if (!best)
		best = sample_dominant_turf(1)
	if (!best)
		return null
	area = best.loc
	return best.type

/datum/sparse_baseline/ground/find_area()
	return area

/datum/sparse_baseline/ground/proc/sample_dominant_turf(stride)
	var/list/counts = list()
	var/list/samples = list()
	for (var/y = 1, y <= world.maxy, y += stride)
		for (var/x = 1, x <= world.maxx, x += stride)
			var/turf/T = locate(x, y, z)
			if (!T || !isarea(T.loc) || !saver.baseline_cell_matches(T, T.type, T.loc))
				continue
			var/key = "[T.type]|[T.loc.type]"
			counts[key] = (counts[key] || 0) + 1
			samples[key] = T
		if (stride == 1)
			SPARSE_TICK_CHECK
	var/best_key = null
	for (var/key in counts)
		if (!best_key || counts[key] > counts[best_key])
			best_key = key
	return best_key ? samples[best_key] : null

/// Generated baseline: a game subtypes this, sets `seed` (or overrides `New()` to read `core_hooks().sparse_seed(z)`),
/// and answers `cell_type(x, y)` and optional `cell_fields(x, y)` from `(x, y, z, seed)` alone.
/datum/sparse_baseline/generated
	kind = "generated"
	per_cell = TRUE
	plain_cells = TRUE

/datum/sparse_baseline/generated/prepare(datum/sparse_saver/S, level_z)
	if (isnull(seed))
		seed = core_hooks().sparse_seed(level_z)
	return ..()

/datum/sparse_baseline/generated/prepare_for_load(datum/sparse_saver/S, level_z, list/header)
	if (isnull(seed))
		seed = core_hooks().sparse_seed(level_z)
	..()

/datum/sparse_baseline/generated/find_turf()
	return cell_type(1, 1)

/// Authored (shipped-map) baseline: compares each cell against the print recorded at server startup
/// (`sparse_saver().record_authored_map()`). Untouched cells are omitted from the save and left intact
/// on load so map updates apply cleanly everywhere players did not build or modify.
/datum/sparse_baseline/authored
	kind = "authored"
	per_cell = TRUE
	keeps_map = TRUE
	plain_cells = TRUE
	// Flat cell index -> (T.contents.len + 1) for cells omitted during the first pass.
	var/list/left_out = null
	// "[cell_idx]" -> list of other turfs referenced by objects inside that omitted cell.
	var/list/leads = null

/datum/sparse_baseline/authored/find_turf()
	if (!saver.authored_prints || !saver.authored_prints["[z]"])
		return null
	left_out = new /list(world.maxx * world.maxy)
	leads = list()
	return cell_type(1, 1)

/datum/sparse_baseline/authored/find_area()
	var/turf/T = locate(1, 1, z)
	return T && isarea(T.loc) ? T.loc : null

/datum/sparse_baseline/authored/cell_type(x, y)
	var/turf/T = locate(x, y, z)
	return T ? T.type : null

/datum/sparse_baseline/authored/untouched(turf/T)
	var/list/prints = saver.authored_prints ? saver.authored_prints["[z]"] : null
	if (!prints)
		return FALSE
	var/idx = (T.y - 1) * world.maxx + T.x
	if (idx < 1 || idx > prints.len)
		return FALSE
	var/list/named = list()
	var/list/c_state = saver.dirty_chunk_state(z)
	if (c_state && saver.chunk_untouched_fast(T, c_state))
		var/list/stored_leads = saver.authored_leads && saver.authored_leads["[z]"] ? saver.authored_leads["[z]"]["[idx]"] : null
		if (stored_leads && stored_leads.len)
			leads["[idx]"] = stored_leads.Copy()
		left_out[idx] = T.contents.len + 1
		return TRUE
	if (prints[idx] != saver.authored_print(T, named))
		return FALSE
	left_out[idx] = T.contents.len + 1
	if (named.len)
		leads["[idx]"] = named
	return TRUE

/datum/sparse_baseline/authored/check_kept(list/kept)
	if (!saver.authored_prints || !saver.authored_prints["[z]"])
		if (saver.record_authored_map(list(z)))
			return null
		return "The save leaves out the untouched part of level [z], and this server has already changed it. Restart the server to load this save."
	var/list/prints = saver.authored_prints["[z]"]
	if (prints.len != world.maxx * world.maxy)
		return "Recorded map dimensions on level [z] do not match the running world."
	var/different = 0
	var/turf/example = null
	var/list/c_state = saver.dirty_chunk_state(z)
	for (var/idx in 1 to kept.len)
		if (!kept[idx])
			continue
		var/turf/T = locate((idx - 1) % world.maxx + 1, round((idx - 1) / world.maxx) + 1, z)
		if (T && c_state && saver.chunk_untouched_fast(T, c_state))
			continue
		if (!T || prints[idx] != saver.authored_print(T))
			different++
			if (!example)
				example = T
		SPARSE_TICK_CHECK
	if (different)
		var/where = example ? " (such as [example.x],[example.y],[z])" : ""
		return "[different] untouched cells on level [z] have changed since startup[where]. Restart the server to load this save."
	return null

// ===========================================================================
// Plain-cell run-length template writer

/datum/sparse_plain_writer
	var/datum/sparse_saver/saver = null
	var/list/templates = list()
	var/list/template_numbers = list()
	var/list/runs = list()
	var/run_template = -1
	var/run_length = 0
	var/plain_cells = 0

/datum/sparse_plain_writer/New(datum/sparse_saver/S)
	..()
	saver = S

/datum/sparse_plain_writer/proc/add(template_num)
	if (template_num == run_template)
		run_length++
		return
	if (run_length)
		runs += list(run_template, run_length)
	run_template = template_num
	run_length = 1

/datum/sparse_plain_writer/proc/add_turf(turf/T)
	var/list/fields = saver.plain_cell_fields(T)
	if (!fields)
		return FALSE
	var/area_path = isarea(T.loc) ? "[T.loc.type]" : ""
	var/list/parts = list("[T.type]", area_path)
	for (var/key in fields)
		var/val = fields[key]
		parts += "[key]=[isnull(val) ? "x" : isnum(val) ? "n[num2text(val, 12)]" : ispath(val) ? "p[val]" : "t[val]"]"
	var/sig = jointext(parts, "|")
	var/number = template_numbers[sig]
	if (!number)
		if (templates.len >= SPARSE_PLAIN_TEMPLATE_LIMIT)
			return FALSE
		var/list/tpl = list(
			"type" = "[T.type]",
			"area" = length(area_path) ? area_path : null,
			"fields" = fields,
		)
		templates += list(tpl)
		number = templates.len
		template_numbers[sig] = number
	add(number)
	plain_cells++
	return TRUE

/datum/sparse_plain_writer/proc/add_later(turf/T, list/baselines)
	for (var/i = 2, i <= baselines.len, i++)
		var/datum/sparse_baseline/B = baselines[i]
		if (!B.untouched(T))
			continue
		var/area_path = B.area ? "[B.area.type]" : (isarea(T.loc) ? "[T.loc.type]" : "")
		var/sig = "baseline:[B.kind]:[B.turf_type]:[area_path]:[isnull(B.seed) ? "" : B.seed]"
		var/number = template_numbers[sig]
		if (!number)
			if (templates.len >= SPARSE_PLAIN_TEMPLATE_LIMIT)
				return FALSE
			var/list/tpl = list(
				"type" = "[B.turf_type]",
				"area" = length(area_path) ? area_path : null,
				"fields" = list(),
				"baseline" = B.kind,
			)
			if (!isnull(B.seed))
				tpl["seed"] = B.seed
			templates += list(tpl)
			number = templates.len
			template_numbers[sig] = number
		add(number)
		plain_cells++
		return TRUE
	return FALSE

/// Drops plain-cell template slots for cells that had to be promoted to full cells after the walk.
/datum/sparse_plain_writer/proc/forget(list/promoted_indices)
	if (!length(promoted_indices))
		return
	var/list/dropped = list()
	for (var/idx in promoted_indices)
		dropped["[idx]"] = TRUE
	if (run_length)
		runs += list(run_template, run_length)
	var/list/before = runs
	runs = list()
	run_template = -1
	run_length = 0
	var/cell = 0
	for (var/i = 1, i <= before.len, i += 2)
		var/tpl = before[i]
		var/len = before[i + 1]
		for (var/n in 1 to len)
			cell++
			if (tpl && dropped["[cell]"])
				plain_cells--
				add(0)
			else
				add(tpl)

/datum/sparse_plain_writer/proc/export_data()
	if (!plain_cells)
		return null
	if (run_length)
		runs += list(run_template, run_length)
		run_length = 0
	return list(
		"count" = templates.len,
		"templates" = templates,
		"runs" = runs,
	)

// ===========================================================================
// Authored cell fingerprint reader

/datum/sparse_authored_reader
	var/datum/sparse_saver/saver = null
	var/turf/cell = null
	var/list/words = list()
	var/list/seen = list()
	var/list/leads = null

/datum/sparse_authored_reader/proc/read(datum/sparse_saver/S, turf/T, list/other_cells = null)
	saver = S
	cell = T
	leads = other_cells
	read_entry(T, 0)
	return words.len == 1 ? words[1] : md5(jointext(words, "\n"))

/datum/sparse_authored_reader/proc/read_entry(atom/A, depth)
	if (!istype(A) || depth > SPARSE_MAX_DEPTH)
		return
	if (seen[A])
		words += "again [seen[A]]"
		return
	if (!isturf(A) && !saver.should_save_movable(A))
		return
	seen[A] = seen.len + 1
	A.sparse_before_save()
	if (isturf(A))
		var/area_text = isarea(A.loc) ? "[A.loc.type]" : "null"
		words += "[A.type] in [area_text]"
	else
		words += "[A.type]"
	var/before_children = words.len
	for (var/atom/movable/held in A.contents)
		if (held.loc == A && saver.should_save_movable(held))
			read_entry(held, depth + 1)
	if (words.len > before_children)
		words += "end"
	var/list/fields = saver.collect_atom_fields(A, TRUE, leads, cell)
	for (var/name in fields)
		words += "[name]=[describe_value(fields[name], 0)]"
	var/list/extra = core_hooks().sparse_atom_extra_save(A)
	if (islist(extra) && length(extra))
		words += "extra=[describe_value(extra, 0)]"

/datum/sparse_authored_reader/proc/describe_value(value, depth)
	if (depth > SPARSE_MAX_DEPTH)
		return "..."
	if (isnull(value))
		return "null"
	if (isnum(value))
		return num2text(value, 12)
	if (istext(value))
		return "[length(value)]'[value]'"
	if (ispath(value))
		return "path:[value]"
	if (islist(value))
		if (seen[value])
			return "list_again [seen[value]]"
		seen[value] = seen.len + 1
		var/list/L = value
		var/list/copy = L.Copy()
		var/list/parts = list()
		for (var/i in 1 to copy.len)
			var/k = copy[i]
			parts += describe_value(k, depth + 1)
			if (!isnum(k) && !isnull(k) && !isnull(copy[k]))
				parts += "=[describe_value(copy[k], depth + 1)]"
		return "([jointext(parts, ",") ])"
	if (isturf(value))
		var/turf/T = value
		return "turf:[T.x],[T.y],[T.z]"
	if (isarea(value))
		var/area/A = value
		return "area:[A.type]"
	if (istype(value, /datum/lazy_ref))
		var/datum/lazy_ref/R = value
		var/atom/movable/live = R.resolve()
		if (live)
			return describe_movable_link(live)
		return "lazy:[R.target_type]:[R.last_x],[R.last_y],[R.last_z]:[R.last_storey]"
	if (istype(value, /atom/movable))
		return describe_movable_link(value)
	return "[value]"

/datum/sparse_authored_reader/proc/describe_movable_link(atom/movable/M)
	var/turf/T = get_step(M, 0)
	if (T && T != cell && leads)
		leads |= T
	if (T)
		return "movable:[M.type]@[T.x],[T.y],[T.z]#[alike_before(M, T)]"
	return "movable:[M.type]@null"

/datum/sparse_authored_reader/proc/alike_before(atom/movable/thing, turf/T)
	var/count = 0
	for (var/atom/movable/other in T) // any storey: disambiguates identical types on the same tile
		if (other == thing)
			return count
		if (other.type == thing.type)
			count++
	return count

// ===========================================================================
// Generic sparse saver service

/datum/sparse_saver
	// "[z]" -> flat row-major list of startup cell print strings for authored baselines.
	var/tmp/list/authored_prints = null
	// "[z]" -> ("[cell_idx]" -> list of target turfs) recorded at startup for clean-chunk fast paths.
	var/tmp/list/authored_leads = null
	// "[z]" -> list("size", "cols", "rows", "dirty", "counts") for opt-in O(1) dirty-chunk skipping.
	var/tmp/list/dirty_chunks = null
	// Cached reusable /datum/sparse_authored_reader to avoid per-cell datum allocation during scans.
	var/tmp/datum/sparse_authored_reader/_reader = null
	// Cached per-type compiled baseline vars: turf_type -> list("var_name" = initial_val).
	var/tmp/list/_type_saved_vars = null
	var/tmp/recording_authored_map = FALSE
	// Optional per-level override: "[z]" -> baseline subtype path, turf type path, or list of baseline paths.
	var/list/level_overrides = null
	// TRUE while save_world() / save_level() or load_world() / load_level() runs.
	var/tmp/saving = FALSE
	var/tmp/loading = FALSE
	// Short human-readable error from the last refused or failed save or load.
	var/tmp/last_error = null
	// Summary from the last completed save or load.
	var/tmp/list/last_summary = null
	// Telemetry counter: cells skipped via clean dirty-chunk fast path during the last capture_level() / check_kept().
	var/tmp/fast_clean_cells = 0

/// Enables O(1) per-chunk dirty tracking on level z with chunk_size x chunk_size tile squares.
/// Snapshot current per-turf contents.len + 1 so even raw `.loc = T` moves that bypass game hooks are caught.
/datum/sparse_saver/proc/enable_dirty_tracking(z, chunk_size = 16)
	if (!isnum(z) || z < 1 || z > world.maxz || z != round(z))
		return FALSE
	var/csize = (isnum(chunk_size) && chunk_size >= 1) ? round(chunk_size) : 16
	var/cols = max(1, round((world.maxx + csize - 1) / csize))
	var/rows = max(1, round((world.maxy + csize - 1) / csize))
	var/list/dirty = new /list(cols * rows)
	var/list/counts = new /list(world.maxx * world.maxy)
	var/idx = 0
	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			idx++
			var/turf/T = locate(x, y, z)
			counts[idx] = T ? (T.contents.len + 1) : 0
	LAZYSET(dirty_chunks, "[z]", list(
		"size" = csize,
		"cols" = cols,
		"rows" = rows,
		"maxx" = world.maxx,
		"maxy" = world.maxy,
		"dirty" = dirty,
		"counts" = counts,
	))
	return TRUE

/// Disables and clears dirty-chunk tracking for level z (or all levels when z == 0).
/datum/sparse_saver/proc/clear_dirty_tracking(z = 0)
	if (!dirty_chunks)
		return
	if (!z)
		dirty_chunks = null
		return
	LAZYREMOVE(dirty_chunks, "[round(z)]")

/// Marks the chunk containing where (a turf or any movable on/inside a turf) as possibly mutated.
/// Zero-cost O(1) no-op when dirty tracking is not enabled on that z-level.
/datum/sparse_saver/proc/mark_turf_dirty(atom/where)
	if (!dirty_chunks || !istype(where))
		return FALSE
	var/turf/T = isturf(where) ? where : get_step(where, 0)
	if (!T || T.z < 1)
		return FALSE
	var/list/state = dirty_chunks["[T.z]"]
	if (!state)
		return FALSE
	if (state["maxx"] != world.maxx || state["maxy"] != world.maxy)
		LAZYREMOVE(dirty_chunks, "[T.z]")
		return FALSE
	var/csize = state["size"]
	var/cols = state["cols"]
	var/rows = state["rows"]
	var/cx = clamp(round((T.x - 1) / csize) + 1, 1, cols)
	var/cy = clamp(round((T.y - 1) / csize) + 1, 1, rows)
	var/list/dirty = state["dirty"]
	dirty[(cy - 1) * cols + cx] = TRUE
	return TRUE

/// Marks a rectangular tile region (x1..x2, y1..y2) on z as possibly mutated.
/datum/sparse_saver/proc/mark_region_dirty(z, x1, y1, x2, y2)
	if (!dirty_chunks || !isnum(z) || z < 1)
		return FALSE
	var/list/state = dirty_chunks["[round(z)]"]
	if (!state)
		return FALSE
	if (state["maxx"] != world.maxx || state["maxy"] != world.maxy)
		LAZYREMOVE(dirty_chunks, "[round(z)]")
		return FALSE
	var/csize = state["size"]
	var/cols = state["cols"]
	var/rows = state["rows"]
	var/cx1 = clamp(round((min(x1, x2) - 1) / csize) + 1, 1, cols)
	var/cx2 = clamp(round((max(x1, x2) - 1) / csize) + 1, 1, cols)
	var/cy1 = clamp(round((min(y1, y2) - 1) / csize) + 1, 1, rows)
	var/cy2 = clamp(round((max(y1, y2) - 1) / csize) + 1, 1, rows)
	var/list/dirty = state["dirty"]
	for (var/cy in cy1 to cy2)
		var/row_off = (cy - 1) * cols
		for (var/cx in cx1 to cx2)
			dirty[row_off + cx] = TRUE
	return TRUE

/// Returns active dirty-chunk tracking state for z when dimensions match, or null.
/datum/sparse_saver/proc/dirty_chunk_state(z)
	if (!dirty_chunks)
		return null
	var/list/state = dirty_chunks["[z]"]
	if (!state)
		return null
	if (state["maxx"] != world.maxx || state["maxy"] != world.maxy)
		LAZYREMOVE(dirty_chunks, "[z]")
		return null
	return state

/// Fast O(1) check: TRUE when T's chunk is unmarked AND T.contents.len matches the clean snapshot.
/datum/sparse_saver/proc/chunk_untouched_fast(turf/T, list/state)
	var/csize = state["size"]
	var/cols = state["cols"]
	var/cx = round((T.x - 1) / csize) + 1
	var/cy = round((T.y - 1) / csize) + 1
	var/list/dirty = state["dirty"]
	if (dirty[(cy - 1) * cols + cx])
		return FALSE
	var/list/counts = state["counts"]
	var/idx = (T.y - 1) * world.maxx + T.x
	if (counts[idx] != T.contents.len + 1)
		dirty[(cy - 1) * cols + cx] = TRUE
		return FALSE
	fast_clean_cells++
	return TRUE

/// Records startup prints for every authored level (or explicit `levels` list).
/// Must run after the map has settled and before gameplay mutates untouched cells.
/datum/sparse_saver/proc/record_authored_map(list/levels = null)
	while (recording_authored_map)
		sleep(1)
	if (!levels)
		levels = list()
		for (var/z in 1 to world.maxz)
			if (level_keeps_map(z))
				levels += z
	if (!length(levels))
		return FALSE
	if (!core_hooks().sparse_can_record_authored())
		last_error = "The shipped map cannot be recorded after gameplay has started."
		core_hooks().log_core("Sparse saver: [last_error]")
		return FALSE
	recording_authored_map = TRUE
	var/started = world.timeofday
	try
		core_hooks().sparse_settle_map()
		if (!authored_prints)
			authored_prints = list()
		if (!authored_leads)
			authored_leads = list()
		for (var/z in levels)
			if (!isnum(z) || z < 1 || z > world.maxz || z != round(z))
				continue
			var/list/level_prints = new /list(world.maxx * world.maxy)
			var/list/level_leads = list()
			var/idx = 0
			for (var/y in 1 to world.maxy)
				for (var/x in 1 to world.maxx)
					idx++
					var/list/cell_leads = list()
					level_prints[idx] = authored_print(locate(x, y, z), cell_leads)
					if (cell_leads.len)
						level_leads["[idx]"] = cell_leads
				SPARSE_TICK_CHECK
			authored_prints["[z]"] = level_prints
			authored_leads["[z]"] = level_leads
			if (dirty_chunks && dirty_chunks["[z]"])
				enable_dirty_tracking(z, dirty_chunks["[z]"]["size"])
	catch (var/exception/E)
		recording_authored_map = FALSE
		throw E
	recording_authored_map = FALSE
	var/elapsed = round((world.timeofday - started) / 10, 0.1)
	core_hooks().log_core("Sparse saver: recorded authored baseline for [length(levels)] level(s) in [elapsed]s.")
	return TRUE

/// Clears any recorded authored map prints (for tests or world resets that rebuild maps in-process).
/datum/sparse_saver/proc/clear_authored_prints()
	authored_prints = null
	authored_leads = null
	clear_dirty_tracking()

/// Computes the canonical print of turf T and everything saveable on or inside it.
/datum/sparse_saver/proc/authored_print(turf/T, list/leads = null)
	if (!isturf(T))
		return ""
	if (!has_saveable_contents(T) && turf_at_baseline(T))
		var/area_text = isarea(T.loc) ? "[T.loc.type]" : "null"
		return "[T.type] in [area_text]"
	var/datum/sparse_authored_reader/R = _reader
	if (R)
		_reader = null
		R.words.Cut()
		R.seen.Cut()
	else
		R = new
	var/res = R.read(src, T, leads)
	R.saver = null
	R.cell = null
	R.leads = null
	R.words.Cut()
	R.seen.Cut()
	_reader = R
	return res

/// Returns the configured list of baseline types (or instances) for level z, or null for a full level.
/datum/sparse_saver/proc/declared_baselines(z)
	if (islist(level_overrides))
		var/override = level_overrides["[z]"]
		if (!isnull(override))
			if (override == FALSE || override == "full")
				return null
			if (islist(override))
				return override
			if (ispath(override, /datum/sparse_baseline) || istype(override, /datum/sparse_baseline))
				return list(override)
			if (ispath(override, /turf))
				var/datum/sparse_baseline/uniform/U = new
				U.turf_type = override
				return list(U)
	var/list/from_hooks = core_hooks().sparse_baselines(z)
	if (!isnull(from_hooks))
		return length(from_hooks) ? from_hooks : null
	return list(/datum/sparse_baseline/ground)

/// Instantiates and prepares the active baselines for level z, or returns null when the level must save in full.
/datum/sparse_saver/proc/prepare_baselines(z)
	var/list/declared = declared_baselines(z)
	if (!length(declared))
		return null
	var/list/ready = null
	for (var/entry in declared)
		var/datum/sparse_baseline/B = null
		if (istype(entry, /datum/sparse_baseline))
			B = entry
		else if (ispath(entry, /datum/sparse_baseline))
			B = new entry
		else if (ispath(entry, /turf))
			var/datum/sparse_baseline/uniform/U = new
			U.turf_type = entry
			B = U
		if (!B)
			continue
		if (!B.prepare(src, z))
			if (!ready)
				return null
			continue
		if (!ready)
			ready = list(B)
		else if (B.area || B.per_cell)
			ready += B
	return ready

/// TRUE when level z's primary baseline keeps untouched cells from the shipped map.
/datum/sparse_saver/proc/level_keeps_map(z)
	var/list/declared = declared_baselines(z)
	if (!length(declared))
		return FALSE
	var/first = declared[1]
	if (istype(first, /datum/sparse_baseline))
		var/datum/sparse_baseline/B = first
		return B.keeps_map ? TRUE : FALSE
	if (ispath(first, /datum/sparse_baseline))
		var/datum/sparse_baseline/path = first
		return initial(path.keeps_map) ? TRUE : FALSE
	return FALSE

///Resolves the baseline instance matching a saved level header on level z, or sets last_error and returns null.
/datum/sparse_saver/proc/baseline_for_header(list/header, z)
	var/kind = header["kind"]
	if (!istext(kind) || !length(kind))
		last_error = "Invalid sparse header kind on level [z]."
		return null
	var/datum/sparse_baseline/found = null
	for (var/entry in declared_baselines(z))
		if (istype(entry, /datum/sparse_baseline))
			var/datum/sparse_baseline/inst = entry
			if (inst.kind == kind)
				found = inst
				break
		else if (ispath(entry, /datum/sparse_baseline))
			var/datum/sparse_baseline/B_path = entry
			if (initial(B_path.kind) == kind)
				found = new B_path
				break
		else if (ispath(entry, /turf) && kind == "uniform")
			var/datum/sparse_baseline/uniform/U = new
			U.turf_type = entry
			found = U
			break
	if (!found)
		for (var/path in typesof(/datum/sparse_baseline))
			var/datum/sparse_baseline/known = path
			if (initial(known.kind) == kind && !initial(known.per_cell))
				found = new path
				break
	if (!found)
		last_error = "Level [z] was saved against a '[kind]' baseline, which this world does not declare."
		return null
	found.prepare_for_load(src, z, header)
	var/header_seed = header["seed"]
	if (header_seed != found.seed)
		last_error = "Level [z] was generated from another seed ([isnull(header_seed) ? "none" : header_seed]) than this world's ([isnull(found.seed) ? "none" : found.seed])."
		return null
	return found

// ---------------------------------------------------------------------------
// Cell & atom inspection and serialization

/// TRUE when movable M should be stored with its cell.
/datum/sparse_saver/proc/should_save_movable(atom/movable/M)
	if (!istype(M) || QDELETED(M))
		return FALSE
	return core_hooks().sparse_should_save(M) ? TRUE : FALSE

/// TRUE when atom A currently holds at least one saveable movable directly in its contents.
/datum/sparse_saver/proc/has_saveable_contents(atom/A)
	for (var/atom/movable/M in A.contents)
		if (M.loc == A && should_save_movable(M))
			return TRUE
	return FALSE

/// TRUE when field name on atom A must be skipped during save and baseline checks.
/datum/sparse_saver/proc/is_skipped_var(atom/A, name, for_print = FALSE)
	if (sparse_structural_var(name))
		return TRUE
	if (A.sparse_runtime_var(name) || core_hooks().sparse_runtime_var(A, name))
		return TRUE
	if (for_print && A.sparse_map_rebuilt_var(name))
		return TRUE
	if (!issaved(A.vars[name]))
		return TRUE
	return FALSE

/// TRUE when turf T matches baseline_type, baseline_area (if non-null), expected_fields, and has no saveable contents.
/datum/sparse_saver/proc/baseline_cell_matches(turf/T, baseline_type, area/baseline_area = null, list/expected_fields = null)
	if (!isturf(T) || T.type != baseline_type)
		return FALSE
	if (baseline_area && (!isarea(T.loc) || T.loc.type != baseline_area.type))
		return FALSE
	if (!turf_at_baseline(T, expected_fields))
		return FALSE
	if (has_saveable_contents(T))
		return FALSE
	return TRUE

/// Returns cached associative map of saveable var_name -> compiled initial() value for turf type T.type.
/// Avoids walking all ~65 structural/visual vars in T.vars on every untouched turf inspection.
/datum/sparse_saver/proc/_cached_turf_defaults(turf/T)
	if (!_type_saved_vars)
		_type_saved_vars = list()
	var/list/defaults = _type_saved_vars[T.type]
	if (defaults)
		return defaults
	defaults = list()
	for (var/name in T.vars)
		if (sparse_structural_var(name))
			continue
		if (!issaved(T.vars[name]))
			continue
		defaults[name] = initial(T.vars[name])
	_type_saved_vars[T.type] = defaults
	return defaults

/// TRUE when every saved field on turf T equals its compiled initial() value (or expected_fields) and T has no extra hook state.
/datum/sparse_saver/proc/turf_at_baseline(turf/T, list/expected_fields = null)
	if (!isturf(T))
		return FALSE
	T.sparse_before_save()
	for (var/expected_key in expected_fields)
		if (!(expected_key in T.vars) || T.vars[expected_key] != expected_fields[expected_key])
			return FALSE
	var/list/extra = core_hooks().sparse_atom_extra_save(T)
	if (islist(extra) && length(extra))
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	var/list/defaults = _cached_turf_defaults(T)
	for (var/name in defaults)
		if (expected_fields && (name in expected_fields))
			continue
		var/val = T.vars[name]
		if (val == defaults[name])
			continue
		if (T.sparse_runtime_var(name) || hooks.sparse_runtime_var(T, name))
			continue
		return FALSE
	return TRUE

/// Returns an associative list of changed scalar fields when T is an empty plain cell, or null when T needs a full cell record.
/datum/sparse_saver/proc/plain_cell_fields(turf/T)
	if (!isturf(T) || !isarea(T.loc) || has_saveable_contents(T))
		return null
	T.sparse_before_save()
	var/datum/core_hooks/hooks = core_hooks()
	var/list/extra = hooks.sparse_atom_extra_save(T)
	if (islist(extra) && length(extra))
		return null
	var/list/fields = list()
	var/list/defaults = _cached_turf_defaults(T)
	for (var/name in defaults)
		var/val = T.vars[name]
		if (val == defaults[name])
			continue
		if (T.sparse_runtime_var(name) || hooks.sparse_runtime_var(T, name))
			continue
		// Paths stay in full records so plain templates remain purely scalar JSON/savefile values.
		if (!sparse_is_plain_scalar(val) || ispath(val))
			return null
		fields[name] = val
	return fields

/// Encodes a DM value into a JSON- and savefile-safe value, converting external movable pointers through lazy_ref_guard().
/datum/sparse_saver/proc/encode_value(atom/owner, field_name, value, list/referenced_movables = null, depth = 0)
	if (depth > SPARSE_MAX_DEPTH)
		return null
	var/guarded = value
#ifdef CORE_HAS_LAZY_FIELDS
	if (istype(owner, /datum) && istype(value, /atom/movable))
		guarded = lazy_ref_guard(owner, field_name, value)
#endif
	if (istype(value, /atom/movable) && referenced_movables)
		referenced_movables |= value
	if (isnull(guarded) || istext(guarded))
		return guarded
	if (isnum(guarded))
		if (guarded != guarded || guarded > 1e30 || guarded < -1e30)
			return null
		return guarded
	if (ispath(guarded))
		return list("$t" = "path", "v" = "[guarded]")
	if (name_is_icon(field_name, guarded))
		var/icon_text = "[guarded]"
		return length(icon_text) ? list("$t" = "icon", "v" = icon_text) : null
	if (istype(guarded, /datum/lazy_ref))
		var/datum/lazy_ref/R = guarded
		var/atom/movable/live = R.resolve()
		if (live && referenced_movables)
			referenced_movables |= live
		return list(
			"$t" = "lazy_ref",
			"id" = R.target_id,
			"target_type" = R.target_type ? "[R.target_type]" : null,
			"x" = R.last_x,
			"y" = R.last_y,
			"z" = R.last_z,
			"storey" = R.last_storey,
			"holder" = R.last_holder_id,
		)
	if (isturf(guarded))
		var/turf/T = guarded
		return list("$t" = "turf", "x" = T.x, "y" = T.y, "z" = T.z)
	if (isarea(guarded))
		var/area/A = guarded
		return list("$t" = "area", "v" = "[A.type]")
	if (islist(guarded))
		var/list/L = guarded
		var/list/items = list()
		var/assoc = FALSE
		for (var/i in 1 to L.len)
			var/k = L[i]
			var/v = (!isnum(k) && !isnull(k)) ? L[k] : null
			if (!isnull(v))
				assoc = TRUE
			items += list(list(
				encode_value(owner, field_name, k, referenced_movables, depth + 1),
				encode_value(owner, field_name, v, referenced_movables, depth + 1),
			))
		return assoc ? list("$t" = "alist", "items" = items) : list("$t" = "list", "items" = items)
	return null

/datum/sparse_saver/proc/name_is_icon(field_name, value)
	return field_name == "icon" && !isnull(value) && !istext(value) && !isnum(value) && !islist(value)

/// Decodes a value produced by encode_value().
/datum/sparse_saver/proc/decode_value(raw, depth = 0)
	if (depth > SPARSE_MAX_DEPTH || !islist(raw))
		return raw
	var/list/L = raw
	var/tag = L["$t"]
	if (!istext(tag))
		return L
	switch (tag)
		if ("path")
			return istext(L["v"]) ? text2path(L["v"]) : null
		if ("icon")
			return istext(L["v"]) ? sparse_icon_named(L["v"]) : null
		if ("turf")
			return (isnum(L["x"]) && isnum(L["y"]) && isnum(L["z"])) ? locate(L["x"], L["y"], L["z"]) : null
		if ("area")
			var/area_path = istext(L["v"]) ? text2path(L["v"]) : null
			return sparse_area_instance(area_path)
		if ("lazy_ref")
			var/datum/lazy_ref/R = new
			R.target_id = L["id"]
			R.target_type = istext(L["target_type"]) ? text2path(L["target_type"]) : L["target_type"]
			R.last_x = isnum(L["x"]) ? L["x"] : 0
			R.last_y = isnum(L["y"]) ? L["y"] : 0
			R.last_z = isnum(L["z"]) ? L["z"] : 0
			R.last_storey = isnum(L["storey"]) ? L["storey"] : 0
			R.last_holder_id = L["holder"]
			return R
		if ("list")
			var/list/out = list()
			var/list/items = L["items"]
			if (islist(items))
				for (var/list/pair in items)
					if (islist(pair) && pair.len >= 1)
						out += list(decode_value(pair[1], depth + 1))
			return out
		if ("alist")
			var/list/out = list()
			var/list/items = L["items"]
			if (islist(items))
				for (var/list/pair in items)
					if (!islist(pair) || pair.len < 2)
						continue
					var/k = decode_value(pair[1], depth + 1)
					var/v = decode_value(pair[2], depth + 1)
					if (!isnull(k) && !isnum(k) && !isnull(v))
						out[k] = v
					else
						out += list(k)
			return out
	return null

/// Resolves a compiled icon resource by its stringified path name, cached across loads.
/proc/sparse_icon_named(name)
	var/static/list/icons_by_name = null
	if (!icons_by_name)
		icons_by_name = list()
		for (var/atom_type in typesof(/atom))
			var/atom/A = atom_type
			var/found = initial(A.icon)
			if (found && !icons_by_name["[found]"])
				icons_by_name["[found]"] = found
	return icons_by_name[name]

/// Collects changed non-default fields on atom A. When for_print is TRUE, returns raw values for fingerprinting.
/datum/sparse_saver/proc/collect_atom_fields(atom/A, for_print = FALSE, list/leads = null, turf/origin_cell = null, list/referenced_movables = null)
	var/list/out = list()
	for (var/name in A.vars)
		if (is_skipped_var(A, name, for_print))
			continue
		var/val = A.vars[name]
		if (val == initial(A.vars[name]))
			continue
		if (for_print)
			if (istype(val, /atom/movable))
				var/turf/other_t = get_step(val, 0)
				if (other_t && other_t != origin_cell && leads)
					leads |= other_t
			out[name] = val
		else
			var/encoded = encode_value(A, name, val, referenced_movables, 0)
			if (!isnull(encoded) || isnull(val))
				out[name] = encoded
	return out

/// Serializes movable M, its changed fields, hook extras, and nested saveable contents.
/datum/sparse_saver/proc/serialize_movable(atom/movable/M, list/referenced_movables = null, depth = 0)
	if (!should_save_movable(M) || depth > SPARSE_MAX_DEPTH)
		return null
	M.sparse_before_save()
	var/list/record = list("t" = "[M.type]")
	var/list/fields = collect_atom_fields(M, FALSE, null, null, referenced_movables)
	if (length(fields))
		record["v"] = fields
	var/list/extra = core_hooks().sparse_atom_extra_save(M)
	if (islist(extra) && length(extra))
		record["x"] = extra
	var/list/children = list()
	for (var/atom/movable/inner in M.contents)
		if (inner.loc == M && should_save_movable(inner))
			var/list/child_rec = serialize_movable(inner, referenced_movables, depth + 1)
			if (child_rec)
				children += list(child_rec)
	if (length(children))
		record["c"] = children
	return record

/// Serializes one full cell at turf T (turf type, area, changed turf vars, extra hook data, and saveable contents).
/datum/sparse_saver/proc/serialize_cell(turf/T, list/referenced_movables = null)
	T.sparse_before_save()
	var/list/turf_rec = list("t" = "[T.type]")
	if (isarea(T.loc))
		turf_rec["a"] = "[T.loc.type]"
	var/list/fields = collect_atom_fields(T, FALSE, null, null, referenced_movables)
	if (length(fields))
		turf_rec["v"] = fields
	var/list/extra = core_hooks().sparse_atom_extra_save(T)
	if (islist(extra) && length(extra))
		turf_rec["x"] = extra
	var/list/cell = list("turf" = turf_rec)
	var/list/inside = list()
	for (var/atom/movable/M in T.contents) // any storey: cell save covers the entire tile column
		if (M.loc == T && should_save_movable(M))
			var/list/m_rec = serialize_movable(M, referenced_movables, 0)
			if (m_rec)
				inside += list(m_rec)
	if (length(inside))
		cell["contents"] = inside
	return cell

// ---------------------------------------------------------------------------
// Level serialization and deserialization (data structures)

/// Builds a serializable sparse (or full) level payload list for z-level z.
/datum/sparse_saver/proc/capture_level(z)
	if (!isnum(z) || z < 1 || z > world.maxz || z != round(z))
		last_error = "Invalid z-level [z]."
		return null
	var/list/baselines = prepare_baselines(z)
	var/datum/sparse_baseline/base = length(baselines) ? baselines[1] : null
	var/datum/sparse_plain_writer/plain = (base && base.plain_cells) ? new /datum/sparse_plain_writer(src) : null
	var/asleep_proc = (base && base.cell_asleep) ? (istext(base.cell_asleep) ? text2path(base.cell_asleep) : base.cell_asleep) : null

	var/list/cells = list()
	var/list/saved_turfs = list()
	var/list/referenced_movables = list()
	var/list/c_state = dirty_chunk_state(z)
	var/can_fast_skip = c_state && base && !istype(base, /datum/sparse_baseline/authored)
	fast_clean_cells = 0

	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/turf/T = locate(x, y, z)
			if (!T)
				continue
			if (base)
				if (can_fast_skip && T.type == base.cell_type(x, y) && (!base.area || T.loc == base.area) && chunk_untouched_fast(T, c_state))
					if (plain)
						plain.add(0)
					continue
				var/is_asleep = asleep_proc && T.type == base.turf_type && (!base.area || T.loc == base.area) && !T.contents.len && call(asleep_proc)(T)
				if (is_asleep || base.untouched(T))
					if (plain)
						plain.add(0)
					continue
				if (plain && ((baselines.len > 1 && plain.add_later(T, baselines)) || plain.add_turf(T)))
					continue
			if (plain)
				plain.add(0)
			cells["[x],[y]"] = serialize_cell(T, referenced_movables)
			saved_turfs[T] = TRUE
		SPARSE_TICK_CHECK

	// On keeps_map (authored) levels, promote any omitted cell that changed mid-walk or shares a
	// reference link (either direction) with a saved cell so no restored link duplicates or drops its peer.
	if (base && istype(base, /datum/sparse_baseline/authored))
		var/datum/sparse_baseline/authored/AB = base
		var/list/promoted = list()
		for (var/y in 1 to world.maxy)
			for (var/x in 1 to world.maxx)
				var/idx = (y - 1) * world.maxx + x
				var/turf/T = locate(x, y, z)
				if (AB.left_out[idx] && T && (T.contents.len + 1 != AB.left_out[idx]) && !saved_turfs[T] && !AB.untouched(T))
					cells["[x],[y]"] = serialize_cell(T, referenced_movables)
					saved_turfs[T] = TRUE
					promoted += idx
			SPARSE_TICK_CHECK
		var/changed = TRUE
		var/passes = 0
		while (changed && passes < 64)
			passes++
			changed = FALSE
			for (var/atom/movable/M as anything in referenced_movables.Copy())
				var/turf/MT = get_step(M, 0)
				if (MT && MT.z == z && !saved_turfs[MT])
					var/midx = (MT.y - 1) * world.maxx + MT.x
					cells["[MT.x],[MT.y]"] = serialize_cell(MT, referenced_movables)
					saved_turfs[MT] = TRUE
					promoted += midx
					AB.leads -= "[midx]"
					changed = TRUE
			for (var/cell_key in AB.leads.Copy())
				var/cidx = text2num(cell_key)
				var/turf/CT = locate((cidx - 1) % world.maxx + 1, round((cidx - 1) / world.maxx) + 1, z)
				if (!CT || saved_turfs[CT])
					AB.leads -= cell_key
					continue
				for (var/turf/target_turf in AB.leads[cell_key])
					if (saved_turfs[target_turf])
						cells["[CT.x],[CT.y]"] = serialize_cell(CT, referenced_movables)
						saved_turfs[CT] = TRUE
						promoted += cidx
						AB.leads -= cell_key
						changed = TRUE
						break
			SPARSE_TICK_CHECK
		if (plain && promoted.len)
			plain.forget(promoted)

	var/list/payload = list(
		"format" = SPARSE_SAVER_FORMAT,
		"z" = z,
		"maxx" = world.maxx,
		"maxy" = world.maxy,
		"cells" = cells,
	)
	if (base)
		var/list/plain_data = plain ? plain.export_data() : null
		var/marked = base.per_cell || !isnull(plain_data)
		var/list/header = list(
			"kind" = base.kind,
			"turf" = marked ? SPARSE_PLAIN_MARKER : "[base.turf_type]",
			"cells" = length(cells),
		)
		if (marked)
			header["baseline"] = "[base.turf_type]"
		if (base.area)
			header["area"] = "[base.area.type]"
		if (!isnull(base.seed))
			header["seed"] = base.seed
		if (plain_data)
			header["plain"] = plain_data
		payload["sparse"] = header
	return payload

/// Validates a decoded level payload (and checks kept cells on keeps_map levels) BEFORE mutating the world.
/// Returns a prepared validation bundle list on success, or null with last_error set.
/datum/sparse_saver/proc/preflight_level_payload(z, list/payload)
	if (!islist(payload) || payload["format"] != SPARSE_SAVER_FORMAT)
		last_error = "Unsupported sparse level format on level [z]."
		return null
	if (payload["maxx"] != world.maxx || payload["maxy"] != world.maxy)
		last_error = "Saved level [z] dimensions ([payload["maxx"]]x[payload["maxy"]]) do not match world ([world.maxx]x[world.maxy])."
		return null
	var/list/cells = payload["cells"]
	if (!islist(cells))
		last_error = "Missing cells table on level [z]."
		return null
	var/total = world.maxx * world.maxy
	var/list/full_mask = new /list(total)
	var/full_count = 0
	for (var/coord in cells)
		var/list/xy = splittext(coord, ",")
		if (xy.len != 2)
			last_error = "Invalid cell coordinate '[coord]' on level [z]."
			return null
		var/x = text2num(xy[1])
		var/y = text2num(xy[2])
		if (!isnum(x) || !isnum(y) || x < 1 || x > world.maxx || y < 1 || y > world.maxy || x != round(x) || y != round(y) || "[x],[y]" != coord)
			last_error = "Cell coordinate '[coord]' is outside level [z]."
			return null
		var/idx = (y - 1) * world.maxx + x
		if (full_mask[idx])
			last_error = "Duplicate cell '[coord]' on level [z]."
			return null
		var/list/cell_rec = cells[coord]
		if (!islist(cell_rec) || !islist(cell_rec["turf"]))
			last_error = "Malformed cell record at '[coord]' on level [z]."
			return null
		full_mask[idx] = TRUE
		full_count++

	var/list/raw_sparse = payload["sparse"]
	if (isnull(raw_sparse))
		return list("cells" = cells, "full_mask" = full_mask)
	if (!islist(raw_sparse))
		last_error = "Malformed sparse header on level [z]."
		return null

	var/marked = ("baseline" in raw_sparse)
	var/has_plain = !isnull(raw_sparse["plain"])
	if ((has_plain || marked) && (raw_sparse["turf"] != SPARSE_PLAIN_MARKER || !marked))
		last_error = "Invalid sparse plain/baseline marker on level [z]."
		return null
	var/turf_text = marked ? raw_sparse["baseline"] : raw_sparse["turf"]
	var/turf_path = ispath(turf_text, /turf) ? turf_text : (istext(turf_text) ? text2path(turf_text) : null)
	if (!ispath(turf_path, /turf))
		last_error = "Unknown baseline turf '[turf_text]' on level [z]."
		return null
	if (!isnum(raw_sparse["cells"]) || raw_sparse["cells"] != full_count)
		last_error = "Sparse cell count ([raw_sparse["cells"]]) differs from saved cells ([full_count]) on level [z]."
		return null

	var/list/norm_header = list(
		"kind" = raw_sparse["kind"],
		"turf" = turf_path,
		"area" = raw_sparse["area"],
		"cells" = full_count,
		"seed" = raw_sparse["seed"],
	)
	var/datum/sparse_baseline/base = baseline_for_header(norm_header, z)
	if (!base)
		return null

	var/list/plain_grid = null
	var/list/plain_templates = null
	if (has_plain)
		if (!base.plain_cells)
			last_error = "Plain cells are not permitted on '[base.kind]' level [z]."
			return null
		var/list/plain_data = raw_sparse["plain"]
		if (!islist(plain_data))
			last_error = "Malformed plain cell block on level [z]."
			return null
		var/tpl_count = plain_data["count"]
		var/list/raw_tpls = plain_data["templates"]
		var/list/runs = plain_data["runs"]
		if (!isnum(tpl_count) || tpl_count < 1 || tpl_count > SPARSE_PLAIN_TEMPLATE_LIMIT || tpl_count != round(tpl_count) || !islist(raw_tpls) || raw_tpls.len != tpl_count)
			last_error = "Invalid plain template table on level [z]."
			return null
		plain_templates = list()
		for (var/i in 1 to tpl_count)
			var/list/rt = raw_tpls[i]
			if (!islist(rt))
				last_error = "Malformed plain template [i] on level [z]."
				return null
			var/t_path = ispath(rt["type"], /turf) ? rt["type"] : (istext(rt["type"]) ? text2path(rt["type"]) : null)
			if (!ispath(t_path, /turf))
				last_error = "Unknown turf '[rt["type"]]' in plain template [i] on level [z]."
				return null
			var/a_path = null
			if (!isnull(rt["area"]))
				a_path = ispath(rt["area"], /area) ? rt["area"] : (istext(rt["area"]) ? text2path(rt["area"]) : null)
				if (!ispath(a_path, /area))
					last_error = "Unknown area '[rt["area"]]' in plain template [i] on level [z]."
					return null
			var/list/t_fields = islist(rt["fields"]) ? rt["fields"] : null
			if (!t_fields)
				last_error = "Missing fields list in plain template [i] on level [z]."
				return null
			for (var/fk in t_fields)
				if (!istext(fk) || !length(fk) || sparse_structural_var(fk) || !sparse_is_plain_scalar(t_fields[fk]) || ispath(t_fields[fk]))
					last_error = "Invalid field '[fk]' in plain template [i] on level [z]."
					return null
			var/datum/sparse_baseline/later_base = null
			if (!isnull(rt["baseline"]))
				later_base = baseline_for_header(list(
					"kind" = rt["baseline"],
					"turf" = t_path,
					"area" = a_path,
					"seed" = rt["seed"],
				), z)
				if (!later_base)
					return null
			plain_templates += list(list(
				"type" = t_path,
				"area" = sparse_area_instance(a_path),
				"fields" = t_fields,
				"baseline" = later_base,
			))
		if (!islist(runs) || !runs.len || (runs.len % 2))
			last_error = "Invalid plain cell runs on level [z]."
			return null
		plain_grid = new /list(total)
		var/cursor = 0
		for (var/i = 1, i <= runs.len, i += 2)
			var/tpl_num = runs[i]
			var/rlen = runs[i + 1]
			if (!isnum(tpl_num) || tpl_num < 0 || tpl_num > tpl_count || tpl_num != round(tpl_num) || !isnum(rlen) || rlen < 1 || rlen != round(rlen) || cursor + rlen > total)
				last_error = "Out-of-bounds plain cell run on level [z]."
				return null
			for (var/n in 1 to rlen)
				cursor++
				if (tpl_num && full_mask[cursor])
					last_error = "Cell index [cursor] on level [z] is marked both plain and full."
					return null
				plain_grid[cursor] = tpl_num
			SPARSE_TICK_CHECK
		if (cursor != total)
			last_error = "Plain cell runs cover [cursor] of [total] cells on level [z]."
			return null

	if (base.keeps_map)
		var/list/kept = new /list(total)
		for (var/idx in 1 to total)
			if (!full_mask[idx] && (!plain_grid || !plain_grid[idx]))
				kept[idx] = TRUE
		var/refusal = base.check_kept(kept)
		if (refusal)
			last_error = refusal
			return null

	return list(
		"cells" = cells,
		"full_mask" = full_mask,
		"baseline" = base,
		"plain_grid" = plain_grid,
		"plain_templates" = plain_templates,
	)

/// Applies a preflighted level bundle to z-level z, reconstructing baseline, plain, and full cells.
/datum/sparse_saver/proc/apply_level_bundle(z, list/bundle, list/restored_atoms)
	var/list/cells = bundle["cells"]
	var/list/full_mask = bundle["full_mask"]
	var/datum/sparse_baseline/base = bundle["baseline"]
	var/list/plain_grid = bundle["plain_grid"]
	var/list/plain_templates = bundle["plain_templates"]

	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/idx = (y - 1) * world.maxx + x
			if (full_mask[idx])
				var/turf/FT = restore_full_cell(x, y, z, cells["[x],[y]"], restored_atoms)
				if (FT)
					restored_atoms += FT
				continue
			var/tpl_num = plain_grid ? plain_grid[idx] : 0
			if (tpl_num)
				var/list/tpl = plain_templates[tpl_num]
				var/datum/sparse_baseline/later = tpl["baseline"]
				var/t_type = later ? later.cell_type(x, y) : tpl["type"]
				var/area/t_area = later ? later.cell_area(x, y) : tpl["area"]
				var/list/t_fields = later ? (later.cell_fields(x, y) || list()) : tpl["fields"]
				var/turf/PT = restore_baseline_or_plain_cell(x, y, z, t_type, t_area, t_fields)
				if (PT)
					restored_atoms += PT
				continue
			if (!base || base.keeps_map)
				continue
			var/turf/BT = restore_baseline_or_plain_cell(x, y, z, base.cell_type(x, y), base.cell_area(x, y), base.cell_fields(x, y))
			if (BT)
				restored_atoms += BT
		SPARSE_TICK_CHECK

/// Clears saveable contents on turf T before rebuilding it. Preserves connected player mobs.
/datum/sparse_saver/proc/clear_cell_contents(turf/T)
	for (var/atom/movable/M in T.contents.Copy()) // any storey: cell clear covers the entire tile column
		if (M.loc != T)
			continue
		if (ismob(M))
			var/mob/L = M
			if (L.ckey)
				continue
		if (should_save_movable(M))
			sparse_retire_replaced_movable(M)
			qdel(M)

/// Drops persistent_id registrations of a movable tree being replaced during cell restoration so newly
/// restored entries with the same persistent_ids bind cleanly without colliding against old live instances.
/proc/sparse_retire_replaced_movable(atom/movable/M)
#ifdef CORE_HAS_LAZY_REF
	if (M.persistent_id)
		if (lazy_ref_live)
			lazy_ref_live -= M.persistent_id
		M.persistent_id = null
#endif
	for (var/atom/movable/inner in M.contents)
		sparse_retire_replaced_movable(inner)

/// Replaces turf at (x, y, z) with turf_path when different, returning the live turf at (x, y, z).
/datum/sparse_saver/proc/place_turf_type(x, y, z, turf_path)
	var/turf/T = locate(x, y, z)
	if (!T || !ispath(turf_path, /turf))
		return T
	if (T.type != turf_path)
		core_hooks().sparse_change_turf(T, turf_path)
		T = locate(x, y, z)
	return T

/// Resets saved scalar vars omitted from `applied_fields` back to `initial()` so constructor randomization does not drift.
/datum/sparse_saver/proc/reset_omitted_turf_vars(turf/T, list/applied_fields = null)
	for (var/name in T.vars)
		if (is_skipped_var(T, name))
			continue
		if (applied_fields && (name in applied_fields))
			continue
		var/def_val = initial(T.vars[name])
		if (sparse_is_plain_scalar(def_val) && T.vars[name] != def_val)
			T.vars[name] = def_val

/datum/sparse_saver/proc/restore_baseline_or_plain_cell(x, y, z, turf_path, area/target_area, list/fields)
	var/turf/T = locate(x, y, z)
	if (!T)
		return null
	clear_cell_contents(T)
	T = place_turf_type(x, y, z, turf_path)
	if (!T)
		return null
	if (target_area)
		sparse_assign_area(T, target_area)
	if (islist(fields) && length(fields))
		for (var/name in fields)
			if ((name in T.vars) && !sparse_structural_var(name))
				T.vars[name] = decode_value(fields[name])
	reset_omitted_turf_vars(T, fields)
	return T

/datum/sparse_saver/proc/restore_full_cell(x, y, z, list/cell_rec, list/restored_atoms)
	var/turf/T = locate(x, y, z)
	if (!T)
		return null
	clear_cell_contents(T)
	var/list/turf_rec = cell_rec["turf"]
	var/turf_path = ispath(turf_rec["t"], /turf) ? turf_rec["t"] : (istext(turf_rec["t"]) ? text2path(turf_rec["t"]) : null)
	if (ispath(turf_path, /turf))
		T = place_turf_type(x, y, z, turf_path)
	if (!T)
		return null
	if (istext(turf_rec["a"]))
		var/area/A = sparse_area_instance(text2path(turf_rec["a"]))
		if (A)
			sparse_assign_area(T, A)
	var/list/saved_vars = turf_rec["v"]
	apply_atom_vars(T, saved_vars)
	reset_omitted_turf_vars(T, saved_vars)
	if (islist(turf_rec["x"]))
		core_hooks().sparse_atom_extra_load(T, turf_rec["x"])
	var/list/contents_list = cell_rec["contents"]
	if (islist(contents_list))
		for (var/list/m_rec in contents_list)
			restore_movable(m_rec, T, restored_atoms, 0)
	return T

/datum/sparse_saver/proc/apply_atom_vars(atom/A, list/saved_vars)
	if (!islist(saved_vars) || !length(saved_vars))
		return
	var/list/applied_names = list()
	for (var/name in saved_vars)
		if (sparse_structural_var(name) || !(name in A.vars))
			continue
		if (name == "icon" && saved_vars[name] == "")
			continue
		A.vars[name] = decode_value(saved_vars[name])
		applied_names += name
#ifdef CORE_HAS_LAZY_REF
	lazy_ref_note_restored(A)
#endif
#ifdef CORE_HAS_LAZY_FIELDS
	lazy_ref_guard_restore_fields(A, applied_names)
#endif

/datum/sparse_saver/proc/restore_movable(list/record, atom/where, list/restored_atoms, depth = 0)
	if (!islist(record) || depth > SPARSE_MAX_DEPTH)
		return null
	var/path = ispath(record["t"], /atom/movable) ? record["t"] : (istext(record["t"]) ? text2path(record["t"]) : null)
	if (!ispath(path, /atom/movable))
		return null
	var/atom/movable/M = new path(where)
	// Remove default constructor-spawned contents before restoring saved contents.
	for (var/atom/movable/spawned in M.contents.Copy())
		if (spawned.loc == M && should_save_movable(spawned))
			qdel(spawned)
	var/list/saved_vars = record["v"]
	apply_atom_vars(M, saved_vars)
	if (!saved_vars || !("pixel_x" in saved_vars))
		if (M.pixel_x != initial(M.pixel_x))
			M.pixel_x = initial(M.pixel_x)
	if (!saved_vars || !("pixel_y" in saved_vars))
		if (M.pixel_y != initial(M.pixel_y))
			M.pixel_y = initial(M.pixel_y)
	if (islist(record["x"]))
		core_hooks().sparse_atom_extra_load(M, record["x"])
	var/list/children = record["c"]
	if (islist(children))
		for (var/list/c_rec in children)
			restore_movable(c_rec, M, restored_atoms, depth + 1)
	restored_atoms += M
	return M

// ---------------------------------------------------------------------------
// Savefile (/savefile) and atomic JSON folder backends

/proc/sparse_normalize_folder(folder)
	if (!istext(folder) || !length(folder))
		return null
	if (findtext(folder, ".."))
		return null
	var/clean = replacetext(folder, "\\", "/")
	if (copytext(clean, length(clean)) != "/")
		clean += "/"
	return clean

/// Writes a single level's sparse representation into /savefile F (`/sparse` header + `/level_json`).
/datum/sparse_saver/proc/write_level_savefile(savefile/F, z)
	if (!istype(F))
		last_error = "A valid /savefile is required."
		return FALSE
	var/list/payload = capture_level(z)
	if (!payload)
		return FALSE
	var/list/header = payload["sparse"]
	if (islist(header))
		F["/sparse/kind"] << header["kind"]
		F["/sparse/turf"] << header["turf"]
		if ("baseline" in header)
			F["/sparse/baseline"] << header["baseline"]
		if ("area" in header)
			F["/sparse/area"] << header["area"]
		F["/sparse/cells"] << header["cells"]
		if ("seed" in header)
			F["/sparse/seed"] << header["seed"]
		if (islist(header["plain"]))
			var/list/plain = header["plain"]
			F["/sparse/plain/count"] << plain["count"]
			F["/sparse/plain/runs"] << plain["runs"]
			var/list/tpls = plain["templates"]
			for (var/i in 1 to tpls.len)
				var/list/tpl = tpls[i]
				F["/sparse/plain/[i]/type"] << tpl["type"]
				F["/sparse/plain/[i]/area"] << tpl["area"]
				F["/sparse/plain/[i]/fields"] << tpl["fields"]
				if ("baseline" in tpl)
					F["/sparse/plain/[i]/baseline"] << tpl["baseline"]
				if ("seed" in tpl)
					F["/sparse/plain/[i]/seed"] << tpl["seed"]
	F["/format"] << SPARSE_SAVER_FORMAT
	F["/z"] << z
	F["/maxx"] << world.maxx
	F["/maxy"] << world.maxy
	F["/level_json"] << json_encode(payload)
	return TRUE

/// Reads the `/sparse` header of a level /savefile without mutating absent keys, or returns null for a full level.
/datum/sparse_saver/proc/read_savefile_header(savefile/F)
	if (!istype(F))
		return null
	F.cd = "/"
	if (!("sparse" in F.dir))
		return null
	F.cd = "/sparse"
	var/list/keys = F.dir.Copy()
	F.cd = "/"
	if (!("kind" in keys) || !("turf" in keys) || !("cells" in keys))
		return null
	var/marked = ("baseline" in keys)
	return list(
		"kind" = F["/sparse/kind"],
		"turf" = marked ? F["/sparse/baseline"] : F["/sparse/turf"],
		"area" = ("area" in keys) ? F["/sparse/area"] : null,
		"cells" = F["/sparse/cells"],
		"plain" = ("plain" in keys) ? TRUE : FALSE,
		"seed" = ("seed" in keys) ? F["/sparse/seed"] : null,
	)

/// Loads a single level from /savefile F written by write_level_savefile().
/datum/sparse_saver/proc/read_level_savefile(savefile/F, z)
	if (!istype(F))
		last_error = "A valid /savefile is required."
		return FALSE
	F.cd = "/"
	if (!("level_json" in F.dir))
		last_error = "Savefile for level [z] has no /level_json payload."
		return FALSE
	var/raw = F["/level_json"]
	var/list/payload = null
	try
		payload = json_decode(raw)
	catch
		last_error = "Could not decode /level_json on level [z]."
		return FALSE
	var/list/bundle = preflight_level_payload(z, payload)
	if (!bundle)
		return FALSE
	var/was_loading = loading
	loading = TRUE
	var/list/restored = list()
	try
		retire_bundle_replaced_ids(z, bundle)
		apply_level_bundle(z, bundle, restored)
		finalize_restored_levels(list(z), restored)
	catch (var/exception/E)
		loading = was_loading
#ifdef CORE_HAS_LAZY_REF
		if (!was_loading)
			lazy_ref_settle_waiting(FALSE)
#endif
		last_error = "[E.name] ([E.file]:[E.line])"
		return FALSE
	loading = was_loading
	return TRUE

/// Atomically saves every requested z-level (defaults to `core_hooks().sparse_saved_levels()`) to `folder`.
/// Writes to a sibling pending directory with `complete.txt` last before swapping, so an interrupted save
/// never corrupts the previous completed save. Returns a summary list, or null on failure.
/datum/sparse_saver/proc/save_world(folder = "data/sparse_save/current/", list/levels = null, reason = "manual")
	if (saving || loading)
		last_error = saving ? "A sparse save is already running." : "Cannot save while a sparse load is running."
		return null
	var/target_dir = sparse_normalize_folder(folder)
	if (!target_dir)
		last_error = "Invalid save folder '[folder]'."
		return null
	if (!levels)
		levels = core_hooks().sparse_saved_levels()
	if (!islist(levels) || !length(levels))
		last_error = "No z-levels selected to save."
		return null

	var/trimmed = copytext(target_dir, 1, length(target_dir))
	var/pending_dir = "[trimmed].pending/"
	var/backup_dir = "[trimmed].prev/"

	saving = TRUE
	last_error = null
	var/started = world.timeofday
	var/total_cells = 0
	var/list/counts = list()
	var/list/kinds = list()
	try
		if (fexists(pending_dir))
			fdel(pending_dir)
		for (var/z in levels)
			var/list/payload = capture_level(z)
			if (!payload)
				saving = FALSE
				fdel(pending_dir)
				return null
			var/cell_count = length(payload["cells"])
			var/list/sh = payload["sparse"]
			counts["[z]"] = cell_count
			kinds["[z]"] = islist(sh) ? sh["kind"] : "full"
			total_cells += cell_count
			var/level_path = "[pending_dir]z[z].json"
			if (!text2file(json_encode(payload), level_path) || !fexists(level_path))
				last_error = "Could not write [level_path]."
				saving = FALSE
				fdel(pending_dir)
				return null
		var/list/meta = list(
			"format" = SPARSE_SAVER_FORMAT,
			"world_id" = core_hooks().world_id(),
			"maxx" = world.maxx,
			"maxy" = world.maxy,
			"maxz" = world.maxz,
			"levels" = levels,
			"kinds" = kinds,
			"cells" = counts,
			"total_cells" = total_cells,
			"reason" = reason,
		)
		if (!text2file(json_encode(meta), "[pending_dir]meta.json") || !text2file("ok\n", "[pending_dir]complete.txt") || !fexists("[pending_dir]complete.txt"))
			last_error = "Could not write save completion marker in [pending_dir]."
			saving = FALSE
			fdel(pending_dir)
			return null
		if (fexists(backup_dir))
			fdel(backup_dir)
		if (fexists("[target_dir]complete.txt"))
			fcopy(target_dir, backup_dir)
		if (fexists(target_dir))
			fdel(target_dir)
		fcopy(pending_dir, target_dir)
		if (!fexists("[target_dir]complete.txt"))
			if (fexists("[backup_dir]complete.txt"))
				fdel(target_dir)
				fcopy(backup_dir, target_dir)
			last_error = "Could not publish pending sparse save to [target_dir]."
			saving = FALSE
			return null
		fdel(pending_dir)
		if (fexists(backup_dir))
			fdel(backup_dir)
#ifdef CORE_HAS_LAZY_FIELDS
		lazy_ref_report().flush()
#endif
	catch (var/exception/E)
		saving = FALSE
		last_error = "[E.name] ([E.file]:[E.line])"
		core_hooks().caught_error(E, "Sparse saver: save_world")
		return null

	saving = FALSE
	last_summary = list(
		"ok" = TRUE,
		"levels" = levels.Copy(),
		"kinds" = kinds,
		"cells" = counts,
		"total_cells" = total_cells,
		"seconds" = round((world.timeofday - started) / 10, 0.01),
	)
	return last_summary

/// Reads `meta.json` from `folder` (falling back to `.pending/` or `.prev/` if interrupted mid-swap), or returns null.
/datum/sparse_saver/proc/read_world_meta(folder = "data/sparse_save/current/")
	var/target_dir = sparse_normalize_folder(folder)
	if (!target_dir)
		return null
	var/trimmed = copytext(target_dir, 1, length(target_dir))
	for (var/candidate in list(target_dir, "[trimmed].pending/", "[trimmed].prev/"))
		if (!fexists("[candidate]complete.txt") || !fexists("[candidate]meta.json"))
			continue
		var/list/meta = null
		try
			meta = json_decode(file2text("[candidate]meta.json"))
		catch
			meta = null
		if (islist(meta) && meta["format"] == SPARSE_SAVER_FORMAT)
			meta["_resolved_folder"] = candidate
			return meta
	return null

/// Preflights every saved level in `folder` first, then restores all levels, settles lazy references,
/// and invokes `sparse_after_load()` and `core_hooks().sparse_level_loaded(z)`. Returns TRUE on success.
/datum/sparse_saver/proc/load_world(folder = "data/sparse_save/current/", list/levels = null)
	if (saving || loading)
		last_error = loading ? "A sparse load is already running." : "Cannot load while a sparse save is running."
		return FALSE
	last_error = null
	var/list/meta = read_world_meta(folder)
	if (!meta)
		last_error = "No complete sparse save found in '[folder]'."
		return FALSE
	if (meta["maxx"] != world.maxx || meta["maxy"] != world.maxy)
		last_error = "Saved world dimensions ([meta["maxx"]]x[meta["maxy"]]) do not match running world ([world.maxx]x[world.maxy])."
		return FALSE
	var/active_dir = meta["_resolved_folder"]
	var/list/target_levels = levels || meta["levels"]
	if (!islist(target_levels) || !length(target_levels))
		last_error = "Save metadata lists no levels to load."
		return FALSE

	// Phase 1: preflight every level before mutating a single turf.
	var/list/bundles = list()
	var/list/ordered_z = list()
	for (var/z in target_levels)
		if (!isnum(z) || z < 1 || z > world.maxz || z != round(z))
			last_error = "Saved level [z] does not exist in the running world (maxz=[world.maxz])."
			return FALSE
		var/level_file = "[active_dir]z[z].json"
		if (!fexists(level_file))
			last_error = "Missing level file [level_file]."
			return FALSE
		var/list/payload = null
		try
			payload = json_decode(file2text(level_file))
		catch
			last_error = "Could not decode [level_file]."
			return FALSE
		var/list/bundle = preflight_level_payload(z, payload)
		if (!bundle)
			return FALSE
		bundles["[z]"] = bundle
		ordered_z += z

	// Phase 2: retire persistent_ids of movables on cells about to be replaced, then apply bundles.
	loading = TRUE
	var/started = world.timeofday
	var/list/restored = list()
	var/loaded_cells = 0
	try
		for (var/z in ordered_z)
			retire_bundle_replaced_ids(z, bundles["[z]"])
		for (var/z in ordered_z)
			var/list/b = bundles["[z]"]
			loaded_cells += length(b["cells"])
			apply_level_bundle(z, b, restored)
		finalize_restored_levels(ordered_z, restored)
	catch (var/exception/E)
		loading = FALSE
#ifdef CORE_HAS_LAZY_REF
		lazy_ref_settle_waiting(FALSE)
#endif
		last_error = "[E.name] ([E.file]:[E.line])"
		core_hooks().caught_error(E, "Sparse saver: load_world")
		return FALSE

	loading = FALSE
	last_summary = list(
		"ok" = TRUE,
		"levels" = ordered_z,
		"loaded_cells" = loaded_cells,
		"restored_atoms" = length(restored),
		"seconds" = round((world.timeofday - started) / 10, 0.01),
	)
	return TRUE

/datum/sparse_saver/proc/finalize_restored_levels(list/levels, list/restored_atoms)
#ifdef CORE_HAS_LAZY_REF
	lazy_ref_settle_waiting(TRUE)
#endif
	for (var/atom/A as anything in restored_atoms)
		if (A && !QDELETED(A))
			A.sparse_after_load()
	for (var/z in levels)
		if (dirty_chunks && dirty_chunks["[z]"])
			enable_dirty_tracking(z, dirty_chunks["[z]"]["size"])
		core_hooks().sparse_level_loaded(z)

/// Pre-clears persistent_id registrations on every cell that `bundle` will rebuild so forward lazy-reference
/// bindings during `apply_level_bundle()` never latch onto old pre-load map atoms scheduled for deletion.
/datum/sparse_saver/proc/retire_bundle_replaced_ids(z, list/bundle)
	var/list/full_mask = bundle["full_mask"]
	var/datum/sparse_baseline/base = bundle["baseline"]
	var/list/plain_grid = bundle["plain_grid"]
	var/keeps_untouched = base && base.keeps_map
	for (var/y in 1 to world.maxy)
		for (var/x in 1 to world.maxx)
			var/idx = (y - 1) * world.maxx + x
			if (keeps_untouched && !full_mask[idx] && (!plain_grid || !plain_grid[idx]))
				continue
			var/turf/T = locate(x, y, z)
			if (!T)
				continue
			for (var/atom/movable/M in T.contents) // any storey: cell restore covers the entire tile column
				if (M.loc != T)
					continue
				if (ismob(M))
					var/mob/L = M
					if (L.ckey)
						continue
				if (should_save_movable(M))
					sparse_retire_replaced_movable(M)
		SPARSE_TICK_CHECK

#undef SPARSE_SAVER_FORMAT
#undef SPARSE_PLAIN_MARKER
#undef SPARSE_PLAIN_TEMPLATE_LIMIT
#undef SPARSE_MAX_DEPTH
#undef SPARSE_TICK_CHECK
