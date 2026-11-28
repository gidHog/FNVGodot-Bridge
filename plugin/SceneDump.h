#pragma once
// F6 scene dump: everything the game has around the player, so missing/incorrect rendering in
// Godot can be diagnosed from the report (GodotBridge_scene.txt). Only POD reads, SEH-guarded.
#include <cstdio>
#include <cmath>
#include <unordered_set>
#include "Offsets.h"
#include "Debug.h"

namespace scenedump {

inline const char* S(const char* p) { return p ? p : ""; }

inline bool SafeName(const void* obj, char* out, size_t cap)
{
	__try { const char* n = rd<const char*>(obj, 0x08); out[0] = 0; if (n) strncpy_s(out, cap, n, _TRUNCATE); return true; }
	__except (EXCEPTION_EXECUTE_HANDLER) { out[0] = 0; return false; }
}

inline bool SafeStr(const char* p, char* out, size_t cap)
{
	__try { out[0] = 0; if (p) strncpy_s(out, cap, p, _TRUNCATE); return true; }
	__except (EXCEPTION_EXECUTE_HANDLER) { out[0] = 0; return false; }
}

// one geometry: shader property class/type/flags, live textures, alpha property, data
inline void Geometry(FILE* f, const void* g, int depth)
{
	__try
	{
		const void* gd = rd<const void*>(g, 0xB8);
		const void* sp = rd<const void*>(g, 0xA8);
		const void* ap = rd<const void*>(g, 0x9C);
		const void* skin = rd<const void*>(g, 0xBC);
		fprintf(f, "%*s  data=%s verts=%u skin=%s", depth * 2, "", gd ? dbg::RttiName(gd) : "-", gd ? rd<uint16_t>(gd, 0x08) : 0, skin ? "yes" : "no");
		if (ap) fprintf(f, " alpha(flags=%04X thr=%u)", rd<uint16_t>(ap, 0x18), rd<uint8_t>(ap, 0x1A));
		fprintf(f, "\n");
		if (sp)
		{
			fprintf(f, "%*s  shader=%s type=%u f1=%08X f2=%08X alpha=%.2f envscale=%.2f", depth * 2, "", dbg::RttiName(sp),
				rd<uint32_t>(sp, 0x1C), rd<uint32_t>(sp, 0x20), rd<uint32_t>(sp, 0x24), rd<float>(sp, 0x28), rd<float>(sp, 0x30));
			char buf[260];
			const void* src = rd<const void*>(sp, 0x60);
			if (src && SafeStr(rd<const char*>(src, 0x30), buf, sizeof(buf)) && buf[0]) fprintf(f, " src=%s", buf);
			if (SafeStr(rd<const char*>(sp, 0x64), buf, sizeof(buf)) && buf[0] && buf[0] > 31) fprintf(f, " path=%s", buf);
			const uint8_t* mat = rd<const uint8_t*>(g, 0xA4);   // NiMaterialProperty: emissive @28, alpha @3C, emitMult @40
			if (mat) fprintf(f, " emissive=(%.2f %.2f %.2f)x%.2f matalpha=%.2f", *(const float*)(mat + 0x28), *(const float*)(mat + 0x2C),
				*(const float*)(mat + 0x30), *(const float*)(mat + 0x40), *(const float*)(mat + 0x3C));
			fprintf(f, "\n");
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { fprintf(f, "%*s  (unreadable geometry)\n", depth * 2, ""); }
}

inline void Node(FILE* f, const void* obj, int depth, int& lines)
{
	if (!obj || depth > 14 || lines > 600) return;
	char name[128]; SafeName(obj, name, sizeof(name));
	const char* cls = "?"; uint32_t flags = 0; const void* ctrl = nullptr; float pos[3] = {};
	bool geom = false, node = false; const void* const* kids = nullptr; uint16_t nk = 0;
	__try
	{
		cls = dbg::RttiName(obj);
		flags = rd<uint32_t>(obj, off::AV_flags);
		ctrl = rd<const void*>(obj, 0x0C);
		memcpy(pos, ptr<float>(obj, off::AV_worldPos), 12);
		geom = dbg::IsA(obj, "NiGeometry");
		node = dbg::IsA(obj, "NiNode");
		if (node) { kids = rd<const void* const*>(obj, 0xA0); nk = rd<uint16_t>(obj, 0xA6); }
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { fprintf(f, "%*s(unreadable)\n", depth * 2, ""); return; }
	fprintf(f, "%*s%s '%s' flags=%08X%s%s", depth * 2, "", cls, name, flags, (flags & 1) ? " CULLED" : "", (flags & 0x20000) ? "" : "");
	if (ctrl) { const char* cc = "?"; __try { cc = dbg::RttiName(ctrl); } __except (EXCEPTION_EXECUTE_HANDLER) {} fprintf(f, " ctrl=%s", cc); }
	{ float ls = 1.f, ws = 1.f; __try { ls = rd<float>(obj, 0x64); ws = rd<float>(obj, off::AV_worldTransform + 48); } __except (EXCEPTION_EXECUTE_HANDLER) {}
	  fprintf(f, " pos=(%.0f %.0f %.0f) lscale=%.2f wscale=%.2f\n", pos[0], pos[1], pos[2], ls, ws); }
	++lines;
	if (geom) { Geometry(f, obj, depth); lines += 2; return; }
	for (uint16_t i = 0; kids && i < nk; ++i)
	{
		const void* k = nullptr;
		__try { k = kids[i]; } __except (EXCEPTION_EXECUTE_HANDLER) { break; }
		if (k) Node(f, k, depth + 1, lines);
	}
}

// every scene light: on/off, culled self/parents, color, radius, fade, parent chain names
inline void Lights(FILE* f)
{
	__try
	{
		const void* ssn = *(const void**)off::ShadowSceneNode_Ptr;
		if (!ssn) return;
		struct DNode { const DNode* next; const DNode* prev; const void* data; };
		const DNode* n = *(const DNode* const*)((const uint8_t*)ssn + off::SSN_sceneLights);
		int i = 0;
		for (; n && i < 512; n = n->next, ++i)
		{
			const void* ld = n->data; if (!ld) continue;
			const uint8_t* l = rd<const uint8_t*>(ld, off::LD_light); if (!l) continue;
			const float* c = ptr<float>(l, off::Light_diffuse);
			const float* p = ptr<float>(l, off::AV_worldPos);
			char nm[96]; SafeName(l, nm, sizeof(nm));
			fprintf(f, "light %p '%s' %s type=%u switch=%u flags=%08X color=(%.2f %.2f %.2f) radius=%.0f fade=%.2f pos=(%.0f %.0f %.0f)\n",
				l, nm, dbg::RttiName(l), rd<uint8_t>(l, off::Effect_type), rd<uint8_t>(l, off::Effect_switchState),
				rd<uint32_t>(l, off::AV_flags), c[0], c[1], c[2], rd<float>(l, off::PointLight_radius), rd<float>(l, off::Light_fade), p[0], p[1], p[2]);
			fprintf(f, "   parents:");
			const uint8_t* par = rd<const uint8_t*>(l, 0x18);
			for (int d = 0; par && d < 8; ++d)
			{
				char pn[96]; SafeName(par, pn, sizeof(pn));
				uint32_t pf = rd<uint32_t>(par, off::AV_flags);
				fprintf(f, " '%s'%s", pn, (pf & 1) ? "[CULLED]" : "");
				par = rd<const uint8_t*>(par, 0x18);
			}
			fprintf(f, "\n   lightingdata:");
			for (int k = 0; k < 16; ++k) fprintf(f, " %08X", rd<uint32_t>(ld, k * 4));
			fprintf(f, "\n");
		}
		fprintf(f, "(%d scene lights)\n", i);
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { fprintf(f, "(light list unreadable)\n"); }
}

// Scene-graph branches that belong to no reference (temporary effects such as bullet impacts,
// decals, projectiles, weather, sky): Godot mirrors references only, so whatever is visible in
// the game but missing in Godot should show up here. Culled branches and reference roots are
// skipped; structure is printed to depth 4, deeper nodes only within 3000 units of the camera.
inline void Unowned(FILE* f, const void* obj, int depth, const std::unordered_set<const void*>& refRoots, const float* cam, int& lines)
{
	if (!obj || depth > 12 || lines > 2500 || refRoots.count(obj)) return;
	char name[128]; SafeName(obj, name, sizeof(name));
	const char* cls = "?"; uint32_t flags = 0; float pos[3] = {};
	bool geom = false; const void* const* kids = nullptr; uint16_t nk = 0;
	__try
	{
		cls = dbg::RttiName(obj);
		flags = rd<uint32_t>(obj, off::AV_flags);
		memcpy(pos, ptr<float>(obj, off::AV_worldPos), 12);
		geom = dbg::IsA(obj, "NiGeometry");
		if (dbg::IsA(obj, "NiNode")) { kids = rd<const void* const*>(obj, 0xA0); nk = rd<uint16_t>(obj, 0xA6); }
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return; }
	if ((flags & 1) && depth > 2) return;   // Godot mode culls the world roots themselves: look inside those
	float dx = pos[0] - cam[0], dy = pos[1] - cam[1], dz = pos[2] - cam[2];
	float d = sqrtf(dx * dx + dy * dy + dz * dz);
	bool near_ = d < 3000.f;
	if (depth <= 4 || near_)
	{
		fprintf(f, "%*s%s '%s'%s kids=%u dist=%.0f pos=(%.0f %.0f %.0f) parent='", depth * 2, "", cls, name, (flags & 1) ? " CULLED" : "", nk, d, pos[0], pos[1], pos[2]);
		const void* par = nullptr; __try { par = rd<const void*>(obj, 0x18); } __except (EXCEPTION_EXECUTE_HANDLER) {}
		char pn[96]; pn[0] = 0; if (par) SafeName(par, pn, sizeof(pn));
		fprintf(f, "%s'\n", pn);
		++lines;
		if (geom && near_) { Geometry(f, obj, depth); lines += 2; }
	}
	if (geom) return;
	for (uint16_t i = 0; kids && i < nk; ++i)
	{
		const void* k = nullptr;
		__try { k = kids[i]; } __except (EXCEPTION_EXECUTE_HANDLER) { break; }
		if (k) Unowned(f, k, depth + 1, refRoots, cam, lines);
	}
}

} // namespace scenedump
