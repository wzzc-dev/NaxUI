#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#include "../../native/transform.h"

static int g_failures;

static void expect_int64(const char *name, long long got, long long want) {
    if (got != want) {
        fprintf(stderr, "FAIL %s: got %lld want %lld\n", name, got, want);
        g_failures++;
    }
}

static void expect_near(const char *name, double got, double want) {
    if (fabs(got - want) > 0.000001) {
        fprintf(stderr, "FAIL %s: got %.9f want %.9f\n", name, got, want);
        g_failures++;
    }
}

static void expect_affine(const char *name, naxui_affine_t got, long long a,
                          long long b, long long c, long long d, long long tx,
                          long long ty) {
    char label[128];
    snprintf(label, sizeof(label), "%s.a", name);
    expect_int64(label, got.a, a);
    snprintf(label, sizeof(label), "%s.b", name);
    expect_int64(label, got.b, b);
    snprintf(label, sizeof(label), "%s.c", name);
    expect_int64(label, got.c, c);
    snprintf(label, sizeof(label), "%s.d", name);
    expect_int64(label, got.d, d);
    snprintf(label, sizeof(label), "%s.tx", name);
    expect_int64(label, got.tx, tx);
    snprintf(label, sizeof(label), "%s.ty", name);
    expect_int64(label, got.ty, ty);
}

static void expect_point(const char *name, naxui_affine_t m, double x,
                         double y, double want_x, double want_y) {
    double got_x;
    double got_y;
    naxui_affine_apply_point(m, x, y, &got_x, &got_y);
    char label[128];
    snprintf(label, sizeof(label), "%s.x", name);
    expect_near(label, got_x, want_x);
    snprintf(label, sizeof(label), "%s.y", name);
    expect_near(label, got_y, want_y);
}

static void expect_inverse(const char *name, naxui_affine_t m, double x,
                           double y, double want_x, double want_y) {
    double got_x;
    double got_y;
    int ok = naxui_affine_invert_point(m, x, y, &got_x, &got_y);
    expect_int64(name, ok, 1);
    if (!ok) return;
    char label[128];
    snprintf(label, sizeof(label), "%s.x", name);
    expect_near(label, got_x, want_x);
    snprintf(label, sizeof(label), "%s.y", name);
    expect_near(label, got_y, want_y);
}

int main(void) {
    naxui_affine_t identity = naxui_affine_identity();
    naxui_affine_t translate = naxui_affine_from_transform(
        120, 50, 30, 10, 1000, 0);
    naxui_affine_t scale = naxui_affine_from_transform(
        125, 125, 0, 0, 1500, 0);
    naxui_affine_t rotate = naxui_affine_from_transform(
        350, 50, 0, 0, 1000, 90000);
    naxui_affine_t degenerate = naxui_affine_from_transform(
        50, 50, 0, 0, 0, 0);
    naxui_affine_t parent_translate = naxui_affine_from_transform(
        100, 100, 30, 10, 1000, 0);
    naxui_affine_t child_scale = naxui_affine_from_transform(
        100, 100, 0, 0, 2000, 0);
    naxui_affine_t parent_scale = naxui_affine_from_transform(
        100, 100, 0, 0, 2000, 0);
    naxui_affine_t child_translate = naxui_affine_from_transform(
        100, 100, 30, 10, 1000, 0);
    naxui_affine_t nested_translate_scale = naxui_affine_compose(
        parent_translate, child_scale);
    naxui_affine_t nested_scale_translate = naxui_affine_compose(
        parent_scale, child_translate);
    naxui_affine_t fixed = naxui_affine_from_fixed(
        0, 1000000, -1000000, 0, 400, -300);
    double x;
    double y;

    expect_int64("fixed_div positive", naxui_fixed_div(7, 3), 2);
    expect_int64("fixed_div negative", naxui_fixed_div(-7, 3), -2);
    expect_int64("fixed_div negative round", naxui_fixed_div(-1, 2), 0);
    expect_int64("cos 0", naxui_cos_scaled_mdeg(0), 1000000);
    expect_int64("cos 45", naxui_cos_scaled_mdeg(45000), 707107);
    expect_int64("cos 90", naxui_cos_scaled_mdeg(90000), 0);
    expect_int64("cos 180", naxui_cos_scaled_mdeg(180000), -1000000);
    expect_int64("sin 90", naxui_sin_scaled_mdeg(90000), 1000000);
    expect_int64("sin 180", naxui_sin_scaled_mdeg(180000), 0);
    expect_int64("cos 450 normalized",
                 naxui_cos_scaled_mdeg(450000), 0);

    expect_affine("identity", identity, 1000000, 0, 0, 1000000, 0, 0);
    expect_int64("identity predicate", naxui_affine_is_identity(identity), 1);
    expect_point("identity point", identity, 12.5, -8.25, 12.5, -8.25);
    expect_inverse("identity inverse", identity, 12.5, -8.25, 12.5, -8.25);

    expect_affine("translate", translate, 1000000, 0, 0, 1000000, 30, 10);
    expect_point("translate point", translate, 10, 20, 40, 30);

    expect_affine("scale", scale, 1500000, 0, 0, 1500000, -62, -62);
    expect_point("scale point", scale, 125, 125, 125.5, 125.5);
    expect_inverse("scale inverse", scale, 125.5, 125.5, 125, 125);

    expect_affine("rotate 90", rotate, 0, 1000000, -1000000, 0, 400, -300);
    expect_point("rotate 90 point", rotate, 350, 50, 350, 50);
    expect_point("rotate 90 axis", rotate, 350, 40, 360, 50);
    expect_inverse("rotate 90 inverse", rotate, 360, 50, 350, 40);

    expect_affine("nested translate scale", nested_translate_scale,
                  2000000, 0, 0, 2000000, -70, -90);
    expect_point("nested translate scale point", nested_translate_scale,
                 100, 100, 130, 110);
    expect_inverse("nested translate scale inverse", nested_translate_scale,
                   130, 110, 100, 100);

    expect_affine("nested scale translate", nested_scale_translate,
                  2000000, 0, 0, 2000000, -40, -80);
    expect_point("nested scale translate point", nested_scale_translate,
                 100, 100, 160, 120);

    expect_affine("fixed affine", fixed, 0, 1000000, -1000000, 0, 400, -300);
    expect_point("fixed affine point", fixed, 0, 0, 400, -300);
    expect_inverse("fixed affine inverse", fixed, 400, -300, 0, 0);

    expect_int64("degenerate invert fails",
                 naxui_affine_invert_point(degenerate, 50, 50, &x, &y), 0);

    if (g_failures != 0) {
        fprintf(stderr, "%d Win32 transform check(s) failed\n", g_failures);
        return 1;
    }
    printf("win32-transform-smoke: all checks passed\n");
    return 0;
}
