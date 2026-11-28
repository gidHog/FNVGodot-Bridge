# FNV → Godot renderer: architecture and roadmap

## Architecture (Oblivion Remastered style: Gamebryo backend, Godot frontend)

```
FalloutNV.exe (32-bit, unmodified)                 Godot 4.7 (64-bit, separate process)
 ├─ all game logic, AI, scripts, havok, mods        ├─ FNVFileSystem: overrides > loose > BSAs (load order)
 ├─ xNVSE                                           ├─ NifLoader: NIF 20.2.0.7 → Node3D/ArrayMesh/materials
 └─ GodotBridge.dll ──TCP 127.0.0.1:47800──────────▶└─ bridge.gd: one Godot node per game reference,
      reads loaded cells, refs, live NiNode               camera/sun sync, model streaming
      transforms, camera, sun every frame
```

Why two processes: the game is 32-bit (with or without the 4GB patch) and Godot is 64-bit, so
Godot can't be loaded into the game process. Oblivion Remastered recompiled Gamebryo into UE5;
without the source code, mirroring the scene graph is the closest equivalent.

Why mods keep working: the game still decides what exists and where. Godot resolves every asset
path through the same loose-file and BSA priority as the game, so mod meshes and textures show up.
`godot/overrides/` sits above both and is where Godot-only replacements go.

## Status (2026-11-16)

Verified means checked against the running game with synchronized game/Godot captures
(`tools/capture_game.ps1` + `FNV_SCREENSHOT`).

| Area | Status |
|---|---|
| Protocol v2: tagged chunks, delta transforms, removals, latest-state coalescing | verified in-game |
| Static refs: NIF loading from BSAs/loose files, placement, camera + FOV | verified (NIF root transform is replaced by the ref placement, like the game) |
| Lights (ShadowSceneNode scene lights -> Omni/Spot), cell ambient, live fog | verified (25/25 lights match LIGH refs) |
| Doors, fans, animated activators (child-node transforms) | built, partially verified |
| Actors: skeleton from game bones, body/armor NIFs resolved from form IDs, skinning | verified (Doc Mitchell) |
| FaceGen: morphed face/eyes/mouth/hair from memory, skinned face, facemod detail texture, hair tint + real hairstyle texture | verified |
| Day/night: External_Emittance effects (light shafts) and window glass scale with sky sun color | built; shafts verified off at night |
| Texture swaps reported per ref (loaded texture != texture set) | built (none in Doc's house) |
| Exterior terrain (LAND heights/normals/colors, base texture per quad), sky colors | built + mock-tested, **not yet seen in-game** |
| Replace-view mode (F9: hide game 3D, color-key game window, Godot behind it) | built; HIDE3D verified to keep animation running; overlay not yet tested |
| Materials: modern PBR re-implementation of the FNV lit shaders (`shaders/fnv_lit.gdshaderinc`: spec mask -> roughness/specular, parallax occlusion, env mask reflections, glow, emittance; opaque/cutout/blend variants) + Godot SDFGI/SSIL/SSR/TAA | built, offline-verified |
| Creatures: body NIFs from TESCreature model list; all named nodes as bones | built, **not yet seen in-game** |
| Terrain placement from the land node's world transform (protocol LAND v2.1) | built, **not yet seen in-game** |
| NiTexturingProperty (older meshes), missing-texture warnings | built |
| Known visual gaps | Vit-o-Matic front panel wrong material; light shaft view-angle falloff; land texture layers; particles; water; LOD; creatures (no form-ID part names) |
| Known engine behaviour | the pause/ESC menu stops the main loop, so mirroring freezes while it is open |

## Next milestones (in order)

1. **In-game validation:** the interior has been checked. Still to do: walk an exterior (grid cells),
   and compare screenshots side by side with the game for handedness and per-ref offsets.
2. **Hide the game's own world rendering.** Keep the game's HUD and menus but stop it drawing the
   3D scene (cull `SceneGraph`/`objRoot`), so the GPU time goes to Godot.
3. **Presentation.** Either make the Godot window borderless and topmost with the game's HUD
   composited on top (capture the game's UI render target into shared memory), or the reverse:
   copy Godot's frame into the game's D3D9 back buffer through a shared texture (D3D9Ex + D3D11
   interop). This is the hardest open problem: menus, Pip-Boy and the HUD are all drawn by the
   game's renderer.
4. **Input.** Inputs come from the game window, since the game owns gameplay. Godot stays
   view-only.
5. **Lights.** Send NiPointLight/NiSpotLight from `ShadowSceneNode` (position, radius, color, fade)
   and the cell lighting template (ambient, directional, fog) → OmniLight3D, SpotLight3D,
   Environment.
6. **Sky and weather.** Send Sky colors, sun position, cloud textures, fog distances and image
   space (IMOD) values. Godot drives a sky shader and post-processing.
7. **Terrain.** Read the loaded cells' land data (`TESObjectLAND` height/normal/vertex color/texture
   layers), or the BTR/LOD meshes for distant land.
8. **Actors.** Per actor, send the bone world transforms from the live skeleton (the game animates
   them), body-part model paths, FaceGen head morphs and tints. Godot builds a Skeleton3D and
   skinned meshes (NiSkinInstance/NiSkinPartition).
9. **Animated/havok objects.** These already work through live root transforms. Child-node
   animation (doors, fans) needs per-node transforms for animated NIFs.
10. **Effects.** Particles (NiParticleSystem → GPUParticles3D), effect shaders, decals, water
    (WaterShaderProperty → Godot water shader), weapon muzzle flashes.
11. **LOD and distant objects** (`.dds` LOD textures, `_lod.nif`, `_far.nif`).
12. **Performance.** Move transport to shared memory, send only changed transforms, parse NIFs on
    WorkerThreadPool, and add a GDExtension NIF parser in C++.
