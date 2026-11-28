#pragma once
// Engine addresses/offsets for FalloutNV.exe 1.4.0.525 (Steam, non-NoGore).
// Sources: xNVSE (github.com/xNVSE/NVSE) and JIP LN NVSE (github.com/jazzisparis/JIP-LN-NVSE).
// Where the two disagree, JIP wins (xNVSE's NiAVObject layout is wrong).
// "[game]" marks values verified against the running game.

#include <cstdint>

namespace off {
	// --- globals ---------------------------------------------------------
	constexpr uintptr_t TES_Singleton         = 0x11DEA10; // [game] JIP TES::GetSingleton
	constexpr uintptr_t SceneGraph_Singleton  = 0x11DEB7C; // [game] JIP hooks.h
	constexpr uintptr_t ShadowSceneNode_Ptr   = 0x11F91C8; // JIP DeferredInit g_shadowSceneNode

	// --- TES -------------------------------------------------------------
	constexpr uint32_t TES_gridCellArray    = 0x08;
	constexpr uint32_t TES_directionalLight = 0x1C;
	constexpr uint32_t TES_fogProperty      = 0x20;
	constexpr uint32_t TES_currentInterior  = 0x34;
	constexpr uint32_t TES_sky              = 0x68;
	constexpr uint32_t TES_currentWrldspc   = 0x88;

	// --- GridCellArray ---------------------------------------------------
	constexpr uint32_t Grid_gridSize  = 0x0C;
	constexpr uint32_t Grid_gridCells = 0x10;

	// --- TESForm ---------------------------------------------------------
	constexpr uint32_t Form_typeID = 0x04;
	constexpr uint32_t Form_flags  = 0x08;
	constexpr uint32_t Form_refID  = 0x0C;
	constexpr uint32_t FormFlag_Deleted  = 0x20;
	constexpr uint32_t FormFlag_Disabled = 0x800;

	// --- TESObjectCELL ---------------------------------------------------
	constexpr uint32_t Cell_interiorLighting = 0x48; // interiors: LightingData*
	constexpr uint32_t Cell_land        = 0x4C;
	constexpr uint32_t Cell_waterHeight = 0x50;
	constexpr uint32_t Cell_objectList  = 0xAC;      // [game]
	// interior LightingData: ambient RGBA(u8x4) 00, directional 04, fog 08, fogNear 0C, fogFar 10, ..., fogPower 24
	constexpr uint32_t CellLight_ambient = 0x00, CellLight_directional = 0x04, CellLight_fog = 0x08,
	                   CellLight_fogNear = 0x0C, CellLight_fogFar = 0x10, CellLight_fogPower = 0x24;

	// --- TESObjectLAND ---------------------------------------------------
	constexpr uint32_t Land_landData = 0x28;
	constexpr uint32_t LandData_geometry = 0x04; // -> NiVector3* quad[4] (289 each)
	constexpr uint32_t LandData_normals  = 0x08; // -> NiVector3* quad[4]
	constexpr uint32_t LandData_colors   = 0x0C; // -> NiVector4* quad[4]
	constexpr uint32_t LandData_textures = 0x20; // TESLandTexture* [4]
	constexpr uint32_t LandData_cellX    = 0x98;
	constexpr uint32_t LandData_cellY    = 0x9C;
	constexpr uint32_t LandTex_textureSet = 0x18; // BGSTextureSet*
	constexpr uint32_t TexSet_diffusePath = 0x3C; // textures[0].ddsPath.m_data (TESTexture @0x38, String @+4)

	// --- TESObjectREFR ---------------------------------------------------
	constexpr uint32_t Ref_baseForm    = 0x20;
	constexpr uint32_t Ref_position    = 0x30;
	constexpr uint32_t Ref_scale       = 0x3C;
	constexpr uint32_t Ref_renderState = 0x64;
	constexpr uint32_t RenderState_rootNode = 0x14;

	// --- NiAVObject -------------------------------------------------------
	constexpr uint32_t AV_flags          = 0x30;
	constexpr uint32_t AV_worldTransform = 0x68; // [game] NiTransform {rot[9] row-major, pos[3], scale}
	constexpr uint32_t AV_worldPos       = 0x8C;
	constexpr uint32_t AVFlag_Hidden     = 0x1;

	// --- SceneGraph / NiCamera -------------------------------------------
	constexpr uint32_t SceneGraph_camera    = 0xAC;  // [game]
	constexpr uint32_t SceneGraph_cameraFOV = 0xBC;  // [game]
	constexpr uint32_t Camera_frustum       = 0xDC;  // [game]

	// --- NiDynamicEffect / NiLight ----------------------------------------
	constexpr uint32_t Effect_switchState = 0x9C;
	constexpr uint32_t Effect_type        = 0x9D; // 2 point, 3 directional, 4 spot
	constexpr uint32_t Light_fade    = 0xC4;
	constexpr uint32_t Light_ambient = 0xC8;
	constexpr uint32_t Light_diffuse = 0xD4;
	constexpr uint32_t PointLight_radius = 0xE0;
	constexpr uint32_t SpotLight_outer   = 0x108;

	// --- ShadowSceneNode / LightingData ------------------------------------
	constexpr uint32_t SSN_sceneLights = 0xB4;    // DList<LightingData> {first,last,count}; node {next,prev,data}
	constexpr uint32_t SSN_fogProperty = 0x134;
	constexpr uint32_t LD_light        = 0xF8;

	// --- BSFogProperty ----------------------------------------------------
	constexpr uint32_t Fog_color = 0x20, Fog_start = 0x2C, Fog_end = 0x30, Fog_power = 0x60;

	// --- Sky --------------------------------------------------------------
	constexpr uint32_t Sky_skyUpper = 0x3C, Sky_sunAmbient = 0x60, Sky_sunDirectional = 0x6C,
	                   Sky_skyLower = 0x90, Sky_horizon = 0x9C, Sky_sunFog = 0xC0,
	                   Sky_fogPower = 0xE8, Sky_gameHour = 0xEC;

	// --- GameTimeGlobals (JIP GameData.h): TESGlobal* hour @0C, TESGlobal::data @24 ---------------
	// The Sky's own gameHour/colors are not updated in interiors (stale since the last exterior).
	constexpr uint32_t TimeGlobals_Ptr = 0x11DE7B8, TimeGlobals_hour = 0x0C, Global_data = 0x24;
}

template <typename T> inline T rd(const void* base, uint32_t off) { return *(const T*)((const uint8_t*)base + off); }
template <typename T> inline const T* ptr(const void* base, uint32_t off) { return (const T*)((const uint8_t*)base + off); }
