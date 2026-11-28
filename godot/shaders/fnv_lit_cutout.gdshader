// Variant (alpha-tested (cutout)) - the shader code lives in res://shaders/fnv_lit.gdshaderinc; edit that file to change all variants.
shader_type spatial;
render_mode cull_disabled;
#define FNV_MODE_CUTOUT
#include "res://shaders/fnv_lit.gdshaderinc"
