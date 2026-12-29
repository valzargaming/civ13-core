// Volumetric fog simulation and client screen-view defines (core/modules/env_sim/fog_view.dm).

#define CORE_HAS_FOG_VIEW 1

// Atmospheric fog density thresholds and wind limits (m/s).
#define ENV_FOG_MIST 0.3
#define ENV_FOG_THICK 0.65
#define ENV_FOG_WIND_CALM 1
#define ENV_FOG_WIND_LIGHT 4
#define ENV_FOG_WIND_CLEAR 7

// Default rendering plane and sub-layers (drawn under chat text and HUD).
#define FOG_VIEW_DEFAULT_PLANE 14
#define FOG_VIEW_WISP_A_LAYER -1.15
#define FOG_VIEW_WISP_B_LAYER -1.1
#define FOG_VIEW_MIST_LAYER -1.05
#define FOG_VIEW_VEIL_LAYER -1.0
#define FOG_VIEW_BEAM_LAYER -0.9

// Transition timings (deciseconds).
#define FOG_VIEW_FADE_TIME 15
#define FOG_VIEW_TINT_TIME 50
#define FOG_VIEW_BEAM_TURN_TIME 2

// Scaling and seamless tiling geometry for 128x128 fog textures.
#define FOG_VIEW_MIST_SCALE 6
#define FOG_VIEW_FOG_SCALE 10
#define FOG_VIEW_WISP_A_SCALE 10
#define FOG_VIEW_WISP_B_SCALE 12
#define FOG_VIEW_BEAM_SCALE 6
#define FOG_VIEW_WISP_PERIOD 32

// Seamless drift loop bounds (deciseconds per full tile period).
#define FOG_VIEW_DRIFT_MIN_TIME 90
#define FOG_VIEW_DRIFT_MAX_TIME 260
