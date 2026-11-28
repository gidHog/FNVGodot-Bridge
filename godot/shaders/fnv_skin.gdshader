// Modern skin for bodies/hands (textures\characters\...): see fnv_skin.gdshaderinc.
shader_type spatial;
#include "res://shaders/fnv_skin.gdshaderinc"

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 albedo_tint : source_color = vec4(1.0);
// NPC skin tone: the game tints bodies/hands with runtime FaceGen maps (no file on disk) made from
// the same coefficients as the face; approximated by the face map's median (actor_builder)
uniform vec3 tone = vec3(1.0);   // x2 x median of the NPC's FaceGen map (1 = untinted)

void fragment() {
	vec4 base = texture(tex_diffuse, UV) * albedo_tint;
	// Match fnv_face.gdshader's D3D9 MODULATE2X gamma-to-linear curve so head and body meet seamlessly
	vec3 albedo = clamp(base.rgb * pow(max(tone, vec3(0.0)), vec3(2.2)), 0.0, 1.0);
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
