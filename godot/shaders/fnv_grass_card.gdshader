// The game's own grass meshes and textures, shaded like modern foliage:
//  - rounded clump normals (soft volume lighting instead of flat cards catching light edge-on)
//  - mip-corrected alpha test: blades keep their width far away instead of thinning out and flickering
//  - translucency, darker towards the ground, per-clump colour variation
//  - wind (game weather), the player pushing through, rain makes it darker and wetter
shader_type spatial;
render_mode cull_disabled, alpha_to_coverage_and_one, diffuse_lambert, specular_schlick_ggx;

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float alpha_threshold = 0.5;
uniform float clump_height = 0.6;        // metres (the original model's height)
uniform float translucency = 0.3;
uniform float variation = 0.1;           // per-clump brightness/dryness variation
uniform bool use_vertex_color = true;    // the game tints its grass cards with vertex colours

global uniform vec4 fnv_wind;
global uniform float fnv_wetness;
global uniform vec3 fnv_player_pos;
global uniform vec3 fnv_ext_ambient;

varying float v_t;
varying float v_var;
varying vec3 v_col;

float hash12(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }

void vertex() {
	vec3 c_raw = max(COLOR.rgb, vec3(0.0));
	vec3 c_lin = mix(pow((c_raw + 0.055) / 1.055, vec3(2.4)), c_raw / 12.92, lessThanEqual(c_raw, vec3(0.04045)));
	v_col = use_vertex_color ? c_lin : vec3(1.0);
	// far away the cards' blurred alpha leaves only their solid dark base ("pyramids"):
	// clumps sink smoothly into the ground before they are culled
	float cam_d = length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	VERTEX.y *= 1.0 - smoothstep(70.0, 165.0, cam_d);
	float t = clamp(VERTEX.y / max(clump_height, 0.05), 0.0, 1.0);
	v_t = t;
	v_var = hash12(MODEL_MATRIX[3].xz);
	// clump normal: from a point below the clump centre through the vertex (a soft dome)
	vec3 dome = normalize(vec3(VERTEX.x, clump_height * 0.35 + VERTEX.y * 0.5, VERTEX.z));   // mostly sideways: sky light would grey it
	NORMAL = normalize(mix(NORMAL, dome, 0.45));
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float wt = t * t;
	float gust = 0.55 + 0.35 * sin(TIME * 0.9 + dot(wpos.xz, vec2(0.11, 0.07)))
			+ 0.2 * sin(TIME * 2.1 + wpos.x * 0.5 + wpos.z * 0.37);
	float flutter = 0.12 * sin(TIME * 5.0 + v_var * 30.0 + wpos.x * 2.0);
	vec3 disp = vec3(fnv_wind.x, 0.0, fnv_wind.y) * (0.04 + 0.16 * fnv_wind.z) * (gust + flutter) * wt * clump_height;
	vec2 away = wpos.xz - fnv_player_pos.xz;
	float pd = length(away);
	float push = (1.0 - smoothstep(0.3, 1.2, pd)) * step(abs(wpos.y - fnv_player_pos.y), 2.0);
	disp += vec3(away.x, 0.0, away.y) / max(pd, 0.05) * push * 0.35 * wt * clump_height;
	disp.y -= push * 0.35 * wt * clump_height;
	float s2 = dot(MODEL_MATRIX[0].xyz, MODEL_MATRIX[0].xyz);
	VERTEX += (transpose(mat3(MODEL_MATRIX)) * disp) / max(s2, 1e-8);
}

void fragment() {
	// Clamp vertical UV inside the texel centres so repeat_enable (needed horizontally on wide grass
	// strips) never wraps the dark opaque root texels at V=1 across V=0 as floating tips above blades.
	vec2 ts = vec2(textureSize(tex_diffuse, 0));
	float v_pad = 1.5 / max(ts.y, 64.0);
	vec2 uv = vec2(UV.x, clamp(UV.y, v_pad, 1.0 - v_pad));
	vec4 c = texture(tex_diffuse, uv);
	// Anti-aliased foliage without TAA: sample a natural filtered mip (clamping lod at 2.0 caused
	// severe Nyquist Moire shimmer at >15 m), boost alpha slightly with mip level so blades keep
	// their silhouette width, and fwidth-sharpen into 4x MSAA alpha_to_coverage so blade interiors
	// cover 4/4 samples (100% opaque, never see-through) while 1-pixel edges anti-alias smoothly.
	vec2 px = uv * ts;
	float lod = max(0.0, 0.5 * log2(max(dot(dFdx(px), dFdx(px)), dot(dFdy(px), dFdy(px)))));
	float a = textureLod(tex_diffuse, uv, max(lod - 0.5, 0.0)).a * (1.0 + 0.16 * clamp(lod, 0.0, 3.0));
	float t = clamp(v_t, 0.0, 1.0);
	vec3 col = c.rgb * v_col;
	// per clump: a little brighter/darker, some drier (towards straw)
	col *= 1.0 + (v_var - 0.5) * 2.0 * variation;
	float l = dot(col, vec3(0.299, 0.587, 0.114));
	// soft lighting from all sides greys foliage a little: keep the original saturation
	col = max(mix(vec3(l), col, 1.3), vec3(0.0));
	float wet = clamp(fnv_wetness, 0.0, 1.0);
	ALBEDO = col * mix(1.0, 0.72, wet);
	// Keep ALPHA_SCISSOR_THRESHOLD set so Godot compiles grass into the OPAQUE hardware Z-buffer pass
	// (without it Godot's shader compiler switches to transparent per-MultiMesh sorting, drawing far
	// grass clumps over foreground grass!). alpha_to_coverage_and_one + ALPHA_ANTIALIASING_EDGE gives
	// hardware 4x MSAA edge anti-aliasing with 4/4 opaque blade interiors and full per-pixel depth write.
	ALPHA = a;
	ALPHA_SCISSOR_THRESHOLD = alpha_threshold;
	ALPHA_ANTIALIASING_EDGE = 0.18;
	ALPHA_TEXTURE_COORDINATE = px;
	AO = mix(0.55, 1.0, smoothstep(0.0, 0.6, t));
	AO_LIGHT_AFFECT = 0.3;
	EMISSION = ALBEDO * AO * fnv_ext_ambient;
	float far_k = smoothstep(3.0, 25.0, length(VERTEX));
	ROUGHNESS = mix(0.9, 0.6, wet * (1.0 - far_k));
	SPECULAR = 0.08 + 0.1 * wet * (1.0 - far_k);
	BACKLIGHT = ALBEDO * translucency * (0.4 + 0.6 * t);
	if (!FRONT_FACING) NORMAL = -NORMAL;
	vec3 up_v = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	NORMAL = normalize(mix(NORMAL, up_v, far_k * 0.6));
}
