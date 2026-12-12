// Shared fixed-point transform helpers for the native backends.
//
// The shared core stores hit-test transforms as six integers scaled by 1e6:
//   x' = (a*x + c*y) / 1e6 + tx
//   y' = (b*x + d*y) / 1e6 + ty
// Paint transforms must use the same formula so a transformed node's pixels and
// its hit region stay in one coordinate space.

#ifndef NAXUI_TRANSFORM_H
#define NAXUI_TRANSFORM_H

#include <math.h>
#include <stdint.h>

#define NAXUI_TRANSFORM_SCALE 1000000LL

typedef struct {
    int64_t a, b, c, d, tx, ty;
} naxui_affine_t;

static inline naxui_affine_t naxui_affine_identity(void) {
    naxui_affine_t m = {
        NAXUI_TRANSFORM_SCALE, 0, 0, NAXUI_TRANSFORM_SCALE, 0, 0,
    };
    return m;
}

// The core's pinned integer division shape requires an explicit sign
// normalization for negative numerators. Keep this in lockstep with
// core/layout.n::fixed_div.
static inline int64_t naxui_fixed_div(int64_t numerator, int64_t denominator) {
    if (numerator >= 0) return numerator / denominator;
    return 0 - ((0 - numerator) / denominator);
}

static inline int naxui_normalize_degrees(int degrees) {
    degrees %= 360;
    if (degrees < 0) degrees += 360;
    return degrees;
}

static inline int naxui_normalize_mdeg(int milli_degrees) {
    milli_degrees %= 360000;
    if (milli_degrees < 0) milli_degrees += 360000;
    return milli_degrees;
}

// Integer cosine table copied from core/core.n::cos_scaled_deg. Values are
// scaled by 1e6; the interpolation below mirrors cos_scaled_mdeg exactly.
static inline int naxui_cos_scaled_deg(int degrees) {
    static const int table[91] = {
        1000000, 999848, 999391, 998630, 997564, 996195, 994522, 992546,
        990268, 987688, 984808, 981627, 978148, 974370, 970296, 965926,
        961262, 956305, 951057, 945519, 939693, 933580, 927184, 920505,
        913545, 906308, 898794, 891007, 882948, 874620, 866025, 857167,
        848048, 838671, 829038, 819152, 809017, 798636, 788011, 777146,
        766044, 754710, 743145, 731354, 719340, 707107, 694658, 681998,
        669131, 656059, 642788, 629320, 615661, 601815, 587785, 573576,
        559193, 544639, 529919, 515038, 500000, 469472, 438371, 422618,
        406737, 390731, 374607, 358368, 342020, 325568, 309017, 292372,
        275637, 258819, 241922, 224951, 207912, 190809, 173648, 156434,
        139173, 121869, 104528, 87156, 69756, 52336, 34899, 17452, 0,
    };
    int d = naxui_normalize_degrees(degrees);
    if (d <= 90) return table[d];
    if (d <= 180) return -table[180 - d];
    if (d <= 270) return -table[d - 180];
    return table[360 - d];
}

static inline int64_t naxui_cos_scaled_mdeg(int milli_degrees) {
    int normalized = naxui_normalize_mdeg(milli_degrees);
    int whole = normalized / 1000;
    int fraction = normalized % 1000;
    int64_t from = naxui_cos_scaled_deg(whole);
    int64_t to = naxui_cos_scaled_deg(whole + 1);
    return from + (to - from) * fraction / 1000;
}

static inline int64_t naxui_sin_scaled_mdeg(int milli_degrees) {
    return naxui_cos_scaled_mdeg(milli_degrees - 90000);
}

// T(center + translate) * R(rotate) * S(scale) * T(-center), with the same
// 1e6 fixed-point rounding used by core/layout.n::node_transform_coeffs.
static inline naxui_affine_t naxui_affine_from_transform(
        int center_x, int center_y, int translate_x, int translate_y,
        int scale_milli, int rotate_milli) {
    int64_t scale = (int64_t) scale_milli * 1000;
    int64_t cosine = naxui_cos_scaled_mdeg(rotate_milli);
    int64_t sine = naxui_sin_scaled_mdeg(rotate_milli);
    int64_t a = naxui_fixed_div(cosine * scale, NAXUI_TRANSFORM_SCALE);
    int64_t b = naxui_fixed_div(sine * scale, NAXUI_TRANSFORM_SCALE);
    int64_t c = 0 - b;
    int64_t d = a;
    int64_t scaled_center_x =
        naxui_fixed_div(a * center_x + c * center_y, NAXUI_TRANSFORM_SCALE);
    int64_t scaled_center_y =
        naxui_fixed_div(b * center_x + d * center_y, NAXUI_TRANSFORM_SCALE);
    naxui_affine_t out = {
        a, b, c, d,
        (int64_t) center_x + translate_x - scaled_center_x,
        (int64_t) center_y + translate_y - scaled_center_y,
    };
    return out;
}

static inline naxui_affine_t naxui_affine_from_fixed(
        int a, int b, int c, int d, int tx, int ty) {
    naxui_affine_t out = {a, b, c, d, tx, ty};
    return out;
}

static inline naxui_affine_t naxui_affine_compose(
        naxui_affine_t parent, naxui_affine_t local) {
    naxui_affine_t out = {
        naxui_fixed_div(parent.a * local.a + parent.c * local.b,
                        NAXUI_TRANSFORM_SCALE),
        naxui_fixed_div(parent.b * local.a + parent.d * local.b,
                        NAXUI_TRANSFORM_SCALE),
        naxui_fixed_div(parent.a * local.c + parent.c * local.d,
                        NAXUI_TRANSFORM_SCALE),
        naxui_fixed_div(parent.b * local.c + parent.d * local.d,
                        NAXUI_TRANSFORM_SCALE),
        naxui_fixed_div(parent.a * local.tx + parent.c * local.ty,
                        NAXUI_TRANSFORM_SCALE) + parent.tx,
        naxui_fixed_div(parent.b * local.tx + parent.d * local.ty,
                        NAXUI_TRANSFORM_SCALE) + parent.ty,
    };
    return out;
}

static inline int naxui_affine_is_identity(naxui_affine_t m) {
    return m.a == NAXUI_TRANSFORM_SCALE && m.b == 0 && m.c == 0 &&
           m.d == NAXUI_TRANSFORM_SCALE && m.tx == 0 && m.ty == 0;
}

static inline void naxui_affine_apply_point(naxui_affine_t m, double x,
                                            double y, double *out_x,
                                            double *out_y) {
    if (out_x) {
        *out_x = ((double) m.a * x + (double) m.c * y) /
                     (double) NAXUI_TRANSFORM_SCALE + (double) m.tx;
    }
    if (out_y) {
        *out_y = ((double) m.b * x + (double) m.d * y) /
                     (double) NAXUI_TRANSFORM_SCALE + (double) m.ty;
    }
}

// Invert a screen-space point back into the transform's local coordinate
// space. Returns 0 for a degenerate matrix so rasterizers can fail closed
// instead of painting garbage.
static inline int naxui_affine_invert_point(naxui_affine_t m, double x,
                                            double y, double *out_x,
                                            double *out_y) {
    double a;
    double b;
    double c;
    double d;
    double determinant;
    double dx;
    double dy;
    if (naxui_affine_is_identity(m)) {
        if (out_x) *out_x = x;
        if (out_y) *out_y = y;
        return 1;
    }
    a = (double) m.a / (double) NAXUI_TRANSFORM_SCALE;
    b = (double) m.b / (double) NAXUI_TRANSFORM_SCALE;
    c = (double) m.c / (double) NAXUI_TRANSFORM_SCALE;
    d = (double) m.d / (double) NAXUI_TRANSFORM_SCALE;
    determinant = a * d - b * c;
    if (!isfinite(determinant) || fabs(determinant) < 1e-12) return 0;
    dx = x - (double) m.tx;
    dy = y - (double) m.ty;
    if (out_x) *out_x = (d * dx - c * dy) / determinant;
    if (out_y) *out_y = (a * dy - b * dx) / determinant;
    return isfinite(dx) && isfinite(dy) &&
           (!out_x || isfinite(*out_x)) && (!out_y || isfinite(*out_y));
}

#endif
