// Eyes (FaceGenEyeLeft/Right): iris and sclera from the game's eye texture, a wet cornea on top -
// a tight bright highlight (the "catchlight") and a darker limbal ring, which is what makes
// characters' eyes read as alive.
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float limbal_ring = 0.35;

void fragment() {
	vec3 c = texture(tex_diffuse, UV).rgb;
	// iris = saturated/darker part of the texture, sclera = bright neutral
	float sclera = smoothstep(0.55, 0.75, dot(c, vec3(0.333)));
	// limbal ring: darken the iris edge (where iris meets sclera)
	float edge = 1.0 - abs(sclera - 0.5) * 2.0;
	c *= 1.0 - edge * limbal_ring;
	ALBEDO = c;
	ROUGHNESS = 0.3;                  // wet, but not a mirror: 0.04 + full clearcoat turned whole eyes white in bright light
	SPECULAR = 0.3;
	SSS_STRENGTH = sclera * 0.15;     // the sclera is slightly translucent
	// a faint catchlight only: clearcoat 0.4 mirrored the bright sky over the whole eyeball - eyes
	// glowed white out of faces in shadow (Strip report, 2026-11-25)
	CLEARCOAT = 0.12;
	CLEARCOAT_ROUGHNESS = 0.1;
	// the lids and sockets shade the eyeball; the game's eye shader has no extra light either
	AO = 0.6;
	AO_LIGHT_AFFECT = 0.5;
}
