// FaceGen face: race base head texture x the NPC's pre-baked FaceGen map
// (characters/facemods/<plugin>/<formid>_0.dds), Gamebryo 2x multiply, with the skin model of
// fnv_skin.gdshaderinc. (Read as the game's ADDITIVE map 0 - base + 2(map - 0.5) - faces turned
// black: the shipped file is the multiplicative tint map; 2026-11-25.)
shader_type spatial;
#include "res://shaders/fnv_skin.gdshaderinc"

uniform sampler2D tex_base : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// FaceGen map is D3D9 MODULATE2X in gamma space (0.5 = neutral 1.0x; source_color decoded 0.5 to
// 0.214 -> 0.43x, darkening every face >2x relative to the neck/body!).
uniform sampler2D tex_detail : filter_linear_mipmap_anisotropic, repeat_enable;

void fragment() {
	vec3 detail_mod = max(texture(tex_detail, UV).rgb * 2.0, vec3(0.0));
	vec3 albedo = clamp(texture(tex_base, UV).rgb * pow(detail_mod, vec3(2.2)), 0.0, 1.0);
	float rough = 0.6; float spec = 0.35; float ao = 1.0;
	vec3 nm = vec3(0.5, 0.5, 1.0); float nmd = 1.0;
	skin_surface(albedo, rough, spec, ao, nm, nmd, UV, VIEW, NORMAL);
	ALBEDO = albedo;
	ROUGHNESS = rough;
	SPECULAR = spec;
	AO = ao;
	AO_LIGHT_AFFECT = 0.15;
	EMISSION = ALBEDO * ao * fnv_ext_ambient;
	if (has_normal) { NORMAL_MAP = nm; NORMAL_MAP_DEPTH = nmd; }
	// no SSS_TRANSMITTANCE_*: writing them enables transmittance, and depth 0 divides by zero (NaN: black faces in a white bloom halo)
}
