# ==============================================================================
# Advanced Showcase 30: 64-Light Real-Time, Baked-Shadow & Hybrid Lighting Lab
# ==============================================================================
# Demonstrates the `Citrine::Lighting` 3D subsystem (`require "citrine/lighting"`)
# powered by the bare-metal MIPS R5900 + COP1 FPU multi-light shading & world-AABB
# light-culling kernel (`Citrine_ShadeMeshLights`):
#
#   - Scales up to `MAX_LIGHTS = 64` simultaneous custom colored lights in one scene:
#       * Light 0     : Interactive Custom User Light (`Point` / `Spot` / `Directional`,
#                       custom colors, radius/intensity tuning)
#       * Lights 1..12: Static Architectural Lights (Moonlight Directional + 8 Flickering
#                       Wall Torches + 3 Colored Altar/Alcove Spotlights)
#       * Lights 13..63: Dynamic Sweeping Guard Spotlights & 47 Orbiting Colored
#                       Firefly Point Lights weaving through the colonnade!
#   - 5 Live Lighting Modes (`L1 / R1`):
#       1. `REALTIME`  — All active lights (up to 64/64) + Blinn-Phong x^16 specular
#       2. `BAKED`     — Precomputed static lightmap + raycast pillar/chest shadows + AO
#                        running at `0 us/frame` steady-state EE CPU cost!
#       3. `HYBRID`    — `0 us` Baked GI/cast shadows + real-time dynamic lights & user light
#       4. `CEL-TOON`  — 3-band quantized anime/cel shading + crisp toon rim highlights
#       5. `HEATMAP`   — Per-vertex overlapping light-volume density diagnostic
#   - Live Re-Bake (`Triangle`) whenever you cycle the 4 scene color themes (`Select`)!
#   - All animations & camera motion scaled strictly by `Citrine.delta_time`.
# ==============================================================================

require "citrine"
require "citrine/draw3d"
require "citrine/gl"
require "citrine/lighting"

include Citrine

Citrine.init_window(640, 448, "PS2 64-Light Real-Time & Baked Lighting Lab")

# ------------------------------------------------------------------------------
# 1. Helper: Ground & Center Imported CC0-1.0 Models
# ------------------------------------------------------------------------------
def ground_imported_model!(mdl : Model, target_height : Float32) : Float32
  min_x = 99999.0_f32; min_y = 99999.0_f32; min_z = 99999.0_f32
  max_x = -99999.0_f32; max_y = -99999.0_f32; max_z = -99999.0_f32
  found = false

  mi = 0
  while mi < mdl.meshes.size
    verts = mdl.meshes[mi].vertices
    vi = 0
    while vi + 2 < verts.size
      vx = verts[vi]; vy = verts[vi + 1]; vz = verts[vi + 2]
      if !found
        min_x = vx; max_x = vx; min_y = vy; max_y = vy; min_z = vz; max_z = vz
        found = true
      else
        min_x = vx if vx < min_x; max_x = vx if vx > max_x
        min_y = vy if vy < min_y; max_y = vy if vy > max_y
        min_z = vz if vz < min_z; max_z = vz if vz > max_z
      end
      vi += 3
    end
    mi += 1
  end

  if found
    cx = (min_x + max_x) * 0.5_f32
    cz = (min_z + max_z) * 0.5_f32
    mi = 0
    while mi < mdl.meshes.size
      mdl.meshes[mi].translate!(-cx, -min_y, -cz)
      mi += 1
    end
  end

  span_y = max_y - min_y
  span_y = 1.0_f32 if !found || span_y < 0.05_f32
  target_height / span_y
end

# Unique shallow clone of a loaded `Model` sharing immutable geometry (`vertices`, `normals`,
# `texcoords`, `indices`, `bounds`) while giving each placed prop instance its own independent
# `Mesh#colors` (`COLOR_0`) & `baked_rgb` vertex lightmap buffer!
def clone_model_for_lighting(src : Model, tag : String) : Model
  new_meshes = [] of Mesh
  mi = 0
  while mi < src.meshes.size
    sm = src.meshes[mi]
    ccopy = Array(UInt8).new((sm.vertices.size // 3) * 4, 255_u8)
    cm = Mesh.new("#{tag}_#{mi}", sm.material_index)
    cm.vertices = sm.vertices
    cm.normals = sm.normals
    cm.texcoords = sm.texcoords
    cm.colors = ccopy
    cm.indices = sm.indices
    cm.bounds = sm.bounds
    new_meshes << cm
    mi += 1
  end

  new_mats = [] of Material
  mi = 0
  while mi < src.materials.size
    om = src.materials[mi]
    nm = Material.new(
      texture: om.texture,
      color: om.color,
      cull_mode: om.cull_mode,
      blend_mode: om.blend_mode,
      alpha_cutoff: om.alpha_cutoff,
      unlit: true
    )
    new_mats << nm
    mi += 1
  end

  new_mm = [] of Int32
  mi = 0
  while mi < src.mesh_materials.size
    new_mm << src.mesh_materials[mi]
    mi += 1
  end

  Model.new(tag, new_meshes, new_mats, new_mm)
end

# Builds a vertical wall `Mesh` facing `+Z` (`nx=0, ny=0, nz=+1`) with `cols x rows` subdivisions
def build_subdivided_wall(width : Float32, height : Float32, cols : Int32, rows : Int32, uv_u : Float32, uv_v : Float32) : Mesh
  verts = [] of Float32
  norms = [] of Float32
  uvs = [] of Float32
  cols_arr = [] of UInt8
  idxs = [] of UInt16

  hw = width * 0.5_f32
  r = 0
  while r <= rows
    vf = r.to_f32 / rows.to_f32
    y = vf * height
    c = 0
    while c <= cols
      uf = c.to_f32 / cols.to_f32
      x = -hw + uf * width
      verts << x; verts << y; verts << 0.0_f32
      norms << 0.0_f32; norms << 0.0_f32; norms << 1.0_f32
      uvs << (uf * uv_u); uvs << ((1.0_f32 - vf) * uv_v)
      cols_arr << 255_u8; cols_arr << 255_u8; cols_arr << 255_u8; cols_arr << 255_u8
      c += 1
    end
    r += 1
  end

  stride = cols + 1
  r = 0
  while r < rows
    c = 0
    while c < cols
      i0 = (r * stride + c).to_u16
      i1 = (i0.to_i32 + 1).to_u16
      i2 = ((r + 1) * stride + c).to_u16
      i3 = (i2.to_i32 + 1).to_u16
      idxs << i0; idxs << i1; idxs << i2
      idxs << i1; idxs << i3; idxs << i2
      c += 1
    end
    r += 1
  end

  bb = BoundingBox.new(Vector3.new(-hw, 0.0_f32, -0.05_f32), Vector3.new(hw, height, 0.05_f32))
  wm = Mesh.new("subdiv_wall", 0)
  wm.vertices = verts
  wm.normals = norms
  wm.texcoords = uvs
  wm.colors = cols_arr
  wm.indices = idxs
  wm.bounds = bb
  wm
end

# Generates a soft radial-glow 32x32 RGBA32 sprite texture (`0x00..0x80` PS2 GS alpha) for 3D light flares
def build_radial_flare_texture : Texture
  pix = Pointer(UInt32).malloc(32 * 32, 0_u32)
  y = 0
  while y < 32
    dy = (y.to_f32 - 15.5_f32) / 15.5_f32
    x = 0
    while x < 32
      dx = (x.to_f32 - 15.5_f32) / 15.5_f32
      d2 = dx * dx + dy * dy
      if d2 < 1.0_f32
        fall = 1.0_f32 - d2
        glow = fall * fall
        gs_a = (glow * 120.0_f32).to_i32.clamp(0, 128).to_u32
        core = (glow * 90.0_f32).to_i32
        ch = (165 + core).clamp(0, 255).to_u32
        pix[y * 32 + x] = (gs_a << 24) | (ch << 16) | (ch << 8) | ch
      end
      x += 1
    end
    y += 1
  end
  Texture.create_rgba32(32, 32, pix, bilinear: true)
end

# ------------------------------------------------------------------------------
# 2. Load CC0-1.0 Architecture & Props + Register `LitTarget`s and `Occluder`s
# ------------------------------------------------------------------------------
tex_tile = Texture.load("assets/textures/ornate_tile.png")
tex_bricks = Texture.load("assets/textures/stone_bricks.png")
tex_flare = build_radial_flare_texture

proto_pillar = Model.load("assets/models/pillar.obj")
sc_pillar = ground_imported_model!(proto_pillar, 3.65_f32)

proto_torch = Model.load("assets/models/torch_lit.obj")
sc_torch = ground_imported_model!(proto_torch, 0.95_f32)

proto_chest = Model.load("assets/models/chest.obj")
sc_chest = ground_imported_model!(proto_chest, 1.02_f32)

proto_barrel = Model.load("assets/models/barrel_small.obj")
sc_barrel = ground_imported_model!(proto_barrel, 0.96_f32)

proto_table = Model.load("assets/models/table_medium.obj")
sc_table = ground_imported_model!(proto_table, 0.95_f32)

proto_knight = Model.load("assets/models/knight.glb")
sc_knight = ground_imported_model!(proto_knight, 2.05_f32)

lit_targets = [] of Lighting::LitTarget
occluders = [] of Lighting::Occluder

# 4 Quadrant 8m x 8m Subdivided Floor Tiles (12x12 each = 676 vertices total)
# Partitioning into 4 quadrants lets `Citrine_ShadeMeshLights` World-AABB cull ~75% of distant point lights!
quad_offsets = [
  Vector3.new(-4.0_f32, 0.0_f32, -4.0_f32),
  Vector3.new(4.0_f32, 0.0_f32, -4.0_f32),
  Vector3.new(-4.0_f32, 0.0_f32, 4.0_f32),
  Vector3.new(4.0_f32, 0.0_f32, 4.0_f32),
]
qi = 0
while qi < 4
  q_mesh = Lighting.gen_subdivided_plane(8.0_f32, 8.0_f32, 12, 12, 4.0_f32, 4.0_f32)
  q_mdl = Model.new("hall_floor_q#{qi}", [q_mesh], [Material.new(texture: tex_tile, color: Color::White, unlit: true)], [0])
  lit_targets << Lighting::LitTarget.new(q_mdl, quad_offsets[qi], 0.0_f32, 1.0_f32)
  qi += 1
end

# Subdivided rear masonry wall & left/right alcove walls
back_wall_mesh = build_subdivided_wall(16.0_f32, 4.4_f32, 18, 6, 8.0_f32, 2.2_f32)
mdl_back_wall = Model.new("back_wall", [back_wall_mesh], [Material.new(texture: tex_bricks, color: Color::White, unlit: true)], [0])
lit_targets << Lighting::LitTarget.new(mdl_back_wall, Vector3.new(0.0_f32, 0.0_f32, -7.8_f32), 0.0_f32, 1.0_f32)

left_wall_mesh = build_subdivided_wall(16.0_f32, 4.4_f32, 18, 6, 8.0_f32, 2.2_f32)
mdl_left_wall = Model.new("left_wall", [left_wall_mesh], [Material.new(texture: tex_bricks, color: Color::White, unlit: true)], [0])
lit_targets << Lighting::LitTarget.new(mdl_left_wall, Vector3.new(-7.8_f32, 0.0_f32, 0.0_f32), 1.5707963_f32, 1.0_f32)

right_wall_mesh = build_subdivided_wall(16.0_f32, 4.4_f32, 18, 6, 8.0_f32, 2.2_f32)
mdl_right_wall = Model.new("right_wall", [right_wall_mesh], [Material.new(texture: tex_bricks, color: Color::White, unlit: true)], [0])
lit_targets << Lighting::LitTarget.new(mdl_right_wall, Vector3.new(7.8_f32, 0.0_f32, 0.0_f32), -1.5707963_f32, 1.0_f32)

# 6 Grand Colonnade Pillars (casting dramatic baked diagonal shadows onto the hall floor!)
pillar_xs = [-3.4_f32, 3.4_f32, -3.4_f32, 3.4_f32, -3.4_f32, 3.4_f32]
pillar_zs = [-4.2_f32, -4.2_f32, -0.4_f32, -0.4_f32, 3.4_f32, 3.4_f32]
pi = 0
while pi < 6
  px = pillar_xs[pi]
  pz = pillar_zs[pi]
  p_mdl = clone_model_for_lighting(proto_pillar, "pillar_#{pi}")
  lit_targets << Lighting::LitTarget.new(p_mdl, Vector3.new(px, 0.0_f32, pz), 0.0_f32, sc_pillar)
  occluders << Lighting::Occluder.box(
    Vector3.new(px - 0.52_f32, 0.0_f32, pz - 0.52_f32),
    Vector3.new(px + 0.52_f32, 3.65_f32, pz + 0.52_f32)
  )
  pi += 1
end

# Central Banquet Table + Golden Altar Chest + Foreground Chest + Armored Knight + 4 Barrels
tbl_mdl = clone_model_for_lighting(proto_table, "hall_table")
lit_targets << Lighting::LitTarget.new(tbl_mdl, Vector3.new(0.0_f32, 0.0_f32, -2.2_f32), 0.0_f32, sc_table)
occluders << Lighting::Occluder.box(Vector3.new(-0.95_f32, 0.0_f32, -2.85_f32), Vector3.new(0.95_f32, 0.95_f32, -1.55_f32))

ch0 = clone_model_for_lighting(proto_chest, "chest_gold_0")
ch0.materials[0].color = Color.new(255, 220, 128, 255) if ch0.materials.size > 0
lit_targets << Lighting::LitTarget.new(ch0, Vector3.new(0.0_f32, 0.0_f32, -5.4_f32), 0.0_f32, sc_chest * 1.06_f32)
occluders << Lighting::Occluder.box(Vector3.new(-0.62_f32, 0.0_f32, -5.92_f32), Vector3.new(0.62_f32, 1.08_f32, -4.88_f32))

ch1 = clone_model_for_lighting(proto_chest, "chest_1")
lit_targets << Lighting::LitTarget.new(ch1, Vector3.new(1.55_f32, 0.0_f32, 1.55_f32), -0.45_f32, sc_chest)
occluders << Lighting::Occluder.box(Vector3.new(0.98_f32, 0.0_f32, 1.05_f32), Vector3.new(2.12_f32, 0.98_f32, 2.05_f32))

kn0 = clone_model_for_lighting(proto_knight, "knight_0")
lit_targets << Lighting::LitTarget.new(kn0, Vector3.new(-1.45_f32, 0.0_f32, -1.15_f32), 0.38_f32, sc_knight)
occluders << Lighting::Occluder.sphere(Vector3.new(-1.45_f32, 1.02_f32, -1.15_f32), 0.68_f32)

barrel_xs = [-5.8_f32, 5.8_f32, -5.8_f32, 5.8_f32]
barrel_zs = [-3.2_f32, -3.2_f32, 1.8_f32, 1.8_f32]
bi = 0
while bi < 4
  bx = barrel_xs[bi]; bz = barrel_zs[bi]
  b_mdl = clone_model_for_lighting(proto_barrel, "barrel_#{bi}")
  lit_targets << Lighting::LitTarget.new(b_mdl, Vector3.new(bx, 0.0_f32, bz), bi.to_f32 * 0.7_f32, sc_barrel)
  occluders << Lighting::Occluder.sphere(Vector3.new(bx, 0.55_f32, bz), 0.52_f32)
  bi += 1
end

# 8 Static Wall Sconce Torch Models (unlit warm tint so flames stay bright)
torch_positions = [
  Vector3.new(-4.8_f32, 2.05_f32, -7.45_f32),
  Vector3.new(0.0_f32, 2.25_f32, -7.45_f32),
  Vector3.new(4.8_f32, 2.05_f32, -7.45_f32),
  Vector3.new(-7.45_f32, 2.05_f32, -3.6_f32),
  Vector3.new(-7.45_f32, 2.05_f32, 1.8_f32),
  Vector3.new(7.45_f32, 2.05_f32, -3.6_f32),
  Vector3.new(7.45_f32, 2.05_f32, 1.8_f32),
  Vector3.new(0.0_f32, 1.15_f32, -2.2_f32),
]

# ------------------------------------------------------------------------------
# 3. Configure `Lighting::Rig` With All `64 / 64` Custom Colored Lights!
# ------------------------------------------------------------------------------
def user_palette_color(idx : Int32) : Color
  case idx
  when 0 then Color.new(255, 250, 235, 255)
  when 1 then Color.new(70, 235, 255, 255)
  when 2 then Color.new(255, 198, 65, 255)
  when 3 then Color.new(255, 78, 225, 255)
  when 4 then Color.new(75, 255, 145, 255)
  else        Color.new(255, 75, 75, 255)
  end
end

def user_palette_name(idx : Int32) : String
  case idx
  when 0 then "Pure White"
  when 1 then "Cyber Cyan"
  when 2 then "Solar Gold"
  when 3 then "Arcane Pink"
  when 4 then "Emerald"
  else        "Crimson"
  end
end

def theme_name(idx : Int32) : String
  case idx
  when 0 then "Cathedral & Prismatic"
  when 1 then "Cyber Neon Rave"
  when 2 then "Fire & Frost Dualism"
  else        "64-Spectrum Rainbow"
  end
end

def firefly_color(idx : Int32, theme : Int32) : Color
  if theme == 1
    case idx & 3
    when 0 then Color.new(55, 245, 255, 255)
    when 1 then Color.new(255, 55, 215, 255)
    when 2 then Color.new(135, 95, 255, 255)
    else        Color.new(55, 255, 165, 255)
    end
  elsif theme == 2
    (idx & 1) == 0 ? Color.new(255, 125, 42, 255) : Color.new(72, 195, 255, 255)
  else
    case idx % 6
    when 0 then Color.new(255, 95, 95, 255)
    when 1 then Color.new(255, 195, 65, 255)
    when 2 then Color.new(95, 255, 135, 255)
    when 3 then Color.new(75, 225, 255, 255)
    when 4 then Color.new(155, 115, 255, 255)
    else        Color.new(255, 105, 215, 255)
    end
  end
end

def apply_scene_theme!(rig : Lighting::Rig, theme : Int32, torch_pos : Array(Vector3)) : Nil
  if theme == 0
    rig.set_hemisphere(Color.new(34, 46, 78, 255), Color.new(18, 14, 22, 255))
    rig.set_light_color(1, Color.new(148, 178, 255, 255), 0.52_f32)
  elsif theme == 1
    rig.set_hemisphere(Color.new(26, 18, 58, 255), Color.new(10, 26, 38, 255))
    rig.set_light_color(1, Color.new(190, 95, 255, 255), 0.45_f32)
  elsif theme == 2
    rig.set_hemisphere(Color.new(24, 44, 72, 255), Color.new(38, 18, 12, 255))
    rig.set_light_color(1, Color.new(120, 195, 255, 255), 0.55_f32)
  else
    rig.set_hemisphere(Color.new(32, 36, 52, 255), Color.new(18, 20, 28, 255))
    rig.set_light_color(1, Color.new(225, 230, 255, 255), 0.42_f32)
  end

  # Update 8 static torches (Lights 2..9)
  ti = 0
  while ti < 8
    lid = 2 + ti
    tcol = if theme == 0
             Color.new(255, 168, 72, 255)
           elsif theme == 1
             (ti & 1) == 0 ? Color.new(55, 240, 255, 255) : Color.new(255, 60, 210, 255)
           elsif theme == 2
             torch_pos[ti].x < 0.0_f32 ? Color.new(255, 115, 38, 255) : Color.new(70, 195, 255, 255)
           else
             firefly_color(ti, 3)
           end
    rig.set_light_color(lid, tcol, 0.85_f32)
    ti += 1
  end

  # Update 3 static architectural ceiling spotlights (Lights 10..12)
  if theme == 1
    rig.set_light_color(10, Color.new(255, 65, 220, 255), 1.45_f32)
    rig.set_light_color(11, Color.new(55, 245, 255, 255), 1.35_f32)
    rig.set_light_color(12, Color.new(145, 95, 255, 255), 1.35_f32)
  elsif theme == 2
    rig.set_light_color(10, Color.new(255, 190, 95, 255), 1.45_f32)
    rig.set_light_color(11, Color.new(255, 95, 35, 255), 1.40_f32)
    rig.set_light_color(12, Color.new(65, 195, 255, 255), 1.40_f32)
  else
    rig.set_light_color(10, Color.new(255, 215, 110, 255), 1.45_f32)
    rig.set_light_color(11, Color.new(85, 195, 255, 255), 1.35_f32)
    rig.set_light_color(12, Color.new(255, 95, 145, 255), 1.35_f32)
  end

  # Update dynamic lights 13..63 (focused jewel-toned pools so 64 simultaneous lights stay rich & crisp!)
  di = 13
  while di < 64
    rig.set_light_color(di, firefly_color(di, theme), di < 17 ? 1.15_f32 : 0.72_f32)
    di += 1
  end
  nil
end

rig = Lighting::Rig.new

# Light 0: Custom User Light (Point / Spot / Directional, dynamic!)
rig.add_point(Vector3.new(0.0_f32, 1.85_f32, 1.0_f32), Color.new(70, 235, 255, 255), 1.45_f32, 7.5_f32, static: false, specular: 1.25_f32)
rig.set_light_cone(0, 14.0_f32, 26.0_f32)

# Light 1: Static Diagonal Moonlight Directional Key (casts crisp diagonal pillar shadows in Bake!)
rig.add_directional(Vector3.new(0.58_f32, 0.72_f32, 0.38_f32), Color.new(148, 178, 255, 255), 0.52_f32, static: true, specular: 0.75_f32)

# Lights 2..9: 8 Static Wall & Table Torches
ti = 0
while ti < 8
  rig.add_point(torch_positions[ti], Color.new(255, 168, 72, 255), 0.85_f32, 5.2_f32, static: true, specular: 0.70_f32)
  ti += 1
end

# Lights 10..12: 3 Static Architectural Ceiling Spotlights (Altar + Left/Right Alcoves)
rig.add_spot(
  Vector3.new(0.0_f32, 4.1_f32, -5.2_f32),
  Vector3.new(0.0_f32, -1.0_f32, -0.05_f32),
  Color.new(255, 215, 110, 255),
  1.85_f32, 9.5_f32, 15.0_f32, 28.0_f32, static: true
)
rig.add_spot(
  Vector3.new(-5.2_f32, 3.9_f32, -0.6_f32),
  Vector3.new(0.25_f32, -0.95_f32, 0.0_f32),
  Color.new(85, 195, 255, 255),
  1.60_f32, 9.0_f32, 16.0_f32, 30.0_f32, static: true
)
rig.add_spot(
  Vector3.new(5.2_f32, 3.9_f32, -0.6_f32),
  Vector3.new(-0.25_f32, -0.95_f32, 0.0_f32),
  Color.new(255, 95, 145, 255),
  1.60_f32, 9.0_f32, 16.0_f32, 30.0_f32, static: true
)

# Lights 13..16: 4 Dynamic Sweeping Colored Guard Spotlights
si = 0
while si < 4
  sx = (si & 1) == 0 ? -2.8_f32 : 2.8_f32
  sz = si < 2 ? -3.0_f32 : 2.2_f32
  rig.add_spot(
    Vector3.new(sx, 3.65_f32, sz),
    Vector3.new(0.0_f32, -0.92_f32, 0.25_f32),
    firefly_color(13 + si, 0),
    1.55_f32, 9.5_f32, 14.0_f32, 26.0_f32, static: false
  )
  si += 1
end

# Lights 17..63: 47 Dynamic Orbiting Multi-Color Firefly Point Lights (Total = 64 / 64 MAX_LIGHTS!)
fi = 17
while fi < 64
  rig.add_point(
    Vector3.new(0.0_f32, 1.2_f32, 0.0_f32),
    firefly_color(fi, 0),
    0.72_f32, 2.20_f32, static: false, specular: 0.45_f32
  )
  fi += 1
end

apply_scene_theme!(rig, 0, torch_positions)
# Bake initial static lightmap + raycast pillar/chest/knight shadows + hemisphere AO!
rig.bake!(lit_targets, occluders)

# ------------------------------------------------------------------------------
# 4. Mode Labels, Dynamic Swarm Updater & HUD
# ------------------------------------------------------------------------------
def mode_header_title(m : Lighting::ShadingMode) : String
  case m
  when Lighting::ShadingMode::Realtime then "30 // PS2 LIGHTING - 1: REAL-TIME (64 LIGHTS)"
  when Lighting::ShadingMode::Baked    then "30 // PS2 LIGHTING - 2: BAKED SHADOWS (0 us CPU)"
  when Lighting::ShadingMode::Hybrid   then "30 // PS2 LIGHTING - 3: HYBRID (BAKED + DYNAMIC)"
  when Lighting::ShadingMode::CelToon  then "30 // PS2 LIGHTING - 4: CEL-TOON MULTI-LIGHT"
  else                                      "30 // PS2 LIGHTING - 5: LIGHT DENSITY HEATMAP"
  end
end

def mode_tab_short(idx : Int32) : String
  case idx
  when 0 then "1:REALTIME"
  when 1 then "2:BAKED 0us"
  when 2 then "3:HYBRID"
  when 3 then "4:CEL-TOON"
  else        "5:HEATMAP"
  end
end

def index_to_mode(idx : Int32) : Lighting::ShadingMode
  case idx
  when 0 then Lighting::ShadingMode::Realtime
  when 1 then Lighting::ShadingMode::Baked
  when 2 then Lighting::ShadingMode::Hybrid
  when 3 then Lighting::ShadingMode::CelToon
  else        Lighting::ShadingMode::Heatmap
  end
end

def user_kind_label(k : Int32) : String
  case k
  when 0 then "POINT ORB"
  when 1 then "SPOT CONE"
  else        "DIR SUN"
  end
end

def update_dynamic_lights!(
  rig : Lighting::Rig,
  active_cap : Int32,
  sim_t : Float32,
  camera : Camera3D,
  user_kind : Int32,
  user_col_idx : Int32,
  user_power : Float32,
) : Nil
  # Configure Light 0 (Custom User Light)
  ucol = user_palette_color(user_col_idx)
  if user_kind == 0
    rig.set_light_kind(0, Lighting::LightKind::Point)
    ux = Math.sin(sim_t * 1.1_f32).to_f32 * 2.1_f32
    uz = Math.cos(sim_t * 0.85_f32).to_f32 * 2.4_f32 - 0.8_f32
    rig.set_light_position(0, Vector3.new(ux, 1.55_f32, uz))
    rig.set_light_radius(0, 7.8_f32)
    rig.set_light_color(0, ucol, user_power * 1.45_f32)
  elsif user_kind == 1
    # Player Camera Flashlight Spot Cone!
    rig.set_light_kind(0, Lighting::LightKind::Spot)
    rig.set_light_position(0, camera.position)
    fdir = Vector3.new(
      camera.target.x - camera.position.x,
      camera.target.y - camera.position.y,
      camera.target.z - camera.position.z
    )
    rig.set_light_direction(0, fdir)
    rig.set_light_radius(0, 16.5_f32)
    rig.set_light_cone(0, 13.0_f32, 24.0_f32)
    rig.set_light_color(0, ucol, user_power * 2.15_f32)
  else
    rig.set_light_kind(0, Lighting::LightKind::Directional)
    rig.set_light_direction(0, Vector3.new(Math.sin(sim_t * 0.8_f32).to_f32, 0.75_f32, Math.cos(sim_t * 0.8_f32).to_f32))
    rig.set_light_color(0, ucol, user_power * 0.75_f32)
  end

  # Enable lights 0 .. active_cap-1, disable active_cap .. 63
  li = 0
  while li < 64
    rig.set_light_enabled(li, li < active_cap)
    li += 1
  end

  # Animate 4 sweeping guard spotlights (13..16)
  si = 0
  while si < 4
    lid = 13 + si
    if lid < active_cap
      phase = sim_t * 1.15_f32 + si.to_f32 * 1.5707963_f32
      rig.set_light_direction(
        lid,
        Vector3.new(Math.sin(phase).to_f32 * 0.58_f32, -0.82_f32, Math.cos(phase).to_f32 * 0.58_f32)
      )
    end
    si += 1
  end

  # Animate 47 orbiting 3-tier firefly point lights (17..63)
  fi = 17
  while fi < active_cap && fi < 64
    k = fi - 17
    ring = k % 3
    rad = ring == 0 ? 2.15_f32 : (ring == 1 ? 4.45_f32 : 6.45_f32)
    spd = ring == 0 ? 0.85_f32 : (ring == 1 ? -0.52_f32 : 0.36_f32)
    ang = k.to_f32 * 0.418879_f32 + sim_t * spd
    fx = Math.cos(ang).to_f32 * rad
    fz = Math.sin(ang).to_f32 * rad - 0.8_f32
    fy = 0.72_f32 + (ring.to_f32 * 0.78_f32) + Math.sin(sim_t * 2.1_f32 + k.to_f32 * 0.6_f32).to_f32 * 0.32_f32
    rig.set_light_position(fi, Vector3.new(fx, fy, fz))
    fi += 1
  end
  nil
end

def draw_light_flares_3d(
  camera : Camera3D,
  rig : Lighting::Rig,
  active_cap : Int32,
  theme : Int32,
  user_kind : Int32,
  user_col_idx : Int32,
  tex_flare : Texture,
  proto_torch : Model,
  sc_torch : Float32,
  torch_pos : Array(Vector3),
) : Nil
  # Draw 4 physical rear/table torch sconces (remaining 4 sidewall torches use glowing flame billboards)
  tvec = Vector3.new(sc_torch, sc_torch, sc_torch)
  axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
  ti = 0
  while ti < 3
    Citrine.draw_model_ex(proto_torch, Vector3.new(torch_pos[ti].x, torch_pos[ti].y - 0.55_f32, torch_pos[ti].z), axis_y, 0.0_f32, tvec, Color::White)
    ti += 1
  end
  Citrine.draw_model_ex(proto_torch, Vector3.new(torch_pos[7].x, torch_pos[7].y - 0.55_f32, torch_pos[7].z), axis_y, 0.0_f32, tvec, Color::White)

  return if rig.mode == Lighting::ShadingMode::Heatmap

  # Draw glowing 3D billboard orbs for active point lights (Torches + User Orb + 47 Fireflies)
  if user_kind == 0 && active_cap > 0
    uc = user_palette_color(user_col_idx)
    Draw3D.billboard(camera, tex_flare, rig.light_position(0), 0.52_f32, Color.new(uc.r, uc.g, uc.b, 225))
  end

  ti = 0
  while ti < 8
    lid = 2 + ti
    if lid < active_cap
      Draw3D.billboard(camera, tex_flare, torch_pos[ti], 0.38_f32, Color.new(255, 195, 110, 210))
    end
    ti += 1
  end

  # In Pure Baked mode, dynamic fireflies are intentionally offline so you see static baked lighting cleanly!
  if rig.mode != Lighting::ShadingMode::Baked
    fi = 17
    while fi < active_cap && fi < 64
      fc = firefly_color(fi, theme)
      Draw3D.billboard(camera, tex_flare, rig.light_position(fi), 0.28_f32, Color.new(fc.r, fc.g, fc.b, 210))
      fi += 1
    end
  end
  nil
end

def draw_lighting_hud(
  rig : Lighting::Rig,
  mode_idx : Int32,
  active_cap : Int32,
  theme : Int32,
  user_kind : Int32,
  user_col_idx : Int32,
  user_power : Float32,
  show_flares : Bool,
) : Nil
  Citrine.draw_rectangle(10, 6, 620, 60, Color.new(10, 14, 24, 216))
  Citrine.draw_rectangle(10, 6, 620, 2, Color.new(255, 198, 85, 255))
  Citrine.draw_text(mode_header_title(rig.mode), 16, 11, 10, Color.new(255, 225, 115, 255))

  culled = rig.last_total_pairs - rig.last_evaluated_pairs
  culled = 0 if culled < 0
  Citrine.draw_text(
    "FPS:#{Citrine.get_fps} | Lights[U/D,X]: #{active_cap}/64 | EE:#{rig.last_shade_us}us | Eval:#{rig.last_evaluated_pairs} Culled:#{culled} | Vtx:#{rig.last_shaded_vertices}",
    16, 29, 9, Color.new(210, 226, 246, 255)
  )

  ti = 0
  while ti < 5
    tx = 16 + ti * 122
    act = ti == mode_idx
    Citrine.draw_rectangle(tx, 45, 116, 17, act ? Color.new(88, 62, 22, 242) : Color.new(16, 22, 36, 218))
    Citrine.draw_rectangle_lines(tx, 45, 116, 17, act ? Color.new(255, 210, 95, 255) : Color.new(52, 68, 96, 215))
    Citrine.draw_text(mode_tab_short(ti), tx + 10, 49, 9, act ? Color::White : Color.new(145, 160, 186, 255))
    ti += 1
  end

  Citrine.draw_rectangle(10, 372, 620, 70, Color.new(10, 14, 24, 218))
  Citrine.draw_rectangle(10, 372, 620, 2, Color.new(105, 220, 255, 240))

  pwr_pct = (user_power * 100.0_f32).to_i32
  Citrine.draw_text(
    "Custom Light[Sq]: #{user_kind_label(user_kind)} | Color[O]: #{user_palette_name(user_col_idx)} | Power[L/R]: #{pwr_pct}%",
    16, 379, 9, Color.new(135, 235, 255, 255)
  )
  Citrine.draw_text(
    "Theme[Sel]: #{theme_name(theme)} | [Tri] Re-Bake Shadows (#{rig.last_bake_ms}ms) | Flares[Start]: #{show_flares ? "ON" : "OFF"}",
    16, 395, 9, Color.new(168, 240, 198, 255)
  )
  Citrine.draw_text(
    "[L1/R1] Mode  [X] Step 12/24/48/64 Lights  [U/D] +-1 Light  [L/R-Stick] Orbit/Zoom",
    16, 412, 9, Color.new(186, 198, 222, 255)
  )
  Citrine.draw_text(
    "CC0-1.0 Models: KayKit Dungeon (.obj) & Knight (.glb) | Textures: SBS",
    16, 427, 9, Color.new(140, 155, 182, 255)
  )
  nil
end

# ------------------------------------------------------------------------------
# 5. Main 60 FPS Interactive Loop (`Citrine.delta_time`)
# ------------------------------------------------------------------------------
camera = Camera3D.new(
  position: Vector3.new(0.0_f32, 4.45_f32, 8.25_f32),
  target: Vector3.new(0.0_f32, 1.05_f32, -1.65_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: 50.0_f32
)

mode_idx = 2 # Start in Hybrid (Baked Static Cast Shadows + All 64 Dynamic/Static Lights!)
rig.mode = index_to_mode(mode_idx)
active_cap = 64
theme_idx = 0
user_kind = 0
user_col_idx = 1
user_power = 1.0_f32
show_flares = true

sim_time = 0.0_f32
cam_yaw = 0.28_f32
cam_dist = 8.45_f32
cam_height = 4.35_f32

Citrine.main_loop do
  dt = Citrine.delta_time
  dt = 0.016683_f32 if dt <= 0.0_f32 || dt > 0.25_f32

  if Citrine.button_pressed?(0, Button::R1)
    mode_idx = (mode_idx + 1) % 5
    rig.mode = index_to_mode(mode_idx)
  elsif Citrine.button_pressed?(0, Button::L1)
    mode_idx = (mode_idx + 4) % 5
    rig.mode = index_to_mode(mode_idx)
  end

  if Citrine.button_pressed?(0, Button::Cross)
    active_cap = if active_cap < 16
                   16
                 elsif active_cap < 32
                   32
                 elsif active_cap < 48
                   48
                 elsif active_cap < 64
                   64
                 else
                   8
                 end
  end

  if Citrine.button_pressed?(0, Button::Up)
    active_cap = (active_cap + 1).clamp(1, 64)
  elsif Citrine.button_pressed?(0, Button::Down)
    active_cap = (active_cap - 1).clamp(1, 64)
  end

  if Citrine.button_down?(0, Button::Right)
    user_power = (user_power + 0.85_f32 * dt).clamp(0.20_f32, 2.50_f32)
  elsif Citrine.button_down?(0, Button::Left)
    user_power = (user_power - 0.85_f32 * dt).clamp(0.20_f32, 2.50_f32)
  end

  if Citrine.button_pressed?(0, Button::Square)
    user_kind = (user_kind + 1) % 3
  end
  if Citrine.button_pressed?(0, Button::Circle)
    user_col_idx = (user_col_idx + 1) % 6
  end
  if Citrine.button_pressed?(0, Button::Select)
    theme_idx = (theme_idx + 1) % 4
    apply_scene_theme!(rig, theme_idx, torch_positions)
    rig.bake!(lit_targets, occluders)
  end
  if Citrine.button_pressed?(0, Button::Triangle)
    rig.bake!(lit_targets, occluders)
  end
  if Citrine.button_pressed?(0, Button::Start)
    show_flares = !show_flares
  end

  lx = Citrine.get_analog(0, 0)
  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)
  if lx.abs > 0.14_f32
    cam_yaw += lx * 1.45_f32 * dt
  else
    cam_yaw += 0.06_f32 * dt
  end
  if rx.abs > 0.14_f32
    cam_yaw += rx * 1.25_f32 * dt
  end
  if ry.abs > 0.14_f32
    cam_dist = (cam_dist + ry * 4.5_f32 * dt).clamp(4.2_f32, 12.5_f32)
  end
  if Citrine.button_down?(0, Button::R2)
    cam_height = (cam_height + 2.6_f32 * dt).clamp(1.4_f32, 7.8_f32)
  elsif Citrine.button_down?(0, Button::L2)
    cam_height = (cam_height - 2.6_f32 * dt).clamp(1.4_f32, 7.8_f32)
  end

  # Keep camera inside the open front side of the 3-walled grand hall (-1.05 .. +1.05 rad)
  eff_yaw = cam_yaw
  while eff_yaw > 3.1415927_f32
    eff_yaw -= 6.2831853_f32
  end
  while eff_yaw < -3.1415927_f32
    eff_yaw += 6.2831853_f32
  end
  clamped_yaw = Math.sin(eff_yaw).to_f32 * 0.92_f32

  camera.position = Vector3.new(
    Math.sin(clamped_yaw).to_f32 * cam_dist,
    cam_height,
    Math.cos(clamped_yaw).to_f32 * cam_dist - 0.6_f32
  )
  camera.target = Vector3.new(0.0_f32, 1.05_f32, -1.85_f32)

  sim_time += dt
  update_dynamic_lights!(rig, active_cap, sim_time, camera, user_kind, user_col_idx, user_power)
  rig.apply!(lit_targets, camera.position)

  Citrine.draw do
    Citrine.clear_background(Color.new(8, 10, 18, 255))

    Citrine.draw_3d(camera) do
      ti = 0
      while ti < lit_targets.size
        lit_targets[ti].draw
        ti += 1
      end

      if show_flares
        draw_light_flares_3d(
          camera, rig, active_cap, theme_idx, user_kind, user_col_idx,
          tex_flare, proto_torch, sc_torch, torch_positions
        )
      end
    end

    draw_lighting_hud(rig, mode_idx, active_cap, theme_idx, user_kind, user_col_idx, user_power, show_flares)
  end
end
