shader_type spatial;
// Modern glass for FNV's blended, environment-mapped or 'glass' surfaces (windows, picture-frame
// panes, bottles): clear body, Fresnel reflections (sky + SSR), the texture's dirt/alpha as
// frosting, slight refraction of what is behind. Editable live in F8.
render_mode blend_mix, depth_draw_never, cull_back, diffuse_lambert, specular_schlick_ggx;

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tex_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_normal = false;
uniform bool use_vertex_color = false;
uniform float alpha_mult = 1.0;
uniform vec4 albedo_tint : source_color = vec4(1.0);
uniform float clarity = 0.2;         // 1 = perfectly clear, 0 = as opaque as the game draws it (texture alpha x material alpha)
// (0.85 left drinking glasses and bottles almost invisible: their textures are opaque and the game's
//  opacity comes from the material alpha alone)
uniform float refraction = 0.012;
uniform bool window_light = false;   // Window_Environment_Mapping: the pane glows with the daylight outside
uniform bool use_emittance = false;
uniform vec3 emittance = vec3(1.0);  // sky sun colour (indoors: from the game clock)
global uniform float fnv_window_daylight;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;

varying vec3 v_color;
varying float v_alpha;

void vertex() {
	vec3 c = max(COLOR.rgb, vec3(0.0));
	v_color = use_vertex_color ? mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThanEqual(c, vec3(0.04045))) : vec3(1.0);
	v_alpha = use_vertex_color ? COLOR.a : 1.0;
}

void fragment() {
	vec4 base = texture(tex_diffuse, UV) * albedo_tint;
	base.rgb *= v_color;
	base.a *= v_alpha;
	vec3 nrm = NORMAL;
	if (has_normal) {
		vec3 gn = texture(tex_normal, UV).rgb;
		NORMAL_MAP = vec3(gn.r, 1.0 - gn.g, gn.b);   // DirectX-style game maps -> Godot
		NORMAL_MAP_DEPTH = 0.4;
	}
	float dirt = clamp(base.a * alpha_mult, 0.0, 1.0) * (1.0 - clarity);
	float fres = pow(1.0 - clamp(dot(normalize(VIEW), nrm), 0.0, 1.0), 4.0);
	vec2 off = (nrm.xy) * refraction;
	vec3 behind = texture(screen_tex, SCREEN_UV + off).rgb;
	ALBEDO = mix(behind * 0.08, base.rgb, dirt);
	EMISSION = vec3(0.0);
	if (window_light) EMISSION = base.rgb * emittance * 0.3 * mix(0.02, 1.0, fnv_window_daylight);
	if (use_emittance) ALBEDO *= clamp(emittance, vec3(0.0), vec3(1.25));
	METALLIC = 0.0;
	ROUGHNESS = mix(0.04, 0.6, dirt);
	SPECULAR = 0.7;
	ALPHA = clamp(dirt + fres * 0.55 + 0.05, 0.0, 0.92);
}
