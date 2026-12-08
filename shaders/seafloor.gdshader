// Seafloor: the terrain's depth colours, with sunlight that weakens and turns
// blue with depth, plus animated caustics in the shallows.
// Applied as material_override on BathymetryTerrain by OceanFX, so the
// terrain script and its own material stay unchanged.
shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

#include "res://shaders/ocean_common.gdshaderinc"

uniform float surface_y = 0.0;
uniform vec3 sun_dir = vec3(0.35, 0.87, 0.35);
uniform vec3 sun_color : source_color = vec3(1.0, 0.96, 0.88);

// Light lost on the way down to the floor (per world unit of depth).
uniform vec3 absorption = vec3(0.075, 0.028, 0.014);
uniform float depth_darkening = 0.3;  // 0 = keep the data colours as they are

uniform float caustic_strength = 0.9;  // 0 turns caustics off
uniform float caustic_scale = 3.5;     // cells per world unit
uniform float caustic_depth = 4.0;     // world units over which caustics fade
uniform float caustic_speed = 0.7;

varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 base = ocean_srgb_to_linear(COLOR.rgb);
	float depth = max(surface_y - world_pos.y, 0.0);
	vec3 light_t = exp(-absorption * depth * depth_darkening);
	ALBEDO = base * light_t;
	ROUGHNESS = 0.9;
	SPECULAR = 0.3;

	if (caustic_strength > 0.0 && world_pos.y < surface_y) {
		vec2 q = world_pos.xz + sun_dir.xz / max(sun_dir.y, 0.15) * depth;
		vec2 uv = q * caustic_scale;
		// Fade out where a caustic cell is only a few pixels wide, so the far
		// view doesn't shimmer.
		float footprint = length(fwidth(uv));
		float fade = 1.0 - smoothstep(0.06, 0.3, footprint);
		if (fade > 0.0) {
			float ndl = max(dot(normalize(world_normal), sun_dir), 0.0);
			float k = ocean_caustics(uv, TIME * caustic_speed) * exp(-depth / caustic_depth) * fade;
			EMISSION = base * sun_color * light_t * k * ndl * caustic_strength;
		}
	}
}
