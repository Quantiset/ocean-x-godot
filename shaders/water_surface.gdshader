// The sea surface seen from above: clear when looking straight down, mirror-like
// at grazing angles, with sun glints on moving waves. From below it is culled;
// water_volume.gdshader draws the underside instead.
shader_type spatial;
render_mode blend_mix, cull_back, depth_draw_never, specular_schlick_ggx, shadows_disabled;

#include "res://shaders/ocean_common.gdshaderinc"

uniform vec3 water_color : source_color = vec3(0.01, 0.08, 0.13);
uniform float wave_scale = 0.9;
uniform float wave_speed = 0.6;
uniform float wave_strength = 0.07;
uniform float min_alpha = 0.1;
uniform float max_alpha = 0.92;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 slope = ocean_wave_slope(world_pos.xz, TIME * wave_speed, wave_scale);
	// Flatten the waves where they would be smaller than a pixel.
	float footprint = length(fwidth(world_pos.xz)) * wave_scale * 6.0;
	slope *= wave_strength * (1.0 - smoothstep(0.3, 1.0, footprint));
	vec3 n = normalize(vec3(-slope.x, 1.0, -slope.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
	vec3 v = normalize(CAMERA_POSITION_WORLD - world_pos);
	float fresnel = pow(1.0 - clamp(dot(n, v), 0.0, 1.0), 5.0);
	ALBEDO = water_color;
	ROUGHNESS = 0.06;
	METALLIC = 0.0;
	SPECULAR = 0.6;
	ALPHA = mix(min_alpha, max_alpha, fresnel);
}
