// Variant (alpha-blended) - the shader code lives in fnv_particle.gdshaderinc; edit that file to change all variants.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, skip_vertex_transform;
#define FNV_PARTICLE_LIT
#include "fnv_particle.gdshaderinc"
