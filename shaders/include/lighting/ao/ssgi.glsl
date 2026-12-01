#if !defined INCLUDE_LIGHTING_AO_SSGI
#define INCLUDE_LIGHTING_AO_SSGI

/*
--------------------------------------------------------------------------------

  Photon RT: screen-space ambient occlusion + one-bounce indirect lighting in a
  single pass, using a visibility bitmask per slice.

  Based on "Screen Space Indirect Lighting with Visibility Bitmask"
  (Therrien, Levesque, Gilet 2023), with these changes:

  - Sectors are spaced uniformly in sin(angle) instead of in angle. Every bit
    then carries the same cosine-weighted solid angle, so popcount / 32 is the
    cosine-weighted visibility directly. No per-sample cosine term is needed,
    which removes a source of noise and makes the AO term identical in meaning
    to GTAO's.
  - Radiance is read from last frame's lit scene (colortex5). Because that
    image already contains last frame's indirect light, bounces accumulate
    over frames for free (albedo < 1 keeps it convergent).
  - Only samples that uncover new sectors (and therefore add light) are
    reprojected into last frame; occluded/redundant samples skip it.
  - The radiance mip level grows with sample spacing, so far samples act like
    small cones. Less noise for the same sample count.
  - Fog scattering in front of the pixel is subtracted once per pixel, so fog
    glow doesn't leak into bounce light.

--------------------------------------------------------------------------------
*/

#include "/include/misc/lod_mod_support.glsl"
#include "/include/utility/fast_math.glsl"
#include "/include/utility/space_conversion.glsl"

// Map signed angles relative to the projected normal ([-pi/2, pi/2]) to
// cosine-weighted sector coordinates ([0, 1])
vec2 ssgi_sector_coord(vec2 angle) {
    return sin(clamp(angle, -half_pi, half_pi)) * 0.5 + 0.5;
}

// Bitmask covering the sector range [range.x, range.y], edges rounded to the
// nearest sector boundary
uint ssgi_sector_mask(vec2 range) {
    uint a = uint(range.x * 32.0 + 0.5);
    uint b = uint(range.y * 32.0 + 0.5);
    uint count = b > a ? b - a : 0u;
    return count == 0u ? 0u : ((0xFFFFFFFFu >> (32u - count)) << a);
}

// Returns vec2(ambient occlusion, ambient SSS)
// bent_normal: view-space bent normal
// indirect: cosine-weighted average incoming radiance from occluders (multiply
// by albedo to get outgoing diffuse radiance)
vec2 compute_ssgi(
    vec3 screen_pos,
    vec3 view_pos,
    vec3 view_normal,
    vec2 dither,
    bool is_lod,
    vec3 fog_scattering,
    out vec3 bent_normal,
    out vec3 indirect
) {
    float ao = 0.0;
    float ambient_sss = 0.0;
    float weight_sum = 0.0;
    bent_normal = vec3(0.0);
    indirect = vec3(0.0);

    // Local working space
    float view_dist = length(view_pos);
    vec3 viewer_dir = -view_pos * rcp(view_dist);
    vec3 viewer_right = normalize(cross(vec3(0.0, 1.0, 0.0), viewer_dir));
    vec3 viewer_up = cross(viewer_dir, viewer_right);

    // Shrink the radius very close up, hides screen-space artifacts
    float radius = SSGI_RADIUS
        * max(0.25 + 0.75 * smoothstep(0.0, 81.0, sqr(view_dist)), 0.5);

#ifdef LOD_MOD_ACTIVE
    if (is_lod) {
        radius *= 3.0;
    }
#endif

    float radius_sq = sqr(radius);
    float thickness = SSGI_THICKNESS * (1.0 + 0.02 * view_dist);

    const float rcp_steps = rcp(float(SSGI_STEPS));
    vec2 res = view_res * taau_render_scale;

    for (int i = 0; i < SSGI_SLICES; ++i) {
        float slice_angle = (float(i) + dither.x) * (pi / float(SSGI_SLICES));
        vec3 slice_dir = viewer_right * cos(slice_angle)
            + viewer_up * sin(slice_angle);

        // Project the normal onto the slice plane
        vec3 axis = cross(slice_dir, viewer_dir);
        vec3 projected_normal = view_normal - axis * dot(view_normal, axis);
        float len_sq = dot(projected_normal, projected_normal);
        float norm = inversesqrt(len_sq + eps);
        float cos_gamma = clamp01(dot(projected_normal, viewer_dir) * norm);
        float gamma
            = sign(dot(slice_dir, projected_normal)) * fast_acos(cos_gamma);

        // Screen-space extent of the slice
        vec2 extent = (view_to_screen_space(
                           view_pos + slice_dir * radius,
                           true,
                           is_lod
                       )
                       - screen_pos)
                          .xy;
        float extent_px = length(extent * res);
        float min_t = 1.5 * rcp(max(extent_px, 1.0));

        uint occlusion = 0u;
        vec3 slice_light = vec3(0.0);
        vec2 max_cos = vec2(-1.0);

        for (int side = 0; side < 2; ++side) {
            float s = side == 0 ? -1.0 : 1.0;

            for (int j = 0; j < SSGI_STEPS; ++j) {
                // Quadratic spacing: dense near the pixel for crisp contact AO,
                // sparse far away for long-range bounce light
                float t_lin = (float(j) + dither.y) * rcp_steps;
                float t = max(t_lin * t_lin, min_t);

                vec2 sample_uv = screen_pos.xy + s * t * extent;
                if (clamp01(sample_uv) != sample_uv) {
                    break;
                }

                float depth
                    = texelFetch(combined_depth_tex, ivec2(sample_uv * res), 0)
                          .x;
                if (depth == 1.0 || depth < hand_depth) {
                    continue;
                }

                vec3 sample_view = screen_to_view_space(
                    combined_projection_matrix_inverse,
                    vec3(sample_uv, depth),
                    true
                );

                vec3 delta_front = sample_view - view_pos;
                float dist_sq = length_squared(delta_front);
                if (dist_sq > radius_sq || dist_sq < 1e-8) {
                    continue;
                }

                vec3 delta_back = delta_front - viewer_dir * thickness;

                vec2 cos_h = vec2(
                    dot(delta_front, viewer_dir) * inversesqrt(dist_sq),
                    dot(delta_back, viewer_dir)
                        * inversesqrt(max(length_squared(delta_back), 1e-8))
                );
                cos_h = clamp(cos_h, -1.0, 1.0);
                max_cos[side] = max(max_cos[side], cos_h.x);

                // Occluded angular range of this sample (front -> back face)
                vec2 coord = ssgi_sector_coord(s * fast_acos(cos_h) - gamma);
                uint mask = ssgi_sector_mask(s > 0.0 ? coord.xy : coord.yx);
                uint new_bits = mask & ~occlusion;

                if (new_bits != 0u) {
                    // Wider footprint for sparse samples => blurrier radiance
                    float spacing_px = 2.0 * t_lin * rcp_steps * extent_px;
                    float lod = clamp(log2(spacing_px) - 1.0, 0.0, 4.0);

                    // Reproject this sample into last frame (per sample, so
                    // silhouettes don't smear when the camera moves)
                    vec2 history_uv = reproject_scene_space(
                                          view_to_scene_space(sample_view),
                                          false,
                                          false
                    )
                                          .xy;

                    vec3 radiance
                        = textureLod(colortex5, history_uv, lod).rgb;
                    radiance = max0(radiance - fog_scattering);

                    slice_light += radiance * float(bitCount(new_bits));
                }

                occlusion |= mask;
            }
        }

        float weight = len_sq * norm;
        float visibility = 1.0 - float(bitCount(occlusion)) * (1.0 / 32.0);

        ao += visibility * weight;
        indirect += slice_light * ((1.0 / 32.0) * weight);
        weight_sum += weight;

        // Bent normal + ambient SSS from the front-face horizons (as GTAO)
        vec2 max_h = fast_acos(max_cos);
        ambient_sss += max0(max_h.y - half_pi) * rcp_pi;
        max_h = gamma
            + clamp(vec2(-1.0, 1.0) * max_h - gamma, -half_pi, half_pi);
        float bent_angle = dot(max_h, vec2(0.5));
        bent_normal += viewer_dir * cos(bent_angle) + slice_dir * sin(bent_angle);
    }

    float rcp_weight_sum = rcp(max(weight_sum, eps));
    ao *= rcp_weight_sum;
    indirect *= rcp_weight_sum;

    // Multi-bounce approximation (same as Photon's GTAO). The traced bounce
    // only sees on-screen light within the radius; this keeps the ambient
    // level of corners in line with Photon instead of darkening everything
    const float surround_albedo = 0.2;
    ao /= surround_albedo * ao + (1.0 - surround_albedo);
    ambient_sss *= rcp(float(SSGI_SLICES));

    bent_normal = normalize(normalize(bent_normal) - 0.5 * viewer_dir);

    return clamp01(vec2(ao, ambient_sss));
}

#endif // INCLUDE_LIGHTING_AO_SSGI
