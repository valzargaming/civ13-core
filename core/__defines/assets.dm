// Asset streaming defines (core/modules/assets/).

#define CORE_HAS_ASSETS 1

// Manifest schema version produced by tools/assets/build_packs.py.
#define ASSET_MANIFEST_SCHEMA 1

// UI/browser asset delivery modes.
#define ASSET_UI_MODE_AUTO "auto"
#define ASSET_UI_MODE_BROWSE_RSC "browse_rsc"
#define ASSET_UI_MODE_WEBROOT "webroot"

// BYOND client.preload_rsc numeric policies.
#define ASSET_PRELOAD_NONE 0
#define ASSET_PRELOAD_COMPILED 1
#define ASSET_PRELOAD_ALL 2

// Predictive load_resource() keep-time defaults (seconds; 0 = BYOND default ~300s, -1 = forever).
#define ASSET_PREFETCH_DEFAULT_KEEP 300
#define ASSET_PREFETCH_FOREVER -1

// Per-client and global prefetch throttling caps.
#define ASSET_PREFETCH_PER_TICK_CLIENT 4
#define ASSET_PREFETCH_PER_TICK_GLOBAL 32
#define ASSET_PREFETCH_MIN_INTERVAL_DS 5
#define ASSET_PREFETCH_QUEUE_MAX 128
#define ASSET_PREFETCH_TRACKED_MAX 2048

// Prefetch and pack selection priority tiers (higher runs first).
#define ASSET_PRIORITY_LOW 10
#define ASSET_PRIORITY_NORMAL 50
#define ASSET_PRIORITY_HIGH 100

// Standard streaming context keys (games may also pass custom keys).
#define ASSET_CTX_REGION "region"
#define ASSET_CTX_RULESET "ruleset"
#define ASSET_CTX_ZONE "zone"
#define ASSET_CTX_TECH_LEVEL "tech_level"
