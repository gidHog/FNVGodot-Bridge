class_name FnvPostEffects
extends RefCounted
## GPU Vulkan Compute CompositorEffects for 2026 AAA visual upgrades:
##   1. FnvContactShadowsEffect (PRE_TRANSPARENT): 16-step jittered view-space contact shadow
##      raymarch + 4-tap screen-space micro-cavity occlusion (grounds boots, pebbles, grass,
##      weapon details, and rock crevices without touching smoke/fire/godray transparencies).
##   2. FnvHeatHazeEffect (POST_TRANSPARENT): depth-gated (> 38 m) Mojave desert convective heat
##      shimmer with strict foreground-depth rejection so close NPCs, props, and weapons stay
##      razor-sharp.


class ContactShadowsEffect extends CompositorEffect:
	var rd: RenderingDevice
	var _shader: RID
	var _pipe: RID
	var _ubo: RID
	var _nearest_sampler: RID

	# Updated from main thread (bridge.gd) each frame
	var sun_dir_world := Vector3(0.3, -0.7, 0.4)   # direction light travels; ray marches -sun_dir_world
	var strength := 0.50
	var micro_ao := 0.30
	var ray_length := 0.22
	var thickness := 0.28
	var max_distance := 75.0
	var active := true

	func _init() -> void:
		effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
		access_resolved_color = true
		access_resolved_depth = true
		RenderingServer.call_on_render_thread(_init_compute)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and rd:
			if _pipe.is_valid(): rd.free_rid(_pipe)
			if _shader.is_valid(): rd.free_rid(_shader)
			if _ubo.is_valid(): rd.free_rid(_ubo)
			if _nearest_sampler.is_valid(): rd.free_rid(_nearest_sampler)

	func _init_compute() -> void:
		rd = RenderingServer.get_rendering_device()
		if rd == null: return
		var ss := RDSamplerState.new()
		ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		_nearest_sampler = rd.sampler_create(ss)

		var empty := PackedByteArray(); empty.resize(160)
		_ubo = rd.uniform_buffer_create(160, empty)

		var src := RDShaderSource.new()
		src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		src.source_compute = """#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform image2D color_img;
layout(set = 0, binding = 1) uniform sampler2D depth_tex;
layout(std140, set = 0, binding = 2) uniform Params {
	mat4 proj;
	mat4 inv_proj;
	vec4 light_dir_vs;   // xyz = normalized view-space vector TOWARD light, w = shadow strength
	vec4 cfg;            // x = ray_len, y = thickness, z = micro_ao, w = max_dist
} u;

vec3 reconstruct_vs(vec2 uv, float raw_d) {
	vec4 vp = u.inv_proj * vec4(uv * 2.0 - 1.0, raw_d, 1.0);
	return vp.xyz / vp.w;
}

float linear_dist_at(vec2 uv, float raw_d) {
	vec4 vp = u.inv_proj * vec4(uv * 2.0 - 1.0, raw_d, 1.0);
	return -vp.z / vp.w;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = imageSize(color_img);
	if (px.x >= sz.x || px.y >= sz.y) return;

	float raw_d = texelFetch(depth_tex, px, 0).r;
	if (raw_d <= 0.00015) return;   // sky / infinite far plane in Reverse-Z

	vec2 inv_sz = 1.0 / vec2(sz);
	vec2 uv = (vec2(px) + 0.5) * inv_sz;
	vec3 P = reconstruct_vs(uv, raw_d);
	float dist = -P.z;
	if (dist < 0.30 || dist > u.cfg.w) return;

	float dist_fade = 1.0 - smoothstep(u.cfg.w * 0.65, u.cfg.w, dist);
	float occ = 0.0;

	// 1. 16-step Interleaved Gradient Noise jittered view-space Contact Shadow raymarch
	if (u.light_dir_vs.w > 0.001) {
		float scale_k = mix(0.65, 3.2, clamp(dist / 45.0, 0.0, 1.0));
		float rlen = u.cfg.x * scale_k;
		float thick = u.cfg.y * scale_k;
		float bias = 0.004 + 0.0032 * dist;
		float ign = fract(52.9829189 * fract(dot(vec2(px), vec2(0.06711056, 0.00583715))));
		vec3 L = u.light_dir_vs.xyz;

		for (int i = 0; i < 16; i++) {
			float t = (float(i) + 0.2 + ign * 0.8) * (1.0 / 16.0);
			vec3 Q = P + L * (rlen * t);
			vec4 clip = u.proj * vec4(Q, 1.0);
			if (clip.w <= 0.0001) break;
			vec2 ndc = clip.xy / clip.w;
			vec2 suv = ndc * 0.5 + 0.5;
			if (suv.x < 0.002 || suv.x > 0.998 || suv.y < 0.002 || suv.y > 0.998) break;

			float sd = textureLod(depth_tex, suv, 0.0).r;
			if (sd <= 0.00015) continue;
			float s_dist = linear_dist_at(suv, sd);
			float q_dist = -Q.z;
			float dz = q_dist - s_dist;
			if (dz > bias && dz < thick) {
				float edge = smoothstep(0.002, 0.025, min(min(suv.x, 1.0 - suv.x), min(suv.y, 1.0 - suv.y)));
				float w = (1.0 - t * 0.55) * smoothstep(thick, thick * 0.3, dz) * edge;
				occ = max(occ, w);
				if (occ > 0.85) break;
			}
		}
	}

	// 2. Short-range 4-tap symmetric depth micro-cavity (crevices, boot soles, mortar, rock cracks)
	float cav = 0.0;
	if (u.cfg.z > 0.001 && dist < 32.0) {
		ivec2 ox = ivec2(3, 0);
		ivec2 oy = ivec2(0, 3);
		float dl = linear_dist_at((vec2(clamp(px - ox, ivec2(0), sz - 1)) + 0.5) * inv_sz, texelFetch(depth_tex, clamp(px - ox, ivec2(0), sz - 1), 0).r);
		float dr = linear_dist_at((vec2(clamp(px + ox, ivec2(0), sz - 1)) + 0.5) * inv_sz, texelFetch(depth_tex, clamp(px + ox, ivec2(0), sz - 1), 0).r);
		float du = linear_dist_at((vec2(clamp(px - oy, ivec2(0), sz - 1)) + 0.5) * inv_sz, texelFetch(depth_tex, clamp(px - oy, ivec2(0), sz - 1), 0).r);
		float dd = linear_dist_at((vec2(clamp(px + oy, ivec2(0), sz - 1)) + 0.5) * inv_sz, texelFetch(depth_tex, clamp(px + oy, ivec2(0), sz - 1), 0).r);
		float max_step = 0.06 * (1.0 + dist * 0.12);
		float cx = (abs(dl - dr) < max_step) ? clamp((dist - 0.5 * (dl + dr)) / (0.025 * (1.0 + dist * 0.08)), 0.0, 1.0) : 0.0;
		float cy = (abs(du - dd) < max_step) ? clamp((dist - 0.5 * (du + dd)) / (0.025 * (1.0 + dist * 0.08)), 0.0, 1.0) : 0.0;
		cav = max(cx, cy) * (1.0 - smoothstep(16.0, 32.0, dist));
	}

	float mul = (1.0 - occ * u.light_dir_vs.w * dist_fade) * (1.0 - cav * u.cfg.z);
	if (mul < 0.999) {
		vec4 c = imageLoad(color_img, px);
		c.rgb *= mul;
		imageStore(color_img, px, c);
	}
}
"""
		var spirv := rd.shader_compile_spirv_from_source(src)
		if spirv.compile_error_compute != "":
			push_error("[ContactShadows] compile error: " + spirv.compile_error_compute)
			return
		_shader = rd.shader_create_from_spirv(spirv)
		_pipe = rd.compute_pipeline_create(_shader)

	static func _put_mat4(buf: PackedFloat32Array, base: int, p: Projection) -> void:
		for col in 4:
			var v: Vector4 = p[col]
			buf[base + col * 4 + 0] = v.x
			buf[base + col * 4 + 1] = v.y
			buf[base + col * 4 + 2] = v.z
			buf[base + col * 4 + 3] = v.w

	func _render_callback(_type: int, p_data: RenderData) -> void:
		if not active or rd == null or not _pipe.is_valid(): return
		var bufs := p_data.get_render_scene_buffers() as RenderSceneBuffersRD
		var sdata := p_data.get_render_scene_data() as RenderSceneDataRD
		if bufs == null or sdata == null: return
		var sz := bufs.get_internal_size()
		if sz.x < 8 or sz.y < 8: return

		var proj := sdata.get_cam_projection()
		var inv_proj := proj.inverse()
		var cam_xf := sdata.get_cam_transform()
		# Transform world vector pointing TOWARD the sun (-sun_dir_world) into camera view space
		var to_light_ws := (-sun_dir_world).normalized()
		var to_light_vs := (cam_xf.basis.inverse() * to_light_ws).normalized()

		var fbuf := PackedFloat32Array()
		fbuf.resize(40)   # 40 floats = 160 bytes
		_put_mat4(fbuf, 0, proj)
		_put_mat4(fbuf, 16, inv_proj)
		fbuf[32] = to_light_vs.x; fbuf[33] = to_light_vs.y; fbuf[34] = to_light_vs.z; fbuf[35] = strength
		fbuf[36] = ray_length; fbuf[37] = thickness; fbuf[38] = micro_ao; fbuf[39] = max_distance
		var bytes := fbuf.to_byte_array()
		rd.buffer_update(_ubo, 0, bytes.size(), bytes)

		var view_cnt := bufs.get_view_count()
		for v in view_cnt:
			var col_rid := bufs.get_color_layer(v)
			var dep_rid := bufs.get_depth_layer(v)
			if not col_rid.is_valid() or not dep_rid.is_valid(): continue

			var u0 := RDUniform.new()
			u0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
			u0.binding = 0
			u0.add_id(col_rid)

			var u1 := RDUniform.new()
			u1.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u1.binding = 1
			u1.add_id(_nearest_sampler)
			u1.add_id(dep_rid)

			var u2 := RDUniform.new()
			u2.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
			u2.binding = 2
			u2.add_id(_ubo)

			var uset := UniformSetCacheRD.get_cache(_shader, 0, [u0, u1, u2])
			var cl := rd.compute_list_begin()
			rd.compute_list_bind_compute_pipeline(cl, _pipe)
			rd.compute_list_bind_uniform_set(cl, uset, 0)
			rd.compute_list_dispatch(cl, int(ceil(sz.x / 8.0)), int(ceil(sz.y / 8.0)), 1)
			rd.compute_list_end()


class HeatHazeEffect extends CompositorEffect:
	var rd: RenderingDevice
	var _copy_shader: RID
	var _copy_pipe: RID
	var _haze_shader: RID
	var _haze_pipe: RID
	var _ubo: RID
	var _lin_sampler: RID
	var _near_sampler: RID

	var intensity := 0.0      # 0 at night / indoors / rain; ~1.0 at dry desert noon
	var time_sec := 0.0
	var enabled_opt := true

	func _init() -> void:
		effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
		access_resolved_color = true
		access_resolved_depth = true
		RenderingServer.call_on_render_thread(_init_compute)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and rd:
			for r in [_copy_pipe, _copy_shader, _haze_pipe, _haze_shader, _ubo, _lin_sampler, _near_sampler]:
				if r.is_valid(): rd.free_rid(r)

	func _init_compute() -> void:
		rd = RenderingServer.get_rendering_device()
		if rd == null: return
		var sl := RDSamplerState.new()
		sl.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		sl.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		sl.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		sl.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		_lin_sampler = rd.sampler_create(sl)

		var sn := RDSamplerState.new()
		sn.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		sn.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		sn.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		sn.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		_near_sampler = rd.sampler_create(sn)

		var empty := PackedByteArray(); empty.resize(80)
		_ubo = rd.uniform_buffer_create(80, empty)

		var copy_src := RDShaderSource.new()
		copy_src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		copy_src.source_compute = """#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(rgba16f, set = 0, binding = 0) readonly uniform image2D src_img;
layout(rgba16f, set = 0, binding = 1) writeonly uniform image2D dst_img;
void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = imageSize(src_img);
	if (px.x >= sz.x || px.y >= sz.y) return;
	imageStore(dst_img, px, imageLoad(src_img, px));
}
"""
		var cs := rd.shader_compile_spirv_from_source(copy_src)
		if cs.compile_error_compute == "":
			_copy_shader = rd.shader_create_from_spirv(cs)
			_copy_pipe = rd.compute_pipeline_create(_copy_shader)

		var haze_src := RDShaderSource.new()
		haze_src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		haze_src.source_compute = """#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(rgba16f, set = 0, binding = 0) writeonly uniform image2D out_img;
layout(set = 0, binding = 1) uniform sampler2D src_tex;
layout(set = 0, binding = 2) uniform sampler2D depth_tex;
layout(std140, set = 0, binding = 3) uniform HazeParams {
	mat4 inv_proj;
	vec4 cfg;   // x = intensity, y = time, z = cam_pitch_y, w = unused
} u;

float hash2(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float vnoise(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p);
	vec2 w = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash2(i), hash2(i + vec2(1, 0)), w.x),
	           mix(hash2(i + vec2(0, 1)), hash2(i + vec2(1, 1)), w.x), w.y);
}
float lin_dist(vec2 uv, float raw_d) {
	if (raw_d <= 0.00015) return 1000.0;
	vec4 vp = u.inv_proj * vec4(uv * 2.0 - 1.0, raw_d, 1.0);
	return -vp.z / vp.w;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = imageSize(out_img);
	if (px.x >= sz.x || px.y >= sz.y) return;

	vec2 inv_sz = 1.0 / vec2(sz);
	vec2 uv = (vec2(px) + 0.5) * inv_sz;
	float raw_d = texelFetch(depth_tex, px, 0).r;
	float dist = lin_dist(uv, raw_d);

	// Strictly distant (> 42 m -> 160 m) and faded near the upper sky so only desert ground/horizon shimmers
	float dist_w = smoothstep(42.0, 155.0, dist);
	if (raw_d <= 0.00015) {
		// Horizon sky band only
		dist_w *= smoothstep(0.18, 0.52, uv.y) * 0.45;
	}
	if (dist_w <= 0.002) return;

	float t = u.cfg.y;
	vec2 q1 = vec2(uv.x * 38.0, uv.y * 26.0 + t * 1.85);
	vec2 q2 = vec2(uv.x * 82.0 + 11.3, uv.y * 54.0 + t * 3.10);
	float nx = (vnoise(q1) - 0.5) * 0.65 + (vnoise(q2) - 0.5) * 0.35;
	float ny = (vnoise(q1 + vec2(17.1, 9.4)) - 0.5) * 0.65 + (vnoise(q2 + vec2(5.7, 23.2)) - 0.5) * 0.35;

	vec2 off = vec2(nx, ny * 1.35) * (0.0016 * u.cfg.x * dist_w);
	vec2 suv = clamp(uv + off, inv_sz * 1.5, 1.0 - inv_sz * 1.5);

	// Foreground depth guard: never pull pixels from a close foreground object (< 34 m) onto distant background!
	float s_raw = textureLod(depth_tex, suv, 0.0).r;
	if (lin_dist(suv, s_raw) < 34.0) return;

	vec4 c = textureLod(src_tex, suv, 0.0);
	imageStore(out_img, px, c);
}
"""
		var hs := rd.shader_compile_spirv_from_source(haze_src)
		if hs.compile_error_compute != "":
			push_error("[HeatHaze] compile error: " + hs.compile_error_compute)
			return
		_haze_shader = rd.shader_create_from_spirv(hs)
		_haze_pipe = rd.compute_pipeline_create(_haze_shader)

	func _render_callback(_type: int, p_data: RenderData) -> void:
		if not enabled_opt or intensity <= 0.01 or rd == null or not _haze_pipe.is_valid() or not _copy_pipe.is_valid():
			return
		var bufs := p_data.get_render_scene_buffers() as RenderSceneBuffersRD
		var sdata := p_data.get_render_scene_data() as RenderSceneDataRD
		if bufs == null or sdata == null: return
		var sz := bufs.get_internal_size()
		if sz.x < 16 or sz.y < 16: return

		var ctx := &"fnv_haze"
		var tname := &"color_copy"
		if not bufs.has_texture(ctx, tname):
			var usage := RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
			bufs.create_texture(ctx, tname, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, usage, RenderingDevice.TEXTURE_SAMPLES_1, sz, 1, 1, true, false)

		var inv_proj := sdata.get_cam_projection().inverse()
		var fbuf := PackedFloat32Array(); fbuf.resize(20)
		ContactShadowsEffect._put_mat4(fbuf, 0, inv_proj)
		fbuf[16] = intensity; fbuf[17] = time_sec; fbuf[18] = 0.0; fbuf[19] = 0.0
		var bytes := fbuf.to_byte_array()
		rd.buffer_update(_ubo, 0, bytes.size(), bytes)

		var gx := int(ceil(sz.x / 8.0))
		var gy := int(ceil(sz.y / 8.0))
		for v in bufs.get_view_count():
			var col_rid := bufs.get_color_layer(v)
			var tmp_rid := bufs.get_texture_slice(ctx, tname, v, 0, 1, 1)
			var dep_rid := bufs.get_depth_layer(v)
			if not col_rid.is_valid() or not tmp_rid.is_valid() or not dep_rid.is_valid(): continue

			# Pass 1: copy color_layer -> color_copy
			var cu0 := RDUniform.new(); cu0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; cu0.binding = 0; cu0.add_id(col_rid)
			var cu1 := RDUniform.new(); cu1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; cu1.binding = 1; cu1.add_id(tmp_rid)
			var cset := UniformSetCacheRD.get_cache(_copy_shader, 0, [cu0, cu1])
			var cl1 := rd.compute_list_begin()
			rd.compute_list_bind_compute_pipeline(cl1, _copy_pipe)
			rd.compute_list_bind_uniform_set(cl1, cset, 0)
			rd.compute_list_dispatch(cl1, gx, gy, 1)
			rd.compute_list_end()

			# Pass 2: depth-gated desert mirage sample from color_copy -> color_layer
			var hu0 := RDUniform.new(); hu0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; hu0.binding = 0; hu0.add_id(col_rid)
			var hu1 := RDUniform.new(); hu1.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; hu1.binding = 1; hu1.add_id(_lin_sampler); hu1.add_id(tmp_rid)
			var hu2 := RDUniform.new(); hu2.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; hu2.binding = 2; hu2.add_id(_near_sampler); hu2.add_id(dep_rid)
			var hu3 := RDUniform.new(); hu3.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER; hu3.binding = 3; hu3.add_id(_ubo)
			var hset := UniformSetCacheRD.get_cache(_haze_shader, 0, [hu0, hu1, hu2, hu3])
			var cl2 := rd.compute_list_begin()
			rd.compute_list_bind_compute_pipeline(cl2, _haze_pipe)
			rd.compute_list_bind_uniform_set(cl2, hset, 0)
			rd.compute_list_dispatch(cl2, gx, gy, 1)
			rd.compute_list_end()
