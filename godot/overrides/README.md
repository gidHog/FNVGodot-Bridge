# Godot overrides

Files here replace game assets **only in the Godot renderer**. The game and its mods still
decide which object is where; this folder decides how it looks. Paths mirror the game's Data folder.

| Put this here                                           | Effect                                       |
|---------------------------------------------------------|----------------------------------------------|
| `textures/architecture/strip/wall01.png` (or .dds/.jpg/.webp) | replaces `textures\architecture\strip\wall01.dds` |
| `materials/textures/architecture/strip/wall01.tres`     | replaces the whole material (shader, PBR maps, effects) for every mesh using that diffuse texture |
| `meshes/architecture/strip/wall01.tscn`                 | replaces the whole model with a Godot scene (particles, lights, anything) |

Lighting/post-processing: edit the `WorldEnvironment` and `Sun` nodes in `main.tscn`.
