#include "include/CEdge264.h"
#include <string.h>

// Compile exactly one upstream translation unit, without diagnostic asserts
// in a player that accepts arbitrary media.
#ifndef NDEBUG
#define NDEBUG 1
#endif
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Winitializer-overrides"
#include "upstream/src/edge264.c"
#pragma clang diagnostic pop

int vp_mvc_pack_nv12(const Edge264Frame *frame, uint8_t *y, size_t y_stride,
                     uint8_t *uv, size_t uv_stride) {
    const size_t w = frame->fmt.width, h = frame->fmt.height;
    if (!w || !h || (w | h) & 1 || !y || !uv || !frame->fmt.is_mvc ||
        frame->fmt.chroma_format_idc != 1 || frame->fmt.bit_depth != 8 ||
        frame->fmt.stride_Y < w || frame->fmt.stride_C < w / 2 ||
        y_stride < 2 * w || uv_stride < 2 * w) return 0;
    for (int eye = 0; eye < 2; ++eye) {
        const uint8_t *const *planes = eye ? frame->samples_mvc : frame->samples;
        if (!planes[0] || !planes[1] || !planes[2]) return 0;
        for (size_t row = 0; row < h; ++row)
            memcpy(y + row * y_stride + eye * w, planes[0] + row * frame->fmt.stride_Y, w);
        for (size_t row = 0; row < h / 2; ++row) {
            uint8_t *out = uv + row * uv_stride + eye * w;
            const size_t start = row * frame->fmt.stride_C;
            for (size_t x = 0; x < w / 2; ++x) {
                out[2 * x] = planes[1][start + x];
                out[2 * x + 1] = planes[2][start + x];
            }
        }
    }
    return 1;
}
