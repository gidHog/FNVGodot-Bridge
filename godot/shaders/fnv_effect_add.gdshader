// Variant (additive) - the shader code lives in fnv_effect.gdshaderinc; edit that file to change all variants.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;
#define FNV_EFFECT_ADDITIVE
#include "fnv_effect.gdshaderinc"
