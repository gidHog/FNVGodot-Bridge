shader_type spatial;
// Pip-Boy screen: the game draws its Pip-Boy menus into a render target that it puts on the
// 'pipboyscreen' mesh. Godot renders the mirrored menu UI into a viewport and shows it here.
// Tune uv_scale/uv_offset in F8 if the menu sits off-center on the screen.
render_mode unshaded, cull_disabled;

uniform sampler2D screen_tex : source_color, filter_linear_mipmap;
// pipboyscreen_0 UVs in pipboyarm.nif span [0.0 .. 0.753] (768/1024 of D3D9's power-of-two RT) for
// FNV's native 1024x768 Pip-Boy UI layout -> ~1.328 maps [0..1024, 0..768] cleanly inside the bezel.
uniform vec2 uv_scale = vec2(1.328, 1.315);
uniform vec2 uv_offset = vec2(0.008, -0.004);
uniform float brightness = 1.08;     // keeps Vault Boy & text below HDR bloom/AgX white desaturation
uniform float scanlines = 0.08;
uniform float vignette = 0.35;
uniform vec3 backlight : source_color = vec3(0.012, 0.016, 0.008);

void fragment() {
	vec2 uv = UV * uv_scale + uv_offset;
	vec3 c = backlight;
	if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
		vec4 s = texture(screen_tex, uv);
		c += s.rgb * s.a;
	}
	float scan = 1.0 - scanlines * (0.5 + 0.5 * sin(uv.y * 768.0 * 3.14159));
	vec2 d = uv - 0.5;
	float vig = clamp(1.0 - vignette * dot(d, d) * 1.6, 0.0, 1.0);
	float flicker = 0.985 + 0.015 * sin(TIME * 53.0);
	ALBEDO = c * brightness * scan * vig * flicker;
}
