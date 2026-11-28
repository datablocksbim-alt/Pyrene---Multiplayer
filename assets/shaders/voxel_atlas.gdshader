shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2DArray tiles : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float flat_start = 45.0;
uniform float flat_end = 110.0;
uniform float ao_strength : hint_range(0.0, 1.0) = 0.78;
uniform float fade_start = 22.0;
uniform float fade_end = 26.0;

varying flat float v_layer;
varying float v_dist;
varying vec3 v_world_normal;
varying vec3 v_world_pos;

void vertex() {
	v_layer = round(UV2.x + UV2.y * 4.0);
	v_dist = length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	v_world_normal = normalize((MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float bayer4(vec2 p) {
	ivec2 i = ivec2(mod(p, 4.0));
	const float M[16] = float[16](
		0.0, 8.0, 2.0, 10.0,
		12.0, 4.0, 14.0, 6.0,
		3.0, 11.0, 1.0, 9.0,
		15.0, 7.0, 13.0, 5.0
	);
	return (M[i.y * 4 + i.x] + 0.5) / 16.0;
}

void fragment() {
	float keep = 1.0 - smoothstep(fade_start, fade_end, v_dist);
	if (keep < bayer4(FRAGCOORD.xy)) discard;
	float bias = smoothstep(flat_start, flat_end, v_dist) * 2.5;
	vec3 c = texture(tiles, vec3(UV, v_layer), bias).rgb;
	float is_foliage = step(c.r * 1.15, c.g) * step(c.b * 1.15, c.g);
	float lum = dot(c, vec3(0.299, 0.587, 0.114));

	// Balanced per-face hemisphere shading (+Y brightest, ±Z medium, ±X slightly cooler, -Y shaded)
	float hemi = mix(0.84, 1.04, clamp(v_world_normal.y * 0.5 + 0.5, 0.0, 1.0)) * (1.0 - 0.06 * abs(v_world_normal.x));
	// Smooth non-linear voxel corner ambient occlusion
	float ao = mix(1.0, pow(clamp(COLOR.r, 0.0, 1.0), 1.32), ao_strength);

	// Subtle macro-scale surface variation to break up large-wall/sidewalk repetition
	float macro_var = 0.94 + 0.12 * fract(sin(dot(floor(v_world_pos * 0.5), vec3(12.9898, 78.233, 37.719))) * 43758.5453);

	// Seamless connectivity: no per-voxel bevel border
	float bevel = 0.0;

	// Procedural bump/normal perturbation from texture luminance for realistic 3D surface relief
	float bump_fade = 1.0 - smoothstep(10.0, 24.0, v_dist);
	if (bump_fade > 0.01) {
		float h_dx = dFdx(lum);
		float h_dy = dFdy(lum);
		vec3 bump_n = normalize(NORMAL + vec3(-h_dx, -h_dy, 0.0) * 18.0 * bump_fade);
		NORMAL = bump_n;
	}

	ALBEDO = c * hemi * ao * macro_var * (1.0 + bevel * 0.10);
	// Material-aware PBR roughness & specular: matte foliage/grass vs. plain concrete
	float base_rough = mix(clamp(0.76 - lum * 0.30, 0.38, 0.82), 0.92, is_foliage);
	ROUGHNESS = clamp(base_rough - bevel * 0.14, 0.25, 0.95);
	SPECULAR = mix(clamp(0.32 + lum * 0.28, 0.22, 0.58), 0.12, is_foliage);
}
