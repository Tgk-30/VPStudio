#pragma once
#include "../upstream/edge264.h"

// Synchronous: the decoder only lends the sample planes until the next call.
int vp_mvc_pack_nv12(const Edge264Frame *frame, uint8_t *y, size_t y_stride,
                     uint8_t *uv, size_t uv_stride);
