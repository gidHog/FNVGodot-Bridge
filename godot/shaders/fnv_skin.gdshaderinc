// Modern skin (2026-style, Godot forward+): replaces FNV's SkinShader / FaceGen lit path.
//  - subsurface scattering in the light() function (per pixel, no screen-space pass): light wraps
//    further around the form in red than in green/blue and shadow edges turn warm. Godot's
//    screen-space skin SSS bled light across silhouettes (glowing outlines, streaks on arms).
//  - transmittance: thin parts (ears, fingers, nose) glow red when backlit
//  - dual-lobe specular: a broad soft sheen plus a tight oily highlight, masked by the normal
//    map's alpha (FNV's specular mask) - no plastic/latex look
//  - pores/detail from the normal map, gently softened at grazing angles
//  - cavity occlusion from the specular mask darkens creases (knuckles, lips, wrinkles)
// Used by fnv_skin.gdshader (body/hands) and fnv_face.gdshader (FaceGen heads).
// Tunable live in F8 (Shaders tab), persistent through overrides\shaders.

render_mode depth_draw_opaque, cull_back;

uniform sampler2D tex_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_normal = false;
uniform float normal_strength = 0.9;
uniform float sss_strength = 0.55;           // subsurface scattering amount
uniform vec3 transmittance_color : source_color = vec3(0.85, 0.22, 0.12);
uniform float transmittance_depth = 0.0;     // unused: transmittance is off (it lit backlit necks/limbs red); kept for the F8 editor
uniform float transmittance_boost = 0.0;
uniform float rough_sheen = 0.62;            // broad lobe (skin surface)
uniform float rough_oil = 0.34;              // tight lobe (oily film), where the spec mask is high
uniform float specular_level = 0.38;         // ~F0 0.028 for skin
uniform float cavity_strength = 0.35;
uniform float alpha_mult = 1.0;
global uniform vec3 fnv_ext_ambient;

// Shared lighting inputs; the caller sets ALBEDO first.
void skin_surface(inout vec3 albedo, inout float roughness, inout float specular, inout float ao,
		inout vec3 normal_map, inout float normal_map_depth, vec2 uv, vec3 view, vec3 normal) {
	float mask = 0.35;
	float cam_d = length(view);   // caller passes VERTEX or VIEW; wait: fnv_skin passes VIEW (unit), so check fwidth(uv)!
	if (has_normal) {
		// 1st-person hands sit ~12 cm from _fp_cam (fwidth(uv) * tex_size < 0.35), magnifying upscaled
		// 4x4 DXT1 normal-map blocks into pixelated steps under grazing light (report 20-32-36).
		// Filter across a wide 5-tap footprint + mip bias when magnified up close!
		vec2 ts = max(vec2(textureSize(tex_normal, 0)), vec2(1.0));
		float texel_footprint = max(length(fwidth(uv) * ts), 1e-4);
		float closeup = 1.0 - smoothstep(0.25, 0.95, texel_footprint);
		vec4 n;
		if (closeup > 0.01) {
			vec2 step_uv = (2.8 * closeup) / ts;
			float mip_b = 1.6 * closeup;
			n = (textureLod(tex_normal, uv, mip_b) * 2.0
				+ textureLod(tex_normal, uv + vec2(step_uv.x, 0.0), mip_b)
				+ textureLod(tex_normal, uv - vec2(step_uv.x, 0.0), mip_b)
				+ textureLod(tex_normal, uv + vec2(0.0, step_uv.y), mip_b)
				+ textureLod(tex_normal, uv - vec2(0.0, step_uv.y), mip_b)) / 6.0;
		} else {
			n = texture(tex_normal, uv);
		}
		normal_map = vec3(n.r, 1.0 - n.g, n.b);   // DirectX-style (green down) -> Godot
		float grazing = clamp(dot(normalize(view), normal), 0.0, 1.0);
		normal_map_depth = normal_strength * mix(0.35, 1.0, grazing) * mix(1.0, 0.48, closeup);
		mask = n.a;
	}
	if (cam_d < 0.0) mask *= 1.0;
	roughness = mix(rough_sheen, rough_oil, clamp(mask, 0.0, 1.0));
	specular = specular_level * mix(0.7, 1.15, mask);
	ao = mix(1.0, smoothstep(0.0, 0.5, mask) * 0.6 + 0.4, cavity_strength);
	// slightly desaturated, warmer darks so the scattering has something to lift
	float l = dot(albedo, vec3(0.299, 0.587, 0.114));
	albedo = mix(vec3(l), albedo, 1.05);
}


// Skin lighting. Diffuse: per-channel wrap (red scatters furthest under the skin), energy-normalised;
// shadowed light keeps some red (warm penumbra instead of grey). Specular: GGX, skin F0 ~0.028.
uniform vec3 scatter_wrap = vec3(0.22, 0.08, 0.04);   // subtle: 0.42 lit skin red from every coloured light behind it (glowing hands in shadow on the Strip)
uniform float penumbra_warmth = 0.35;

void light() {
	float ndl = dot(NORMAL, LIGHT);
	vec3 w = scatter_wrap;
	// Smoothly zero out wrap past grazing (ndl < 0) so shadow-map PCF steps on grazing/back-facing
	// skin triangles never show up as banded contour lines down arms and legs.
	float horizon = smoothstep(-0.12, 0.08, ndl);
	vec3 u = clamp((vec3(ndl) + w) / (1.0 + w), 0.0, 1.0);
	vec3 diff = u * u * (3.0 - 2.0 * u) * horizon;
	// Subtle warm penumbra on NdotL (smooth geometry) rather than pow(ATTENUATION, 0.55), which
	// amplified tiny shadow-map texel steps by 5-6x into visible stripes on skin.
	float edge = smoothstep(-0.08, 0.06, ndl) * (1.0 - smoothstep(0.06, 0.4, ndl));
	vec3 warm = mix(vec3(1.0), vec3(1.18, 0.96, 0.9), penumbra_warmth * edge);
	DIFFUSE_LIGHT += diff * warm * ATTENUATION * LIGHT_COLOR / PI;

	float nl = clamp(ndl, 0.0, 1.0);
	if (nl > 0.0) {
		vec3 h = normalize(LIGHT + VIEW);
		float nh = clamp(dot(NORMAL, h), 0.0, 1.0);
		float nv = clamp(dot(NORMAL, VIEW), 1e-3, 1.0);
		float vh = clamp(dot(VIEW, h), 0.0, 1.0);
		float a = max(ROUGHNESS * ROUGHNESS, 0.02);
		float a2 = a * a;
		float dd = nh * nh * (a2 - 1.0) + 1.0;
		float D = a2 / (PI * dd * dd);
		float k = a * 0.5;
		float V = 1.0 / ((nl * (1.0 - k) + k) * (nv * (1.0 - k) + k));
		float F = 0.028 + 0.972 * pow(1.0 - vh, 5.0);
		SPECULAR_LIGHT += D * V * F * 0.25 * nl * ATTENUATION * LIGHT_COLOR * SPECULAR_AMOUNT * 2.0;
	}
}
