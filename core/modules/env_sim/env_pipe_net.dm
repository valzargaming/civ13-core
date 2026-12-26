// Closed-volume gas reservoir / pooled pipe network (/datum/env_pipe_net).
// Equalizes with /datum/env_zone or another /datum/env_pipe_net with strict molar and
// molar-weighted thermal energy conservation (zero per-pipe gas_mixture allocations).

/datum/env_pipe_net
	var/id = null
	var/volume_m3 = 1.0
	var/mol_o2 = 0
	var/mol_n2 = 0
	var/mol_co2 = 0
	var/mol_toxic = 0
	var/temp_k = ENV_T20C
	// Lazy list of attached pipe/machine nodes.
	var/list/nodes = null

/datum/env_pipe_net/Destroy(force = FALSE)
	nodes = null
	return ..()

/// Total conserved gas moles stored in this pipe network.
/datum/env_pipe_net/proc/total_moles()
	return max(0, mol_o2) + max(0, mol_n2) + max(0, mol_co2) + max(0, mol_toxic)

/// Effective internal volume in m^3 (clamped above ENV_MIN_AIR_VOL_M3).
/datum/env_pipe_net/proc/effective_volume_m3()
	return max(ENV_MIN_AIR_VOL_M3, isnum(volume_m3) ? volume_m3 : ENV_MIN_AIR_VOL_M3)

/// Internal gas pressure in kPa from ideal gas law PV = nRT (n in moles, V in liters = m^3 * 1000).
/datum/env_pipe_net/proc/pressure_kpa()
	var/n = total_moles()
	if (n <= 0)
		return 0
	return (n * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (effective_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of O2 in kPa.
/datum/env_pipe_net/proc/o2_kpa()
	if (mol_o2 <= 0)
		return 0
	return (mol_o2 * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (effective_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of N2 in kPa.
/datum/env_pipe_net/proc/n2_kpa()
	if (mol_n2 <= 0)
		return 0
	return (mol_n2 * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (effective_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of CO2 in kPa.
/datum/env_pipe_net/proc/co2_kpa()
	if (mol_co2 <= 0)
		return 0
	return (mol_co2 * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (effective_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of toxic gas in kPa.
/datum/env_pipe_net/proc/toxic_kpa()
	if (mol_toxic <= 0)
		return 0
	return (mol_toxic * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (effective_volume_m3() * ENV_LITERS_PER_M3)

/// Adds gas species at gas_temp_k with strict molar and thermal energy conservation.
/// Returns total moles added.
/datum/env_pipe_net/proc/add_gas(o2 = 0, n2 = 0, co2 = 0, toxic = 0, gas_temp_k = ENV_T20C)
	var/ao2 = isnum(o2) ? max(0, o2) : 0
	var/an2 = isnum(n2) ? max(0, n2) : 0
	var/aco2 = isnum(co2) ? max(0, co2) : 0
	var/atox = isnum(toxic) ? max(0, toxic) : 0
	var/added = ao2 + an2 + aco2 + atox
	if (added <= 0)
		return 0
	var/in_temp = clamp(isnum(gas_temp_k) ? gas_temp_k : temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/old_moles = total_moles()
	var/new_moles = old_moles + added
	if (old_moles <= 0)
		temp_k = in_temp
	else
		var/cur_temp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		temp_k = clamp((old_moles * cur_temp + added * in_temp) / new_moles, ENV_TCMB, ENV_MAX_TEMP_K)
	mol_o2 = max(0, mol_o2) + ao2
	mol_n2 = max(0, mol_n2) + an2
	mol_co2 = max(0, mol_co2) + aco2
	mol_toxic = max(0, mol_toxic) + atox
	return added

/// Removes up to moles proportionally across all species.
/// Returns indexed list(o2, n2, co2, toxic, temp_k).
/datum/env_pipe_net/proc/remove_gas(moles)
	var/cur_temp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/total = total_moles()
	if (!isnum(moles) || moles <= 0 || total <= 0)
		return list(0, 0, 0, 0, cur_temp)
	var/frac = min(1, moles / total)
	var/ro2
	var/rn2
	var/rco2
	var/rtox
	if (frac >= 1)
		ro2 = max(0, mol_o2)
		rn2 = max(0, mol_n2)
		rco2 = max(0, mol_co2)
		rtox = max(0, mol_toxic)
		mol_o2 = 0
		mol_n2 = 0
		mol_co2 = 0
		mol_toxic = 0
	else
		ro2 = max(0, mol_o2) * frac
		rn2 = max(0, mol_n2) * frac
		rco2 = max(0, mol_co2) * frac
		rtox = max(0, mol_toxic) * frac
		mol_o2 = max(0, mol_o2 - ro2)
		mol_n2 = max(0, mol_n2 - rn2)
		mol_co2 = max(0, mol_co2 - rco2)
		mol_toxic = max(0, mol_toxic - rtox)
	return list(ro2, rn2, rco2, rtox, cur_temp)

/// Removes up to the specified amount of each species independently.
/// Returns indexed list(o2, n2, co2, toxic, temp_k).
/datum/env_pipe_net/proc/remove_specific_gas(o2 = 0, n2 = 0, co2 = 0, toxic = 0)
	var/cur_temp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/ro2 = isnum(o2) ? min(max(0, o2), max(0, mol_o2)) : 0
	var/rn2 = isnum(n2) ? min(max(0, n2), max(0, mol_n2)) : 0
	var/rco2 = isnum(co2) ? min(max(0, co2), max(0, mol_co2)) : 0
	var/rtox = isnum(toxic) ? min(max(0, toxic), max(0, mol_toxic)) : 0
	if (ro2 + rn2 + rco2 + rtox <= 0)
		return list(0, 0, 0, 0, cur_temp)
	mol_o2 = max(0, mol_o2 - ro2)
	mol_n2 = max(0, mol_n2 - rn2)
	mol_co2 = max(0, mol_co2 - rco2)
	mol_toxic = max(0, mol_toxic - rtox)
	return list(ro2, rn2, rco2, rtox, cur_temp)

/// Unconditionally stable, strictly conserving pressure and thermal equalization with zone Z.
/// Returns signed moles transferred from src into Z (positive = pipe -> zone, negative = zone -> pipe).
/datum/env_pipe_net/proc/equalize_with_zone(datum/env_zone/Z, conductance = 1.0, dt = 1)
	if (!istype(Z) || QDELETED(Z) || !isnum(conductance) || conductance <= 0 || !isnum(dt) || dt <= 0)
		return 0
	var/net_moved = 0
	var/Pp = pressure_kpa()
	var/Pz = Z.pressure_kpa()
	var/dP = Pp - Pz
	var/Vp = effective_volume_m3()
	var/Vz = Z.air_volume_m3()

	if (abs(dP) > ENV_EPSILON_KPA)
		if (dP > 0)
			var/Tp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
			var/dn_eq = (dP * Vp * Vz * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * Tp * (Vp + Vz))
			var/dn = min(conductance * ENV_GAS_CONDUCTANCE_COEFF * dP * dt, dn_eq, total_moles())
			if (dn > 0)
				var/list/moved = remove_gas(dn)
				Z.add_gas(moved[1], moved[2], moved[3], moved[4], moved[5])
				net_moved = moved[1] + moved[2] + moved[3] + moved[4]
		else
			var/abs_dP = -dP
			var/Tz = clamp(Z.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
			var/dn_eq_in = (abs_dP * Vp * Vz * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * Tz * (Vp + Vz))
			var/dn_in = min(conductance * ENV_GAS_CONDUCTANCE_COEFF * abs_dP * dt, dn_eq_in, Z.total_moles())
			if (dn_in > 0)
				var/list/moved_in = Z.remove_gas(dn_in)
				add_gas(moved_in[1], moved_in[2], moved_in[3], moved_in[4], moved_in[5])
				net_moved = -(moved_in[1] + moved_in[2] + moved_in[3] + moved_in[4])

	// Conductive thermal equalization when both sides hold gas.
	var/np = total_moles()
	var/nz = Z.total_moles()
	if (np > 0 && nz > 0)
		var/Tp2 = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		var/Tz2 = clamp(Z.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		if (abs(Tp2 - Tz2) > ENV_EPSILON_K)
			var/T_eq = (np * Tp2 + nz * Tz2) / (np + nz)
			var/alpha = clamp(conductance * ENV_THERMAL_CONDUCTANCE_COEFF * dt, 0, 0.5)
			var/dE = np * (Tp2 - T_eq) * alpha
			temp_k = clamp(Tp2 - dE / np, ENV_TCMB, ENV_MAX_TEMP_K)
			Z.temp_k = clamp(Tz2 + dE / nz, ENV_TCMB, ENV_MAX_TEMP_K)
			Z.wake()

	return net_moved

/// Unconditionally stable, strictly conserving pressure and thermal equalization with another pipe net.
/// Returns signed moles transferred from src into other.
/datum/env_pipe_net/proc/equalize_with_pipe(datum/env_pipe_net/other, conductance = 1.0, dt = 1)
	if (!istype(other) || QDELETED(other) || other == src || !isnum(conductance) || conductance <= 0 || !isnum(dt) || dt <= 0)
		return 0
	var/net_moved = 0
	var/Pa = pressure_kpa()
	var/Pb = other.pressure_kpa()
	var/dP = Pa - Pb
	var/Va = effective_volume_m3()
	var/Vb = other.effective_volume_m3()

	if (abs(dP) > ENV_EPSILON_KPA)
		if (dP > 0)
			var/Ta = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
			var/dn_eq = (dP * Va * Vb * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * Ta * (Va + Vb))
			var/dn = min(conductance * ENV_GAS_CONDUCTANCE_COEFF * dP * dt, dn_eq, total_moles())
			if (dn > 0)
				var/list/moved = remove_gas(dn)
				other.add_gas(moved[1], moved[2], moved[3], moved[4], moved[5])
				net_moved = moved[1] + moved[2] + moved[3] + moved[4]
		else
			var/abs_dP = -dP
			var/Tb = clamp(other.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
			var/dn_eq_in = (abs_dP * Va * Vb * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * Tb * (Va + Vb))
			var/dn_in = min(conductance * ENV_GAS_CONDUCTANCE_COEFF * abs_dP * dt, dn_eq_in, other.total_moles())
			if (dn_in > 0)
				var/list/moved_in = other.remove_gas(dn_in)
				add_gas(moved_in[1], moved_in[2], moved_in[3], moved_in[4], moved_in[5])
				net_moved = -(moved_in[1] + moved_in[2] + moved_in[3] + moved_in[4])

	var/na = total_moles()
	var/nb = other.total_moles()
	if (na > 0 && nb > 0)
		var/Ta2 = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		var/Tb2 = clamp(other.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		if (abs(Ta2 - Tb2) > ENV_EPSILON_K)
			var/T_eq = (na * Ta2 + nb * Tb2) / (na + nb)
			var/alpha = clamp(conductance * ENV_THERMAL_CONDUCTANCE_COEFF * dt, 0, 0.5)
			var/dE = na * (Ta2 - T_eq) * alpha
			temp_k = clamp(Ta2 - dE / na, ENV_TCMB, ENV_MAX_TEMP_K)
			other.temp_k = clamp(Tb2 + dE / nb, ENV_TCMB, ENV_MAX_TEMP_K)

	return net_moved

/// Attaches a node datum to this pipe network lazily.
/datum/env_pipe_net/proc/add_node(datum/node)
	if (!istype(node) || QDELETED(node))
		return FALSE
	if (nodes && (node in nodes))
		return FALSE
	LAZYADD(nodes, node)
	return TRUE

/// Detaches a node datum from this pipe network.
/datum/env_pipe_net/proc/remove_node(datum/node)
	if (!nodes || !(node in nodes))
		return FALSE
	LAZYREMOVE(nodes, node)
	return TRUE

/// Pure-scalar serialization suitable for JSON persistence.
/datum/env_pipe_net/proc/to_list()
	return list(
		"id" = id,
		"volume_m3" = volume_m3,
		"mol_o2" = mol_o2,
		"mol_n2" = mol_n2,
		"mol_co2" = mol_co2,
		"mol_toxic" = mol_toxic,
		"temp_k" = temp_k,
	)

/// Restores pure-scalar state produced by to_list().
/datum/env_pipe_net/proc/from_list(list/data)
	if (!islist(data))
		return FALSE
	if (!isnull(data["id"]))
		id = data["id"]
	if (isnum(data["volume_m3"]))
		volume_m3 = max(ENV_MIN_AIR_VOL_M3, data["volume_m3"])
	if (isnum(data["mol_o2"]))
		mol_o2 = max(0, data["mol_o2"])
	if (isnum(data["mol_n2"]))
		mol_n2 = max(0, data["mol_n2"])
	if (isnum(data["mol_co2"]))
		mol_co2 = max(0, data["mol_co2"])
	if (isnum(data["mol_toxic"]))
		mol_toxic = max(0, data["mol_toxic"])
	if (isnum(data["temp_k"]))
		temp_k = clamp(data["temp_k"], ENV_TCMB, ENV_MAX_TEMP_K)
	return TRUE
