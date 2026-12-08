// Drifting specks of marine snow. Opaque (cut out with discard) so they are
// drawn before the water volume and fade into the distance with everything else.
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;

uniform vec4 color : source_color = vec4(0.85, 0.95, 1.0, 1.0);
uniform float surface_y = 0.0;
uniform float brightness = 1.2;

varying float world_y;

void vertex() {
	world_y = MODEL_MATRIX[3].y;
	// Billboard that keeps the particle's scale.
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	MODELVIEW_MATRIX = MODELVIEW_MATRIX * mat4(
			vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
}

void fragment() {
	if (world_y > surface_y || length(UV - 0.5) > 0.5) {
		discard;
	}
	ALBEDO = color.rgb * brightness * COLOR.rgb;
}
