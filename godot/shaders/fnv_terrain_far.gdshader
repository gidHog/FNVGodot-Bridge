// Distant terrain (LOD chunks built from the plugins' real LAND data, scripts/lod_manager.gd).
// Colour: the game's LOD texture for the chunk (macro), with a tiled ground detail texture fading
// in over it near the camera so close-by LOD terrain isn't blurry. Without a LOD texture the
// vertex colours (VCLR) x the base texture's average tint are used.
shader_type spatial;
render_mode diffuse_lambert, specular_schlick_ggx, cull_back;

uniform sampler2D lod_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform bool has_lod_tex = false;
uniform sampler2D detail_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_detail = false;
uniform sampler2D detail_nrm : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_detail_nrm = false;
uniform sampler2D cliff_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_cliff = false;
uniform sampler2D cliff_nrm : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_cliff_nrm = false;
uniform float detail_tiling_m = 6.5;       // world meters per detail repeat
uniform float detail_fade_start = 320.0;   // meters
uniform float detail_fade_end = 1800.0;
uniform float detail_strength = 0.9;
uniform vec3 fallback_tint : source_color = vec3(0.55, 0.47, 0.38);
uniform sampler2D lod_normal : hint_default_white, filter_linear_mipmap_anisotropic, repeat_disable;   // prebaked world-space normals
uniform bool has_lod_normal = false;
global uniform vec3 fnv_ext_ambient;
global uniform float fnv_cloudiness;
global uniform float fnv_daylight;
global uniform vec3 fnv_sun_dir;
global uniform float fnv_cloud_shadow_strength;

varying vec3 v_world;
varying vec3 v_wnrm;

float hash2_far(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float vnoise_far(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash2_far(i), hash2_far(i + vec2(1, 0)), u.x), mix(hash2_far(i + vec2(0, 1)), hash2_far(i + vec2(1, 1)), u.x), u.y);
}
float cloud_shadow_far(vec3 wpos) {
	if (fnv_daylight <= 0.02 || fnv_cloud_shadow_strength <= 0.01) return 0.0;
	float sy = max(-fnv_sun_dir.y, 0.20);
	vec2 p_cloud = wpos.xz - (fnv_sun_dir.xz / sy) * 1400.0;
	vec2 drift = vec2(1.0, 0.3) * TIME * 7.2;
	vec2 q = (p_cloud + drift) * 0.00024;
	float f = vnoise_far(q) * 0.62 + vnoise_far(q * 2.13 + vec2(4.7, 9.1)) * 0.38;
	float cover = clamp(fnv_cloudiness * 0.88, 0.15, 0.95);
	return smoothstep(1.0 - cover * 0.82, 1.0 - cover * 0.30, f) * fnv_daylight * clamp(fnv_cloud_shadow_strength, 0.0, 1.5);
}

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wnrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 base = has_lod_tex ? texture(lod_tex, UV).rgb : fallback_tint * COLOR.rgb;
	vec3 nw = has_lod_normal ? normalize(texture(lod_normal, UV).rgb * 2.0 - 1.0) : v_wnrm;
	float dist = length(v_world - CAMERA_POSITION_WORLD);
	float f = (1.0 - smoothstep(detail_fade_start, detail_fade_end, dist)) * detail_strength;
	float steep = smoothstep(0.42, 0.72, 1.0 - abs(nw.y));
	vec3 tri_w = pow(abs(nw), vec3(4.0));
	float sx = tri_w.x / max(tri_w.x + tri_w.z, 1e-4);

	if (f > 0.001) {
		// Dual-octave ground + triplanar cliff rock detail removes the 1.8 m/px chunk blur out to 1.8 km
		vec2 uv_g1 = v_world.xz / detail_tiling_m;
		vec2 uv_g2 = v_world.xz / (detail_tiling_m * 4.3);
		float mod_l = 1.0;
		if (has_detail) {
			float lg1 = dot(texture(detail_tex, uv_g1).rgb, vec3(0.3333));
			float lg2 = dot(texture(detail_tex, uv_g2).rgb, vec3(0.3333));
			mod_l = clamp(mix(lg1, lg2, 0.45) / 0.40, 0.60, 1.42);
		}
		if (has_cliff && steep > 0.01) {
			vec2 uvc_x = v_world.zy / 11.0;
			vec2 uvc_z = v_world.xy / 11.0;
			vec3 cr = mix(texture(cliff_tex, uvc_z).rgb, texture(cliff_tex, uvc_x).rgb, sx);
			float lc = clamp(dot(cr, vec3(0.3333)) / 0.36, 0.52, 1.48);
			mod_l = mix(mod_l, lc, steep);
		}
		base *= mix(1.0, mod_l, f);

		// Perturb macro world normal with ground & triplanar cliff normal maps for crisp distant ridges
		vec3 dn_world = vec3(0.0);
		if (has_detail_nrm && steep < 0.99) {
			vec3 ng = texture(detail_nrm, uv_g1).rgb * 2.0 - 1.0;
			dn_world += vec3(ng.x, 0.0, -ng.y) * (1.0 - steep) * 0.45;
		}
		if (has_cliff_nrm && steep > 0.01) {
			vec3 ncx = texture(cliff_nrm, v_world.zy / 11.0).rgb * 2.0 - 1.0;
			vec3 ncz = texture(cliff_nrm, v_world.xy / 11.0).rgb * 2.0 - 1.0;
			vec3 nc = mix(ncz, ncx, sx);
			dn_world += vec3(nc.x * (1.0 - sx), -nc.y, nc.x * sx) * steep * 0.65;
		}
		nw = normalize(nw + dn_world * f);
	}
	// Soft highlight compression on ultra-bright snow chunks so distant snowy peaks keep contour detail
	float bl = max(base.r, max(base.g, base.b));
	if (bl > 0.76) base *= (0.76 + (bl - 0.76) * 0.55) / bl;
	float cshadow = cloud_shadow_far(v_world);
	// Distant LOD chunks (>600m) sit beyond sun directional shadow range: attenuate slightly at night
	// so distant hills match shadowed foreground rocks instead of glowing under unoccluded moonlight!
	ALBEDO = base * mix(0.58, 1.0, clamp(fnv_daylight, 0.0, 1.0));
	AO = 1.0 - cshadow * 0.46;
	AO_LIGHT_AFFECT = mix(0.0, 0.86, clamp(cshadow, 0.0, 1.0));
	EMISSION = ALBEDO * fnv_ext_ambient;
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	ROUGHNESS = 0.96;
	SPECULAR = 0.06;
}
