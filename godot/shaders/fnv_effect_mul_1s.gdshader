// Single-sided variant (game: back faces culled unless NiStencil says both) (multiply: NiAlphaProperty src ZERO/dst SRC_COLOR or src DEST_COLOR/dst ZERO) - darkening
// decals such as the shading around floor safes. Code lives in fnv_effect.gdshaderinc.
shader_type spatial;
render_mode unshaded, blend_mul, depth_draw_never, cull_back, fog_disabled;
#include "fnv_effect.gdshaderinc"
