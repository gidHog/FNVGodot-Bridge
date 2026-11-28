// Single-sided variant (game: back faces culled unless NiStencil says both) (alpha-blended) - the shader code lives in fnv_effect.gdshaderinc; edit that file to change all variants.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_back;
#include "fnv_effect.gdshaderinc"
