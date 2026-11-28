// Distant merged objects (HLOD, tools/lod_bake.gd): every large object of a 4x4-cell area in one
// mesh; all their colour textures in one shared texture array (UV2.x = layer, UV2.y = alpha test).
// One draw call per area instead of one per model.
shader_type spatial;
render_mode cull_disabled, diffuse_lambert, specular_schlick_ggx;

uniform sampler2DArray albedo_array : source_color, filter_linear_mipmap, repeat_enable;
global uniform vec3 fnv_ext_ambient;

varying vec3 v_color;

void vertex() {
	vec3 c = max(COLOR.rgb, vec3(0.0));
	v_color = mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThanEqual(c, vec3(0.04045)));
}

void fragment() {
	vec4 c = texture(albedo_array, vec3(UV, UV2.x));
	if (UV2.y > 0.5 && c.a < 0.5) discard;   // foliage, fences: alpha-tested like the originals
	ALBEDO = c.rgb * v_color;
	EMISSION = ALBEDO * fnv_ext_ambient;
	ROUGHNESS = 0.9;
	SPECULAR = 0.3;
	if (!FRONT_FACING) NORMAL = -NORMAL;
}
