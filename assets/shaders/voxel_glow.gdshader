shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never;

uniform float speed         : hint_range(0.0, 5.0) = 0.6;
uniform float glow_strength : hint_range(0.0, 5.0) = 1.4;
uniform float edge_softness : hint_range(0.0, 1.0) = 0.15;
uniform vec4  color         : source_color = vec4(0.25, 0.70, 1.0, 1.0); // Vibrant Blueish glow

void fragment() {
    vec2  uv   = UV - vec2(0.5);
    float dist = length(uv);

    float fade  = 1.0 - smoothstep(0.2, 0.8, dist);
    float edge  = 1.0 - smoothstep(0.5 - edge_softness, 0.5, dist);
    float pulse = 0.85 + 0.15 * sin(TIME * speed * 6.0);

    float final = fade * edge * glow_strength * pulse;
    ALBEDO = color.rgb * final;
    ALPHA = clamp(final, 0.0, 1.0);
}
