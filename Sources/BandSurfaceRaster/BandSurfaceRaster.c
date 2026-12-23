#include "BandSurfaceRaster.h"

#include <limits.h>
#include <math.h>
#include <stddef.h>

static uint8_t bs_byte(float value) {
    if (!isfinite(value) || value <= 0.0f) return 0;
    if (value >= 1.0f) return 255;
    return (uint8_t)(value * 255.0f + 0.5f);
}

static float bs_min3(float a, float b, float c) { return fminf(a, fminf(b, c)); }
static float bs_max3(float a, float b, float c) { return fmaxf(a, fmaxf(b, c)); }
static int bs_finite3(float a, float b, float c) {
    return isfinite(a) && isfinite(b) && isfinite(c);
}

/// Convert a 1D screen-space span [lo, hi] to the inclusive integer pixel range
/// used by the legacy Swift rasterizer:
///   min = clamp(floor(lo), 0, limit-1)
///   max = clamp(ceil(hi),  0, limit-1)
/// without ever casting a non-finite or out-of-range float to int (UB).
/// Returns 0 when the span misses the buffer or is non-finite.
static int bs_pixel_bounds(float lo, float hi, int limit, int *out_lo, int *out_hi) {
    if (!isfinite(lo) || !isfinite(hi) || limit <= 0) return 0;
    // Entire span right of the buffer, or entirely left of the first pixel
    // centre (ceil(hi) <= -1, matching the old min(width-1, ceil(hi))).
    if (lo >= (float)limit || hi <= -1.0f) return 0;
    int lo_i = (lo <= 0.0f) ? 0 : (int)floorf(lo);
    int hi_i = (hi >= (float)(limit - 1)) ? (limit - 1) : (int)ceilf(hi);
    if (lo_i > hi_i) return 0;
    *out_lo = lo_i;
    *out_hi = hi_i;
    return 1;
}

static int bs_buffer_size_ok(int width, int height) {
    // Pixel indexing below uses int products. AppKit never gets close to this,
    // but keep the C API fail-closed even for adversarial direct callers.
    return width > 0 && height > 0 &&
           (double)width * (double)height <= (double)INT_MAX;
}

/// Fill one triangle. `a`, `b` and `c` hold x, y and viewer depth, `ca`, `cb` and `cc` the colours
/// at these corners; both run evenly across the triangle.
static void bs_fill_triangle(uint8_t *pixels, float *depth_buffer, int width, int height,
                             const float *a, const float *b, const float *c,
                             const uint8_t *ca, const uint8_t *cb, const uint8_t *cc) {
    if (!bs_finite3(a[0], a[1], a[2]) || !bs_finite3(b[0], b[1], b[2]) ||
        !bs_finite3(c[0], c[1], c[2])) {
        return;
    }
    int min_x, max_x, min_y, max_y;
    if (!bs_pixel_bounds(bs_min3(a[0], b[0], c[0]), bs_max3(a[0], b[0], c[0]), width, &min_x, &max_x) ||
        !bs_pixel_bounds(bs_min3(a[1], b[1], c[1]), bs_max3(a[1], b[1], c[1]), height, &min_y, &max_y)) {
        return;
    }

    const float v0x = b[0] - a[0], v0y = b[1] - a[1];
    const float v1x = c[0] - a[0], v1y = c[1] - a[1];
    const float d00 = v0x * v0x + v0y * v0y;
    const float d01 = v0x * v1x + v0y * v1y;
    const float d11 = v1x * v1x + v1y * v1y;
    const float denom = d00 * d11 - d01 * d01;
    if (!isfinite(denom) || denom == 0.0f) return;
    const float inv_denom = 1.0f / denom;

    // Weights of `b` and `c` change by the same amount from pixel to pixel.
    const float dvdx = (d11 * v0x - d01 * v1x) * inv_denom;
    const float dwdx = (d00 * v1x - d01 * v0x) * inv_denom;
    const float depth_b = b[2] - a[2], depth_c = c[2] - a[2];
    float rgb_a[3], rgb_b[3], rgb_c[3];
    for (int k = 0; k < 3; ++k) {
        rgb_a[k] = (float)ca[k] + 0.5f;
        rgb_b[k] = (float)cb[k] - (float)ca[k];
        rgb_c[k] = (float)cc[k] - (float)ca[k];
    }

    // The tolerance closes the seams between neighbours, which rounding would open.
    const float tolerance = 1.0e-5f;
    for (int y = min_y; y <= max_y; ++y) {
        const float qx = (float)min_x - a[0], qy = (float)y - a[1];
        const float d20 = qx * v0x + qy * v0y;
        const float d21 = qx * v1x + qy * v1y;
        float v = (d11 * d20 - d01 * d21) * inv_denom;
        float w = (d00 * d21 - d01 * d20) * inv_denom;
        const int row = y * width;
        for (int x = min_x; x <= max_x; ++x, v += dvdx, w += dwdx) {
            // A NaN fails every one of these comparisons.
            if (!(v >= -tolerance && w >= -tolerance && v + w <= 1.0f + tolerance)) continue;
            const float depth = a[2] + v * depth_b + w * depth_c;
            if (!(depth > depth_buffer[row + x])) continue;
            depth_buffer[row + x] = depth;
            uint8_t *pixel = pixels + (size_t)(row + x) * 4;
            for (int k = 0; k < 3; ++k) {
                const float value = rgb_a[k] + v * rgb_b[k] + w * rgb_c[k];
                pixel[k] = value <= 0.0f ? 0 : (value >= 255.0f ? 255 : (uint8_t)value);
            }
            pixel[3] = 255;
        }
    }
}

void band_surface_raster_grid(uint8_t *pixels, float *depth_buffer, int width, int height,
                              const float *xyzd, const uint8_t *rgb, int points_per_side) {
    if (pixels == NULL || depth_buffer == NULL || xyzd == NULL || rgb == NULL ||
        !bs_buffer_size_ok(width, height) || points_per_side < 2 || points_per_side > 4096) {
        return;
    }
    const int n = points_per_side;
    for (int t = 0; t + 1 < n; ++t) {
        for (int s = 0; s + 1 < n; ++s) {
            const size_t p00 = (size_t)(t * n + s) * 3, p10 = p00 + 3;
            const size_t p01 = p00 + (size_t)n * 3, p11 = p01 + 3;
            bs_fill_triangle(pixels, depth_buffer, width, height, xyzd + p00, xyzd + p10, xyzd + p11,
                             rgb + p00, rgb + p10, rgb + p11);
            bs_fill_triangle(pixels, depth_buffer, width, height, xyzd + p00, xyzd + p11, xyzd + p01,
                             rgb + p00, rgb + p11, rgb + p01);
        }
    }
}

void band_surface_raster_quad_blended(uint8_t *pixels,
                                      float *depth_buffer,
                                      int width,
                                      int height,
                                      const float *xyzd,
                                      float sr,
                                      float sg,
                                      float sb,
                                      float sa,
                                      int depth_write) {
    if (pixels == NULL || depth_buffer == NULL || xyzd == NULL ||
        !bs_buffer_size_ok(width, height)) {
        return;
    }

    const float x0 = xyzd[0], y0 = xyzd[1], d0 = xyzd[2];
    const float x1 = xyzd[3], y1 = xyzd[4], d1 = xyzd[5];
    const float x2 = xyzd[6], y2 = xyzd[7], d2 = xyzd[8];
    const float x3 = xyzd[9], y3 = xyzd[10], d3 = xyzd[11];
    if (!bs_finite3(x0, y0, d0) || !bs_finite3(x1, y1, d1) ||
        !bs_finite3(x2, y2, d2) || !bs_finite3(x3, y3, d3)) {
        return;
    }

    int min_x, max_x, min_y, max_y;
    if (!bs_pixel_bounds(bs_min3(bs_min3(x0, x1, x2), x3, x3),
                         bs_max3(bs_max3(x0, x1, x2), x3, x3),
                         width, &min_x, &max_x) ||
        !bs_pixel_bounds(bs_min3(bs_min3(y0, y1, y2), y3, y3),
                         bs_max3(bs_max3(y0, y1, y2), y3, y3),
                         height, &min_y, &max_y)) {
        return;
    }

    const float ux = x1 - x0, uy = y1 - y0;
    const float vx = x3 - x0, vy = y3 - y0;
    const float denom = ux * vy - uy * vx;
    if (!isfinite(denom) || fabsf(denom) <= 1.0e-6f) return;

    const float inv_denom = 1.0f / denom;
    const float pr = sr * sa, pg = sg * sa, pb = sb * sa;

    for (int y = min_y; y <= max_y; ++y) {
        int row = y * width;
        for (int x = min_x; x <= max_x; ++x) {
            const float qx = (float)x - x0;
            const float qy = (float)y - y0;
            const float st = (qx * vy - qy * vx) * inv_denom;
            const float tt = (ux * qy - uy * qx) * inv_denom;
            if (!isfinite(st) || !isfinite(tt) ||
                st < 0.0f || tt < 0.0f || st > 1.0f || tt > 1.0f) {
                continue;
            }
            const float w00 = (1.0f - st) * (1.0f - tt);
            const float w10 = st * (1.0f - tt);
            const float w11 = st * tt;
            const float w01 = (1.0f - st) * tt;
            const float depth = w00 * d0 + w10 * d1 + w11 * d2 + w01 * d3;
            if (!isfinite(depth)) continue;
            int i = row + x;
            if (depth <= depth_buffer[i]) continue;

            int o = i * 4;
            const float dr = (float)pixels[o] / 255.0f;
            const float dg = (float)pixels[o + 1] / 255.0f;
            const float db = (float)pixels[o + 2] / 255.0f;
            const float da = (float)pixels[o + 3] / 255.0f;
            const float oa = sa + da * (1.0f - sa);
            const float or = pr + dr * (1.0f - sa);
            const float og = pg + dg * (1.0f - sa);
            const float ob = pb + db * (1.0f - sa);
            pixels[o] = bs_byte(or);
            pixels[o + 1] = bs_byte(og);
            pixels[o + 2] = bs_byte(ob);
            pixels[o + 3] = bs_byte(oa);
            if (depth_write) depth_buffer[i] = depth;
        }
    }
}
