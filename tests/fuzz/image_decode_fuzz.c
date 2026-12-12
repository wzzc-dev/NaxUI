// Deterministic image-decoder fuzz harness.
//
// This is intentionally standalone: it links native/image.c directly so the
// ASan/UBSan CI job does not need the pinned Nax toolchain or a display.
// The corpus is built from valid tiny PNG/JPEG seeds plus deterministic
// truncations, bit flips, insertions and random byte streams.

#include "image.h"

#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint64_t g_rng = 0x9e3779b97f4a7c15ULL;

static uint32_t fuzz_rand(void) {
    g_rng ^= g_rng << 7;
    g_rng ^= g_rng >> 9;
    return (uint32_t) (g_rng & 0xffffffffU);
}

static int b64_value(unsigned char ch) {
    if (ch >= 'A' && ch <= 'Z') return (int) (ch - 'A');
    if (ch >= 'a' && ch <= 'z') return 26 + (int) (ch - 'a');
    if (ch >= '0' && ch <= '9') return 52 + (int) (ch - '0');
    if (ch == '+') return 62;
    if (ch == '/') return 63;
    return -1;
}

static size_t b64_decode(const char *source, unsigned char *out, size_t cap) {
    size_t used = 0;
    uint32_t accum = 0;
    int bits = 0;
    if (!source || !out) return 0;
    for (const unsigned char *p = (const unsigned char *) source; *p; ++p) {
        int value;
        if (*p == '=' || *p == '\n' || *p == '\r' || *p == ' ' || *p == '\t')
            continue;
        value = b64_value(*p);
        if (value < 0) return 0;
        accum = (accum << 6) | (uint32_t) value;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            if (used >= cap) return 0;
            out[used++] = (unsigned char) ((accum >> bits) & 0xff);
            accum &= (bits == 0) ? 0 : ((1U << bits) - 1U);
        }
    }
    return used;
}

static const char kPngBase64[] =
    "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACAQMAAABIeJ9nAAAAIGNIUk0AAHomAACAhAAA"
    "+gAAAIDoAAB1MAAA6mAAADqYAAAXcJy6UTwAAAAGUExURf8AAP///0EdNBEAAAABYktH"
    "RAH/Ai3eAAAAB3RJTUUH6gwMDyI76cgoxAAAAAxJREFUCNdjYGBgAAAABAABJzQnCgAA"
    "AABJRU5ErkJggg==";

static const char kJpegBase64[] =
    "/9j/4AAQSkZJRgABAQAAAAAAAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUG"
    "CQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgE"
    "BAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB"
    "AQEBAQEBD/wAARCAACAAIDAREAAhEBAxEB/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQ"
    "AQAAAAAAAAAAAAAAAAAAAAD/xAAVAQEBAAAAAAAAAAAAAAAAAAAGCf/EABQRAQAAAAAAAAAA"
    "AAAAAAAAAAD/2gAMAwEAAhEDEQA/AD3VTB3/2Q==";

static int check_decode(const unsigned char *data, size_t length,
                        const char *label, int *decoded_count) {
    naxui_image_t image;
    if (!naxui_image_decode_memory(data, length, &image)) {
        return 1;
    }
    if (image.width < 1 || image.height < 1 || !image.rgba) {
        fprintf(stderr, "fuzz invariant failed: %s produced an invalid image\n",
                label);
        naxui_image_decode_memory_free(&image);
        return 0;
    }
    *decoded_count += 1;
    naxui_image_decode_memory_free(&image);
    return 1;
}

int main(int argc, char **argv) {
    unsigned char png[1024];
    unsigned char jpeg[1024];
    size_t png_len;
    size_t jpeg_len;
    unsigned long iterations = 20000;
    int decoded = 0;
    unsigned char *work;

    if (argc > 1 && argv[1][0]) {
        char *end = NULL;
        unsigned long parsed = strtoul(argv[1], &end, 10);
        if (end && *end == '\0' && parsed > 0 && parsed <= 1000000)
            iterations = parsed;
    }
    if (getenv("NAXUI_FUZZ_ITERS")) {
        char *end = NULL;
        unsigned long parsed = strtoul(getenv("NAXUI_FUZZ_ITERS"), &end, 10);
        if (end && *end == '\0' && parsed > 0 && parsed <= 1000000)
            iterations = parsed;
    }

    png_len = b64_decode(kPngBase64, png, sizeof(png));
    jpeg_len = b64_decode(kJpegBase64, jpeg, sizeof(jpeg));
    if (png_len == 0 || jpeg_len == 0) {
        fprintf(stderr, "fuzz seed decode failed (png=%zu jpeg=%zu)\n",
                png_len, jpeg_len);
        return 2;
    }
    if (!check_decode(png, png_len, "png-seed", &decoded) ||
        !check_decode(jpeg, jpeg_len, "jpeg-seed", &decoded)) {
        return 1;
    }

    // Every truncation of both valid seeds must either fail cleanly or decode
    // into a valid image; ASan catches reading beyond the supplied length.
    for (size_t i = 0; i <= png_len; ++i) {
        if (!check_decode(png, i, "png-truncation", &decoded)) return 1;
    }
    for (size_t i = 0; i <= jpeg_len; ++i) {
        if (!check_decode(jpeg, i, "jpeg-truncation", &decoded)) return 1;
    }

    // Flip and overwrite bytes at every offset in both seed headers. This
    // exercises dimension, chunk-length and segment-length validation without
    // needing a full image corpus in the repository.
    for (size_t i = 0; i < png_len; ++i) {
        unsigned char copy[1024];
        memcpy(copy, png, png_len);
        copy[i] ^= 0xffU;
        if (!check_decode(copy, png_len, "png-bitflip", &decoded)) return 1;
    }
    for (size_t i = 0; i < jpeg_len; ++i) {
        unsigned char copy[1024];
        memcpy(copy, jpeg, jpeg_len);
        copy[i] ^= 0xa5U;
        if (!check_decode(copy, jpeg_len, "jpeg-bitflip", &decoded)) return 1;
    }

    // Crafted PNG IHDRs with absurd dimensions and a zero-length contract
    // check. STB must reject or return a valid allocation; it must never
    // propagate a negative/zero dimension as success.
    {
        unsigned char header[64];
        memset(header, 0, sizeof(header));
        memcpy(header, png, png_len < sizeof(header) ? png_len : sizeof(header));
        header[16] = 0xff;
        header[17] = 0xff;
        header[18] = 0xff;
        header[19] = 0x7f;
        if (!check_decode(header, sizeof(header), "png-oversize-ihdr", &decoded))
            return 1;
    }
    if (!check_decode(NULL, 0, "null", &decoded)) return 1;
    if (!check_decode(png, (size_t) INT_MAX + 1, "length-overflow", &decoded))
        return 1;

    work = (unsigned char *) malloc(16384);
    if (!work) {
        fprintf(stderr, "fuzz allocation failed\n");
        return 2;
    }

    for (unsigned long iteration = 0; iteration < iterations; ++iteration) {
        size_t length = 1 + (fuzz_rand() % 16384U);
        size_t at;
        for (at = 0; at < length; ++at)
            work[at] = (unsigned char) fuzz_rand();
        // Seed some mutations from the valid encodings so the decoder reaches
        // deeper branches instead of only the signature check.
        if ((iteration & 3U) == 0) {
            size_t seed_len = (iteration & 1U) ? png_len : jpeg_len;
            const unsigned char *seed = (iteration & 1U) ? png : jpeg;
            size_t offset = fuzz_rand() % (length > 0 ? length : 1);
            size_t seed_at = fuzz_rand() % seed_len;
            for (at = 0; at < seed_len && offset + at < length; ++at)
                work[offset + at] = seed[(seed_at + at) % seed_len];
        }
        if ((iteration & 7U) == 0 && length > 2) {
            // Invalid length fields are a common decompressor trigger.
            size_t at = fuzz_rand() % (length - 1);
            work[at] = 0xff;
            work[at + 1] = 0xff;
        }
        if (!check_decode(work, length, "random", &decoded)) return 1;
    }
    free(work);

    printf("image-decode-fuzz: iterations=%lu decoded=%d\n", iterations,
           decoded);
    return 0;
}
