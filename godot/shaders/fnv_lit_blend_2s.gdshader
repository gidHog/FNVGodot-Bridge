// Variant (alpha-blended, double-sided: NiStencil 'both') - the shader code lives in res://shaders/fnv_lit.gdshaderinc.
shader_type spatial;
render_mode depth_prepass_alpha;
#define FNV_MODE_BLEND
#define FNV_TWO_SIDED
#include "res://shaders/fnv_lit.gdshaderinc"
