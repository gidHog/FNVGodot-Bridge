#pragma once
// UI mirroring: every game menu (HUD, main menu, options, Pip-Boy, dialogue, inventory, map,
// loading screens, mod menus) is a tree of Tiles. The game keeps running the menu logic and
// input; we walk the visible tile tree and send a flat draw list that Godot renders natively.
// Layout (JIP LN GameTiles.h): Tile { vtbl; DList<Tile> children @04 {first,last,count};
// BSSimpleArray<Value*> values @10 {vtbl, data @14, size @18}; String name @20; Tile* parent @28 }
// Value { u32 id; Tile* parent; float num @08; char* str @0C }. InterfaceManager::menuRoot @0x9C.

#include <vector>
#include <algorithm>
#include <string>
#include <cstring>
#include <cstdio>
#include "Offsets.h"

namespace tiles {

enum : uint32_t {
	V_x = 0xFA1, V_y = 0xFA2, V_locus = 0xFA8, V_visible = 0xFA3, V_alpha = 0xFA9, V_depth = 0xFAD,
	V_height = 0xFB0, V_width = 0xFB1, V_red = 0xFB2, V_green = 0xFB3, V_blue = 0xFB4,
	V_justify = 0xFB7, V_systemcolor = 0xFF4, V_brightness = 0xFF5, V_clips = 0xFAE, V_clipwindow = 0xFA6, V_tile = 0xFB5, V_zoom = 0xFB8, V_cropy = 0xFBF, V_cropx = 0xFC0, V_font = 0xFB9, V_wrapwidth = 0xFBA, V_string = 0xFC4, V_filename = 0xFCC, V_user0 = 0x1004,
};

struct Item { uint8_t kind; uint8_t font, justify, syscol; float x, y, w, h, alpha, depth, wrap; uint8_t r, g, b, a;
	float zoom = -1, tile = 0, cropx = 0, cropy = 0, clip[4] = { 0, 0, -1, -1 }; std::string text; };

struct Vals { float x = 0, y = 0, w = 0, h = 0, alpha = 255, depth = 0, wrap = 0, r = 255, g = 255, b = 255, brightness = 255, font = 0, justify = 0, syscol = -100, clips = 0, tile = 0, zoom = -1, cropx = 0, cropy = 0, user0 = 1.f; bool visible = true, locus = false; const char* str = nullptr; const char* file = nullptr; };

inline bool ReadVals(const void* t, Vals& v, char type[5])
{
	__try
	{
		void** vt = *(void***)t;
		typedef const char* (__thiscall* TS_t)(const void*);
		const char* ts = ((TS_t)vt[4])(t);                       // GetTypeStr: "IMAG","TEXT","RECT","MENU"...
		memcpy(type, ts ? ts : "????", 4); type[4] = 0;
		const void* const* data = rd<const void* const*>(t, 0x14);
		uint32_t n = rd<uint32_t>(t, 0x18);
		for (uint32_t i = 0; data && i < n && i < 256; ++i)
		{
			const uint8_t* val = (const uint8_t*)data[i];
			if (!val) continue;
			uint32_t id = *(const uint32_t*)val;
			float num = *(const float*)(val + 8);
			const char* str = *(const char* const*)(val + 0xC);
			switch (id)
			{
			case V_locus: v.locus = num != 0; break; case V_x: v.x = num; break;            case V_y: v.y = num; break;
			case V_width: v.w = num; break;        case V_height: v.h = num; break;
			case V_visible: v.visible = num != 0; break;
			case V_alpha: v.alpha = num; break;    case V_depth: v.depth = num; break;
			case V_red: v.r = num; break;          case V_green: v.g = num; break; case V_blue: v.b = num; break;
			case V_font: v.font = num; break;      case V_justify: v.justify = num; break;
			case V_wrapwidth: v.wrap = num; break;  case V_systemcolor: v.syscol = num; break; case V_brightness: v.brightness = num; break;
			case V_clips: case V_clipwindow: if (num != 0) v.clips = num; break; case V_tile: v.tile = num; break; case V_zoom: v.zoom = num; break;
			case V_cropx: v.cropx = num; break; case V_cropy: v.cropy = num; break; case V_user0: v.user0 = num; break;
			case V_string: v.str = str; break;     case V_filename: v.file = str; break;
			}
		}
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

struct DNode { const DNode* next; const DNode* prev; const void* data; };
inline const DNode* FirstChild(const void* t) { __try { return rd<const DNode*>(t, 0x04); } __except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; } }
inline bool NodeNext(const DNode* n, const void** child, const DNode** next)
{ __try { *child = n->data; *next = n->next; return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; } }
// The engine hides inactive menus by AppCulling their NiNode (NiAVObject flags @0x30, bit 0).
inline bool NodeCulled(const void* t)
{
	__try { const uint8_t* n = rd<const uint8_t*>(t, 0x2C); return n && (*(const uint32_t*)(n + 0x30) & 1); }
	__except (EXCEPTION_EXECUTE_HANDLER) { return true; }
}
// TileImage::texture (@0x3C) is what the engine actually draws (slideshows, map, icons set in code);
// NiSourceTexture keeps its file path at @0x30.
inline const char* LiveTexture(const void* t)
{
	__try
	{
		const uint8_t* tex = rd<const uint8_t*>(t, 0x3C);
		if (!tex)
		{
			// textures set in code (loading slides, map) live on the TileShaderProperty (@0x40), texture @0x60
			const uint8_t* sp = rd<const uint8_t*>(t, 0x40);
			tex = sp ? *(const uint8_t* const*)(sp + 0x60) : nullptr;
		}
		const char* f = tex ? *(const char* const*)(tex + 0x30) : nullptr;
		return (f && f[0] && f[1]) ? f : nullptr;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}
inline void SafeCopy(char* dst, size_t cap, const char* src)
{ __try { strncpy_s(dst, cap, src, _TRUNCATE); } __except (EXCEPTION_EXECUTE_HANDLER) { dst[0] = 0; } }

static int g_dumpLeft = 0;   // >0: log this many visited tiles (diagnostics)

// Shared UI atlas pages ("textures\interface\InterfaceShared0.dds"): a file directly in
// interface\ whose name ends in a page number. Drawing one whole shows a sheet of icons.
inline bool IsAtlasPage(const char* p)
{
	char b[260]; SafeCopy(b, sizeof(b), p);
	size_t n = strlen(b);
	if (n < 6 || _stricmp(b + n - 4, ".dds")) return false;
	if (!isdigit((unsigned char)b[n - 5])) return false;
	for (char* c = b; *c; ++c) *c = (char)tolower((unsigned char)*c);
	const char* k = strstr(b, "interface\\");
	if (!k) return false;
	return strchr(k + 10, '\\') == nullptr;   // directly in interface\, not in a subfolder
}

// Load/Save menus: the "save_picture" tile shows a texture the game made from the selected .fos
// (no file path), so name the save instead: StartMenu (*0x11DAAC0) listBox<BGSSaveLoadFileEntry*>
// @174 (JIP): list (tList: data @+4, next @+8) of ListItem {tile, item}, selected tile @+10.
// The entry's layout isn't known: scan it for a string naming an existing .fos file.
inline bool FosExists(const char* name, char* out, size_t cap)
{
	char path[400], docs[MAX_PATH] = { 0 };
	if (FAILED(SHGetFolderPathA(nullptr, CSIDL_PERSONAL, nullptr, 0, docs))) return false;   // Documents (may be redirected)
	size_t n = strlen(name);
	bool hasExt = n > 4 && !_stricmp(name + n - 4, ".fos");
	if (strchr(name, ':')) sprintf_s(path, "%s%s", name, hasExt ? "" : ".fos");
	else sprintf_s(path, "%s/My Games/FalloutNV/Saves/%s%s", docs, name, hasExt ? "" : ".fos");
	DWORD a = GetFileAttributesA(path);
	if (a == INVALID_FILE_ATTRIBUTES || (a & FILE_ATTRIBUTE_DIRECTORY)) return false;
	strncpy_s(out, cap, path, _TRUNCATE);
	return true;
}

inline bool PlausibleName(const char* s, char* buf, size_t cap)
{
	__try
	{
		size_t i = 0;
		for (; i < cap - 1 && s[i]; ++i) if ((unsigned char)s[i] < 32) return false;
		if (i < 3 || i >= cap - 1) return false;
		memcpy(buf, s, i); buf[i] = 0;
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

inline bool SelectedSaveFile(char* out, size_t cap)
{
	const uint8_t* entry = nullptr;
	__try
	{
		const uint8_t* sm = *(const uint8_t* const*)0x11DAAC0;
		if (!sm) return false;
		const uint8_t* lb = sm + 0x174;
		const void* sel = *(const void* const*)(lb + 0x10);
		if (!sel) return false;
		const uint8_t* node = lb + 4;
		for (int guard = 0; node && guard < 2000; ++guard)
		{
			const uint8_t* li = *(const uint8_t* const*)node;
			if (li && *(const void* const*)li == sel) { entry = *(const uint8_t* const*)(li + 4); break; }
			node = *(const uint8_t* const*)(node + 4);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
	if (!entry) return false;
	char buf[260];
	for (int off = 0; off < 0x60; off += 4)
	{
		const char* str = nullptr;
		__try { str = *(const char* const*)(entry + off); } __except (EXCEPTION_EXECUTE_HANDLER) { break; }
		if (str && PlausibleName(str, buf, sizeof(buf)) && FosExists(buf, out, cap)) return true;
		if (PlausibleName((const char*)(entry + off), buf, sizeof(buf)) && FosExists(buf, out, cap)) return true;
	}
	return false;
}

inline bool IsGlowBranch(const void* t)
{
	__try { const char* n = rd<const char*>(t, 0x20); return n && !strcmp(n, "GLOW_BRANCH"); }
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

inline bool TileName(const void* t, char* out, size_t cap);
inline void Walk(const void* t, float px, float py, int psys, float pdepth, int level, std::vector<Item>& out, bool glow = false, const float* pclip = nullptr)
{
	if (!t || level > 40 || out.size() > 3000) return;
	Vals v; char type[5];
	bool ok = ReadVals(t, v, type);
	if (g_dumpLeft > 0)
	{
		--g_dumpLeft;
		_MESSAGE("tile %*s%p ok=%d type=%s vis=%d xy=%.0f,%.0f wh=%.0f,%.0f a=%.0f str=%s file=%s", level, "", t, ok, ok ? type : "-", v.visible, v.x, v.y, v.w, v.h, v.alpha,
			v.str ? "y" : "n", v.file ? "y" : "n");
	}
	char tileNm[48] = { 0 };
	TileName(t, tileNm, sizeof(tileNm));
	bool isPinwheel = !strcmp(tileNm, "loading_pinwheel");
	if (!ok || !v.visible || (!isPinwheel && NodeCulled(t))) return;
	float x = px + v.x, y = py + v.y;
	// alpha is per tile in FNV (children copy it explicitly in the XML), so it is not inherited
	float alpha = v.alpha / 255.f;
	int sys = v.syscol > -100 ? (v.syscol < 0 ? 0 : (int)v.syscol) : psys;   // system color is inherited; -1 = none
	float depth = pdepth + v.depth;
	glow = glow || IsGlowBranch(t);   // the game blurs this copy into a soft glow
	// clipping: a tile with 'clips' cuts its children off at its own rectangle
	float clip[4] = { 0, 0, -1, -1 };
	if (pclip) memcpy(clip, pclip, sizeof(clip));
	if (v.clips != 0 && v.w > 0 && v.h > 0)
	{
		float x0 = x, y0 = y, x1 = x + v.w, y1 = y + v.h;
		if (clip[2] >= 0) { x0 = (std::max)(x0, clip[0]); y0 = (std::max)(y0, clip[1]); x1 = (std::min)(x1, clip[0] + clip[2]); y1 = (std::min)(y1, clip[1] + clip[3]); }
		clip[0] = x0; clip[1] = y0; clip[2] = (std::max)(0.f, x1 - x0); clip[3] = (std::max)(0.f, y1 - y0);
	}
	bool isImage = !strcmp(type, "IMGE");
	if (isImage)
	{
		// the live texture wins (slideshows, icons set in code) - except when it is a shared atlas
		// page (InterfaceShared0.dds): then the tile's own file names the sub-rectangle (.tai)
		const char* live = LiveTexture(t);
		if (live && !(v.file && *v.file && IsAtlasPage(live))) v.file = live;
	}
	char fos[420];
	if (isPinwheel)
	{
		// LoadingMenu's spinning roulette wheel is a Tile3D (<nif name="loading_pinwheel">, loading01.nif)
		// with NIF-origin offsets (_x_offset=107, _y_offset=-46) scaled by user0 (loading_menu.xml:470)
		float u0 = v.user0 > 0.05f ? v.user0 : 1.0f;
		x -= 107.f * u0;
		y += 46.f * u0;
		v.w = (v.w > 1.f ? v.w : 54.f) * u0;
		v.h = (v.h > 1.f ? v.h : 54.f) * u0;
		v.file = "pinwheel:";
		isImage = true;
		sys = 0;   // <systemcolor> &nosystemcolor; </systemcolor>: full color roulette wheel
	}
	else if (isImage)
	{
		if (!strcmp(tileNm, "save_picture") || !strcmp(tileNm, "saveload_screenshot"))
		{
			char path[400];
			if (SelectedSaveFile(path, sizeof(path))) { sprintf_s(fos, "fos:%s", path); v.file = fos; }
		}
		// the Pip-Boy local map is a render target the game draws at runtime (the tile names
		// solid.dds): Godot renders its own top-down map there
		else if (!strcmp(tileNm, "MM_LocalMap_ParentImage")) v.file = "localmap:";
	}
	bool image = alpha > 0.01f && isImage && v.file && *v.file;
	bool text = alpha > 0.01f && !strcmp(type, "TEXT") && v.str && *v.str;
	if (image || text)
	{
		Item it{};
		it.kind = image ? 1 : 2;
		it.x = x; it.y = y; it.w = v.w; it.h = v.h; it.alpha = alpha; it.depth = depth; it.wrap = v.wrap;
		// In FNV XML (e.g. loading_menu.xml stat/objective labels), <brightness> -1 </brightness> means
		// "unset / default 255", NOT 0 (treating -1 as 0 turned font 7's drop-shadowed glyphs into solid black blobs!).
		float br = v.brightness < 0.f ? 1.f : (v.brightness > 255.f ? 1.f : v.brightness / 255.f);
		if (sys > 0)
		{
			uint8_t b8 = (uint8_t)(br * 255.f + 0.5f);
			it.r = it.g = it.b = b8;
		}
		else
		{
			float rr = (v.r < 0 ? 0 : v.r > 255 ? 255 : v.r) * br;
			float gg = (v.g < 0 ? 0 : v.g > 255 ? 255 : v.g) * br;
			float bb = (v.b < 0 ? 0 : v.b > 255 ? 255 : v.b) * br;
			it.r = (uint8_t)(rr + 0.5f); it.g = (uint8_t)(gg + 0.5f); it.b = (uint8_t)(bb + 0.5f);
		}
		it.font = (uint8_t)v.font; it.justify = (uint8_t)v.justify; it.a = glow ? 1 : 0; it.syscol = (uint8_t)(sys < 0 ? 0 : sys);
		// zoom/tile/crop (meters, maps, icon sheets) and the clipping rectangle (scrolling lists):
		// without these every list overflowed its box and tiled meters were stretched
		it.zoom = v.zoom; it.tile = v.tile; it.cropx = v.cropx; it.cropy = v.cropy;
		memcpy(it.clip, clip, sizeof(it.clip));
		char buf[512]; buf[0] = 0;
		SafeCopy(buf, sizeof(buf), image ? v.file : v.str);
		it.text = buf;
		out.push_back(std::move(it));
	}
	const DNode* n = FirstChild(t);
	for (int guard = 0; n && guard < 4000; ++guard)
	{
		const void* child = nullptr; const DNode* next = nullptr;
		if (!NodeNext(n, &child, &next)) break;
		Walk(child, v.locus ? x : px, v.locus ? y : py, sys, depth, level + 1, out, glow, clip);   // only locus ancestors offset children (engine 0xA013D0)
		n = next;
	}
}

static bool (*g_backbufferSize)(unsigned*, unsigned*) = nullptr;   // set by main.cpp

inline bool CursorState(float* x, float* y, bool* show)
{
	__try
	{
		const uint8_t* im = *(const uint8_t* const*)0x11D8A80;
		if (!im) return false;
		*x = *(const float*)(im + 0x38); *y = *(const float*)(im + 0x40);
		const uint8_t* node = *(const uint8_t* const*)(im + 0x84);
		*show = node && !(*(const uint32_t*)(node + 0x30) & 1) && *(const uint32_t*)(im + 0x0C) == 2;   // menu mode only
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

inline const void* MenuRoot()
{
	__try { const void* im = *(const void**)0x11D8A80; return im ? rd<const void*>(im, 0x9C) : nullptr; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

// Pip-Boy screens: the menus the game renders onto the Pip-Boy's screen (render target)
inline bool TileName(const void* t, char* out, size_t cap)
{
	__try { const char* n = rd<const char*>(t, 0x20); out[0] = 0; if (n) strncpy_s(out, cap, n, _TRUNCATE); return true; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

inline bool FullScreenPauseOpen(const void* root)
{
	static const char* kPause[] = { "StartMenu", "MainMenu", "LoadingMenu", "SleepWaitMenu", "LevelUpMenu" };
	const DNode* n = FirstChild(root);
	for (int guard = 0; n && guard < 200; ++guard)
	{
		const void* child = nullptr; const DNode* next = nullptr;
		if (!NodeNext(n, &child, &next)) break;
		char nm[64];
		if (child && TileName(child, nm, sizeof(nm)))
			for (auto k : kPause)
				if (!strcmp(nm, k))
				{
					Vals v; char type[5];
					if (ReadVals(child, v, type) && v.visible && !NodeCulled(child)) return true;
				}
		n = next;
	}
	return false;
}

// 0 = closed, 1 = STATS, 2 = ITEMS, 3 = DATA (which Pip-Boy page is up: lights its lamp)
inline int PipBoyPage(const void* root)
{
	if (FullScreenPauseOpen(root)) return 0;   // pause/system menu up (e.g. Shift+Tab): never treat Pip-Boy as active
	static const char* kPip[] = { "StatsMenu", "InventoryMenu", "MapMenu" };
	const DNode* n = FirstChild(root);
	for (int guard = 0; n && guard < 200; ++guard)
	{
		const void* child = nullptr; const DNode* next = nullptr;
		if (!NodeNext(n, &child, &next)) break;
		char nm[64];
		if (child && TileName(child, nm, sizeof(nm)))
			for (int k = 0; k < 3; ++k)
				if (!strcmp(nm, kPip[k]))
				{
					Vals v; char type[5];
					if (ReadVals(child, v, type) && v.visible && !NodeCulled(child)) return k + 1;
				}
		n = next;
	}
	return 0;
}

inline bool PipBoyOpen(const void* root)
{
	static const char* kPip[] = { "StatsMenu", "InventoryMenu", "MapMenu" };
	const DNode* n = FirstChild(root);
	for (int guard = 0; n && guard < 200; ++guard)
	{
		const void* child = nullptr; const DNode* next = nullptr;
		if (!NodeNext(n, &child, &next)) break;
		char nm[64];
		if (child && TileName(child, nm, sizeof(nm)))
			for (auto k : kPip)
				if (!strcmp(nm, k))
				{
					Vals v; char type[5];
					if (ReadVals(child, v, type) && v.visible && !NodeCulled(child)) return true;
				}
		n = next;
	}
	return false;
}

// F6 scene dump: every visible tile (diagnostics for UI differences)
inline void DumpTiles(FILE* f, const void* t, float px, float py, int level, int& n)
{
	if (!t || level > 40 || n > 4000) return;
	Vals v; char type[5];
	if (!ReadVals(t, v, type) || !v.visible || NodeCulled(t)) return;
	char nm[64]; TileName(t, nm, sizeof(nm));
	float x = px + v.x, y = py + v.y;
	char file[160] = { 0 }, str[64] = { 0 };
	if (v.file) SafeCopy(file, sizeof(file), v.file);
	if (v.str) SafeCopy(str, sizeof(str), v.str);
	char live[160] = { 0 };
	if (!strcmp(type, "IMGE")) { const char* l = LiveTexture(t); if (l) SafeCopy(live, sizeof(live), l); }
	fprintf(f, "%*s%s '%s' xy=(%.0f,%.0f) wh=(%.0f,%.0f) a=%.0f zoom=%.0f tile=%.0f crop=(%.0f,%.0f) clips=%.0f sys=%.0f%s%s%s%s%s%s\n",
		level, "", type, nm, x, y, v.w, v.h, v.alpha, v.zoom, v.tile, v.cropx, v.cropy, v.clips, v.syscol,
		file[0] ? " file=" : "", file, live[0] ? " live=" : "", live, str[0] ? " text=" : "", str);
	++n;
	const DNode* c = FirstChild(t);
	for (int guard = 0; c && guard < 4000; ++guard)
	{
		const void* child = nullptr; const DNode* next = nullptr;
		if (!NodeNext(c, &child, &next)) break;
		DumpTiles(f, child, v.locus ? x : px, v.locus ? y : py, level + 1, n);
		c = next;
	}
}

// F6 diagnostics: every top-level menu, hidden ones included (visible value + NiNode cull flag)
inline void DumpMenus(FILE* f)
{
	fprintf(f, "\n== top-level menus (all)\n");
	const DNode* c = FirstChild(MenuRoot());
	for (int guard = 0; c && guard < 200; ++guard)
	{
		const void* child = nullptr; const DNode* next = nullptr;
		if (!NodeNext(c, &child, &next)) break;
		Vals v; char type[5]; char nm[64] = { 0 };
		if (child && ReadVals(child, v, type) && TileName(child, nm, sizeof(nm)))
		{
			int kids = 0;
			for (const DNode* k = FirstChild(child); k && kids < 1000; ++kids) { const void* kc; const DNode* kn; if (!NodeNext(k, &kc, &kn)) break; k = kn; }
			fprintf(f, "%s '%s' visible=%d culled=%d alpha=%.0f children=%d\n", type, nm, v.visible ? 1 : 0, NodeCulled(child) ? 1 : 0, v.alpha, kids);
		}
		c = next;
	}
}

inline void Collect(std::vector<Item>& out, float* rootW, float* rootH, uint32_t* flags)
{
	const void* root = MenuRoot();
	if (!root) return;
	Vals v; char type[5];
	if (ReadVals(root, v, type)) { *rootW = v.w; *rootH = v.h; }
	bool pauseOpen = FullScreenPauseOpen(root);
	if (pauseOpen) *flags |= 16u;   // bit 4: full-screen pause/system menu up -> hide 1st-person viewmodel/Pip-Boy
	int page = pauseOpen ? 0 : PipBoyPage(root);
	if (page) *flags |= 1 | (1u << page);   // bit 0: Pip-Boy up; bits 1-3: STATS/ITEMS/DATA page
	if (!page)
	{
		if (!pauseOpen) Walk(root, 0, 0, -1, 0, 0, out);
		else
		{
			// Pause menu open (e.g. Shift+Tab Steam overlay pause over Pip-Boy): skip Pip-Boy pages behind it
			Vals rv; char rt[5];
			ReadVals(root, rv, rt);
			int rsys = rv.syscol > -100 ? (rv.syscol < 0 ? 0 : (int)rv.syscol) : -1;
			static const char* kPipOnly[] = { "StatsMenu", "InventoryMenu", "MapMenu", "ItemModMenu", "RepairMenu" };
			const DNode* n = FirstChild(root);
			for (int guard = 0; n && guard < 200; ++guard)
			{
				const void* child = nullptr; const DNode* next = nullptr;
				if (!NodeNext(n, &child, &next)) break;
				char nm[64]; nm[0] = 0;
				if (child) TileName(child, nm, sizeof(nm));
				bool skip = false;
				for (auto k : kPipOnly) if (!strcmp(nm, k)) skip = true;
				if (child && !skip) Walk(child, 0.f, 0.f, rsys, rv.depth, 1, out);
				n = next;
			}
		}
	}
	else
	{
		// Pip-Boy up: Godot draws all menus onto its screen (UI region 1080 x 768 at the origin).
		// Pip-Boy pages are laid out for that region; other menus (the travel/yes-no MessageMenu)
		// are centred on the full screen - move them to the screen's centre like the game does.
		Vals rv; char rt[5];
		ReadVals(root, rv, rt);
		int rsys = rv.syscol > -100 ? (rv.syscol < 0 ? 0 : (int)rv.syscol) : -1;
		float cx = 540.f - *rootW * 0.5f, cy = 384.f - *rootH * 0.5f;
		static const char* kPipPages[] = { "StatsMenu", "InventoryMenu", "MapMenu", "HUDMainMenu", "ItemModMenu", "RepairMenu" };
		const DNode* n = FirstChild(root);
		for (int guard = 0; n && guard < 200; ++guard)
		{
			const void* child = nullptr; const DNode* next = nullptr;
			if (!NodeNext(n, &child, &next)) break;
			char nm[64]; nm[0] = 0;
			if (child) TileName(child, nm, sizeof(nm));
			bool pipPage = false;
			for (auto k : kPipPages) if (!strcmp(nm, k)) pipPage = true;
			// all menus at their real position: the game hit-tests the mouse there (moving the
			// travel prompt to the Pip-Boy screen centre made Yes/No unclickable). Non-Pip-Boy menus
			// (the travel/yes-no MessageMenu) are full-screen UI: flag bit 2 -> Godot draws them in
			// screen space over the Pip-Boy (on its 1080x768 screen texture they sat off-centre, cut off)
			(void)cx; (void)cy;
			size_t first = out.size();
			if (child) Walk(child, 0.f, 0.f, rsys, rv.depth, 1, out);
			if (!pipPage) for (size_t i = first; i < out.size(); ++i) out[i].a |= 2;
			n = next;
		}
	}
	// Mouse cursor (verified live): the Cursor tile itself stays hidden; the game shows
	// InterfaceManager::cursorRootNode (+0x84) at cursorX/cursorY (+0x38/+0x40, UI units).
	float cx = 0, cy = 0; bool show = false;
	if (CursorState(&cx, &cy, &show) && show)
	{
		// the game keeps the cursor in backbuffer pixels (live: x=1278.5 at the right edge of a
		// 1280-wide screen); tiles use UI units (root 1706.7 x 960) -> convert
		unsigned bw = 0, bh = 0;
		if (g_backbufferSize && g_backbufferSize(&bw, &bh) && bw && bh)
		{
			cx = cx * *rootW / (float)bw;
			cy = cy * *rootH / (float)bh;
		}
		Item it{};
		it.kind = 1; it.x = cx; it.y = cy; it.w = 32; it.h = 32; it.alpha = 1.f; it.depth = 100000.f;
		it.r = it.g = it.b = 255;
		it.text = "Interface\\Icons\\Misc\\cursor.dds";
		out.push_back(it);
	}
}

} // namespace tiles
