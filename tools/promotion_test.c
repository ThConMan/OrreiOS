/* cc tools/promotion_test.c -o t -lm -lpthread && ./t : host/displayclock.h on a 120 Hz phone whose display link tells of 60
 * refreshes a second, as an iPhone's does at 60 fps. Frames are shown in turn at the first of the screen's own refreshes after
 * they are done and `least` after the one before (Metal's presentAfterMinimumDuration, glmtl_device.mm), unless two wait.
 * Prints how many frames were on for another time than the one meant, and the wait from done to shown. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define colo_log printf
#include "../host/displayclock.h"

static double rnd(void) { return (double)rand() / RAND_MAX; }
/* panel, link: refreshes a second, the screen's own and those told of; spikes: one frame in this many takes 9 ms longer */
static double run(double panel, double link, int ticks, double work, double jitter, int spikes, double want, double least, double* wait)
{
    const double p = 1e9 / panel, l = 1e9 / link;
    pthread_mutex_t mu = dc.mu; (void)dc_count; memset(&dc, 0, sizeof dc); dc.mu = mu; srand(5);
    int64_t next = 1000000000, vs = 0; double busy = 0, queued = 0, shown[4] = {0}; int have = 0, n = 0, bad = 0, all = 0; *wait = 0;
    while (next < 121000000000ll) {
        next += dc_tick(next, 16683350, ticks);
        while (vs * l < next) { colo_display_refresh((int64_t)(vs * l + 12345 + (rnd() - .5) * 1e5)); vs++; }
        if (have && queued <= next) { colo_display_frame_done((int64_t)queued, want); have = 0; }
        double start = next + rnd() * jitter * 1e6; if (start < busy) start = busy;
        busy = start + (work + (rnd() - .5) * jitter + (spikes && rand() % spikes == 0 ? 9 : 0)) * 1e6; queued = busy; have = 1;
        const double last = shown[n & 3], before = shown[(n - 1) & 3];
        const int waiting = (last > start) + (before > start);
        double at = busy; if (at < last + 1) at = last + 1;
        if (waiting < 2 && at < last + least * 1e6) at = last + least * 1e6;
        at = ceil(at / p) * p;
        if (next > 11000000000ll) { all++; *wait += (at - busy) / 1e6; if (fabs(at - last - 1e9 / (60 * ticks)) > p * .5) bad++; }
        shown[++n & 3] = at;
    }
    *wait /= all;
    return 100.0 * bad / all;
}
int main(void)
{
    static const struct { const char* name; double want, least; } way[] = {{"0.45", .45, 0}, {"0.25", .25, 0}, {"0.25 and least", .25, 1}, {"0.45 and least", .45, 1}};
    static const double jitter[] = {1, 2.5, 4};
    for (int c = 0; c < 4; c++) {
        const double panel = c == 1 ? 60 : 120, link = c == 2 ? 120 : 60; const int ticks = c == 2 ? 2 : 1;
        if (c == 3) printf("one frame in 60 9 ms late, "); 
        printf("%.0f Hz screen, link %.0f, %d fps: uneven frames %% (wait ms)\n", panel, link, ticks * 60);
        for (int j = 0; j < 3; j++) {
            printf("  %.1f ms unevenness:", jitter[j]);
            for (int k = 0; k < 4; k++) {
                double w; const double b = run(panel, link, ticks, 4, jitter[j], c == 3 ? 60 : 0, way[k].want, way[k].least ? 1000.0 / (60 * ticks) - 3 : 0, &w);
                printf("  %s %.1f (%.1f)", way[k].name, b, w);
            }
            printf("\n");
        }
    }
    return 0;
}
