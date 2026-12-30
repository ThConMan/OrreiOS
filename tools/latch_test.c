/* cc -O2 tools/latch_test.c -o t -lm -lpthread && ./t : 120 fps on a 120 Hz phone, however long before a refresh its
 * screen takes the picture (`lead`; no one says, and a phone's two screens may differ). As glmtl_device.mm: three
 * drawables, one of them on the glass, frames shown in turn; the app hears of a shown frame `tell` ms later. With three
 * frames unheard of, the next is left out, or waits for a drawable, or is drawn first and takes its drawable for the copy alone. Prints the frames on for too long or too short, %. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define colo_log printf
#include "../host/displayclock.h"
#ifndef COPY_WAITS
#define COPY_WAITS 1.5   /* ms the copy may wait for what the GPU draws of the next frame */
#endif
#ifndef WORK
#define WORK 3.5   /* ms the GPU draws a frame */
#endif
static double rnd(void) { return (double)rand() / RAND_MAX; }
typedef struct { double uneven, dropped, wait, late, left; } Out;
static Out run(double lead, double work, double jitter, int spikes, double tell, int way)
{
    const double p = 1e9 / 120;
    pthread_mutex_t mu = dc.mu; (void)dc_count; memset(&dc, 0, sizeof dc); dc.mu = mu; srand(5);
    enum { Q = 8 };
    double shown[Q] = {0}, done[Q] = {0}; int told[Q] = {0}, n = 0, all = 0, bad = 0, dropped = 0, ticked = 0;
    int64_t next = 1000000000; long vs = 0; double busy = 0, wait = 0;
    const double from = 21e9, end = 81e9;
    while (next < end) {
        next += dc_tick(next, 16683350, 2);
        while (vs * p < next) { colo_display_refresh((int64_t)(vs * p + (rnd() - .5) * 1e5)); vs++; }
        for (int k = n > Q ? n - Q : 0; k < n; k++) {
            if (!(told[k % Q] & 1) && done[k % Q] <= next) { colo_display_frame_done((int64_t)done[k % Q], 0.45); told[k % Q] |= 1; }
            if (!(told[k % Q] & 2) && shown[k % Q] <= next) {
                colo_display_shown((int64_t)shown[k % Q]); told[k % Q] |= 2;
            }
        }
        if (next > from) ticked++;
        double start = next + rnd() * jitter * 1e6;
        int unshown = 0; for (int k = n > 4 ? n - 4 : 0; k < n; k++) unshown += shown[k % Q] + tell * 1e6 > start;
        if (!way && unshown >= 3) { if (next > from) dropped++; continue; }
        if (way < 2 && n >= 3 && shown[(n - 2) % Q] > start) start = shown[(n - 2) % Q];   /* the oldest drawable is free once the next is on */
        if (start < busy) start = busy;
        busy = start + (work + (rnd() - .5) * jitter + (spikes && rand() % spikes == 0 ? 6 : 0)) * 1e6;
        if (way == 2) {   /* drawn first; the drawable is taken for the copy alone */
            if (n >= 3 && shown[(n - 2) % Q] > busy) busy = shown[(n - 2) % Q];
            busy += (0.4 + rnd() * COPY_WAITS) * 1e6;
        }
        const double last = n ? shown[(n - 1) % Q] : 0;
        double at = ceil((busy + lead * 1e6) / p) * p;
        if (at < last + p / 2) at = round(last / p + 1) * p;
        if (next > from) { all++; wait += at - busy; if (fabs(at - last - p) > p * .25) bad++; }
        done[n % Q] = busy; shown[n % Q] = at; told[n % Q] = 0; n++;
    }
    Out o = { 100.0 * bad / all, 100.0 * dropped / ticked, wait / all / 1e6, 100.0 * dc.repeated / dc.frames, 100.0 * dc.missed / dc.frames };
    return o;
}
int main(void)
{
    static const double jitter[] = {1, 2.5, 4}, tells[] = {0, 3};
    int bad = 0;
    for (int t = 0; t < 2; t++) for (int spikes = 0; spikes <= 60; spikes += 60) for (int j = 0; j < 3; j++) {
        printf("heard of %.0f ms later, %.1f ms unevenness%s\n  lead, ms      ", tells[t], jitter[j], spikes ? ", one frame in 60 6 ms late" : "");
        for (int l = 0; l < 10; l++) printf(" %6d", l * 2);
        double was[10];
        for (int way = 0; way < 3; way++) {
            Out o[10]; for (int l = 0; l < 10; l++) o[l] = run(l * 2, WORK, jitter[j], spikes, tells[t], way);
            printf("\n  %s uneven", way == 2 ? "late    " : way ? "waits   " : "left out"); for (int l = 0; l < 10; l++) printf(" %6.1f", o[l].uneven);
            printf("\n    never drawn  "); for (int l = 0; l < 10; l++) printf(" %6.1f", o[l].dropped);
            printf("\n    done to shown"); for (int l = 0; l < 10; l++) printf(" %6.1f", o[l].wait);
            for (int l = 0; l < 10; l++) { if (way && o[l].uneven > was[l] + 0.5) bad++; if (!way) was[l] = o[l].uneven; }
        }
        printf("\n");
    }
    printf(bad ? "%d WORSE\n" : "ok\n", bad);
    return bad != 0;
}
