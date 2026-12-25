shader_type canvas_item;
uniform float brightness = 1.75;
uniform float saturation = 1.05;
uniform float vignette = 0.55;
uniform vec3 glow_col : source_color = vec3(0.72, 0.4, 0.12);
uniform vec2 glow_centre = vec2(0.5, 0.66);
uniform vec2 glow_radius = vec2(0.42, 0.24);
uniform float glow_amt = 0.4;
uniform float flicker = 1.0;
void fragment() {
	vec4 c = texture(TEXTURE, UV);
	float l = dot(c.rgb, vec3(0.3, 0.55, 0.15));
	c.rgb = mix(vec3(l), c.rgb, saturation) * brightness;
	// warm lamplight pooled on the table
	vec2 d = (SCREEN_UV - glow_centre) / glow_radius;
	float g = exp(-dot(d, d) * 1.4);
	c.rgb += glow_col * g * glow_amt * flicker * (0.25 + l * 2.0);
	vec2 v = (SCREEN_UV - vec2(0.5, 0.52)) * vec2(1.0, 1.15);
	float vg = smoothstep(0.35, 0.95, length(v));
	c.rgb *= 1.0 - vg * vignette;
	COLOR = vec4(c.rgb, 1.0);
}
