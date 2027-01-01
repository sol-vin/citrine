# ==============================================================================
# Example 11: 3D Materials, Texturing, Alpha Transparency & Model Importing Lab
# ==============================================================================
# Target: Sony PlayStation 2 (MIPS R5900 EE + Graphics Synthesizer Hardware 3D)
#
# Interactive 4-Lab 3D showcase demonstrating:
#   - Lab 1 (Procedural Meshes & UV Materials): All 7 built-in `Mesh.gen_*`
#     generators (`gen_plane`, `gen_cube`, `gen_sphere`, `gen_torus`,
#     `gen_cylinder`, `gen_cone`, `gen_heightmap`), `Mesh#scale_uvs!` seamless
#     UV tiling (`clamp_uv = 0`) vs edge clamping (`clamp_uv = 1`), bilinear vs
#     nearest-neighbor `TEX1_1` sampling, and multi-material composite `Model`s.
#   - Lab 2 (Hardware GS Alpha Transparency & Render Order):
#       1. Hardware Alpha-Cutout (`BlendMode3D::Opaque` + `alpha_cutoff`,
#          `TEST_1` `ATST = GREATER`, `ZMSK = 0` full depth writes, `CullMode::None`)
#       2. Translucent Glass (`BlendMode3D::Alpha`, `(Cs - Cd) * As >> 7 + Cd`,
#          `ZMSK = 1` depth-masked, two-pass `Front` -> `Back` closed glass hull,
#          and runtime `Texture.create_rgba32` per-texel alpha gradients)
#       3. Additive Energy & Billboards (`BlendMode3D::Additive`,
#          `Cs * As >> 7 + Cd`, `ZMSK = 1`, `Draw3D.billboard`)
#       + Live `Select` toggle contrasting proper Opaque-First + Back-to-Front
#         sorting against broken unsorted draw order!
#   - Lab 3 (Importing CC0 3D Models & Runtime Material Re-Skinning):
#     Zero-boilerplate `Model.load` importing of Wavefront `.obj` + `.mtl`
#     (`chest_gold.obj`) and Binary glTF `.glb` (`knight.glb`, `new_sofa.glb`),
#     auto-centered via `BoundingBox` with 6 live runtime `Material` overrides!
#   - Lab 4 (3-Pass Courtyard Diorama): Combines imported `.glb`/`.obj` props,
#     UV-tiled procedural architecture & terrain, cutout iron fencing, a two-pass
#     translucent crystal shrine dome, and an additive floating beacon at 60 FPS.
#
# DualShock 2 Controls:
#   - L1 / R1          : Switch Active Lab (1..4)
#   - D-Pad Left/Right : Select Station / Imported Model
#   - D-Pad Up/Down    : Adjust Live Alpha Opacity (24..240)
#   - Cross (X)        : Cycle Material Preset (Lab 3) / Surface Texture (Lab 1) / Cutout AREF (Lab 2/4)
#   - Triangle         : Toggle Nearest-Neighbor vs Bilinear Filtering (`TEX1_1`)
#   - Circle           : Cycle Face Culling (`Back` -> `None` -> `Front`)
#   - Square           : Toggle 3D Wireframe Inspection
#   - Select           : Toggle UV Clamp (Lab 1) / Render-Order Bug Comparison (Lab 2)
#   - Start            : Pause / Resume Turntable Animation
#   - Left Stick       : Orbit Camera Around Lab Center
#   - Right Stick      : Zoom Distance & Adjust Camera Elevation
# ==============================================================================

require "citrine"
require "citrine/gl"

Citrine.init_window(640, 448, "Citrine PS2 - 3D Materials, Alpha & Model Importing Lab")
Citrine.set_target_fps(60)

# ------------------------------------------------------------------------------
# 1. Zero-Allocation Label Lookup Helpers (Avoids Top-Level Array Globals)
# ------------------------------------------------------------------------------
def lab_title(idx : Int32) : String
  case idx
  when 0 then "LAB 1/4: PROCEDURAL MESHES & UV MATERIALS"
  when 1 then "LAB 2/4: GS ALPHA CUTOUT, GLASS & ADDITIVE"
  when 2 then "LAB 3/4: IMPORTED .OBJ/.GLB & RE-SKINNING"
  else        "LAB 4/4: 3-PASS COURTYARD DIORAMA SCENE"
  end
end

def proc_station_name(idx : Int32) : String
  case idx
  when 0 then "Mesh.gen_cube (2x2 UV Repeat)"
  when 1 then "Mesh.gen_sphere (14x16 Gem)"
  when 2 then "Mesh.gen_torus (3x2 Mosaic)"
  when 3 then "Mesh.gen_cylinder (16-Slice)"
  when 4 then "Mesh.gen_cone (Cutout Medallion)"
  when 5 then "Mesh.gen_heightmap (10x10 Terrain)"
  else        "Multi-Material Obelisk (3 Sub-Meshes)"
  end
end

def alpha_station_name(idx : Int32) : String
  case idx
  when 0 then "Station A: Opaque + TEST_1 Alpha-Cutout (ZMSK=0, Cull=None)"
  when 1 then "Station B: BlendMode3D::Alpha 2-Pass Glass + RGBA32 Window (ZMSK=1)"
  else        "Station C: BlendMode3D::Additive Hologram Rings + Billboard (ZMSK=1)"
  end
end

def preset_name(idx : Int32) : String
  case idx
  when 0 then "0: Imported Original Atlas (Gouraud Lit)"
  when 1 then "1: CC0 Stone Bricks Texture Override"
  when 2 then "2: Two-Pass Translucent Crystal Glass"
  when 3 then "3: Additive Hologram Projection"
  when 4 then "4: Hardware Alpha-Cutout Iron Lattice"
  else        "5: Technical Wireframe + Unlit"
  end
end

def surface_tex_name(idx : Int32) : String
  case idx
  when 0 then "stone_bricks.png (PSMT8)"
  when 1 then "ornate_tile.png (PSMT8)"
  when 2 then "crystal_gem.png (PSMT8)"
  else        "stained_glass (RGBA32)"
  end
end

# ------------------------------------------------------------------------------
# 2. Runtime Procedural RGBA32 Stained-Glass Texture (`Texture.create_rgba32`)
#    Packs 32-bit `PSMCT32` words directly with PS2 hardware alpha (`0x00..0x80`):
#      - Lead muntin lattice bars: near-opaque (`0x7C` ~ 97%)
#      - 4 colored diamond/quadrant glass panes: smooth radial translucency (`0x26..0x5A`)
# ------------------------------------------------------------------------------
def build_stained_glass_rgba32 : Texture
  w = 64
  h = 64
  pixels = Array(UInt32).new(w * h, 0_u32)

  y = 0
  while y < h
    x = 0
    while x < w
      border = (x < 3 || x >= w - 3 || y < 3 || y >= h - 3)
      cross_bar = ((x >= 30 && x <= 33) || (y >= 30 && y <= 33))
      diag = (((x - y).abs <= 2) || (((x + y) - 63).abs <= 2))

      if border || cross_bar || diag
        r = 62_u32
        g = 54_u32
        b = 46_u32
        a = 0x7C_u32
      else
        qx = x < 32 ? 0 : 1
        qy = y < 32 ? 0 : 1
        lx = (x % 32) - 16
        ly = (y % 32) - 16
        dist_sq = lx * lx + ly * ly
        glow = (256 - dist_sq).clamp(0, 256)
        boost = (glow >> 3).to_u32

        quad = qy * 2 + qx
        if quad == 0
          r = 48_u32 + (boost >> 1)
          g = (195_u32 + boost).clamp(0_u32, 255_u32)
          b = (238_u32 + (boost >> 1)).clamp(0_u32, 255_u32)
        elsif quad == 1
          r = (242_u32 + (boost >> 1)).clamp(0_u32, 255_u32)
          g = (182_u32 + boost).clamp(0_u32, 255_u32)
          b = 54_u32 + (boost >> 1)
        elsif quad == 2
          r = (228_u32 + (boost >> 1)).clamp(0_u32, 255_u32)
          g = 76_u32 + boost
          b = (192_u32 + (boost >> 1)).clamp(0_u32, 255_u32)
        else
          r = 58_u32 + (boost >> 1)
          g = (226_u32 + (boost >> 1)).clamp(0_u32, 255_u32)
          b = (138_u32 + boost).clamp(0_u32, 255_u32)
        end

        edge_a = ((dist_sq * 48) >> 8).clamp(0, 48).to_u32
        a = (0x28_u32 + edge_a).clamp(0x1C_u32, 0x62_u32)
      end

      pixels[y * w + x] = r | (g << 8) | (b << 16) | (a << 24)
      x += 1
    end
    y += 1
  end

  Texture.create_rgba32(w, h, pixels.to_unsafe, true)
end

# ------------------------------------------------------------------------------
# 3. Auto-Centering, Box-UV Fallback & Material Snapshot for Imported 3D Models
# ------------------------------------------------------------------------------
class ImportedModelSlot
  getter title : String
  getter format_badge : String
  getter model : Model
  getter fit_scale : Float32
  getter total_tris : Int32
  getter orig_textures : Array(Texture?)
  getter orig_colors : Array(Color)
  getter orig_culls : Array(CullMode)
  getter orig_blends : Array(BlendMode3D)
  getter orig_cutoffs : Array(Int32)
  getter orig_unlit : Array(Bool)

  def initialize(@title : String, source_path : String, @format_badge : String, target_extent : Float32)
    @model = Model.load(source_path)

    # Scan exact vertex bounds directly across all sub-meshes
    min_x = 99999.0_f32
    min_y = 99999.0_f32
    min_z = 99999.0_f32
    max_x = -99999.0_f32
    max_y = -99999.0_f32
    max_z = -99999.0_f32

    mi = 0
    while mi < @model.meshes.size
      verts = @model.meshes[mi].vertices
      vi = 0
      while vi + 2 < verts.size
        vx = verts[vi]
        vy = verts[vi + 1]
        vz = verts[vi + 2]
        min_x = vx if vx < min_x
        min_y = vy if vy < min_y
        min_z = vz if vz < min_z
        max_x = vx if vx > max_x
        max_y = vy if vy > max_y
        max_z = vz if vz > max_z
        vi += 3
      end
      mi += 1
    end

    if min_x > max_x
      min_x = -0.5_f32; max_x = 0.5_f32
      min_y = 0.0_f32; max_y = 1.0_f32
      min_z = -0.5_f32; max_z = 0.5_f32
    end

    sx = (max_x - min_x).abs
    sy = (max_y - min_y).abs
    sz = (max_z - min_z).abs
    max_span = sx
    max_span = sy if sy > max_span
    max_span = sz if sz > max_span
    max_span = 1.0_f32 if max_span < 0.01_f32

    # Recenter X/Z around 0.0 and sit base Y flush at 0.0 so turntable rotation stays centered
    cx = (min_x + max_x) * 0.5_f32
    cy = min_y
    cz = (min_z + max_z) * 0.5_f32
    inv_span = 2.0_f32 / max_span

    tris = 0
    mi = 0
    while mi < @model.meshes.size
      ms = @model.meshes[mi]
      mv = ms.vertices
      vi = 0
      while vi + 2 < mv.size
        mv[vi] = mv[vi] - cx
        mv[vi + 1] = mv[vi + 1] - cy
        mv[vi + 2] = mv[vi + 2] - cz
        vi += 3
      end
      ms.bounds = BoundingBox.new(
        Vector3.new(min_x - cx, min_y - cy, min_z - cz),
        Vector3.new(max_x - cx, max_y - cy, max_z - cz)
      )
      tris += ms.triangle_count

      # Synthesize box-projected UVs if an untextured glTF model has all-zero UVs,
      # ensuring runtime texture overrides wrap cleanly across every surface!
      uv_min = 9999.0_f32
      uv_max = -9999.0_f32
      ti = 0
      while ti < ms.texcoords.size
        uv_val = ms.texcoords[ti]
        uv_min = uv_val if uv_val < uv_min
        uv_max = uv_val if uv_val > uv_max
        ti += 1
      end
      if ms.texcoords.size < ms.vertex_count * 2 || (uv_max - uv_min) < 0.001_f32
        vc = ms.vertex_count
        ms.texcoords = Array(Float32).new(vc * 2)
        vi = 0
        while vi < vc
          vbase = vi * 3
          vx = ms.vertices[vbase]
          vy = ms.vertices[vbase + 1]
          vz = ms.vertices[vbase + 2]
          nx = vi * 3 + 2 < ms.normals.size ? ms.normals[vbase].abs : 0.0_f32
          ny = vi * 3 + 2 < ms.normals.size ? ms.normals[vbase + 1].abs : 1.0_f32
          nz = vi * 3 + 2 < ms.normals.size ? ms.normals[vbase + 2].abs : 0.0_f32
          if ny >= nx && ny >= nz
            ms.texcoords << (vx * inv_span + 0.5_f32) << (vz * inv_span + 0.5_f32)
          elsif nx >= nz
            ms.texcoords << (vz * inv_span + 0.5_f32) << (vy * inv_span)
          else
            ms.texcoords << (vx * inv_span + 0.5_f32) << (vy * inv_span)
          end
          vi += 1
        end
      end
      mi += 1
    end
    @model.bounds = BoundingBox.new(
      Vector3.new(min_x - cx, min_y - cy, min_z - cz),
      Vector3.new(max_x - cx, max_y - cy, max_z - cz)
    )
    @fit_scale = target_extent / max_span
    @total_tris = tris

    mc = @model.materials.size
    @orig_textures = Array(Texture?).new(mc)
    @orig_colors = Array(Color).new(mc)
    @orig_culls = Array(CullMode).new(mc)
    @orig_blends = Array(BlendMode3D).new(mc)
    @orig_cutoffs = Array(Int32).new(mc)
    @orig_unlit = Array(Bool).new(mc)

    i = 0
    while i < mc
      mt = @model.materials[i]
      @orig_textures << mt.texture
      @orig_colors << mt.color
      @orig_culls << mt.cull_mode
      @orig_blends << mt.blend_mode
      @orig_cutoffs << mt.alpha_cutoff
      @orig_unlit << mt.unlit
      i += 1
    end
  end

  def restore_original!(nearest : Bool, wire : Bool) : Nil
    i = 0
    while i < @model.materials.size
      mt = @model.materials[i]
      mt.texture = @orig_textures[i]
      mt.color = @orig_colors[i]
      mt.cull_mode = @orig_culls[i]
      mt.blend_mode = @orig_blends[i]
      mt.alpha_cutoff = @orig_cutoffs[i]
      mt.unlit = @orig_unlit[i]
      mt.nearest_filter = nearest
      mt.wireframe = wire
      mt.clamp_uv = 0
      i += 1
    end
    nil
  end
end

# ------------------------------------------------------------------------------
# 4. Load CC0-1.0 PNG Textures (`assets/textures/*.png` -> auto-ingested `.cbt`)
# ------------------------------------------------------------------------------
tex_bricks = Texture.load("assets/textures/stone_bricks.png")
tex_tile = Texture.load("assets/textures/ornate_tile.png")
tex_gem = Texture.load("assets/textures/crystal_gem.png")
tex_fence = Texture.load("assets/textures/iron_fence_cutout.png")
tex_medallion = Texture.load("assets/textures/medallion_cutout.png")
tex_stained = build_stained_glass_rgba32

surface_tex_ring = [tex_bricks, tex_tile, tex_gem, tex_stained]

# ------------------------------------------------------------------------------
# 5. Build Procedural Meshes & Materials (All 7 `Mesh.gen_*` + Multi-Material)
# ------------------------------------------------------------------------------
# Shared UV-tiled courtyard floor (`6x6` repeat tiling across `14x14` world units)
floor_mesh = Mesh.gen_plane(14.0_f32, 14.0_f32, 4, 4).scale_uvs!(6.0_f32, 6.0_f32)
floor_mat = Material.new(texture: tex_tile, color: Color.new(225, 230, 242, 255))
mdl_floor = Model.new("tiled_floor", [floor_mesh], [floor_mat], [0])

# Backdrop masonry wall (`4x2` UV repeat) behind Lab 2 & Lab 3 stations
wall_mesh = Mesh.gen_cube(10.8_f32, 3.3_f32, 0.35_f32).scale_uvs!(4.0_f32, 2.0_f32)
wall_mat = Material.new(texture: tex_bricks, color: Color.new(235, 225, 212, 255))
mdl_backdrop_wall = Model.new("backdrop_wall", [wall_mesh], [wall_mat], [0])

# Reusable stone pedestal for Lab 3 imported models
ped_mesh = Mesh.gen_cylinder(0.98_f32, 0.50_f32, 16).scale_uvs!(2.0_f32, 1.0_f32)
ped_mat = Material.new(texture: tex_bricks, color: Color.new(215, 220, 232, 255))
mdl_pedestal = Model.new("pedestal", [ped_mesh], [ped_mat], [0])

# Lab 1 procedural station meshes (2x2 UV repeat so `clamp_uv` Repeat vs Clamp is unmistakable)
p_cube_mesh = Mesh.gen_cube(1.35_f32, 1.35_f32, 1.35_f32).scale_uvs!(2.0_f32, 2.0_f32)
p_sphere_mesh = Mesh.gen_sphere(0.86_f32, 14, 16).scale_uvs!(2.0_f32, 2.0_f32)
p_torus_mesh = Mesh.gen_torus(0.70_f32, 0.28_f32, 18, 12).scale_uvs!(3.0_f32, 2.0_f32)
p_cyl_mesh = Mesh.gen_cylinder(0.58_f32, 1.45_f32, 16).scale_uvs!(2.0_f32, 2.0_f32)
p_cone_mesh = Mesh.gen_cone(0.76_f32, 1.55_f32, 16).scale_uvs!(2.0_f32, 1.0_f32)

# Procedural 10x10 ripple ridge heightmap terrain (`Mesh.gen_heightmap`)
hm_w = 10
hm_h = 10
hm_heights = Array(Float32).new(hm_w * hm_h, 0.0_f32)
hz = 0
while hz < hm_h
  hx = 0
  while hx < hm_w
    nx = (hx.to_f32 / (hm_w - 1).to_f32) * 2.0_f32 - 1.0_f32
    nz = (hz.to_f32 / (hm_h - 1).to_f32) * 2.0_f32 - 1.0_f32
    ridge = 0.48_f32 + 0.36_f32 * Math.cos(nx * 3.0_f32) * Math.cos(nz * 3.0_f32) + 0.16_f32 * Math.sin((nx + nz) * 3.8_f32)
    hm_heights[hz * hm_w + hx] = ridge.clamp(0.0_f32, 1.0_f32)
    hx += 1
  end
  hz += 1
end
p_hmap_mesh = Mesh.gen_heightmap(hm_heights, hm_w, hm_h, Vector3.new(2.0_f32, 0.95_f32, 2.0_f32)).scale_uvs!(2.0_f32, 2.0_f32)

p_mat_cube = Material.new(texture: tex_bricks, color: Color::White)
p_mat_sphere = Material.new(texture: tex_gem, color: Color.new(235, 245, 255, 255))
p_mat_torus = Material.new(texture: tex_tile, color: Color.new(255, 222, 135, 255))
p_mat_cyl = Material.new(texture: tex_bricks, color: Color.new(225, 235, 250, 255))
p_mat_cone = Material.new(texture: tex_medallion, color: Color::White, cull_mode: CullMode::None, alpha_cutoff: 96)
p_mat_hmap = Material.new(texture: tex_bricks, color: Color.new(160, 235, 175, 255))

mdl_p_cube = Model.new("gen_cube", [p_cube_mesh], [p_mat_cube], [0])
mdl_p_sphere = Model.new("gen_sphere", [p_sphere_mesh], [p_mat_sphere], [0])
mdl_p_torus = Model.new("gen_torus", [p_torus_mesh], [p_mat_torus], [0])
mdl_p_cyl = Model.new("gen_cylinder", [p_cyl_mesh], [p_mat_cyl], [0])
mdl_p_cone = Model.new("gen_cone", [p_cone_mesh], [p_mat_cone], [0])
mdl_p_hmap = Model.new("gen_heightmap", [p_hmap_mesh], [p_mat_hmap], [0])

# Multi-material composite procedural `Model` (3 sub-meshes -> 3 distinct `Material` slots!)
shrine_base_m = Mesh.gen_cube(1.25_f32, 0.44_f32, 1.25_f32).scale_uvs!(2.0_f32, 1.0_f32).translate!(0.0_f32, 0.22_f32, 0.0_f32)
shrine_cage_m = Mesh.gen_cylinder(0.48_f32, 0.96_f32, 12).scale_uvs!(2.0_f32, 1.0_f32).translate!(0.0_f32, 0.92_f32, 0.0_f32)
shrine_cap_m = Mesh.gen_cone(0.68_f32, 0.62_f32, 12).translate!(0.0_f32, 1.40_f32, 0.0_f32)

shrine_mat_base = Material.new(texture: tex_bricks, color: Color.new(235, 228, 215, 255))
shrine_mat_cage = Material.new(texture: tex_fence, color: Color.new(245, 250, 255, 255), cull_mode: CullMode::None, alpha_cutoff: 96, unlit: true)
shrine_mat_cap = Material.new(texture: tex_gem, color: Color.new(255, 210, 105, 255))
mdl_composite_obelisk = Model.new(
  "multi_mat_obelisk",
  [shrine_base_m, shrine_cage_m, shrine_cap_m],
  [shrine_mat_base, shrine_mat_cage, shrine_mat_cap],
  [0, 1, 2]
)

# ------------------------------------------------------------------------------
# 6. Build Lab 2 Hardware Alpha Transparency & Blend Models
# ------------------------------------------------------------------------------
core_mesh = Mesh.gen_cube(0.76_f32, 0.76_f32, 0.76_f32)
core_mat = Material.new(texture: tex_gem, color: Color.new(255, 225, 115, 255))
mdl_inner_core = Model.new("inner_core", [core_mesh], [core_mat], [0])

# Station A: Hardware GS `TEST_1` Alpha-Cutout Iron Grate Cage (`ZMSK = 0`, `CullMode::None`)
cutout_cage_mesh = Mesh.gen_cube(1.68_f32, 1.68_f32, 1.68_f32).scale_uvs!(2.0_f32, 2.0_f32)
mat_alpha_cutout = Material.new(
  texture: tex_fence,
  color: Color.new(245, 250, 255, 255),
  cull_mode: CullMode::None,
  blend_mode: BlendMode3D::Opaque,
  alpha_cutoff: 96,
  unlit: true
)
mdl_cutout_cage = Model.new("cutout_cage", [cutout_cage_mesh], [mat_alpha_cutout], [0])

medallion_quad_mesh = Mesh.gen_cube(1.18_f32, 1.18_f32, 0.06_f32)
mat_medallion_cutout = Material.new(
  texture: tex_medallion,
  color: Color::White,
  cull_mode: CullMode::None,
  blend_mode: BlendMode3D::Opaque,
  alpha_cutoff: 96
)
mdl_medallion = Model.new("medallion_cutout", [medallion_quad_mesh], [mat_medallion_cutout], [0])

# Station B: Translucent Glass (`BlendMode3D::Alpha`, `ZMSK = 1`)
glass_sphere_mesh = Mesh.gen_sphere(1.06_f32, 14, 16)
mat_glass_shell = Material.new(
  texture: tex_gem,
  color: Color.new(115, 228, 255, 142),
  cull_mode: CullMode::Back,
  blend_mode: BlendMode3D::Alpha
)
mdl_glass_sphere = Model.new("glass_sphere", [glass_sphere_mesh], [mat_glass_shell], [0])

stained_pane_mesh = Mesh.gen_cube(1.75_f32, 1.75_f32, 0.07_f32)
mat_stained_pane = Material.new(
  texture: tex_stained,
  color: Color.new(255, 255, 255, 220),
  cull_mode: CullMode::None,
  blend_mode: BlendMode3D::Alpha,
  unlit: true
)
mdl_stained_pane = Model.new("stained_pane", [stained_pane_mesh], [mat_stained_pane], [0])

# Station C: Additive Energy / Hologram (`BlendMode3D::Additive`, `ZMSK = 1`)
add_ring_mesh = Mesh.gen_torus(0.96_f32, 0.18_f32, 18, 12).scale_uvs!(3.0_f32, 1.0_f32)
mat_additive_ring = Material.new(
  texture: tex_gem,
  color: Color.new(95, 220, 255, 175),
  cull_mode: CullMode::None,
  blend_mode: BlendMode3D::Additive,
  unlit: true
)
mdl_additive_ring = Model.new("additive_ring", [add_ring_mesh], [mat_additive_ring], [0])

add_shell_mesh = Mesh.gen_sphere(0.88_f32, 12, 14)
mat_additive_shell = Material.new(
  texture: tex_medallion,
  color: Color.new(255, 155, 70, 145),
  cull_mode: CullMode::None,
  blend_mode: BlendMode3D::Additive,
  unlit: true
)
mdl_additive_shell = Model.new("additive_shell", [add_shell_mesh], [mat_additive_shell], [0])

# ------------------------------------------------------------------------------
# 7. Load Imported CC0-1.0 3D Models (`assets/models/*.{obj,glb}` -> `CBM2`)
# ------------------------------------------------------------------------------
slot_chest = ImportedModelSlot.new("KayKit Golden Chest", "assets/models/chest_gold.obj", "OBJ+MTL", 1.65_f32)
slot_knight = ImportedModelSlot.new("KayKit Armored Knight", "assets/models/knight.glb", "GLB", 2.15_f32)
slot_sofa = ImportedModelSlot.new("Solo Oasis Lounge Sofa", "assets/models/new_sofa.glb", "GLB", 1.75_f32)
imported_slots = [slot_chest, slot_knight, slot_sofa]

def apply_imported_preset!(
  slot : ImportedModelSlot,
  preset : Int32,
  live_alpha : Int32,
  live_cutoff : Int32,
  nearest : Bool,
  wire : Bool,
  cull_override : CullMode,
  tex_bricks : Texture,
  tex_gem : Texture,
  tex_fence : Texture,
) : Nil
  if preset == 0
    slot.restore_original!(nearest, wire)
    return
  end

  a_u8 = live_alpha.clamp(24, 245).to_u8
  i = 0
  while i < slot.model.materials.size
    mt = slot.model.materials[i]
    mt.nearest_filter = nearest
    mt.clamp_uv = 0

    if preset == 1
      mt.texture = tex_bricks
      mt.color = Color.new(240, 232, 220, 255)
      mt.blend_mode = BlendMode3D::Opaque
      mt.cull_mode = cull_override
      mt.alpha_cutoff = 16
      mt.unlit = false
      mt.wireframe = wire
    elsif preset == 2
      mt.texture = tex_gem
      mt.color = Color.new(115, 235, 255, a_u8)
      mt.blend_mode = BlendMode3D::Alpha
      mt.cull_mode = CullMode::Back
      mt.alpha_cutoff = 16
      mt.unlit = false
      mt.wireframe = wire
    elsif preset == 3
      mt.texture = tex_gem
      mt.color = Color.new(80, 228, 255, a_u8)
      mt.blend_mode = BlendMode3D::Additive
      mt.cull_mode = CullMode::None
      mt.alpha_cutoff = 16
      mt.unlit = true
      mt.wireframe = wire
    elsif preset == 4
      mt.texture = tex_fence
      mt.color = Color.new(245, 245, 230, 255)
      mt.blend_mode = BlendMode3D::Opaque
      mt.cull_mode = CullMode::None
      mt.alpha_cutoff = live_cutoff
      mt.unlit = true
      mt.wireframe = wire
    else
      mt.texture = slot.orig_textures[i]
      mt.color = Color.new(130, 248, 195, 255)
      mt.blend_mode = BlendMode3D::Opaque
      mt.cull_mode = CullMode::None
      mt.alpha_cutoff = 16
      mt.unlit = true
      mt.wireframe = true
    end
    i += 1
  end
  nil
end

def draw_two_pass_glass_ex(
  model : Model,
  pos : Vector3,
  axis : Vector3,
  angle_rad : Float32,
  scale_vec : Vector3,
  tint : Color = Color::White,
) : Nil
  i = 0
  while i < model.materials.size
    model.materials[i].cull_mode = CullMode::Front
    i += 1
  end
  Citrine.draw_model_ex(model, pos, axis, angle_rad, scale_vec, tint)

  i = 0
  while i < model.materials.size
    model.materials[i].cull_mode = CullMode::Back
    i += 1
  end
  Citrine.draw_model_ex(model, pos, axis, angle_rad, scale_vec, tint)
  nil
end

# ------------------------------------------------------------------------------
# 8. Per-Lab 3D Scene Renderers
# ------------------------------------------------------------------------------

# Lab 1: All 7 Procedural `Mesh.gen_*` Generators, UV Repeat vs Clamp & Multi-Material
def render_lab_1_procedural(
  spin_rad : Float32,
  selected_idx : Int32,
  nearest : Bool,
  wire : Bool,
  clamp_uv_mode : Int32,
  cull_mode : CullMode,
  active_tex : Texture,
  default_cube_tex : Texture,
  default_sphere_tex : Texture,
  default_torus_tex : Texture,
  default_cyl_tex : Texture,
  default_cone_tex : Texture,
  default_hmap_tex : Texture,
  mdl_floor : Model,
  mdl_cube : Model,
  mdl_sphere : Model,
  mdl_torus : Model,
  mdl_cyl : Model,
  mdl_cone : Model,
  mdl_hmap : Model,
  mdl_obelisk : Model,
) : Nil
  axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
  axis_tilt = Vector3.new(0.32_f32, 1.0_f32, 0.24_f32)
  unit_one = Vector3.new(1.0_f32, 1.0_f32, 1.0_f32)

  mdl_floor.materials[0].nearest_filter = nearest
  mdl_floor.materials[0].clamp_uv = clamp_uv_mode
  mdl_floor.materials[0].wireframe = wire
  Citrine.draw_model(mdl_floor, Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Color::White)

  mdl_cube.materials[0].texture = default_cube_tex
  mdl_sphere.materials[0].texture = default_sphere_tex
  mdl_torus.materials[0].texture = default_torus_tex
  mdl_cyl.materials[0].texture = default_cyl_tex
  mdl_cone.materials[0].texture = default_cone_tex
  mdl_hmap.materials[0].texture = default_hmap_tex

  models = [mdl_cube, mdl_sphere, mdl_torus, mdl_cyl, mdl_cone, mdl_hmap, mdl_obelisk]
  mi = 0
  while mi < models.size
    mdl = models[mi]
    si = 0
    while si < mdl.materials.size
      mt = mdl.materials[si]
      mt.nearest_filter = nearest
      mt.wireframe = wire
      mt.clamp_uv = clamp_uv_mode
      if mi != 4 && !(mi == 6 && si == 1)
        mt.cull_mode = cull_mode
      end
      si += 1
    end
    mi += 1
  end

  if selected_idx >= 0 && selected_idx < 6
    models[selected_idx].materials[0].texture = active_tex
  end

  positions_x = [-3.35_f32, -1.12_f32, 1.12_f32, 3.35_f32, -2.35_f32, 0.0_f32, 2.35_f32]
  positions_y = [0.75_f32, 0.92_f32, 0.95_f32, 0.78_f32, 0.08_f32, 0.04_f32, 0.02_f32]
  positions_z = [-1.35_f32, -1.35_f32, -1.35_f32, -1.35_f32, 1.45_f32, 1.45_f32, 1.45_f32]

  idx = 0
  while idx < 7
    px = positions_x[idx]
    py = positions_y[idx]
    pz = positions_z[idx]
    pos = Vector3.new(px, py, pz)
    ang = (idx == 5) ? (spin_rad * 0.25_f32) : (spin_rad + idx.to_f32 * 0.48_f32)
    axis = (idx == 2) ? axis_tilt : axis_y
    Citrine.draw_model_ex(models[idx], pos, axis, ang, unit_one, Color::White)

    if idx == selected_idx
      Draw3D.cube_wires(Vector3.new(px, 0.95_f32, pz), 1.95_f32, 2.05_f32, 1.95_f32, Color.new(255, 225, 85, 255))
    end
    idx += 1
  end
  nil
end

# Lab 2: Hardware GS Alpha-Cutout vs Translucent Glass vs Additive Energy (+ Sort Toggle)
def render_lab_2_transparency(
  camera : Camera3D,
  spin_rad : Float32,
  selected_idx : Int32,
  live_alpha : Int32,
  live_cutoff : Int32,
  broken_order : Bool,
  nearest : Bool,
  wire : Bool,
  mdl_floor : Model,
  mdl_wall : Model,
  mdl_core : Model,
  mdl_cutout_cage : Model,
  mdl_medallion : Model,
  mdl_glass_sphere : Model,
  mdl_stained_pane : Model,
  mdl_add_ring : Model,
  mdl_add_shell : Model,
  tex_medallion : Texture,
) : Nil
  axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
  axis_x = Vector3.new(1.0_f32, 0.0_f32, 0.0_f32)
  axis_tilt = Vector3.new(0.32_f32, 1.0_f32, 0.24_f32)
  unit_one = Vector3.new(1.0_f32, 1.0_f32, 1.0_f32)
  a_u8 = live_alpha.clamp(24, 245).to_u8

  mt_cut = mdl_cutout_cage.materials[0]
  mt_cut.alpha_cutoff = live_cutoff
  mt_cut.nearest_filter = nearest
  mt_cut.wireframe = wire

  mt_med = mdl_medallion.materials[0]
  mt_med.alpha_cutoff = live_cutoff
  mt_med.nearest_filter = nearest
  mt_med.wireframe = wire

  mt_glass = mdl_glass_sphere.materials[0]
  mt_glass.color = Color.new(110, 228, 255, a_u8)
  mt_glass.nearest_filter = nearest
  mt_glass.wireframe = wire

  mt_pane = mdl_stained_pane.materials[0]
  mt_pane.color = Color.new(255, 255, 255, a_u8)
  mt_pane.nearest_filter = nearest
  mt_pane.wireframe = wire

  mt_ring = mdl_add_ring.materials[0]
  mt_ring.color = Color.new(85, 218, 255, a_u8)
  mt_ring.nearest_filter = nearest
  mt_ring.wireframe = wire

  mt_shell = mdl_add_shell.materials[0]
  mt_shell.color = Color.new(255, 155, 65, a_u8)
  mt_shell.nearest_filter = nearest
  mt_shell.wireframe = wire

  pos_left = Vector3.new(-2.85_f32, 1.15_f32, 0.0_f32)
  pos_mid = Vector3.new(0.0_f32, 1.15_f32, 0.0_f32)
  pos_right = Vector3.new(2.85_f32, 1.15_f32, 0.0_f32)

  if broken_order
    # INTENTIONALLY BROKEN RENDER ORDER (Select toggle):
    # Drawing glass BEFORE the opaque backdrop wall, floor & inner core blends against empty sky!
    mt_glass.blend_mode = BlendMode3D::Alpha
    mt_glass.cull_mode = CullMode::Back
    Citrine.draw_model_ex(mdl_glass_sphere, pos_mid, axis_y, spin_rad * 0.50_f32, unit_one, Color::White)
    Citrine.draw_model_ex(mdl_stained_pane, Vector3.new(0.0_f32, 1.15_f32, 1.32_f32), axis_y, 0.0_f32, unit_one, Color::White)
  end

  # PASS 1: Opaque & Hardware Alpha-Cutout Geometry (`BlendMode3D::Opaque`, `ZMSK = 0` depth writes ON)
  mdl_floor.materials[0].clamp_uv = 0
  mdl_floor.materials[0].nearest_filter = nearest
  mdl_floor.materials[0].wireframe = wire
  Citrine.draw_model(mdl_floor, Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Color::White)
  Citrine.draw_model(mdl_wall, Vector3.new(0.0_f32, 1.62_f32, -2.15_f32), 1.0_f32, Color::White)

  # Solid rotating gem cores inside all 3 stations
  Citrine.draw_model_ex(mdl_core, pos_left, axis_tilt, spin_rad * 0.90_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_core, pos_mid, axis_tilt, spin_rad * 0.90_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_core, pos_right, axis_tilt, spin_rad * 0.90_f32, unit_one, Color.new(255, 195, 120, 255))

  # Station A (Left): Alpha-Cutout Iron Grate Cage + Medallion (`TEST_1` `ATST`, `ZMSK = 0`)
  Citrine.draw_model_ex(mdl_cutout_cage, pos_left, axis_y, spin_rad * 0.45_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_medallion, Vector3.new(-2.85_f32, 1.15_f32, 1.25_f32), axis_y, Math.sin(spin_rad * 1.4_f32) * 0.32_f32, unit_one, Color::White)

  if !broken_order
    # PASS 2: Translucent `BlendMode3D::Alpha` Geometry Sorted Back-to-Front (`ZMSK = 1` depth-masked)
    draw_two_pass_glass_ex(mdl_glass_sphere, pos_mid, axis_y, spin_rad * 0.50_f32, unit_one, Color::White)
    Citrine.draw_model_ex(mdl_stained_pane, Vector3.new(0.0_f32, 1.15_f32, 1.32_f32), axis_y, Math.sin(spin_rad * 1.1_f32) * 0.20_f32, unit_one, Color::White)
  end

  # PASS 3: Additive `BlendMode3D::Additive` Energy Rings & 3D Camera Billboard (`ZMSK = 1`)
  Citrine.draw_model_ex(mdl_add_shell, pos_right, axis_y, -spin_rad * 0.65_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_add_ring, pos_right, axis_tilt, spin_rad * 1.05_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_add_ring, pos_right, axis_x, -spin_rad * 0.85_f32, Vector3.new(0.82_f32, 0.82_f32, 0.82_f32), Color.new(255, 130, 220, a_u8))
  Draw3D.billboard(camera, tex_medallion, Vector3.new(2.85_f32, 2.38_f32, 0.0_f32), 0.65_f32, Color.new(150, 240, 255, 185))

  sel_x = selected_idx == 0 ? -2.85_f32 : (selected_idx == 1 ? 0.0_f32 : 2.85_f32)
  Draw3D.cube_wires(Vector3.new(sel_x, 1.18_f32, 0.15_f32), 2.25_f32, 2.35_f32, 2.65_f32, Color.new(255, 225, 85, 255))
  nil
end

# Lab 3: Imported CC0 3D Models (`.obj` + `.glb`) & Live Runtime Material Re-Skinning
def render_lab_3_imported(
  spin_rad : Float32,
  selected_idx : Int32,
  preset_idx : Int32,
  live_alpha : Int32,
  live_cutoff : Int32,
  nearest : Bool,
  wire : Bool,
  cull_mode : CullMode,
  slots : Array(ImportedModelSlot),
  mdl_floor : Model,
  mdl_pedestal : Model,
  mdl_wall : Model,
  tex_bricks : Texture,
  tex_gem : Texture,
  tex_fence : Texture,
) : Nil
  axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)

  # PASS 1: Opaque Courtyard Floor, Masonry Backdrop & 3 Stone Pedestals
  mdl_floor.materials[0].clamp_uv = 0
  mdl_floor.materials[0].nearest_filter = nearest
  mdl_floor.materials[0].wireframe = wire
  Citrine.draw_model(mdl_floor, Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Color::White)
  Citrine.draw_model(mdl_wall, Vector3.new(0.0_f32, 1.62_f32, -2.35_f32), 1.0_f32, Color::White)

  xs = [-2.75_f32, 0.0_f32, 2.75_f32]
  pi = 0
  while pi < 3
    Citrine.draw_model(mdl_pedestal, Vector3.new(xs[pi], 0.25_f32, 0.0_f32), 1.0_f32, Color::White)
    pi += 1
  end

  si = 0
  while si < 3
    slot = slots[si]
    eff_preset = (si == selected_idx) ? preset_idx : 0
    apply_imported_preset!(
      slot, eff_preset, live_alpha, live_cutoff,
      nearest, wire, cull_mode,
      tex_bricks, tex_gem, tex_fence
    )
    si += 1
  end

  # Two-phase render: Pass 1 draws opaque/cutout models (`ZMSK=0`), Pass 2 draws glass/additive (`ZMSK=1`)
  pass = 0
  while pass < 2
    si = 0
    while si < 3
      slot = slots[si]
      eff_preset = (si == selected_idx) ? preset_idx : 0
      is_blend = (eff_preset == 2 || eff_preset == 3)
      if (pass == 0 && !is_blend) || (pass == 1 && is_blend)
        sc = slot.fit_scale
        svec = Vector3.new(sc, sc, sc)
        mpos = Vector3.new(xs[si], 0.50_f32, 0.0_f32)
        ang = spin_rad * 0.68_f32 + si.to_f32 * 0.52_f32
        if eff_preset == 2
          draw_two_pass_glass_ex(slot.model, mpos, axis_y, ang, svec, Color::White)
        else
          Citrine.draw_model_ex(slot.model, mpos, axis_y, ang, svec, Color::White)
        end
      end
      si += 1
    end
    pass += 1
  end

  sel_slot_x = xs[selected_idx.clamp(0, 2)]
  Draw3D.cube_wires(Vector3.new(sel_slot_x, 1.45_f32, 0.0_f32), 2.15_f32, 2.45_f32, 2.15_f32, Color.new(255, 225, 85, 255))
  nil
end

# Lab 4: Complete 3-Pass PS2 Courtyard Diorama (Imported Models + Procedural + Alpha)
def render_lab_4_diorama(
  camera : Camera3D,
  spin_rad : Float32,
  live_alpha : Int32,
  live_cutoff : Int32,
  nearest : Bool,
  wire : Bool,
  slots : Array(ImportedModelSlot),
  mdl_floor : Model,
  mdl_hmap : Model,
  mdl_cyl : Model,
  mdl_obelisk : Model,
  mdl_cutout_cage : Model,
  mdl_core : Model,
  mdl_glass_sphere : Model,
  mdl_stained_pane : Model,
  mdl_add_ring : Model,
  tex_bricks : Texture,
  tex_fence : Texture,
  tex_medallion : Texture,
) : Nil
  axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
  axis_tilt = Vector3.new(0.32_f32, 1.0_f32, 0.24_f32)
  unit_one = Vector3.new(1.0_f32, 1.0_f32, 1.0_f32)
  a_u8 = live_alpha.clamp(40, 235).to_u8

  slots[0].restore_original!(nearest, wire)
  slots[1].restore_original!(nearest, wire)
  slots[2].restore_original!(nearest, wire)

  # ---- PASS 1: Opaque & Alpha-Cutout Architecture (`ZMSK = 0`) ----
  mdl_floor.materials[0].clamp_uv = 0
  mdl_floor.materials[0].nearest_filter = nearest
  mdl_floor.materials[0].wireframe = wire
  Citrine.draw_model(mdl_floor, Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Color::White)

  # Procedural heightmap hills flanking the rear courtyard
  mdl_hmap.materials[0].texture = tex_bricks
  mdl_hmap.materials[0].nearest_filter = nearest
  mdl_hmap.materials[0].wireframe = wire
  Citrine.draw_model_ex(mdl_hmap, Vector3.new(-3.8_f32, 0.0_f32, -3.2_f32), axis_y, 0.0_f32, Vector3.new(1.6_f32, 1.3_f32, 1.5_f32), Color.new(145, 220, 165, 255))
  Citrine.draw_model_ex(mdl_hmap, Vector3.new(3.8_f32, 0.0_f32, -3.2_f32), axis_y, 1.5707963_f32, Vector3.new(1.6_f32, 1.3_f32, 1.5_f32), Color.new(145, 220, 165, 255))

  # Imported KayKit Armored Knight (`knight.glb`), Golden Chest (`chest_gold.obj`) & Solo Oasis Sofa (`new_sofa.glb`)
  kn = slots[1]
  kn_s = kn.fit_scale * 1.02_f32
  Citrine.draw_model_ex(kn.model, Vector3.new(-1.55_f32, 0.0_f32, 1.45_f32), axis_y, 0.42_f32, Vector3.new(kn_s, kn_s, kn_s), Color::White)

  ch = slots[0]
  ch_s = ch.fit_scale * 0.78_f32
  Citrine.draw_model_ex(ch.model, Vector3.new(-2.65_f32, 0.0_f32, 0.45_f32), axis_y, 0.66_f32, Vector3.new(ch_s, ch_s, ch_s), Color::White)

  sf = slots[2]
  sf_s = sf.fit_scale * 0.96_f32
  Citrine.draw_model_ex(sf.model, Vector3.new(1.85_f32, 0.0_f32, 1.35_f32), axis_y, -0.56_f32, Vector3.new(sf_s, sf_s, sf_s), Color::White)

  # Procedural stone pillars & multi-material obelisks flanking the rear perimeter
  mdl_cyl.materials[0].texture = tex_bricks
  Citrine.draw_model_ex(mdl_cyl, Vector3.new(-3.25_f32, 0.72_f32, -1.05_f32), axis_y, 0.0_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_cyl, Vector3.new(3.25_f32, 0.72_f32, -1.05_f32), axis_y, 0.0_f32, unit_one, Color::White)
  Citrine.draw_model_ex(mdl_obelisk, Vector3.new(-3.35_f32, 0.0_f32, 0.85_f32), axis_y, spin_rad * 0.35_f32, Vector3.new(0.82_f32, 0.82_f32, 0.82_f32), Color::White)
  Citrine.draw_model_ex(mdl_obelisk, Vector3.new(3.35_f32, 0.0_f32, 0.85_f32), axis_y, -spin_rad * 0.35_f32, Vector3.new(0.82_f32, 0.82_f32, 0.82_f32), Color::White)

  # Alpha-cutout iron fence perimeter panels (`TEST_1` `ATST`, `ZMSK = 0`)
  mt_fence = mdl_cutout_cage.materials[0]
  mt_fence.texture = tex_fence
  mt_fence.alpha_cutoff = live_cutoff
  mt_fence.wireframe = wire
  fence_scale = Vector3.new(1.15_f32, 0.78_f32, 0.05_f32)
  Citrine.draw_model_ex(mdl_cutout_cage, Vector3.new(-1.85_f32, 0.68_f32, -1.0_f32), axis_y, 0.0_f32, fence_scale, Color::White)
  Citrine.draw_model_ex(mdl_cutout_cage, Vector3.new(1.85_f32, 0.68_f32, -1.0_f32), axis_y, 0.0_f32, fence_scale, Color::White)

  # Central shrine opaque spinning crystal core
  shrine_center = Vector3.new(0.0_f32, 1.05_f32, 0.45_f32)
  Citrine.draw_model_ex(mdl_core, shrine_center, axis_tilt, spin_rad * 0.95_f32, Vector3.new(0.85_f32, 0.85_f32, 0.85_f32), Color::White)

  # ---- PASS 2: Translucent `BlendMode3D::Alpha` Shrine Dome & Stained Arch (`ZMSK = 1`) ----
  mdl_stained_mat = mdl_stained_pane.materials[0]
  mdl_stained_mat.color = Color.new(255, 255, 255, a_u8)
  Citrine.draw_model_ex(mdl_stained_pane, Vector3.new(0.0_f32, 1.15_f32, -1.0_f32), axis_y, 0.0_f32, Vector3.new(0.80_f32, 0.80_f32, 1.0_f32), Color::White)

  mdl_glass_sphere.materials[0].color = Color.new(115, 232, 255, a_u8)
  mdl_glass_sphere.materials[0].wireframe = wire
  draw_two_pass_glass_ex(mdl_glass_sphere, shrine_center, axis_y, spin_rad * 0.45_f32, Vector3.new(0.96_f32, 0.96_f32, 0.96_f32), Color::White)

  # ---- PASS 3: Additive `BlendMode3D::Additive` Energy Halo & Billboard (`ZMSK = 1`) ----
  mdl_add_ring.materials[0].color = Color.new(95, 225, 255, a_u8)
  Citrine.draw_model_ex(mdl_add_ring, shrine_center, axis_tilt, spin_rad * 0.85_f32, Vector3.new(1.12_f32, 1.12_f32, 1.12_f32), Color::White)
  Draw3D.billboard(camera, tex_medallion, Vector3.new(0.0_f32, 2.42_f32, 0.45_f32), 0.72_f32, Color.new(255, 220, 120, 195))
  nil
end

# ------------------------------------------------------------------------------
# 9. Crisp 2D Hardware GS Material Inspector HUD (`font_size = 10` 1x Pixel Fit)
# ------------------------------------------------------------------------------
def lab_short_tab(idx : Int32) : String
  case idx
  when 0 then "1:PROCEDURAL"
  when 1 then "2:GS ALPHA"
  when 2 then "3:3D MODELS"
  else        "4:COURTYARD"
  end
end

def draw_inspector_hud(
  lab_idx : Int32,
  sel_idx : Int32,
  preset_idx : Int32,
  surf_tex_idx : Int32,
  live_alpha : Int32,
  live_cutoff : Int32,
  nearest : Bool,
  wire : Bool,
  clamp_uv_mode : Int32,
  cull_mode : CullMode,
  broken_order : Bool,
  slots : Array(ImportedModelSlot),
) : Nil
  # Top header bar + 4-Lab indicator tabs (strictly bounded within 620px width)
  Citrine.draw_rectangle(10, 6, 620, 60, Color.new(10, 14, 26, 214))
  Citrine.draw_rectangle(10, 6, 620, 2, Color.new(95, 205, 255, 255))
  Citrine.draw_text(lab_title(lab_idx), 16, 11, 12, Color.new(120, 228, 255, 255))

  filter_lbl = nearest ? "NEAREST" : "BILINEAR"
  cull_lbl = cull_mode == CullMode::Back ? "BACK" : (cull_mode == CullMode::None ? "NONE" : "FRONT")
  uv_lbl = clamp_uv_mode == 0 ? "REPEAT" : "CLAMP"
  vram_free = Texture.vram_free_blocks
  Citrine.draw_text(
    "FPS:#{Citrine.get_fps} | Filt[Tri]:#{filter_lbl} | Cull[O]:#{cull_lbl} | Wire[Sq]:#{wire ? "ON" : "OFF"} | VRAM:#{vram_free}",
    16, 30, 9, Color.new(205, 218, 240, 255)
  )

  ti = 0
  while ti < 4
    tx = 16 + ti * 152
    active_tab = (ti == lab_idx)
    Citrine.draw_rectangle(tx, 45, 146, 17, active_tab ? Color.new(28, 68, 102, 240) : Color.new(16, 22, 36, 220))
    Citrine.draw_rectangle_lines(tx, 45, 146, 17, active_tab ? Color.new(110, 225, 255, 255) : Color.new(52, 68, 96, 220))
    Citrine.draw_text(lab_short_tab(ti), tx + 10, 49, 9, active_tab ? Color::White : Color.new(142, 158, 185, 255))
    ti += 1
  end

  # Bottom telemetry & controls panel (every string <= 72 chars -> zero clipping!)
  Citrine.draw_rectangle(10, 368, 620, 74, Color.new(10, 14, 26, 218))
  Citrine.draw_rectangle(10, 368, 620, 2, Color.new(255, 198, 85, 240))

  if lab_idx == 0
    st_name = proc_station_name(sel_idx)
    t_name = surface_tex_name(surf_tex_idx)
    Citrine.draw_text("Target[L/R]: #{st_name} | UV[Sel]: #{uv_lbl}", 16, 375, 9, Color.new(255, 225, 115, 255))
    Citrine.draw_text("Texture[X]: #{t_name} | GS: Opaque, ZMSK=0 (Z-Write)", 16, 391, 9, Color.new(165, 238, 205, 255))
  elsif lab_idx == 1
    st_name = alpha_station_name(sel_idx)
    order_txt = broken_order ? "BROKEN (Glass First!)" : "OK (Opaque->Glass ZMSK=1)"
    order_col = broken_order ? Color.new(255, 110, 110, 255) : Color.new(135, 245, 180, 255)
    Citrine.draw_text("#{st_name}", 16, 375, 9, Color.new(255, 225, 115, 255))
    Citrine.draw_text("Alpha[U/D]:#{live_alpha} | Cutout[X]:#{live_cutoff} | Sort[Sel]: #{order_txt}", 16, 391, 9, order_col)
  elsif lab_idx == 2
    sl = slots[sel_idx.clamp(0, 2)]
    p_name = preset_name(preset_idx)
    Citrine.draw_text(
      "Model[L/R]: #{sl.title} (#{sl.format_badge}, #{sl.total_tris} tris, #{sl.model.materials.size} mat)",
      16, 375, 9, Color.new(255, 225, 115, 255)
    )
    Citrine.draw_text("Preset[X]: #{p_name} | Alpha[U/D]: #{live_alpha}", 16, 391, 9, Color.new(155, 235, 255, 255))
  else
    Citrine.draw_text("Pass 1 (ZMSK=0): Knight.glb + Chest.obj + Sofa.glb + Cutout Fence", 16, 375, 9, Color.new(255, 225, 115, 255))
    Citrine.draw_text("Pass 2&3 (ZMSK=1): 2-Pass Glass Shrine (A=#{live_alpha}) + Additive Ring", 16, 391, 9, Color.new(155, 235, 255, 255))
  end

  Citrine.draw_text(
    "[L1/R1] Lab  [L-Stick] Orbit  [R-Stick] Zoom  [D-Pad] Select/Alpha  [X] Swap",
    16, 408, 9, Color.new(185, 196, 218, 255)
  )
  Citrine.draw_text(
    "CC0-1.0: SBS + FOXTEX (.png) | KayKit (chest.obj, knight.glb) | solo_oasis",
    16, 424, 9, Color.new(142, 158, 184, 255)
  )
  nil
end

# ------------------------------------------------------------------------------
# 10. Main Interactive 60 FPS Loop
# ------------------------------------------------------------------------------
camera = Camera3D.new(
  position: Vector3.new(0.0_f32, 2.75_f32, 6.25_f32),
  target: Vector3.new(0.0_f32, 1.02_f32, 0.0_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: 48.0_f32
)

lab_idx = 0
sel_idx = 0
preset_idx = 0
surf_tex_idx = 0
live_alpha = 148
live_cutoff = 96
nearest_filter = false
wireframe = false
clamp_uv_mode = 0
cull_cycle = 0
broken_order = false
paused = false

cam_angle = 0.20_f32
cam_dist = 6.35_f32
cam_pitch = 2.75_f32
spin_rad = 0.42_f32

Citrine.main_loop do
  dt = Citrine.delta_time
  dt = 0.016683_f32 if dt <= 0.0_f32 || dt > 0.25_f32

  if Citrine.button_pressed?(0, Button::R1)
    lab_idx = (lab_idx + 1) % 4
    sel_idx = 0
  elsif Citrine.button_pressed?(0, Button::L1)
    lab_idx = (lab_idx + 3) % 4
    sel_idx = 0
  end

  max_stations = lab_idx == 0 ? 7 : (lab_idx == 1 ? 3 : (lab_idx == 2 ? 3 : 1))
  if Citrine.button_pressed?(0, Button::Right)
    sel_idx = (sel_idx + 1) % max_stations
  elsif Citrine.button_pressed?(0, Button::Left)
    sel_idx = (sel_idx + max_stations - 1) % max_stations
  end

  if Citrine.button_down?(0, Button::Up)
    live_alpha = (live_alpha + 2).clamp(24, 245)
  elsif Citrine.button_down?(0, Button::Down)
    live_alpha = (live_alpha - 2).clamp(24, 245)
  end

  if Citrine.button_pressed?(0, Button::Cross)
    if lab_idx == 0
      surf_tex_idx = (surf_tex_idx + 1) % 4
    elsif lab_idx == 2
      preset_idx = (preset_idx + 1) % 6
    else
      live_cutoff = live_cutoff >= 176 ? 32 : (live_cutoff + 36)
    end
  end

  if Citrine.button_pressed?(0, Button::Triangle)
    nearest_filter = !nearest_filter
  end
  if Citrine.button_pressed?(0, Button::Circle)
    cull_cycle = (cull_cycle + 1) % 3
  end
  if Citrine.button_pressed?(0, Button::Square)
    wireframe = !wireframe
  end
  if Citrine.button_pressed?(0, Button::Select)
    if lab_idx == 1
      broken_order = !broken_order
    else
      clamp_uv_mode = clamp_uv_mode == 0 ? 1 : 0
    end
  end
  if Citrine.button_pressed?(0, Button::Start)
    paused = !paused
  end

  lx = Citrine.get_analog(0, 0)
  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)
  if lx.abs > 0.14_f32
    cam_angle += lx * 1.65_f32 * dt
  elsif !paused
    cam_angle += 0.07_f32 * dt
  end
  if rx.abs > 0.14_f32
    cam_angle += rx * 1.45_f32 * dt
  end
  if ry.abs > 0.14_f32
    cam_dist = (cam_dist + ry * 4.2_f32 * dt).clamp(3.8_f32, 12.0_f32)
  end
  if Citrine.button_down?(0, Button::R2)
    cam_pitch = (cam_pitch + 2.4_f32 * dt).clamp(1.1_f32, 6.8_f32)
  elsif Citrine.button_down?(0, Button::L2)
    cam_pitch = (cam_pitch - 2.4_f32 * dt).clamp(1.1_f32, 6.8_f32)
  end

  if !paused
    spin_rad += 0.48_f32 * dt
    spin_rad -= 6.2831853_f32 if spin_rad >= 6.2831853_f32
  end

  camera.position = Vector3.new(
    Math.sin(cam_angle) * cam_dist,
    cam_pitch,
    Math.cos(cam_angle) * cam_dist
  )
  camera.target = Vector3.new(0.0_f32, lab_idx == 3 ? 0.95_f32 : 1.05_f32, 0.0_f32)

  cull_mode = cull_cycle == 0 ? CullMode::Back : (cull_cycle == 1 ? CullMode::None : CullMode::Front)

  Citrine.draw do
    Citrine.clear_background(Color.new(26, 36, 58, 255))

    Citrine.draw_3d(camera) do
      if lab_idx == 0
        render_lab_1_procedural(
          spin_rad, sel_idx, nearest_filter, wireframe, clamp_uv_mode, cull_mode,
          surface_tex_ring[surf_tex_idx],
          tex_bricks, tex_gem, tex_tile, tex_bricks, tex_medallion, tex_bricks,
          mdl_floor, mdl_p_cube, mdl_p_sphere, mdl_p_torus, mdl_p_cyl, mdl_p_cone, mdl_p_hmap, mdl_composite_obelisk
        )
      elsif lab_idx == 1
        render_lab_2_transparency(
          camera, spin_rad, sel_idx, live_alpha, live_cutoff, broken_order, nearest_filter, wireframe,
          mdl_floor, mdl_backdrop_wall, mdl_inner_core, mdl_cutout_cage, mdl_medallion,
          mdl_glass_sphere, mdl_stained_pane, mdl_additive_ring, mdl_additive_shell, tex_medallion
        )
      elsif lab_idx == 2
        render_lab_3_imported(
          spin_rad, sel_idx, preset_idx, live_alpha, live_cutoff, nearest_filter, wireframe, cull_mode,
          imported_slots, mdl_floor, mdl_pedestal, mdl_backdrop_wall,
          tex_bricks, tex_gem, tex_fence
        )
      else
        render_lab_4_diorama(
          camera, spin_rad, live_alpha, live_cutoff, nearest_filter, wireframe,
          imported_slots, mdl_floor, mdl_p_hmap, mdl_p_cyl, mdl_composite_obelisk,
          mdl_cutout_cage, mdl_inner_core, mdl_glass_sphere, mdl_stained_pane, mdl_additive_ring,
          tex_bricks, tex_fence, tex_medallion
        )
      end
    end

    draw_inspector_hud(
      lab_idx, sel_idx, preset_idx, surf_tex_idx,
      live_alpha, live_cutoff, nearest_filter, wireframe, clamp_uv_mode, cull_mode, broken_order,
      imported_slots
    )
  end
end
