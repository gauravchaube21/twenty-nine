shader_type canvas_item;
render_mode blend_add;
uniform float amount = 0.55;
uniform vec3 tint : source_color = vec3(0.55, 0.7, 0.9);
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float layer(vec2 uv, float cols, float speed, float len, float t, float seed) {
	// the pattern falls: UV.y grows downwards, so time must be taken away from it (with + the streaks climbed)
	vec2 g = vec2(uv.x * cols, uv.y * 3.0 - t * speed);
	float col = floor(g.x);
	float gy = g.y + hash(vec2(col, seed)) * 5.0;      // every column has its own offset
	vec2 id = vec2(col, floor(gy));                    // one streak per cell: the cell is the shifted one, so a streak is never cut
	float y = fract(gy);                               // 0 at the top of a cell, growing downwards
	float xoff = hash(id + seed) * 0.8 + 0.1;
	float fx = fract(g.x);
	// the bright head is the lower end of the streak (y = len), the tail fades out upwards
	float streak = smoothstep(0.05, 0.0, abs(fx - xoff)) * smoothstep(len, 0.0, len - y) * step(y, len);
	return streak * step(0.55, hash(id * 1.3 + seed));
}
void fragment() {
	float t = TIME;
	vec2 uv = UV;
	uv.x += uv.y * 0.06;
	float r = layer(uv, 120.0, 4.2, 0.28, t, 1.0) * 0.55
		+ layer(uv, 70.0, 3.2, 0.34, t, 2.0) * 0.8
		+ layer(uv, 38.0, 2.4, 0.42, t, 3.0) * 0.5;
	// rain is only really visible in the open part of the veranda, not on the table
	float open = smoothstep(0.62, 0.38, UV.y);
	COLOR = vec4(tint * r * amount * (0.35 + open * 0.9), 1.0);
}
