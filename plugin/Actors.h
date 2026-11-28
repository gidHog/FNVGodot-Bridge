#pragma once
// Actor mirroring: skeleton bone transforms + body parts.
//  - Skinned parts (body, hands, armor): the game keeps no UVs in memory, so we resolve the source
//    NIF from the form ID in the part node's name ("UpperBody  (000EF1CC)") and Godot loads + skins it.
//  - Rigid parts (FaceGen face/hair/eyes/mouth, weapons, hats): captured from memory (morphed FaceGen
//    vertices included) and placed every frame with the geometry's own world transform.

#include "Offsets.h"
#include "Debug.h"
#include <vector>
#include <string>
#include <cstring>
#include <cstdio>

namespace actors {

// Global form map (JIP LN jip_core.cpp LookupFormByRefID): NiTPointerMap<UInt32, TESForm*> at *0x11C54C0
// {vtbl, numBuckets @4, buckets @8}; bucket entry {next @0, key @4, form @8}.
// (xNVSE's 0x4F9620 faults in this build.)
inline void* LookupForm(uint32_t id)
{
	const uint8_t* map = *(const uint8_t* const*)0x11C54C0;
	if (!map) return nullptr;
	uint32_t n = *(const uint32_t*)(map + 4);
	const void* const* buckets = *(const void* const* const*)(map + 8);
	if (!n || !buckets) return nullptr;
	for (const uint8_t* e = (const uint8_t*)buckets[id % n]; e; e = *(const uint8_t* const*)e)
		if (*(const uint32_t*)(e + 4) == id) return *(void* const*)(e + 8);
	return nullptr;
}

constexpr uint32_t Geo_shaderProp = 0xA8, Geo_data = 0xB8, Geo_skin = 0xBC;
constexpr uint32_t GD_numVerts = 0x08, GD_verts = 0x20, GD_normals = 0x24, GD_uv = 0x2C;
constexpr uint32_t TSD_numTris = 0x40, TSD_tris = 0x48;               // NiTriShapeData
constexpr uint32_t TSS_numStrips = 0x44, TSS_lens = 0x48, TSS_strips = 0x4C; // NiTriStripsData
constexpr uint32_t PP_textureSet = 0xA4, NoLight_texPath = 0x64;
constexpr uint32_t Node_children = 0xA0, Node_childCount = 0xA6;
constexpr uint32_t ActorBase_flags = 0x34; // TESActorBaseData @0x30, flags @+4; bit0 female
constexpr uint32_t Biped_model0 = 0x0C;     // TESBipedModelForm: TESModelTextureSwap bipedModel[2] (0x20 each)
constexpr uint32_t Race_bodyModels = 0x338; // TESModel[2][3] (0x18 each)
constexpr uint8_t FormType_Race = 0x0C, FormType_Armor = 0x18, FormType_ArmorAddon = 0x75;

struct RigidMesh
{
	const void* geom;
	std::string name, diffuse, normal;
	std::vector<float> verts, normals, uvs;
	std::vector<uint8_t> colors; // RGBA8 per vertex (FaceGen hair carries its coverage in alpha)
	std::vector<uint16_t> tris;
	uint8_t alphaFlags = 0;   // bit0 test, bit1 blend, bit2 additive (dst ONE), bit3 NoLighting shader, bit4 geometry decal
	float tint[4] = { 1.f, 1.f, 1.f, 1.f }; // hair tint (BSShaderPPLightingProperty::hairTint) for hair/brows/beard
	// optional skin (FaceGen face): bones, skin-to-bone binds (13 floats each), per-bone weights
	std::vector<std::string> skinBones;
	std::vector<float> skinBinds;
	std::vector<std::vector<std::pair<uint16_t, float>>> skinWeights;
};

struct PartTex { std::string geom, diffuse, normal; };
struct SkinnedPart { std::string name, path; std::vector<PartTex> tex; };

struct ActorScan
{
	std::vector<const void*> bones;
	std::vector<std::string> boneNames;
	std::vector<RigidMesh> rigid;
	std::vector<SkinnedPart> skinned;
	uint32_t signature = 0; // changes when the set of geometry objects changes
	bool raw = false;       // capture every geometry from memory (first person: arms/weapon models
	                        // don't resolve through the 3rd-person biped model paths)
};

inline const char* ModelPathAt(const void* tesModel)
{
	const char* p = rd<const char*>(tesModel, 0x04);
	return (p && *p) ? p : nullptr;
}

inline uint8_t FormTypeOf(unsigned id, const void** formOut)
{
	__try { const void* f = LookupForm(id); *formOut = f; return f ? rd<uint8_t>(f, off::Form_typeID) : 0xFE; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return 0xFF; }
}

// "UpperBody  (000EF1CC)" -> resolved NIF path for this actor's sex, or "".
inline const char* ResolvePartPathRaw(unsigned id, bool female, int bodyPartIndex)
{
	__try
	{
		const void* form = LookupForm(id);
		if (!form) return nullptr;
		const void* biped = DYNAMIC_CAST((TESForm*)form, TESForm, TESBipedModelForm);
		if (biped)
		{
			const char* path = ModelPathAt((const uint8_t*)biped + Biped_model0 + (female ? 0x20 : 0));
			if (!path && female) path = ModelPathAt((const uint8_t*)biped + Biped_model0);
			return path;
		}
		if (DYNAMIC_CAST((TESForm*)form, TESForm, TESRace) && bodyPartIndex >= 0)
		{
			const char* path = ModelPathAt((const uint8_t*)form + Race_bodyModels + ((female ? 3 : 0) + bodyPartIndex) * 0x18);
			if (!path && female) path = ModelPathAt((const uint8_t*)form + Race_bodyModels + bodyPartIndex * 0x18);
			return path;
		}
		return nullptr;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

// "UpperBody  (000EF1CC)" -> resolved NIF path for this actor's sex, or "".
inline std::string ResolvePartPath(const char* nodeName, bool female, int bodyPartIndex)
{
	const char* lp = strrchr(nodeName, '(');
	unsigned id = 0;
	if (!lp || sscanf_s(lp, "(%x)", &id) != 1) return "";
	const char* p = ResolvePartPathRaw(id, female, bodyPartIndex);
	static int s_logged = 0;
	if (s_logged < 40)
	{
		++s_logged;
		const void* form = nullptr;
		uint8_t type = FormTypeOf(id, &form);
		_MESSAGE("resolve '%s' id=%08X form=%p type=%02X female=%d part=%d -> %s", nodeName, id, form, type, female, bodyPartIndex, p ? p : "(none)");
	}
	return p ? std::string(p) : std::string();
}

inline int BodyPartIndexFor(const char* nodeName)
{
	if (strncmp(nodeName, "UpperBody", 9) == 0) return 0;
	if (strncmp(nodeName, "LeftHand", 8) == 0) return 1;
	if (strncmp(nodeName, "RightHand", 9) == 0) return 2;
	return -1;
}

inline bool CaptureTextures(const void* geom, RigidMesh& m)
{
	const void* sp = rd<const void*>(geom, Geo_shaderProp);
	if (!sp) return false;
	if (dbg::IsA(sp, "BSShaderPPLightingProperty"))
	{
		const void* ts = rd<const void*>(sp, PP_textureSet);
		if (!ts) return false;
		const char* d = rd<const char*>(ts, 0x08);
		const char* n = rd<const char*>(ts, 0x10);
		// The game binds the real textures at runtime (e.g. the NPC's hairstyle instead of the
		// template's HairBase.dds): prefer the loaded NiSourceTexture file names (srcTextures @0xAC,
		// NiTexture** per slot; NiSourceTexture::ddsPath1 @0x30), fall back to the texture set.
		const void* const* const* src = ptr<const void* const*>(sp, 0xAC);
		for (int slot = 0; slot < 2; ++slot)
		{
			const void* const* pp = src[slot];
			const void* tex = pp ? *pp : nullptr;
			const char* f = tex ? rd<const char*>(tex, 0x30) : nullptr;
			if (f && *f) { if (slot == 0) d = f; else n = f; }
		}
		if (d) m.diffuse = d;
		if (n) m.normal = n;
		const float* ht = ptr<float>(sp, 0x84);
		if (ht[0] > 0.f || ht[1] > 0.f || ht[2] > 0.f) { m.tint[0] = ht[0]; m.tint[1] = ht[1]; m.tint[2] = ht[2]; m.tint[3] = 1.f; }
	}
	else if (dbg::IsA(sp, "BSShaderNoLightingProperty"))
	{
		const char* d = rd<const char*>(sp, NoLight_texPath);
		if (d) m.diffuse = d;
	}
	else if (dbg::IsA(sp, "GeometryDecalShaderProperty"))
	{
		// runtime decal (blood, impacts): DecalMap NiSourceTexture @0x3C (live capture), path @0x30
		const void* tex = rd<const void*>(sp, 0x3C);
		const char* d = (tex && dbg::IsA(tex, "NiSourceTexture")) ? rd<const char*>(tex, 0x30) : nullptr;
		if (d) m.diffuse = d;
	}
	return !m.diffuse.empty();
}

// NiSkinData (Gamebryo 2.x, 1.4.0.525): boneData* @0x40, numBones @0x44; BoneData stride 0x4C:
// {NiTransform skinToBone 0x34, NiBound 0x10, BoneVertData* @0x44, u16 numVerts @0x48}; BoneVertData {u16 vert, f32 weight} (8 bytes).
inline void PushSkinBone(RigidMesh& m, const char* name, const float* bind)
{
	m.skinBinds.insert(m.skinBinds.end(), bind, bind + 13);
	m.skinBones.emplace_back(name);
	m.skinWeights.emplace_back();
}
inline void PushSkinWeight(RigidMesh& m, uint16_t v, float w) { m.skinWeights.back().emplace_back(v, w); }

inline bool CaptureSkinRaw(const void* geom, RigidMesh& m, int* reason)
{
	__try
	{
		const void* skin = rd<const void*>(geom, Geo_skin);
		if (!skin) { *reason = 1; return false; }
		const void* sd = rd<const void*>(skin, 0x08);
		const void* const* bones = rd<const void* const*>(skin, 0x14);
		if (!sd || !bones) { *reason = 2; return false; }
		const uint8_t* bd = rd<const uint8_t*>(sd, 0x40);
		uint32_t nb = rd<uint32_t>(sd, 0x44);
		if (!bd || nb == 0 || nb > 128) { *reason = 3; return false; }
		size_t nv = m.verts.size() / 3;
		for (uint32_t i = 0; i < nb; ++i)
		{
			const float* x = (const float*)(bd + i * 0x4C);
			// sanity: rotation rows unit length, scale ~1
			for (int r = 0; r < 3; ++r)
			{
				float l = x[r * 3] * x[r * 3] + x[r * 3 + 1] * x[r * 3 + 1] + x[r * 3 + 2] * x[r * 3 + 2];
				if (l < 0.9f || l > 1.1f) { *reason = 4; return false; }
			}
			if (x[12] < 0.5f || x[12] > 2.0f) { *reason = 5; return false; }
			PushSkinBone(m, dbg::NameOf(bones[i]), x);
			const uint8_t* vd = *(const uint8_t* const*)(bd + i * 0x4C + 0x44);
			uint16_t cnt = *(const uint16_t*)(bd + i * 0x4C + 0x48);
			for (uint16_t k = 0; vd && k < cnt; ++k)
			{
				uint16_t v = *(const uint16_t*)(vd + k * 8);
				float w = *(const float*)(vd + k * 8 + 4);
				if (v < nv && w > 0.f) PushSkinWeight(m, v, w);
			}
		}
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { *reason = 6; return false; }
}

inline bool CaptureSkin(const void* geom, RigidMesh& m)
{
	int reason = 0;
	bool ok = CaptureSkinRaw(geom, m, &reason);
	if (!ok) { m.skinBones.clear(); m.skinBinds.clear(); m.skinWeights.clear(); _MESSAGE("skin capture failed for %s (reason %d)", m.name.c_str(), reason); }
	return ok;
}

// Copies CPU-side mesh data of a non-skinned (or FaceGen-skinned) geometry. Returns false if unusable.
inline bool CaptureRigid(const void* geom, RigidMesh& m)
{
	__try
	{
		const void* gd = rd<const void*>(geom, Geo_data);
		if (!gd) return false;
		uint16_t nv = rd<uint16_t>(gd, GD_numVerts);
		const float* v = rd<const float*>(gd, GD_verts);
		const float* n = rd<const float*>(gd, GD_normals);
		const float* uv = rd<const float*>(gd, GD_uv);
		if (nv < 4 || !v || !uv) return false;
		if (!CaptureTextures(geom, m)) return false;
		m.verts.assign(v, v + nv * 3);
		if (n) m.normals.assign(n, n + nv * 3);
		m.uvs.assign(uv, uv + nv * 2);
		const float* vc = rd<const float*>(gd, 0x28);
		if (vc)
		{
			m.colors.resize(nv * 4);
			for (int i = 0; i < nv * 4; ++i) { float f = vc[i]; m.colors[i] = (uint8_t)(f <= 0.f ? 0 : f >= 1.f ? 255 : f * 255.f + 0.5f); }
		}
		if (dbg::IsA(gd, "NiTriShapeData"))
		{
			uint16_t nt = rd<uint16_t>(gd, TSD_numTris);
			const uint16_t* t = rd<const uint16_t*>(gd, TSD_tris);
			if (!t || !nt) return false;
			m.tris.assign(t, t + nt * 3);
		}
		else if (dbg::IsA(gd, "NiTriStripsData"))
		{
			uint16_t ns = rd<uint16_t>(gd, TSS_numStrips);
			const uint16_t* lens = rd<const uint16_t*>(gd, TSS_lens);
			const uint16_t* pts = rd<const uint16_t*>(gd, TSS_strips);
			if (!lens || !pts) return false;
			for (uint16_t s = 0; s < ns; ++s)
			{
				for (uint16_t k = 2; k < lens[s]; ++k)
				{
					uint16_t a = pts[k - 2], b = pts[k - 1], c = pts[k];
					if (a == b || b == c || a == c) continue;
					if (k & 1) { m.tris.push_back(a); m.tris.push_back(c); m.tris.push_back(b); }
					else { m.tris.push_back(a); m.tris.push_back(b); m.tris.push_back(c); }
				}
				pts += lens[s];
			}
		}
		else return false;
		for (uint16_t idx : m.tris) if (idx >= nv) return false;
		const void* alpha = rd<const void*>(geom, 0x9C);
		if (alpha)
		{
			uint16_t af = rd<uint16_t>(alpha, 0x18);
			if (af & 0x200) m.alphaFlags |= 1;
			if (af & 1) { m.alphaFlags |= 2; if (((af >> 5) & 0xF) == 0) m.alphaFlags |= 4; }
		}
		const void* shp = rd<const void*>(geom, 0xA8);
		if (shp && rd<uint32_t>(shp, 0x1C) == 21) m.alphaFlags |= 8;   // BSShaderNoLightingProperty (screens, glows)
		if (shp && rd<uint32_t>(shp, 0x1C) == 3) m.alphaFlags |= 0x10;   // GeometryDecalShaderProperty: uv/fade in the normal slot
		return !m.tris.empty();
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

inline uint32_t Mix(uint32_t h, uint32_t v) { h ^= v; return h * 16777619u; }

inline void Walk(const void* obj, ActorScan& s, bool female, int depth, bool capture)
{
	if (!obj || depth > 40) return;
	const char* name = dbg::NameOf(obj);
	if (dbg::IsA(obj, "NiGeometry"))
	{
		if (rd<uint32_t>(obj, off::AV_flags) & off::AVFlag_Hidden) return;
		if (strncmp(name, "MeatCap", 7) == 0 || strstr(name, ":MeatCap")) return;
		const void* skin = rd<const void*>(obj, Geo_skin);
		s.signature = Mix(s.signature, (uint32_t)(uintptr_t)obj);
		bool faceGen = strncmp(name, "FaceGen", 7) == 0;
		if (!skin || faceGen || s.raw)
		{
			RigidMesh m; m.geom = obj; m.name = name;
			if (!capture) s.rigid.push_back(std::move(m));
			else if (CaptureRigid(obj, m))
			{
				if (skin) CaptureSkin(obj, m);
				s.rigid.push_back(std::move(m));
			}
			else if (!skin)
			{
				// animation props (rake, broom, cards) hang under 'AnimObjectRoot' on a bone; their
				// vertex data is freed after upload -> Godot loads the ANIO model by mesh name
				const void* par = rd<const void*>(obj, 0x18);
				const char* pn = par ? dbg::NameOf(par) : nullptr;
				if (pn && !strcmp(pn, "AnimObjectRoot"))
				{
					const void* bone = rd<const void*>(par, 0x18);
					const char* bn = bone ? dbg::NameOf(bone) : nullptr;
					std::string key = std::string("animobj:") + (bn ? bn : "") + "|" + name;
					bool dup = false;
					for (auto& sp : s.skinned) dup = dup || sp.name == key;
					if (!dup) s.skinned.push_back({ key, "", {} });
				}
			}
		}
		else if (strchr(name, '(') && capture)
		{
			// skinned geometry that is itself the part root (e.g. "LeftHand  (000768F0)")
			std::string p = ResolvePartPath(name, female, BodyPartIndexFor(name));
			if (!p.empty())
			{
				SkinnedPart sp{ name, p, {} };
				RigidMesh t;
				if (CaptureTextures(obj, t)) sp.tex.push_back({ name, t.diffuse, t.normal });
				s.skinned.push_back(std::move(sp));
			}
		}
		return;
	}
	if (!dbg::IsA(obj, "NiNode")) return;
	// every named node can be a bone (NPCs use "Bip01 ...", creature skeletons often don't)
	if (depth > 0 && name[0] && !strchr(name, '('))
	{
		s.bones.push_back(obj);
		s.boneNames.push_back(name);
		s.signature = Mix(s.signature, (uint32_t)(uintptr_t)obj);
	}
	if (depth > 0 && ((rd<uint32_t>(obj, off::AV_flags) & off::AVFlag_Hidden) || rd<float>(obj, 0x64) < 0.001f))
		return;
	// a part node: "UpperBody  (000EF1CC)" containing skinned shapes from one NIF
	if (!s.raw && strchr(name, '(') && depth <= 2 && strncmp(name, "Bip01", 5) != 0)
	{
		bool anySkinned = false;
		const void* const* kids = rd<const void* const*>(obj, Node_children);
		uint16_t cnt = rd<uint16_t>(obj, Node_childCount);
		for (uint16_t i = 0; kids && i < cnt; ++i)
			if (kids[i] && dbg::IsA(kids[i], "NiGeometry") && rd<const void*>(kids[i], Geo_skin)) { anySkinned = true; break; }
		if (anySkinned)
		{
			if (!(rd<uint32_t>(obj, off::AV_flags) & off::AVFlag_Hidden))
			{
				if (capture)
				{
					std::string p = ResolvePartPath(name, female, BodyPartIndexFor(name));
					if (!p.empty())
					{
						SkinnedPart sp{ name, p, {} };
						for (uint16_t i = 0; kids && i < cnt; ++i)
						{
							if (!kids[i] || !dbg::IsA(kids[i], "NiGeometry")) continue;
							RigidMesh t;
							if (CaptureTextures(kids[i], t)) sp.tex.push_back({ dbg::NameOf(kids[i]), t.diffuse, t.normal });
						}
						s.skinned.push_back(std::move(sp));
					}
				}
				s.signature = Mix(s.signature, (uint32_t)(uintptr_t)obj);
			}
			// still walk for bones/rigid children? parts contain only skinned shapes; skip
			return;
		}
	}
	const void* const* kids = rd<const void* const*>(obj, Node_children);
	uint16_t cnt = rd<uint16_t>(obj, Node_childCount);
	for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i]) Walk(kids[i], s, female, depth + 1, capture);
}

inline bool IsFemale(const void* ref)
{
	__try
	{
		const void* base = rd<const void*>(ref, off::Ref_baseForm);
		return base && (rd<uint32_t>(base, ActorBase_flags) & 1);
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// Walk is not SEH-guarded itself (it owns C++ objects); every raw read inside goes through
// guarded helpers or reads node fields that the engine keeps valid while the actor's 3D is live.
inline void Scan(const void* ref, const void* root, ActorScan& s, bool capture)
{
	Walk(root, s, IsFemale(ref), 0, capture);
}

inline void ReadXf(const void* obj, float out[13])
{
	__try { memcpy(out, ptr<float>(obj, off::AV_worldTransform), 52); }
	__except (EXCEPTION_EXECUTE_HANDLER) { memset(out, 0, 52); }
}

// NiTransform {rot[9] row-major, pos[3], scale}: out = a * b (b applied first)
inline void XfMul(const float* a, const float* b, float* out)
{
	float r[9];
	for (int i = 0; i < 3; ++i)
		for (int j = 0; j < 3; ++j)
			r[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j];
	float t[3];
	for (int i = 0; i < 3; ++i)
		t[i] = a[9 + i] + a[12] * (a[i * 3] * b[9] + a[i * 3 + 1] * b[10] + a[i * 3 + 2] * b[11]);
	memcpy(out, r, 36); memcpy(out + 9, t, 12); out[12] = a[12] * b[12];
}

// Self-consistent world transform: root's world x the chain of LOCAL transforms (@0x34) down to
// obj. The engine fills world transforms (@0x68) while it renders (the 1st-person arms after the
// camera moved), so reading them mid-update mixed old and new bones -> skin stretched when
// turning. Locals come from the animation update and are consistent with each other.
inline bool ReadXfFromRoot(const void* obj, const void* root, float out[13])
{
	__try
	{
		const uint8_t* chain[64]; int n = 0;
		const uint8_t* o = (const uint8_t*)obj;
		while (o && o != root && n < 64) { chain[n++] = o; o = *(const uint8_t* const*)(o + 0x18); }
		if (o != root) return false;   // not under this root
		float w[13];
		memcpy(w, (const uint8_t*)root + off::AV_worldTransform, 52);
		for (int i = n - 1; i >= 0; --i)
		{
			float tmp[13];
			XfMul(w, (const float*)(chain[i] + 0x34), tmp);
			memcpy(w, tmp, 52);
		}
		memcpy(out, w, 52);
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

} // namespace actors

namespace actors {
// SEH boundary around the (C++-object-owning) walk: a fault leaks at worst, never crashes the game.
inline bool ScanGuarded(const void* ref, const void* root, ActorScan* s, bool capture)
{
	__try { Scan(ref, root, *s, capture); return true; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
}

namespace actors {
// Creatures: body parts are the base form's model list (TESCreature::modelList @0x114, tList<char>
// at +4), NIF names relative to the skeleton's folder (the creature's own TESModel path).
inline int CreatureModelNamesRaw(const void* ref, char (*out)[160], int cap, char* skelDir, size_t skelCap)
{
	int n = 0;
	__try
	{
		const void* base = rd<const void*>(ref, off::Ref_baseForm);
		if (!base || rd<uint8_t>(base, off::Form_typeID) != 0x2B) return 0;
		const void* model = DYNAMIC_CAST((TESForm*)base, TESForm, TESModel);
		const char* skel = model ? rd<const char*>(model, 0x04) : nullptr;
		skelDir[0] = 0;
		if (skel)
		{
			size_t len = strnlen(skel, skelCap - 1);
			memcpy(skelDir, skel, len); skelDir[len] = 0;
			char* slash = strrchr(skelDir, 0x5C);
			if (!slash) slash = strrchr(skelDir, '/');
			if (slash) slash[1] = 0; else skelDir[0] = 0;
		}
		struct Node { const char* data; const Node* next; };
		for (const Node* nd = ptr<Node>(base, 0x118); nd && n < cap; nd = nd->next)
		{
			if (!nd->data || !*nd->data) continue;
			size_t len = strnlen(nd->data, 159);
			memcpy(out[n], nd->data, len); out[n][len] = 0;
			++n;
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return n;
}

inline void AddCreatureParts(const void* ref, ActorScan& s)
{
	char names[16][160]; char dir[260];
	int n = CreatureModelNamesRaw(ref, names, 16, dir, sizeof(dir));
	for (int i = 0; i < n; ++i)
	{
		std::string path = std::string(dir) + names[i];
		s.skinned.push_back({ names[i], path, {} });
	}
}
}
