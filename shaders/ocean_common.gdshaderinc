// Shared noise and light-pattern helpers for the ocean effects.
// World units are kilometres (see BathymetryTerrain), so every scale below is
// artistic, not physical: real light shafts and caustics are metres wide.

float ocean_hash12(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

vec2 ocean_hash22(vec2 p) {
	return fract(sin(vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)))) * 43758.5453);
}

float ocean_value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(ocean_hash12(i), ocean_hash12(i + vec2(1.0, 0.0)), u.x),
			mix(ocean_hash12(i + vec2(0.0, 1.0)), ocean_hash12(i + vec2(1.0, 1.0)), u.x), u.y);
}

// Soft blotches of light where sunlight is focused by the waves; 0..1.
// Sampled at the point on the surface the sunbeam came through, so the
// pattern stretches into shafts along the sun direction.
float ocean_ray_pattern(vec2 q, float t) {
	float n = ocean_value_noise(q + vec2(t, 0.7 * t)) * 0.6
			+ ocean_value_noise(q * 2.3 + vec2(-1.3 * t, 0.4 * t) + 17.0) * 0.4;
	return smoothstep(0.52, 0.86, n);
}

// One layer of moving Voronoi cells; bright on the cell edges.
float ocean_caustic_layer(vec2 p, float t) {
	vec2 g = floor(p);
	vec2 f = fract(p);
	float d1 = 9.0;
	float d2 = 9.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 o = vec2(float(x), float(y));
			vec2 h = ocean_hash22(g + o);
			vec2 r = o + 0.5 + 0.38 * sin(t + 6.2831853 * h) - f;
			float d = dot(r, r);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	float edge = sqrt(d2) - sqrt(d1);
	return 1.0 - smoothstep(0.0, 0.16, edge);
}

// The bright, wobbling net that focused sunlight draws on the seafloor; 0..~1.
float ocean_caustics(vec2 p, float t) {
	// Warp the cells so the net is uneven, like real caustics.
	p += vec2(ocean_value_noise(p * 0.35 + t * 0.2), ocean_value_noise(p * 0.35 + 11.0 - t * 0.2)) * 1.2;
	float a = ocean_caustic_layer(p, t);
	float b = ocean_caustic_layer(p * 1.37 + vec2(3.1, 7.7), t * 1.21 + 1.7);
	return clamp(pow(a, 3.0) * 0.55 + pow(b, 3.0) * 0.45 + pow(a * b, 2.0) * 0.8, 0.0, 1.4);
}

// Slope of the analytic surface waves at a point (d height / dx, d height / dz).
vec2 ocean_wave_slope(vec2 p, float t, float scale) {
	vec2 slope = vec2(0.0);
	const int N = 5;
	vec2 dirs[N] = vec2[](vec2(0.8, 0.6), vec2(-0.5, 0.86), vec2(0.97, -0.24), vec2(-0.3, -0.95), vec2(0.6, -0.8));
	float freqs[N] = float[](1.0, 1.7, 2.9, 4.3, 6.1);
	for (int i = 0; i < N; i++) {
		float k = freqs[i] * scale;
		float phase = dot(dirs[i], p) * k + t * sqrt(k) * 1.6 + float(i) * 1.7;
		slope += dirs[i] * cos(phase) / freqs[i];
	}
	return slope;
}

vec3 ocean_srgb_to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}
