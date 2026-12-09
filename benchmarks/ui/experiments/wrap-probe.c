#include <CoreText/CoreText.h>
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

enum { paragraphs = 40, columns = 20, rounds = 3, max_text = 700 };
static const char *word_list[] = {
    "window", "button", "layout", "render", "scroll", "update", "shadow", "cursor",
    "memory", "thread", "signal", "bitmap", "stroke", "column", "editor", "kernel",
    "packet", "vector", "syntax", "buffer", "format", "cipher", "socket", "module",
    "branch", "commit", "server", "client", "screen", "pointer", "display", "palette",
};

typedef struct {
    int count;
    int ends[64];
} breaks_t;

static void fixture(char *out, uint32_t seed) {
    int length = 0;
    for (int i = 0; i < 70; i++) {
        seed = seed * 1103515245u + 12345u;
        const char *word = word_list[(seed >> 16) % 32];
        if (i != 0) out[length++] = ' ';
        size_t bytes = strlen(word);
        memcpy(out + length, word, bytes);
        length += (int)bytes;
    }
    out[length] = '\0';
}

static CFAttributedStringRef attributed(const char *text, CTFontRef font) {
    CFStringRef string = CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8);
    CFMutableAttributedStringRef value = CFAttributedStringCreateMutable(NULL, 0);
    CFAttributedStringReplaceString(value, CFRangeMake(0, 0), string);
    CFRelease(string);
    CFRange range = CFRangeMake(0, CFAttributedStringGetLength(value));
    CFAttributedStringSetAttribute(value, range, kCTFontAttributeName, font);
    return value;
}

static bool fits(const char *text, int start, int end, int width, CTFontRef font) {
    char candidate[max_text];
    size_t bytes = (size_t)(end - start);
    memcpy(candidate, text + start, bytes);
    candidate[bytes] = '\0';
    CFAttributedStringRef value = attributed(candidate, font);
    CTLineRef line = CTLineCreateWithAttributedString(value);
    CFRelease(value);
    CGFloat ascent, descent, leading;
    CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
    double measured = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
    CFRelease(line);
    return ceil(measured) <= width;
}

static bool range_fits(CTTypesetterRef typesetter, int start, int end, int width) {
    CTLineRef line = CTTypesetterCreateLine(typesetter, CFRangeMake(start, end - start));
    double measured = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    CFRelease(line);
    return ceil(measured) <= width;
}

// This reuses the production native measurement sequence and the ASCII
// character-by-character boundary rule. It leaves out Nax string allocations.
static breaks_t legacy(const char *text, int width, CTFontRef font) {
    breaks_t result = {0};
    int start = 0;
    int len = (int)strlen(text);
    for (int i = 1; i < len; i++) {
        if (!fits(text, start, i + 1, width, font)) {
            result.ends[result.count++] = i;
            start = i;
        }
    }
    result.ends[result.count++] = len;
    return result;
}

static breaks_t prepared(const char *text, int length, int width, CTFontRef font,
                         CTTypesetterRef typesetter, bool verify_boundaries) {
    breaks_t result = {0};
    int start = 0;
    while (start < length) {
        CFIndex count = CTTypesetterSuggestClusterBreak(typesetter, start, width);
        int end = start + (count > 0 ? (int)count : 1);
        if (verify_boundaries) {
            while (end > start + 1 && !fits(text, start, end, width, font)) end--;
            while (end < length && fits(text, start, end + 1, width, font)) end++;
        }
        result.ends[result.count++] = end;
        start = end;
    }
    return result;
}

static breaks_t prepared_ranges(int length, int width, CTTypesetterRef typesetter) {
    breaks_t result = {0};
    int start = 0;
    while (start < length) {
        CFIndex count = CTTypesetterSuggestClusterBreak(typesetter, start, width);
        int end = start + (count > 0 ? (int)count : 1);
        while (end > start + 1 && !range_fits(typesetter, start, end, width)) end--;
        while (end < length && range_fits(typesetter, start, end + 1, width)) end++;
        result.ends[result.count++] = end;
        start = end;
    }
    return result;
}

static breaks_t fast_verified(const char *text, int length, int width, CTFontRef font,
                              CTTypesetterRef typesetter) {
    breaks_t result = {0};
    int start = 0;
    while (start < length) {
        CFIndex count = CTTypesetterSuggestClusterBreak(typesetter, start, width);
        int end = start + (count > 0 ? (int)count : 1);
        if (end > length) end = length;
        while (end > start + 1 && !fits(text, start, end, width, font)) end--;
        if (end == start) end = start + 1;

        int low = end;
        int high = end + 1;
        int step = 1;
        while (high < length && fits(text, start, high + step <= length ? high + step : length, width, font)) {
            low = high + step <= length ? high + step : length;
            step *= 2;
            high = low + step;
        }
        if (high > length) high = length;
        while (low + 1 < high) {
            int middle = low + (high - low) / 2;
            if (fits(text, start, middle, width, font)) low = middle;
            else high = middle;
        }
        if (high <= length && high > low && fits(text, start, high, width, font)) low = high;
        result.ends[result.count++] = low;
        start = low;
    }
    return result;
}

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

#ifdef NAXUI_TEST_NATIVE_WRAP
extern const int *nu_wrap_text(const char *text, int length, int size, int bold,
                               int width, int *count);

static bool native_matches(const char *text, int length, int width, int bold,
                           breaks_t expected) {
    int count = 0;
    const int *ends = nu_wrap_text(text, length, 13, bold, width, &count);
    return count == expected.count &&
        memcmp(ends, expected.ends, (size_t)count * sizeof(*ends)) == 0;
}

static int check_extra_text(CTFontRef regular) {
    const char *samples[] = {
        "   spaced  text   ",
        "office affinity flier offline fluff",
        "AVATAR | Ty To W. 0123456789 @ 00:59.13",
        "aVeryLongIdentifierWithNOSeparators",
    };
    const int widths[] = {5, 27, 61, 113, 280};
    CTFontRef bold = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, 13, NULL);
    int failures = 0;
    for (int weight = 0; weight < 2; weight++) {
        for (size_t index = 0; index < sizeof(samples) / sizeof(samples[0]); index++) {
            const char *sample = samples[index];
            int length = (int)strlen(sample);
            for (size_t w = 0; w < sizeof(widths) / sizeof(widths[0]); w++) {
                breaks_t expected = legacy(sample, widths[w], weight ? bold : regular);
                if (!native_matches(sample, length, widths[w], weight, expected)) failures++;
            }
        }
    }
    CFRelease(bold);
    const char *fallback[] = {"中文文本", "👩‍💻", "é", "one\ttwo", "first\nsecond"};
    for (size_t index = 0; index < sizeof(fallback) / sizeof(fallback[0]); index++) {
        int count = -1;
        nu_wrap_text(fallback[index], (int)strlen(fallback[index]), 13, 0, 30, &count);
        if (count != 0) failures++;
    }
    return failures;
}
#endif

int main(void) {
    char texts[paragraphs][max_text];
    int lengths[paragraphs];
    CTTypesetterRef typesetters[paragraphs];
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 13, NULL);
    int total_chars = 0;
    uint64_t prepare_ns = 0, baseline_ns = 0, prepared_ns = 0, verified_ns = 0, fast_ns = 0;
    uint64_t range_ns = 0;
    int nonmatching = 0, verified_nonmatching = 0, fast_nonmatching = 0, total = 0;
    int range_nonmatching = 0;
#ifdef NAXUI_TEST_NATIVE_WRAP
    int native_failures = 0;
#endif
    for (int p = 0; p < paragraphs; p++) {
        fixture(texts[p], (uint32_t)p + 1u);
        lengths[p] = (int)strlen(texts[p]);
        total_chars += lengths[p];
    }
    for (int round = 0; round < rounds; round++) {
        uint64_t tick = now();
        for (int p = 0; p < paragraphs; p++) {
            CFAttributedStringRef value = attributed(texts[p], font);
            typesetters[p] = CTTypesetterCreateWithAttributedString(value);
            CFRelease(value);
        }
        prepare_ns += now() - tick;
        for (int col = 0; col < columns; col++) {
            int width = 450 - 24 + col * 300 / (columns - 1);
            breaks_t legacy_results[paragraphs];
            tick = now();
            for (int p = 0; p < paragraphs; p++) {
                legacy_results[p] = legacy(texts[p], width, font);
            }
            baseline_ns += now() - tick;
            breaks_t prepared_results[paragraphs];
            tick = now();
            for (int p = 0; p < paragraphs; p++) {
                prepared_results[p] = prepared(texts[p], lengths[p], width, font, typesetters[p], false);
            }
            prepared_ns += now() - tick;
            breaks_t verified_results[paragraphs];
            tick = now();
            for (int p = 0; p < paragraphs; p++) {
                verified_results[p] = prepared(texts[p], lengths[p], width, font, typesetters[p], true);
            }
            verified_ns += now() - tick;
            breaks_t range_results[paragraphs];
            tick = now();
            for (int p = 0; p < paragraphs; p++) {
                range_results[p] = prepared_ranges(lengths[p], width, typesetters[p]);
            }
            range_ns += now() - tick;
            breaks_t fast_results[paragraphs];
            tick = now();
            for (int p = 0; p < paragraphs; p++) {
                fast_results[p] = fast_verified(texts[p], lengths[p], width, font, typesetters[p]);
            }
            fast_ns += now() - tick;
            for (int p = 0; p < paragraphs; p++) {
                breaks_t old = legacy_results[p], next = prepared_results[p];
                if (old.count != next.count ||
                    memcmp(old.ends, next.ends, (size_t)old.count * sizeof(int)) != 0)
                    nonmatching++;
                next = verified_results[p];
                if (old.count != next.count ||
                    memcmp(old.ends, next.ends, (size_t)old.count * sizeof(int)) != 0)
                    verified_nonmatching++;
                next = range_results[p];
                if (old.count != next.count ||
                    memcmp(old.ends, next.ends, (size_t)old.count * sizeof(int)) != 0)
                    range_nonmatching++;
                next = fast_results[p];
                if (old.count != next.count ||
                    memcmp(old.ends, next.ends, (size_t)old.count * sizeof(int)) != 0)
                    fast_nonmatching++;
#ifdef NAXUI_TEST_NATIVE_WRAP
                if (!native_matches(texts[p], lengths[p], width, 0, old)) native_failures++;
#endif
                total++;
            }
        }
        for (int p = 0; p < paragraphs; p++) CFRelease(typesetters[p]);
    }
#ifdef NAXUI_TEST_NATIVE_WRAP
    native_failures += check_extra_text(font);
    fprintf(stderr, "Production break checks: %d paragraph layouts, 40 short ASCII layouts, "
            "5 shared-path inputs, %d failures\n", total, native_failures);
    if (native_failures) {
        CFRelease(font);
        return 1;
    }
#endif
    CFRelease(font);
    printf("{\"paragraphs\":%d,\"characters\":%d,\"widths\":%d,\"rounds\":%d,"
           "\"legacyMs\":%.6f,\"preparedMs\":%.6f,\"prepareMs\":%.6f,"
           "\"ratio\":%.2f,\"differentBreaks\":%d,\"compared\":%d,"
           "\"verifiedMs\":%.6f,\"verifiedRatio\":%.2f,\"verifiedDifferentBreaks\":%d,"
           "\"rangeMs\":%.6f,\"rangeDifferentBreaks\":%d,"
           "\"fastMs\":%.6f,\"fastRatio\":%.2f,\"fastDifferentBreaks\":%d}\n",
           paragraphs, total_chars, columns, rounds, baseline_ns / (1e6 * columns * rounds),
           prepared_ns / (1e6 * columns * rounds), prepare_ns / (1e6 * rounds),
           (double)baseline_ns / prepared_ns, nonmatching, total,
           verified_ns / (1e6 * columns * rounds), (double)baseline_ns / verified_ns,
           verified_nonmatching, range_ns / (1e6 * columns * rounds), range_nonmatching,
           fast_ns / (1e6 * columns * rounds),
           (double)baseline_ns / fast_ns, fast_nonmatching);
    return 0;
}
