# 3D Rendering, Collision & Asset Conditioning Guide

Citrine includes a complete 3D asset conditioning pipeline and runtime engine tailored for the PlayStation 2 Emotion Engine (EE), Vector Units, and Graphics Synthesizer (GS).

---

## 1. Asset Formats Overview

| Extension | Subsystem | Runtime Loader | Description |
| :--- | :--- | :--- | :--- |
| **`.cbt`** | 2D / UI / Sprites | `Texture.load("ui.cbt")`, `tex.sheet(cols, rows)` | GS CLUT4 / CLUT8 / RGBA32 swizzled texture |
| **`.cbf`** | Typography | `Font.load("body.cbf")` (`+ .cbt` atlas) | Kerning-aware bitmap font with `Left` / `Center` / `Right` alignment |
| **`.cbm`** | 3D Geometry | `Model.load("room.cbm")` | DMA-aligned 3D mesh with embedded submesh materials & textures |
| **`.ccol`** | 3D Collision | `Citrine::Collision3D::CollisionWorld3D.load("world.ccol")` | Compact 4-byte aligned binary AABB, OBB-Y, Cylinder, Sphere, Triangle & Trigger world |
| **`.vag`** | SPU2 SFX / Voice | `Citrine::Audio.load_sfx("hit.vag")` | Hardware 4-bit SPU2 ADPCM sample (`Sound#duration` inspected in hardware) |
| **`.cas`** | SPU2 Stream | `Citrine::Audio.play_music("bgm.cas", loop: true)` | 2,048-byte sector-interleaved stereo SPU2 ADPCM optical stream (`S.IRX`) |
| **`.cvf`** | FMV Video | `VideoStream.open("intro.cvf")` | Sector-interleaved GS video + SPU2 ADPCM stream |

---

## 2. 2D SpriteSheets, Fonts & Controller UI Navigation

### SpriteSheets (`Texture#sheet`)
```crystal
icons = Texture.load("global/icons.cbt").sheet(cols: 4, rows: 2)
icons.draw(frame: 3, x: 320, y: 224, width: 64, height: 64, centered: true)
```

### Bitmap Fonts & Alignment (`Font#draw_centered`)
```crystal
font = Font.load("global/ui_font.cbf")
font.draw_centered("PAUSED", x: 320, y: 60, scale: 1.5_f32, tint: Color::White)
font.draw_right("100%", x: 580, y: 140, scale: 1.0_f32, tint: Color::Yellow)
```

### DualShock 2 Menu & Grid Focus (`UI::Nav` & `UI::FocusGrid`)
```crystal
require "citrine/ui"

grid = Citrine::UI::FocusGrid.new(cols: 3, rows: 4, wrap: true)

# Inside update(dt):
grid.update # Handles D-Pad + Left Analog edge-triggered navigation!
if Citrine::UI::Nav.confirm?
  puts "Selected cell #{grid.index} (col=#{grid.col}, row=#{grid.row})"
end
```

---

## 3. 3D Graphics, GS Blending, Fog & Billboards

```crystal
require "citrine/gl"
require "citrine/billboard3d"
require "citrine/particles3d"

# Optional crisp PS2/retro nearest-neighbor sampling across all 3D & 2D draws:
Citrine::GL.force_nearest_filter(true)

# Hardware per-vertex GS Fog:
Citrine::GL.enable_fog(near: 12.0_f32, far: 55.0_f32, color: Color.new(220, 225, 235))

# Inside begin_mode_3d(camera):
room_model.draw(Vector3.zero)

# Camera-facing or Y-axis locked 3D sprites:
Citrine::Billboard3D.draw_y(tree_tex, Vector3.new(4.0_f32, 0.0_f32, -8.0_f32), width: 2.0_f32, height: 3.5_f32)
```

Citrine supports all **8 hardware GS `ALPHA_1` 3D blend modes** via `Citrine::GL.blend_mode(BlendMode3D::...)` (`Opaque`, `Alpha`, `Additive`, `Subtractive`, `Multiply`, `Screen`, `FixedAlpha`, and `Premultiplied`), plus depth-write toggling (`GL.depth_mask(false)`) for translucent geometry and thought bubbles.

---

## 4. 3D Collision (`CollisionWorld3D`), Raycasting & `FPSController3D`

Bake static colliders, triangles, and named trigger volumes offline with `Citrine::Importers::CollisionBaker` into a `.ccol` file, then load and query it with zero per-frame heap allocations:

```crystal
require "citrine/collision3d"
require "citrine/fps"

world  = Citrine::Collision3D::CollisionWorld3D.load("r01/world.ccol")
player = Citrine::FPS::FPSController3D.new(position: Vector3.new(0.0_f32, 1.7_f32, 4.0_f32))

# Inside update(dt):
player.update(dt, world)

# Named trigger volume check (FNV-1a 32-bit hash lookup in CCOL):
if world.point_in_trigger?(player.position, "exit_door")
  state.next_room = 2
end

# Look-ray interaction check:
hit = world.raycast(player.eye_position, player.forward, max_dist: 3.0_f32, include_triggers: true)
if hit.hit && Citrine::Input.pressed?(Button::Cross)
  # Interact with hit.collider_index / hit.user_id
end
```

---

## 5. Managed VFS & Structured Binary Files (`Citrine::FS`)

Read arbitrary custom level data, keyframe tracks, or configuration files from `.PAK` archives or `cdrom0:` with zero raw pointers:

```crystal
require "citrine/fs"

reader = Citrine::FS.open_reader("r30/timeline.cseq")
if reader.magic?(0x51455343_u32) # "CSEQ"
  version     = reader.read_u16
  track_count = reader.read_u16
  duration    = reader.read_f32
end
```
