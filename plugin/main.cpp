// GodotBridge — xNVSE plugin that mirrors Fallout: New Vegas' live scene to a Godot renderer.
//
// Gamebryo keeps running the game (logic, AI, scripts, physics, mods). Every frame this
// plugin snapshots what is loaded and streams it over localhost TCP to the Godot frontend,
// which owns all drawing. Wire format: docs/PROTOCOL.md (v2, tagged chunks, delta transforms).

#include <winsock2.h>
#include <ws2tcpip.h>
#include <shlobj.h>
#include "nvse/PluginAPI.h"
#include "nvse/GameRTTI.h"
#include "nvse/GameForms.h"
#include "Offsets.h"
#include "Debug.h"
#include "Actors.h"
#include "UiCapture.h"
#include "UiTiles.h"
#include "SceneDump.h"
#include <vector>
#include <map>
#include <algorithm>
#include <unordered_map>
#include <unordered_set>
#include <cstring>
#include <cmath>

IDebugLog gLog("GodotBridge.log");

static PluginHandle g_handle = kPluginHandle_Invalid;
static NVSEMessagingInterface* g_msg = nullptr;

static constexpr uint16_t kPort = 47800;
static constexpr uint32_t kMagic = 'RBGF'; // "FGBR"
static constexpr uint32_t kProtoVersion = 2;

enum Chunk : uint32_t {
	CH_FRAME = 1, CH_CAMERA = 2, CH_SUN = 3, CH_ENV = 4, CH_DEFS = 5, CH_XFORMS = 6,
	CH_REMOVED = 7, CH_LIGHTS = 8, CH_LAND = 9, CH_LAND_REMOVED = 10, CH_ACTOR_DEF = 11, CH_ACTOR_POSE = 12, CH_WINDOW = 13, CH_NODE_XFORMS = 14, CH_REF_TEX = 15, CH_PARTICLES = 16, CH_EVENT = 17, CH_UI = 18, CH_SKY = 19, CH_HUD = 20, CH_TILES = 21, CH_SHADERS = 22, CH_EMIT = 23, CH_GEOM_STATE = 24,
};

// ---------------------------------------------------------------------------------------------
// Networking (non-blocking, single client, driven from the main game loop)
// ---------------------------------------------------------------------------------------------
static SOCKET g_listen = INVALID_SOCKET;
static SOCKET g_client = INVALID_SOCKET;
static std::vector<uint8_t> g_out;
static size_t g_outPos = 0;

// Per-connection state (reset on connect)
struct DefInfo { uint32_t baseID; uint32_t pathHash; };
struct XfState { float xf[13]; uint32_t flags; uint32_t seenFrame; };
static std::unordered_map<uint32_t, DefInfo> g_sentDefs;
static std::unordered_map<uint32_t, XfState> g_sentXf;
static std::unordered_map<uint32_t, uint32_t> g_sentLand; // land formID -> seen frame
static uint32_t g_frameNo = 0;

struct ActorState { uint32_t signature = 0; const void* root = nullptr; uint32_t seenFrame = 0; std::vector<const void*> bones, rigid; };
static std::unordered_map<uint32_t, ActorState> g_actors;
// F6: first-person bones - engine world (@68) vs composed from locals (@34). Shows whether the
// game leaves some bones at rest outdoors or whether our composed values differ from its own.
static bool ReadLocalRow0(const void* b, float out[3])
{
	__try { memcpy(out, (const uint8_t*)b + 0x34, 12); return true; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static bool ReadCamera(float camXf[13], float frustum[6], float& fov);
static void DumpFPBones(const void* root, const void* const* bones, size_t n)
{
	FILE* bf = nullptr;
	if (fopen_s(&bf, "GodotBridge_fpbones.txt", "w") != 0 || !bf) return;
	{
		// game camera at the same moment (aim check: the shot goes along the camera's forward axis)
		float cam[13]{}, fr[6]{}, fov = 0;
		if (ReadCamera(cam, fr, fov))
			fprintf(bf, "camera pos %.2f %.2f %.2f rot %.4f %.4f %.4f %.4f %.4f %.4f %.4f %.4f %.4f frustum l %.4f r %.4f t %.4f b %.4f n %.2f f %.0f worldfov %.2f\n",
				cam[9], cam[10], cam[11], cam[0], cam[1], cam[2], cam[3], cam[4], cam[5], cam[6], cam[7], cam[8], fr[0], fr[1], fr[2], fr[3], fr[4], fr[5], fov);
	}
	fprintf(bf, "bone | world pos | composed pos | pos diff | world rot row0 | local rot row0 | world rot rows 1,2\n");
	for (size_t i = 0; i < n; ++i)
	{
		float wx[13], cx[13], lr[3] = { 0, 0, 0 };
		actors::ReadXf(bones[i], wx);
		bool ok = actors::ReadXfFromRoot(bones[i], root, cx);
		ReadLocalRow0(bones[i], lr);
		float d = ok ? sqrtf((wx[9] - cx[9]) * (wx[9] - cx[9]) + (wx[10] - cx[10]) * (wx[10] - cx[10]) + (wx[11] - cx[11]) * (wx[11] - cx[11])) : -1.f;
		fprintf(bf, "%s | %.2f %.2f %.2f | %.2f %.2f %.2f | %.3f | %.4f %.4f %.4f | %.3f %.3f %.3f | %.4f %.4f %.4f %.4f %.4f %.4f\n", dbg::NameOf(bones[i]),
			wx[9], wx[10], wx[11], cx[9], cx[10], cx[11], d, wx[0], wx[1], wx[2], lr[0], lr[1], lr[2], wx[3], wx[4], wx[5], wx[6], wx[7], wx[8]);
	}
	fclose(bf);
}

static constexpr float kActorRange = 8192.f; // game units from the camera
static std::unordered_map<uint32_t, uint32_t> g_nodeHash;
static std::unordered_set<uint32_t> g_texSent;
static std::unordered_set<uint32_t> g_skinnedStatic;
static volatile bool g_overlayActive = false;   // Steam overlay open (Godot window steps aside)
static std::string g_savedGame;   // .fos just written by the game -> Godot puts its picture in
static std::unordered_set<uint32_t> g_psysRefs;   // refs that contain particle systems (found once) // non-actor refs with skinned geometry (flags, cloth, banners) // refs whose live texture swaps were reported // animated refs: hash of last sent child transforms

static uint32_t g_sentWeather = 0;
static uint32_t g_tilesHash = 0;
static bool g_uiOnly = false;
static volatile bool g_dumpScene = false;   // F6: write GodotBridge_scene.txt
static volatile uint32_t g_beat = 0;   // frame heartbeat (hang watchdog)
static HWND g_godotHwnd = nullptr;
static HANDLE g_godotProc = nullptr;
static DWORD g_godotPid = 0;
static DWORD WINAPI DockThread(LPVOID);  // Godot renderer started by the plugin (auto-replace)    // Godot's window, docked as a child of the game window (EMBED)   // Present-path frames (menus/loading): UI only, never touch the world
static NVSEConsoleInterface* g_console = nullptr;
static std::string g_pendingConsole;              // run on the main thread (test automation: CON <line>)
static double g_loopUs = 0; static uint32_t g_loopN = 0;
static std::unordered_map<uint32_t, uint32_t> g_emitHash;    // refs whose emittance color was sent (hashed for day/night updates)
static std::unordered_map<uint32_t, uint32_t> g_stateHash;   // animated refs: hash of geometry state
static void ResetConnState() { g_stateHash.clear(); g_emitHash.clear(); g_sentWeather = 0; g_tilesHash = 0; g_sentDefs.clear(); g_sentXf.clear(); g_sentLand.clear(); g_actors.clear(); g_nodeHash.clear(); g_texSent.clear(); g_skinnedStatic.clear(); g_psysRefs.clear(); g_out.clear(); g_outPos = 0; }

static void NetInit()
{
	WSADATA wsa;
	if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) { _MESSAGE("WSAStartup failed"); return; }
	g_listen = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	if (g_listen == INVALID_SOCKET) return;
	BOOL yes = TRUE;
	setsockopt(g_listen, SOL_SOCKET, SO_REUSEADDR, (const char*)&yes, sizeof(yes));
	sockaddr_in addr{};
	addr.sin_family = AF_INET;
	addr.sin_port = htons(kPort);
	inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
	if (bind(g_listen, (sockaddr*)&addr, sizeof(addr)) != 0 || listen(g_listen, 1) != 0)
	{
		_MESSAGE("bind/listen on 127.0.0.1:%u failed (%d)", kPort, WSAGetLastError());
		closesocket(g_listen); g_listen = INVALID_SOCKET; return;
	}
	u_long nb = 1; ioctlsocket(g_listen, FIONBIO, &nb);
	_MESSAGE("listening on 127.0.0.1:%u (protocol v%u)", kPort, kProtoVersion);
}

static void RestoreDisplay();

static void DropClient()
{
	if (g_client != INVALID_SOCKET) { closesocket(g_client); g_client = INVALID_SOCKET; _MESSAGE("client disconnected"); }
	ResetConnState();
	RestoreDisplay();
}

static void HandleCommands(const char* text);

// ---------------------------------------------------------------------------------------------
// Display replacement (off by default; enabled by the Godot client, reverted on disconnect)
//   HIDE3D: cull the game's world/LOD/sky roots so Gamebryo only draws HUD/menus
//   LAYERED: color-key black in the game window so a Godot window behind it shows through
// ---------------------------------------------------------------------------------------------
static bool g_hide3D = false, g_layered = false;

static HWND GameWindow()
{
	__try { const void* os = *(const void**)0x11DEA0C; return os ? rd<HWND>(os, 0x08) : nullptr; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

static void SetCulled(const void* node, bool culled)
{
	__try
	{
		if (!node) return;
		uint32_t* f = (uint32_t*)((uint8_t*)node + off::AV_flags);
		if (culled) *f |= off::AVFlag_Hidden; else *f &= ~off::AVFlag_Hidden;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

// The engine's own ToggleGrass console command (CommandInfo @0x118F358 -> execute @0x5B70C0);
// grass is drawn by a separate manager that culling the world roots does not cover.
static bool g_grassOff = false;
static void ToggleGrassRaw()
{
	typedef bool(__cdecl* Exec_t)(void*, void*, void*, void*, void*, void*, double*, uint32_t*);
	double result = 0; uint32_t opOffset = 0;
	__try { ((Exec_t)0x5B70C0)(nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, &result, &opOffset); }
	__except (EXCEPTION_EXECUTE_HANDLER) { _MESSAGE("ToggleGrass call faulted"); }
}

// ---------------------------------------------------------------- F11 comparison screenshot
static volatile int g_shotFrames = 0;      // >0: the game's world is visible for this many presents
static volatile bool g_shotSaved = false;  // the game's frame is on disk: tell Godot
static char g_shotPath[MAX_PATH] = { 0 };

// Saves the backbuffer (the game's own rendering, HUD included) as a 24-bit BMP.
static bool SaveBackbufferBmp(IDirect3DDevice9* dev, const char* path)
{
	IDirect3DSurface9* bb = nullptr;
	if (FAILED(dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bb)) || !bb) return false;
	D3DSURFACE_DESC d; bb->GetDesc(&d);
	IDirect3DSurface9* src = bb; IDirect3DSurface9* resolved = nullptr; IDirect3DSurface9* sys = nullptr;
	bool ok = false;
	if (d.MultiSampleType != D3DMULTISAMPLE_NONE)   // MSAA: resolve first
	{
		if (SUCCEEDED(dev->CreateRenderTarget(d.Width, d.Height, d.Format, D3DMULTISAMPLE_NONE, 0, FALSE, &resolved, nullptr))
			&& SUCCEEDED(dev->StretchRect(bb, nullptr, resolved, nullptr, D3DTEXF_NONE))) src = resolved;
	}
	if (SUCCEEDED(dev->CreateOffscreenPlainSurface(d.Width, d.Height, d.Format, D3DPOOL_SYSTEMMEM, &sys, nullptr))
		&& SUCCEEDED(dev->GetRenderTargetData(src, sys)))
	{
		D3DLOCKED_RECT lr;
		if (SUCCEEDED(sys->LockRect(&lr, nullptr, D3DLOCK_READONLY)))
		{
			FILE* f = nullptr;
			if (fopen_s(&f, path, "wb") == 0 && f)
			{
				uint32_t rowBytes = (d.Width * 3 + 3) & ~3u, img = rowBytes * d.Height;
				uint8_t hdr[54] = { 'B', 'M' };
				*(uint32_t*)(hdr + 2) = 54 + img; *(uint32_t*)(hdr + 10) = 54; *(uint32_t*)(hdr + 14) = 40;
				*(int32_t*)(hdr + 18) = (int32_t)d.Width; *(int32_t*)(hdr + 22) = (int32_t)d.Height;
				*(uint16_t*)(hdr + 26) = 1; *(uint16_t*)(hdr + 28) = 24; *(uint32_t*)(hdr + 34) = img;
				fwrite(hdr, 1, 54, f);
				std::vector<uint8_t> row(rowBytes, 0);
				for (int y = (int)d.Height - 1; y >= 0; --y)   // BMP rows bottom-up
				{
					const uint8_t* s = (const uint8_t*)lr.pBits + (size_t)y * lr.Pitch;
					for (UINT x = 0; x < d.Width; ++x) { row[x * 3] = s[x * 4]; row[x * 3 + 1] = s[x * 4 + 1]; row[x * 3 + 2] = s[x * 4 + 2]; }
					fwrite(row.data(), 1, rowBytes, f);
				}
				fclose(f);
				ok = true;
			}
			sys->UnlockRect();
		}
	}
	if (sys) sys->Release();
	if (resolved) resolved->Release();
	bb->Release();
	return ok;
}

// Present hook, before the game's frame is blanked: count down, save the last frame
static void ShotBeforeBlank(IDirect3DDevice9* dev)
{
	if (g_shotFrames <= 0) return;
	if (--g_shotFrames == 0)
	{
		GetFullPathNameA("GodotBridge_shot.bmp", MAX_PATH, g_shotPath, nullptr);
		bool ok = SaveBackbufferBmp(dev, g_shotPath);
		_MESSAGE("F11: game frame %s (%s)", ok ? "saved" : "NOT saved", g_shotPath);
		if (ok) g_shotSaved = true;
	}
}

static void ApplyHide3D(bool on)
{
	if (on != g_grassOff) { ToggleGrassRaw(); g_grassOff = on; }
	__try
	{
		const void* tes = *(const void**)off::TES_Singleton;
		if (!tes) return;
		SetCulled(rd<const void*>(tes, 0x0C), on); // objRoot
		SetCulled(rd<const void*>(tes, 0x10), on); // LODroot
		SetCulled(rd<const void*>(tes, 0x14), on); // waterLODRoot
		const void* sky = rd<const void*>(tes, off::TES_sky);
		if (sky) { SetCulled(rd<const void*>(sky, 0x04), on); SetCulled(rd<const void*>(sky, 0x08), on); }
		if (on)
		{
			// Keep Strip signs (UltraLuxSign, Lucky38StairLights), props and actors loaded across the
			// entire uGrids area instead of FNV's Xbox-360 D3D9 fade slider (~35 m); D3D9 draw is off.
			float* fadeObj = (float*)(0x11C3D78 + 4);   // fLODFadeOutMultObjects:LOD
			float* fadeItm = (float*)(0x11C3D0C + 4);   // fLODFadeOutMultItems:LOD
			float* fadeAct = (float*)(0x11C3EC0 + 4);   // fLODFadeOutMultActors:LOD
			if (*fadeObj < 25.f) *fadeObj = 25.f;
			if (*fadeItm < 20.f) *fadeItm = 20.f;
			if (*fadeAct < 22.f) *fadeAct = 22.f;
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

static void ApplyLayered(bool on)
{
	HWND h = GameWindow();
	if (!h) return;
	LONG ex = GetWindowLongA(h, GWL_EXSTYLE);
	if (on)
	{
		SetWindowLongA(h, GWL_EXSTYLE, ex | WS_EX_LAYERED);
		SetLayeredWindowAttributes(h, RGB(0, 0, 0), 0, LWA_COLORKEY);
		// the game window (HUD, menus, Pip-Boy) stays above the Godot window behind it
		SetWindowPos(h, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
	}
	else
	{
		if (ex & WS_EX_LAYERED) SetWindowLongA(h, GWL_EXSTYLE, ex & ~WS_EX_LAYERED);
		SetWindowPos(h, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
	}
}

static void RestoreDisplay()
{
	ui::g_enabled = false;
	if (g_hide3D) { ApplyHide3D(false); g_hide3D = false; }
	if (g_layered) { ApplyLayered(false); g_layered = false; }
}

static bool GodotDocked();
static void NetPoll()
{
	if (g_listen == INVALID_SOCKET) return;
	{
		// A new renderer replaces the current client unless the current one is docked and alive
		// (stale Godots, e.g. one whose window died with an earlier game window, must not block it).
		SOCKET s = accept(g_listen, nullptr, nullptr);
		if (s != INVALID_SOCKET && g_client != INVALID_SOCKET)
		{
			if (GodotDocked()) { closesocket(s); s = INVALID_SOCKET; }
			else { _MESSAGE("new client replaces the current one"); DropClient(); }
		}
		if (s != INVALID_SOCKET)
		{
			u_long nb = 1; ioctlsocket(s, FIONBIO, &nb);
			BOOL nd = TRUE; setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char*)&nd, sizeof(nd));
			int sz = 256 << 10; setsockopt(s, SOL_SOCKET, SO_SNDBUF, (const char*)&sz, sizeof(sz));
			g_client = s; ResetConnState();
			_MESSAGE("client connected");
		}
		if (g_client == INVALID_SOCKET) return;
	}
	char tmp[256];
	int r = recv(g_client, tmp, sizeof(tmp) - 1, 0);
	if (r == 0 || (r < 0 && WSAGetLastError() != WSAEWOULDBLOCK)) { DropClient(); return; }
	if (r > 0) { tmp[r] = 0; HandleCommands(tmp); }
	while (g_outPos < g_out.size())
	{
		int n = send(g_client, (const char*)g_out.data() + g_outPos, (int)(g_out.size() - g_outPos), 0);
		if (n > 0) { g_outPos += n; continue; }
		if (WSAGetLastError() == WSAEWOULDBLOCK) break;
		DropClient(); return;
	}
	if (g_outPos >= g_out.size()) { g_out.clear(); g_outPos = 0; }
}

// ---------------------------------------------------------------------------------------------
// Serialisation helpers
// ---------------------------------------------------------------------------------------------
struct Writer
{
	std::vector<uint8_t>& b;
	template <typename T> void put(const T& v) { const uint8_t* p = (const uint8_t*)&v; b.insert(b.end(), p, p + sizeof(T)); }
	void bytes(const void* p, size_t n) { b.insert(b.end(), (const uint8_t*)p, (const uint8_t*)p + n); }
	void str16(const char* s) { uint16_t n = s ? (uint16_t)strnlen(s, 1024) : 0; put(n); if (n) bytes(s, n); }
	size_t pos() const { return b.size(); }
	template <typename T> void patch(size_t at, const T& v) { memcpy(b.data() + at, &v, sizeof(T)); }
	size_t beginChunk(uint32_t type) { put(type); size_t at = pos(); put<uint32_t>(0); return at; }
	void endChunk(size_t at) { patch(at, (uint32_t)(pos() - at - 4)); }
};

static uint32_t Fnv1a(const char* s)
{
	uint32_t h = 2166136261u;
	for (; s && *s; ++s) { h ^= (uint8_t)*s; h *= 16777619u; }
	return h;
}

static bool SafeStr(const char* p, char* out, size_t cap)
{
	__try
	{
		if (!p) { out[0] = 0; return false; }
		size_t i = 0;
		for (; i + 1 < cap && p[i]; ++i) out[i] = p[i];
		out[i] = 0;
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { out[0] = 0; return false; }
}

// ---------------------------------------------------------------------------------------------
// References
// ---------------------------------------------------------------------------------------------
static const char kKnown[] = "\x01known";

struct RefSnapshot
{
	uint32_t refID, baseID;
	uint8_t formType;
	const char* modelPath;
	float xf[13];
	uint32_t flags; // bit0 hidden, bit1 no 3D
	const void* ref;
	const void* root;
};

// Leveled/templated NPCs have a runtime 0xFFxxxxxx clone as ref->baseForm; their pre-baked
// FaceGen tint texture (textures/characters/facemods/<esm>/<formID>_0.dds) is keyed by the
// concrete TESNPC in the plugin file. Unwrap ExtraLeveledCreature (0x2E) and templateActor (+0x54).
static uint32_t ResolveFaceGenBaseID(const void* ref, const void* base)
{
	uint32_t fallback = rd<uint32_t>(base, off::Form_refID);
	__try
	{
		if (rd<uint8_t>(base, off::Form_typeID) != 0x2A) return fallback;   // only TESNPC
		const uint8_t* cur = (const uint8_t*)base;
		// Check ExtraLeveledCreature (type 0x2E): +0x0C = originalBase (TESNPC* before cloning), +0x10 = template
		const uint8_t* xd = rd<const uint8_t*>(ref, 0x44 + 4);
		for (int guard = 0; xd && guard < 64; ++guard)
		{
			if (xd[4] == 0x2E)
			{
				const uint8_t* orig = *(const uint8_t* const*)(xd + 0x0C);
				if (orig && orig[4] == 0x2A) { cur = orig; break; }
			}
			xd = *(const uint8_t* const*)(xd + 8);
		}
		// Follow TESActorBaseData::templateActor (@0x30 + 0x24 = 0x54) while kTemplate_UseTraits (bit 0 of @0x4A)
		for (int hops = 0; cur && hops < 8; ++hops)
		{
			uint16_t tflags = *(const uint16_t*)(cur + 0x4A);
			const uint8_t* tmpl = *(const uint8_t* const*)(cur + 0x54);
			uint32_t cid = *(const uint32_t*)(cur + off::Form_refID);
			if ((tflags & 1) && tmpl)
			{
				if (tmpl[4] == 0x2A) { cur = tmpl; continue; }
			}
			if ((cid >> 24) != 0xFF) return cid;
			if (tmpl && tmpl[4] == 0x2A) { cur = tmpl; continue; }
			break;
		}
		if (cur && cur[4] == 0x2A)
		{
			uint32_t cid = *(const uint32_t*)(cur + off::Form_refID);
			if ((cid >> 24) != 0xFF) return cid;
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return fallback;
}

static bool ReadRef(const void* ref, RefSnapshot& out)
{
	__try
	{
		uint32_t fflags = rd<uint32_t>(ref, off::Form_flags);
		if (fflags & off::FormFlag_Deleted) return false;
		const void* base = rd<const void*>(ref, off::Ref_baseForm);
		if (!base) return false;
		out.refID = rd<uint32_t>(ref, off::Form_refID);
		out.baseID = ResolveFaceGenBaseID(ref, base);
		out.formType = rd<uint8_t>(base, off::Form_typeID);
		out.flags = (fflags & off::FormFlag_Disabled) ? 1u : 0u;
		const void* rs = rd<const void*>(ref, off::Ref_renderState);
		const void* node = rs ? rd<const void*>(rs, off::RenderState_rootNode) : nullptr;
		out.root = node;
		if (node)
		{
			memcpy(out.xf, ptr<float>(node, off::AV_worldTransform), sizeof(float) * 13);
			if (rd<uint32_t>(node, off::AV_flags) & off::AVFlag_Hidden) out.flags |= 1u;
		}
		else
		{
			memset(out.xf, 0, sizeof(out.xf));
			out.xf[0] = out.xf[4] = out.xf[8] = 1.0f;
			const float* p = ptr<float>(ref, off::Ref_position);
			out.xf[9] = p[0]; out.xf[10] = p[1]; out.xf[11] = p[2];
			out.xf[12] = rd<float>(ref, off::Ref_scale);
			out.flags |= 3u;
		}
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static const char* ModelPathOf(TESForm* base)
{
	__try
	{
		TESModel* model = DYNAMIC_CAST(base, TESForm, TESModel);
		if (!model) return nullptr;
		const char* p = model->nifPath.CStr();
		return (p && *p) ? p : nullptr;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

static void CollectCellRefs(const void* cell, std::vector<RefSnapshot>& refs, bool loadedOnly = false)
{
	if (!cell) return;
	struct Node { const void* data; const Node* next; };
	const Node* n = ptr<Node>(cell, off::Cell_objectList);
	int guard = 0;
	__try
	{
		for (; n && guard < 100000; n = n->next, ++guard)
		{
			if (!n->data) continue;
			RefSnapshot s{};
			if (!ReadRef(n->data, s)) continue;
			if (loadedOnly && !s.root) continue;  // persistent refs: only those the game has loaded
			s.ref = n->data;
			auto it = g_sentDefs.find(s.refID);
			s.modelPath = (it != g_sentDefs.end() && it->second.baseID == s.baseID) ? kKnown
				: ModelPathOf((TESForm*)rd<void*>(n->data, off::Ref_baseForm));
			refs.push_back(s);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

// ---------------------------------------------------------------------------------------------
// Camera / sun / environment
// ---------------------------------------------------------------------------------------------
static bool ReadCamera(float camXf[13], float frustum[6], float& fov)
{
	__try
	{
		const void* sg = *(const void**)off::SceneGraph_Singleton;
		if (!sg) return false;
		const void* cam = rd<const void*>(sg, off::SceneGraph_camera);
		if (!cam) return false;
		memcpy(camXf, ptr<float>(cam, off::AV_worldTransform), sizeof(float) * 13);
		memcpy(frustum, ptr<float>(cam, off::Camera_frustum), sizeof(float) * 6);
		fov = rd<float>(sg, off::SceneGraph_cameraFOV);
		// The scene-graph camera may be set up for the first-person viewmodel pass (55�) when we read
		// it; the world is drawn with the player's world FOV (JIP: PlayerCharacter::worldFOV @0x670).
		const void* pc = *(const void**)0x11DEA3C;
		if (pc) { float wf = rd<float>(pc, 0x670); if (wf > 10.f && wf < 170.f) fov = wf; }
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static bool ReadSun(const void* tes, float out[10])
{
	__try
	{
		const void* l = rd<const void*>(tes, off::TES_directionalLight);
		if (!l) return false;
		const float* rot = ptr<float>(l, off::AV_worldTransform);
		out[0] = rot[0]; out[1] = rot[3]; out[2] = rot[6];
		memcpy(out + 3, ptr<float>(l, off::Light_diffuse), 12);
		memcpy(out + 6, ptr<float>(l, off::Light_ambient), 12);
		out[9] = rd<float>(l, off::Light_fade);
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// ENV chunk body (all floats unless noted):
//   u8 hasFog, u8 hasSky, u8 hasCellLighting, u8 pad
//   fogColor3, fogStart, fogEnd, fogPower
//   skyUpper3, skyLower3, horizon3, sunFog3, sunAmbient3, sunDirectional3, gameHour
//   cellAmbient3, cellDirectional3, cellFogColor3, cellFogNear, cellFogFar, cellFogPower
//   f32 waterHeight (current interior/player cell; NaN if none)
struct EnvData { uint8_t hasFog, hasSky, hasCell, pad; float fog[6]; float sky[19]; float cell[12]; float water; };

static void ColorU8(uint32_t rgba, float* out) { out[0] = (rgba & 0xFF) / 255.f; out[1] = ((rgba >> 8) & 0xFF) / 255.f; out[2] = ((rgba >> 16) & 0xFF) / 255.f; }

static void ReadEnv(const void* tes, const void* interior, EnvData& e)
{
	memset(&e, 0, sizeof(e));
	e.water = NAN;
	e.sky[18] = -1.f;   // game hour unknown
	__try
	{
		const void* fog = rd<const void*>(tes, off::TES_fogProperty);
		if (!fog)
		{
			const void* ssn = *(const void**)off::ShadowSceneNode_Ptr;
			if (ssn) fog = rd<const void*>(ssn, off::SSN_fogProperty);
		}
		if (fog)
		{
			e.hasFog = 1;
			memcpy(e.fog, ptr<float>(fog, off::Fog_color), 12);
			e.fog[3] = rd<float>(fog, off::Fog_start);
			e.fog[4] = rd<float>(fog, off::Fog_end);
			e.fog[5] = rd<float>(fog, off::Fog_power);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { e.hasFog = 0; }
	__try
	{
		const void* sky = rd<const void*>(tes, off::TES_sky);
		if (sky)  // interiors too: their sun color drives window light / external emittance
		{
			e.hasSky = 1;
			memcpy(e.sky + 0, ptr<float>(sky, off::Sky_skyUpper), 12);
			memcpy(e.sky + 3, ptr<float>(sky, off::Sky_skyLower), 12);
			memcpy(e.sky + 6, ptr<float>(sky, off::Sky_horizon), 12);
			memcpy(e.sky + 9, ptr<float>(sky, off::Sky_sunFog), 12);
			memcpy(e.sky + 12, ptr<float>(sky, off::Sky_sunAmbient), 12);
			memcpy(e.sky + 15, ptr<float>(sky, off::Sky_sunDirectional), 12);
			e.sky[18] = rd<float>(sky, off::Sky_gameHour);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { e.hasSky = 0; }
	// live game hour (GameHour global): drives day/night window light indoors, where the Sky is stale
	__try
	{
		const void* hourGlobal = rd<const void*>((const void*)off::TimeGlobals_Ptr, off::TimeGlobals_hour);
		if (hourGlobal) { float h = rd<float>(hourGlobal, off::Global_data); if (h >= 0.f && h <= 24.f) e.sky[18] = h; }
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	__try
	{
		if (interior)
		{
			const void* l = rd<const void*>(interior, off::Cell_interiorLighting);
			if (l)
			{
				e.hasCell = 1;
				ColorU8(rd<uint32_t>(l, off::CellLight_ambient), e.cell + 0);
				ColorU8(rd<uint32_t>(l, off::CellLight_directional), e.cell + 3);
				ColorU8(rd<uint32_t>(l, off::CellLight_fog), e.cell + 6);
				e.cell[9] = rd<float>(l, off::CellLight_fogNear);
				e.cell[10] = rd<float>(l, off::CellLight_fogFar);
				e.cell[11] = rd<float>(l, off::CellLight_fogPower);
			}
			if (rd<uint8_t>(interior, 0x24) & 0x02) e.water = rd<float>(interior, off::Cell_waterHeight);   // cellFlags: has water (JIP)
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { e.hasCell = 0; }
}

// LIGHTS chunk entry
struct LightRec { uint32_t key; uint8_t type, on, pad[2]; float pos[3], dir[3], color[3], radius, dimmer, outer; };

static void CollectLights(std::vector<LightRec>& out)
{
	__try
	{
		const void* ssn = *(const void**)off::ShadowSceneNode_Ptr;
		if (!ssn) return;
		const void* tes = *(const void**)off::TES_Singleton;
		const void* objRoot = tes ? rd<const void*>(tes, 0x0C) : nullptr;
		const void* lodRoot = tes ? rd<const void*>(tes, 0x10) : nullptr;
		const void* waterRoot = tes ? rd<const void*>(tes, 0x14) : nullptr;
		struct DNode { const DNode* next; const DNode* prev; const void* data; };
		const DNode* n = *(const DNode* const*)((const uint8_t*)ssn + off::SSN_sceneLights);
		for (int guard = 0; n && guard < 1024; n = n->next, ++guard)
		{
			const void* ld = n->data;
			if (!ld) continue;
			const void* l = rd<const void*>(ld, off::LD_light);
			if (!l) continue;
			uint8_t type = rd<uint8_t>(l, off::Effect_type);
			if (type != 2 && type != 4) continue;
			LightRec r{};
			r.key = (uint32_t)(uintptr_t)l;
			r.type = type;
			r.on = rd<uint8_t>(l, off::Effect_switchState) ? 1 : 0;
			for (const void* p = l; p && r.on; p = rd<const void*>(p, 0x18))
			{
				// Stop at TES world roots that ApplyHide3D(true) culls (objRoot='ObjectLODRoot' @tes+0x0C,
				// lodRoot @tes+0x10, waterRoot @tes+0x14) and ShadowSceneNode so HIDE3D never turns off lights.
				if (p == objRoot || p == lodRoot || p == waterRoot || p == ssn) break;
				if ((rd<uint32_t>(p, off::AV_flags) & off::AVFlag_Hidden) || rd<float>(p, 0x64) < 0.001f) { r.on = 0; break; }
			}
			memcpy(r.pos, ptr<float>(l, off::AV_worldPos), 12);
			const float* rot = ptr<float>(l, off::AV_worldTransform);
			r.dir[0] = rot[0]; r.dir[1] = rot[3]; r.dir[2] = rot[6];
			memcpy(r.color, ptr<float>(l, off::Light_diffuse), 12);
			r.radius = rd<float>(l, off::PointLight_radius);
			r.dimmer = rd<float>(l, off::Light_fade);
			r.outer = type == 4 ? rd<float>(l, off::SpotLight_outer) : 0.f;
			out.push_back(r);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

// ---------------------------------------------------------------------------------------------
// Terrain
// ---------------------------------------------------------------------------------------------
static constexpr int kQuadVerts = 289; // 17 x 17

static uint32_t LandIDOf(const void* cell)
{
	__try
	{
		const void* land = rd<const void*>(cell, off::Cell_land);
		return land ? rd<uint32_t>(land, off::Form_refID) : 0;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

static uint8_t ReadLandNodeXf(const void* cell, float xf[13], float minMax[2])
{
	static int s_logged = 0;
	__try
	{
		const void* land = rd<const void*>(cell, off::Cell_land);
		const void* ld = land ? rd<const void*>(land, off::Land_landData) : nullptr;
		if (!ld) return 0;
		minMax[0] = rd<float>(ld, 0x18); minMax[1] = rd<float>(ld, 0x1C);
		const void* obj = rd<const void*>(ld, 0x14);
		if (s_logged < 4)
		{
			++s_logged;
			_MESSAGE("land node: obj=%p type=%s min=%.1f max=%.1f", obj, obj ? dbg::RttiName(obj) : "-", minMax[0], minMax[1]);
			if (obj && dbg::IsA(obj, "NiAVObject"))
			{
				const float* f = ptr<float>(obj, off::AV_worldTransform);
				_MESSAGE("   world pos=(%.1f %.1f %.1f) scale=%.2f", f[9], f[10], f[11], f[12]);
			}
		}
		if (obj && dbg::IsA(obj, "NiAVObject"))
		{
			memcpy(xf, ptr<float>(obj, off::AV_worldTransform), 52);
			return 1;
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return 0;
}

// Writes one LAND entry if loaded; returns false if not ready.
static bool WriteLand(Writer& w, const void* cell, uint32_t& landIDOut)
{
	// gather into locals first so a fault mid-way leaves the stream intact
	float verts[4][kQuadVerts][3], norms[4][kQuadVerts][3], cols[4][kQuadVerts][4];
	char tex[4][260];
	// grass per quad (TESLandTexture::grasses @0x20 -> TESGrass: model path @0x34, density @0x48,
	// min/max slope @0x49/0x4A, positionRange @0x54, heightRange @0x58)
	struct GrassRec { char model[200]; uint8_t density, minSlope, maxSlope; float posRange, heightRange; };
	GrassRec grass[4][4]; uint8_t ngrass[4] = { 0, 0, 0, 0 };
	int32_t cx, cy;
	uint32_t landID;
	__try
	{
		const void* land = rd<const void*>(cell, off::Cell_land);
		if (!land) return false;
		const void* ld = rd<const void*>(land, off::Land_landData);
		if (!ld) return false;
		const void* const* gv = rd<const void* const*>(ld, off::LandData_geometry);
		const void* const* gn = rd<const void* const*>(ld, off::LandData_normals);
		const void* const* gc = rd<const void* const*>(ld, off::LandData_colors);
		if (!gv) return false;
		landID = rd<uint32_t>(land, off::Form_refID);
		cx = rd<int32_t>(ld, off::LandData_cellX);
		cy = rd<int32_t>(ld, off::LandData_cellY);
		for (int q = 0; q < 4; ++q)
		{
			if (!gv[q]) return false;
			memcpy(verts[q], gv[q], sizeof(verts[q]));
			if (gn && gn[q]) memcpy(norms[q], gn[q], sizeof(norms[q])); else memset(norms[q], 0, sizeof(norms[q]));
			if (gc && gc[q]) memcpy(cols[q], gc[q], sizeof(cols[q]));
			else for (int i = 0; i < kQuadVerts; ++i) cols[q][i][0] = cols[q][i][1] = cols[q][i][2] = cols[q][i][3] = 1.f;
			tex[q][0] = 0;
			const void* lt = ptr<const void*>(ld, off::LandData_textures)[q];
			if (lt)
			{
				const void* ts = rd<const void*>(lt, off::LandTex_textureSet);
				if (ts) SafeStr(rd<const char*>(ts, off::TexSet_diffusePath), tex[q], sizeof(tex[q]));
				struct GNode { const void* data; const GNode* next; };
				for (const GNode* gn = ptr<GNode>(lt, 0x20); gn && ngrass[q] < 4; gn = gn->next)
				{
					const void* g = gn->data;
					if (!g) continue;
					GrassRec& gr = grass[q][ngrass[q]];
					SafeStr(rd<const char*>(g, 0x34), gr.model, sizeof(gr.model));
					if (!gr.model[0]) continue;
					gr.density = rd<uint8_t>(g, 0x48); gr.minSlope = rd<uint8_t>(g, 0x49); gr.maxSlope = rd<uint8_t>(g, 0x4A);
					gr.posRange = rd<float>(g, 0x54); gr.heightRange = rd<float>(g, 0x58);
					++ngrass[q];
				}
			}
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
	// v2.1: world transform of the land's scene node (LandData+0x14) when it is a NiAVObject,
	// plus min/max height, so Godot doesn't have to guess the vertex frame.
	float landXf[13] = { 1,0,0, 0,1,0, 0,0,1, 0,0,0, 1 };
	float minMax[2] = { 0, 0 };
	uint8_t hasXf = ReadLandNodeXf(cell, landXf, minMax);
	w.put(landID); w.put(cx); w.put(cy);
	w.put(hasXf); w.bytes(landXf, 52); w.bytes(minMax, 8);
	for (int q = 0; q < 4; ++q) w.str16(tex[q]);
	for (int q = 0; q < 4; ++q)  // v2.2: grass types per quad
	{
		w.put(ngrass[q]);
		for (int k = 0; k < ngrass[q]; ++k)
		{
			GrassRec& gr = grass[q][k];
			w.str16(gr.model); w.put(gr.density); w.put(gr.minSlope); w.put(gr.maxSlope); w.put(gr.posRange); w.put(gr.heightRange);
		}
	}
	w.bytes(verts, sizeof(verts)); w.bytes(norms, sizeof(norms)); w.bytes(cols, sizeof(cols));
	landIDOut = landID;
	return true;
}

// ---------------------------------------------------------------------------------------------
// Animated child nodes (doors swinging, fans, activators): named node world transforms
// ---------------------------------------------------------------------------------------------
struct NodeXf { const char* name; float xf[13]; };

static bool HasControllerDeep(const void* obj, int depth)
{
	if (!obj || depth > 4) return false;
	if (rd<const void*>(obj, 0x0C) != nullptr) return true;
	if (dbg::IsA(obj, "NiGeometry"))
	{
		const void* mat = rd<const void*>(obj, 0xA4);
		if (mat && rd<const void*>(mat, 0x0C) != nullptr) return true;
		const void* sp = rd<const void*>(obj, 0xA8);
		if (sp && rd<const void*>(sp, 0x0C) != nullptr) return true;
		return false;
	}
	if (dbg::IsA(obj, "NiNode"))
	{
		const void* const* kids = rd<const void* const*>(obj, 0xA0);
		uint16_t cnt = rd<uint16_t>(obj, 0xA6);
		for (uint16_t i = 0; kids && i < cnt && i < 64; ++i)
			if (kids[i] && HasControllerDeep(kids[i], depth + 1)) return true;
	}
	return false;
}

static bool HasController(const void* root)
{
	__try { return HasControllerDeep(root, 0); }
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static void CollectNodesRaw(const void* obj, int depth, NodeXf* out, int* n, int cap)
{
	if (!obj || depth > 8 || *n >= cap) return;
	__try
	{
		const char* name = rd<const char*>(obj, 0x08);
		if (depth > 0 && name && *name)
		{
			out[*n].name = name;
			memcpy(out[*n].xf, ptr<float>(obj, off::AV_worldTransform), 52);
			++*n;
		}
		if (dbg::IsA(obj, "NiNode"))
		{
			const void* const* kids = rd<const void* const*>(obj, 0xA0);
			uint16_t cnt = rd<uint16_t>(obj, 0xA6);
			for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i]) CollectNodesRaw(kids[i], depth + 1, out, n, cap);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

// ---------------------------------------------------------------------------------------------
// Live texture swaps: geometry whose loaded texture differs from its NIF texture set
// (alternate texture sets on base forms/refs, script swaps, mods)
// ---------------------------------------------------------------------------------------------
struct TexSwap { const char* geom; const char* diffuse; const char* normal; const char* glow; };

static const char* LoadedTex(const void* shader, int slot)
{
	const void* const* pp = ptr<const void* const*>(shader, 0xAC)[slot];
	const void* tex = pp ? *pp : nullptr;
	const char* f = tex ? rd<const char*>(tex, 0x30) : nullptr;
	return (f && *f) ? f : nullptr;
}

// Reports the textures every geometry actually renders with. Alternate texture sets (signs,
// decals, posters) rewrite the in-memory texture set, so Godot compares against the NIF itself.
static bool HasSkinRaw(const void* obj, int depth)
{
	if (!obj || depth > 10) return false;
	__try
	{
		if (dbg::IsA(obj, "NiGeometry")) return rd<const void*>(obj, 0xBC) != nullptr;
		if (dbg::IsA(obj, "NiNode"))
		{
			const void* const* kids = rd<const void* const*>(obj, 0xA0);
			uint16_t cnt = rd<uint16_t>(obj, 0xA6);
			for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i] && HasSkinRaw(kids[i], depth + 1)) return true;
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return false;
}

static void CollectSwapsRaw(const void* obj, int depth, TexSwap* out, int* n, int cap)
{
	if (!obj || depth > 10 || *n >= cap) return;
	__try
	{
		if (dbg::IsA(obj, "NiGeometry"))
		{
			const void* sp = rd<const void*>(obj, 0xA8);
			if (!sp) return;
			const char* name = rd<const char*>(obj, 0x08);
			if (dbg::IsA(sp, "BSShaderPPLightingProperty"))
			{
				const void* ts = rd<const void*>(sp, 0xA4);
				const char* d = LoadedTex(sp, 0);
				const char* nn = LoadedTex(sp, 1);
				const char* g = LoadedTex(sp, 2);
				if (!d && ts) d = rd<const char*>(ts, 0x08);
				if (!nn && ts) nn = rd<const char*>(ts, 0x10);
				if (!g && ts) g = rd<const char*>(ts, 0x18);
				if (d) { out[*n] = { name, d, nn, g }; ++*n; }
			}
			else if (dbg::IsA(sp, "BSShaderNoLightingProperty"))
			{
				const void* src = rd<const void*>(sp, 0x60);
				const char* d = src ? rd<const char*>(src, 0x30) : nullptr;
				if (!d || !*d) d = rd<const char*>(sp, 0x64);
				if (d && *d) { out[*n] = { name, d, nullptr, nullptr }; ++*n; }
			}
			return;
		}
		if (dbg::IsA(obj, "NiNode"))
		{
			const void* const* kids = rd<const void* const*>(obj, 0xA0);
			uint16_t cnt = rd<uint16_t>(obj, 0xA6);
			for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i]) CollectSwapsRaw(kids[i], depth + 1, out, n, cap);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

// ---------------------------------------------------------------------------------------------
// Particles: the game simulates them; we mirror positions/colors (NiGeometryData of NiParticles)
// ---------------------------------------------------------------------------------------------
struct PSys { const void* geom; };

static void CollectPSysRaw(const void* obj, int depth, PSys* out, int* n, int cap)
{
	if (!obj || depth > 12 || *n >= cap) return;
	__try
	{
		if (dbg::IsA(obj, "NiParticles"))
		{
			if (!(rd<uint32_t>(obj, off::AV_flags) & off::AVFlag_Hidden)) { out[*n].geom = obj; ++*n; }
			return;
		}
		if (dbg::IsA(obj, "NiNode"))
		{
			if (rd<uint32_t>(obj, off::AV_flags) & off::AVFlag_Hidden) return;
			const void* const* kids = rd<const void* const*>(obj, 0xA0);
			uint16_t cnt = rd<uint16_t>(obj, 0xA6);
			for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i]) CollectPSysRaw(kids[i], depth + 1, out, n, cap);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

// 'Master Particle Systems' node under the shadow scene node (found once, re-checked if it moves)
static const void* MasterParticleSystems()
{
	static const void* s_mps = nullptr;
	__try
	{
		const void* ssn = *(const void**)off::ShadowSceneNode_Ptr;
		if (!ssn) return nullptr;
		if (s_mps && rd<const void*>(s_mps, 0x18) == ssn) return s_mps;
		s_mps = nullptr;
		const void* const* kids = rd<const void* const*>(ssn, 0xA0);
		uint16_t cnt = rd<uint16_t>(ssn, 0xA6);
		for (uint16_t i = 0; kids && i < cnt; ++i)
			if (kids[i] && dbg::IsA(kids[i], "BSParticleSystemManager")) { s_mps = kids[i]; _MESSAGE("master particle systems at %p", s_mps); break; }
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { s_mps = nullptr; }
	return s_mps;
}

// Writes one particle system: key, world xf, texture, additive flag, count, pos[3], rgba8, radius
static bool WritePSysRaw(std::vector<uint8_t>& b, const void* g)
{
	float xf[13]; uint16_t nv; const float* pos; const float* col; const float* radii = nullptr;
	const float* sizes = nullptr; const float* angles = nullptr; const uint8_t* texIdx = nullptr; const float* subRects = nullptr; uint8_t nSub = 0;
	char tex[260] = { 0 }; uint8_t additive = 0;
	__try
	{
		const void* gd = rd<const void*>(g, 0xB8);
		if (!gd) return false;
		nv = rd<uint16_t>(gd, 0x08);
		pos = rd<const float*>(gd, 0x20);
		col = rd<const float*>(gd, 0x28);
		if (!pos || !nv || nv > 2000) return false;
		// NiParticlesData layout from the game's own GetViewerStrings (FUN_00a97420, verified in REA):
		// radii @4C, active u16 @50, sizes @54, rotations @58, rotationAngles @5C, rotationAxes @60,
		// textureIndices u8* @64, subTextureOffsets NiRect<float>* @68, subTextureOffsetCount u8 @6C
		const float* r = rd<const float*>(gd, 0x4C);
		if (r && r[0] > 0.0001f && r[0] < 100000.f) radii = r;
		uint16_t act = rd<uint16_t>(gd, 0x50);
		if (act <= nv) nv = act;   // only live particles
		if (!nv) return false;
		sizes = rd<const float*>(gd, 0x54);
		angles = rd<const float*>(gd, 0x5C);
		texIdx = rd<const uint8_t*>(gd, 0x64);
		subRects = rd<const float*>(gd, 0x68);
		nSub = rd<uint8_t>(gd, 0x6C);
		if (!subRects || !texIdx) nSub = 0;
		if (nSub > 64) nSub = 64;
		memcpy(xf, ptr<float>(g, off::AV_worldTransform), 52);
		const void* sp = rd<const void*>(g, 0xA8);
		if (sp)
		{
			const char* t = nullptr;
			if (dbg::IsA(sp, "BSShaderNoLightingProperty"))
			{
				const void* src = rd<const void*>(sp, 0x60);
				t = src ? rd<const char*>(src, 0x30) : nullptr;
				if (!t || !*t) t = rd<const char*>(sp, 0x64);
			}
			else if (dbg::IsA(sp, "BSShaderPPLightingProperty"))
			{
				const void* ts = rd<const void*>(sp, 0xA4);
				t = ts ? rd<const char*>(ts, 0x08) : nullptr;
			}
			if (t) SafeStr(t, tex, sizeof(tex));
		}
		const void* ap = rd<const void*>(g, 0x9C);
		if (ap) { uint16_t af = rd<uint16_t>(ap, 0x18); additive = (af & 1) && ((af >> 5) & 0xF) == 0; }
		Writer w{ b };
		w.put((uint32_t)(uintptr_t)g); w.bytes(xf, 52); w.str16(tex); w.put(additive); w.put(nv);
		w.bytes(pos, nv * 12);
		for (uint16_t i = 0; i < nv; ++i)
		{
			uint8_t c[4] = { 255, 255, 255, 255 };
			if (col) for (int k = 0; k < 4; ++k) { float f = col[i * 4 + k]; c[k] = (uint8_t)(f <= 0 ? 0 : f >= 1 ? 255 : f * 255); }
			w.bytes(c, 4);
		}
		for (uint16_t i = 0; i < nv; ++i) { float rr = (radii ? radii[i] : 0.f) * (sizes ? sizes[i] : 1.f); w.put(rr); }
		for (uint16_t i = 0; i < nv; ++i) { float a = angles ? angles[i] : 0.f; w.put(a); }   // rotation angle (rad)
		// flipbook: sub-texture rectangles (left, right, top, bottom) and each particle's frame
		w.put(nSub);
		if (nSub) { w.bytes(subRects, nSub * 16); w.bytes(texIdx, nv); }
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// ---------------------------------------------------------------------------------------------
// Actors
// ---------------------------------------------------------------------------------------------
static void WriteActorDef(Writer& w, uint32_t refID, const actors::ActorScan& a)
{
	w.put(refID);
	w.put<uint16_t>((uint16_t)a.boneNames.size());
	for (auto& n : a.boneNames) w.str16(n.c_str());
	w.put<uint16_t>((uint16_t)a.skinned.size());
	for (auto& p : a.skinned)
	{
		w.str16(p.name.c_str()); w.str16(p.path.c_str());
		w.put<uint16_t>((uint16_t)p.tex.size());
		for (auto& t : p.tex) { w.str16(t.geom.c_str()); w.str16(t.diffuse.c_str()); w.str16(t.normal.c_str()); }
	}
	w.put<uint16_t>((uint16_t)a.rigid.size());
	for (auto& m : a.rigid)
	{
		w.str16(m.name.c_str()); w.str16(m.diffuse.c_str()); w.str16(m.normal.c_str());
		w.put<uint8_t>(m.alphaFlags);
		w.bytes(m.tint, 16);
		uint16_t nv = (uint16_t)(m.verts.size() / 3);
		w.put(nv); w.put<uint32_t>((uint32_t)m.tris.size());
		w.bytes(m.verts.data(), m.verts.size() * 4);
		w.put<uint8_t>(m.normals.size() == m.verts.size() ? 1 : 0);
		if (m.normals.size() == m.verts.size()) w.bytes(m.normals.data(), m.normals.size() * 4);
		w.bytes(m.uvs.data(), m.uvs.size() * 4);
		w.bytes(m.tris.data(), m.tris.size() * 2);
		w.put<uint8_t>(m.colors.empty() ? 0 : 1);
		if (!m.colors.empty()) w.bytes(m.colors.data(), m.colors.size());
		w.put<uint8_t>(m.skinBones.empty() ? 0 : 1);
		if (!m.skinBones.empty())
		{
			w.put<uint16_t>((uint16_t)m.skinBones.size());
			for (size_t b = 0; b < m.skinBones.size(); ++b)
			{
				w.str16(m.skinBones[b].c_str());
				w.bytes(&m.skinBinds[b * 13], 52);
				auto& wl = m.skinWeights[b];
				w.put<uint16_t>((uint16_t)wl.size());
				for (auto& pr : wl) { w.put(pr.first); w.put(pr.second); }
			}
		}
	}
}

// ---------------------------------------------------------------------------------------------
// Frame
// ---------------------------------------------------------------------------------------------
static const void* PersistentCellOf(const void* tes)
{
	__try
	{
		const void* ws = rd<const void*>(tes, off::TES_currentWrldspc);
		return ws ? rd<const void*>(ws, 0x34) : nullptr;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

// Current weather's cloud layers (TESWeather: layerTextures[4] @0x34 (TESTexture, path @+4), cloudSpeed[4] @0x64)
static bool ReadClouds(const void* tes, char (*tex)[260], uint8_t* speed, uint32_t* weatherID)
{
	__try
	{
		const void* sky = rd<const void*>(tes, off::TES_sky);
		const void* wth = sky ? rd<const void*>(sky, 0x10) : nullptr;
		if (!wth) return false;
		*weatherID = rd<uint32_t>(wth, off::Form_refID);
		for (int i = 0; i < 4; ++i)
		{
			SafeStr(rd<const char*>(wth, 0x34 + i * 0xC + 4), tex[i], 260);
			speed[i] = rd<uint8_t>(wth, 0x64 + i);
		}
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// HUD data for Godot's native HUD
struct HudData { float hp, hpMax, ap, apMax; uint8_t menuMode, pad[3]; char target[128]; };

static float AVRaw(const void* actor, int vidx, uint32_t code)
{
	__try
	{
		void* owner = (uint8_t*)actor + 0xA4;               // Actor::avOwner
		void** vt = *(void***)owner;
		typedef float(__thiscall* AV_t)(void*, uint32_t);
		return ((AV_t)vt[vidx])(owner, code);
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return 0.f; }
}

static bool g_menuMode = false;

static void ReadHud(HudData& h)
{
	memset(&h, 0, sizeof(h));
	const void* pc = *(const void**)0x11DEA3C;
	if (pc)
	{
		h.hp = AVRaw(pc, 3, 0x10); h.ap = AVRaw(pc, 3, 0x0C);          // GetActorValue: Health, ActionPoints
		h.hpMax = AVRaw(pc, 8, 0x10); h.apMax = AVRaw(pc, 8, 0x0C);    // GetPermanentActorValue
		if (h.hpMax < h.hp || h.hpMax <= 0) h.hpMax = AVRaw(pc, 1, 0x10);
		if (h.apMax < h.ap || h.apMax <= 0) h.apMax = AVRaw(pc, 1, 0x0C);
	}
	__try
	{
		const void* im = *(const void**)0x11D8A80;                    // InterfaceManager
		if (im)
		{
			h.menuMode = rd<uint32_t>(im, 0x0C) == 2 ? 1 : 0;
			const void* xref = rd<const void*>(im, 0xFC);              // crosshair reference
			const void* base = xref ? rd<const void*>(xref, off::Ref_baseForm) : nullptr;
			if (base)
			{
				const void* fn = DYNAMIC_CAST((TESForm*)base, TESForm, TESFullName);
				const char* nm = fn ? rd<const char*>(fn, 0x04) : nullptr;
				SafeStr(nm, h.target, sizeof(h.target));
			}
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	g_menuMode = h.menuMode != 0;
}

// SHADERS: what the game is rendering right now - per shader property class + shader type
// (BSShaderProperty::shaderType @1C, JIP), with a count and an example mesh name. Godot shows
// which of these have a Godot port and which are missing (F8 shader editor).
struct ShaderUse { uint32_t count = 0; char example[64] = {}; };
// guarded read: 1 = geometry (class/type/name filled), 2 = node (children filled), 0 = other/fault
static int ProbeSceneObj(const void* obj, const char** cls, uint32_t* type, const char** name, const void* const** kids, uint16_t* nkids)
{
	__try
	{
		if (dbg::IsA(obj, "NiGeometry"))
		{
			const void* sp = rd<const void*>(obj, 0xA8);
			if (!sp) return 0;
			*cls = dbg::RttiName(sp); *type = rd<uint32_t>(sp, 0x1C); *name = rd<const char*>(obj, 0x08);
			return 1;
		}
		if (dbg::IsA(obj, "NiNode")) { *kids = rd<const void* const*>(obj, 0xA0); *nkids = rd<uint16_t>(obj, 0xA6); return 2; }
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return 0;
}

static const void* KidAt(const void* const* kids, uint16_t i);
// First sighting of a runtime-generated effect class (bolt, beam, precipitation, effect-shader
// particles, volumetric fog, decals): log the raw shader property and geometry once, so the port
// can be built from real data (offsets found statically in REA: BoltShaderProperty fVars @128,
// "bolt data" ptr @70 (75 float4), segment buffer @60, colors @154/@164, shaderType @1C).
static void HexLine(const char* tag, const uint8_t* p, int n)
{
	char buf[16 * 3 + 1];
	for (int o = 0; o < n; o += 16)
	{
		int k = 0;
		for (int i = 0; i < 16 && o + i < n; ++i) k += sprintf_s(buf + k, sizeof(buf) - k, "%02X ", p[o + i]);
		_MESSAGE("%s +%03X: %s", tag, o, buf);
	}
}

static bool DumpGuarded(const void* geom, const void* sp)
{
	__try
	{
		HexLine("  prop", (const uint8_t*)sp, 0x1A0);
		const uint8_t* bolt = rd<const uint8_t*>(sp, 0x70);
		if (bolt) HexLine("  prop+70 data", bolt, 0x100);
		const uint8_t* seg = rd<const uint8_t*>(sp, 0x60);
		if (seg) HexLine("  prop+60 buf", seg, 0x80);
		const float* xf = ptr<float>(geom, off::AV_worldTransform);
		_MESSAGE("  geom world pos %.1f %.1f %.1f scale %.2f", xf[9], xf[10], xf[11], xf[12]);
		const uint8_t* gd = rd<const uint8_t*>(geom, 0xB8);
		if (gd) { _MESSAGE("  geomdata %s verts %u", dbg::RttiName(gd), rd<uint16_t>(gd, 0x08)); HexLine("  geomdata", gd, 0x60); }
		return true;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static void DumpEffectOnce(const void* geom, const char* cls)
{
	static std::map<std::string, int> s_done;
	if (!cls) return;
	static const char* kFx[] = { "BoltShaderProperty", "BeamShaderProperty", "PrecipitationShaderProperty",
		"ParticleShaderProperty", "VolumetricFogShaderProperty", "GeometryDecalShaderProperty" };
	bool fx = false;
	for (auto n : kFx) fx = fx || !strcmp(cls, n);
	if (!fx || s_done[cls]++ >= 2) return;   // two samples per class
	const void* sp = KidAt((const void* const*)((const uint8_t*)geom + 0xA8), 0);   // guarded read of geom+0xA8
	if (!sp) return;
	_MESSAGE("FX CAPTURE %s geom=%p prop=%p", cls, geom, sp);
	DumpGuarded(geom, sp);
}

static const void* KidAt(const void* const* kids, uint16_t i)
{
	__try { return kids[i]; } __except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

static void CollectShaderUse(const void* obj, int depth, std::map<std::string, ShaderUse>& out, int& budget)
{
	if (!obj || depth > 40 || --budget <= 0) return;
	const char* cls = nullptr; uint32_t type = 0; const char* name = nullptr; const void* const* kids = nullptr; uint16_t nk = 0;
	int k = ProbeSceneObj(obj, &cls, &type, &name, &kids, &nk);
	if (k == 1)
	{
		DumpEffectOnce(obj, cls);
		char key[96];
		sprintf_s(key, "%s:%u", cls ? cls : "?", type);
		ShaderUse& u = out[key];
		if (u.count++ == 0) SafeStr(name ? name : "", u.example, sizeof(u.example));
	}
	else if (k == 2)
		for (uint16_t i = 0; kids && i < nk; ++i) CollectShaderUse(KidAt(kids, i), depth + 1, out, budget);
}

static void WriteShaderUse(Writer& w)
{
	if (g_frameNo % 120 != 5) return;
	std::map<std::string, ShaderUse> use;
	int budget = 60000;
	const void* sg = *(const void* const*)0x11DEB7C;   // SceneGraph (static global)
	if (!sg) return;
	CollectShaderUse(sg, 0, use, budget);
	size_t c = w.beginChunk(CH_SHADERS);
	w.put<uint32_t>((uint32_t)use.size());
	for (auto& kv : use) { w.str16(kv.first.c_str()); w.put(kv.second.count); w.str16(kv.second.example); }
	w.endChunk(c);
}

static void WriteTiles(Writer& w)
{
	// TILES: the game's whole UI (HUD + all menus) as a draw list, when it changes
	{
		std::vector<tiles::Item> items;
		float rootW = 1280, rootH = 720; uint32_t uiFlags = 0;
		tiles::Collect(items, &rootW, &rootH, &uiFlags);
		uint32_t h = 2166136261u;
		auto mix = [&](const void* p, size_t n) { const uint8_t* b = (const uint8_t*)p; for (size_t i = 0; i < n; ++i) { h ^= b[i]; h *= 16777619u; } };
		mix(&uiFlags, 4);
		for (auto& it : items) { mix(&it.kind, 4); mix(&it.x, 28); mix(&it.r, 4); mix(&it.zoom, 32); mix(it.text.data(), it.text.size()); }
		if (h != g_tilesHash)
		{
			g_tilesHash = h;
			size_t c = w.beginChunk(CH_TILES);
			w.put<uint32_t>((uint32_t)items.size()); w.put(rootW); w.put(rootH); w.put(uiFlags);
			for (auto& it : items)
			{
				w.put(it.kind); w.put(it.font); w.put(it.justify); w.put(it.syscol);
				w.put(it.x); w.put(it.y); w.put(it.w); w.put(it.h); w.put(it.alpha); w.put(it.depth); w.put(it.wrap);
				w.put(it.r); w.put(it.g); w.put(it.b); w.put(it.a);
				w.put(it.zoom); w.put(it.tile); w.put(it.cropx); w.put(it.cropy); w.bytes(it.clip, 16);   // v3: crop/zoom/tile/clip
				w.str16(it.text.c_str());
			}
			w.endChunk(c);
		}
	}
}

// Biped slots (JIP BipedAnim: slotData[20] @2C, 0x10 each: item, modelTexture* (path @+4),
// object (attached NiNode), hasSkinnedGeom). Skinned parts are bound by bone names; rigid ones
// (weapons, hats) are attached to the node the game parented them to ("attach:<node>").
// Their CPU vertex data is freed after GPU upload, so both are loaded from the model file.
struct FPSlot { char path[260]; char name[96]; };
static int ReadBipedSlots(const uint8_t* ba, FPSlot* slots, bool wantSkinned, bool wantRigid)
{
	int n = 0;
	__try
	{
		if (!ba) return 0;
		for (int i = 0; i < 20; ++i)
		{
			const uint8_t* d = ba + 0x2C + i * 0x10;
			const void* mt = *(const void* const*)(d + 4);
			const uint8_t* obj = *(const uint8_t* const*)(d + 8);
			bool skinned = d[0xC] != 0;
			if (!mt || (skinned ? !wantSkinned : !wantRigid)) continue;
			if (!skinned && !obj) continue;
			const char* p = *(const char* const*)((const uint8_t*)mt + 4);
			if (!p || !*p) continue;
			bool dup = false;
			for (int k = 0; k < n; ++k) dup = dup || !_stricmp(slots[k].path, p);
			if (dup) continue;
			SafeStr(p, slots[n].path, sizeof(slots[n].path));
			if (skinned) sprintf_s(slots[n].name, "slot %d", i);
			else
			{
				const uint8_t* par = *(const uint8_t* const*)(obj + 0x18);
				const char* pn = par ? *(const char* const*)(par + 0x08) : nullptr;
				char pnb[80]; SafeStr(pn, pnb, sizeof(pnb));
				if (!pnb[0]) continue;
				sprintf_s(slots[n].name, "attach:%s", pnb);
			}
			++n;
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return n;
}

static int AddBipedParts(const uint8_t* ba, actors::ActorScan& s, bool skinned, bool rigid)
{
	FPSlot slots[20];
	int n = ReadBipedSlots(ba, slots, skinned, rigid);
	for (int k = 0; k < n; ++k) s.skinned.push_back({ slots[k].name, slots[k].path, {} });
	return n;
}

static int FirstPersonParts(const void* pc, actors::ActorScan& s)
{
	return AddBipedParts(rd<const uint8_t*>(pc, 0x68C), s, true, true);
}

static bool FindLiveShaderEmittance(const void* obj, int depth, float rgb[3])
{
	if (!obj || depth > 6) return false;
	if (dbg::IsA(obj, "NiGeometry"))
	{
		const uint8_t* sp = rd<const uint8_t*>(obj, 0xA8);
		if (sp && dbg::IsA(sp, "BSShaderPPLightingProperty"))
		{
			uint32_t sf1 = *(const uint32_t*)(sp + 0x20);
			if (sf1 & 0x20000000u)   // kFlag1_External_Emittance: inline NiColorAlpha emmisiveColor @+0x0F0 (JIP netimmerse.h:1374)
			{
				const float* ec = (const float*)(sp + 0x0F0);
				if (ec[0] >= 0.f && ec[0] <= 16.f && ec[1] >= 0.f && ec[1] <= 16.f && ec[2] >= 0.f && ec[2] <= 16.f)
				{
					rgb[0] = ec[0]; rgb[1] = ec[1]; rgb[2] = ec[2];
					return true;
				}
			}
		}
		return false;
	}
	if (dbg::IsA(obj, "NiNode"))
	{
		const void* const* kids = rd<const void* const*>(obj, 0xA0);
		uint16_t cnt = rd<uint16_t>(obj, 0xA6);
		for (uint16_t i = 0; kids && i < cnt && i < 64; ++i)
			if (kids[i] && FindLiveShaderEmittance(kids[i], depth + 1, rgb)) return true;
	}
	return false;
}

// Emittance source of a reference (XEMI -> ExtraEmittanceSource 0x67, form @0C). Neon signs and
// exterior windows use either a TESObjectLIGH (0x1E) or a day/night TESRegion (0x37, live RGB @+0x2C).
static bool EmittanceColor(const void* ref, const void* root, float rgb[3])
{
	__try
	{
		const uint8_t* xd = rd<const uint8_t*>(ref, 0x44 + 4);   // ExtraDataList::m_data
		for (int guard = 0; xd && guard < 64; ++guard)
		{
			if (xd[4] == 0x67)
			{
				const uint8_t* src = *(const uint8_t* const*)(xd + 0x0C);
				if (!src) return false;
				if (root && FindLiveShaderEmittance(root, 0, rgb)) return true;
				if (src[4] == 0x37)   // TESRegion: live computed emittance NiColor @0x2C (GameForms.h)
				{
					const float* rc = (const float*)(src + 0x2C);
					rgb[0] = rc[0]; rgb[1] = rc[1]; rgb[2] = rc[2];
					return true;
				}
				if (src[4] == 0x1E)   // TESObjectLIGH: RGB @0xA4
				{
					rgb[0] = src[0xA4] / 255.f; rgb[1] = src[0xA5] / 255.f; rgb[2] = src[0xA6] / 255.f;
					return true;
				}
				return false;
			}
			xd = *(const uint8_t* const*)(xd + 8);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return false;
}

// Animated objects (NiControllerManager etc.): the game animates visibility (NiVisController),
// material alpha/emissive (NiAlphaController, NiMaterialColorController) and textures
// (NiFlipController). Mirror the result per geometry. NiGeometry: material @A4 (emissive @28,
// alpha @3C, emitMult @40), shader @A8 (srcTexture @60 -> path @30) - JIP.
struct GeomState { const char* name; uint8_t culled; float alpha, emissive[3], emitMult; const char* tex; uint32_t sf1; };   // sf1: live shader flags (0x200000 = emits itself)

static void CollectGeomStateRaw(const void* obj, int depth, bool culled, GeomState* out, int* n, int cap)
{
	if (!obj || depth > 16 || *n >= cap) return;
	__try
	{
		bool c = culled || (rd<uint32_t>(obj, off::AV_flags) & 1);
		// nodes switched off by scaling them to 0 (e.g. the inactive Pip-Boy STATS/ITEMS/DATA lamps)
		if (rd<float>(obj, off::AV_worldTransform + 48) < 0.001f || rd<float>(obj, 0x64) < 0.001f) c = true;
		if (dbg::IsA(obj, "NiGeometry"))
		{
			GeomState& g = out[*n];
			g.name = rd<const char*>(obj, 0x08); g.culled = c ? 1 : 0;
			g.alpha = 1.f; g.emissive[0] = g.emissive[1] = g.emissive[2] = 0.f; g.emitMult = 1.f; g.tex = nullptr; g.sf1 = 0;
			const uint8_t* mat = rd<const uint8_t*>(obj, 0xA4);
			if (mat)
			{
				memcpy(g.emissive, mat + 0x28, 12);
				g.alpha = *(const float*)(mat + 0x3C);
				g.emitMult = *(const float*)(mat + 0x40);
			}
			const uint8_t* sp = rd<const uint8_t*>(obj, 0xA8);
			if (sp) g.sf1 = *(const uint32_t*)(sp + 0x20);
			if (sp && dbg::IsA(sp, "BSShaderNoLightingProperty"))
			{
				const uint8_t* src = *(const uint8_t* const*)(sp + 0x60);
				if (src) g.tex = *(const char* const*)(src + 0x30);
			}
			++*n;
			return;
		}
		if (dbg::IsA(obj, "NiNode"))
		{
			const void* const* kids = rd<const void* const*>(obj, 0xA0);
			uint16_t cnt = rd<uint16_t>(obj, 0xA6);
			for (uint16_t i = 0; kids && i < cnt; ++i) if (kids[i]) CollectGeomStateRaw(kids[i], depth + 1, c, out, n, cap);
		}
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
}

static void PollHotkeysAndEvents(Writer& w)
{
	HWND gw = GameWindow();
	// F6: issue report
	static bool s_f6Prev = false;
	bool down = gw && GetForegroundWindow() == gw && (GetAsyncKeyState(VK_F6) & 0x8000);
	if (down && !s_f6Prev)
	{
		size_t c = w.beginChunk(CH_EVENT);
		w.put<uint32_t>(1); // 1 = report issue
		w.endChunk(c);
		g_dumpScene = true;
		_MESSAGE("F6: issue report requested");
		FILE* uf = nullptr;
		if (fopen_s(&uf, "GodotBridge_ui.txt", "w") == 0 && uf)
		{
			int nt = 0;
			fprintf(uf, "== UI at F6 (visible tiles, UI units)\n");
			tiles::DumpTiles(uf, tiles::MenuRoot(), 0, 0, 0, nt);
			tiles::DumpMenus(uf);
			fclose(uf);
		}
		{
			auto fpIt = g_actors.find(0xFF000014);
			if (fpIt != g_actors.end()) DumpFPBones(fpIt->second.root, fpIt->second.bones.data(), fpIt->second.bones.size());
		}
	}
	s_f6Prev = down;
	// F11: comparison screenshots (Godot's frame + the game's own renderer, same moment)
	static bool s_f11Prev = false;
	bool down11 = gw && GetForegroundWindow() == gw && (GetAsyncKeyState(VK_F11) & 0x8000);
	if (down11 && !s_f11Prev && g_shotFrames == 0 && !g_shotSaved)
	{
		g_shotFrames = 24;   // ~0.4 s at 60 Hz so BSFadeNodes, portals, grass & LOD fully fade in before capture
		_MESSAGE("F11: comparison screenshot requested");
	}
	s_f11Prev = down11;
	if (g_shotSaved)
	{
		g_shotSaved = false;
		size_t c = w.beginChunk(CH_EVENT);
		w.put<uint32_t>(5); // 5 = comparison screenshot (path of the game's frame)
		w.str16(g_shotPath);
		w.endChunk(c);
	}
	// F8: open Godot's live shader editor (before/after window)
	static bool s_f8Prev = false;
	bool down8 = gw && GetForegroundWindow() == gw && (GetAsyncKeyState(VK_F8) & 0x8000);
	if (down8 && !s_f8Prev)
	{
		size_t c = w.beginChunk(CH_EVENT);
		w.put<uint32_t>(3); // 3 = shader editor
		w.endChunk(c);
		_MESSAGE("F8: shader editor requested");
	}
	s_f8Prev = down8;
	// F10: open/close Godot's Graphics Options menu
	static bool s_f10Prev = false;
	bool down10 = gw && GetForegroundWindow() == gw && (GetAsyncKeyState(VK_F10) & 0x8000);
	if (down10 && !s_f10Prev)
	{
		size_t c = w.beginChunk(CH_EVENT);
		w.put<uint32_t>(6); // 6 = graphics options menu
		w.endChunk(c);
		_MESSAGE("F10: graphics options requested");
	}
	s_f10Prev = down10;
	// F3: cycle Godot's performance / 1%-low HUD
	static bool s_f3Prev = false;
	bool down3 = gw && GetForegroundWindow() == gw && (GetAsyncKeyState(VK_F3) & 0x8000);
	if (down3 && !s_f3Prev)
	{
		size_t c = w.beginChunk(CH_EVENT);
		w.put<uint32_t>(7); // 7 = cycle perf HUD
		w.endChunk(c);
	}
	s_f3Prev = down3;
	if (!g_savedGame.empty())
	{
		size_t c = w.beginChunk(CH_EVENT);
		w.put<uint32_t>(4); // 4 = game saved (path)
		w.str16(g_savedGame.c_str());
		w.endChunk(c);
		g_savedGame.clear();
	}
}

static void BuildAndQueueFrame()
{
	const void* tes = *(const void**)off::TES_Singleton;
	if (!tes) return;
	++g_frameNo;

	std::vector<const void*> cells;
	const void* interior = rd<const void*>(tes, off::TES_currentInterior);
	uint32_t cellID = 0, wsID = 0;
	if (interior)
	{
		cellID = rd<uint32_t>(interior, off::Form_refID);
		cells.push_back(interior);
	}
	else
	{
		const void* ws = rd<const void*>(tes, off::TES_currentWrldspc);
		if (ws) wsID = rd<uint32_t>(ws, off::Form_refID);
		const void* grid = rd<const void*>(tes, off::TES_gridCellArray);
		if (grid)
		{
			uint32_t gs = rd<uint32_t>(grid, off::Grid_gridSize);
			const void* const* gc = rd<const void* const*>(grid, off::Grid_gridCells);
			if (gc && gs > 0 && gs < 64)
				for (uint32_t i = 0; i < gs * gs; ++i) if (gc[i]) cells.push_back(gc[i]);
		}
	}

	std::vector<RefSnapshot> refs;
	refs.reserve(8192);
	for (auto c : cells) CollectCellRefs(c, refs);
	// Exterior persistent references (named NPCs, quest objects) live in the worldspace's
	// persistent cell (TESWorldSpace+0x34), not in the loaded grid cells.
	if (!interior)
	{
		const void* pcell = PersistentCellOf(tes);
		if (pcell) CollectCellRefs(pcell, refs, true);
	}

	std::vector<uint8_t>& b = g_out;
	b.clear(); g_outPos = 0;
	Writer w{ b };
	w.put(kMagic); w.put(kProtoVersion);
	size_t lenAt = w.pos(); w.put<uint32_t>(0);
	size_t start = w.pos();

	// FRAME
	{
		size_t c = w.beginChunk(CH_FRAME);
		w.put(g_frameNo); w.put<uint8_t>(interior ? 1 : 0); w.put<uint8_t>(0); w.put<uint16_t>(0);
		w.put(cellID); w.put(wsID);
		w.endChunk(c);
	}
	// CAMERA
	{
		float cam[13]{}, fr[6]{}, fov = 0;
		if (ReadCamera(cam, fr, fov))
		{
			size_t c = w.beginChunk(CH_CAMERA);
			w.bytes(cam, sizeof(cam)); w.bytes(fr, sizeof(fr)); w.put(fov);
			w.endChunk(c);
		}
	}
	// EVENT: F6 / F8 / F11 / save notifications (polled before g_dumpScene so F6 writes scene dump immediately)
	PollHotkeysAndEvents(w);

	if (g_dumpScene)
	{
		g_dumpScene = false;
		float cam[13]{}, fr[6]{}, fov = 0; ReadCamera(cam, fr, fov);
		FILE* f = nullptr;
		if (fopen_s(&f, "GodotBridge_scene.txt", "w") == 0 && f)
		{
			fprintf(f, "scene dump  frame %u  camera (%.0f %.0f %.0f)  cell %08X  worldspace %08X  refs %u\n\n== LIGHTS\n",
				g_frameNo, cam[9], cam[10], cam[11], cellID, wsID, (unsigned)refs.size());
			scenedump::Lights(f);
			{
				fprintf(f, "\n== UI (visible tiles, UI units)\n");
				int nt = 0;
				tiles::DumpTiles(f, tiles::MenuRoot(), 0, 0, 0, nt);
			}
			fprintf(f, "\n== REFERENCES within 1500 units (nearest first)\n");
			std::vector<std::pair<float, const RefSnapshot*>> nearRefs;
			for (auto& r : refs)
			{
				float dx = r.xf[9] - cam[9], dy = r.xf[10] - cam[10], dz = r.xf[11] - cam[11];
				float d2 = dx * dx + dy * dy + dz * dz;
				if (d2 < 1500.f * 1500.f) nearRefs.push_back({ d2, &r });
			}
			std::sort(nearRefs.begin(), nearRefs.end(), [](auto& a, auto& b) { return a.first < b.first; });
			int lines = 0, nref = 0;
			for (auto& pr : nearRefs)
			{
				const RefSnapshot& r = *pr.second;
				if (++nref > 120 || lines > 20000) break;
				fprintf(f, "\nREF %08X base %08X type %u dist %.0f flags %X model %s\n", r.refID, r.baseID, r.formType, sqrtf(pr.first), r.flags, scenedump::S(r.modelPath));
				int l = 0;
				scenedump::Node(f, r.root, 1, l);
				lines += l;
			}
			{
				fprintf(f, "\n== NODES OUTSIDE REFERENCES (temporary effects, impacts, decals...)\n");
				std::unordered_set<const void*> roots;
				for (auto& r : refs) if (r.root) roots.insert(r.root);
				int ul = 0;
				const void* ssn = *(const void**)off::ShadowSceneNode_Ptr;
				if (ssn) scenedump::Unowned(f, ssn, 0, roots, cam + 9, ul);
			}
			fclose(f);
			_MESSAGE("scene dump written (%d refs)", nref);
		}
	}
	// WINDOW (client area in screen coordinates)
	{
		HWND h = GameWindow();
		RECT rc{}; POINT tl{ 0, 0 };
		if (h && GetClientRect(h, &rc) && ClientToScreen(h, &tl))
		{
			size_t c = w.beginChunk(CH_WINDOW);
			w.put<int32_t>(tl.x); w.put<int32_t>(tl.y); w.put<int32_t>(rc.right - rc.left); w.put<int32_t>(rc.bottom - rc.top);
			w.put<uint8_t>(GetForegroundWindow() == h ? 1 : 0); w.put<uint8_t>(g_hide3D ? 1 : 0); w.put<uint8_t>(g_layered ? 1 : 0); w.put<uint8_t>(0);
			w.endChunk(c);
		}
	}
	if (g_hide3D) ApplyHide3D(g_shotFrames == 0); // Godot draws everything, menus included (CH_TILES); F11: the game's own frame for a moment
	// SUN
	{
		float sun[10];
		if (ReadSun(tes, sun)) { size_t c = w.beginChunk(CH_SUN); w.bytes(sun, sizeof(sun)); w.endChunk(c); }
	}
	WriteTiles(w);
	WriteShaderUse(w);
	// HUD (every frame, small)
	{
		HudData hd; ReadHud(hd);
		size_t c = w.beginChunk(CH_HUD);
		w.bytes(&hd, offsetof(HudData, target)); w.str16(hd.target);
		w.endChunk(c);
	}
	// SKY: cloud layers of the current weather, when it changes
	{
		char tex[4][260]; uint8_t speed[4]; uint32_t wid = 0;
		if (ReadClouds(tes, tex, speed, &wid) && wid != g_sentWeather)
		{
			g_sentWeather = wid;
			size_t c = w.beginChunk(CH_SKY);
			w.put(wid);
			for (int i = 0; i < 4; ++i) { w.str16(tex[i]); w.put(speed[i]); }
			w.endChunk(c);
		}
	}
	// ENV
	{
		EnvData e; ReadEnv(tes, interior, e);
		size_t c = w.beginChunk(CH_ENV); w.bytes(&e, sizeof(e)); w.endChunk(c);
	}
	// DEFS
	{
		size_t c = w.beginChunk(CH_DEFS);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		for (auto& r : refs)
		{
			if (r.modelPath == kKnown) continue;
			const char* path = r.modelPath ? r.modelPath : "";
			uint32_t h = Fnv1a(path);
			auto it = g_sentDefs.find(r.refID);
			if (it != g_sentDefs.end() && it->second.baseID == r.baseID && it->second.pathHash == h) continue;
			g_sentDefs[r.refID] = { r.baseID, h };
			g_sentXf.erase(r.refID); // force a transform for (re)defined refs
			g_nodeHash.erase(r.refID);
			g_stateHash.erase(r.refID);
			g_emitHash.erase(r.refID);
			g_texSent.erase(r.refID);
			g_skinnedStatic.erase(r.refID);
			g_psysRefs.erase(r.refID);
			uint16_t len = (uint16_t)strnlen(path, 1024);
			w.put(r.refID); w.put(r.baseID); w.put(r.formType); w.put(len); w.bytes(path, len);
			++n;
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// XFORMS (changed only) + REMOVED
	{
		size_t c = w.beginChunk(CH_XFORMS);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		for (auto& r : refs)
		{
			XfState& st = g_sentXf[r.refID];
			bool fresh = st.seenFrame == 0;
			st.seenFrame = g_frameNo;
			if (!fresh && st.flags == r.flags && memcmp(st.xf, r.xf, sizeof(r.xf)) == 0) continue;
			memcpy(st.xf, r.xf, sizeof(r.xf)); st.flags = r.flags;
			w.put(r.refID); w.bytes(r.xf, sizeof(r.xf)); w.put(r.flags);
			++n;
		}
		w.patch(nAt, n);
		w.endChunk(c);

		c = w.beginChunk(CH_REMOVED);
		nAt = w.pos(); w.put<uint32_t>(0);
		n = 0;
		for (auto it = g_sentXf.begin(); it != g_sentXf.end();)
		{
			if (it->second.seenFrame != g_frameNo)
			{
				w.put(it->first); ++n;
				g_sentDefs.erase(it->first);
				g_nodeHash.erase(it->first);
				g_stateHash.erase(it->first);
				g_emitHash.erase(it->first);
				g_texSent.erase(it->first);
				g_skinnedStatic.erase(it->first);
				g_psysRefs.erase(it->first);
				it = g_sentXf.erase(it);
			}
			else ++it;
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// REF_TEX: live texture swaps, once per ref when its 3D is loaded
	{
		size_t c = w.beginChunk(CH_REF_TEX);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		static TexSwap swaps[64];
		char a[260], b2[260], c2[260], d2[260];
		for (auto& r : refs)
		{
			if (!r.root || r.formType == 0x2A || r.formType == 0x2B || g_texSent.count(r.refID)) continue;
			g_texSent.insert(r.refID);
			if (HasSkinRaw(r.root, 0)) g_skinnedStatic.insert(r.refID);
			{ PSys tmp[4]; int np0 = 0; CollectPSysRaw(r.root, 0, tmp, &np0, 4); if (np0) g_psysRefs.insert(r.refID); }
			int cnt = 0;
			CollectSwapsRaw(r.root, 0, swaps, &cnt, 64);
			if (!cnt) continue;
			w.put(r.refID); w.put<uint16_t>((uint16_t)cnt);
			for (int i = 0; i < cnt; ++i)
			{
				SafeStr(swaps[i].geom, a, sizeof(a)); SafeStr(swaps[i].diffuse, b2, sizeof(b2));
				SafeStr(swaps[i].normal, c2, sizeof(c2)); SafeStr(swaps[i].glow, d2, sizeof(d2));
				w.str16(a); w.str16(b2); w.str16(c2); w.str16(d2);
			}
			++n;
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// NODE_XFORMS: child-node transforms of animated refs, when they change
	{
		size_t c = w.beginChunk(CH_NODE_XFORMS);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		static NodeXf nodes[96];
		for (auto& r : refs)
		{
			if (!r.root || r.formType == 0x2A || r.formType == 0x2B) continue;
			if (r.formType != 0x1C && !HasController(r.root)) continue; // 0x1C = DOOR
			int cnt = 0;
			CollectNodesRaw(r.root, 0, nodes, &cnt, 96);
			if (!cnt) continue;
			uint32_t h = 2166136261u;
			for (int i = 0; i < cnt; ++i) { const uint8_t* b8 = (const uint8_t*)nodes[i].xf; for (int k = 0; k < 52; ++k) { h ^= b8[k]; h *= 16777619u; } }
			auto it = g_nodeHash.find(r.refID);
			if (it != g_nodeHash.end() && it->second == h) continue;
			g_nodeHash[r.refID] = h;
			w.put(r.refID); w.put<uint16_t>((uint16_t)cnt);
			char nm[128];
			for (int i = 0; i < cnt; ++i) { SafeStr(nodes[i].name, nm, sizeof(nm)); w.str16(nm); w.bytes(nodes[i].xf, 52); }
			++n;
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// GEOM_STATE: per-geometry visibility / material alpha+emissive / live texture of animated refs
	{
		size_t c = w.beginChunk(CH_GEOM_STATE);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		static GeomState gs[128];
		char nm[128], tx[260];
		// actors too: the game culls dismemberment caps, PipBoyOn/Off variants, hat/no-hat hair...
		// on the live skeleton; Godot loads those parts from the model files and must mirror it
		auto emitState = [&](uint32_t id, const void* root)
		{
			int cnt = 0;
			CollectGeomStateRaw(root, 0, false, gs, &cnt, 128);
			if (!cnt) return;
			uint32_t h = 2166136261u;
			auto mixb = [&](const void* p, size_t len) { const uint8_t* b8 = (const uint8_t*)p; for (size_t k = 0; k < len; ++k) { h ^= b8[k]; h *= 16777619u; } };
			for (int i = 0; i < cnt; ++i) { mixb(&gs[i].culled, 1); mixb(&gs[i].alpha, 4); mixb(gs[i].emissive, 12); mixb(&gs[i].emitMult, 4); mixb(&gs[i].tex, 4); mixb(&gs[i].sf1, 4); }
			auto it = g_stateHash.find(id);
			if (it != g_stateHash.end() && it->second == h) return;
			g_stateHash[id] = h;
			w.put(id); w.put<uint16_t>((uint16_t)cnt);
			for (int i = 0; i < cnt; ++i)
			{
				SafeStr(gs[i].name, nm, sizeof(nm)); w.str16(nm);
				w.put(gs[i].culled); w.put(gs[i].alpha); w.bytes(gs[i].emissive, 12); w.put(gs[i].emitMult); w.put(gs[i].sf1);
				SafeStr(gs[i].tex, tx, sizeof(tx)); w.str16(tx);
			}
			++n;
		};
		for (auto& r : refs)
		{
			if (!r.root) continue;
			bool actor = r.formType == 0x2A || r.formType == 0x2B;
			if (!actor && !HasController(r.root) && !g_skinnedStatic.count(r.refID)) continue;
			emitState(r.refID, r.root);
		}
		{
			const uint8_t* pc = *(const uint8_t* const*)0x11DEA3C;
			const void* fpRoot = pc ? rd<const void*>(pc, 0x694) : nullptr;
			if (fpRoot) emitState(0xFF000014, fpRoot);   // first-person body
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// EMIT: per-reference emittance colors (hashed so day/night region & shader emittance updates live)
	{
		size_t c = w.beginChunk(CH_EMIT);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		for (auto& r : refs)
		{
			if (!r.ref || n >= 256) continue;
			float rgb[3];
			if (!EmittanceColor(r.ref, r.root, rgb))
			{
				if (!g_emitHash.count(r.refID)) g_emitHash[r.refID] = 0u;
				continue;
			}
			uint32_t q0 = (uint32_t)(std::clamp(rgb[0], 0.f, 4.f) * 255.f + 0.5f);
			uint32_t q1 = (uint32_t)(std::clamp(rgb[1], 0.f, 4.f) * 255.f + 0.5f);
			uint32_t q2 = (uint32_t)(std::clamp(rgb[2], 0.f, 4.f) * 255.f + 0.5f);
			uint32_t eh = 0x80000000u | (q0 << 16) | (q1 << 8) | q2;
			auto it = g_emitHash.find(r.refID);
			if (it != g_emitHash.end() && it->second == eh) continue;
			g_emitHash[r.refID] = eh;
			w.put(r.refID); w.bytes(rgb, 12); ++n;
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// ACTORS: definitions when an actor's part set changes, poses (bones + rigid parts) every frame
	{
		float cam[13]{}, fr[6]{}, fov = 0;
		bool hasCam = ReadCamera(cam, fr, fov);
		size_t c = w.beginChunk(CH_ACTOR_DEF);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t nDef = 0;
		std::vector<uint32_t> posed;
		for (auto& r : refs)
		{
			bool skinnedStatic = g_skinnedStatic.count(r.refID) != 0;
			if ((r.formType != 0x2A && r.formType != 0x2B && !skinnedStatic) || !r.root || (r.flags & 1)) continue;  // player included: hidden in 1st person, shown in 3rd
			if (hasCam)
			{
				float dx = r.xf[9] - cam[9], dy = r.xf[10] - cam[10], dz = r.xf[11] - cam[11];
				if (dx * dx + dy * dy + dz * dz > kActorRange * kActorRange) continue;
			}
			actors::ActorScan quick;
			if (!actors::ScanGuarded(r.ref, r.root, &quick, false)) continue;
			ActorState& st = g_actors[r.refID];
			st.seenFrame = g_frameNo;
			if (st.signature != quick.signature || st.root != r.root)
			{
				actors::ActorScan full;
				if (!actors::ScanGuarded(r.ref, r.root, &full, true)) continue;
				if (r.formType == 0x2B && full.skinned.empty()) actors::AddCreatureParts(r.ref, full);
				if (r.formType == 0x2A) AddBipedParts(rd<const uint8_t*>(r.ref, 0x1B4), full, false, true);   // weapons etc.
				if (skinnedStatic)
				{
					// the static model itself is the skinned part; its rigid pieces stay on the static ref
					full.rigid.clear(); full.skinned.clear();
					const char* mp = ModelPathOf((TESForm*)rd<void*>(r.ref, off::Ref_baseForm));
					if (mp) full.skinned.push_back({ "static", mp, {} });
				}
				WriteActorDef(w, r.refID, full);
				++nDef;
				st.signature = full.signature; st.root = r.root;
				st.bones = full.bones;
				st.rigid.clear();
				for (auto& m : full.rigid) st.rigid.push_back(m.geom);
			}
			posed.push_back(r.refID);
		}
		// FIRST PERSON: the player's 1st-person scene (arms, weapon, Pip-Boy) as pseudo-actor 0xFF000014
		// (PlayerCharacter::node1stPerson @694, is3rdPerson @64A - JIP)
		{
			const uint32_t kFP = 0xFF000014;
			const void* pc = *(const void* const*)0x11DEA3C;
			const void* fp = pc ? rd<const void*>(pc, 0x694) : nullptr;
			bool third = pc && rd<uint8_t>(pc, 0x64A);
			static uint32_t s_fpLog = 0;
			if ((++s_fpLog % 300) == 1)
			{
				float cam[13]{}, fr[6]{}, fov = 0; ReadCamera(cam, fr, fov);
				float fxf[13]{}; if (fp) actors::ReadXf(fp, fxf);
				actors::ActorScan d; d.raw = true;
				bool ok = fp && actors::ScanGuarded(pc, fp, &d, false);
				_MESSAGE("FP: pc=%p node=%p third=%d scan=%d geoms=%u bones=%u nodePos=(%.0f %.0f %.0f) cam=(%.0f %.0f %.0f)",
					pc, fp, (int)third, (int)ok, (unsigned)d.rigid.size(), (unsigned)d.bones.size(), fxf[9], fxf[10], fxf[11], cam[9], cam[10], cam[11]);
			}
			if (fp && !third)
			{
				actors::ActorScan quick; quick.raw = true;
				if (actors::ScanGuarded(pc, fp, &quick, false))
				{
					ActorState& st = g_actors[kFP];
					st.seenFrame = g_frameNo;
					if (st.signature != quick.signature || st.root != fp)
					{
						actors::ActorScan full; full.raw = true;
						if (actors::ScanGuarded(pc, fp, &full, true))
						{
							// skinned 1st-person parts have no CPU vertices any more (freed after GPU
							// upload): send them as model paths from the 1st-person biped
							// (PlayerCharacter::bipedAnims1stPerson @68C, slotData[20] @2C, 0x10 each:
							// item, modelTexture* (path @+4), object, hasSkinnedGeom - JIP BipedAnim)
							int added = FirstPersonParts(pc, full);
							_MESSAGE("FP def: bones %u, raw meshes %u, model parts %d", (unsigned)full.bones.size(), (unsigned)full.rigid.size(), added);
							WriteActorDef(w, kFP, full);
							++nDef;
							st.signature = full.signature; st.root = fp;
							st.bones = full.bones;
							st.rigid.clear();
							for (auto& m : full.rigid) st.rigid.push_back(m.geom);
						}
					}
					posed.push_back(kFP);
				}
			}
		}
		w.patch(nAt, nDef);
		w.endChunk(c);

		c = w.beginChunk(CH_ACTOR_POSE);
		w.put<uint32_t>((uint32_t)posed.size());
		float xf[13];
		for (uint32_t id : posed)
		{
			ActorState& st = g_actors[id];
			w.put(id);
			w.put<uint16_t>((uint16_t)st.bones.size());
			float maxd = 0.f;
			for (auto b : st.bones)
			{
				if (!st.root || !actors::ReadXfFromRoot(b, st.root, xf)) actors::ReadXf(b, xf);
				else if (id == 0xFF000014 && g_frameNo % 300 == 0)
				{
					float e[13]; actors::ReadXf(b, e);
					float dx = e[9] - xf[9], dy = e[10] - xf[10], dz = e[11] - xf[11];
					maxd = (std::max)(maxd, sqrtf(dx * dx + dy * dy + dz * dz));
				}
				w.bytes(xf, 52);
			}
			if (id == 0xFF000014 && g_frameNo % 300 == 0) _MESSAGE("FP pose: composed vs engine world max %.2f units", maxd);
			w.put<uint16_t>((uint16_t)st.rigid.size());
			for (auto g : st.rigid) { if (!st.root || !actors::ReadXfFromRoot(g, st.root, xf)) actors::ReadXf(g, xf); w.bytes(xf, 52); }
		}
		w.endChunk(c);
		for (auto it = g_actors.begin(); it != g_actors.end();)
			if (it->second.seenFrame != g_frameNo) it = g_actors.erase(it); else ++it;
	}
	// PARTICLES: refs near the camera that carry particle systems (effects, fires, smoke)
	{
		float cam[13]{}, fr[6]{}, fov = 0;
		bool hasCam = ReadCamera(cam, fr, fov);
		size_t c = w.beginChunk(CH_PARTICLES);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		static PSys ps[256];
		int np = 0;
		// Shared world-space particle systems (BSParticleSystemManager 'Master Particle Systems',
		// a child of the shadow scene node): impact dust/sparks/debris, blood, fires spawned by
		// emitters elsewhere, muzzle smoke. They belong to no reference. Idle ones have 0 live
		// particles and are dropped by WritePSysRaw.
		if (const void* mps = MasterParticleSystems()) CollectPSysRaw(mps, 0, ps, &np, 128);
		for (auto& r : refs)
		{
			if (!r.root || (r.flags & 1) || !g_psysRefs.count(r.refID)) continue;
			if (hasCam)
			{
				float dx = r.xf[9] - cam[9], dy = r.xf[10] - cam[10], dz = r.xf[11] - cam[11];
				if (dx * dx + dy * dy + dz * dz > 6000.f * 6000.f) continue;
			}
			CollectPSysRaw(r.root, 0, ps, &np, 256);
		}
		for (int i = 0; i < np; ++i)
		{
			size_t mark = b.size();
			if (WritePSysRaw(b, ps[i].geom)) ++n; else b.resize(mark);
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	// LIGHTS (all, every frame — typically a few dozen)
	{
		std::vector<LightRec> lights;
		CollectLights(lights);
		size_t c = w.beginChunk(CH_LIGHTS);
		w.put<uint32_t>((uint32_t)lights.size());
		if (!lights.empty()) w.bytes(lights.data(), lights.size() * sizeof(LightRec));
		w.endChunk(c);
	}
	// LAND (new loaded cells; at most 2 per frame to bound message size) + LAND_REMOVED
	if (!interior)
	{
		size_t c = w.beginChunk(CH_LAND);
		size_t nAt = w.pos(); w.put<uint32_t>(0);
		uint32_t n = 0;
		std::unordered_set<uint32_t> present;
		for (auto cell : cells)
		{
			uint32_t landID = LandIDOf(cell);
			if (!landID) continue;
			present.insert(landID);
			if (g_sentLand.count(landID) || n >= 2) continue;
			size_t mark = w.pos();
			uint32_t id = 0;
			if (WriteLand(w, cell, id)) { g_sentLand[id] = g_frameNo; ++n; }
			else b.resize(mark);
		}
		w.patch(nAt, n);
		w.endChunk(c);

		c = w.beginChunk(CH_LAND_REMOVED);
		nAt = w.pos(); w.put<uint32_t>(0);
		n = 0;
		for (auto it = g_sentLand.begin(); it != g_sentLand.end();)
		{
			if (!present.count(it->first)) { w.put(it->first); ++n; it = g_sentLand.erase(it); }
			else ++it;
		}
		w.patch(nAt, n);
		w.endChunk(c);
	}
	else if (!g_sentLand.empty())
	{
		size_t c = w.beginChunk(CH_LAND_REMOVED);
		w.put<uint32_t>((uint32_t)g_sentLand.size());
		for (auto& kv : g_sentLand) w.put(kv.first);
		g_sentLand.clear();
		w.endChunk(c);
	}

	// UI: game HUD/menus/first-person layer (only while capture is on and the image changed)
	if (ui::g_enabled && ui::g_fresh && !ui::g_pixels.empty())
	{
		ui::g_fresh = false;
		size_t c = w.beginChunk(CH_UI);
		w.put<uint32_t>(ui::g_w); w.put<uint32_t>(ui::g_h);
		ui::Encode(b);
		w.endChunk(c);
	}

	w.patch(lenAt, (uint32_t)(w.pos() - start));
}

static const void* FindLoadedRef(uint32_t id)
{
	__try
	{
		const void* tes = *(const void**)off::TES_Singleton;
		const void* cells[64]; int nc = 0;
		const void* interior = rd<const void*>(tes, off::TES_currentInterior);
		if (interior) cells[nc++] = interior;
		else
		{
			const void* grid = rd<const void*>(tes, off::TES_gridCellArray);
			uint32_t gs = rd<uint32_t>(grid, off::Grid_gridSize);
			const void* const* gc = rd<const void* const*>(grid, off::Grid_gridCells);
			for (uint32_t i = 0; i < gs * gs && nc < 64; ++i) if (gc[i]) cells[nc++] = gc[i];
		}
		struct Node { const void* data; const Node* next; };
		for (int c = 0; c < nc; ++c)
			for (const Node* n = ptr<Node>(cells[c], off::Cell_objectList); n; n = n->next)
				if (n->data && rd<uint32_t>(n->data, off::Form_refID) == id) return n->data;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) {}
	return nullptr;
}

static HWND GameHwnd();
static void ActivateGame(HWND game, const char* why);
static void SetBorderlessRuntime(bool on, int winW, int winH);

static void HandleCommands(const char* text)
{
	int v = 0;
	if (strstr(text, "SCENEDUMP")) g_dumpScene = true;
	if (strstr(text, "QUIT\n"))   // test tooling: end Godot and the game
	{
		_MESSAGE("test: QUIT");
		if (g_godotProc) TerminateProcess(g_godotProc, 0);
		TerminateProcess(GetCurrentProcess(), 0);
	}
	if (const char* c = strstr(text, "EMBED "))
	{
		unsigned long long h = 0;
		(void)h;   // (ignored: the plugin finds the Godot window it started by process id)
	}
	if (const char* c = strstr(text, "CON "))
	{
		const char* e = strchr(c, '\n');
		g_pendingConsole.assign(c + 4, e ? e - (c + 4) : strlen(c + 4));
	}
	if (const char* c = strstr(text, "HIDE3D "); c && sscanf_s(c, "HIDE3D %d", &v) == 1)
	{
		g_hide3D = v != 0; ApplyHide3D(g_hide3D); _MESSAGE("HIDE3D %d", v);
	}
	if (const char* c = strstr(text, "UICAP "); c && sscanf_s(c, "UICAP %d", &v) == 1)
	{
		ui::g_enabled = v != 0 && ui::Install(); ui::g_fresh = ui::g_enabled; _MESSAGE("UICAP %d (hook %s)", v, ui::g_origPresent ? "ok" : "failed");
	}
	if (const char* c = strstr(text, "LAYERED "); c && sscanf_s(c, "LAYERED %d", &v) == 1)
	{
		g_layered = v != 0; ApplyLayered(g_layered); _MESSAGE("LAYERED %d", v);
	}
	if (strstr(text, "ACTIVATE"))
	{
		if (HWND g = GameHwnd()) ActivateGame(g, "options closed");
	}
	if (const char* c = strstr(text, "BORDERLESS "); c && sscanf_s(c, "BORDERLESS %d", &v) == 1)
	{
		int ww = 0, wh = 0;
		if (const char* r = strstr(text, "WINRES ")) sscanf_s(r, "WINRES %d %d", &ww, &wh);
		SetBorderlessRuntime(v != 0, ww, wh);
	}
	unsigned memAddr = 0; int memN = 0;
	if (const char* c = strstr(text, "MEM "); c && sscanf_s(c, "MEM %x %d", &memAddr, &memN) == 2) dbg::DumpMem(memAddr, memN);
	unsigned id = 0;
	if (const char* c = strstr(text, "DUMP "); c && sscanf_s(c, "DUMP %x", &id) == 1)
	{
		const void* ref = FindLoadedRef(id);
		_MESSAGE("==== DUMP %08X ref=%p", id, ref);
		if (!ref) return;
		const void* rs = rd<const void*>(ref, off::Ref_renderState);
		const void* node = rs ? rd<const void*>(rs, off::RenderState_rootNode) : nullptr;
		dbg::DumpNode(node, 0);
		_MESSAGE("==== END DUMP");
	}
}

static uint32_t g_loopTick = 0, g_presentTick = 0;
static void OnMainLoopImpl();

static void OnMainLoop()
{
	++g_beat;
	++g_loopTick;
	OnMainLoopImpl();
}

// Called from the Present hook: if the game's main loop didn't run since the last present
// (pause menu, main menu, loading), produce the frame here so menus keep updating in Godot.
static void OnPresent()
{
	++g_beat;
	if (g_loopTick == g_presentTick) { g_uiOnly = true; OnMainLoopImpl(); g_uiOnly = false; }
	g_presentTick = g_loopTick;
}

// Godot is the only renderer: its window lives inside the game window and fills the client area.
static HWND GameHwnd()
{
	__try { const uint8_t* os = *(const uint8_t* const*)0x11DEA0C; return os ? *(HWND const*)(os + 8) : nullptr; }
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

// Starts the Godot renderer with the game: no separate window, it docks into the game window.
// Config: Data\NVSE\Plugins\GodotBridge.ini  [Godot] Exe=..., Project=...  (Enabled=0 to disable)
static void LaunchGodot()
{
	char ini[MAX_PATH], exe[MAX_PATH], proj[MAX_PATH];
	GetFullPathNameA("Data\\NVSE\\Plugins\\GodotBridge.ini", MAX_PATH, ini, nullptr);
	if (!GetPrivateProfileIntA("Godot", "Enabled", 1, ini)) return;
	GetPrivateProfileStringA("Godot", "Exe", "Godot_v4.7.2-stable_win64.exe", exe, MAX_PATH, ini);
	GetPrivateProfileStringA("Godot", "Project", "", proj, MAX_PATH, ini);
	if (!proj[0]) { _MESSAGE("GodotBridge.ini: no Project= set, not starting Godot"); return; }
	char cmd[2048];
	sprintf_s(cmd, "\"%s\" --path \"%s\" --position -32000,-32000 -- --replace --embedded", exe, proj);
	STARTUPINFOA si = { sizeof(si) }; PROCESS_INFORMATION pi = {};
	if (CreateProcessA(nullptr, cmd, nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi))
	{
		g_godotProc = pi.hProcess; g_godotPid = pi.dwProcessId; CloseHandle(pi.hThread);
		CloseHandle(CreateThread(nullptr, 0, DockThread, nullptr, 0, nullptr));
		_MESSAGE("started Godot renderer (pid %u)", pi.dwProcessId);
	}
	else _MESSAGE("could not start Godot: %s (error %u)", cmd, GetLastError());
}

static bool GodotRunning()
{
	return g_godotProc && WaitForSingleObject(g_godotProc, 0) == WAIT_TIMEOUT;
}

static volatile bool g_godotCovering = false;   // Godot window sits exactly over the game client area

static bool GodotDocked() { return g_godotHwnd && g_godotCovering; }

// Godot stays a separate top-level window (a cross-process child/owned window ties the two input
// queues together: a busy Godot froze the game). It is non-activating, has no taskbar entry, is
// click-through (Godot's mouse passthrough) and is kept exactly over the game's client area,
// directly above the game window in z-order.
static void DockGodot()
{
	HWND game = GameHwnd();
	if (!g_godotHwnd || !game || !IsWindow(g_godotHwnd)) { g_godotCovering = false; return; }
	LONG_PTR ex = GetWindowLongPtrA(g_godotHwnd, GWL_EXSTYLE);
	LONG_PTR want = (ex | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW) & ~WS_EX_APPWINDOW;
	if (ex != want) SetWindowLongPtrA(g_godotHwnd, GWL_EXSTYLE, want);
	if (IsIconic(game) || !IsWindowVisible(game) || g_overlayActive)   // Steam overlay: show the game's swapchain
	{
		if (IsWindowVisible(g_godotHwnd)) ShowWindow(g_godotHwnd, SW_HIDE);
		g_godotCovering = false;
		return;
	}
	RECT rc; GetClientRect(game, &rc);
	POINT tl = { 0, 0 }; ClientToScreen(game, &tl);
	RECT cur; GetWindowRect(g_godotHwnd, &cur);
	HWND above = GetWindow(game, GW_HWNDPREV);   // window directly above the game
	bool placed = cur.left == tl.x && cur.top == tl.y && cur.right - cur.left == rc.right && cur.bottom - cur.top == rc.bottom;
	if (!placed || above != g_godotHwnd || !IsWindowVisible(g_godotHwnd))
	{
		HWND after = above == g_godotHwnd ? nullptr : (above ? above : HWND_TOP);
		SetWindowPos(g_godotHwnd, after, tl.x, tl.y, rc.right, rc.bottom, SWP_NOACTIVATE | SWP_SHOWWINDOW | (after ? 0 : SWP_NOZORDER));
	}
	if (!g_godotCovering) _MESSAGE("Godot covers the game window");
	g_godotCovering = true;
}

// Placement runs on its own thread: it must not depend on game frames (intro videos, loading).
// The plugin started Godot, so it finds Godot's window by process id - no handshake needed.
static BOOL CALLBACK FindGodotWindow(HWND h, LPARAM lp)
{
	DWORD pid = 0; GetWindowThreadProcessId(h, &pid);
	if (pid != g_godotPid || GetWindow(h, GW_OWNER)) return TRUE;
	char cls[32] = {}; GetClassNameA(h, cls, sizeof(cls));
	if (strcmp(cls, "Engine")) return TRUE;   // Godot's main window class
	*(HWND*)lp = h; return FALSE;
}

// Make the game the foreground window (DirectInput only acquires keyboard/mouse while it is).
// Joining the current foreground thread's input queue lifts the foreground lock for the call.
static void ActivateGame(HWND game, const char* why)
{
	HWND fg = GetForegroundWindow();
	if (fg == game) return;
	DWORD fgThread = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
	DWORD me = GetCurrentThreadId();
	bool attached = fgThread && fgThread != me && AttachThreadInput(me, fgThread, TRUE);
	BringWindowToTop(game);
	SetForegroundWindow(game);
	SetFocus(game);
	if (attached) AttachThreadInput(me, fgThread, FALSE);
	_MESSAGE("game window activated (%s)%s", why, GetForegroundWindow() == game ? "" : " - refused by Windows");
}

static DWORD WINAPI DockThread(LPVOID)
{
	bool activatedOnce = false, wasDown = false;
	for (;;)
	{
		Sleep(30);
		if (!GodotRunning()) { g_godotHwnd = nullptr; g_godotCovering = false; continue; }
		if (!g_godotHwnd || !IsWindow(g_godotHwnd))
		{
			HWND h = nullptr;
			EnumWindows(FindGodotWindow, (LPARAM)&h);
			if (h && h != g_godotHwnd) _MESSAGE("found Godot window %p", h);
			g_godotHwnd = h;
		}
		DockGodot();
		HWND game = GameHwnd();
		if (!g_godotHwnd || !game) continue;
		HWND fg = GetForegroundWindow();
		// The game must keep keyboard focus (its intro/menus only advance while it is active).
		// Godot's render window takes focus when it opens: hand it back. (Not the F8 window.)
		if (fg == g_godotHwnd) { ActivateGame(game, "Godot had taken focus"); continue; }
		// Once, when Godot first covers the game: the game was just launched, so it gets focus
		// (borderless fullscreen has no title bar to click).
		if (g_godotCovering && !activatedOnce) { activatedOnce = true; ActivateGame(game, "startup"); continue; }
		// Godot covers the whole client area and never takes focus, so a click on the picture
		// lands on Godot and would not activate the game: activate it here instead.
		bool down = ((GetAsyncKeyState(VK_LBUTTON) | GetAsyncKeyState(VK_RBUTTON)) & 0x8000) != 0;
		if (down && !wasDown && fg != game && g_godotCovering && IsWindowVisible(g_godotHwnd))
		{
			POINT pt; GetCursorPos(&pt);
			HWND hit = WindowFromPoint(pt);
			if (hit == g_godotHwnd || hit == game) ActivateGame(game, "click on the picture");
		}
		wasDown = down;
	}
}

// Console lines queued while the main loop is stopped (main menu) run after Present returned.
static void AfterPresent()
{
	// test tooling only (FNV_AUTOLOAD=<save>): load a save from the main menu once, ~5 s after it is up
	static int s_menuFrames = 0; static bool s_done = false; static char s_save[128] = { 0 }; static bool s_read = false;
	if (!s_read) { s_read = true; GetEnvironmentVariableA("FNV_AUTOLOAD", s_save, sizeof(s_save)); }
	if (s_done || !s_save[0] || !g_console || g_loopTick != g_presentTick) return;
	if (++s_menuFrames < 300) return;
	s_done = true;
	char line[160]; sprintf_s(line, "load %s", s_save);
	_MESSAGE("test: autoload -> %d", (int)g_console->RunScriptLine(line, nullptr));
}

// ---------------------------------------------------------------- borderless fullscreen
// Exclusive fullscreen owns the screen: no other window (Godot) can be shown above it. If the
// game is set to fullscreen, the plugin switches it to windowed (FalloutPrefs.ini) before the
// renderer starts and makes the window cover the monitor without a frame (borderless fullscreen).
// The player's choice is kept in GodotBridge.ini [Godot] Borderless=1.
static bool g_borderless = false;

static void PrefsPath(char* out, size_t cap)
{
	char docs[MAX_PATH] = { 0 };
	if (FAILED(SHGetFolderPathA(nullptr, CSIDL_PERSONAL, nullptr, 0, docs))) { out[0] = 0; return; }
	sprintf_s(out, cap, "%s\\My Games\\FalloutNV\\FalloutPrefs.ini", docs);
}

static void SetupBorderless()
{
	char ini[MAX_PATH], prefs[MAX_PATH];
	GetFullPathNameA("Data\\NVSE\\Plugins\\GodotBridge.ini", MAX_PATH, ini, nullptr);
	PrefsPath(prefs, sizeof(prefs));
	if (!prefs[0]) return;
	g_borderless = GetPrivateProfileIntA("Godot", "Borderless", 0, ini) != 0;
	if (GetPrivateProfileIntA("Display", "bFull Screen", 0, prefs) != 0)
	{
		WritePrivateProfileStringA("Display", "bFull Screen", "0", prefs);
		WritePrivateProfileStringA("Godot", "Borderless", "1", ini);
		g_borderless = true;
		_MESSAGE("fullscreen -> borderless fullscreen (FalloutPrefs.ini bFull Screen=0, GodotBridge.ini Borderless=1)");
	}
}

static void ApplyBorderless(HWND game)
{
	HMONITOR mon = MonitorFromWindow(game, MONITOR_DEFAULTTONEAREST);
	MONITORINFO mi = { sizeof(mi) };
	if (!GetMonitorInfoA(mon, &mi)) return;
	const RECT& m = mi.rcMonitor;
	LONG_PTR st = GetWindowLongPtrA(game, GWL_STYLE);
	LONG_PTR want = (st & ~(WS_CAPTION | WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_BORDER | WS_DLGFRAME)) | WS_POPUP;
	RECT cur; GetWindowRect(game, &cur);
	if (st == want && cur.left == m.left && cur.top == m.top && cur.right == m.right && cur.bottom == m.bottom) return;
	SetWindowLongPtrA(game, GWL_STYLE, want);
	SetWindowPos(game, nullptr, m.left, m.top, m.right - m.left, m.bottom - m.top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

static void SetBorderlessRuntime(bool on, int winW, int winH)
{
	g_borderless = on;
	char ini[MAX_PATH];
	GetFullPathNameA("Data\\NVSE\\Plugins\\GodotBridge.ini", MAX_PATH, ini, nullptr);
	WritePrivateProfileStringA("Godot", "Borderless", on ? "1" : "0", ini);
	HWND game = GameHwnd();
	if (!game) return;
	if (on)
	{
		ApplyBorderless(game);
	}
	else
	{
		LONG_PTR st = GetWindowLongPtrA(game, GWL_STYLE);
		LONG_PTR want = (st & ~WS_POPUP) | WS_OVERLAPPEDWINDOW;
		SetWindowLongPtrA(game, GWL_STYLE, want);
		HMONITOR mon = MonitorFromWindow(game, MONITOR_DEFAULTTONEAREST);
		MONITORINFO mi = { sizeof(mi) };
		GetMonitorInfoA(mon, &mi);
		int cw = winW > 320 ? winW : 1600;
		int ch = winH > 200 ? winH : 900;
		RECT wr = { 0, 0, cw, ch };
		AdjustWindowRectEx(&wr, (DWORD)want, FALSE, (DWORD)GetWindowLongPtrA(game, GWL_EXSTYLE));
		int ow = wr.right - wr.left, oh = wr.bottom - wr.top;
		int ox = mi.rcWork.left + ((mi.rcWork.right - mi.rcWork.left) - ow) / 2;
		int oy = mi.rcWork.top + ((mi.rcWork.bottom - mi.rcWork.top) - oh) / 2;
		if (oy < mi.rcWork.top) oy = mi.rcWork.top;
		SetWindowPos(game, nullptr, ox, oy, ow, oh, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
	}
	_MESSAGE("SetBorderlessRuntime(%d, %dx%d)", (int)on, winW, winH);
}

// ---------------------------------------------------------------- Steam overlay
// The overlay draws into the game's own swapchain, which lies under the Godot window. Listen for
// GameOverlayActivated_t (callback 331, old SDK layout: uint8 active) through the game's
// steam_api.dll and step the Godot window aside while the overlay is open.

class SteamCallbackBase   // layout of the Steamworks CCallbackBase (MSVC vtable order)
{
public:
	SteamCallbackBase() : m_flags(0), m_id(0) {}
	virtual void Run(void* param) = 0;
	virtual void Run(void* param, bool ioFailure, uint64_t call) = 0;
	virtual int GetCallbackSizeBytes() = 0;
	uint8_t m_flags; int m_id;
};

class OverlayCallback : public SteamCallbackBase
{
public:
	void Run(void* param) override
	{
		g_overlayActive = param && *(const uint8_t*)param != 0;
		_MESSAGE("Steam overlay %s", g_overlayActive ? "opened" : "closed");
	}
	void Run(void* param, bool, uint64_t) override { Run(param); }
	int GetCallbackSizeBytes() override { return 1; }
};
static OverlayCallback g_overlayCb;

static void RegisterSteamOverlay()
{
	static bool done = false;
	if (done) return;
	HMODULE sa = GetModuleHandleA("steam_api.dll");
	if (!sa) return;   // retried later (the game loads it during startup)
	typedef void (__cdecl* Reg_t)(SteamCallbackBase*, int);
	Reg_t reg = (Reg_t)GetProcAddress(sa, "SteamAPI_RegisterCallback");
	done = true;
	if (!reg) { _MESSAGE("steam_api.dll without SteamAPI_RegisterCallback: no overlay detection"); return; }
	reg(&g_overlayCb, 331);   // GameOverlayActivated_t
	_MESSAGE("Steam overlay detection registered");
}

// Called on the game's own thread once the main loop runs: make the game window resizable.
static void MakeGameWindowResizable()
{
	// re-applied every ~second: the game resets its window style (e.g. after resolution changes)
	static uint32_t tick = 0;
	HWND game = GameHwnd();
	if (!game || (++tick % 60) != 1) return;
	RegisterSteamOverlay();
	if (g_borderless) { ApplyBorderless(game); return; }
	LONG_PTR gst = GetWindowLongPtrA(game, GWL_STYLE);
	if ((gst & (WS_THICKFRAME | WS_MAXIMIZEBOX)) == (WS_THICKFRAME | WS_MAXIMIZEBOX)) return;
	SetWindowLongPtrA(game, GWL_STYLE, gst | WS_THICKFRAME | WS_MAXIMIZEBOX);
	SetWindowPos(game, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

// D3D backbuffer size (cursor coordinates are in backbuffer pixels)
static bool BackbufferSize(unsigned* w, unsigned* h)
{
	static unsigned cw = 0, ch = 0; static uint32_t tick = 0;
	if (cw == 0 || (++tick % 600) == 0)
	{
		IDirect3DDevice9* dev = ui::Device();
		IDirect3DSurface9* bb = nullptr;
		if (dev && SUCCEEDED(dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bb)) && bb)
		{
			D3DSURFACE_DESC d; bb->GetDesc(&d); bb->Release();
			cw = d.Width; ch = d.Height;
		}
	}
	*w = cw; *h = ch;
	return cw != 0;
}

static void OnMainLoopBody();
static void OnMainLoopImpl()
{
	if (!g_uiOnly && !g_pendingConsole.empty() && g_console)   // never from inside Present (a load there hangs the game)
	{
		_MESSAGE("console: %s -> %d", g_pendingConsole.c_str(), (int)g_console->RunScriptLine(g_pendingConsole.c_str(), nullptr));
		g_pendingConsole.clear();
	}
	if (!g_uiOnly) MakeGameWindowResizable();
	LARGE_INTEGER f, a, b; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&a);
	OnMainLoopBody();
	QueryPerformanceCounter(&b);
	g_loopUs += (b.QuadPart - a.QuadPart) * 1e6 / f.QuadPart;
	if (++g_loopN == 600) { _MESSAGE("perf: plugin %.2f ms/frame avg", g_loopUs / 600 / 1000); g_loopUs = 0; g_loopN = 0; }
}

static void BuildAndQueueUiFrame()
{
	if (g_hide3D) ApplyHide3D(g_shotFrames == 0);
	std::vector<uint8_t>& b = g_out;
	b.clear(); g_outPos = 0;
	Writer w{ b };
	w.put(kMagic); w.put(kProtoVersion);
	size_t lenAt = w.pos(); w.put<uint32_t>(0);
	size_t start = w.pos();
	PollHotkeysAndEvents(w);
	WriteTiles(w);
	if (w.pos() == start) { b.clear(); return; }   // UI unchanged: nothing to send
	w.patch(lenAt, (uint32_t)(w.pos() - start));
}


static void OnMainLoopBody()
{
	NetPoll();
	if (g_client == INVALID_SOCKET) return;
	if (!g_out.empty()) return; // previous frame still in flight: skip (latest-wins; deltas stay consistent)
	if (g_uiOnly) BuildAndQueueUiFrame(); else BuildAndQueueFrame();
	NetPoll();
}

// The original game is never shown: Godot is the only visible window. The game's windows stay
// alive (focus, input, D3D device) but are made fully transparent from the moment they appear.
static BOOL CALLBACK HideGameWindow(HWND h, LPARAM)
{
	DWORD pid = 0; GetWindowThreadProcessId(h, &pid);
	if (pid != GetCurrentProcessId() || !IsWindowVisible(h) || GetParent(h)) return TRUE;
	LONG_PTR ex = GetWindowLongPtrA(h, GWL_EXSTYLE);
	BYTE wantAlpha = g_overlayActive ? 255 : 1;   // Steam overlay open: show the game window so overlay is visible
	if (!(ex & WS_EX_LAYERED))
	{
		SetWindowLongPtrA(h, GWL_EXSTYLE, ex | WS_EX_LAYERED);
		SetLayeredWindowAttributes(h, 0, wantAlpha, LWA_ALPHA);
		_MESSAGE("game window %p hidden (layered alpha %u)", h, (unsigned)wantAlpha);
	}
	else
	{
		BYTE curAlpha = 0; DWORD flags = 0;
		if (!GetLayeredWindowAttributes(h, nullptr, &curAlpha, &flags) || curAlpha != wantAlpha)
			SetLayeredWindowAttributes(h, 0, wantAlpha, LWA_ALPHA);
	}
	return TRUE;
}

static DWORD WINAPI HideGameWindowsThread(LPVOID)
{
	for (;;) { EnumWindows(HideGameWindow, 0); Sleep(100); }
}

static void MessageHandler(NVSEMessagingInterface::Message* msg)
{
	switch (msg->type)
	{
	case NVSEMessagingInterface::kMessage_SaveGame:
		if (msg->data && msg->dataLen) g_savedGame.assign((const char*)msg->data, msg->dataLen);
		_MESSAGE("save: %s", g_savedGame.c_str());
		break;
	case NVSEMessagingInterface::kMessage_DeferredInit:
		NetInit();
		ui::g_onPresent = OnPresent;
		tiles::g_backbufferSize = BackbufferSize;
		ui::g_suppressPresent = GodotDocked;
		ui::g_blackPresent = GodotRunning;
		ui::g_afterPresent = AfterPresent;
		ui::g_beforeBlank = ShotBeforeBlank;
		_MESSAGE("present hook %s", ui::Install() ? "installed" : "FAILED");
		break;
	case NVSEMessagingInterface::kMessage_MainGameLoop: OnMainLoop(); break;
	case NVSEMessagingInterface::kMessage_ExitGame:
	case NVSEMessagingInterface::kMessage_ExitGame_Console:
		DropClient();
		if (g_godotProc) TerminateProcess(g_godotProc, 0);
		// xNVSE's static destructors fault at process exit (nvse_1_4.dll+0xE6789, every quit).
		// The game has finished quitting at this point: end the process before they run.
		_MESSAGE("exit: ending process cleanly");
		TerminateProcess(GetCurrentProcess(), 0);
		break;
	default: break;
	}
}

// Any normal process exit (window closed, quit): end the renderer and terminate before xNVSE's
// static destructors run (they fault at nvse_1_4.dll+0xE6789/+0xE6BF9 on every exit). This DLL is
// loaded after nvse, so it detaches first.
// Hang watchdog: if neither the main loop nor Present advances for 6 s, log where the game's main
// thread is (EIP + return addresses on its stack, as module+offset) - for REA.
static HANDLE g_mainThread = nullptr;

static void ModAddr(DWORD a, char* out, size_t cap)
{
	HMODULE m = nullptr;
	if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCSTR)(uintptr_t)a, &m) && m)
	{
		char name[MAX_PATH]; GetModuleFileNameA(m, name, MAX_PATH);
		const char* b = strrchr(name, '\\'); b = b ? b + 1 : name;
		sprintf_s(out, cap, "%s+0x%X", b, a - (DWORD)(uintptr_t)m);
	}
	else out[0] = 0;
}

static DWORD WINAPI HangWatchdog(LPVOID)
{
	uint32_t last = 0; int still = 0; bool reported = false;
	for (;;)
	{
		Sleep(1000);
		uint32_t b = g_beat;
		if (b != last) { last = b; still = 0; reported = false; continue; }
		if (++still < 6 || reported || !g_mainThread || b == 0) continue;
		reported = true;
		CONTEXT ctx = {}; ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
		if (SuspendThread(g_mainThread) == (DWORD)-1) continue;
		if (GetThreadContext(g_mainThread, &ctx))
		{
			char m[300]; ModAddr(ctx.Eip, m, sizeof(m));
			_MESSAGE("HANG: main thread stuck 6 s. EIP=%08X %s", ctx.Eip, m);
			const DWORD* sp = (const DWORD*)(uintptr_t)ctx.Esp;
			int found = 0;
			for (int i = 0; i < 2048 && found < 24; ++i)
			{
				DWORD v = 0;
				__try { v = sp[i]; } __except (EXCEPTION_EXECUTE_HANDLER) { break; }
				if (v < 0x00400000) continue;
				MEMORY_BASIC_INFORMATION mbi;
				if (!VirtualQuery((LPCVOID)(uintptr_t)v, &mbi, sizeof(mbi)) || !(mbi.Protect & (PAGE_EXECUTE | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE))) continue;
				ModAddr(v, m, sizeof(m));
				if (m[0]) { _MESSAGE("HANG:   [esp+%04X] %08X %s", i * 4, v, m); ++found; }
			}
		}
		ResumeThread(g_mainThread);
	}
	return 0;
}

static void OnProcessExit()
{
	if (g_godotProc) TerminateProcess(g_godotProc, 0);
	TerminateProcess(GetCurrentProcess(), 0);
}

extern "C" {

bool NVSEPlugin_Query(const NVSEInterface* nvse, PluginInfo* info)
{
	info->infoVersion = PluginInfo::kInfoVersion;
	info->name = "GodotBridge";
	info->version = 2;
	if (nvse->isEditor) return false;
	if (nvse->runtimeVersion != RUNTIME_VERSION_1_4_0_525) { _ERROR("unsupported runtime %08X", nvse->runtimeVersion); return false; }
	return true;
}

bool NVSEPlugin_Load(NVSEInterface* nvse)
{
	g_handle = nvse->GetPluginHandle();
	{
		char v[8] = { 0 };
		if (GetEnvironmentVariableA("FNV_HIDE_GAME", v, sizeof(v)) && v[0] == '1')   // opt-in only
			CloseHandle(CreateThread(nullptr, 0, HideGameWindowsThread, nullptr, 0, nullptr));
	}
	SetupBorderless();   // before the game creates its window/renderer
	atexit(OnProcessExit);
	DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &g_mainThread, THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, 0);
	CloseHandle(CreateThread(nullptr, 0, HangWatchdog, nullptr, 0, nullptr));   // runs at our DLL's shutdown, before xNVSE's crashing destructors
	LaunchGodot();   // as early as possible: Godot boots while the game loads
	g_msg = (NVSEMessagingInterface*)nvse->QueryInterface(kInterface_Messaging);
	g_console = (NVSEConsoleInterface*)nvse->QueryInterface(kInterface_Console);
	g_msg->RegisterListener(g_handle, "NVSE", MessageHandler);
	_MESSAGE("GodotBridge loaded");
	return true;
}

}
