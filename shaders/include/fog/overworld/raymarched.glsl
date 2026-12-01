#if !defined INCLUDE_FOG_AIR_FOG_VL
#define INCLUDE_FOG_AIR_FOG_VL

#include "/include/fog/overworld/constants.glsl"
#include "/include/lighting/cloud_shadows.glsl"
#include "/include/lighting/shadows/distortion.glsl"
#include "/include/misc/lod_mod_support.glsl"
#include "/include/sky/atmosphere.glsl"
#include "/include/utility/encoding.glsl"
#include "/include/utility/phase_functions.glsl"
#include "/include/utility/random.glsl"
#include "/include/utility/space_conversion.glsl"

vec2 air_fog_density(vec3 world_pos) {
    const vec2 mul = -rcp(air_fog_falloff_half_life);
    const vec2 add = -mul * air_fog_falloff_start;

    vec2 density = exp2(min(world_pos.y * mul + add, 0.0));

    // fade away below sea level
    density *= linear_step(air_fog_volume_bottom, SEA_LEVEL, world_pos.y);

#ifdef AIR_FOG_CLOUDY_NOISE
    const vec3 wind = 0.0003 * vec3(1.0, 0.0, 0.7);

    float noise
        = texture(noisetex, 0.001 * world_pos.xz + wind.xz * frameTimeCounter)
              .w;

    density.y *= 4.0 * sqr(noise);
#endif

    return density * (0.5 * OVERWORLD_FOG_INTENSITY);
}

mat2x3 raymarch_air_fog(
    vec3 world_start_pos,
    vec3 world_end_pos,
    bool sky,
    float skylight,
    float dither
) {
    vec3 world_dir = world_end_pos - world_start_pos;

    float length_sq = length_squared(world_dir);
    float norm = inversesqrt(length_sq);
    float ray_length = length_sq * norm;
    world_dir *= norm;

    vec3 shadow_start_pos
        = transform(shadowModelView, world_start_pos - cameraPosition);
    shadow_start_pos = project_ortho(shadowProjection, shadow_start_pos);

    vec3 shadow_dir = mat3(shadowModelView) * world_dir;
    shadow_dir = diagonal(shadowProjection).xyz * shadow_dir;

    float distance_to_lower_plane
        = (air_fog_volume_bottom - eyeAltitude) / world_dir.y;
    float distance_to_upper_plane
        = (air_fog_volume_top - eyeAltitude) / world_dir.y;
    float distance_to_volume_start, distance_to_volume_end;

    if (eyeAltitude < air_fog_volume_bottom) {
        // Below volume
        distance_to_volume_start = distance_to_lower_plane;
        distance_to_volume_end
            = world_dir.y < 0.0 ? -1.0 : distance_to_upper_plane;
    } else if (eyeAltitude < air_fog_volume_top) {
        // Inside volume
        distance_to_volume_start = 0.0;
        distance_to_volume_end = world_dir.y < 0.0
            ? distance_to_lower_plane
            : distance_to_upper_plane;
    } else {
        // Above volume
        distance_to_volume_start = distance_to_upper_plane;
        distance_to_volume_end
            = world_dir.y < 0.0 ? distance_to_upper_plane : -1.0;
    }

#ifdef LOD_MOD_ACTIVE
    float fog_end = float(lod_render_distance);
#else
    float fog_end = far;
#endif

    if (distance_to_volume_end < 0.0) {
        return mat2x3(vec3(0.0), vec3(1.0));
    }

    ray_length = sky ? distance_to_volume_end : ray_length;
    ray_length = clamp(ray_length - distance_to_volume_start, 0.0, fog_end);

    uint step_count = uint(
        float(air_fog_min_step_count) + air_fog_step_count_growth * ray_length
    );
    step_count = min(step_count, air_fog_max_step_count);

    // Photon RT: shadow-range-aware step distribution. Light shafts only
    // exist inside the shadow map, so most steps go there and a few long
    // steps cover the unshadowed fog beyond. With long view distances (LoD
    // mods) the old uniform spacing left only a handful of steps for the
    // visible light shafts; this sharpens them at no extra cost
#if defined SHADOW && !defined PROGRAM_DEFERRED0
    // shadowDistance is measured from the camera, the ray from the volume start
    float shadow_length
        = min(ray_length, max0(shadowDistance - distance_to_volume_start));
    uint far_step_count
        = ray_length - shadow_length > 1.0 ? min(4u, step_count / 4u) : 0u;
    float near_length = far_step_count > 0u ? shadow_length : ray_length;
    float far_length = ray_length - near_length;
#else
    float near_length = ray_length;
    float far_length = 0.0;
    const uint far_step_count = 0u;
#endif
    uint near_step_count = step_count - far_step_count;

    float far_step_length = far_length * rcp(float(max(far_step_count, 1u)));
    float step_length = near_length * rcp(float(near_step_count));

    vec3 world_step = world_dir * step_length;
    vec3 world_pos = world_start_pos
        + world_dir * (distance_to_volume_start + step_length * dither);

    vec3 shadow_step = shadow_dir * step_length;
    vec3 shadow_pos = shadow_start_pos
        + shadow_dir * (distance_to_volume_start + step_length * dither);

    vec3 transmittance = vec3(1.0);

    mat2x3 light_sun = mat2x3(0.0); // Rayleigh, mie
    mat2x3 light_sky = mat2x3(0.0); // Rayleigh, mie

    for (int i = 0; i < step_count;
         ++i, world_pos += world_step, shadow_pos += shadow_step) {
        if (i == int(near_step_count)) {
            // Switch to the long steps of the far segment
            float t = distance_to_volume_start + near_length
                + far_step_length * dither;
            step_length = far_step_length;
            world_pos = world_start_pos + world_dir * t;
            shadow_pos = shadow_start_pos + shadow_dir * t;
            world_step = world_dir * step_length;
            shadow_step = shadow_dir * step_length;
        }

        vec3 shadow_screen_pos = distort_shadow_space(shadow_pos) * 0.5 + 0.5;

#if defined SHADOW && !defined PROGRAM_DEFERRED0
        ivec2 shadow_texel = ivec2(
            shadow_screen_pos.xy * shadowMapResolution * MC_SHADOW_QUALITY
        );

        // Photon RT: steps outside the shadow map are fully lit, so don't
        // fetch for them. With long view distances (LoD mods) most steps of
        // a far ray lie outside the shadow map. Neighbouring rays cross the
        // edge at nearly the same step, so the branch stays coherent
        bool in_shadow_map = clamp01(shadow_screen_pos) == shadow_screen_pos;

// Colored light shafts need the shadow color buffer
#if defined AIR_FOG_COLORED_LIGHT_SHAFTS && defined SHADOW_COLOR
        vec3 shadow = vec3(1.0);

        if (in_shadow_map) {
            float depth0 = texelFetch(shadowtex0, shadow_texel, 0).x;
            float depth1 = texelFetch(shadowtex1, shadow_texel, 0).x;
            vec3 color
                = clamp01(texelFetch(shadowcolor0, shadow_texel, 0).rgb * 4.0);
            float color_weight
                = step(depth0, shadow_screen_pos.z) * step(eps, max_of(color));

            color = color * color_weight + (1.0 - color_weight);

            shadow = step(shadow_screen_pos.z, depth1) * color;
        }
#else
        float shadow = 1.0;

        if (in_shadow_map) {
            float depth1 = texelFetch(shadowtex1, shadow_texel, 0).x;
            shadow = step(shadow_screen_pos.z, depth1);
        }
#endif
#else
#define shadow 1.0
#endif

        vec2 density = air_fog_density(world_pos) * step_length;

        vec3 step_optical_depth
            = fog_params.rayleigh_scattering_coeff * density.x
            + fog_params.mie_extinction_coeff * density.y;
        vec3 step_transmittance = exp(-step_optical_depth);
        vec3 step_transmitted_fraction
            = (1.0 - step_transmittance) / max(step_optical_depth, eps);

        vec3 visible_scattering = step_transmitted_fraction * transmittance;

        light_sun[0] += visible_scattering * density.x * shadow;
        light_sun[1] += visible_scattering * density.y * shadow;
        light_sky[0] += visible_scattering * density.x;
        light_sky[1] += visible_scattering * density.y;

        transmittance *= step_transmittance;
    }

    light_sun[0] *= fog_params.rayleigh_scattering_coeff;
    light_sun[1] *= fog_params.mie_scattering_coeff;
    light_sky[0] *= fog_params.rayleigh_scattering_coeff;
    light_sky[1] *= fog_params.mie_scattering_coeff;

    if (!sky) {
        // Skylight falloff
        light_sky[0] *= max(skylight, eye_skylight);
        light_sky[1] *= max(skylight, eye_skylight);
    }

    float LoV = dot(world_dir, light_dir);
    float mie_phase = 0.7 * henyey_greenstein_phase(LoV, 0.5)
        + 0.3 * henyey_greenstein_phase(LoV, -0.2);

    /*
    // Single scattering
    vec3 scattering  = light_color * (light_sun * vec2(isotropic_phase,
    mie_phase)); scattering += ambient_color * (light_sky *
    vec2(isotropic_phase));
    /*/
    // Multiple scattering
    vec3 scattering = vec3(0.0);
    float scatter_amount = 1.0;
    float anisotropy = 1.0;

#if defined PROGRAM_DEFERRED0
    vec3 ambient_color = ambient_color_fog;
#endif

    scattering += 2.0 * light_sky * vec2(isotropic_phase) * ambient_color;

    for (int i = 0; i < 4; ++i) {
        float mie_phase = 0.7 * henyey_greenstein_phase(LoV, 0.5 * anisotropy)
            + 0.3 * henyey_greenstein_phase(LoV, -0.2 * anisotropy);

        scattering += scatter_amount
            * (light_sun * vec2(isotropic_phase, mie_phase)) * light_color
            * (1.0 - 0.9 * rainStrength);

        scatter_amount *= 0.5;
        anisotropy *= 0.7;
    }
    //*/

    scattering *= clamp01(1.0 - blindness - darknessFactor);

    // Artifically brighten fog in the early morning and evening (looks nice)
    float evening_glow
        = 0.75 * linear_step(0.05, 1.0, exp(-300.0 * sqr(sun_dir.y + 0.02)));
    scattering += scattering * evening_glow;

    return mat2x3(scattering, transmittance);
}

#endif // INCLUDE_FOG_AIR_FOG_VL
