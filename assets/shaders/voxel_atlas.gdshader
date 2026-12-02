shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2DArray tiles : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normals : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray roughness_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float material_class[16];
uniform float tile_scale[16];
uniform bool use_normal_maps = true;
uniform float normal_strength : hint_range(0.0, 2.0) = 1.0;
uniform float flat_start = 60.0;
uniform float flat_end = 150.0;
uniform float ao_strength : hint_range(0.0, 1.0) = 0.72;

varying flat float v_layer;
varying float v_dist;
varying vec3 v_world_normal;
varying vec3 v_world_pos;

void vertex() {
	v_layer = round(UV2.x + UV2.y * 4.0);
	v_dist = length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

mat3 cotangent_frame(vec3 N, vec3 p, vec2 uv) {
	vec3 dp1 = dFdx(p);
	vec3 dp2 = dFdy(p);
	vec2 duv1 = dFdx(uv);
	vec2 duv2 = dFdy(uv);
	vec3 dp2perp = cross(dp2, N);
	vec3 dp1perp = cross(N, dp1);
	vec3 T = dp2perp * duv1.x + dp1perp * duv2.x;
	vec3 B = dp2perp * duv1.y + dp1perp * duv2.y;
	float invmax = inversesqrt(max(dot(T, T), dot(B, B)));
	return mat3(T * invmax, B * invmax, N);
}

float hash31(vec3 p) {
	return fract(sin(dot(p, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
}

void fragment() {
	int layer_i = clamp(int(v_layer + 0.5), 0, 15);
	float bias = smoothstep(flat_start, flat_end, v_dist) * 2.0;
	vec2 uv_world = UV * tile_scale[layer_i];
	vec3 c = texture(tiles, vec3(uv_world, v_layer), bias).rgb;

	int cls = int(material_class[layer_i] + 0.5);
	bool is_sandstone = (cls == 1);
	bool is_concrete = (cls == 2);
	bool is_glass = (cls == 3);

	float hemi = mix(0.88, 1.03, clamp(v_world_normal.y * 0.5 + 0.5, 0.0, 1.0));
	float ao = mix(1.0, pow(clamp(COLOR.r, 0.0, 1.0), 1.25), ao_strength);

	if (is_glass) {
		// Architectural Tinted Window Glass: smooth sky-reflecting panes with crisp mullion frame at 1.0m intervals
		float mullion_x = step(0.94, fract(v_world_pos.x * 1.0)) + step(0.94, fract(v_world_pos.z * 1.0));
		float mullion_y = step(0.93, fract(v_world_pos.y * 1.0));
		float frame_mask = clamp(mullion_x + mullion_y, 0.0, 1.0);
		float fresnel = pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), 3.0);
		// Neutral smoked glass: desaturate the tile, faint cool sky reflection only at grazing angles
		float g_lum = dot(c, vec3(0.299, 0.587, 0.114));
		vec3 pane = mix(vec3(g_lum), c, 0.35) * 0.9;
		vec3 glass_col = mix(pane, vec3(0.74, 0.80, 0.84), fresnel * 0.45);
		// Exposed edges/cut faces of a pane (side normals) blend into the surrounding concrete tone
		float edge_face = 1.0 - smoothstep(0.35, 0.75, abs(v_world_normal.y));
		glass_col = mix(glass_col, vec3(0.50, 0.51, 0.50), edge_face * 0.7);
		ALBEDO = mix(glass_col, vec3(0.20, 0.21, 0.22), frame_mask) * ao;
		METALLIC = mix(0.45, 0.75, frame_mask);
		ROUGHNESS = mix(0.06, 0.42, frame_mask);
		SPECULAR = 0.95;
	} else if (is_sandstone) {
		// Realistic Continuous Dressed Desert Sandstone Masonry (multi-meter strata + 0.5m ashlar courses, NO noisy blotches!)
		float strata_wave = sin(v_world_pos.y * 3.4 + sin(v_world_pos.x * 0.45 + v_world_pos.z * 0.45) * 1.6) * 0.032;
		float course_y = fract(v_world_pos.y * 2.0); // 0.50m tall dressed sandstone courses
		float stagger = floor(v_world_pos.y * 2.0) * 0.5;
		float horiz_coord = (abs(v_world_normal.x) > 0.5 ? v_world_pos.z : v_world_pos.x) * 0.85 + stagger;
		float course_x = fract(horiz_coord);
		float mortar_line = (1.0 - smoothstep(0.0, 0.035, course_y)) + (1.0 - smoothstep(0.0, 0.025, course_x)) * step(abs(v_world_normal.y), 0.5);
		mortar_line = clamp(mortar_line, 0.0, 1.0);

		float block_id = hash31(vec3(floor(horiz_coord), floor(v_world_pos.y * 2.0), 1.0));
		float block_tone = 0.965 + 0.07 * block_id + strata_wave;
		vec3 sandstone_albedo = c * block_tone * mix(1.0, 0.87, mortar_line * 0.65);

		if (use_normal_maps) {
			vec3 n = texture(normals, vec3(uv_world, v_layer), bias).xyz * 2.0 - 1.0;
			n.xy *= normal_strength;
			NORMAL = normalize(cotangent_frame(NORMAL, VERTEX, uv_world) * normalize(n));
			ROUGHNESS = texture(roughness_tex, vec3(uv_world, v_layer), bias).r;
		} else {
			float bump_fade = 1.0 - smoothstep(14.0, 36.0, v_dist);
			if (bump_fade > 0.01) {
				float lum = dot(sandstone_albedo, vec3(0.299, 0.587, 0.114));
				NORMAL = normalize(NORMAL + vec3(-dFdx(lum), -dFdy(lum), 0.0) * 12.0 * bump_fade);
			}
			ROUGHNESS = 0.88;
		}
		ALBEDO = sandstone_albedo * hemi * ao;
		METALLIC = 0.0;
		SPECULAR = 0.16;
	} else if (is_concrete) {
		// Realistic Poured Architectural Concrete (1.5m formwork joints + subtle aggregate matte finish)
		float form_x = 1.0 - smoothstep(0.0, 0.02, fract((v_world_pos.x + v_world_pos.z) * 0.666));
		float form_y = 1.0 - smoothstep(0.0, 0.02, fract(v_world_pos.y * 1.0));
		float seam = clamp(form_x + form_y, 0.0, 1.0) * 0.08;
		float panel_tone = 0.97 + 0.06 * hash31(floor(v_world_pos * 0.666));
		ALBEDO = c * (panel_tone - seam) * hemi * ao;
		METALLIC = 0.02;
		if (use_normal_maps) {
			vec3 n = texture(normals, vec3(uv_world, v_layer), bias).xyz * 2.0 - 1.0;
			n.xy *= normal_strength;
			NORMAL = normalize(cotangent_frame(NORMAL, VERTEX, uv_world) * normalize(n));
			ROUGHNESS = texture(roughness_tex, vec3(uv_world, v_layer), bias).r;
		} else {
			ROUGHNESS = 0.78;
		}
		SPECULAR = 0.24;
	} else {
		// Natural Weathered Desert Wood (stairs, pergolas, roof decks)
		float plank_tone = 0.96 + 0.08 * hash31(floor(v_world_pos * vec3(1.0, 4.0, 1.0)));
		if (use_normal_maps) {
			vec3 n = texture(normals, vec3(uv_world, v_layer), bias).xyz * 2.0 - 1.0;
			n.xy *= normal_strength;
			NORMAL = normalize(cotangent_frame(NORMAL, VERTEX, uv_world) * normalize(n));
			ROUGHNESS = texture(roughness_tex, vec3(uv_world, v_layer), bias).r;
		} else {
			float lum = dot(c, vec3(0.299, 0.587, 0.114));
			float bump_fade = 1.0 - smoothstep(10.0, 26.0, v_dist);
			if (bump_fade > 0.01) {
				NORMAL = normalize(NORMAL + vec3(-dFdx(lum), -dFdy(lum), 0.0) * 10.0 * bump_fade);
			}
			ROUGHNESS = 0.80;
		}
		ALBEDO = c * plank_tone * hemi * ao;
		METALLIC = 0.0;
		SPECULAR = 0.20;
	}
}
