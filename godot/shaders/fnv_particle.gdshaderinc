// Game particles (NiParticleSystem, mirrored from the game simulation). Per instance:
// transform = size + position, COLOR = particle color, INSTANCE_CUSTOM.x = rotation (rad),
// INSTANCE_CUSTOM.y = flipbook frame (NiParticlesData::m_pucTextureIndices); frame rectangles are
// NiParticlesData::m_pkSubTextureOffsets (NiRect: left, right, top, bottom).

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap, repeat_disable;
uniform vec4 rects[64];
uniform int rect_count = 0;
uniform float soft_distance = 0.4;   // soft particles: fade where they intersect geometry (meters)
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
global uniform vec3 fnv_smoke_light;

void vertex() {
	float s = length(MODEL_MATRIX[0].xyz);
	float a = INSTANCE_CUSTOM.x;
	vec2 corner = mat2(vec2(cos(a), sin(a)), vec2(-sin(a), cos(a))) * VERTEX.xy * s;
	vec3 center = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	vec3 vpos = center + vec3(corner, 0.0);
	POSITION = PROJECTION_MATRIX * vec4(vpos, 1.0);
	VERTEX = vpos;
	if (rect_count > 0) {
		int i = clamp(int(INSTANCE_CUSTOM.y + 0.5), 0, rect_count - 1);
		vec4 r = rects[i];
		UV = vec2(mix(r.x, r.y, UV.x), mix(r.z, r.w, UV.y));
	}
}

void fragment() {
	vec4 c = texture(tex_diffuse, UV) * COLOR;
	float d_raw = texture(depth_tex, SCREEN_UV).r;
	vec4 ndc = vec4(SCREEN_UV * 2.0 - 1.0, d_raw, 1.0);
	vec4 sp = INV_PROJECTION_MATRIX * ndc; sp.xyz /= sp.w;
	float soft = clamp((VERTEX.z - sp.z) / soft_distance, 0.0, 1.0);
#ifdef FNV_PARTICLE_LIT
	// Alpha-blended smoke/dust/mist is lit by sky/room ambient (dark charcoal at night, not glowing white!)
	ALBEDO = c.rgb * max(fnv_smoke_light, vec3(0.04));
#else
	ALBEDO = c.rgb;
#endif
	ALPHA = c.a * soft;
}
