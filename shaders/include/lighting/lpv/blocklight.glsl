#if !defined INCLUDE_LIGHTING_LPV_BLOCKLIGHT
#define INCLUDE_LIGHTING_LPV_BLOCKLIGHT

#include "voxelization.glsl"

vec3 read_lpv_linear(vec3 pos) {
    if ((frameCounter & 1) == 0) {
        return texture(light_sampler_a, pos).rgb;
    } else {
        return texture(light_sampler_b, pos).rgb;
    }
}

float lpv_distance_fade(vec3 scene_pos) {
    float distance_fade
        = 2.0 * max_of(abs(scene_pos / vec3(voxel_volume_size)));
    distance_fade = linear_step(0.75, 1.0, distance_fade);

    return distance_fade;
}

// Photon RT: the floodfill light field has no direction of its own, but its
// gradient points towards the light. Three axis-aligned difference pairs give
// a dominant light direction per pixel, used for directional diffuse shading
// and for specular highlights from coloured lights. The result is stored here
// so the specular pass can reuse it without refetching the volume.
vec3 lpv_light_dir = vec3(0.0);
vec3 lpv_light_radiance = vec3(0.0);
float lpv_directionality = 0.0;

float lpv_luminance(vec3 sample_pos) {
    return dot(sqrt(read_lpv_linear(sample_pos)), luminance_weights_rec2020);
}

vec3 get_lpv_blocklight(
    vec3 scene_pos,
    vec3 normal,
    vec3 mc_blocklight,
    float ao
) {
    vec3 voxel_pos = scene_to_voxel_space(scene_pos);

    if (is_inside_voxel_volume(voxel_pos)) {
        // Darkness effect
        float darkness_factor
            = mix(1.0,
                  dampen(abs(cos(2.0 * frameTimeCounter))) * 0.67 + 0.2,
                  darknessFactor)
                * 0.75
            + 0.25;

#ifndef NO_NORMAL
        vec3 sample_pos
            = clamp01((voxel_pos + normal * 0.5) / vec3(voxel_volume_size));
        vec3 lpv_blocklight = sqrt(read_lpv_linear(sample_pos));

#if defined COLORED_LIGHTS_DIRECTIONAL || defined COLORED_LIGHTS_SPECULAR
        {
            // Tangent axes: central differences. Normal axis: forward
            // difference away from the surface (behind it is solid = no light)
            const vec3 texel_size = rcp(vec3(voxel_volume_size));

            vec3 abs_normal = abs(normal);
            vec3 n = abs_normal.x > abs_normal.y && abs_normal.x > abs_normal.z
                ? vec3(sign(normal.x), 0.0, 0.0)
                : abs_normal.y > abs_normal.z ? vec3(0.0, sign(normal.y), 0.0)
                                              : vec3(0.0, 0.0, sign(normal.z));
            vec3 t1 = abs(n.x) > 0.5 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
            vec3 t2 = cross(n, t1);

            float lum_c = dot(lpv_blocklight, luminance_weights_rec2020);

            float grad_t1 = lpv_luminance(sample_pos + t1 * texel_size)
                - lpv_luminance(sample_pos - t1 * texel_size);
            float grad_t2 = lpv_luminance(sample_pos + t2 * texel_size)
                - lpv_luminance(sample_pos - t2 * texel_size);
            // If the voxel in front of the face is brighter than the one past
            // it, the light is right against the face (e.g. the wall a torch
            // hangs on): the light comes from the front, not from behind the
            // surface, so only the magnitude of the normal difference counts
            float grad_n
                = abs(lpv_luminance(sample_pos + n * texel_size) - lum_c);

            vec3 grad = 0.5 * (t1 * grad_t1 + t2 * grad_t2) + n * grad_n;
            float grad_len = length(grad);

            lpv_light_dir = grad * rcp(max(grad_len, eps));
            lpv_directionality
                = clamp01(2.0 * grad_len * rcp(lum_c + 1e-3)) * step(1e-4, lum_c);
            lpv_light_radiance
                = lpv_blocklight * (1.25 * BLOCKLIGHT_I * darkness_factor);

#ifdef COLORED_LIGHTS_DIRECTIONAL
            // Energy-neutral directional shading: faces turned towards the
            // light get brighter, faces turned away darker, faces side-on to
            // it (e.g. the ground around a torch) keep the floodfill value.
            // Averaged over all orientations the brightness is unchanged
            lpv_blocklight *= 1.0
                + (COLORED_LIGHTS_DIRECTIONAL_STRENGTH * lpv_directionality)
                    * dot(normal, lpv_light_dir);
#endif
        }
#endif

        lpv_blocklight *= ao;
#else
        vec3 sample_pos = clamp01(voxel_pos / vec3(voxel_volume_size));
        vec3 lpv_blocklight = sqrt(read_lpv_linear(sample_pos));
#endif

        lpv_blocklight *= 1.25 * BLOCKLIGHT_I;

#ifdef COLORED_LIGHTS_VANILLA_LIGHTMAP_CONTRIBUTION
        float vanilla_lightmap_contribution
            = exp2(-4.0 * dot(lpv_blocklight, luminance_weights_rec2020));
#if COLORED_LIGHTS_VANILLA_LIGHTMAP_CONTRIBUTION_FALLOFF \
    == COLORED_LIGHTS_VANILLA_LIGHTMAP_CONTRIBUTION_FALLOFF_SQUARED
        lpv_blocklight
            += mix(vec3(dot(mc_blocklight, luminance_weights_rec2020)),
                   mc_blocklight,
                   0.5)
            * mc_blocklight * 0.5 * vanilla_lightmap_contribution;
#else
        lpv_blocklight += mc_blocklight * vanilla_lightmap_contribution;
#endif
#endif

        lpv_blocklight *= darkness_factor;

        float distance_fade = lpv_distance_fade(scene_pos);
        lpv_light_radiance *= 1.0 - distance_fade;

        return mix(lpv_blocklight, mc_blocklight, distance_fade);
    } else {
        return mc_blocklight;
    }
}

// Only available where the BSDF/material code is present (diffuse lighting)
#if defined COLORED_LIGHTS_SPECULAR && !defined NO_NORMAL \
    && defined INCLUDE_LIGHTING_DIFFUSE_LIGHTING
// GGX highlight from the dominant coloured light direction found by
// get_lpv_blocklight. Must be called after it for the same pixel.
vec3 get_lpv_specular(Material material, vec3 normal, vec3 world_dir) {
    if (lpv_directionality < 0.01) {
        return vec3(0.0);
    }

    vec3 v = -world_dir;
    vec3 l = lpv_light_dir;

    float NoL = dot(normal, l);
    float NoV = dot(normal, v);
    if (NoL <= 0.0 || NoV <= 0.0) {
        return vec3(0.0);
    }

    vec3 h = normalize(l + v);
    float NoH = clamp01(dot(normal, h));
    float LoH = clamp01(dot(l, h));

    vec3 fresnel;
    if (material.is_hardcoded_metal) {
        fresnel = fresnel_lazanyi_2019(LoH, material.f0, material.f82)
            * material.albedo;
    } else if (material.is_metal) {
        fresnel = fresnel_schlick(LoH, material.albedo);
    } else {
        fresnel = fresnel_dielectric(LoH, material.f0.x);
    }

    // Floodfill light is a broad source and its gradient is only smooth at
    // voxel scale, so keep the lobe wide: glints stay soft and stable
    // instead of sparkling or showing voxel edges
    float alpha = clamp(material.roughness + 0.15, 0.25, 1.0);
    float alpha_sq = alpha * alpha;

    float d = distribution_ggx(NoH * NoH, alpha_sq);
    float vis = v2_smith_ggx(max(NoL, 1e-2), max(NoV, 1e-2), alpha_sq);

    return min(NoL * d * vis, 4.0) * fresnel * lpv_light_radiance
        * (lpv_directionality * COLORED_LIGHTS_SPECULAR_I);
}
#endif

#endif // INCLUDE_LIGHTING_LPV_BLOCKLIGHT
