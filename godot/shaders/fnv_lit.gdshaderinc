// Modern (PBR) re-implementation of Fallout: New Vegas' lit material.
//
// Inputs mirror the engine's ShadowLightShader / Lighting30Shader / ParallaxShader families
// (identified with REA in FalloutNV.exe; uniform names from the SLS*.pso constant tables):
//   BaseMap (diffuse, alpha = opacity), NormalMap (alpha = specular mask), GlowMap,
//   height map (parallax), EnvironmentMask, vertex colors, EmittanceColor.
// Lighting itself is Godot's (clustered lights, shadows, SDFGI/SSIL, SSR) instead of the
// original per-pass Blinn-Phong + attenuation-map lighting.
//
// Variants define FNV_MODE_CUTOUT or FNV_MODE_BLEND before including this file.

#if defined(FNV_MODE_ADD)
render_mode blend_add, depth_draw_never, cull_back, diffuse_lambert;   // NiAlphaProperty dst ONE (glass glare)
#define FNV_MODE_BLEND
#elif defined(FNV_MODE_MUL)
render_mode blend_mul, depth_draw_never, cull_back, diffuse_lambert;   // DEST_COLOR/ZERO (tinted glass)
#define FNV_MODE_BLEND
#elif defined(FNV_MODE_BLEND) && defined(FNV_TWO_SIDED)
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_lambert;   // NiStencil 'both' (cactus pads, leaves)
#elif defined(FNV_MODE_BLEND)
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert;   // Gamebryo lights with plain Lambert
#else
render_mode blend_mix, depth_draw_opaque, diffuse_lambert;   // Gamebryo lights with plain Lambert
#endif

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tex_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tex_glow : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D tex_height : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D tex_env_mask : hint_default_white, filter_linear_mipmap, repeat_enable;

uniform bool has_normal = false;
// modern material layer, derived from the game's own textures (no new assets needed):
uniform float auto_parallax = 0.0;        // brightness-as-height parallax (0 = off: it made patterned textures like carpets bubble)
uniform float detail_strength = 0.35;     // own normal map at detail_tiling x, close up
uniform float detail_tiling = 4.0;
uniform float detail_distance = 12.0;     // meters
uniform float cavity_strength = 0.35;     // dark-relative-to-surroundings -> rougher + occluded
uniform bool has_glow = false;
uniform bool has_height = false;
// material upgrade (tools/material_upgrade): generated roughness map, sampled instead of the
// roughness derived from the normal map's specular alpha
uniform sampler2D tex_roughness : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_roughness = false;
uniform sampler2D tex_metallic : hint_default_black, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_metallic = false;
uniform bool has_env_mask = false;
uniform bool has_specular = true;         // BSShader SF1_Specular (bit 0): when false (wood logs, dry plaster), matte diffuse
uniform bool matte_surface = false;       // weathered wood/bark/crates: suppress plastic Fresnel sheen even with DXT1 alpha=1 normal maps
uniform bool rock_relief = false;         // rocks/cliffs/boulders: secant-refined POM + dual-octave RNM strata normals + crevice self-shadowing
uniform bool flip_normal_green = true;    // FNV normal maps are DirectX-style (green down); Godot reads OpenGL-style. Verified: tools/normal_conv_test.gd + curl test on game maps. False for OpenGL-style mod maps.
uniform bool use_vertex_color = false;    // BSShader flag Vertex_Colors (SF2 0x20)
uniform bool double_sided = false;

uniform vec4 albedo_tint : source_color = vec4(1.0);
uniform float normal_strength = 0.85;
uniform bool model_space_normal = false;  // distant-terrain LOD: '.n.' maps hold model-space normals (game Z-up)    // Gamebryo's per-pixel lighting reads bumps softer than PBR
uniform float glossiness = 30.0;          // NiMaterialProperty glossiness (Blinn exponent)
uniform vec3 specular_color : source_color = vec3(1.0);
uniform float env_strength = 0.0;         // BSShaderProperty envMapScale (0 = no env mapping)
uniform vec3 emissive_color : source_color = vec3(0.0);
uniform float emissive_mult = 1.0;
uniform bool emissive_from_state = false;   // emissive set by the game's animation: black means OFF
uniform vec3 emittance = vec3(1.0);       // sky sun color for External_Emittance / window light
uniform bool use_emittance = false;
uniform float parallax_scale = 0.04;
uniform float alpha_cutoff = 0.5;
uniform float alpha_mult = 1.0;
uniform vec2 uv_scroll = vec2(0.0);    // NiTextureTransformController (animated textures)
uniform vec4 uv_anim = vec4(0.0);      // keyed timing (see fnv_uv_anim); w = 0: constant uv_scroll
// NiTextureTransformController with its real timing: the offset moves by uv_anim.xy over
// uv_anim.z seconds, then holds until the loop restarts at uv_anim.w (e.g. the Tops neon: 2 units
// in 0.8 s, still until 1.63 s). A constant rate scrolled such signs twice as fast and never paused.
vec2 fnv_uv_anim(vec4 a, vec2 rate, float t) {
	if (a.w > 0.0) return a.xy * clamp(mod(t, a.w) / max(a.z, 1e-4), 0.0, 1.0);
	return rate * t;
}

uniform float decal_offset = 0.0;       // meters along the normal (BSShader Decal flags) against z-fighting
uniform float glow_energy = 2.0;        // HDR boost so glow maps bloom like FNV's HDR pass (now x base texture, as in the game)
uniform float self_lit_energy = 0.5;    // emissive without a glow map: relative to glow_energy (game: base x emissive, LDR)
uniform bool window_light = false;      // Window_Environment_Mapping: glass glows with daylight

global uniform vec4 fnv_wind;
global uniform float fnv_window_daylight;   // daylight through windows: as fnv_daylight outdoors, from the game clock indoors
global uniform float fnv_daylight;      // 0 at night / indoors, 1 in full daylight (set by the bridge)
global uniform float fnv_wetness;       // 0..1 rain soaking (weather_fx)
global uniform vec3 fnv_player_pos;     // plants bend away from the player
global uniform vec3 fnv_ext_ambient;    // exterior sunAmbient floor (0 indoors; prevents pitch-black SDFGI under large outdoor domes/roofs)
global uniform float fnv_cloudiness;
global uniform vec3 fnv_sun_dir;
global uniform float fnv_cloud_shadow_strength;
uniform float cloth_sheen = 0.0;        // fabric: soft rim highlight (set for clothing/armor textures)
uniform bool sheltered = false;         // interior-only objects never get wet
uniform float wind_amount = 0.0;        // 1 = grass, ~0.3 = trees/plants, 0 = static

varying vec3 v_color;
varying float v_alpha;
varying vec3 v_lit_wpos;

float fnv_hash2(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float fnv_vnoise2(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(fnv_hash2(i), fnv_hash2(i + vec2(1, 0)), u.x), mix(fnv_hash2(i + vec2(0, 1)), fnv_hash2(i + vec2(1, 1)), u.x), u.y);
}
float fnv_lit_cloud_shadow(vec3 wpos) {
	if (fnv_daylight <= 0.02 || fnv_cloud_shadow_strength <= 0.01) return 0.0;
	float sy = max(-fnv_sun_dir.y, 0.20);
	vec2 p_cloud = wpos.xz - (fnv_sun_dir.xz / sy) * 1400.0;
	vec2 q = (p_cloud + vec2(1.0, 0.3) * TIME * 7.2) * 0.00024;
	float f = fnv_vnoise2(q) * 0.62 + fnv_vnoise2(q * 2.13 + vec2(4.7, 9.1)) * 0.38;
	float cover = clamp(fnv_cloudiness * 0.88, 0.15, 0.95);
	return smoothstep(1.0 - cover * 0.82, 1.0 - cover * 0.30, f) * fnv_daylight * clamp(fnv_cloud_shadow_strength, 0.0, 1.5);
}

vec3 fnv_srgb_to_linear(vec3 c) {
	return mix(pow((max(c, vec3(0.0)) + 0.055) / 1.055, vec3(2.4)), max(c, vec3(0.0)) / 12.92, lessThanEqual(c, vec3(0.04045)));
}

void vertex() {
	// NIF vertex colours are authored in gamma/sRGB space (D3D9); Godot passes ARRAY_COLOR raw to
	// custom spatial shaders without sRGB decode, which double-gamma-washed dark wood & coloured signs.
	v_color = use_vertex_color ? fnv_srgb_to_linear(COLOR.rgb) : vec3(1.0);
	v_alpha = use_vertex_color ? COLOR.a : 1.0;
	VERTEX += NORMAL * decal_offset;
	v_lit_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	if (wind_amount > 0.0) {
		// world-space sway with a bounded amplitude (meters); weight 0 at the base, 1 at the tips:
		// vertex alpha where the model has it (FNV grass/plants), else height in meters (clamped)
		float s2 = dot(MODEL_MATRIX[0].xyz, MODEL_MATRIX[0].xyz);
		float h_m = max(VERTEX.y, 0.0) * sqrt(s2);
		float weight = use_vertex_color ? COLOR.a : clamp(h_m / (wind_amount >= 1.0 ? 0.8 : 8.0), 0.0, 1.0);
		weight *= weight;
		vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float gust = 0.55 + 0.3 * sin(TIME * 0.7 + dot(wpos.xz, vec2(0.05, 0.04)))
				+ 0.15 * sin(TIME * 2.3 + wpos.x * 0.6 + wpos.z * 0.45);
		float flutter = 0.25 * sin(TIME * 5.0 + dot(wpos, vec3(1.7, 2.3, 1.1)));
		float amp = (wind_amount >= 1.0 ? 0.15 : 0.25 * wind_amount) * fnv_wind.z * (gust + flutter) * weight;
		vec3 disp_world = vec3(fnv_wind.x, 0.0, fnv_wind.y) * amp;
		// the player pushes grass and bushes aside (1.6 m radius)
		vec2 away = wpos.xz - fnv_player_pos.xz;
		float pd = length(away);
		float push = (1.0 - smoothstep(0.3, 1.6, pd)) * step(abs(wpos.y - fnv_player_pos.y), 2.5);
		// bushes are short: bend weight by height in metres (wind weight is ~0 below 2 m on plants)
		float push_w = use_vertex_color ? COLOR.a : clamp(h_m / 1.2, 0.0, 1.0);
		disp_world += vec3(away.x, -0.35 * pd, away.y) / max(pd, 0.05) * push * 0.35 * push_w;
		VERTEX += (transpose(mat3(MODEL_MATRIX)) * disp_world) / max(s2, 1e-8);
	}
}

void fragment() {
	// back faces: culled by the variant's render mode (the *_2s variants draw both sides)
	// Keep UV un-warped on rocks: 3D relief now comes from real Offline Curved PN-Triangle + Height
	// Displacement Remeshing in ModelCache, avoiding POM UV-derivative mip blur & terrace ripples!
	vec2 uv = UV + fnv_uv_anim(uv_anim, uv_scroll, TIME);
	float cam_dist = length(VERTEX);
	float near_f = 1.0 - smoothstep(detail_distance * 0.5, detail_distance, cam_dist);
	float rock_f = rock_relief ? (1.0 - smoothstep(40.0, 95.0, cam_dist)) : 0.0;
	if (has_height && !rock_relief) {
		// the game's own explicit ParallaxShader assets (non-rock): one offset step, view-limited.
		vec3 view_ts = normalize(vec3(dot(VIEW, TANGENT), dot(VIEW, -BINORMAL), dot(VIEW, NORMAL)));
		float hgt = texture(tex_height, uv).r;
		uv += view_ts.xy * (hgt * parallax_scale - parallax_scale * 0.5) * near_f;
	} else if (has_normal && !model_space_normal && !rock_relief && auto_parallax > 0.0 && near_f > 0.0) {
		vec3 view_ts = normalize(vec3(dot(VIEW, TANGENT), dot(VIEW, -BINORMAL), dot(VIEW, NORMAL)));
		float hgt = dot(texture(tex_diffuse, uv).rgb, vec3(0.299, 0.587, 0.114));
		uv += view_ts.xy / max(view_ts.z, 0.3) * (hgt - 0.5) * auto_parallax * near_f;
	}
	vec4 base = texture(tex_diffuse, uv);
	vec3 alb = base.rgb * albedo_tint.rgb * v_color;
	// Compress ultra-bright snow diffuse (>0.78, e.g. Frosted cliffs in Jacobstown) so snow retains texture contour
	float alb_max = max(alb.r, max(alb.g, alb.b));
	if (alb_max > 0.78) alb *= (0.78 + (alb_max - 0.78) * 0.52) / alb_max;
	ALBEDO = alb;

	float spec_mask = 0.15;
	float horizon_ao = 1.0;
	if (has_normal) {
		vec4 n = texture(tex_normal, uv);
		if (model_space_normal) {
			// game model space (x, y, z up) -> Godot (x, z, -y), then to view space
			vec3 g = n.rgb * 2.0 - 1.0;
			NORMAL = normalize((VIEW_MATRIX * MODEL_MATRIX * vec4(g.x, g.z, -g.y, 0.0)).xyz);
			spec_mask = 0.0;   // alpha = specular for LOD: keep distant terrain matte
		} else {
			vec3 nm = flip_normal_green ? vec3(n.r, 1.0 - n.g, n.b) : n.rgb;
			vec3 b = nm * 2.0 - 1.0;
			if (rock_relief && rock_f > 0.001) {
				// Subtle dual-octave RNM micro-grain on top of real PN-remeshed rock geometry
				vec2 r_uv1 = mat2(vec2(0.866, -0.5), vec2(0.5, 0.866)) * (uv * 3.7);
				vec3 d1 = texture(tex_normal, r_uv1).rgb * 2.0 - 1.0;
				if (flip_normal_green) d1.y = -d1.y;
				b.xy += d1.xy * (0.30 * rock_f);
				if (near_f > 0.001) {
					vec3 d2 = texture(tex_normal, uv * 11.0).rgb * 2.0 - 1.0;
					if (flip_normal_green) d2.y = -d2.y;
					b.xy += d2.xy * (0.22 * near_f);
				}
				b = normalize(b);
				nm = b * 0.5 + 0.5;
				horizon_ao = clamp(0.75 + 0.25 * b.z, 0.75, 1.0);
			} else if (detail_strength > 0.0 && near_f > 0.0) {
				vec3 d = texture(tex_normal, uv * detail_tiling).rgb * 2.0 - 1.0;
				if (flip_normal_green) d.y = -d.y;
				float k = detail_strength * near_f;
				nm = normalize(vec3(b.xy + d.xy * k, b.z * mix(1.0, d.z, k))) * 0.5 + 0.5;
			}
			NORMAL_MAP = nm;
			NORMAL_MAP_DEPTH = rock_relief ? max(normal_strength, 1.12) : normal_strength;
			spec_mask = n.a;
		}
	}
	// Blinn exponent -> GGX roughness; respect low NIF glossiness (NVGSRmWall=10, CampLog02=10) &
	// SF1_Specular=off, and clamp unmasked DXT1 (alpha=1.0) normal maps on non-metals so wooden saloon
	// walls, floors, plaster and grime decals never catch grazing VoxelGI/window mirror sheen!
	float gen_metal = (has_metallic && has_specular && !matte_surface) ? texture(tex_metallic, uv).r : 0.0;
	bool is_dielectric = (gen_metal < 0.05 && env_strength <= 0.0);
	if (is_dielectric) {
		if (spec_mask > 0.98 && glossiness <= 32.0) spec_mask = 0.15;   // DXT1 normal map without alpha mask
		spec_mask *= clamp((glossiness - 8.0) / 38.0, 0.02, 1.0);
	}
	float rough = sqrt(2.0 / (max(glossiness, 1.0) + 2.0));
	float gloss_floor = mix(0.97, 0.52, clamp((glossiness - 12.0) / 55.0, 0.0, 1.0));
	if (gen_metal > 0.05) gloss_floor = mix(gloss_floor, 0.18, gen_metal);
	ROUGHNESS = clamp(mix(0.96, max(rough, gloss_floor), spec_mask), 0.04, 1.0);
	if (has_roughness) {
		float r_map = texture(tex_roughness, uv).r;
		float r_min_diel = mix(0.72, 0.16, gen_metal);
		ROUGHNESS = max(mix(r_min_diel, 0.97, clamp((r_map - 0.18) / 0.77, 0.0, 1.0)), gloss_floor);
	}
	if (!has_specular || matte_surface || (is_dielectric && glossiness <= 13.0)) ROUGHNESS = max(ROUGHNESS, 0.98);
	if (gen_metal > 0.001) METALLIC = clamp(gen_metal, 0.0, 1.0);
	float eff_cav = rock_relief ? max(cavity_strength, 0.50) : cavity_strength;
	if (eff_cav > 0.0) {
		// cavities: darker than the surrounding average (gaps, joints, fissures) -> rougher, occluded
		float l = dot(base.rgb, vec3(0.299, 0.587, 0.114));
		float avg = dot(textureLod(tex_diffuse, uv, 6.0).rgb, vec3(0.299, 0.587, 0.114));
		float cav = clamp((avg - l) / max(avg, 0.05), 0.0, 1.0);
		ROUGHNESS = clamp(ROUGHNESS + cav * 0.28 * eff_cav, 0.04, 1.0);
		AO = (1.0 - cav * eff_cav) * horizon_ao;
		AO_LIGHT_AFFECT = rock_relief ? 0.35 : 0.25;
	} else {
		AO = horizon_ao;
	}
	if (!sheltered && fnv_daylight > 0.02 && fnv_cloud_shadow_strength > 0.01) {
		float csh = fnv_lit_cloud_shadow(v_lit_wpos);
		AO *= 1.0 - csh * 0.42;
		AO_LIGHT_AFFECT = max(AO_LIGHT_AFFECT, csh * 0.80);
	}
	SPECULAR = 0.5 * spec_mask * dot(specular_color, vec3(0.333));
	// Attenuate Fresnel F0 on rough matte surfaces (wood, dry dirt/stone) so grazing light doesn't mirror-streak
	SPECULAR *= mix(1.0, 0.12, smoothstep(0.68, 0.92, ROUGHNESS));
	if (!has_specular || matte_surface || (is_dielectric && glossiness <= 13.0)) SPECULAR = min(SPECULAR, 0.02);

	// leaves and grass let light through (translucency when the sun is behind them)
	if (wind_amount > 0.0) BACKLIGHT = ALBEDO * 0.25;   // subtle leaf translucency (0.55 made backlit trees glow)
	// cloth: soft sheen at grazing angles instead of a hard specular highlight
	// (cloth_sheen rim removed 2026-11-25: actors standing in shadow got a glowing orange outline from
	//  the Strip's coloured lights behind them - the game has no fabric rim term)
	// rain: surfaces darken (water fills the pores) and turn glossy, more on upward faces
	if (fnv_wetness > 0.0 && !sheltered) {
		float up = clamp((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).y * 0.5 + 0.5, 0.0, 1.0);
		float wet = fnv_wetness * mix(0.45, 1.0, up);
		ALBEDO *= mix(1.0, 0.62, wet);
		ROUGHNESS = mix(ROUGHNESS, 0.12, wet * 0.85);
		SPECULAR = mix(SPECULAR, 0.5, wet);
	}
	if (env_strength > 0.0) {
		float m = has_env_mask ? texture(tex_env_mask, uv).r : spec_mask;
		// environment-mapped surfaces (glass, chrome, wet metal): reflections via SSR / sky radiance
		METALLIC = max(METALLIC, clamp(m * env_strength, 0.0, 1.0) * 0.6);
		ROUGHNESS = mix(ROUGHNESS, 0.08, clamp(m * env_strength, 0.0, 1.0));
	}

	// Emission, as the game's SLS pixel shaders compute it (disassembled shaderpackage019):
	//   colour = base x (ambient + EmittanceColor x glow + sum(lights))
	// so the glow map lights the BASE texture (it is not added on top), and a material emissive
	// without a glow map self-lights the whole surface (glow = white): chandelier globes, lamp
	// shades and bulbs read fully lit in a dark room. EmittanceColor = emissive x multiplier, or the
	// sky / XEMI light colour with External_Emittance.
	vec3 light_scale = use_emittance ? emittance : vec3(1.0);
	vec3 tint = max(emissive_color, vec3(0.0)) * emissive_mult;
	// black emissive with the default multiplier is the 'unset' default: glow as authored. Black with
	// a raised multiplier (marquee bulbs: x15) is a light the game switches on at runtime - off until
	// the game's state says otherwise (with live state, black means OFF)
	bool unset = !emissive_from_state && dot(tint, vec3(1.0)) < 0.01 && emissive_mult <= 1.01;
	vec3 emit = vec3(0.0);
	if (has_glow) {
		emit = ALBEDO * texture(tex_glow, uv).rgb * (unset ? vec3(1.0) : tint);
	} else if (!window_light && !unset && !use_emittance) {
		// capped at the base texture's brightness (the game's lighting saturates at 1). External_
		// Emittance surfaces without a glow map stay unlit: the Ultra-Luxe dome strip-light backsides
		// (white x15) blazed orange here but are dark in the game
		emit = ALBEDO * min(tint, vec3(1.0)) * self_lit_energy;
	}
	EMISSION = emit * light_scale * glow_energy;
	// SF1 0x200000 in FNV is SF_Own_Emit (uses material emissive x emit_mult; black = OFF, NOT daylight
	// window glow - treating 0x200000 as daylight made saloon booths and Novac gas stations self-glow!).
	// Actual window daylight glow is only enabled via window_light on WindowEnvMap (shader_type == 8)
	// or interior window panes.
	if (emissive_from_state && dot(tint, vec3(1.0)) > 0.001 && !has_glow) {
		EMISSION = max(EMISSION, ALBEDO * min(tint, vec3(1.5)) * self_lit_energy * glow_energy);
	}
	if (window_light) {
		float wmask = has_env_mask ? texture(tex_env_mask, uv).r : 1.0;
		EMISSION += ALBEDO * emittance * wmask * 0.32 * mix(0.02, 1.0, fnv_window_daylight);
	}
	if (use_emittance) ALBEDO *= clamp(light_scale, vec3(0.0), vec3(1.25));
#if !defined(FNV_MODE_ADD) && !defined(FNV_MODE_MUL)
	EMISSION += ALBEDO * AO * fnv_ext_ambient;
#endif

#if defined(FNV_MODE_CUTOUT)
	// A threshold of 0 (NVDatePalm fronds) passes every filtered/mipmapped texel: whole cards drew
	// solid -> 0.4. (vertex alpha is the grass wind weight, not opacity)
	float cut = alpha_cutoff < 0.01 ? 0.4 : alpha_cutoff;
	float a = base.a * albedo_tint.a * alpha_mult;
	// mip coverage compensation: mipmaps average the cut-out away, distant foliage thinned out
	float mip = textureQueryLod(tex_diffuse, uv).y;
	a *= 1.0 + max(mip, 0.0) * 0.25;
	// plain alpha test. (alpha_to_coverage with a hand-sharpened alpha made whole cut-out cards
	// ~25% opaque - see-through milky panes over neon signs and glow cards; Godot's own A2C path
	// sharpens again from ALPHA_TEXTURE_COORDINATE, which isn't set here.)
	ALPHA = a;
	ALPHA_SCISSOR_THRESHOLD = cut;
#elif defined(FNV_MODE_BLEND)
	ALPHA = base.a * albedo_tint.a * alpha_mult * v_alpha;
	if (ALPHA < alpha_cutoff) discard;   // blend + alpha test (foliage, tumbleweeds): soft AND see-through
#endif
}
