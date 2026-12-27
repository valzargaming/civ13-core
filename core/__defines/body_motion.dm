// Whole-body transform motion (core/modules/body_motion).

#define CORE_HAS_BODY_MOTION 1

// How much whole-body motion plays (configured by the game via core_hooks().body_motion_level()).
#ifndef BODY_MOTION_OFF
#define BODY_MOTION_OFF 0     // none; posture changes snap
#define BODY_MOTION_REDUCED 1 // posture changes, hits, parries and falls only
#define BODY_MOTION_FULL 2    // all motions including emotes, work and locomotion
#endif

// Priority of a running body motion: higher cuts in, lower is skipped.
#ifndef BODY_MOTION_PRIORITY_STRIDE
#define BODY_MOTION_PRIORITY_STRIDE 1
#define BODY_MOTION_PRIORITY_LOW 2
#define BODY_MOTION_PRIORITY_COMBAT 3
#define BODY_MOTION_PRIORITY_POSTURE 4
#endif

// Minimum deciseconds between two motion starts on the same mob.
#ifndef BODY_MOTION_MIN_GAP
#define BODY_MOTION_MIN_GAP 2
#endif

// Tiles from a watching client within which a mob's motions are worth animating.
#ifndef BODY_MOTION_WATCH_RANGE
#define BODY_MOTION_WATCH_RANGE 12
#endif

// Tag for whole-body transform animations so they do not interrupt pixel_x/y or glide channels.
#ifndef BODY_MOTION_TAG
#define BODY_MOTION_TAG "body_motion"
#endif
