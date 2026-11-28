// Procedural grass blades (scripts/grass_gen.gd). Colours come from the original grass texture.
//  - root -> middle -> tip gradient, per-blade dryness / brightness / tone variation
//  - a central vein and darker edges, root occlusion (dense tufts are dark inside)
//  - translucency: blades glow when the sun is behind them
//  - wind (game weather) and the player pushing through; rain darkens and wets them
shader_type spatial;
render_mode cull_disabled, diffuse_lambert, specular_schlick_ggx;

uniform vec4 root_color : source_color = vec4(0.25, 0.24, 0.12, 1.0);
uniform vec4 mid_color : source_color = vec4(0.42, 0.40, 0.2, 1.0);
uniform vec4 tip_color : source_color = vec4(0.6, 0.56, 0.32, 1.0);
uniform vec4 dry_color : source_color = vec4(0.66, 0.58, 0.38, 1.0);
uniform float dry_amount = 0.45;          // how many blades bleach towards straw
uniform float blade_height = 0.6;
uniform float translucency = 0.6;

global uniform vec4 fnv_wind;             // xy direction, z strength (weather)
global uniform float fnv_wetness;
global uniform vec3 fnv_player_pos;
global uniform vec3 fnv_ext_ambient;

varying float v_t;
varying vec3 v_rand;

void vertex() {
	v_t = UV.y;
	v_rand = COLOR.rgb;
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float wt = COLOR.a * COLOR.a;
	// wind: slow gusts rolling over the field plus a fast flutter per blade
	float gust = 0.55 + 0.35 * sin(TIME * 0.9 + dot(wpos.xz, vec2(0.11, 0.07)))
			+ 0.2 * sin(TIME * 2.1 + wpos.x * 0.5 + wpos.z * 0.37);
	float flutter = 0.15 * sin(TIME * 6.0 + v_rand.b * 40.0 + wpos.x * 3.0);
	vec3 disp = vec3(fnv_wind.x, 0.0, fnv_wind.y) * (0.06 + 0.22 * fnv_wind.z) * (gust + flutter) * wt * blade_height;
	// the player pushes the blades aside
	vec2 away = wpos.xz - fnv_player_pos.xz;
	float pd = length(away);
	float push = (1.0 - smoothstep(0.25, 1.1, pd)) * step(abs(wpos.y - fnv_player_pos.y), 2.0);
	disp += vec3(away.x, 0.0, away.y) / max(pd, 0.05) * push * 0.45 * wt * blade_height;
	disp.y -= (push * 0.5 + length(disp.xz) * 0.3) * wt * blade_height;   // bent blades get shorter
	float s2 = dot(MODEL_MATRIX[0].xyz, MODEL_MATRIX[0].xyz);
	VERTEX += (transpose(mat3(MODEL_MATRIX)) * disp) / max(s2, 1e-8);
}

void fragment() {
	float t = clamp(v_t, 0.0, 1.0);   // MSAA can extrapolate slightly below 0: sqrt() -> NaN -> bloom blobs
	float tt = sqrt(t);   // most of the blade shows the middle/tip tone; the root colour stays at the base
	vec3 c = tt < 0.5 ? mix(root_color.rgb, mid_color.rgb, tt * 2.0) : mix(mid_color.rgb, tip_color.rgb, tt * 2.0 - 1.0);
	// per blade: some dry/bleached (more towards the tip), brightness and slight tone shift
	float dry = smoothstep(1.0 - dry_amount, 1.0, v_rand.r) * (0.4 + 0.6 * t);
	c = mix(c, dry_color.rgb, dry);
	c *= v_rand.g;
	c *= mix(vec3(0.96, 1.0, 1.04), vec3(1.05, 1.0, 0.94), v_rand.b);
	// vein in the middle, darker edges
	float x = abs(UV.x * 2.0 - 1.0);
	c *= 1.0 - 0.12 * smoothstep(0.0, 0.15, x) * (1.0 - smoothstep(0.6, 1.0, x)) + 0.06 * (1.0 - smoothstep(0.0, 0.12, x));
	c *= mix(0.85, 1.0, 1.0 - x * x);
	float wet = fnv_wetness;
	ALBEDO = c * mix(1.0, 0.7, wet);
	AO = mix(0.6, 1.0, smoothstep(0.0, 0.5, t));   // dense tufts: dark near the ground
	AO_LIGHT_AFFECT = 0.35;
	EMISSION = ALBEDO * AO * fnv_ext_ambient;
	// Blades are only a few pixels wide: any highlight flickers (and bloom turns it into blobs),
	// so grass is matte (rough enough that SSR skips it too); wet grass only gets a soft sheen up close.
	float far_k = smoothstep(3.0, 25.0, length(VERTEX));
	ROUGHNESS = mix(0.9, 0.55, wet * (1.0 - far_k));
	SPECULAR = 0.08 + 0.12 * wet * (1.0 - far_k);
	// far away the blades blend into a field: light it like the ground under it (no black backsides)
	vec3 up_v = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	NORMAL = normalize(mix(FRONT_FACING ? NORMAL : -NORMAL, up_v, max(far_k, 0.35)));
	BACKLIGHT = c * translucency * (0.5 + 0.5 * t) * (1.0 - far_k * 0.7);
}
