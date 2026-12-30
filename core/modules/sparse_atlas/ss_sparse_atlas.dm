// Sparse Bubble Atlas subsystem (/datum/subsystem/sparse_atlas) and O(1) public query helpers.
// Manages per-z /datum/sparse_bubble_atlas instances, refreshes OVERLAY interest bubbles from
// core_hooks().sparse_atlas_interest_points(z), and idles at O(0) CPU when no atlases are registered.

// Uninitialized global pointer: zero opcodes in BYOND's global initialiser.
var/global/datum/subsystem/sparse_atlas/SSsparse_atlas

/// Returns the Sparse Bubble Atlas subsystem singleton, resolving via scheduler() or lazy creation.
/proc/sparse_atlas_ss()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/sparse_atlas
#endif
	if (SSsparse_atlas && !QDELETED(SSsparse_atlas))
		return SSsparse_atlas
	var/datum/scheduler/M = scheduler()
	if (M && M.subsystems)
		var/datum/subsystem/sparse_atlas/found = M.get(/datum/subsystem/sparse_atlas)
		if (found && !QDELETED(found))
			SSsparse_atlas = found
			if (!SSsparse_atlas.initialized)
				SSsparse_atlas.Initialize()
				SSsparse_atlas.initialized = TRUE
			return SSsparse_atlas
	SSsparse_atlas = new /datum/subsystem/sparse_atlas
	SSsparse_atlas.Initialize()
	SSsparse_atlas.initialized = TRUE
	return SSsparse_atlas

/datum/subsystem/sparse_atlas
	name = "Sparse Atlas"
	wait = 20
	priority = 36
	// Lazy per-z atlases: "[z]" -> /datum/sparse_bubble_atlas.
	var/list/atlases = null
	var/tmp/ticks_active = 0

/datum/subsystem/sparse_atlas/Initialize()
	if (SSsparse_atlas && SSsparse_atlas != src)
		atlases = SSsparse_atlas.atlases
	SSsparse_atlas = src
	return SS_INIT_SUCCESS

/// Returns the registered /datum/sparse_bubble_atlas for z-level z, or null when absent.
/datum/subsystem/sparse_atlas/proc/get_atlas(z)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/sparse_bubble_atlas
#endif
	if (!atlases || !isnum(z) || z < 1)
		return null
	var/zkey = "[round(z)]"
	var/datum/sparse_bubble_atlas/A = atlases[zkey]
	if (!istype(A) || QDELETED(A))
		LAZYREMOVE(atlases, zkey)
		return null
	return A

/// Registers atlas A for its z-level, replacing any prior atlas on that level.
/datum/subsystem/sparse_atlas/proc/register_atlas(datum/sparse_bubble_atlas/A)
	if (!istype(A) || QDELETED(A) || !isnum(A.z) || A.z < 1)
		return FALSE
	LAZYSET(atlases, "[round(A.z)]", A)
	return TRUE

/// Unregisters and deletes any atlas on z-level z.
/datum/subsystem/sparse_atlas/proc/unregister_atlas(z)
	if (!atlases || !isnum(z))
		return FALSE
	var/zkey = "[round(z)]"
	var/datum/sparse_bubble_atlas/A = atlases[zkey]
	if (!(zkey in atlases))
		return FALSE
	LAZYREMOVE(atlases, zkey)
	if (istype(A) && !QDELETED(A))
		qdel(A)
	return TRUE

/// Ensures an atlas exists for z-level z when core_hooks().sparse_atlas_mode(z) is non-zero (or explicit mode is given).
/datum/subsystem/sparse_atlas/proc/ensure_atlas(z, explicit_mode = null, log_w = 0, log_h = 0, sq_size = SPARSE_ATLAS_DEFAULT_SQUARE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/sparse_bubble_atlas
#endif
	if (!isnum(z) || z < 1)
		return null
	var/zi = round(z)
	var/datum/sparse_bubble_atlas/existing = get_atlas(zi)
	if (existing)
		if (log_w > 0 && log_h > 0 && (existing.logical_width != log_w || existing.logical_height != log_h))
			existing.configure_dimensions(log_w, log_h)
		return existing
	var/datum/core_hooks/hooks = core_hooks()
	var/m = isnull(explicit_mode) ? hooks.sparse_atlas_mode(zi) : explicit_mode
	if (!isnum(m) || m == SPARSE_ATLAS_MODE_DISABLED)
		return null
	var/w = log_w
	var/h = log_h
	if (w <= 0 || h <= 0)
		var/list/sz = hooks.sparse_atlas_logical_size(zi)
		if (islist(sz) && sz.len >= 2 && isnum(sz[1]) && isnum(sz[2]))
			w = sz[1]
			h = sz[2]
		else
			w = max(1, world.maxx)
			h = max(1, world.maxy)
	var/datum/sparse_bubble_atlas/A = new /datum/sparse_bubble_atlas(zi, m, w, h, sq_size)
	register_atlas(A)
	if (m == SPARSE_ATLAS_MODE_OVERLAY)
		A.sync_overlay_interests(hooks.sparse_atlas_interest_points(zi), hooks.sparse_atlas_overlay_radius(zi))
	return A

/// Refreshes all active OVERLAY atlases and runs proactive merge maintenance on VIRTUAL atlases.
/datum/subsystem/sparse_atlas/proc/step_once()
	var/datum/core_hooks/hooks = core_hooks()
	// Auto-discover OVERLAY z-levels opted in via core_hooks().sparse_atlas_mode(z).
	for (var/z in 1 to world.maxz)
		if (!atlases || !atlases["[z]"])
			var/m = hooks.sparse_atlas_mode(z)
			if (m == SPARSE_ATLAS_MODE_OVERLAY)
				ensure_atlas(z, m)
	if (!length(atlases))
		return 0
	var/stepped = 0
	for (var/zkey in atlases.Copy())
		var/datum/sparse_bubble_atlas/A = atlases ? atlases[zkey] : null
		if (!istype(A) || QDELETED(A))
			LAZYREMOVE(atlases, zkey)
			continue
		if (A.mode == SPARSE_ATLAS_MODE_OVERLAY)
			var/cur_mode = hooks.sparse_atlas_mode(A.z)
			if (cur_mode == SPARSE_ATLAS_MODE_DISABLED)
				unregister_atlas(A.z)
				continue
			if (A.logical_width != world.maxx || A.logical_height != world.maxy)
				var/list/sz = hooks.sparse_atlas_logical_size(A.z)
				if (islist(sz) && sz.len >= 2)
					A.configure_dimensions(sz[1], sz[2])
				else
					A.configure_dimensions(max(1, world.maxx), max(1, world.maxy))
			A.sync_overlay_interests(hooks.sparse_atlas_interest_points(A.z), hooks.sparse_atlas_overlay_radius(A.z))
			stepped++
		else if (A.mode == SPARSE_ATLAS_MODE_VIRTUAL)
			A.maintain_virtual_bubbles()
			stepped++
	if (stepped > 0)
		ticks_active++
	return stepped

/datum/subsystem/sparse_atlas/fire(resumed = FALSE)
	if (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		return
	step_once()

/datum/subsystem/sparse_atlas/stat_entry()
	var/bcount = 0
	if (atlases)
		for (var/zkey in atlases)
			var/datum/sparse_bubble_atlas/A = atlases[zkey]
			if (istype(A) && !QDELETED(A))
				bcount += A.bubble_count()
	return "[..()] | atlases: [length(atlases)], bubbles: [bcount]"

// ---------------------------------------------------------------------------
// Public O(1) Global Helpers (Zero Subsystem Allocation When Inactive)

/// Returns the /datum/sparse_bubble_atlas for z-level z without creating SSsparse_atlas when absent.
/proc/sparse_atlas_for(z, create = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/sparse_bubble_atlas
#endif
	if (!isnum(z) || z < 1)
		return null
	if (!create)
		if (!SSsparse_atlas || QDELETED(SSsparse_atlas))
			return null
		return SSsparse_atlas.get_atlas(z)
	return sparse_atlas_ss().ensure_atlas(z)

/// Fast O(1) logical world X for atom or turf A (falls back to A.x when z is not virtualized).
/proc/sparse_atlas_world_x(atom/A)
	if (!istype(A))
		return 0
	var/turf/T = isturf(A) ? A : (isturf(A.loc) ? A.loc : null)
	var/px = T ? T.x : A.x
	var/py = T ? T.y : A.y
	var/pz = T ? T.z : A.z
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas) || pz < 1)
		return px
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(pz)
	return atlas ? atlas.world_x_from_phys(px, py) : px

/// Fast O(1) logical world Y for atom or turf A (falls back to A.y when z is not virtualized).
/proc/sparse_atlas_world_y(atom/A)
	if (!istype(A))
		return 0
	var/turf/T = isturf(A) ? A : (isturf(A.loc) ? A.loc : null)
	var/px = T ? T.x : A.x
	var/py = T ? T.y : A.y
	var/pz = T ? T.z : A.z
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas) || pz < 1)
		return py
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(pz)
	return atlas ? atlas.world_y_from_phys(px, py) : py

/// Returns list(wx, wy) for atom A in logical world space, or null if A lies inside a virtual void gutter.
/proc/sparse_atlas_world_xy(atom/A)
	if (!istype(A))
		return null
	var/turf/T = isturf(A) ? A : (isturf(A.loc) ? A.loc : null)
	var/px = T ? T.x : A.x
	var/py = T ? T.y : A.y
	var/pz = T ? T.z : A.z
	if (pz < 1)
		return null
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas))
		return list(px, py)
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(pz)
	return atlas ? atlas.phys_to_world_xy(px, py) : list(px, py)

/// Resolves logical (wx, wy) on z-level z to a physical /turf (falls back to locate(wx, wy, z) when not virtualized).
/proc/sparse_atlas_turf_at(wx, wy, z = 1, create_bubble = TRUE)
	if (!isnum(wx) || !isnum(wy) || !isnum(z) || z < 1)
		return null
	if (SSsparse_atlas && !QDELETED(SSsparse_atlas))
		var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(z)
		if (atlas && atlas.mode == SPARSE_ATLAS_MODE_VIRTUAL)
			return atlas.turf_at_world(wx, wy, create_bubble)
	return locate(round(wx), round(wy), round(z))

/// TRUE when an active atlas on z reports zero active bubbles and core_hooks().sparse_atlas_hibernates_env(z) is TRUE.
/proc/sparse_atlas_should_hibernate_env(z)
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas) || !isnum(z) || z < 1)
		return FALSE
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(z)
	if (!atlas || !atlas.is_idle())
		return FALSE
	return core_hooks().sparse_atlas_hibernates_env(z) ? TRUE : FALSE

/// TRUE when coarse grid cell (cx, cy) of cell_size tiles on z should step on this solver pass (sweep_index).
/// Active bubble cells always step; dormant cells outside active bubbles step once every SPARSE_ATLAS_DORMANT_STRIDE sweeps.
/proc/sparse_atlas_should_step_cell(z, cx, cy, cell_size, sweep_index = 0)
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas) || !isnum(z) || z < 1)
		return TRUE
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(z)
	if (!atlas)
		return TRUE
	if (!core_hooks().sparse_atlas_cull_dormant_env(z))
		return TRUE
	if (atlas.is_idle())
		return !core_hooks().sparse_atlas_hibernates_env(z)
	if (atlas.cell_active(cx, cy, cell_size, cell_size * 2))
		return TRUE
	return ((cx + cy + sweep_index) % SPARSE_ATLAS_DORMANT_STRIDE) == 0

/// TRUE when atom A lies within margin tiles of an active bubble on its z-level (or when no atlas manages A.z).
/proc/sparse_atlas_atom_active(atom/A, margin = 0)
	if (!istype(A))
		return FALSE
	var/turf/T = isturf(A) ? A : (isturf(A.loc) ? A.loc : null)
	var/pz = T ? T.z : A.z
	if (pz < 1)
		return FALSE
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas))
		return TRUE
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(pz)
	if (!atlas)
		return TRUE
	if (atlas.is_idle())
		return FALSE
	var/px = T ? T.x : A.x
	var/py = T ? T.y : A.y
	if (atlas.mode == SPARSE_ATLAS_MODE_VIRTUAL)
		var/list/w = atlas.phys_to_world_xy(px, py)
		if (!w)
			return FALSE
		return atlas.has_bubble_near(w[1], w[2], margin)
	return atlas.has_bubble_near(px, py, margin)

/// TRUE when an ambient background object or tile A should run on this tick.
/// Returns TRUE inside active bubbles or unmanaged z-levels, FALSE when idle hibernation applies,
/// and 1-in-stride deterministic cadence in dormant wilderness cells outside active OVERLAY bubbles.
/proc/sparse_atlas_should_tick_ambient(atom/A, seed_id = 0, stride = SPARSE_ATLAS_DORMANT_STRIDE)
	if (!istype(A))
		return FALSE
	var/turf/T = isturf(A) ? A : (isturf(A.loc) ? A.loc : null)
	var/pz = T ? T.z : A.z
	if (pz < 1)
		return FALSE
	if (!SSsparse_atlas || QDELETED(SSsparse_atlas))
		return TRUE
	var/datum/sparse_bubble_atlas/atlas = SSsparse_atlas.get_atlas(pz)
	if (!atlas)
		return TRUE
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.sparse_atlas_cull_dormant_env(pz))
		return TRUE
	if (atlas.is_idle())
		return !hooks.sparse_atlas_hibernates_env(pz)
	var/px = T ? T.x : A.x
	var/py = T ? T.y : A.y
	if (atlas.mode == SPARSE_ATLAS_MODE_VIRTUAL)
		var/list/w = atlas.phys_to_world_xy(px, py)
		if (!w)
			return FALSE
		if (atlas.has_bubble_near(w[1], w[2], 0))
			return TRUE
	else if (atlas.has_bubble_near(px, py, 0))
		return TRUE
	var/eff_stride = (isnum(stride) && stride >= 2) ? round(stride) : SPARSE_ATLAS_DORMANT_STRIDE
	var/tick_bucket = SSsparse_atlas.ticks_active || round(world.time / 20)
	var/sid = isnum(seed_id) ? round(seed_id) : 0
	return ((px + py + sid + tick_bucket) % eff_stride) == 0
