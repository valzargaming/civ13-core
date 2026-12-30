// Game hooks. The core asks the game through one datum instead of global procs
// a game would have to redefine. A game subtypes /datum/core_hooks and sets
// core_hook_type (or assigns core_hooks_instance) before world start-up.

var/global/core_hook_type = /datum/core_hooks
var/global/datum/core_hooks/core_hooks_instance = null

/// Returns the game's hooks, made on first use.
/proc/core_hooks()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/core_hooks // checked by DreamChecker; nothing at compile time
#endif
	if (!core_hooks_instance)
		core_hooks_instance = new core_hook_type
	return core_hooks_instance

/datum/core_hooks

/// A short id for this world, unique among the worlds of one host group. Part of every persistent id.
/datum/core_hooks/proc/world_id()
	return "w"

/// The storey A stands on (0 = the ground storey). Games with storeys override it. A is on a turf;
/// storey_of() (core/datums/places.dm) passes a held or stored thing's outermost holder.
/datum/core_hooks/proc/storey_of(atom/movable/A)
	return 0

/// The lowest and highest storey T has, as list(low, high). Storeys below 0 are cellars and holds.
/datum/core_hooks/proc/storey_range(turf/T)
	return list(0, 0)

/// TRUE when a floor separates storey from storey + 1 on T (boards, a deck, solid rock).
/datum/core_hooks/proc/storey_floor_between(turf/T, storey)
	return FALSE

/// TRUE for something that belongs to the storeys or levels on both of its ends (stairs, ladders,
/// a trapdoor over stairs), so it is in reach from either. other is the thing on the far side.
/datum/core_hooks/proc/storey_connector(atom/A, atom/other)
	return FALSE

/// The z-level stacked above z (same x and y line up), or null. Games with z-level stacks override it.
/datum/core_hooks/proc/level_above(z)
	return null

/// The z-level stacked below z, or null.
/datum/core_hooks/proc/level_below(z)
	return null

/// TRUE when nothing stops things passing from the top storey of T to the turf above it on the
/// level above (open space, a hole, a shaft).
/datum/core_hooks/proc/open_to_level_above(turf/T)
	return FALSE

/// The tech scope a thing belongs to (a land, faction or team key). Games with more than one
/// scope override it; null means "world".
/datum/core_hooks/proc/tech_scope_of(datum/thing)
	return "world"

/// The level id a new tech scope starts at, or null for the lowest level.
/datum/core_hooks/proc/tech_start_level(scope_key)
	return null

/// The region id of the world that made persistent ids starting with world_id.
/datum/core_hooks/proc/region_of_world_id(world_id)
	return world_id

/// The region a game's own index (for example a transfer agent that tracks moves) says id is in, or null.
/datum/core_hooks/proc/locate_remote(id)
	return null

/// TRUE when other regions may read field of a thing (A is null when it is in the unloaded store).
/// Nothing is readable unless the game allows it.
/datum/core_hooks/proc/remote_field_allowed(field, atom/movable/A)
	return FALSE

/// TRUE when the save guard should leave the raw pointer to value in owner's variable field as it is
/// (for example a game's own link records). The guard already keeps carried things.
/datum/core_hooks/proc/lazy_guard_skip(datum/owner, field, atom/movable/value)
	return FALSE

/// TRUE while a world load is under way and links should wait for it to finish.
/datum/core_hooks/proc/load_in_progress()
	return FALSE

/// Writes a line to the game's log.
/datum/core_hooks/proc/log_core(message)
	world.log << message

/// An error the core caught, so one failing timer, signal handler or subsystem doesn't stop the rest; where
/// says which. A game with its own error handler passes E on to it: world.Error(E).
/datum/core_hooks/proc/caught_error(exception/E, where)
	if (istype(E))
		log_core("[where] failed: [E.name] ([E.file]:[E.line])[E.desc ? "\n[E.desc]" : ""]")
	else
		log_core("[where] failed: [E]")

/// Runs D's Destroy() for qdel() and returns its hint. A game that measures clean-up times it here.
/datum/core_hooks/proc/qdel_destroy(datum/D, force)
	return D.Destroy(force)

/// Finishes qdel(): the base drops the datum from the map so BYOND can free it, and deletes natively what never
/// goes away by itself: a turf stays on the map and an image on its viewers' screens. hint is what Destroy()
/// returned (QDEL_HINT_*). A game with its own collector overrides it and does the same for those.
/datum/core_hooks/proc/qdel_finish(datum/D, hint)
	if (hint == QDEL_HINT_HARDDEL_NOW || (!hint && (isturf(D) || istype(D, /image))))
		del(D)
		return
	if (istype(D, /atom/movable))
		var/atom/movable/A = D
		A.loc = null

/// TRUE while the game is writing a world save. Transfer effects wait for it.
/datum/core_hooks/proc/save_in_progress()
	return FALSE

/// Configured root directory for stream-save scratch files, or null to use the default ("data/scratch-saves/").
/datum/core_hooks/proc/persistence_scratch_dir()
	return null

// ---------------------------------------------------------------------------
// Generic sparse saver hooks (core/modules/persistence/sparse_saver.dm)

/// Ordered list of /datum/sparse_baseline subtypes (or instances, or /turf paths) for z-level z.
/// Return null to use the default (/datum/sparse_baseline/ground), or an empty list() to save level z in full.
/datum/core_hooks/proc/sparse_baselines(z)
	return null

/// List of z-levels saved by sparse_saver().save_world() when callers omit an explicit level list.
/datum/core_hooks/proc/sparse_saved_levels()
	var/list/levels = list()
	for (var/z in 1 to world.maxz)
		levels += z
	return levels

/// Deterministic generator seed for /datum/sparse_baseline/generated on z-level z, or null.
/datum/core_hooks/proc/sparse_seed(z)
	return null

/// TRUE when movable M should be saved and restored with its cell.
/// By default saves /obj atoms (visible below abstract invisibility 101) and skips transient mobs unless overridden.
/datum/core_hooks/proc/sparse_should_save(atom/movable/M)
	return isobj(M) && M.invisibility < 101

/// TRUE when variable name on atom A is runtime-only (for example world.time stamps) and must never be saved.
/datum/core_hooks/proc/sparse_runtime_var(atom/A, name)
	return FALSE

/// Replaces turf T with turf_path during a sparse restore. Games with custom ChangeTurf() procs override this.
/datum/core_hooks/proc/sparse_change_turf(turf/T, turf_path)
	if (isturf(T) && ispath(turf_path, /turf) && T.type != turf_path)
		new turf_path(T)
	return locate(T.x, T.y, T.z)

/// Optional extra game state (such as materials, reagents, or baseturfs) to store with atom A, or null.
/datum/core_hooks/proc/sparse_atom_extra_save(atom/A)
	return null

/// Restores extra game state returned by sparse_atom_extra_save() onto atom A.
/datum/core_hooks/proc/sparse_atom_extra_load(atom/A, list/extra)
	return

/// Settles map startup queues (for example litter piles or deferred spawners) right before authored map prints are taken.
/datum/core_hooks/proc/sparse_settle_map()
	return

/// TRUE while the world is still in pre-round startup and authored map prints may be recorded safely.
/datum/core_hooks/proc/sparse_can_record_authored()
	return TRUE

/// Called after z-level z finishes loading so the game can rejoin kept and restored map networks (for example cables or pipes).
/datum/core_hooks/proc/sparse_level_loaded(z)
	return

/// Path to the rust_g native library if present on disk, or null when absent (fail closed).
/datum/core_hooks/proc/rust_g_library()
	var/arch_suffix = ""
#ifdef OPENDREAM
	arch_suffix = "64"
#endif
	if (world.system_type == UNIX)
		var/list/candidates = list(
			"./librust_g[arch_suffix].so",
			"./rust_g[arch_suffix]",
		)
		var/home = world.GetConfig("env", "HOME")
		if (istext(home) && length(home))
			candidates += "[home]/.byond/bin/librust_g[arch_suffix].so"
			candidates += "[home]/.byond/bin/rust_g[arch_suffix]"
#ifdef OPENDREAM
		candidates += list("./librust_g.so", "./rust_g")
		if (istext(home) && length(home))
			candidates += "[home]/.byond/bin/librust_g.so"
			candidates += "[home]/.byond/bin/rust_g"
#endif
		// BYOND's own bin folder is in the loader's list (byondsetup), and hosts keep the library there.
		var/loader_path = world.GetConfig("env", "LD_LIBRARY_PATH")
		if (istext(loader_path))
			for (var/folder in splittext(loader_path, ":"))
				if (length(folder))
					candidates += "[folder]/librust_g[arch_suffix].so"
					candidates += "[folder]/rust_g[arch_suffix]"
		for (var/path in candidates)
			if (fexists(path))
				return path
		return null
	var/list/win_candidates = list(
		"./rust_g[arch_suffix].dll",
		"rust_g[arch_suffix].dll",
	)
#ifdef OPENDREAM
	win_candidates += list("./rust_g.dll", "rust_g.dll")
#endif
	for (var/path in win_candidates)
		if (fexists(path))
			return path
	return null

/// TRUE when the rust_g native library is present on disk. Fails closed when absent.
/datum/core_hooks/proc/rust_g_available()
	return !isnull(rust_g_library())

/// One HTTP POST to a host helper on this machine. Returns the response body as text, or null when
/// it could not be sent, did not answer within a few seconds or answered with an error status (not 2xx). Sleeps.
/// The base has no HTTP client.
/datum/core_hooks/proc/http_post(url, body, list/headers)
	return null

/// One HTTP GET. Returns the response body as text, or null when it could not be sent or did not answer
/// within a few seconds, or answered with an error status (not 2xx). Sleeps. The base has no HTTP client.
/datum/core_hooks/proc/http_get(url, list/headers)
	return null

/// One HTTP request (GET, POST, PUT, DELETE, etc.) to a host helper. Returns the response body as text,
/// or null when it could not be sent, did not answer within a few seconds or answered with an error status
/// (not 2xx). Sleeps. The base delegates GET and POST to http_get()/http_post() and has no other HTTP client.
/datum/core_hooks/proc/http_request(method, url, body = "", list/headers = null)
	if (method == "GET")
		return http_get(url, headers)
	if (method == "POST")
		return http_post(url, body, headers)
	return null

/// Tells a player (a mob or a client) something in chat. A game with its own chat window overrides it.
/datum/core_hooks/proc/tell(target, message)
	target << message

/// Tells the game's staff something they must act on.
/datum/core_hooks/proc/alert_staff(message)
	log_core(message)

/// Captures BYOND proc profiling and optionally sendmaps profiling as JSON strings.
/// Leaving include_sendmaps FALSE avoids starting sendmaps profiling implicitly on PROFILE_REFRESH.
/datum/core_hooks/proc/profile_snapshot(include_sendmaps = FALSE)
	return list(
		"procs" = world.Profile(PROFILE_REFRESH, null, "json"),
		"sendmaps" = include_sendmaps ? world.Profile(PROFILE_REFRESH, "sendmaps", "json") : null,
	)

/// Convenience wrapper for core_hooks().profile_snapshot(include_sendmaps).
/proc/core_profile_snapshot(include_sendmaps = FALSE)
	return core_hooks().profile_snapshot(include_sendmaps)

// ---------------------------------------------------------------------------
// Environmental simulation hooks (core/modules/env_sim/)

/// TRUE when environmental simulation (atmos, radiation, gravity) is active on z-level z (0 = world default).
/datum/core_hooks/proc/env_sim_enabled(z = 0)
	return FALSE

/// Ambient profile id for exterior or unenclosed cell (T, storey), or null for default/legacy handling.
/datum/core_hooks/proc/env_ambient_id_at(turf/T, storey = 0)
	return null

/// TRUE when a wall, closed door, full window or solid turf blocks airflow across (T, storey).
/datum/core_hooks/proc/env_cell_sealed(turf/T, storey = 0)
	return isturf(T) ? T.density : TRUE

/// TRUE when (T, storey) is an unenclosed exterior (vacuum, open space, open sea, planetary outside).
/datum/core_hooks/proc/env_cell_is_exterior(turf/T, storey = 0)
	return FALSE

/// TRUE when a newly discovered zone starting at (T, storey) initializes with habitable air.
/// Return FALSE on worlds where newly built rooms start unpressurized at outside ambient temperature.
/datum/core_hooks/proc/env_zone_starts_aired(turf/T, storey = 0)
	return TRUE

/// TRUE when (T, storey) has a solid floor or plating separating it from below.
/datum/core_hooks/proc/env_cell_has_floor(turf/T, storey = 0)
	return TRUE

/// Structural pressure rating in kPa for hull integrity checks against external hydrostatic pressure.
/datum/core_hooks/proc/env_cell_hull_rating_kpa(turf/T, storey = 0)
	return 1000

/// Overhead roof, hull or subterranean radiation shielding fraction (0..1) for a single cell.
/datum/core_hooks/proc/env_cell_rad_shield(turf/T, storey = 0)
	return 0

/// Per-tile lateral barrier attenuation fraction (0..1) applied to local radiation emitters.
/datum/core_hooks/proc/env_cell_rad_wall_atten(turf/T, storey = 0)
	return (isturf(T) && T.density) ? 0.35 : 0

/// Pulls an unanchored, non-anchored/non-magboot movable one step toward a breach portal. Returns TRUE if moved.
/datum/core_hooks/proc/env_atom_breach_pull(atom/movable/AM, turf/toward, delta_kpa)
	return FALSE

/// Radiation profile datum (or profile id) for z-level z, or null to fall back to the ambient profile.
/datum/core_hooks/proc/env_rad_profile_at(z = 0)
	return null

/// Base gravity scalar (in G) from area/map configuration at (T, storey), or null to fall back to ambient profile.
/datum/core_hooks/proc/env_gravity_base_at(turf/T, storey = 0)
	return null

/// TRUE when AM has surface traction at T (magboots, shoe grip, or adjacent handholds) and should not drift in zero-G.
/datum/core_hooks/proc/env_movable_has_traction(atom/movable/AM, turf/T)
	return FALSE

/// TRUE when stateful ocean dynamics are active on z-level z (0 = world default).
/datum/core_hooks/proc/env_ocean_enabled(z = 0)
	return FALSE

/// TRUE when z-level z wraps periodically east-west for ocean advection and sampling.
/datum/core_hooks/proc/env_ocean_wrap_x(z = 0)
	return FALSE

/// Open-water fraction (0..1) of coarse ocean cell (cx, cy, z) with side length cell_size.
/datum/core_hooks/proc/env_ocean_cell_water_frac(cx, cy, z, cell_size)
	return 0

/// Persistent basin current vector for coarse ocean cell (cx, cy, z) as list("x" = vx, "y" = vy), or null.
/datum/core_hooks/proc/env_ocean_base_current(cx, cy, z, cell_size)
	return null

/// Surface wind and optional pressure forcing for coarse ocean cell (cx, cy, z) as list("x" = wx, "y" = wy, "pressure_hpa" = hpa), or null.
/datum/core_hooks/proc/env_ocean_wind_at(cx, cy, z, cell_size)
	return null

/// Local tidal current vector at turf T as list("x" = vx, "y" = vy), or null.
/datum/core_hooks/proc/env_ocean_tide_stream_at(turf/T)
	return null

/// TRUE when coarse weather field simulation is active on z-level z (0 = world default).
/datum/core_hooks/proc/env_weather_enabled(z = 0)
	return FALSE

/// TRUE when z-level z wraps periodically east-west for weather interpolation and smoothing.
/datum/core_hooks/proc/env_weather_wrap_x(z = 0)
	return FALSE

/// Target atmospheric state for coarse weather cell (cx, cy, z) with side length cell_size, or null.
/// May return an associative list with keys temp_c, dew_c, pressure_hpa, cloud, wind_x, wind_y, precip_rate, precip_kind, water_frac, elevation.
/datum/core_hooks/proc/env_weather_cell_target(cx, cy, z, cell_size)
	return null

// ---------------------------------------------------------------------------
// Volumetric fog view hooks (core/modules/env_sim/fog_view.dm)

/// Compiled fog sprite sheet icon (128x128 states: fog_view, mist_view, fog_wisp_a, fog_wisp_b,
/// beam_cone, ambient_glow, beam_cutout, radial_cutout), or null when fog view is disabled.
/datum/core_hooks/proc/fog_view_icon()
	return null

/// Plane number for fog screen overlays (default CHAT_PLANE = 14, under chat text and HUD).
/datum/core_hooks/proc/fog_view_plane()
	return 14

/// Outdoor fog density in 0..1 at mob M (0 indoors or clear air).
/datum/core_hooks/proc/fog_view_density_at(mob/M)
	return 0

/// Local wind vector list(wx, wy) in m/s at mob M for fog wisp drift, or null for calm drift.
/datum/core_hooks/proc/fog_view_wind_at(mob/M)
	return null

/// Hex colour tint for volumetric fog around mob M (time-of-day atmospheric palette).
/datum/core_hooks/proc/fog_view_tint(mob/M)
	return "#b8bfd4"

/// Active light source carried/used by mob M for cutting through and scattering in fog, or null.
/// When non-null, returns an associative list with keys:
/// - "dir": BYOND direction constant (for directional beams)
/// - "power": relative brightness multiplier (0..1.5)
/// - "range": effective beam reach in tiles (2..12)
/// - "color": hex tint string for volumetric scatter glow
/// - "directional": TRUE for a cone (flashlight/headlamp/headlight), FALSE for radial (torch/lantern/flare)
/datum/core_hooks/proc/fog_view_light_beam(mob/M)
	return null

/// Optional client preparation hook invoked while fog overlays are visible on C (for example text_plane_use).
/datum/core_hooks/proc/fog_view_client_prepare(client/C)
	return

// ---------------------------------------------------------------------------
// Asset streaming hooks (core/modules/assets/)

/// Base HTTP(S) URL for content-hashed preload zip packs and webroot UI assets.
/// Return null to use the manifest's base_url, "" to disable CDN delivery, or a valid http(s):// URL.
/datum/core_hooks/proc/asset_cdn_base_url()
	return null

/// Default client.preload_rsc policy when no CDN pack applies (0, 1, or 2).
/datum/core_hooks/proc/asset_preload_policy()
	return 1

/// Path to the JSON pack manifest built by tools/assets/build_packs.py, or null when unused.
/datum/core_hooks/proc/asset_manifest_path()
	return null

/// Optional UI delivery override for client C and group_id: "browse_rsc", "webroot", or null (auto).
/datum/core_hooks/proc/asset_ui_mode(C, group_id)
	return null

/// Returns an assoc list describing client C's current streaming context (for example "region",
/// "ruleset", "zone", "tech_level"), or null.
/datum/core_hooks/proc/asset_client_context(C)
	return null

/// Returns an ordered list of pack ids for (C, context), or null to use manifest selector matching.
/datum/core_hooks/proc/asset_pack_ids_for_context(C, list/context)
	return null

/// Returns a list of compiled resource refs (icons/sounds) to prefetch via load_resource() for
/// pack_id, or null. Must return compiled resource literals, never fcopy_rsc() or icon(file(...)).
/datum/core_hooks/proc/asset_files_for_pack(pack_id)
	return null

// ---------------------------------------------------------------------------
// Gameplay recording and moderation evidence hooks (core/modules/recording/)

/// Root directory for saved recording evidence bundles (trailing slash).
/datum/core_hooks/proc/recording_storage_dir()
	return "data/recordings/"

/// TRUE when player ckey (mob M) may start an opt-in self-recording session.
/// Disabled by default so games explicitly opt in.
/datum/core_hooks/proc/recording_player_allowed(ckey, mob/M)
	return FALSE

/// TRUE when movable A should be included in a recording frame centered on center.
/// Player-mode recordings always enforce see_invis = 0 so invisible staff/ghosts never leak.
/datum/core_hooks/proc/recording_should_include_movable(atom/movable/A, atom/center, see_invis, mode)
	if (!istype(A) || !isturf(A.loc))
		return FALSE
	var/effective_see = (mode == "player") ? 0 : see_invis
	return A.invisibility <= effective_see

/// Called after a recording bundle is finalized and written to disk with its manifest list.
/datum/core_hooks/proc/recording_on_evidence_saved(list/manifest)
	return

/// Optional hook for dispatching a live Dream Seeker capture job (rigmesh.byond.live_capture.v1)
/// to a Rigmesh worker. Return TRUE when accepted externally, FALSE to spool locally only.
/datum/core_hooks/proc/recording_dispatch_rigmesh(list/job_spec)
	return FALSE

/// TRUE when a game/ruleset (for example TDM) enables Overwatch-style deathcam clips for victim/killer.
/datum/core_hooks/proc/recording_deathcam_enabled(mob/victim, mob/killer)
	return FALSE

/// Lookback window in seconds for a deathcam clip (default 10s).
/datum/core_hooks/proc/recording_deathcam_seconds(mob/victim, mob/killer)
	return 10

/// Called when a deathcam clip has been finalized for victim_ckey so the game can display
/// a deathcam viewer / Overwatch report prompt to the player.
/datum/core_hooks/proc/recording_on_deathcam_ready(victim_ckey, list/manifest)
	return

/// Optional HTTPS web replay viewer URL for clip_id (for example "https://play.example.com/replay?id=<clip_id>"),
/// or null when using an in-game DreamSeeker viewer only.
/datum/core_hooks/proc/recording_viewer_url(clip_id)
	return null

/// Called after victim_ckey saves a deathcam clip. The result "delivery" key is "discord_mail" for
/// Discord-linked players or "ingame_only" for unlinked players (to open in-game web/DreamSeeker UI).
/datum/core_hooks/proc/recording_on_deathcam_saved(victim_ckey, list/result)
	return

// ---------------------------------------------------------------------------
// Sparse Bubble Atlas hooks (core/modules/sparse_atlas/)

/// Operating mode of the Sparse Bubble Atlas on z-level z:
/// SPARSE_ATLAS_MODE_DISABLED (0), SPARSE_ATLAS_MODE_VIRTUAL (1), or SPARSE_ATLAS_MODE_OVERLAY (2).
/datum/core_hooks/proc/sparse_atlas_mode(z = 1)
	return 0

/// Logical world dimensions list(width, height) in tiles for z-level z, or null to use world.maxx x world.maxy.
/datum/core_hooks/proc/sparse_atlas_logical_size(z = 1)
	return null

/// Active interest boxes/points on z-level z for SPARSE_ATLAS_MODE_OVERLAY, as a list of atoms,
/// list(x, y, radius), or list(x1, y1, x2, y2) boxes. Empty or null marks the level idle.
/datum/core_hooks/proc/sparse_atlas_interest_points(z = 1)
	return null

/// Default radius in tiles around point/atom entries returned by sparse_atlas_interest_points(z).
/datum/core_hooks/proc/sparse_atlas_overlay_radius(z = 1)
	return 96

/// TRUE when SSenv_weather and SSenv_ocean should pause stepping z while its Sparse Bubble Atlas is idle.
/datum/core_hooks/proc/sparse_atlas_hibernates_env(z = 1)
	return FALSE

/// TRUE when coarse weather and ocean grids on z should step dormant wilderness cells outside active bubbles
/// at SPARSE_ATLAS_DORMANT_STRIDE background cadence while keeping active-bubble cells at full cadence.
/datum/core_hooks/proc/sparse_atlas_cull_dormant_env(z = 1)
	return FALSE

/// (Bubbles are plain datums here, so a game can take the hooks without the atlas.)
/// TRUE when bubble B on z-level z may relocate its pinned squares right now (FALSE while a square is mid-build).
/datum/core_hooks/proc/sparse_atlas_can_relocate_bubble(z, datum/B)
	return TRUE

/// Moves one loaded square (cx, cy) of size sq_size on z from physical (old_px0, old_py0) to empty filler (new_px0, new_py0).
/datum/core_hooks/proc/sparse_atlas_relocate_square(z, cx, cy, old_px0, old_py0, new_px0, new_py0, sq_size)
	return

/// Called after all pinned squares of bubble B on z have shifted by (dx_tiles, dy_tiles) from old physical box (old_x1, old_y1, old_x2, old_y2).
/datum/core_hooks/proc/sparse_atlas_on_bubble_shifted(z, datum/B, dx_tiles, dy_tiles, old_x1, old_y1, old_x2, old_y2)
	return

/// Called right before the Sparse Bubble Atlas grows or shrinks world.maxx / world.maxy for z.
/datum/core_hooks/proc/sparse_atlas_before_grid_resize(z, old_maxx, old_maxy, target_maxx, target_maxy)
	return

/// Called right after the Sparse Bubble Atlas grows or shrinks world.maxx / world.maxy for z.
/datum/core_hooks/proc/sparse_atlas_on_grid_resized(z, old_maxx, old_maxy, new_maxx, new_maxy)
	return

// ---------------------------------------------------------------------------
// Area-driven Lazy Daylight hooks (core/modules/lighting/lazy_daylight.dm)

/// TRUE when z-level z uses area-driven lazy daylight instead of upfront per-turf lighting overlays.
/datum/core_hooks/proc/lazy_daylight_enabled(z = 1)
	return FALSE

/// Opaque string representing the current world daylight state (time of day, client-tint mode, sun tint).
/datum/core_hooks/proc/lazy_daylight_state_key()
	return "default"

/// TRUE when area A uses dynamic daylight and should carry a shared area daylight image.
/datum/core_hooks/proc/lazy_daylight_area_dynamic(area/A)
	return istype(A) ? TRUE : FALSE

/// Creates the shared /image placed in area A's overlays on the lighting plane, or null when unsupported.
/datum/core_hooks/proc/lazy_daylight_make_area_image(area/A)
	return null

/// Updates shared daylight image I's color and alpha for area A at the current time of day.
/datum/core_hooks/proc/lazy_daylight_update_area_image(area/A, image/I)
	return

/// Materializes a per-turf lighting overlay and corners on T when a light source reaches it. Returns TRUE if lit.
/datum/core_hooks/proc/lazy_daylight_light_turf(turf/T, datum/controller)
	return FALSE

/// Reclaims T's per-turf lighting overlay and corners once no light source reaches T. Returns TRUE if unlit.
/datum/core_hooks/proc/lazy_daylight_unlight_turf(turf/T, datum/controller)
	return FALSE

/// Number of active online players/visitors used to scale the spare lighting overlay pool cap.
/datum/core_hooks/proc/lazy_daylight_active_visitors()
	var/count = 0
	for (var/client/C)
		count++
	return count

// --- Trade between two people (core/modules/trade/trade_table.dm) ---

/// Why M and other can't trade with each other now, as a sentence for M, or null. Asked again twice a second while they do.
/datum/core_hooks/proc/trade_refusal(mob/M, mob/other)
	return get_dist(M, other) > 1 ? "You are too far away." : null

/// All that M can lay out: what they carry and could let go of.
/datum/core_hooks/proc/trade_goods(mob/M)
	. = list()
	for (var/obj/thing in M)
		. += thing

/// A thing's name in the trade, with how many there are and, for a bag, what is in it.
/datum/core_hooks/proc/trade_name(atom/movable/thing)
	return thing.name

/// What an offer is, in words.
/datum/core_hooks/proc/trade_words(list/offer)
	var/list/names = list()
	for (var/thing in offer)
		names += trade_name(thing)
	return length(names) ? jointext(names, ", ") : "nothing"

/// Takes thing off M without putting it anywhere it can be reached. Returns TRUE when it is off them. Nothing here may sleep.
/datum/core_hooks/proc/trade_take(mob/M, atom/movable/thing)
	thing.loc = null
	return TRUE

/// Puts thing into M's hands or bags, or at their feet.
/datum/core_hooks/proc/trade_give(mob/M, atom/movable/thing)
	thing.loc = M

/// Both agreed, and nothing has moved yet: the moment to show it.
/datum/core_hooks/proc/trade_shown(mob/A, mob/B, list/from_a, list/from_b)
	return

/// A gave B what words_a says and got what words_b says. For the logs.
/datum/core_hooks/proc/trade_done(mob/A, mob/B, words_a, words_b)
	return

/// Opens or renews M's trade window with html, or closes it when html is null.
/datum/core_hooks/proc/trade_window(mob/M, html)
	M << browse(html, html ? "window=trade;size=440x480" : "window=trade")
