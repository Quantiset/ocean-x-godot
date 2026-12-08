// Ray-marched water volume: light absorption (red goes first, then green),
// in-scattered light with sun shafts, and the underside of the surface
// (Snell's window) when the camera is below it.
//
// Drawn on the back faces of a box that spans the ocean, after all opaque
// geometry, so it can read the scene colour and depth and attenuate them.
// Godot's built-in volumetric fog only reaches ~64 units from the camera,
// which is too short for this 300 km x 260 km map, so this is a custom march.
shader_type spatial;
render_mode unshaded, cull_front, depth_draw_never, depth_test_disabled, shadows_disabled, fog_disabled;

#include "res://shaders/ocean_common.gdshaderinc"

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;

// The water box in world space; box_max.y is the sea surface.
uniform vec3 box_min = vec3(-450.0, -25.0, -400.0);
uniform vec3 box_max = vec3(450.0, 0.0, 400.0);

// Per world unit, per colour channel.
uniform vec3 absorption = vec3(0.075, 0.028, 0.014);
uniform float scattering = 0.012;
uniform vec3 scatter_tint : source_color = vec3(0.5, 0.85, 1.0);

uniform vec3 sun_dir = vec3(0.35, 0.87, 0.35);  // towards the sun, normalised
uniform vec3 sun_color : source_color = vec3(1.0, 0.96, 0.88);
uniform float sun_energy = 2.2;
uniform vec3 ambient_color : source_color = vec3(0.08, 0.3, 0.45);
uniform float ambient_energy = 0.5;
uniform vec3 sky_color : source_color = vec3(0.6, 0.8, 0.95);

uniform float rays_strength = 1.0;  // 0 turns the shafts off
uniform float rays_scale = 0.9;     // pattern cells per world unit at the surface
uniform float rays_depth = 4.0;     // world units over which the shafts fade out
uniform float rays_view_distance = 14.0;  // shafts fade with distance from the camera
uniform float rays_speed = 0.035;
uniform float wave_scale = 0.9;
uniform float wave_speed = 0.6;

uniform int steps : hint_range(8, 128) = 40;

float phase_hg(float mu, float g) {
	float d = 1.0 + g * g - 2.0 * g * mu;
	return (1.0 - g * g) / (d * sqrt(d));
}

// What the camera sees looking up at the surface from below.
vec3 underside(vec3 p, vec3 rd) {
	vec2 slope = ocean_wave_slope(p.xz, TIME * wave_speed, wave_scale);
	vec3 n = normalize(vec3(slope.x * 0.18, -1.0, slope.y * 0.18));
	vec3 refr = refract(rd, n, 1.333);
	vec3 water = ambient_color * ambient_energy * 0.8;
	if (dot(refr, refr) < 1e-4) {
		return water;  // total internal reflection: the surface mirrors the water
	}
	float cos_i = clamp(dot(-rd, n), 0.0, 1.0);
	float fresnel = 0.02 + 0.98 * pow(1.0 - cos_i, 5.0);
	vec3 sky = sky_color * 1.1;
	float sun = pow(max(dot(refr, sun_dir), 0.0), 600.0) * 40.0
			+ pow(max(dot(refr, sun_dir), 0.0), 30.0) * 1.5;
	vec3 through = sky + sun_color * sun_energy * sun;
	// The rim of Snell's window glows where the refracted angle grazes the horizon.
	float rim = smoothstep(0.25, 0.0, refr.y);
	return mix(through, water, clamp(fresnel + rim * 0.6, 0.0, 1.0));
}

void fragment() {
	vec3 ro = CAMERA_POSITION_WORLD;
	vec3 frag = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 rd = normalize(frag - ro);
	vec3 safe = vec3(abs(rd.x) < 1e-6 ? 1e-6 : rd.x, abs(rd.y) < 1e-6 ? 1e-6 : rd.y, abs(rd.z) < 1e-6 ? 1e-6 : rd.z);
	vec3 ta = (box_min - ro) / safe;
	vec3 tb = (box_max - ro) / safe;
	vec3 tmin = min(ta, tb);
	vec3 tmax = max(ta, tb);
	float t_in = max(max(tmin.x, tmin.y), max(tmin.z, 0.0));
	float t_out = min(min(tmax.x, tmax.y), tmax.z);

	float raw = texture(depth_tex, SCREEN_UV).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw, 1.0);
	view.xyz /= view.w;
	float t_scene = raw <= 0.0 ? 1e9 : length(view.xyz);

	bool hit_geometry = t_scene < t_out;
	float t_end = min(t_out, t_scene);
	if (t_end <= t_in) {
		discard;
	}

	vec3 ext = absorption + vec3(scattering);
	float dt = (t_end - t_in) / float(steps);
	// Interleaved gradient noise hides the banding of a short march.
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	float mu = dot(rd, sun_dir);
	float phase = 0.55 + 0.45 * min(phase_hg(mu, 0.7), 10.0);
	// Shafts read when looking toward the light, barely when looking down on them.
	float shaft_view = rays_strength * (0.2 + 3.5 * smoothstep(-0.2, 0.9, mu));
	float sin_sun = max(sun_dir.y, 0.15);
	vec2 sun_slope = sun_dir.xz / sin_sun;
	float t_ray = TIME * rays_speed;
	vec3 seg_t = exp(-ext * dt);
	vec3 scatter_gain = scatter_tint * (scattering / ext) * (vec3(1.0) - seg_t);

	vec3 transmit = vec3(1.0);
	vec3 light = vec3(0.0);
	for (int i = 0; i < steps; i++) {
		vec3 p = ro + rd * (t_in + (float(i) + jitter) * dt);
		float depth = max(box_max.y - p.y, 0.0);
		vec3 sun_t = exp(-ext * depth / sin_sun);
		float shaft = 0.0;
		if (rays_strength > 0.0) {
			float t = t_in + (float(i) + jitter) * dt;
			vec2 q = p.xz + sun_slope * depth;
			shaft = ocean_ray_pattern(q * rays_scale, t_ray) * exp(-depth / rays_depth - t / rays_view_distance);
		}
		vec3 li = sun_color * sun_energy * sun_t * (0.4 + shaft_view * shaft) * phase
				+ ambient_color * ambient_energy * exp(-ext * depth * 0.5);
		light += transmit * li * scatter_gain;
		transmit *= seg_t;
	}

	vec3 background = vec3(0.0);
	if (hit_geometry) {
		background = textureLod(screen_tex, SCREEN_UV, 0.0).rgb;
	} else {
		vec3 pe = ro + rd * t_out;
		if (rd.y > 0.0 && pe.y >= box_max.y - 1e-3) {
			background = underside(pe, rd);
		}
	}
	ALBEDO = background * transmit + light;
	ALPHA = 1.0;
}
