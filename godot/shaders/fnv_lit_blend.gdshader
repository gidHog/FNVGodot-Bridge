// Variant (alpha-blended) - the shader code lives in res://shaders/fnv_lit.gdshaderinc; edit that file to change all variants.
shader_type spatial;
render_mode depth_prepass_alpha;
#define FNV_MODE_BLEND
#include "res://shaders/fnv_lit.gdshaderinc"
