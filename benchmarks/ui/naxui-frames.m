// Build the normal macOS backend with a benchmark-only presentation wrapper.
#define nu_present naxui_bench_platform_present
#include "../../native/macos.m"
#undef nu_present

static int warmup_frames;
static int measured_frames;
static uint64_t *intervals;
static uint64_t last_frame_ns;
static uint64_t started_ns;

void naxui_bench_configure(int warmup, int frames) {
    warmup_frames = warmup;
    measured_frames = frames;
    if (frames > 0) {
        intervals = calloc((size_t)frames, sizeof(*intervals));
        if (!intervals) {
            fputs("benchmark could not allocate frame samples\n", stderr);
            exit(1);
        }
    }
}

int naxui_bench_frame_index(void) {
    int last = warmup_frames + measured_frames - 1;
    return g_metal_frames < last ? g_metal_frames : last;
}

int naxui_bench_has_next_frame(void) {
    return g_metal_frames + 1 < warmup_frames + measured_frames;
}

static int compare_intervals(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a;
    uint64_t y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

void nu_present(void) {
    int previous = g_metal_frames;
    naxui_bench_platform_present();
    int frame = g_metal_frames;
    if (frame == previous) {
        fprintf(stderr, "benchmark expected a completed Metal frame: %s\n",
                nu_present_backend_reason());
        exit(1);
    }
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (frame == 1) {
        puts("ready");
        fflush(stdout);
    }
    if (!measured_frames || frame > warmup_frames + measured_frames) return;
    if (frame == warmup_frames) {
        started_ns = now;
        puts("start");
        fflush(stdout);
    } else if (frame > warmup_frames) {
        intervals[frame - warmup_frames - 1] = now - last_frame_ns;
        if (frame == warmup_frames + measured_frames) {
            qsort(intervals, (size_t)measured_frames, sizeof(*intervals), compare_intervals);
            printf("done {\"frames\":%d,\"wallUs\":%llu,\"p50Us\":%llu,"
                   "\"p99Us\":%llu,\"maxUs\":%llu}\n",
                   measured_frames, (unsigned long long)((now - started_ns) / 1000),
                   (unsigned long long)(intervals[measured_frames / 2] / 1000),
                   (unsigned long long)(intervals[(size_t)measured_frames * 99 / 100] / 1000),
                   (unsigned long long)(intervals[measured_frames - 1] / 1000));
            fflush(stdout);
        }
    }
    last_frame_ns = now;
}
