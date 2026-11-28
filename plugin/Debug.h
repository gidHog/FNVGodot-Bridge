#pragma once
// Debug helpers: dump a reference's live scene-graph subtree to GodotBridge.log.
// Triggered by the client sending "DUMP <hex refID>\n".

#include "Offsets.h"
#include <cstdio>
#include <cstring>

namespace dbg {

struct NiRTTI { const char* name; const NiRTTI* parent; };

inline const char* RttiName(const void* obj)
{
	__try
	{
		void** vtbl = *(void***)obj;
		auto getType = (const NiRTTI* (__thiscall*)(const void*))vtbl[2];
		const NiRTTI* r = getType(obj);
		return r && r->name ? r->name : "?";
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return "<fault>"; }
}

inline bool IsA(const void* obj, const char* type)
{
	__try
	{
		void** vtbl = *(void***)obj;
		auto getType = (const NiRTTI* (__thiscall*)(const void*))vtbl[2];
		for (const NiRTTI* r = getType(obj); r; r = r->parent)
			if (r->name && strcmp(r->name, type) == 0) return true;
		return false;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

inline const char* NameOf(const void* obj)
{
	__try { const char* n = rd<const char*>(obj, 0x08); return n ? n : ""; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return "<fault>"; }
}

inline void DumpGeometry(const void* g, const char* ind)
{
	__try
	{
		const void* gd = rd<const void*>(g, 0xB8);
		const void* skin = rd<const void*>(g, 0xBC);
		const void* shader = rd<const void*>(g, 0xA8);
		if (gd)
		{
			_MESSAGE("%s  data %s nv=%u verts=%p norms=%p cols=%p uv=%p keep=%02X compress=%02X ntri=%u tris=%p",
				ind, RttiName(gd), rd<uint16_t>(gd, 0x08), rd<void*>(gd, 0x20), rd<void*>(gd, 0x24), rd<void*>(gd, 0x28),
				rd<void*>(gd, 0x2C), rd<uint8_t>(gd, 0x38), rd<uint8_t>(gd, 0x39), rd<uint16_t>(gd, 0x40),
				IsA(gd, "NiTriShapeData") ? rd<void*>(gd, 0x48) : nullptr);
			const float* v = rd<const float*>(gd, 0x20);
			if (v) _MESSAGE("%s  v0=(%.2f %.2f %.2f) v1=(%.2f %.2f %.2f)", ind, v[0], v[1], v[2], v[3], v[4], v[5]);
		}
		if (skin)
		{
			const void* sd = rd<const void*>(skin, 0x08);
			const void* sp = rd<const void*>(skin, 0x0C);
			const void* const* bones = rd<const void* const*>(skin, 0x14);
			_MESSAGE("%s  skin %s data=%s part=%s root=%s bones=%p numMatrices=%u", ind, RttiName(skin),
				sd ? RttiName(sd) : "-", sp ? RttiName(sp) : "-", rd<void*>(skin, 0x10) ? NameOf(rd<void*>(skin, 0x10)) : "-",
				bones, rd<uint32_t>(skin, 0x1C));
			if (bones) for (int i = 0; i < 4 && bones[i]; ++i) _MESSAGE("%s    bone[%d] %s", ind, i, NameOf(bones[i]));
			if (sd)
			{
				// NiSkinData (Gamebryo 2.x): vtbl,ref, skinPartition*, rootParentToSkin NiTransform(0x34), boneData*, numBones
				uint32_t w[24]; memcpy(w, sd, sizeof(w));
				_MESSAGE("%s    skinData dwords: %08X %08X %08X %08X | %08X %08X %08X %08X | ... %08X %08X %08X %08X %08X %08X",
					ind, w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7], w[14], w[15], w[16], w[17], w[18], w[19]);
			}
		}
		if (shader)
		{
			_MESSAGE("%s  shader %s alpha=%.3f fadeAlpha=%.3f flags1=%08X flags2=%08X", ind, RttiName(shader),
				rd<float>(shader, 0x28), rd<float>(shader, 0x2C), rd<uint32_t>(shader, 0x20), rd<uint32_t>(shader, 0x24));
			const void* mat = rd<const void*>(g, 0xA4);
			if (mat) { const float* mp = ptr<float>(mat, 0x18); _MESSAGE("%s  material dwords: %.3f %.3f %.3f %.3f %.3f %.3f %.3f %.3f", ind, mp[0], mp[1], mp[2], mp[3], mp[4], mp[5], mp[6], mp[7]); }
			if (IsA(shader, "BSShaderPPLightingProperty"))
			{
				const void* ts = rd<const void*>(shader, 0xA4);
				if (ts) for (int i = 0; i < 6; ++i)
				{
					const char* s = rd<const char*>(ts, 0x08 + i * 8);
					if (s && *s) _MESSAGE("%s    tex[%d] %s", ind, i, s);
				}
			}
			else if (IsA(shader, "BSShaderNoLightingProperty"))
			{
				const char* s = rd<const char*>(shader, 0x64);
				if (s) _MESSAGE("%s    tex %s", ind, s);
				_MESSAGE("%s    falloff startAng=%.3f stopAng=%.3f startOpacity=%.3f stopOpacity=%.3f", ind,
					rd<float>(shader, 0x70), rd<float>(shader, 0x74), rd<float>(shader, 0x78), rd<float>(shader, 0x7C));
			}
			if (IsA(shader, "BSShaderPPLightingProperty"))
			{
				const float* ht = ptr<float>(shader, 0x84);
				_MESSAGE("%s    hairTint=(%.3f %.3f %.3f %.3f)", ind, ht[0], ht[1], ht[2], ht[3]);
			}
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { _MESSAGE("%s  <fault reading geometry>", ind); }
}

inline void DumpNode(const void* obj, int depth)
{
	if (!obj || depth > 24) return;
	char ind[64]; int n = depth * 2 < 62 ? depth * 2 : 62; memset(ind, ' ', n); ind[n] = 0;
	__try
	{
		const float* wp = ptr<float>(obj, off::AV_worldPos);
		_MESSAGE("%s%s '%s' @%p flags=%08X pos=(%.1f %.1f %.1f)", ind, RttiName(obj), NameOf(obj), obj, rd<uint32_t>(obj, off::AV_flags), wp[0], wp[1], wp[2]);
		if (IsA(obj, "BSFadeNode"))
			_MESSAGE("%s  fade near=%.0f far=%.0f last=%.3f current=%.3f type=%u", ind, rd<float>(obj, 0xAC), rd<float>(obj, 0xB0),
				rd<float>(obj, 0xB4), rd<float>(obj, 0xB8), rd<uint32_t>(obj, 0xC4));
		if (IsA(obj, "NiGeometry")) { _MESSAGE("%s  shaderProp @%p", ind, rd<void*>(obj, 0xA8)); DumpGeometry(obj, ind); }
		if (IsA(obj, "NiNode"))
		{
			const void* const* kids = rd<const void* const*>(obj, 0xA0);
			uint16_t cnt = rd<uint16_t>(obj, 0xA6); // firstFreeEntry
			for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i]) DumpNode(kids[i], depth + 1);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { _MESSAGE("%s<fault>", ind); }
}

} // namespace dbg

namespace dbg {
// MEM <hexaddr> <dwords>: logs memory as hex and float (guarded)
inline void DumpMem(uintptr_t addr, int n)
{
	for (int i = 0; i < n && i < 256; i += 4)
	{
		uint32_t d[4] = {}; bool ok = true;
		__try { memcpy(d, (const void*)(addr + i * 4), 16); }
		__except (EXCEPTION_EXECUTE_HANDLER) { ok = false; }
		if (!ok) { _MESSAGE("MEM %08X: <fault>", (unsigned)(addr + i * 4)); return; }
		_MESSAGE("MEM %08X: %08X %08X %08X %08X | %.3f %.3f %.3f %.3f", (unsigned)(addr + i * 4), d[0], d[1], d[2], d[3],
			*(float*)&d[0], *(float*)&d[1], *(float*)&d[2], *(float*)&d[3]);
	}
}
}
