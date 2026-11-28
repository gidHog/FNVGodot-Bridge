// FNV hair, modernised: color from the NPC's hair tint, the hairstyle texture supplies coverage
// and strand detail. Strands keep their contrast (no single shell), roots are occluded, edges
// are alpha-to-coverage softened and the highlight is anisotropic along the strands.
shader_type spatial;
render_mode cull_disabled, depth_prepass_alpha, diffuse_lambert, specular_schlick_ggx;

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tex_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_normal = false;
uniform vec3 hair_tint : source_color = vec3(0.5);
uniform float alpha_cutoff = 0.3;
uniform float strand_contrast = 1.6;
uniform float anisotropy = 0.6;

void fragment() {
	vec4 t = texture(tex_diffuse, UV);
	float detail = dot(t.rgb, vec3(0.299, 0.587, 0.114));
	float strands = clamp((detail - 0.5) * strand_contrast + 0.5, 0.0, 1.0);
	// the game's hair pixel shader (SM3002, disassembled): BaseMap.rgb x 2 x HairTint - the hairstyle
	// texture keeps its own strand colour and detail. A tint-only colour with a contrast ramp turned
	// short styles (buzz cuts, balding) into a smooth, waxy shell.
	ALBEDO = clamp(t.rgb * hair_tint * 2.0, 0.0, 1.0);
	// blended like the game: short styles are a thin, partly see-through layer over the scalp. A hard
	// cutoff made them an opaque cap; the depth prepass keeps the solid parts sorted.
	if (t.a < 0.04) discard;
	ALPHA = t.a;
	AO = mix(0.55, 1.0, strands);
	AO_LIGHT_AFFECT = 0.3;
	ROUGHNESS = mix(0.85, 0.62, strands);   // short styles are a thin layer: glossier read as a plastic cap
	SPECULAR = 0.25;
	if (has_normal) {
		vec3 hn = texture(tex_normal, UV).rgb;
		NORMAL_MAP = vec3(hn.r, 1.0 - hn.g, hn.b);   // DirectX-style game maps -> Godot
		ANISOTROPY = anisotropy;
	}
}
