/* Opens a disc and prints what the library asks the player to do for a few seconds.
 *   cc examples/play.c $(pkg-config --cflags --libs libhddvd-isoplay) -o play && ./play disc.iso */
#include <hddvd.h>
#include <stdio.h>
#include <unistd.h>

static void on_log(void *ctx, int level, const char *msg) {
    (void)ctx;
    if (level <= HDDVD_LOG_WARN) fprintf(stderr, "libhddvd-isoplay: %s\n", msg);
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    hddvd_options_t o = {.path = argv[1], .log = on_log};
    if (hddvd_probe(&o) == 0) {
        fprintf(stderr, "not an HD DVD\n");
        return 1;
    }
    hddvd_t *h = hddvd_open(&o);
    if (!h) return 1;
    for (int i = 0; i < 300; i++) { /* ~3 s; a player would report its clock with hddvd_set_pts */
        hddvd_step(h);
        hddvd_out_t out;
        while (hddvd_take(h, &out)) {
            if (out.kind == HDDVD_OUT_PLAY)
                printf("play HVDVD_TS/%s bytes %llu-%llu from pts %llu\n", out.evob, (unsigned long long)out.start,
                       (unsigned long long)out.end, (unsigned long long)out.pts);
            else
                printf("instruction %d value %d\n", out.kind, out.value);
        }
        usleep(10000);
    }
    hddvd_info_t info;
    hddvd_info(h, &info);
    printf("title %d of %d, %dx%d at %d fps\n", info.title, info.titles, info.width, info.height, info.fps);
    hddvd_close(h);
    return 0;
}
