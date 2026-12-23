#ifndef BANDSURFACERASTER_H
#define BANDSURFACERASTER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Rasterize an opaque sheet, given by a square grid of points, with a greater-than depth test
/// into an RGBA8 premultiplied-last pixel buffer.
///
/// `xyzd` holds x, y and viewer depth of each point in buffer-local pixel coordinates (0,0 is the
/// first pixel of the first row), row after row; `rgb` holds the three bytes of its colour. Both
/// are interpolated across the cells. A larger depth is nearer to the viewer. Points that are not
/// finite leave a hole.
void band_surface_raster_grid(uint8_t *pixels,
                              float *depth_buffer,
                              int width,
                              int height,
                              const float *xyzd,
                              const uint8_t *rgb,
                              int points_per_side);

/// Rasterize one convex parallelogram quad with bilinearly interpolated depth
/// and source-over premultiplied alpha blending. Corners are ordered (0,0),
/// (1,0), (1,1), (0,1) so p1 = p0 + U and p3 = p0 + V. `depth_write` mirrors
/// the Swift z-buffer rule: translucent planes test depth but do not write it.
void band_surface_raster_quad_blended(uint8_t *pixels,
                                      float *depth_buffer,
                                      int width,
                                      int height,
                                      const float *xyzd,
                                      float sr,
                                      float sg,
                                      float sb,
                                      float sa,
                                      int depth_write);

#ifdef __cplusplus
}
#endif

#endif /* BANDSURFACERASTER_H */
