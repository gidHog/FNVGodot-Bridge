// FNV landscape, modernised:
//  - height-based layer blending: each layer's texture brightness acts as its height, so pebbles and
//    rocks poke through sand and grass instead of cross-fading (the game blends linearly)
//  - triplanar projection on steep slopes: cliffs and embankments sample from the side instead of
//    stretching the top-down texture
//  - large-scale variation in world space against visible tiling
// Layer weights per vertex (CUSTOM0/1) as the game paints them (ATXT/VTXT).
shader_type spatial;
render_mode blend_mix, cull_back, diffuse_lambert, specular_schlick_ggx;

uniform sampler2D base_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D base_nrm : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D base_hgt : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D l0 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l1 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l2 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l3 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l4 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l5 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l6 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D l7 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n0 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n1 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n2 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n3 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n4 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n5 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n6 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D n7 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D h0 : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D h1 : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D h2 : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D h3 : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform int layer_count = 0;
uniform int layer_has_normal = 0;   // bit i: layer i has a normal map
uniform int layer_has_height = 0;   // bit i (0..3): layer i has an explicit _p height map
uniform bool has_base_normal = false;
uniform bool has_base_height = false;

uniform float blend_depth = 0.085;       // crisp height-lerp transition (stones poke through sand)
uniform float tile_m = 4.877;            // world meters per texture repeat (6 per land quad)
uniform float steep_start = 0.52;        // slope (1 - normal.y) where side projection begins
uniform float steep_end = 0.74;
uniform float macro_strength = 0.13;     // +- brightness of the large-scale variation
uniform float macro_scale_m = 55.0;
global uniform float fnv_wetness;          // rain (weather_fx): wet ground and puddles
global uniform vec3 fnv_ext_ambient;
global uniform float fnv_cloudiness;
global uniform float fnv_daylight;
global uniform vec3 fnv_sun_dir;
global uniform float fnv_cloud_shadow_strength;

varying vec4 w0;
varying vec4 w1;
varying vec3 v_wpos;
varying vec3 v_wnrm;

void vertex() {
	w0 = CUSTOM0;
	w1 = CUSTOM1;
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wnrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float hash(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
float vnoise(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

float lum(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }

float synth_height(vec3 col, vec4 nrm) {
	float slope = clamp(1.0 - nrm.b, 0.0, 0.5) * 1.4;
	return clamp(lum(col) * 0.72 + slope + nrm.a * 0.18, 0.0, 1.0);
}

float cloud_shadow_factor(vec3 wpos) {
	if (fnv_daylight <= 0.02 || fnv_cloud_shadow_strength <= 0.01) return 0.0;
	float sy = max(-fnv_sun_dir.y, 0.20);
	vec2 p_cloud = wpos.xz - (fnv_sun_dir.xz / sy) * 1400.0;
	vec2 drift = vec2(1.0, 0.3) * TIME * 7.2;
	vec2 q = (p_cloud + drift) * 0.00024;
	float f = vnoise(q) * 0.62 + vnoise(q * 2.13 + vec2(4.7, 9.1)) * 0.38;
	float cover = clamp(fnv_cloudiness * 0.88, 0.15, 0.95);
	return smoothstep(1.0 - cover * 0.82, 1.0 - cover * 0.30, f) * fnv_daylight * clamp(fnv_cloud_shadow_strength, 0.0, 1.5);
}

// height blend of a new layer over the current result + transition-seam crevice occlusion
void hblend(inout vec3 cur, inout float h_cur, inout vec4 n_cur, inout float seam_ao, vec3 col, float h_new, vec4 nrm, float a) {
	a = clamp(a, 0.0, 1.0);
	if (a <= 0.001) return;
	float hn = clamp((h_new - 0.5) * 1.35 + 0.5, 0.0, 1.0);
	float ha = h_cur + (1.0 - a);
	float hb = hn + a;
	float d = max(ha, hb) - blend_depth;
	float wa = max(ha - d, 0.0);
	float wb = max(hb - d, 0.0);
	float s = max(wa + wb, 1e-5);
	float trans = 4.0 * (wa / s) * (wb / s);
	seam_ao *= 1.0 - trans * 0.22;
	cur = (cur * wa + col * wb) / s;
	n_cur = (n_cur * wa + nrm * wb) / s;
	h_cur = (h_cur * wa + hn * wb) / s;
}

void fragment() {
	float cam_dist = length(VERTEX);
	float near_k = 1.0 - smoothstep(120.0, 350.0, cam_dist);
	float micro_k = 1.0 - smoothstep(8.0, 28.0, cam_dist);
	float steep = smoothstep(steep_start, steep_end, 1.0 - abs(v_wnrm.y));
	vec3 tri_w = pow(abs(v_wnrm), vec3(4.0));
	vec2 uvx = v_wpos.zy / tile_m;
	vec2 uvz = v_wpos.xy / tile_m;
	float sx = tri_w.x / max(tri_w.x + tri_w.z, 1e-4);
	vec4 flat_n = vec4(0.5, 0.5, 1.0, 0.0);

	// Stochastic dual-scale UV offset on open flats breaks repetitive 4.8m tiling
	float st_mask = (1.0 - steep) * (1.0 - smoothstep(35.0, 110.0, cam_dist));
	vec2 st_uv = UV * 0.37 + vec2(0.41, 0.73);

	vec3 c = texture(base_tex, UV).rgb;
	if (st_mask > 0.01) c = mix(c, texture(base_tex, st_uv).rgb, st_mask * 0.26 * vnoise(v_wpos.xz * 0.09));
	if (steep > 0.0) c = mix(c, mix(texture(base_tex, uvz).rgb, texture(base_tex, uvx).rgb, sx), steep);
	vec4 n = has_base_normal ? texture(base_nrm, UV) : flat_n;
	float h = has_base_height ? texture(base_hgt, UV).r : synth_height(c, n);
	float seam_ao = 1.0;

	vec3 lc; vec4 ln; float lh;
	if (layer_count > 0 && w0.x > 0.001) {
		lc = texture(l0, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l0, uvz).rgb, texture(l0, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 1) != 0) ? texture(n0, UV) : flat_n;
		lh = ((layer_has_height & 1) != 0) ? texture(h0, UV).r : synth_height(lc, ln);
		hblend(c, h, n, seam_ao, lc, lh, ln, w0.x);
	}
	if (layer_count > 1 && w0.y > 0.001) {
		lc = texture(l1, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l1, uvz).rgb, texture(l1, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 2) != 0) ? texture(n1, UV) : flat_n;
		lh = ((layer_has_height & 2) != 0) ? texture(h1, UV).r : synth_height(lc, ln);
		hblend(c, h, n, seam_ao, lc, lh, ln, w0.y);
	}
	if (layer_count > 2 && w0.z > 0.001) {
		lc = texture(l2, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l2, uvz).rgb, texture(l2, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 4) != 0) ? texture(n2, UV) : flat_n;
		lh = ((layer_has_height & 4) != 0) ? texture(h2, UV).r : synth_height(lc, ln);
		hblend(c, h, n, seam_ao, lc, lh, ln, w0.z);
	}
	if (layer_count > 3 && w0.w > 0.001) {
		lc = texture(l3, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l3, uvz).rgb, texture(l3, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 8) != 0) ? texture(n3, UV) : flat_n;
		lh = ((layer_has_height & 8) != 0) ? texture(h3, UV).r : synth_height(lc, ln);
		hblend(c, h, n, seam_ao, lc, lh, ln, w0.w);
	}
	if (layer_count > 4 && w1.x > 0.001) { lc = texture(l4, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l4, uvz).rgb, texture(l4, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 16) != 0) ? texture(n4, UV) : flat_n; hblend(c, h, n, seam_ao, lc, synth_height(lc, ln), ln, w1.x); }
	if (layer_count > 5 && w1.y > 0.001) { lc = texture(l5, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l5, uvz).rgb, texture(l5, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 32) != 0) ? texture(n5, UV) : flat_n; hblend(c, h, n, seam_ao, lc, synth_height(lc, ln), ln, w1.y); }
	if (layer_count > 6 && w1.z > 0.001) { lc = texture(l6, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l6, uvz).rgb, texture(l6, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 64) != 0) ? texture(n6, UV) : flat_n; hblend(c, h, n, seam_ao, lc, synth_height(lc, ln), ln, w1.z); }
	if (layer_count > 7 && w1.w > 0.001) { lc = texture(l7, UV).rgb; if (steep > 0.0) lc = mix(lc, mix(texture(l7, uvz).rgb, texture(l7, uvx).rgb, sx), steep);
		ln = ((layer_has_normal & 128) != 0) ? texture(n7, UV) : flat_n; hblend(c, h, n, seam_ao, lc, synth_height(lc, ln), ln, w1.w); }

	float m = vnoise(v_wpos.xz / macro_scale_m) * 0.65 + vnoise(v_wpos.xz / (macro_scale_m * 0.27)) * 0.35;
	c *= 1.0 + (m - 0.5) * 2.0 * macro_strength * near_k;
	if (micro_k > 0.01) {
		float grit = vnoise(v_wpos.xz * 22.0) - 0.5;
		c *= 1.0 + grit * 0.08 * micro_k;
	}
	vec3 n_gl = vec3(n.r, 1.0 - n.g, n.b);
	if (micro_k > 0.01 && has_base_normal) {
		vec3 mn = texture(base_nrm, UV * 4.5).rgb;
		mn = vec3(mn.r, 1.0 - mn.g, mn.b) * 2.0 - 1.0;
		vec3 bn = n_gl * 2.0 - 1.0;
		n_gl = normalize(vec3(bn.xy + mn.xy * (0.28 * micro_k), bn.z)) * 0.5 + 0.5;
	}

	ALBEDO = c * COLOR.rgb;
	NORMAL_MAP = mix(n_gl, vec3(0.5, 0.5, 1.0), steep * 0.65);
	NORMAL_MAP_DEPTH = 1.12;
	ROUGHNESS = mix(0.96, 0.76, n.a);
	SPECULAR = 0.10 + 0.16 * n.a;

	float cav_ao = mix(1.0, smoothstep(0.0, 0.62, h + 0.20), 0.55 * near_k) * seam_ao;
	float cshadow = cloud_shadow_factor(v_wpos);
	AO = cav_ao * (1.0 - cshadow * 0.46);
	AO_LIGHT_AFFECT = mix(0.28, 0.86, clamp(cshadow, 0.0, 1.0));

	if (fnv_wetness > 0.0) {
		float flat_ = smoothstep(0.93, 0.985, v_wnrm.y);
		float pn = vnoise(v_wpos.xz / 7.0) * 0.6 + vnoise(v_wpos.xz / 2.3) * 0.4;
		float puddle = flat_ * smoothstep(0.62 - fnv_wetness * 0.25, 0.68 - fnv_wetness * 0.25, (1.0 - pn) * 0.7 + (1.0 - h) * 0.3) * fnv_wetness;
		float wet = fnv_wetness * (1.0 - steep * 0.5);
		ALBEDO *= mix(1.0, 0.6, wet) * mix(1.0, 0.75, puddle);
		ROUGHNESS = mix(mix(ROUGHNESS, 0.25, wet), 0.02, puddle);
		SPECULAR = mix(SPECULAR, 0.5, max(wet * 0.6, puddle));
		NORMAL_MAP = mix(NORMAL_MAP, vec3(0.5, 0.5, 1.0), puddle);
	}
	EMISSION = ALBEDO * cav_ao * fnv_ext_ambient;
}
