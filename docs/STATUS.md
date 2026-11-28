# FNV → Godot renderer: status check (2026-11-17)

Legend: **done** = built and seen working in-game · **built** = implemented, tested offline/with the
mock only · **missing** = not implemented.

## Game shader families vs. Godot

| Game family (Data\Shaders) | What it draws | Godot |
|---|---|---|
| SLS, SLS1S, SM3LL, PAR | lit objects, parallax | built (`fnv_lit*`; parallax via height map) |
| SKIN, HAIR | actors | done (face/skin via lit, `fnv_hair`) |
| NOLIGHT | glows, light shafts, fire cards | built (`fnv_effect*`, falloff ported from NOLIGHT004-007) |
| GRASS | grass | built (per-layer grass, TallGrass texture) |
| WATER | water | built (`fnv_water`: exterior per cell + interiors) |
| DISTLOD | distant terrain | built (LOD tiles, matte) |
| TILE | UI | built (tile mirror, atlases, cursor) |
| SKY*, SKYCLOUDS | sky, clouds | built (colors + 4 cloud layers); **missing**: sun disc/glare, stars, moons |
| PRECIP | rain / snow | built (Godot rain/snow/lightning from the WTHR record; 2 rainy weathers in this load order, from the DLCs) |
| BOLT | lightning / Tesla arcs | weather lightning built; **missing**: Tesla coil / Tesla weapon arcs (runtime data captured by plugin, not ported) |
| BEAM | beam effects | **missing** (runtime-generated; plugin captures data) |
| PARTICLE | effect-shader particles (EFSH on actors) | **missing** |
| GDECAL | decals (blood, bullet holes, scorch) | **missing** |
| VolumetricFog | fog volumes | **missing** |
| DISTTREE, STLEAF/STB/STFROND | distant tree billboards, SpeedTree | **missing** (distant trees not drawn) |
| SM (shadow maps) | shadows | replaced by Godot shadows |
| IS* (image space) | post effects | partial, see below |

## Image space (post-processing)

| Effect | Godot |
|---|---|
| Color grading (IMGS cinematic) | built (per worldspace) |
| Bloom/glow | built (Godot glow) |
| HDR eye adaptation (ISHDR*) | **missing** (Godot auto-exposure not enabled) |
| Image-space modifiers (IMAD: hit flash, drugs, radiation, low health, night vision, sunglare) | **missing** |
| Depth of field (VATS, scopes, menus), motion blur, menu background blur | **missing** |
| VATS scan effect, Stealth Boy refraction, TV/noise | **missing** |
| Sun beams / god rays | **missing** |
| Water ripples (rain, wading) | **missing** |
| Underwater fog | built (camera below a water surface -> dense teal fog) |
| Moonlight / moon shadows | built (night light comes from the moon side, cool tint, soft shadows) |

## Gameplay rendering

| Feature | Status |
|---|---|
| First-person arms and weapon | built: plugin streams PlayerCharacter::node1stPerson (raw geometry + skin + bones) as pseudo-actor 0xFF000014; Godot draws it in its own pass (layer 20, 55 deg viewmodel FOV, never clips) - mock-tested with a weapon model, not yet in-game |
| 3D Pip-Boy on the wrist | built: Pip-Boy model via the 1st-person pass; plugin flags open Pip-Boy menus (Stats/Inventory/Map); the mirrored UI renders into a viewport shown on the 'pipboyscreen' mesh (`fnv_pipboy_screen.gdshader`, tunable in F8). Mock-tested, not in-game |
| Pip-Boy light | should come through the mirrored scene lights; not verified |
| Local map (game renders it top-down; our world is culled) | **missing** - likely blank |
| Muzzle flashes, projectiles, impacts | partly (projectiles/explosions as mirrored refs + particles); not verified |
| Actor effect shaders (plasma goo, burn, cloak glows) | **missing** |
| Dismemberment, blood decals | **missing** |
| FaceGen head-shape morphs (.egm/.tri) | **missing** (FaceGen textures done) |
| Animated textures: NiFlipController, texture-transform controllers | partial (UV scroll only) |
| Light flicker/pulse controllers, neon flicker | **missing** |
| Intro videos (Bink) | **missing** (black while they play) |
| Fonts (Monofonto etc.) | stand-in system font |

## Engine / integration

| Item | Status |
|---|---|
| nvse_loader alone starts Godot over the game window | built (placed by plugin thread) |
| Clicking out of the window (mouse is held by DirectInput) | **missing** (Alt+Tab) |
| Exit crash in xNVSE | built workaround (process ends cleanly) |
| Model cache / background building | built |
| F6 issue reports, F8 live replacement (shaders, textures, materials, objects, game-shader catalog) | built |

## Known bugs (from reports, still open)

- Porch NPC missing (exterior persistent refs), NPC definition churn (bone count 82/83).
- Ammo count / HUD messages: should now come through the tile UI - unverified.

## Not yet seen in-game (built since the last in-game check)

Particle fix (correct NiParticlesData offsets + flipbooks), effect falloff, water, per-layer grass,
grass texture, LOD textures, UI atlases + glow, cursor, weather FX, F8 window, auto-start/placement.
