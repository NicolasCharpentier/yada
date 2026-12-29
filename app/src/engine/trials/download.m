// Runs native/models.m alone: download SPEC-FILE SECONDS. Prints each stage; exit code: the last one.
#import <Foundation/Foundation.h>
#include <unistd.h>
#include "../../../native/bridge.h"
void ym_models_fetch(const uint8_t *spec, size_t n);
uint32_t ym_models_state(double *o, size_t n);
void yp_log_c(const char *m) { fprintf(stderr, "%s\n", m); }
// Called at every change of stage: none is missed, however short.
void yp_wake_up(void) {
    static const char *names[] = {"nothing", "running", "checking", "offline", "low-data", "full", "broken", "here"};
    static uint32_t last = 0;
    uint32_t s = ym_models_state(NULL, 0);
    if (s != last) printf("%s\n", names[s]);
    fflush(stdout);
    last = s;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 64;
        NSData *d = [NSData dataWithContentsOfFile:@(argv[1])];
        ym_models_fetch(d.bytes, d.length);
        for (int i = 0; i < atoi(argv[2]) * 50 && ym_models_state(NULL, 0) < 6; i++) usleep(20000);
        usleep(50000);
        return (int)ym_models_state(NULL, 0);
    }
}
