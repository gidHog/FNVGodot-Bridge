shader_type spatial;
// FNV water, modernised (colours, noise and wind still come from the game's water type, WATR):
//  - Beer-Lambert absorption: the deeper the water, the more the shallow colour turns into the
//    deep colour, per channel (red disappears first)
//  - refraction of what lies below, weaker in shallow water
//  - caustics: moving light patterns on the ground in shallow water
//  - foam where the water meets the shore or objects (screen depth difference)
//  - reflections: Godot's SSR + sky radiance, Fresnel weighted; glossy at grazing angles
render_mode blend_mix, depth_draw_always, cull_disabled, specular_schlick_ggx;

uniform sampler2D noise_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform bool has_noise = false;
uniform vec4 shallow_color : source_color = vec4(0.16, 0.27, 0.24, 1.0);
uniform vec4 deep_color : source_color = vec4(0.03, 0.08, 0.09, 1.0);
uniform float depth_fade = 4.0;      // meters until fully deep
uniform float uv_scale = 0.04;       // noise tiles per meter
uniform vec2 wind = vec2(0.012, 0.008);
uniform float refraction = 0.025;
uniform float foam_width = 0.05;     // meters of subtle edge foam (0.35 turned shallow fountains solid white)
uniform float caustics_strength = 0.12;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, filter_linear_mipmap;
global uniform float fnv_wetness;    // rain: rougher, choppier surface

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float hash(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
float vnoise(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p); vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
// cheap caustics: two moving, warped cell patterns multiplied (bright thin lines)
float caustics(vec2 p, float t) {
	vec2 q = p + vec2(vnoise(p * 0.7 + t * 0.3), vnoise(p * 0.7 - t * 0.27)) * 1.5;
	float a = abs(sin(q.x * 3.1 + t) + sin(q.y * 2.7 - t * 0.8));
	float b = abs(sin((q.x + q.y) * 2.3 - t * 1.1) + sin((q.x - q.y) * 2.9 + t * 0.6));
	return pow(clamp(1.0 - a * 0.5, 0.0, 1.0), 6.0) + pow(clamp(1.0 - b * 0.5, 0.0, 1.0), 6.0);
}

void fragment() {
	vec2 uv = world_pos.xz * uv_scale;
	float chop = 1.0 + fnv_wetness * 0.8;
	vec3 n = vec3(0.0, 0.0, 1.0);
	if (has_noise) {
		vec3 n1 = texture(noise_tex, uv + wind * TIME).xyz * 2.0 - 1.0;
		vec3 n2 = texture(noise_tex, uv * 1.7 - wind.yx * TIME * 1.3).xyz * 2.0 - 1.0;
		vec3 n3 = texture(noise_tex, uv * 4.3 + wind.yx * TIME * 2.1).xyz * 2.0 - 1.0;   // fine ripples
		n = normalize(vec3((n1.xy + n2.xy + n3.xy * 0.5) * chop, 2.0));
	}
	NORMAL_MAP = n * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = 0.6;

	// water depth behind this pixel (linear meters) and the floor's world position
	float d_raw = texture(depth_tex, SCREEN_UV).r;
	vec4 ndc = vec4(SCREEN_UV * 2.0 - 1.0, d_raw, 1.0);
	vec4 vpos = INV_PROJECTION_MATRIX * ndc; vpos.xyz /= vpos.w;
	float depth = clamp((-vpos.z) - (-VERTEX.z), 0.0, 100.0);
	vec3 floor_w = (INV_VIEW_MATRIX * vec4(vpos.xyz, 1.0)).xyz;
	float k = clamp(depth / depth_fade, 0.0, 1.0);

	// refraction (less where shallow, so the shoreline doesn't swim)
	vec2 ruv = SCREEN_UV + n.xy * refraction * smoothstep(0.0, 1.5, depth);
	vec3 below = texture(screen_tex, ruv).rgb;
	// caustics on the floor in shallow water (fade out with depth)
	float caus = caustics(floor_w.xz * 0.6, TIME * 0.9) * caustics_strength * smoothstep(0.04, 0.25, depth) * (1.0 - smoothstep(0.4, 3.0, depth));
	below += min(below, vec3(0.8)) * caus;
	// Beer-Lambert absorption: per channel, towards the water type's shallow/deep colour
	vec3 absorb = exp(-depth / max(depth_fade, 0.1) * vec3(2.2, 1.0, 0.75));
	vec3 shallow_tinted = mix(below * mix(vec3(0.92), shallow_color.rgb * 1.2, 0.55), shallow_color.rgb * 0.75, 0.22);
	vec3 water = mix(deep_color.rgb, shallow_tinted, absorb);
	// subtle foam right at shoreline contact (never flooding shallow basins white)
	float foam = (d_raw > 0.0001) ? (1.0 - smoothstep(0.0, foam_width, depth)) : 0.0;
	foam *= smoothstep(0.45, 0.85, vnoise(world_pos.xz * 3.0 + TIME * 0.4) * 0.7 + vnoise(world_pos.xz * 9.0 - TIME * 0.3) * 0.3);
	foam *= 0.22;
	ALBEDO = mix(water, vec3(0.78, 0.80, 0.78), foam);
	float fres = pow(1.0 - clamp(dot(normalize(VIEW), n), 0.0, 1.0), 5.0);
	ROUGHNESS = mix(0.05 + fnv_wetness * 0.06, 0.45, foam);
	METALLIC = 0.0;
	SPECULAR = mix(0.55 + fres * 0.35, 0.3, foam);
	ALPHA = clamp(0.48 + k * 0.45 + fres * 0.35 + foam, 0.0, 0.96);
}
