#pragma once
// UI capture: with the game's 3D world culled (HIDE3D), the back buffer holds only the HUD,
// menus, Pip-Boy and the first-person layer over black. We hook IDirect3DDevice9::Present,
// copy that frame to system memory and stream it (run-length encoded) to Godot, which
// composites it over its own render.

#include <d3d9.h>
#include <vector>
#include <cstdint>
#include "Offsets.h"

namespace ui {

typedef HRESULT(__stdcall* Present_t)(IDirect3DDevice9*, const RECT*, const RECT*, HWND, const RGNDATA*);
static Present_t g_origPresent = nullptr;
static bool g_enabled = false;          // set by the client (UICAP 1)
static IDirect3DSurface9* g_sys = nullptr;
static UINT g_w = 0, g_h = 0;
static D3DFORMAT g_fmt = D3DFMT_UNKNOWN;
static std::vector<uint32_t> g_pixels;  // RGBA8, last captured frame
static uint32_t g_frame = 0, g_hash = 0;
static bool g_fresh = false;
static void (*g_onPresent)() = nullptr;
static bool (*g_suppressPresent)() = nullptr;
static void (*g_afterPresent)() = nullptr;
static bool (*g_blackPresent)() = nullptr;
static void (*g_beforeBlank)(IDirect3DDevice9*) = nullptr;   // sees the game's own frame (F11 comparison shot)     // true while Godot is starting: show black, never the game's frame    // runs after the frame was presented (outside Present)   // true while Godot is docked as the renderer   // frame producer when the main loop doesn't run (menus)

inline IDirect3DDevice9* Device()
{
	__try
	{
		const uint8_t* r = *(const uint8_t* const*)0x11F4748; // NiDX9Renderer (JIP)
		return r ? *(IDirect3DDevice9* const*)(r + 0x288) : nullptr;
	}
	__except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

inline void Capture(IDirect3DDevice9* dev)
{
	IDirect3DSurface9* bb = nullptr;
	if (FAILED(dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bb)) || !bb) return;
	D3DSURFACE_DESC d;
	bb->GetDesc(&d);
	if (d.MultiSampleType != D3DMULTISAMPLE_NONE || (d.Format != D3DFMT_X8R8G8B8 && d.Format != D3DFMT_A8R8G8B8)) { bb->Release(); return; }
	if (!g_sys || g_w != d.Width || g_h != d.Height || g_fmt != d.Format)
	{
		if (g_sys) { g_sys->Release(); g_sys = nullptr; }
		if (FAILED(dev->CreateOffscreenPlainSurface(d.Width, d.Height, d.Format, D3DPOOL_SYSTEMMEM, &g_sys, nullptr))) { bb->Release(); return; }
		g_w = d.Width; g_h = d.Height; g_fmt = d.Format;
	}
	if (SUCCEEDED(dev->GetRenderTargetData(bb, g_sys)))
	{
		D3DLOCKED_RECT lr;
		if (SUCCEEDED(g_sys->LockRect(&lr, nullptr, D3DLOCK_READONLY)))
		{
			g_pixels.resize((size_t)g_w * g_h);
			uint32_t h = 2166136261u;
			for (UINT y = 0; y < g_h; ++y)
			{
				const uint32_t* src = (const uint32_t*)((const uint8_t*)lr.pBits + y * lr.Pitch);
				uint32_t* dst = &g_pixels[(size_t)y * g_w];
				for (UINT x = 0; x < g_w; ++x)
				{
					uint32_t p = src[x];                       // BGRA (X8R8G8B8)
					uint32_t r = (p >> 16) & 0xFF, g = (p >> 8) & 0xFF, b = p & 0xFF;
					// black = transparent (the world is culled); near-black fades out softly
					uint32_t m = r > g ? (r > b ? r : b) : (g > b ? g : b);
					uint32_t a = m >= 24 ? 255 : m * 255 / 24;
					uint32_t o = r | (g << 8) | (b << 16) | (a << 24);
					dst[x] = o;
					if ((x & 7) == 0) { h ^= o; h *= 16777619u; }
				}
			}
			g_sys->UnlockRect();
			if (h != g_hash) { g_hash = h; g_fresh = true; }
		}
	}
	bb->Release();
}

// Cap the hidden D3D9 swapchain to 60 FPS while Godot covers the game window.
// Without NVTF, borderless-windowed FalloutNV.exe runs at 120-240 Hz on high-refresh monitors,
// speeding up Gamebryo's particle systems (barrel fires) and NiControllerManager animations (neon signs).
inline void Pace60Fps()
{
	static LARGE_INTEGER s_freq = {}, s_next = {};
	static HANDLE s_timer = nullptr;
	static bool s_init = false;
	if (!s_init)
	{
		s_init = true;
		QueryPerformanceFrequency(&s_freq);
		// CREATE_WAITABLE_TIMER_HIGH_RESOLUTION = 0x00000002 (Win10 1803+)
		s_timer = CreateWaitableTimerExW(nullptr, nullptr, 0x00000002, TIMER_ALL_ACCESS);
	}
	if (!s_freq.QuadPart) return;
	const LONGLONG step = s_freq.QuadPart / 60;
	LARGE_INTEGER now;
	QueryPerformanceCounter(&now);
	if (s_next.QuadPart == 0 || now.QuadPart > s_next.QuadPart + step * 2)
	{
		s_next.QuadPart = now.QuadPart + step;
		return;
	}
	while (now.QuadPart < s_next.QuadPart)
	{
		LONGLONG remTicks = s_next.QuadPart - now.QuadPart;
		LONGLONG rem100ns = (remTicks * 10000000LL) / s_freq.QuadPart;
		if (rem100ns > 15000 && s_timer)
		{
			LARGE_INTEGER due;
			due.QuadPart = -(rem100ns - 10000);
			if (SetWaitableTimer(s_timer, &due, 0, nullptr, nullptr, FALSE))
				WaitForSingleObject(s_timer, 20);
		}
		else if (rem100ns > 25000)
			Sleep(1);
		else
			YieldProcessor();
		QueryPerformanceCounter(&now);
	}
	s_next.QuadPart += step;
}

inline HRESULT __stdcall PresentHook(IDirect3DDevice9* dev, const RECT* a, const RECT* b, HWND c, const RGNDATA* d)
{
	if (g_onPresent) g_onPresent();
	if (g_beforeBlank) g_beforeBlank(dev);
	// Godot is the renderer: the game's own frame is never shown (black), but Present must
	// still run - skipping it stalls the game (intro videos froze until Godot closed).
	bool suppress = g_suppressPresent && g_suppressPresent();
	if (suppress || (g_blackPresent && g_blackPresent()))
		dev->Clear(0, nullptr, D3DCLEAR_TARGET, D3DCOLOR_XRGB(0, 0, 0), 1.0f, 0);
	if (g_enabled && (++g_frame & 1) == 0) Capture(dev);  // ~30 fps at 60
	if (suppress) Pace60Fps();
	HRESULT hr = g_origPresent(dev, a, b, c, d);
	if (g_afterPresent) g_afterPresent();
	return hr;
}

// Patches Present in the device vtable (slot 17). Idempotent.
inline bool Install()
{
	if (g_origPresent) return true;
	IDirect3DDevice9* dev = Device();
	if (!dev) return false;
	void** vtbl = *(void***)dev;
	DWORD old;
	if (!VirtualProtect(&vtbl[17], sizeof(void*), PAGE_EXECUTE_READWRITE, &old)) return false;
	g_origPresent = (Present_t)vtbl[17];
	vtbl[17] = (void*)&PresentHook;
	VirtualProtect(&vtbl[17], sizeof(void*), old, &old);
	return true;
}

// Run-length encoding per row: [u16 transparent run][u16 opaque run][opaque RGBA8 ...] until row end.
inline void Encode(std::vector<uint8_t>& out)
{
	auto put16 = [&](uint16_t v) { out.push_back(v & 0xFF); out.push_back(v >> 8); };
	for (UINT y = 0; y < g_h; ++y)
	{
		const uint32_t* row = &g_pixels[(size_t)y * g_w];
		UINT x = 0;
		while (x < g_w)
		{
			UINT t = x; while (t < g_w && (row[t] >> 24) == 0) ++t;
			UINT o = t; while (o < g_w && (row[o] >> 24) != 0) ++o;
			put16((uint16_t)(t - x)); put16((uint16_t)(o - t));
			const uint8_t* px = (const uint8_t*)&row[t];
			out.insert(out.end(), px, px + (o - t) * 4);
			x = o;
		}
	}
}

} // namespace ui
