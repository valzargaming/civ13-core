"""Build core.dme with the boot smoke test and run it in DreamDaemon.

python3 tools/ci/smoke.py --byond-bin <BYOND bin>
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


STOREY_PROBE_DM = """// Dedicated opt-in smoke probe for core/modules/storeys/storey_index.dm
/world
	maxx = 4
	maxy = 4
	maxz = 2
	turf = /turf

/obj/smoke_storey_obj
/obj/smoke_storey_box
/mob/smoke_storey_mob

var/global/smoke_storey_failed = FALSE

/proc/storey_probe_check(condition, message)
	if (!condition && !smoke_storey_failed)
		smoke_storey_failed = TRUE
		text2file("FAIL: [message]\\n", "smoke_storey_result.txt")

/world/Error(exception/e, datum/e_src)
	storey_probe_check(FALSE, "runtime [e] on [e.file]:[e.line]")

/world/New()
	..()
	spawn(0)
		storey_probe_run()
		if (!smoke_storey_failed)
			text2file("PASS\\n", "smoke_storey_result.txt")
		del(world)

/proc/storey_probe_run()
#ifndef CORE_HAS_STOREY_INDEX
	storey_probe_check(FALSE, "CORE_HAS_STOREY_INDEX must be defined when CORE_OPTIN_STOREY_INDEX is set")
	return
#endif
	var/turf/T1 = locate(1, 1, 1)
	var/turf/T2 = locate(2, 1, 1)
	var/turf/T_far = locate(4, 4, 2)
	var/obj/smoke_storey_obj/A = new(T1)
	storey_probe_check(A.storey == 0 && !A.storey_opaque && isnull(storey_pieces_on(T1, 0)), "storey_index initializes clean defaults")
	storey_probe_check(storey_index_add(A, T1) && !storey_index_add(A, T1), "storey_index_add indexes once per turf/storey")
	var/list/on0 = storey_pieces_on(T1, 0)
	storey_probe_check(on0 && (A in on0), "storey_pieces_on returns indexed pieces")
	storey_probe_check(storey_index_remove(A, T1, 0) && !storey_index_remove(A, T1, 0) && isnull(T1.storey_pieces), "storey_index_remove prunes empty storey lists")
	A.storey = 1
	storey_probe_check(storey_index_add(A, T1) && (A in storey_pieces_on(T1, 1)) && storey_index_of(A) == 1, "storey_index_of reflects movable storey")
	var/obj/smoke_storey_box/B = new(T1)
	B.storey = 2
	A.loc = B
	storey_probe_check(storey_index_of(A) == 2, "storey_index_of walks outermost holder")
	var/obj/smoke_storey_box/B3 = new(T1)
	var/obj/smoke_storey_box/B4 = new(T1)
	var/obj/smoke_storey_box/B5 = new(T1)
	var/obj/smoke_storey_box/B6 = new(T1)
	B6.storey = 5
	B.loc = B3
	B3.loc = B4
	B4.loc = B5
	B5.loc = B6
	storey_probe_check(storey_index_of(A) == 5, "storey_index_of walks deep holder chain past deferred Floyd threshold")
	A.loc = T1
	qdel(B6)
	storey_set_opacity(A, TRUE)
	storey_probe_check(A.storey_opaque && !A.opacity, "storey_set_opacity keeps native opacity FALSE off storey 0")
	A.storey = 0
	storey_set_opacity(A, TRUE)
	storey_probe_check(!A.storey_opaque && A.opacity, "storey_set_opacity applies native opacity on storey 0")
	var/mob/smoke_storey_mob/creator = new(T1)
	creator.storey = 1
	var/obj/smoke_storey_obj/child = new(T2)
	storey_probe_check(storey_index_made_by(child, creator) == 1 && child.storey == 1, "storey_index_made_by inherits creator storey within 1 tile")
	var/obj/smoke_storey_obj/far_child = new(T_far)
	storey_probe_check(storey_index_made_by(far_child, creator) == 0 && far_child.storey == 0, "storey_index_made_by ignores distant turfs")
	storey_probe_check(storey_index_remove(A, T1, 1) && isnull(T1.storey_pieces), "storey_index_remove clears remaining storey 1 entry")
"""


EXTRACTED_PROBE_DM = """// Dedicated smoke probe for Phase 4 extracted game-neutral modules:
// body_motion, swing_helpers, shadows (solar/cloud/wall_projection/hill_shade),
// and visibility (los_geometry/los_heightfield/storey_sight).
/world
	maxx = 12
	maxy = 12
	maxz = 2
	turf = /turf

/mob/ext_mob
/obj/ext_obj
	icon = 'tests/smoke/smoke_tile.dmi'
	var/storey = 0
/obj/ext_blocker

/datum/core_hooks/ext_probe
	var/list/floors = null

/datum/core_hooks/ext_probe/body_motion_watched(mob/M)
	return TRUE

/datum/core_hooks/ext_probe/storeys_in_use()
	return TRUE

/datum/core_hooks/ext_probe/storey_of(atom/movable/A)
	if (istype(A, /obj/ext_obj))
		var/obj/ext_obj/E = A
		return E.storey
	return 0

/datum/core_hooks/ext_probe/storey_range(turf/T)
	return list(0, 2)

/datum/core_hooks/ext_probe/storey_floor_between(turf/T, storey)
	return floors && (floors["[T.x],[T.y],[T.z],[storey]"] ? TRUE : FALSE)

var/global/smoke_ext_failed = FALSE

/proc/ext_check(condition, message)
	if (!condition && !smoke_ext_failed)
		smoke_ext_failed = TRUE
		text2file("FAIL: [message]\\n", "smoke_ext_result.txt")

/world/Error(exception/e, datum/e_src)
	ext_check(FALSE, "runtime [e] on [e.file]:[e.line]")

/world/New()
	..()
	spawn(0)
		ext_probe_run()
		if (!smoke_ext_failed)
			text2file("PASS\\n", "smoke_ext_result.txt")
		del(world)

/proc/ext_probe_run()
	var/datum/core_hooks/ext_probe/H = new
	H.floors = list("2,2,1,0" = TRUE)
	core_hook_type = /datum/core_hooks/ext_probe
	core_hooks_instance = H
	ext_test_body_motion()
	ext_test_swing_helpers()
	ext_test_shadows()
	ext_test_visibility()
	ext_test_fog_view()
	ext_test_side_tabs()
	ext_test_typed_walk()
	ext_test_places()
	ext_test_ground()
	ext_test_trade()

/proc/ext_test_body_motion()
	ext_check(body_motion_matrix_same(matrix(), matrix()), "body_motion_matrix_same identity")
	ext_check(!body_motion_matrix_same(matrix(), null), "body_motion_matrix_same rejects null")
	var/matrix/shifted = body_motion_matrix(null, 3, -2)
	ext_check(shifted.c == 3 && shifted.f == -2, "body_motion_matrix shift")
	var/matrix/squashed = body_motion_matrix(matrix(), 0, 0, 0, 0.5, 16)
	ext_check(squashed.e == 0.5 && squashed.f == -8, "body_motion_matrix foot squash")
	var/list/fe = body_motion_forward(EAST)
	var/list/fn = body_motion_forward(NORTH)
	var/list/fne = body_motion_forward(NORTHEAST)
	ext_check(fe[1] == 1 && fe[2] == 0 && fe[3] == 1, "body_motion_forward EAST")
	ext_check(fn[1] == 0 && fn[2] == 1 && fn[3] == 0, "body_motion_forward NORTH")
	ext_check(fne[1] == 1 && fne[2] == 0 && fne[3] == 1, "body_motion_forward NORTHEAST")
	var/matrix/km = body_motion_key(matrix(), list(2, 0, 6, 1, 2, LINEAR_EASING, 0.9), NORTH)
	ext_check(abs(km.e - 0.9) < 0.001, "body_motion_key N/S squash")
	ext_check(body_motion_keys_duration(body_motion_emote_keys("bow", NORTH)) == 6, "body_motion bow duration")
	ext_check(isnull(body_motion_emote_keys("unknown", SOUTH)), "body_motion unknown emote null")
	ext_check(body_motion_keys_duration(body_motion_work_keys(EAST)) == 5, "body_motion work duration")
	ext_check(body_motion_keys_duration(body_motion_settle_keys()) == 3, "body_motion settle duration")
	var/list/tleans = body_motion_turned_leans(matrix(), body_motion_settle_keys(), EAST)
	var/list/rleans = body_motion_recoil_leans(matrix(), EAST, FALSE)
	ext_check(tleans["90"] && tleans["180"] && tleans["270"], "body_motion_turned_leans keys")
	ext_check(rleans["90"] && rleans["180"] && rleans["270"], "body_motion_recoil_leans keys")
	var/matrix/away_up = body_motion_away_matrix(matrix(), EAST, FALSE)
	var/matrix/away_down = body_motion_away_matrix(matrix(), EAST, TRUE)
	ext_check(away_up.b != 0 && away_down.b == 0, "body_motion_away_matrix upright vs turned")
	var/mob/ext_mob/M = new(locate(2, 2, 1))
	ext_check(M.body_motion_play(BODY_MOTION_PRIORITY_LOW, BODY_MOTION_FULL, body_motion_settle_keys()) && M.body_motion_serial == 1, "body_motion_play starts")
	ext_check(!M.body_motion_can_play(BODY_MOTION_PRIORITY_STRIDE), "body_motion_can_play rejects lower priority")
	ext_check(M.body_motion_recoil_play(EAST) && M.body_motion_serial == 2 && M.body_motion_priority == BODY_MOTION_PRIORITY_COMBAT, "body_motion_recoil_play cuts in")
	M.body_motion_stop(matrix())
	ext_check(M.body_motion_until == 0 && M.body_motion_priority == 0, "body_motion_stop clears state")

/proc/ext_test_swing_helpers()
	var/obj/ext_obj/O = new(locate(3, 3, 1))
	ext_check(craft_glides_natively(O), "craft_glides_natively plain mover")
	O.step_x = 4
	ext_check(!craft_glides_natively(O), "craft_glides_natively rejects step_x")
	O.step_x = 0
	ext_check(craft_glide_size(4) == world.icon_size * world.tick_lag / max(4, world.tick_lag), "craft_glide_size formula")
	var/list/was1 = list()
	var/list/was2 = list()
	var/orig_glide = O.glide_size
	glide_hold(was1, O, 16)
	glide_hold(was2, O, 24)
	ext_check(!was1[O] && O.craft_glide_was == was2 && O.glide_size == 24, "glide_hold transfers ownership")
	craft_glide_holder = was2
	O.craft_glide_drop()
	ext_check(O.glide_size == 24, "craft_glide_drop preserves active holder")
	craft_glide_holder = null
	glide_give_back(was1, list())
	ext_check(O.glide_size == 24 && !was1.len, "glide_give_back leaves other holder intact")
	glide_give_back(was2, list())
	ext_check(O.glide_size == orig_glide && isnull(O.craft_glide_was), "glide_give_back restores original glide_size")
	glide_hold(was1, O, 16)
	O.craft_glide_drop()
	ext_check(O.glide_size == orig_glide && !was1.len && isnull(O.craft_glide_was), "craft_glide_drop restores when holder inactive")
	ext_check(glide_dock_time(1) == 10 && glide_dock_time(20) == 40 && glide_turn_time() == 5, "glide times")
	var/orig_move = O.animate_movement
	glide_jump_once(O, 0)
	ext_check(O.animate_movement == NO_STEPS && glide_jumping && glide_jumping[O], "glide_jump_once sets NO_STEPS")
	var/list/jinfo = glide_jumping[O]
	jinfo[2] = world.time - 1
	glide_jump_give_back()
	ext_check(O.animate_movement == orig_move && (!glide_jumping || !glide_jumping[O]), "glide_jump_give_back restores")
	var/list/piv = turn_swing_join_pivot(5, 5, O, O.x * world.icon_size, O.y * world.icon_size)
	ext_check(piv[1] == 5 * world.icon_size && piv[2] == 5 * world.icon_size, "turn_swing_join_pivot")
	var/list/arc = list(world.time, 10, 4, 0, 0, 1, 0, 90)
	var/list/prog = turn_swing_progress(world.time, 10, 4)
	ext_check(prog && turn_swing_join_arc(O, arc, prog, 15), "turn_swing_join_arc")
	var/image/pic = swing_fade_picture(O, O, NORTH)
	ext_check(pic && pic.dir == NORTH && pic.loc == O && pic.plane == O.plane, "swing_fade_picture")
	swing_fade_turn(pic, matrix(), 90, 0, 4, 2)
	swing_fade_crossfade(O, list(), O, SOUTH, 90, 4, 2, matrix())
	swing_fade_end(O)

/proc/ext_test_shadows()
	var/list/sp = shadow_sun_position(45, 0, 0.5)
	ext_check(sp && abs(sp[1] - 180) < 0.01 && abs(sp[2] - 45) < 0.01, "shadow_sun_position noon")
	ext_check(isnull(shadow_sun_position(75, -23.44, 0.5)), "shadow_sun_position polar night")
	ext_check(shadow_sun_declination(25, 1) == 23.44 && shadow_sun_declination(-20, 1) == -23.44, "shadow_sun_declination")
	var/list/wt = shadow_sun_elevation_tint(5, SUN_SKY_NONE)
	ext_check(wt[1] == 1 && wt[2] == 1 && wt[3] == 1, "shadow_sun_elevation_tint airless")
	var/list/dt = shadow_sun_elevation_tint(5, SUN_SKY_DUST)
	ext_check(dt[3] > 1, "shadow_sun_elevation_tint dust sunset")
	ext_check(shadow_turned_azimuth(10, 90) == 280, "shadow_turned_azimuth")
	ext_check(shadow_same_angles(list(180, 45), list(180, 45)), "shadow_same_angles")
	ext_check(shadow_cloud_step(0.2) == 0 && shadow_cloud_step(1) == SHADOW_CLOUD_STEPS && shadow_cloud_step(1, SHADOW_CLOUD_STEPS, SUN_SKY_NONE) == 0, "shadow_cloud_step")
	ext_check(shadow_cloud_alpha(100, SHADOW_CLOUD_STEPS) == 10 && shadow_cloud_pool_alpha(100, SHADOW_CLOUD_STEPS) == 50, "shadow_cloud alpha")
	var/list/wmask = shadow_wall_project_tile(0, -1, 0, -1, list(-0.13, -0.13, 0.13, 0.13))
	ext_check(islist(wmask) && wmask.len, "shadow_wall_project_tile")
	var/list/rects = shadow_wall_stamp_rects(wmask)
	ext_check(islist(rects) && rects.len > 0 && length(rects[1]) == 4, "shadow_wall_stamp_rects")
	var/list/combined = shadow_wall_combine_masks(null, wmask)
	ext_check(islist(combined) && combined.len == wmask.len, "shadow_wall_combine_masks")
	var/list/flat_rows = shadow_hill_build_rows(list(0,0,0, 0,0,0, 0,0,0), 3, 3, list(180, 45))
	ext_check(flat_rows.len == 3 && flat_rows[1] == "ccc" && flat_rows[2] == "ccc" && flat_rows[3] == "ccc", "shadow_hill_build_rows flat")
	var/list/ridge_rows = shadow_hill_build_rows(list(0,0,0, 4,4,4, 0,0,0), 3, 3, list(180, 30))
	ext_check(ridge_rows.len == 3 && ridge_rows[3] != "ccc", "shadow_hill_build_rows ridge shades north")

/proc/ext_test_visibility()
	ext_check(los_footprint_hits_cell(0, 0, 3, 0, 0.25, 1, 0), "los_footprint_hits_cell hit")
	ext_check(!los_footprint_hits_cell(0, 0, 3, 0, 0.25, 1, 2), "los_footprint_hits_cell miss")
	var/list/entry = los_ray_entry(0, 0, 4, 0, 2, 0)
	ext_check(entry && entry[1] * 8 == entry[2] * 3, "los_ray_entry exact fraction")
	var/datum/los_blocker_grid/G = new(0, 0, 6, 6)
	for (var/i = 1 to 17)
		var/obj/ext_blocker/B = new(locate(2, 1, 1))
		G.add_blocker(2, (i == 1) ? 0 : (i - 10), 2, 0, B, 1, 3)
	G.index_blockers()
	ext_check(islist(G.blocker_grid), "los_blocker_grid builds grid")
	ext_check(G.blocks_target(4, 0), "los_blocker_grid blocks behind wall")
	ext_check(!G.blocks_target(1, 0), "los_blocker_grid clears before wall")
	ext_check(!G.blocks_target(2, 0), "los_blocker_grid exempts same tile")
	ext_check(G.opaque_borders_visible(2, 0), "los_blocker_grid opaque border visible")
	var/list/sb_near = G.surface_blockers(3, 0)
	ext_check(islist(sb_near) && sb_near.len > 0 && sb_near.len < G.blockers.len, "los_blocker_grid flat bin_grid filters surface_blockers")
	G.add_blocker(40, 40, 40, 40, locate(2, 1, 1), 1, 3)
	G.index_blockers()
	var/list/sb_far = G.surface_blockers(40, 40)
	ext_check(islist(sb_far) && sb_far.len >= 1, "los_blocker_grid surface_blockers handles out-of-window overflow bins")
	G.clear_footprints.Cut()
	ext_check(G.opaque_borders_visible(2, 0), "los_blocker_grid opaque_borders_visible refreshes after clear_footprints.Cut()")
	G.eye_top = 7
	G.query_top = 7
	ext_check(!G.blocks_target(4, 0), "los_blocker_grid clears over wall")
	var/list/flat_h = list()
	for (var/k = 1 to 25)
		flat_h += 0
	var/datum/los_heightfield/HF = new
	ext_check(!HF.build_from_grid(flat_h, 2, 0, 0, 2) && HF.flat, "los_heightfield flat")
	var/list/ridge_h = list()
	for (var/i = -2 to 2)
		for (var/j = -2 to 2)
			ridge_h += (i == 1) ? 10 : 0
	ext_check(HF.build_from_grid(ridge_h, 2, 0, 0, 2, despeckle = -1), "los_heightfield builds ridge")
	ext_check(HF.visible(0, 0, 2) && HF.visible(1, 0, 10) && !HF.visible(2, 0, 2), "los_heightfield occlusion")
	var/list/ray_ridge = list()
	for (var/ry = 1 to 5)
		for (var/rx = 1 to 5)
			ray_ridge += (rx == 3) ? 10 : 0
	ext_check(los_heightfield_ray_blocked(1, 3, 5, 3, 2, 2, ray_ridge, 5, 5), "los_heightfield_ray_blocked ridge")
	ext_check(!los_heightfield_ray_blocked(1, 3, 5, 3, 2, 2, flat_h, 5, 5), "los_heightfield_ray_blocked flat")
	ext_check(los_eye_quadrant(16) == 1 && los_eye_quantized(12) == 16, "los_eye quantization")
	for (var/s in list(1, 2, 5, 6, 17, 18, -1, -2, -3, -15))
		var/lvl = storey_hide_level(s)
		ext_check(lvl >= STOREY_FIRST_LEVEL && lvl <= STOREY_LAST_LEVEL && lvl != STOREY_OBSERVER_LEVEL && storey_from_hide_level(lvl) == s, "storey_hide_level roundtrip [s]")
	var/turf/T1 = locate(2, 2, 1)
	var/turf/T2 = locate(3, 2, 1)
	var/obj/ext_obj/g1 = new(T1)
	g1.storey = 0
	var/obj/ext_obj/u1 = new(T1)
	u1.storey = 1
	var/obj/ext_obj/g2 = new(T2)
	g2.storey = 0
	ext_check(storey_sight_top_floor(T1, 2) == 1, "storey_sight_top_floor")
	var/list/hid = storey_sight_filter_atoms(u1, T1, 1, FALSE, 2, storey_hide_level(1))
	ext_check((g1 in hid) && !(u1 in hid) && !(g2 in hid), "storey_sight_filter_atoms upstairs")
	var/list/through = list()
	through[T2] = TRUE
	var/list/cellar_hid = storey_sight_filter_atoms(null, T1, -1, TRUE, 2, storey_hide_level(-1), null, through)
	ext_check((g1 in cellar_hid) && !(g2 in cellar_hid), "storey_sight_filter_atoms cellar through")
	var/image/bl = storey_sight_blank(g1)
	ext_check(bl && bl.override && bl.mouse_opacity == 0, "storey_sight_blank")

/proc/ext_test_fog_view()
	ext_check(env_fog_density(10, 9.8, 0.1, 0.5, 0, 0, 1, FALSE) > 0.8, "env_fog_density radiation fog at calm dawn")
	ext_check(env_fog_density(10, 9.8, 0.1, 8, 0, 0, 1, FALSE) == 0, "env_fog_density clears in strong wind")
	ext_check(env_fog_density(10, 9.8, 0.9, 0.5, 0, 0, 1, FALSE) == 0, "env_fog_density clears in heavy cloud/rain")
	ext_check(env_fog_density(14, 13.8, 0.1, 2, 0.8, 0, 0, TRUE) > 0.25, "env_fog_density sea fog by day")
	ext_check(fog_view_dir_angle(NORTH) == 0 && fog_view_dir_angle(EAST) == 90 && fog_view_dir_angle(SOUTH) == 180 && fog_view_dir_angle(WEST) == 270, "fog_view_dir_angle cardinals")
	var/list/a0 = fog_view_layer_alphas(0)
	var/list/a1 = fog_view_layer_alphas(0.9)
	ext_check(!a0["mist"] && !a0["fog"] && !a0["wisp_a"] && !a0["wisp_b"], "fog_view_layer_alphas clear")
	ext_check(a1["mist"] > 0 && a1["fog"] > 0 && a1["wisp_a"] > 0 && a1["wisp_b"] > 0, "fog_view_layer_alphas dense")
	var/list/dr_calm = fog_view_drift_params(0, 0, FOG_VIEW_WISP_A_SCALE)
	var/list/dr_wind = fog_view_drift_params(5, 0, FOG_VIEW_WISP_A_SCALE)
	ext_check(dr_calm["dx"] != 0 && dr_wind["dx"] > 0 && dr_wind["time"] < dr_calm["time"], "fog_view_drift_params wind speeds drift")
	var/datum/env_field_grid/EG = new(1, 32, 32, 16, FALSE)
	EG.survey_done = TRUE
	for (var/k in 1 to EG.temp_c.len)
		EG.temp_c[k] = 8
		EG.dew_c[k] = 7.9
		EG.cloud[k] = 0.05
		EG.wind_x[k] = 0.2
		EG.wind_y[k] = 0
	ext_check(EG.fog_at(8, 8, 1, FALSE) > 0.8, "env_field_grid.fog_at samples dense radiation fog")
	qdel(EG)
	var/datum/fog_view/FV = new(null, 'tests/smoke/smoke_tile.dmi', FOG_VIEW_DEFAULT_PLANE)
	FV.update(0.8, "#b8bfd4", list(2, 0), list("dir" = EAST, "power" = 1, "range" = 7, "color" = "#dff6f0", "directional" = TRUE))
	ext_check(FV.last_density == 0, "fog_view safely no-ops without client")
	qdel(FV)

/datum/discord_activity/ext_probe
	var/chosen = null

/datum/discord_activity/ext_probe/page_frame(datum/discord_watch/W, mob/M)
	return list("tabs" = list(list("id" = "bag", "name" = "Bag")))

/datum/discord_activity/ext_probe/page_panel(datum/discord_watch/W, mob/M, panel)
	return list(list("kind" = "title", "text" = panel))

/datum/discord_activity/ext_probe/page_act(datum/discord_watch/W, mob/M, part, value)
	chosen = "[part]=[value] by [usr == M]"
	return TRUE

/datum/discord_activity/ext_probe/var/doorway = FALSE

/datum/discord_activity/ext_probe/page_place(datum/discord_watch/W, mob/M)
	return doorway ? FALSE : list("id" = "[M.x]", "name" = "Place [M.x]", "ways" = list(list("n", "north door")))

/datum/discord_activity/ext_probe/page_way(datum/discord_watch/W, mob/M, key)
	chosen = "way [key]"
	return TRUE

/datum/discord_activity/ext_probe/var/list/land = null

/datum/discord_activity/ext_probe/page_land(datum/discord_watch/W, mob/M)
	return land?.Copy()

/datum/discord_activity/ext_probe/walk_to_ground(datum/discord_watch/W, mob/M, turf/T, storey)
	chosen = "ground [T.x],[T.y],[storey]"
	return TRUE

/datum/discord_activity/ext_probe/var/risk = null

/datum/discord_activity/ext_probe/page_risk(datum/discord_watch/W, mob/M)
	return risk

/datum/discord_activity/ext_probe/page_recap(datum/discord_watch/W, mob/M)
	return risk ? list("You slept <well>.") : null

/datum/discord_activity/ext_probe/can_act(datum/discord_watch/W, mob/M)
	return TRUE

/datum/core_hooks/ext_probe
	var/list/trade_windows = list()
	var/obj/stuck = null
	var/traded = null

/datum/core_hooks/ext_probe/trade_window(mob/M, html)
	trade_windows[M] = html

/datum/core_hooks/ext_probe/trade_take(mob/M, atom/movable/thing)
	return thing == stuck ? FALSE : ..()

/datum/core_hooks/ext_probe/trade_done(mob/A, mob/B, words_a, words_b)
	traded = "[words_a] for [words_b]"

/datum/discord_activity/ext_probe/page_item(datum/discord_watch/W, atom/movable/thing)
	return list(1, 0, thing.name, 1, 0)

/proc/ext_test_trade()
	var/datum/core_hooks/ext_probe/H = core_hooks_instance
	var/mob/ext_mob/A = new(locate(3, 3, 1))
	var/mob/ext_mob/B = new(locate(6, 3, 1))
	var/obj/axe = new /obj/ext_obj(A)
	var/obj/bread = new /obj/ext_obj(B)
	var/obj/coin = new /obj/ext_obj(B)
	axe.name = "axe"
	bread.name = "bread"
	coin.name = "coin"
	ext_check(!trade_desk().ask(A, B) && !trade_desk().asks.len, "nobody trades from afar")
	B.loc = locate(4, 3, 1)
	ext_check(!trade_desk().ask(A, B) && !trade_desk().ask(A, B) && trade_desk().asks.len == 1, "asking again opens nothing")
	var/datum/trade_table/T = trade_desk().ask(B, A)
	ext_check(T && trade_desk().table_of(A) == T && !trade_desk().asks.len, "asking back opens the trade")
	ext_check(T.act(A, "offer", axe, 0) && axe.loc == A, "an offer stays on its owner")
	ext_check(!T.act(A, "offer", bread, 0) && !T.act(B, "back", axe, 0), "nobody lays out or takes back what isn't theirs")
	ext_check(findtext(H.trade_windows[B], "axe") && !findtext(H.trade_windows[A], "bread"), "the other sees the offer and not what else there is")
	ext_check(!T.act(B, "agree", null, T.revision), "nobody agrees right after a change")
	T.settled = 0
	ext_check(!T.act(B, "agree", null, T.revision - 1), "nobody agrees to what they didn't see")
	ext_check(T.act(A, "agree", null, T.revision) && T.act(B, "offer", bread, 0) && !T.agreed.len, "a change takes agreements back")
	var/datum/discord_activity/ext_probe/page = new
	var/datum/discord_watch/W = new
	W.open_side_tab("")
	W.table = T
	var/list/state = list()
	page.add_page_news(W, B, state)
	ext_check(state["trade"]?["mine"][1][3] == "bread" && state["trade"]["theirs"][1][3] == "axe" && length(state["trade"]["goods"]) == 1, "the page is told both sides: [json_encode(state)]")
	T.act(B, "offer", coin, 0)
	coin.loc = bread
	T.check()
	T.act(B, "back", coin, 0)
	ext_check(length(T.offers[B]) == 1 && !length(T.goods_left(B)), "what lies inside an offered thing goes with it")
	T.settled = 0
	T.act(A, "agree", null, T.revision)
	coin.loc = B
	ext_check(!T.act(B, "agree", null, T.revision) && !T.agreed.len, "taking something out of an offered bag takes agreements back")
	T.settled = 0
	T.act(A, "agree", null, T.revision)
	H.stuck = bread
	ext_check(!T.act(B, "agree", null, T.revision) && axe.loc == A && bread.loc == B && !T.over, "all of it or none of it")
	H.stuck = null
	T.act(B, "offer", bread, 0)
	bread.loc = null
	ext_check(T.check() && !length(T.offers[B]), "what somebody lost leaves the offer")
	bread.loc = B
	T.act(B, "offer", bread, 0)
	T.settled = 0
	T.act(A, "agree", null, T.revision)
	ext_check(page.page_input(W, B, list("do" = "trade", "act" = "agree", "rev" = T.revision)) && axe.loc == B && bread.loc == A && coin.loc == B && H.traded == "bread for axe", "both agreed: the offers change hands")
	state = list()
	W.panel_due = 0
	page.add_page_news(W, B, state)
	ext_check(json_encode(state["trade"]) == "\[]" && isnull(H.trade_windows[A]) && !trade_desk().tables.len, "the trade is over: [json_encode(state)]")
	trade_desk().ask(A, B)
	T = trade_desk().ask(B, A)
	B.loc = locate(8, 3, 1)
	ext_check(!T.check() && !trade_desk().tables.len, "walking off ends the trade")
	for (var/thing in list(W, page, A, B, axe, bread, coin))
		qdel(thing)

/proc/ext_test_ground()
	var/datum/discord_activity/ext_probe/A = new
	var/datum/discord_watch/W = new
	var/mob/ext_mob/M = new(locate(3, 3, 1))
	var/list/state = list()
	W.open_side_tab("")
	A.add_ground_news(W, M, state)
	ext_check(!state.len, "no land, no map")
	A.land = list("id" = "here", "storey" = 0)
	W.ground_due = 0
	A.add_ground_news(W, M, state)
	var/list/ground = state["ground"]
	ext_check(ground?["id"] == "here" && findtext(ground["seen"], "3,3."), "the ground in sight is told: [json_encode(state)]")
	state = list()
	W.ground_due = 0
	ext_check(!A.add_ground_news(W, M, state) && !state.len, "ground is told once")
	A.land = list("id" = "here", "storey" = 1)
	M.loc = locate(4, 3, 1)
	A.add_ground_news(W, M, state)
	ext_check(state["ground"]?["storey"] == 1 && length(state["ground"]["seen"]), "another storey is told anew")
	A.land = null
	M.loc = locate(5, 3, 1)
	state = list()
	A.add_ground_news(W, M, state)
	ext_check(json_encode(state["ground"]) == "\[]", "leaving the land is told: [json_encode(state)]")
	ext_check(A.apply_play_input(W, M, list("do" = "walkto", "x" = 4, "y" = 3, "storey" = 1)) && A.chosen == "ground 4,3,1", "a leg of a far walk goes to its storey")
	qdel(W)
	qdel(M)

/proc/ext_test_places()
	var/datum/discord_activity/ext_probe/A = new
	var/datum/discord_watch/W = new
	var/mob/ext_mob/M = new(locate(3, 3, 1))
	var/mob/ext_mob/other = new(locate(4, 3, 1))
	var/list/state = list()
	A.add_page_news(W, M, state)
	ext_check(isnull(state["place"]), "the plain page is told no place")
	W.open_side_tab("")
	W.near = alist()
	W.near[M] = 1
	W.near[other] = 2
	A.add_page_news(W, M, state)
	ext_check(state["place"]["name"] == "Place 3" && json_encode(state["beings"]) == "\[2]", "the place and who is in sight are told: [json_encode(state)]")
	W.panel_due = 0
	state = list()
	ext_check(!A.add_page_news(W, M, state) && !state.len, "a place is told once")
	M.loc = locate(5, 3, 1)
	A.doorway = TRUE
	W.panel_due = 0
	A.add_page_news(W, M, state)
	ext_check(!state.len, "a doorway stays with the last place")
	M.loc = locate(6, 3, 1)
	A.doorway = FALSE
	W.panel_due = 0
	A.add_page_news(W, M, state)
	ext_check(state["place"]["id"] == "6", "the next place is told after a step")
	ext_check(A.page_input(W, M, list("do" = "set", "part" = "way", "value" = "n")) && A.chosen == "way n", "a way is walked by its key")
	A.chosen = null
	ext_check(!A.page_input(W, M, list("do" = "set", "part" = "way", "value" = 7)) && isnull(A.chosen), "a key is text")
	ext_check(!A.page_input(W, M, list("do" = "set", "part" = "detail", "value" = "x")), "no such detail")
	qdel(W)
	qdel(M)
	qdel(other)
	qdel(A)

/proc/ext_test_side_tabs()
	var/datum/discord_activity/ext_probe/A = new
	var/datum/discord_watch/W = new
	var/mob/ext_mob/M = new(locate(6, 6, 1))
	var/list/state = list()
	ext_check(!A.add_page_news(W, M, state) && !state.len, "the plain page gets no side tabs")
	ext_check(isnull(A.page_input(W, M, list("do" = "press", "key" = "drop"))), "page_input leaves other input alone")
	ext_check(A.reach_across(W) == A.view_radius && A.view_span(W) == A.view_radius, "the narrow view")
	A.page_input(W, M, list("do" = "wide", "on" = 1))
	ext_check(A.reach_across(W) == A.wide_radius && A.view_span(W) == "[A.wide_radius * 2 + 1]x[A.view_radius * 2 + 1]", "the wide view")
	A.page_input(W, M, list("do" = "panel", "panel" = "bag"))
	ext_check(A.add_page_news(W, M, state) && state["frame"] && state["panel"]["id"] == "bag" && length(state["panel"]["blocks"]) == 1, "an open tab is told")
	W.panel_due = 0
	state = list()
	ext_check(!A.add_page_news(W, M, state) && !state.len, "and told once")
	ext_check(A.page_input(W, M, list("do" = "set", "part" = "aim", "value" = "head")) && A.chosen == "aim=head by 1", "a choice reaches the game")
	A.tell_recap(W, M)
	ext_check(!length(W.lines) && isnull(W.recap), "nothing happened while they were away")
	A.risk = "It burns."
	A.tell_recap(W, M)
	ext_check(length(W.lines) == 1 && findtext(W.lines[1][2], "&lt;well&gt;") && W.recap[1] == "You slept <well>.", "the story tells what did")
	W.panel_due = 0
	W.risk_due = 0
	state = list()
	A.add_page_news(W, M, state)
	ext_check(state["risk"] == "It burns.", "a bad place to leave is told")
	A.risk = null
	W.panel_due = 0
	W.risk_due = 0
	state = list()
	A.add_page_news(W, M, state)
	ext_check(state["risk"] == "", "and when it is over")
	A.chosen = null
	ext_check(!A.page_input(W, M, list("do" = "set", "part" = "aim", "value" = list("head"))) && isnull(A.chosen), "a list is no choice")
	A.page_input(W, M, list("do" = "panel", "panel" = null))
	ext_check(isnull(W.panel), "and back to the plain page")
	qdel(W)
	qdel(M)
	qdel(A)

/datum/discord_activity/ext_probe/stride_danger(datum/discord_watch/W, mob/M)
	return chosen

/proc/ext_test_typed_walk()
	var/datum/discord_activity/ext_probe/A = new
	var/datum/discord_watch/W = new
	var/mob/ext_mob/M = new(locate(3, 3, 1))
	W.set_target(M)
	W.playing = TRUE
	W.steer(EAST, A, 3)
	ext_check(A.is_occupied(W, M), "a typed walk is something to wait for")
	sleep(15)
	ext_check(M.x == 6 && M.y == 3 && !A.is_occupied(W, M), "a typed walk ends after its steps, not at [M.x]")
	W.steer(WEST, A)
	sleep(30)
	ext_check(M.x < 6 && !W.walking, "a held key still walks, and lets go")
	W.steer(NORTH, A, 5)
	sleep(4)
	A.chosen = "Danger"
	sleep(4)
	ext_check(M.y < 8 && !W.stride && !W.walking, "danger ends a typed walk")
	A.chosen = null
	M.loc = locate(1, 5, 1)
	W.steer(WEST, A, 9)
	sleep(25)
	ext_check(M.x == 1 && !W.stride && !W.walking, "a typed walk that gets nowhere ends")
	qdel(W)
	qdel(M)
	qdel(A)
"""


def compiled_clean(text, code):
    return code == 0 and re.search(r'\b0 errors?, 0 warnings?', text) is not None


def run_compile(work, compiler, dme_name, label):
    build = subprocess.run([str(compiler), '-max_errors', '0', dme_name], cwd=work,
                           capture_output=True, text=True, timeout=300)
    print(build.stdout + build.stderr, flush=True)
    if not compiled_clean(build.stdout + build.stderr, build.returncode):
        raise SystemExit(f'{label} build failed')


def run_build_and_boot(work, compiler, daemon, dme_name, dmb_name, result_name, log_name, label):
    run_compile(work, compiler, dme_name, label)
    command = [str(daemon), dmb_name, '-trusted', '-log', log_name]
    if os.name == 'nt':
        command += ['-invisible', '-close']
    subprocess.run(command, cwd=work, capture_output=True, text=True, timeout=120)
    result_path = work / result_name
    result = result_path.read_text(encoding='utf-8') if result_path.exists() else 'FAIL: no result'
    print(f'{label}: {result.strip()}', flush=True)
    if not result.startswith('PASS'):
        runtime_log = work / log_name
        if runtime_log.exists():
            print(runtime_log.read_text(encoding='utf-8', errors='replace'), flush=True)
        raise SystemExit(f'{label} failed')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--byond-bin', required=True, type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix='core-smoke-') as tmp:
        work = Path(tmp)
        core_dme = (root / 'core.dme').read_text(encoding='utf-8')
        (work / 'smoke.dme').write_text(core_dme + '\n#include "tests\\smoke\\smoke.dm"\n', encoding='utf-8')
        (work / 'smoke_storey_probe.dm').write_text(STOREY_PROBE_DM, encoding='utf-8')
        (work / 'smoke_storey.dme').write_text(
            '#define CORE_OPTIN_STOREY_INDEX 1\n' + core_dme + '\n#include "smoke_storey_probe.dm"\n',
            encoding='utf-8',
        )
        (work / 'smoke_ext_probe.dm').write_text(EXTRACTED_PROBE_DM, encoding='utf-8')
        (work / 'smoke_ext.dme').write_text(core_dme + '\n#include "smoke_ext_probe.dm"\n', encoding='utf-8')
        for name in ('core_timers.dme', 'core_base.dme', 'core_sparse_atlas.dme', 'core_lazy_daylight.dme', 'core_env_sim.dme', 'core_assembly.dme', 'core_assets.dme'):
            shutil.copy2(root / name, work)
        shutil.copytree(root / 'core', work / 'core')
        shutil.copytree(root / 'tests', work / 'tests')

        (work / 'smoke_assets_standalone.dme').write_text(
            '#include "core_base.dme"\n#include "core_assets.dme"\n',
            encoding='utf-8',
        )
        (work / 'smoke_sparse_standalone.dme').write_text(
            '#include "core_base.dme"\n#include "core\\modules\\persistence\\sparse_saver.dm"\n',
            encoding='utf-8',
        )
        (work / 'smoke_atlas_standalone.dme').write_text(
            '#include "core_timers.dme"\n#include "core_sparse_atlas.dme"\n',
            encoding='utf-8',
        )
        (work / 'smoke_lazy_daylight_standalone.dme').write_text(
            '#include "core_base.dme"\n#include "core_lazy_daylight.dme"\n',
            encoding='utf-8',
        )

        compiler = args.byond_bin / ('dm.exe' if os.name == 'nt' else 'DreamMaker')
        daemon = args.byond_bin / ('dd.exe' if os.name == 'nt' else 'DreamDaemon')
        run_compile(work, compiler, 'core_base.dme', 'core_base.dme')
        run_compile(work, compiler, 'core_timers.dme', 'core_timers.dme')
        run_compile(work, compiler, 'smoke_assets_standalone.dme', 'core_base.dme + core_assets.dme')
        run_compile(work, compiler, 'smoke_sparse_standalone.dme', 'core_base.dme + sparse_saver.dm')
        run_compile(work, compiler, 'smoke_atlas_standalone.dme', 'core_timers.dme + core_sparse_atlas.dme')
        run_compile(work, compiler, 'smoke_lazy_daylight_standalone.dme', 'core_base.dme + core_lazy_daylight.dme')
        run_build_and_boot(work, compiler, daemon, 'smoke.dme', 'smoke.dmb', 'smoke_result.txt', 'runtime.log', 'Smoke test')
        run_build_and_boot(
            work, compiler, daemon, 'smoke_storey.dme', 'smoke_storey.dmb',
            'smoke_storey_result.txt', 'runtime_storey.log', 'Storey index opt-in smoke test',
        )
        run_build_and_boot(
            work, compiler, daemon, 'smoke_ext.dme', 'smoke_ext.dmb',
            'smoke_ext_result.txt', 'runtime_ext.log', 'Extracted modules smoke test',
        )


if __name__ == '__main__':
    main()
