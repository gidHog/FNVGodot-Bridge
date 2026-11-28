// FNV "NoLighting" effect shader (glows, fire cards, light shafts, energy effects, decals).
// Ported from the game's own NOLIGHT004-007 vertex shaders (shaderpackage002.sdp, disassembled):
//   d = |dot(normalize(viewNormal), normalize(viewPos))|
//   t = saturate((d - F.x) / (F.y - F.x));  s = t*t*(3 - 2t)
//   opacity = F.z + s * (F.w - F.z)
// F = BSShaderNoLightingProperty falloff (start angle, stop angle as cosines; start/stop opacity).

uniform sampler2D tex_diffuse : source_color, filter_linear_mipmap, repeat_enable;
uniform bool has_tex = true;
uniform vec4 falloff = vec4(1.0, 0.0, 1.0, 1.0);
uniform bool use_falloff = false;
uniform bool use_vertex_color = true;
uniform vec4 tint : source_color = vec4(1.0);
uniform vec2 uv_scroll = vec2(0.0);
uniform vec4 uv_anim = vec4(0.0);      // keyed timing (see fnv_uv_anim)
// NiTextureTransformController with its real timing: the offset moves by uv_anim.xy over
// uv_anim.z seconds, then holds until the loop restarts at uv_anim.w (e.g. the Tops neon: 2 units
// in 0.8 s, still until 1.63 s). A constant rate scrolled such signs twice as fast and never paused.
vec2 fnv_uv_anim(vec4 a, vec2 rate, float t) {
	if (a.w > 0.0) return a.xy * clamp(mod(t, a.w) / max(a.z, 1e-4), 0.0, 1.0);
	return rate * t;
}

uniform float alpha_scissor = 0.0;   // > 0: alpha test threshold (0..1)
uniform bool stipple_dither = false; // true ONLY on 1-bit DXT1 stippled neon strips (NV_Neon-Lights02.dds)
uniform float emit_mult = 1.0;       // HDR boost so glows bloom like the game
// The game's NOLIGHT pixel shaders output texture x vertex colour x MaterialColor (NiMaterialProperty
// emissive): fire, plasma, neon and beam cards get their colour from it (also when animated).
uniform vec3 material_color : source_color = vec3(1.0);
uniform bool day_fade = false;
uniform float noise_jitter_fps = 0.0;   // > 0: TV static - the noise texture jumps to a random offset this often       // ambient glow FX (lamp halos): fade in daylight like the game's eye adaptation
global uniform float fnv_daylight;
uniform bool use_emittance = false;        // External_Emittance / window flag: tinted by the sky's sun colour (dark at night)
uniform vec3 emittance = vec3(1.0);
uniform float depth_pull = 0.03;          // meters toward the camera (+ distance bias): glow strips/neon decals on roofs never z-fight at grazing angles
uniform float soft_fade_m = 0.0;           // > 0: fade out where the effect meets geometry (light rays through tables/floors)
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;

varying float v_falloff;

void vertex() {
	v_falloff = 1.0;
	if (use_falloff) {
		vec3 vn = normalize((MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 vp = normalize((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
		float d = abs(dot(vn, vp));
		float denom = falloff.y - falloff.x;
		float t = clamp((d - falloff.x) / (abs(denom) < 1e-5 ? 1e-5 : denom), 0.0, 1.0);
		float s = t * t * (3.0 - 2.0 * t);
		v_falloff = falloff.z + s * (falloff.w - falloff.z);
	}
	UV += fnv_uv_anim(uv_anim, uv_scroll, TIME);
	if (depth_pull > 0.0) {
		vec4 vp = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
		float d = length(vp.xyz);
		if (d > 1e-4) {
			// Cached .scn models stored depth_pull=0.01 (1 cm), while The Tops canopy neon sits within
			// 4.6 mm of the roof mesh: enforce >= 5 cm + distance bias so coplanar neon never z-fights.
			float pull = max(depth_pull, 0.05) + d * 0.0025;
			vp.xyz *= max(d - pull, d * 0.5) / d;
		}
		POSITION = PROJECTION_MATRIX * vp;
	}
	if (noise_jitter_fps > 0.0) {
		float f = floor(TIME * noise_jitter_fps);
		UV += fract(vec2(sin(f * 12.9898) * 43758.5453, sin(f * 78.233) * 24634.6345));
	}
}

void fragment() {
	vec4 c = has_tex ? texture(tex_diffuse, UV) : vec4(1.0);
	// Only 1-bit DXT1 stippled neon strips (stipple_dither=true, e.g. NV_Neon-Lights02.dds) smooth
	// binary checkerboard alpha; normal 8-bit glow textures (TeslaCannon_2 fxparttinyglowy.dds) keep
	// their soft gradient alpha and discard strictly below alpha_scissor!
	float stipple_smooth = -1.0;
	if (has_tex && stipple_dither && alpha_scissor > 0.0) {
		vec2 tx = 0.85 / max(vec2(textureSize(tex_diffuse, 0)), vec2(1.0));
		float a_sum = c.a * 4.0
			+ texture(tex_diffuse, UV + vec2(tx.x, 0.0)).a
			+ texture(tex_diffuse, UV - vec2(tx.x, 0.0)).a
			+ texture(tex_diffuse, UV + vec2(0.0, tx.y)).a
			+ texture(tex_diffuse, UV - vec2(0.0, tx.y)).a
			+ texture(tex_diffuse, UV + tx).a * 0.5
			+ texture(tex_diffuse, UV - tx).a * 0.5
			+ texture(tex_diffuse, UV + vec2(tx.x, -tx.y)).a * 0.5
			+ texture(tex_diffuse, UV + vec2(-tx.x, tx.y)).a * 0.5;
		float a_avg = a_sum / 10.0;
		stipple_smooth = smoothstep(alpha_scissor * 0.35, min(alpha_scissor * 1.65, 0.92), a_avg);
	}
	if (use_vertex_color) {
		vec3 vc = max(COLOR.rgb, vec3(0.0));
		c.rgb *= mix(pow((vc + 0.055) / 1.055, vec3(2.4)), vc / 12.92, lessThanEqual(vc, vec3(0.04045)));
		c.a *= COLOR.a;
	}
	if (stipple_smooth >= 0.0) {
		c.a = stipple_smooth * (use_vertex_color ? COLOR.a : 1.0);
	} else if (alpha_scissor > 0.0 && c.a < alpha_scissor) {
		discard;
	}
	c *= tint;
	c.a *= v_falloff;
	if (soft_fade_m > 0.0) {
		float zs = texture(depth_tex, SCREEN_UV).r;
		vec4 sp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, zs, 1.0);
		float scene_d = -sp.z / sp.w;
		float k = clamp((scene_d + VERTEX.z) / soft_fade_m, 0.0, 1.0);   // VERTEX.z is negative in view space
		k = k * k * (3.0 - 2.0 * k);                                     // smooth S-curve contact fade (no hard crease on walls!)
		k *= smoothstep(0.18, 0.95, -VERTEX.z);                          // fade out smoothly when camera walks through beam
		c.a *= k;
	}
#ifdef FNV_EFFECT_ADDITIVE
	// D3D9 added 8-bit alpha directly in gamma space; in Godot's linear HDR framebuffer, raw alpha
	// (e.g. 0.03..0.25 on FXLightBeam* & FXGlowSimpFillRndFltHalf*) is 10x-35x too bright on dark walls
	// and hard-discarding at 0.01 cut a visible ring/cone border! Convert alpha to linear light curve.
	float a_hdr = pow(clamp(c.a, 0.0, 1.0), 2.15) * (emit_mult > 1.05 ? 0.75 : 0.42);
	if (a_hdr < 0.00025) discard;
	vec3 em = use_emittance ? emittance : vec3(1.0);
	ALBEDO = c.rgb * material_color * em * emit_mult * (day_fade ? 1.0 - smoothstep(0.1, 0.5, fnv_daylight) : 1.0);
	ALPHA = clamp(a_hdr, 0.0, 1.0);
#else
	// D3D9 blended soft unlit glow billboards (e.g. 1,746m NVStripLightPollutionDim, FXGlow*, fog sheets)
	// in gamma space: raw c.a = 0.055 in Godot's linear HDR buffer became 8x too bright (36% sRGB orange
	// dome at night) with 8-bit BC3 mach-band rings. Convert soft glow alpha to linear curve + IGN dither,
	// while keeping opaque/alpha-scissored signs at full opacity (1.0^2.15 == 1.0).
	float a_lin = (alpha_scissor > 0.0) ? c.a : pow(clamp(c.a, 0.0, 1.0), 2.15);
	float ign = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
	a_lin = clamp(a_lin + ign * (1.0 / 255.0), 0.0, 1.0);
	if (a_lin < 0.0003) discard;
	vec3 em = use_emittance ? emittance : vec3(1.0);
	ALBEDO = c.rgb * material_color * em * emit_mult * (day_fade ? 1.0 - smoothstep(0.1, 0.5, fnv_daylight) : 1.0);
	ALPHA = a_lin;
#endif
}
