// What the native files share.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Writes a line to the log (stderr, redirected by run-app.sh).
void yp_log_c(const char *msg);
// Wakes the UI loop. From any thread.
void yp_wake_up(void);
// Queues an event for the UI loop and wakes it. From any thread.
void yp_event(int32_t type, int32_t number, const char *text);

enum {                       // mirrored in src/system/real.blood
    YP_MENU = 1,             // text = id of the clicked item
    YP_SHORTCUT = 2,
    YP_MIC = 3,            // number = 0 not requested, 1 refused, 2 granted
    YP_PASTE = 4,          // number = 1 success, 0 failure (text = reason)
    YP_CAPTURE = 5,        // text = combination; number = 1 once released, 0 while it is held
};
