// Variant (alpha-tested (cutout), double-sided: NiStencil 'both') - the shader code lives in res://shaders/fnv_lit.gdshaderinc.
shader_type spatial;
render_mode cull_disabled;
#define FNV_MODE_CUTOUT
#include "res://shaders/fnv_lit.gdshaderinc"
