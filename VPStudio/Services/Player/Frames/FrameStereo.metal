#include <metal_stdlib>
using namespace metal;

// One dispatch per plane. Both chroma and luma share the same normalized
// offsets. Positive disparity puts a near subject in front of the screen.
kernel void vpEstimatedEyes(texture2d<float, access::sample> picture [[texture(0)]],
                            texture2d<float, access::sample> depth [[texture(1)]],
                            texture2d<float, access::write> eyes [[texture(2)]],
                            constant float &limit [[buffer(0)]],
                            uint2 p [[thread_position_in_grid]]) {
    if (p.x >= eyes.get_width() || p.y >= eyes.get_height()) return;
    uint width = picture.get_width();
    uint2 source = uint2(p.x % width, p.y);
    if (limit == 0) {
        eyes.write(picture.read(source), p);
        return;
    }
    constexpr sampler linearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(source) + 0.5f) / float2(width, picture.get_height());
    // Ease back to the screen at either border rather than stretching a seam.
    float sign = p.x < width ? 1.0f : -1.0f;
    float span = sign * limit * smoothstep(0.0f, 0.025f, min(uv.x, 1.0f - uv.x));
    float atPixel = depth.sample(linearEdge, uv).r;
    float2 sampleAt = uv - float2((2 * atPixel - 1) * span, 0);
    float candidate = depth.sample(linearEdge, sampleAt).r;
    // At a disocclusion the inverse lookup jumps between surfaces. Prefer
    // the background candidate there, not a streak of the foreground.
    float z = abs(candidate - atPixel) > 0.12f ? min(candidate, atPixel) : candidate;
    float2 warped = uv - float2(clamp(2 * z - 1, -1.0f, 1.0f) * span, 0);
    eyes.write(picture.sample(linearEdge, warped), p);
}
