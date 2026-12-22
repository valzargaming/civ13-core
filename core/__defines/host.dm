// Host lifecycle defines (core/modules/host/host_lifecycle.dm).

// What a host action needs in the way of an operation id.
#define HOST_OP_NONE 0 // no session or operation (status, notices)
#define HOST_OP_NEW 1 // starts an operation: a fresh 32-hex id, never used before in this world
#define HOST_OP_CURRENT 2 // continues the running operation: the same id that started it

// Longest players' warning a host may ask for, in seconds.
#define HOST_WARN_MAX_SECONDS 3600

// Deciseconds a world has to close after stop_world() before the stop counts as failed.
#define HOST_STOP_WAIT 300
