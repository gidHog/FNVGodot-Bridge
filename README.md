


# Fallout: New Vegas — Godot 4.7 Vulkan Forward+ Renderer

A real-time **Vulkan Forward+ replacement renderer** for *Fallout: New Vegas* (`1.4.0.525`).  
*Fallout: New Vegas* continues running gameplay, quests, AI, Havok physics, audio, and script mods (xNVSE / JIP LN / JohnnyGuitar), while **`GodotBridge.dll`** streams the live world, actors, animations, lights, particles, weather, and XML Tile UI over localhost TCP (`127.0.0.1:47800`) to **Godot 4.7.2 Forward+**. Currently in early dev,

---
## Screenshots
Taken on a RTX 5090/ 9800x3d in '4k', with upscaled Textures (4x)
<table>
  <tr>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-27T23-51-18_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-27T23-51-18_1_godot.png?raw=true" alt="Screenshot 1" style="width:100%; border-radius: 6px;">
      </a>
    </td>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T00-48-35_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T00-48-35_1_godot.png?raw=true" alt="Screenshot 2" style="width:100%; border-radius: 6px;">
      </a>
    </td>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T00-49-05_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T00-49-05_1_godot.png?raw=true" alt="Screenshot 3" style="width:100%; border-radius: 6px;">
      </a>
    </td>
  </tr>
  <tr>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-17-06_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-17-06_1_godot.png?raw=true" alt="Screenshot 4" style="width:100%; border-radius: 6px;">
      </a>
    </td>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-20-31_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-20-31_1_godot.png?raw=true" alt="Screenshot 5" style="width:100%; border-radius: 6px;">
      </a>
    </td>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-21-20_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-21-20_1_godot.png?raw=true" alt="Screenshot 6" style="width:100%; border-radius: 6px;">
      </a>
    </td>
  </tr>
  <tr>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-23-12_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-23-12_1_godot.png?raw=true" alt="Screenshot 7" style="width:100%; border-radius: 6px;">
      </a>
    </td>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-24-13_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-24-13_1_godot.png?raw=true" alt="Screenshot 8" style="width:100%; border-radius: 6px;">
      </a>
    </td>
    <td width="33.3%">
      <a href="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-32-10_1_godot.png">
        <img src="https://github.com/gidHog/FNVGodot-Bridge/blob/f318fbe4fe585e0cfc159c0bb4822f2a55e09495/Screenshots/2026-11-28T01-32-10_1_godot.png?raw=true" alt="Screenshot 9" style="width:100%; border-radius: 6px;">
      </a>
    </td>
  </tr>
</table>


## Important Notice & Legal Disclaimer

### 1. Requirements & "Bring Your Own Game" (BYOG)
* **A legally purchased copy of *Fallout: New Vegas* is strictly required.**
* **No proprietary assets included:** This project contains **no** copyrighted game files. It does not distribute or redistribute any meshes, textures, sounds, music, animations, ESM/ESP plugins, BSA archives, or game binaries.
* You must provide your own game files from an existing, legally owned installation (Steam, GOG, etc.). This tool functions strictly as an engine/rendering bridge and cannot be run standalone without the original game.

### 2. Trademark & Non-Affiliation Disclaimer
* This is an unofficial, open-source fan project. It is **not** endorsed by, sponsored by, or in any way affiliated with **Bethesda Softworks**, **Bethesda Game Studios**, **Obsidian Entertainment**, **ZeniMax Media Inc.**, or **Microsoft Corporation**.
* *Fallout*, *Fallout: New Vegas*, the *Fallout* logos, and all associated names, characters, assets, and trademarks are the property of Bethesda Softworks / ZeniMax Media Inc. / Microsoft, or their respective owners.
* All other trademarks (including Godot Engine) belong to their respective holders.


## Key Features

- **Modern Vulkan Forward+ PBR Pipeline**: Physically-based roughness (`_r`), metalness (`_metal`), normal (`_n`), and Frankot-Chellappa height/parallax (`_p`) maps, dual-lobe subsurface skin & FaceGen shading, anisotropic hair, wet-cornea eyes, Beer-Lambert refractive water, and AgX HDR tonemapping.
- **Curved PN-Triangle + Height Remeshing & `33x33` Terrain**:
  - Offline Curved PN-Triangle subdivision + height displacement for desert cliffs, rocks, boulders, caves, and rubble (`pn_remesher.gd`).
  - Seamless `33x33` curved terrain quads with sharp height-lerp splatting, crevice AO, dual-scale stochastic anti-tiling, triplanar cliff projection, and shadow-casting 3D desert pebble clutter (`land_builder.gd`, `fnv_terrain.gdshader`).
- **2026 Lighting, Atmosphere & Vulkan Compute Post-FX**:
  - **Screen-Space Contact Shadows & Micro-Cavity AO**: `#version 450` Vulkan compute raymarcher (`post_effects.gd`) grounding grass, pebbles, weapons, and architectural seams.
  - **Clustered Real-Time Emissive World Lights**: Neon signs, Strip casino marquees, Nuka-Cola / Sunset Sarsaparilla machines, jukeboxes, and terminals cast real colored Forward+ `OmniLight3D` bounce & specular highlights (`emissive_lights.gd`), pulsing in sync with animated NIF controllers.
  - **Physical Mojave Sky, Moving Cumulus Cloud Shadows & Heat Shimmer**: Chappuis ozone zenith sky, dual-lobe Mie solar aureole, world-space moving cloud shadows out to `1.8 km`, and depth-gated (`> 42 m`) daytime Mojave heat shimmer.
  - **Interior VoxelGI & Full-World HLOD + Water LOD**: Pre-baked bounced interior lighting (`interior_gi_bake.gd`) and quadtree terrain/object HLOD (`lod_bake.gd`) with continuous distant water across Lake Mead and the Colorado River.
- **Resolution-Independent Native UI & In-Game Menus**:
  - Crisp native-resolution HUD, Pip-Boy 3000, dialogue, terminals, and `.fnt` bitmap fonts (`tile_ui.gd`) completely decoupled from 3D render scale and FSR 2.2.
  - Built-in **`F10` Graphics Options**, **`F3` FPS + `1% / 0.1% Low` Telemetry HUD**, **`F8` Live Shader & Material Studio**, and **`F6` Diagnostic Issue Reporter**.

---

## Repository Layout

```text
dist/Data/NVSE/Plugins/   Pre-built GodotBridge.dll (32-bit xNVSE plugin) + GodotBridge.ini.example
plugin/                   C++ source for GodotBridge.dll (Win32 Release, MSVC v143)
godot/                    Godot 4.7.2 Vulkan Forward+ project (scripts/, shaders/, tools/, overrides/)
tools/material_upgrade/   AI texture upscaling (SeedVR2) & PBR map (_n, _p, _r, _metal) generator
SEEDVR2/                  Drop folder for SeedVR2 .safetensors checkpoints from HuggingFace
docs/                     Wire protocol (PROTOCOL.md), architecture & roadmap
play.bat                  Launches Fallout: New Vegas via nvse_loader.exe
material_upgrade.bat      Sets up Python CUDA venv & opens the Material Upgrade GUI
cache_scene.bat           Pre-converts NIF models & BC1/BC3/BC4 GPU textures (resumable)
bake_lod.bat              Pre-bakes distant terrain LODs & merged HLOD object blocks
bake_interiors.bat        Pre-bakes VoxelGI bounced lighting for interior cells
```

---

## External Resources (HuggingFace & SeedVR2)

Large binary assets (AI-upscaled PBR texture packs, model caches, and multi-GB diffusion weights) are **not** stored in Git, also due to copyright.

### Option A — Download Pre-Built Resource Packs )

Download the mod's external resource archives from a source.

| Resource Pack                                                       | Where to Extract                                                                                                                                | Notes                                                                                                                                                                                                    |
| :------------------------------------------------------------------ | :---------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **AI-Upscaled PBR Texture Pack** (`overrides_textures.7z` / `.tar`) | `<repo>\godot\overrides\textures\` *(or pre-compressed `.res` pack into `%APPDATA%\Godot\app_userdata\FNV Godot Renderer\fnv_cache\upgraded\`)* | Contains SeedVR2-upscaled diffuse textures plus `_n` (normal), `_p` (height), `_r` (roughness), `_metal` (metalness), and `_material_upgrade.json`. Keep `.gdignore` inside `godot\overrides\textures\`. |
| **Pre-Baked World & GI Cache** *(optional)*                         | `%APPDATA%\Godot\app_userdata\FNV Godot Renderer\fnv_cache\`                                                                                    | Pre-built `models\`, `lod_bake\`, and `interior_gi\` for vanilla + DLCs so first launch has zero background conversion wait.                                                                             |

*(If you extract raw PNGs into `godot\overrides\textures\`, run `"<FNV>\Godot_v4.7.2-stable_win64_console.exe" --windowed --resolution 320x180 --path "<repo>\godot" -s res://tools/apply_texture_upgrades.gd` once to GPU-encode them into fast S3TC BC1/BC3/BC4 `.res` textures.)*

---

### Option B — Upscale & Generate PBR Maps Locally (`ComfyUI-SeedVR2_VideoUpscaler` + HuggingFace)

`tools\material_upgrade\material_upgrade.py` reads textures directly from your `Fallout New Vegas\Data` `.bsa` archives and loose mod folders (so any texture mods in your load order win automatically), upscales colour maps via **[numz/ComfyUI-SeedVR2_VideoUpscaler](https://github.com/numz/ComfyUI-SeedVR2_VideoUpscaler)** in **Standalone CLI mode**, and synthesizes PBR normal (`_n`), Frankot-Chellappa height (`_p`), roughness (`_r`), and metalness (`_metal`) maps.

#### 1. Clone `ComfyUI-SeedVR2_VideoUpscaler`
Clone the official SeedVR2 upscaler repository right into `<repo>\seedvr2_videoupscaler`:
```bat
cd <repo>
git clone https://github.com/numz/ComfyUI-SeedVR2_VideoUpscaler.git seedvr2_videoupscaler
```
*(No full ComfyUI server installation is required — `material_upgrade.py` invokes `seedvr2_videoupscaler\inference_cli.py` directly with `--color_correction lab`, wrap-padded seamless tiling, push-pull alpha de-fringing, and source-consistency checks.)*

#### 2. Download SeedVR2 Checkpoints from HuggingFace
Download the VAE + one DiT model matching your GPU's VRAM from **[huggingface.co/numz/SeedVR2_comfyUI](https://huggingface.co/numz/SeedVR2_comfyUI)** (or [ByteDance-Seed/SeedVR2-7B](https://huggingface.co/ByteDance-Seed/SeedVR2-7B)) and place them inside `<repo>\SEEDVR2\`:

1. **Required VAE** (all GPUs):
   - `SEEDVR2\ema_vae_fp16.safetensors` (~0.47 GB)
2. **DiT Model** (pick one for your VRAM):
   - **24 GB+ VRAM (RTX 3090 / 4090 / 5090)**: `SEEDVR2\seedvr2_ema_7b_fp16.safetensors` (~15.4 GB — maximum fidelity)
   - **12–16 GB VRAM**: `SEEDVR2\seedvr2_ema_7b_fp8_e4m3fn.safetensors` or `SEEDVR2\seedvr2_ema_3b_fp16.safetensors`
   - **8–12 GB VRAM**: `SEEDVR2\seedvr2_ema_3b_fp8_e4m3fn.safetensors` (or GGUF quantized variants)

#### 3. Run `material_upgrade.bat`
Double-click **`material_upgrade.bat`**.
- On first launch, it automatically creates `tools\venv` (Python 3.11–3.13 recommended) and installs CUDA PyTorch + `seedvr2_videoupscaler\requirements.txt`.
- **Full AI Upscale + PBR Generation**: Keep *"Upscale colour maps (SeedVR2)"* checked, select your DiT model and attention backend (`sageattn_2` / `flash_attn` / `sdpa`), and click **Start**. Runs are fully **resumable**.
- **Fast PBR-Maps-Only Mode (No AI Upscaling / CPU-Only)**: Uncheck *"Upscale colour maps (SeedVR2)"* to generate `_n` normal, `_r` roughness, `_p` height, and `_metal` metalness maps across all game/mod textures in minutes using multi-threaded CPU processing — **no SeedVR2 weights or high VRAM required!**

---

## Installation & Setup

### 1. Prerequisites
1. **Fallout: New Vegas** (`1.4.0.525` — Steam or GOG, English/standard executable) patched with the [FNV 4GB Patcher](https://www.nexusmods.com/newvegas/mods/62552).
2. **[xNVSE](https://github.com/xNVSE/NVSE/releases)** (`6.4.9` or newer) extracted into your *Fallout New Vegas* root directory (`nvse_loader.exe` next to `FalloutNV.exe`).
3. **[Godot Engine 4.7.2 Standard (Win64)](https://godotengine.org/download/)** — copy **both** executables into your *Fallout New Vegas* root folder:
   - `Godot_v4.7.2-stable_win64.exe`
   - `Godot_v4.7.2-stable_win64_console.exe`
4. A **Vulkan 1.2+ capable GPU** (NVIDIA RTX 20-series or newer / AMD RX 6000 or newer recommended).

### 2. Install the xNVSE Bridge Plugin
1. Copy `dist\Data\NVSE\Plugins\GodotBridge.dll` into:
   ```text
   <Fallout New Vegas>\Data\NVSE\Plugins\GodotBridge.dll
   ```
2. Copy `dist\Data\NVSE\Plugins\GodotBridge.ini.example` to:
   ```text
   <Fallout New Vegas>\Data\NVSE\Plugins\GodotBridge.ini
   ```
3. Edit `GodotBridge.ini` so `Project` points to this repository's `godot` directory:
   ```ini
   [Godot]
   Enabled=1
   Exe=Godot_v4.7.2-stable_win64.exe
   Project=C:\Path\To\FNVGodot\godot
   Borderless=1
   ```
4. Set *Fallout: New Vegas* to **Windowed** mode in `FalloutPrefs.ini` (`bFull Screen=0`) — `GodotBridge.dll` automatically manages borderless/windowed sizing and focus handoff.

### 3. Pre-Bake World Caches (Recommended, Run Once)
If you did not download a pre-baked `fnv_cache` from HuggingFace (or after changing landscape/mesh mods), run these scripts with the game closed (if your game is not in the default Steam directory, `set "FNV_DIR=D:\Games\Fallout New Vegas"` first):

1. **`cache_scene.bat`** — Converts NIF meshes (including Curved PN-Triangle rock/cliff remeshing) and GPU-compresses BSA textures into `%APPDATA%\Godot\app_userdata\FNV Godot Renderer\fnv_cache`. Resumable.
2. **`bake_lod.bat`** — Generates distant terrain LOD textures and merged 4x4-cell HLOD object meshes across all exterior worldspaces.
3. **`bake_interiors.bat`** *(optional, ~25 min)* — Pre-computes `VoxelGI` bounced indirect lighting for interior cells. Resumable.

> **Important**: All bake scripts intentionally open a tiny `320x180` window instead of `--headless` because Godot disables Vulkan Forward+ GPU texture compression and `VoxelGI` compute pipelines in headless mode.

### 4. Play!
Run **`play.bat`** (which automatically runs a one-time `--headless --import` to index Godot's `class_name` scripts on a fresh clone, then launches `nvse_loader.exe`).

> **Mod Organizer 2 / Vortex Users**: If you launch `nvse_loader.exe` directly through a mod manager instead of `play.bat`, run this one-time command after cloning so Godot generates `.godot\global_script_class_cache.cfg`:
> ```bat
> "<Fallout New Vegas>\Godot_v4.7.2-stable_win64_console.exe" --headless --import --path "<repo>\godot"
> ```

---

## In-Game Hotkeys

| Key | Action |
| :--- | :--- |
| **`F10`** | **Godot Graphics Options** — Quality presets (`Low` to `Extreme`), Windowed / Borderless toggle, Resolution & 3D Render Scale / **FSR 2.2** (HUD & menus stay crisp at native window resolution), Anti-Aliasing, Shadow quality, **Contact Shadows**, **Emissive Neon Lights**, **Cloud Shadows**, **Mojave Heat Haze**, **3D Desert Micro-Clutter**, GI/SSAO/SSR, and FPS HUD mode. Saved to `%APPDATA%\Godot\app_userdata\FNV Godot Renderer\graphics_options.json`. |
| **`F3`** | **Performance Overlay** — Cycles `Off` → `Compact` → `Detailed` (top-right FPS, rolling 5s **`1% Low` & `0.1% Low` FPS**, frametime `ms`, and live frametime graph). |
| **`F8`** | **Live Shader & Material Studio** — Edit `.gdshader` code, tweak uniforms, or preview original vs upgraded textures live in-game (saved to `godot\overrides\`). |
| **`F6`** | **Issue Reporter** — Captures `godot.png`, `screen.png`, `report.json` (camera, raycast-picked meshes, materials, nearby refs, lights), `scene_dump.txt`, and `GodotBridge.log` into `reports\<timestamp>\`. |
| **`F11`** | **Side-by-Side Comparison Shot** — Renders a single synchronized D3D9 frame alongside Godot and saves `<timestamp>_compare.png` into `screenshots\`. |

---

## Building `GodotBridge.dll` from Source (Optional)

1. Place the **[xNVSE](https://github.com/xNVSE/NVSE)** and **[JIP LN NVSE](https://github.com/jazzisparis/JIP-LN-NVSE)** headers under `<repo>\third_party\xnvse` and `<repo>\third_party\jipln`.
2. Build `Win32 Release` with Visual Studio 2022 (MSVC `v143` toolset):
   ```bat
   "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\MSBuild.exe" ^
     plugin\GodotBridge.vcxproj /p:Configuration=Release /p:Platform=Win32 /p:PlatformToolset=v143
   copy /Y plugin\Release\GodotBridge.dll "<Fallout New Vegas>\Data\NVSE\Plugins\GodotBridge.dll"
   ```

---
## Known issues: 

- Computers are broken
- Some parts glow that shouldn't.
- Loading lag / stuttering after changing scene
- Lightning issues

---
## Credits & Acknowledgements

- **[xNVSE Team](https://github.com/xNVSE/NVSE)** & **[jazzisparis (JIP LN NVSE)](https://github.com/jazzisparis/JIP-LN-NVSE)** — Script extender infrastructure and reverse-engineered Gamebryo/FalloutNV structures.
- **[Godot Engine](https://godotengine.org/)** — Godot 4.7 Vulkan Forward+ rendering engine.
- **[ComfyUI-SeedVR2_VideoUpscaler]**[(https://github.com/numz/ComfyUI-SeedVR2_VideoUpscaler) (Apache-2.0) and SeedVR2 diffusion weights hosted on HuggingFace.
