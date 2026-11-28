// Port of FNV's GeometryDecalShaderProperty (game shader family GDECAL): runtime decals the
// engine lays onto geometry (blood splatter, impacts). Game shader:
//   VS: uv = vertex 'normal'.xy, fade = normal.z * DecalFade.x * DecalFade.y
//   PS: uv' = saturate(uv) * PSDecalOffset.yw + PSDecalOffset.xz   (atlas sub-rectangle)
//       out = DecalMap(uv') * fade  (rgb and alpha)
// Modernised: lit (the decal takes the scene's lighting and shadows), wet roughness for blood,
// alpha-blended with a small depth bias against z-fighting.
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, diffuse_lambert, specular_schlick_ggx;

uniform sampler2D decal_map : source_color, filter_linear_mipmap, repeat_disable;
uniform vec4 decal_offset = vec4(0.0, 1.0, 0.0, 1.0);   // PSDecalOffset (x, y, z, w)
uniform float decal_fade = 1.0;                          // DecalFade.x * DecalFade.y
uniform bool uv_in_normal = true;                        // game layout: uv/fade in the normal slot
uniform float wetness = 0.6;                             // fresh blood is glossy
uniform float depth_bias_m = 0.002;

varying vec2 v_uv;
varying float v_fade;

void vertex() {
	if (uv_in_normal) {
		v_uv = NORMAL.xy;
		v_fade = clamp(NORMAL.z, 0.0, 1.0) * decal_fade;
		NORMAL = vec3(0.0, 1.0, 0.0);   // real normal unknown in this layout: face the light
	} else {
		v_uv = UV;
		v_fade = COLOR.a * decal_fade;
	}
	VERTEX += normalize(NORMAL) * depth_bias_m;
}

void fragment() {
	vec2 uv = clamp(v_uv, 0.0, 1.0) * decal_offset.yw + decal_offset.xz;
	vec4 c = texture(decal_map, uv);
	ALBEDO = c.rgb;
	ALPHA = c.a * v_fade;
	ROUGHNESS = mix(0.8, 0.25, wetness * c.a);
	SPECULAR = 0.5;
}
