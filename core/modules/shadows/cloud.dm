// Game-neutral cloud attenuation math for cast shadows and crown pools.

/// Returns normalized cloud thickness (0 broken cloud to 1 overcast) for cover in 0..1.
/proc/shadow_cloud_thickness(cover, thin = SHADOW_CLOUD_THIN, thick = SHADOW_CLOUD_THICK)
	if (thick <= thin)
		return cover >= thick ? 1 : 0
	return clamp((cover - thin) / (thick - thin), 0, 1)

/// Returns the discrete cloud attenuation step (0 crisp to steps overcast) for cover in 0..1.
/proc/shadow_cloud_step(cover, steps = SHADOW_CLOUD_STEPS, sky = SUN_SKY_AIR)
	if (sky == SUN_SKY_NONE)
		return 0
	return round(steps * shadow_cloud_thickness(cover), 1)

/// Returns the alpha a cast shadow keeps at the given cloud step.
/proc/shadow_cloud_alpha(alpha, step, steps = SHADOW_CLOUD_STEPS, loss = SHADOW_CLOUD_LOSS)
	if (!step || steps <= 0)
		return alpha
	return round(alpha * (1 - loss * step / steps))

/// Returns the alpha a crown-foot shade pool keeps at the given cloud step.
/proc/shadow_cloud_pool_alpha(alpha, step, steps = SHADOW_CLOUD_STEPS, loss = SHADOW_CLOUD_POOL_LOSS)
	if (!step || steps <= 0)
		return alpha
	return round(alpha * (1 - loss * step / steps))
