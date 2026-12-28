// The frame clock (native/cadence.m), as seen by the smoothness measurement.
#pragma once
#include <stdint.h>
typedef struct { uint64_t n; double received, target, period; } Tick;
Tick yt_cadence_beat(void);
double yt_cadence_waiting(void);                        // start of the last wait
