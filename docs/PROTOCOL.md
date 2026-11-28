# GodotBridge wire protocol (v1)

The game (the xNVSE plugin) listens on TCP `127.0.0.1:47800`. Godot connects as the client.
Each game frame produces one message. If the previous message is still unsent, the plugin skips
the frame (latest wins). All values are little-endian. Coordinates are Gamebryo world space
(Z-up, game units).

```
Message
  u32 magic      = 0x52424746 ("FGBR")
  u32 version    = 1
  u32 length     (bytes of payload)
  payload:
    u32 frameNo
    u8  isInterior, u8 hasCamera, u8 hasSun, u8 pad
    u32 cellFormID            (interior only, else 0)
    f32 camera[13]            NiTransform: rot[9] row-major, pos[3], scale
    f32 frustum[6]            left, right, top, bottom, near, far (view plane at distance 1)
    f32 sceneGraphFOV
    f32 sunDir[3]             world rot column 0 of TES->directionalLight
    f32 sunDiffuse[3], sunAmbient[3], sunFade
    u32 numDefs               refs first seen on this connection, or whose base/model changed
      { u32 refID, u32 baseFormID, u8 baseFormType, u16 pathLen, char path[pathLen] }  path relative to Data\Meshes
    u32 numRefs               every reference in the loaded cells this frame
      { u32 refID, f32 xf[13] (live NiNode world transform), u32 flags }
        flags bit0 = hidden/disabled, bit1 = transform came from REFR data (3D not loaded yet)
```

A reference that doesn't appear in a frame has been unloaded, and Godot frees it.
Godot can send bytes back to the plugin, but none are defined yet. The plugin drains and ignores them.
