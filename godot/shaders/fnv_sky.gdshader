// FNV sky: the game's live sky colors (Sky::skyUpper/skyLower/horizon) shaped by an atmosphere
// model, sun disc + Mie glow from the mirrored game sun, and raymarched volumetric clouds whose
// coverage comes from the current weather's own cloud textures (and the weather's cloudiness).
shader_type sky;
render_mode use_half_res_pass;   // the clouds are raymarched at half resolution (quarter showed jagged edges)

uniform vec3 sky_top_color : source_color = vec3(0.35, 0.5, 0.75);
uniform vec3 sky_horizon_color : source_color = vec3(0.85, 0.75, 0.6);
uniform vec3 ground_bottom_color : source_color = vec3(0.4, 0.38, 0.35);
uniform vec3 ground_horizon_color : source_color = vec3(0.85, 0.75, 0.6);
uniform vec3 sun_tint : source_color = vec3(1.0, 0.9, 0.7);
uniform float sky_energy_multiplier = 1.0;

uniform sampler2D cloud0 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D cloud1 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D cloud2 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D cloud3 : source_color, filter_linear_mipmap, repeat_enable;
uniform vec4 cloud_enabled = vec4(0.0);
uniform vec4 cloud_speed = vec4(0.0);      // weather cloudSpeed bytes
uniform vec2 wind_dir = vec2(1.0, 0.3);
global uniform float fnv_cloudiness;     // weather (weather_fx): 0.3 fair .. 1 storm
global uniform float fnv_daylight;       // 0 at night, 1 by day (prevents dark overcast/Jacobstown sky colours reading as midnight!)
uniform float volume_clouds = 1.0;       // volumetric clouds (0 = only the game's flat layers)

// --- volumetric cloud layer (metres above the viewer) ---
uniform float cloud_bottom = 1400.0;
uniform float cloud_top = 3600.0;
uniform float cloud_scale = 0.00018;     // noise frequency (1/m): cloud size ~ 2-6 km
uniform float cloud_density_k = 0.012;   // extinction per metre at full density
uniform int cloud_steps = 24;

float hash3(vec3 p) { p = fract(p * 0.1031); p += dot(p, p.zyx + 31.32); return fract((p.x + p.y) * p.z); }   // no sin(): no GPU precision artifacts
float noise3(vec3 p) {
	vec3 i = floor(p); vec3 f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash3(i), hash3(i + vec3(1,0,0)), f.x), mix(hash3(i + vec3(0,1,0)), hash3(i + vec3(1,1,0)), f.x), f.y),
		mix(mix(hash3(i + vec3(0,0,1)), hash3(i + vec3(1,0,1)), f.x), mix(hash3(i + vec3(0,1,1)), hash3(i + vec3(1,1,1)), f.x), f.y), f.z);
}
float fbm4(vec3 p) {
	float v = 0.0; float a = 0.5;
	for (int i = 0; i < 4; i++) { v += a * noise3(p); p *= 2.07; a *= 0.5; }
	return v;
}

vec4 layer(sampler2D t, vec2 uv, float speed, float on) {
	if (on < 0.5) return vec4(0.0);
	return texture(t, uv + wind_dir * TIME * speed * 0.00004);
}

// the weather's own cloud textures as a coverage map over the sky (where the game puts clouds)
float game_coverage(vec2 uv) {
	float c = 0.0;
	c = max(c, layer(cloud0, uv, cloud_speed.x, cloud_enabled.x).a);
	c = max(c, layer(cloud1, uv * 1.3, cloud_speed.y, cloud_enabled.y).a);
	c = max(c, layer(cloud2, uv * 0.8, cloud_speed.z, cloud_enabled.z).a);
	c = max(c, layer(cloud3, uv * 1.6, cloud_speed.w, cloud_enabled.w).a);
	return c;
}

// density at a point of the cloud layer (p in metres, y = height above the viewer)
float cloud_density(vec3 p, float coverage_bias) {
	float hf = clamp((p.y - cloud_bottom) / (cloud_top - cloud_bottom), 0.0, 1.0);
	// cumulus profile: flat-ish bases, rounded tops
	float profile = smoothstep(0.0, 0.12, hf) * smoothstep(1.0, 0.45, hf);
	vec3 w = vec3(wind_dir.x, 0.0, wind_dir.y) * TIME * (6.0 + cloud_speed.x * 0.08);
	vec3 q = (p + w) * cloud_scale;
	float base = fbm4(q + vec3(0.0, TIME * 0.0004, 0.0));
	float cover = clamp(fnv_cloudiness * 0.85 + coverage_bias, 0.0, 1.0);
	float d = base - (1.0 - cover) * 0.75;
	d = d * profile;
	if (d <= 0.0) return 0.0;
	d -= (noise3(q * 6.0) - 0.5) * 0.12 * (1.0 - hf * 0.5);   // erosion: wispy edges
	return smoothstep(0.0, 0.35, d);
}

float hg(float c, float g) { float g2 = g * g; return (1.0 - g2) / (12.566 * pow(1.0 + g2 - 2.0 * g * c, 1.5)); }

// raymarch the cloud layer along d; returns (scattered light, transmittance)
vec4 march_clouds(vec3 d, vec3 sun_dir, vec3 sun_col, vec3 amb_top, vec3 amb_bottom, float day) {
	if (d.y < 0.01) return vec4(0.0, 0.0, 0.0, 1.0);
	float t0 = cloud_bottom / d.y;
	float t1 = min(cloud_top / d.y, t0 + 25000.0);
	if (t0 > 60000.0) return vec4(0.0, 0.0, 0.0, 1.0);
	// coverage from the game's textures at the layer (same projection as the flat layers)
	vec2 uv = d.xz / (d.y + 0.12) * 0.35;
	float gcov = game_coverage(uv);
	float bias = (gcov - 0.3) * 0.5;
	float steps = float(cloud_steps);
	float dt = (t1 - t0) / steps;
	vec2 fc = d.xz / (d.y + 0.05) * 900.0;
	float jitter = fract(52.9829189 * fract(dot(floor(fc), vec2(0.06711056, 0.00583715))));
	float T = 1.0;
	vec3 L = vec3(0.0);
	float cos_s = dot(d, sun_dir);
	float phase = mix(hg(cos_s, 0.65), hg(cos_s, -0.25), 0.3);   // forward silver lining + some back-scatter
	for (int i = 0; i < 64; i++) {
		if (i >= cloud_steps || T < 0.02) break;
		float t = t0 + (float(i) + jitter) * dt;
		vec3 p = d * t;
		float dens = cloud_density(p, bias);
		if (dens > 0.0) {
			// light reaching this point: two samples towards the sun (self-shadowing)
			float s1 = cloud_density(p + sun_dir * 250.0, bias);
			float s2 = cloud_density(p + sun_dir * 700.0, bias);
			float od = (s1 * 250.0 + s2 * 450.0) * cloud_density_k;
			float beer = exp(-od);
			float powder = 1.0 - exp(-od * 2.0);                  // dark edges facing the sun
			float hf = clamp((p.y - cloud_bottom) / (cloud_top - cloud_bottom), 0.0, 1.0);
			vec3 amb = mix(amb_bottom, amb_top, hf);              // sky light: brighter on top
			// single scattering + an octave of multiple scattering (keeps thick/storm clouds grey,
			// not black: light diffuses through them)
			vec3 sun_l = sun_col * (beer * mix(1.0, powder * 2.0, 0.5) * phase * 6.0 + exp(-od * 0.25) * 0.35);
			vec3 S = (sun_l + amb) * dens;
			float ext = dens * cloud_density_k;
			float Ts = exp(-ext * dt);
			L += T * S * (1.0 - Ts) / max(ext, 1e-5) * cloud_density_k;   // energy-conserving step
			T *= Ts;
		}
	}
	// distant clouds fade into the horizon haze
	float fade = smoothstep(0.0, 0.12, d.y);
	return vec4(L * fade, mix(1.0, T, fade));
}

// atmosphere: the game's sky colours as the anchor, with physical shape - air mass brightens and
// warms the horizon, a low sun reddens the sky around it (Rayleigh/Mie optical depth)
vec3 atmosphere(vec3 d, vec3 sun_dir, float day, float sun_e) {
	float h = d.y;
	if (h < 0.0) return mix(ground_horizon_color, ground_bottom_color, clamp(-h * 3.0, 0.0, 1.0));
	float airmass = 1.0 / (h + 0.15 * pow(93.885 - degrees(acos(clamp(h, 0.0, 1.0))) + 1e-3, -1.253) + 1e-3);
	airmass = clamp(airmass, 1.0, 38.0);
	float k = clamp((airmass - 1.0) / 12.0, 0.0, 1.0);
	// Chappuis ozone zenith deepening + tight Mojave horizon dust band (keeps upper sky crisp Mojave blue)
	vec3 zenith = sky_top_color * mix(vec3(1.0), vec3(0.82, 0.94, 1.16), day * (1.0 - k));
	vec3 dust_belt = mix(sky_horizon_color, sun_tint * 0.85 + vec3(0.14, 0.12, 0.09), 0.09 * day);
	vec3 col = mix(zenith, dust_belt, pow(k, 0.92));
	float cos_s = dot(d, sun_dir);
	float low = 1.0 - clamp(sun_dir.y * 2.5, 0.0, 1.0);
	// sunset: extinction along the long path tints the sky near the sun towards orange/red
	vec3 rayleigh = vec3(5.8, 13.5, 33.1) * 0.012;
	vec3 sunset = sun_tint * exp(-rayleigh * airmass * 0.6);
	col += sunset * max(cos_s, 0.0) * low * k * 0.85 * day * sun_e;
	// Dual-lobe Mie solar aureole (tight glare + wide desert aerosol halo) + crisp solar disc
	float disc = smoothstep(0.99993, 0.999985, cos_s);
	float mie_tight = hg(cos_s, 0.88) * 0.55;
	float mie_wide = hg(cos_s, 0.58) * (0.28 + 0.75 * low);
	col += (sun_tint * disc * mix(2.5, 14.0, day) + sun_tint * (mie_tight + mie_wide) * day) * sun_e;
	// Mojave night stars: subtle multi-magnitude starfield when the sun is down
	if (day < 0.85 && h > 0.02) {
		vec3 sd = normalize(d);
		vec3 cell = floor(sd * 260.0);
		float sh = hash3(cell);
		if (sh > 0.9935) {
			vec3 center = normalize((cell + 0.5) / 260.0);
			float ang = length(sd - center) * 260.0;
			float spot = smoothstep(0.42, 0.04, ang);
			float twinkle = 0.78 + 0.22 * sin(TIME * (1.5 + fract(sh * 97.0) * 3.0) + sh * 400.0);
			float mag = pow((sh - 0.9935) / 0.0065, 1.6);
			vec3 scol = mix(vec3(0.75, 0.84, 1.0), vec3(1.0, 0.92, 0.78), fract(sh * 31.7));
			col += scol * spot * mag * twinkle * 0.42 * (1.0 - smoothstep(0.15, 0.75, day)) * smoothstep(0.02, 0.28, h);
		}
	}
	return col;
}

void sky() {
	vec3 d = EYEDIR;
	vec3 sun_dir = LIGHT0_ENABLED ? LIGHT0_DIRECTION : vec3(0.0, 1.0, 0.0);
	float sun_e = LIGHT0_ENABLED ? LIGHT0_ENERGY * 0.25 : 0.0;
	// Use fnv_daylight directly (1 by day even under dark Jacobstown storm clouds; 0 at night so
	// Strip/wasteland horizon colours never trick midnight into looking like overcast afternoon!)
	float day = clamp(fnv_daylight, 0.0, 1.0);
	float cloud_k = mix(0.035, 1.0, day);
	float storm = clamp((fnv_cloudiness - 0.5) * 2.0, 0.0, 1.0);

	if (AT_HALF_RES_PASS) {
		// clouds only (cubemap/radiance passes skip them: too costly per face, barely visible)
		if (volume_clouds > 0.0 && d.y > 0.0) {
			vec3 white_sun = mix(sun_tint, vec3(1.0, 0.97, 0.92), 0.55 * day);
			vec3 sun_col = white_sun * LIGHT0_ENERGY * 0.34 * cloud_k * (1.0 - storm * 0.35);
			vec3 base_sky = max(mix(sky_top_color, vec3(0.78, 0.84, 0.92), 0.42 * day), white_sun * 0.24 * day);
			vec3 amb_top = base_sky * cloud_k * 2.15;
			vec3 amb_bottom = amb_top * mix(0.62, 0.48, storm);
			vec4 c = march_clouds(d, sun_dir, sun_col, amb_top, amb_bottom, day);
			COLOR = c.rgb;
			ALPHA = 1.0 - c.a;
		} else {
			COLOR = vec3(0.0); ALPHA = 0.0;
		}
	} else {

	vec3 col = atmosphere(d, sun_dir, day, sun_e);
	if (d.y > 0.0) {
		vec2 uv = d.xz / (d.y + 0.12) * 0.35;
		float fade = smoothstep(0.0, 0.15, d.y);
		if (volume_clouds > 0.0 && !AT_CUBEMAP_PASS) {
			// premultiplied clouds from the half-res pass over the atmosphere (occludes stars too)
			col = col * (1.0 - HALF_RES_COLOR.a) + HALF_RES_COLOR.rgb;
		} else {
			// game's flat layers (cubemap passes, or volumetrics off)
			vec4 c = vec4(0.0); vec4 l;
			l = layer(cloud0, uv, cloud_speed.x, cloud_enabled.x); c = mix(c, l, l.a);
			l = layer(cloud1, uv * 1.3, cloud_speed.y, cloud_enabled.y); c = mix(c, l, l.a);
			l = layer(cloud2, uv * 0.8, cloud_speed.z, cloud_enabled.z); c = mix(c, l, l.a);
			l = layer(cloud3, uv * 1.6, cloud_speed.w, cloud_enabled.w); c = mix(c, l, l.a);
			col = mix(col, c.rgb * mix(sky_horizon_color, sun_tint, 0.6) * 1.4 * cloud_k, c.a * fade);
		}
	}
	COLOR = col * sky_energy_multiplier;
	}
}
