shader_type spatial;
// Same card, drawn with transparency: used only while a card fades (dissolve, taking a trick, reduced motion).
render_mode unshaded, cull_disabled, depth_draw_always;
uniform float alpha = 1.0;

// mode 0 = face, 1 = back, 2 = edge
uniform int mode = 0;
uniform sampler2D tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 edge_color : source_color = vec4(0.91, 0.85, 0.7, 1.0);
uniform vec2 half_size = vec2(0.65, 0.95);
uniform float bend_y = 0.0;      // curl along the long axis (positive: centre rises)
uniform float bend_x = 0.0;
uniform float twist = 0.0;       // sideways flutter while flying
uniform vec3 light_dir = vec3(-0.35, 0.8, 0.5);
uniform vec3 light_col : source_color = vec3(1.0, 0.93, 0.8);
uniform vec3 ambient_col : source_color = vec3(0.62, 0.6, 0.62);
uniform float dim = 0.0;         // 0..1 illegal card
uniform float glow = 0.0;        // 0..1 selection rim
uniform vec3 glow_col : source_color = vec3(0.95, 0.75, 0.3);
uniform float foil = 0.0;        // gilt finish on jack and nine
uniform float sheen = 0.55;
uniform float reveal_flash = 0.0;
uniform float wave = 0.0;        // 0..1 theme-switch turn: squashes the card to edge-on and back
uniform float back_gain = 0.0;
uniform vec4 back_edge : source_color = vec4(0.91, 0.85, 0.7, 1.0);   // pale card border round the back picture (theme palette "edge")
uniform vec2 back_border = vec2(0.034, 0.0235);                      // border width in uv: about 0.045 card units on each side

varying vec3 v_nrm_world;
varying vec3 v_view_dir;

void vertex() {
	VERTEX.x *= max(abs(cos(wave * 3.14159265)), 0.015);
	vec2 n = VERTEX.xy / half_size;
	float dz = bend_y * (1.0 - n.y * n.y) + bend_x * (1.0 - n.x * n.x) + twist * n.x * n.y;
	VERTEX.z += dz;
	float dzdx = -2.0 * bend_x * n.x / half_size.x + twist * n.y / half_size.x;
	float dzdy = -2.0 * bend_y * n.y / half_size.y + twist * n.x / half_size.y;
	vec3 nn = normalize(vec3(-dzdx, -dzdy, 1.0));
	if (mode == 1) nn = -nn;
	if (mode == 2) nn = NORMAL;
	v_nrm_world = normalize((MODEL_MATRIX * vec4(nn, 0.0)).xyz);
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_view_dir = normalize((INV_VIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz - wpos);
}

void fragment() {
	vec3 base;
	vec2 uv = UV;
	if (mode == 2) {
		base = edge_color.rgb * 0.92;
	} else {
		base = texture(tex, uv).rgb;
		if (mode == 1) {
			vec2 dd = min(uv, vec2(1.0) - uv);
			float edge = step(dd.x, back_border.x) + step(dd.y, back_border.y);
			base = mix(base, back_edge.rgb, clamp(edge, 0.0, 1.0));
		}
	}
	vec3 N = normalize(v_nrm_world);
	vec3 L = normalize(light_dir);
	float ndl = dot(N, L) * 0.5 + 0.5;
	vec3 lit = base * (ambient_col * 0.55 + light_col * ndl * 0.62);
	if (mode == 2) lit = base * (0.74 + 0.26 * ndl);
	// moving sheen: soft specular band that slides across the card as it tilts
	vec3 H = normalize(L + normalize(v_view_dir));
	float spec = pow(max(dot(N, H), 0.0), 38.0);
	float band = pow(max(dot(N, H), 0.0), 7.0);
	vec3 col = lit + light_col * (spec * 0.28 * sheen + band * 0.05 * sheen);
	if (foil > 0.0 && mode != 2) {
		float lum = dot(base, vec3(0.3, 0.55, 0.15));
		float gilded = smoothstep(0.18, 0.38, base.g - base.b) * smoothstep(0.35, 0.65, base.r) * (1.0 - smoothstep(0.84, 0.95, lum));
		float sweep = 0.5 + 0.5 * sin((uv.x * 1.3 + uv.y * 2.1) * 9.0 + N.x * 14.0 + N.y * 9.0 + TIME * 0.6);
		float glint = pow(sweep, 6.0);
		col += vec3(1.0, 0.82, 0.4) * glint * gilded * 0.55 * foil;
		col += vec3(1.0, 0.8, 0.45) * pow(max(dot(N, H), 0.0), 16.0) * gilded * 0.4 * foil;
	}
	if (mode == 1) {
		col = (col - 0.5) * (1.0 + back_gain) + 0.5;
		col *= 1.0 + back_gain * 0.25;
	}
	col = mix(col, vec3(dot(col, vec3(0.3, 0.55, 0.15))) * 0.8, dim * 0.4);
	col *= 1.0 - dim * 0.18;
	if (glow > 0.0 && mode != 2) {
		float e = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
		col += glow_col * smoothstep(0.045, 0.0, e) * glow * 0.9;
	}
	col += vec3(1.0, 0.85, 0.55) * reveal_flash;
	ALBEDO = col;
	ALPHA = alpha;
}
