# ==============================================================================
# Advanced Showcase 28: Hardware PS2 GS 3D Fog Observatory (6 Hardware Modes)
# ==============================================================================
# Demonstrates how the PlayStation 2 Graphics Synthesizer (`FOGCOL 0x3D`,
# `PRIM.FGE`, and per-vertex 8-bit `FOG 0x0A` transmittance `F = 0..255`)
# executes zero-fillrate-overhead 3D atmospheric fogging across 6 distinct
# mathematical fog models:
#
#   1. Planar Camera-Z (`GL.z_fog`)       — View-plane depth `zc` (shows edge yaw shift)
#   2. Radial 3D Euclidean (`GL.fog`)     — Spherical `|P - Cam|` (zero yaw corner shift)
#   3. Exponential (`GL.exp_fog`)         — Beer-Lambert haze `255 * exp(-d * density)`
#   4. Squared-Exp (`GL.exp2_fog`)        — Blizzard/smoke wall `255 * exp(-(d * density)^2)`
#   5. World-Y Height (`GL.height_fog`)   — Sunken Valley Ground Mist & Low Cloud Canopy
#   6. Layered Z + Y (`GL.layered_fog`)   — Combined Horizon Haze * Valley Ground Mist
#
# Features CC0-1.0 3D architecture & forest models along a 38-meter causeway and
# sunken valley, a live hardware `F(d) = 0..255` curve graph, dark-sky contrast
# diagnostic toggle, and `Citrine.delta_time`-driven free/tour camera controls.
# ==============================================================================

require "citrine"
require "citrine/draw3d"
require "citrine/gl"

include Citrine

Citrine.init_window(640, 448, "PS2 GS Hardware 3D Fog Observatory")

# ------------------------------------------------------------------------------
# 1. Load & Normalize CC0-1.0 3D Props (Grounding Base Y = 0 & Enabling Gouraud)
# ------------------------------------------------------------------------------
def prepare_fog_model!(mdl : Model, target_height : Float32) : Float32
  min_x = 99999.0_f32; min_y = 99999.0_f32; min_z = 99999.0_f32
  max_x = -99999.0_f32; max_y = -99999.0_f32; max_z = -99999.0_f32
  found = false

  mi = 0
  while mi < mdl.meshes.size
    verts = mdl.meshes[mi].vertices
    vi = 0
    while vi + 2 < verts.size
      vx = verts[vi]
      vy = verts[vi + 1]
      vz = verts[vi + 2]
      if !found
        min_x = vx; max_x = vx
        min_y = vy; max_y = vy
        min_z = vz; max_z = vz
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

  # Enable smooth 3D Gouraud directional shading (Kenney GLBs tag KHR_materials_unlit)
  mati = 0
  while mati < mdl.materials.size
    mdl.materials[mati].unlit = false
    mati += 1
  end

  span_y = max_y - min_y
  span_y = 1.0_f32 if !found || span_y < 0.05_f32
  target_height / span_y
end

tex_bricks = Texture.load("assets/textures/stone_bricks.png")
tex_grass = Texture.load("assets/textures/forest_grass.png")

mdl_fountain = Model.load("assets/models/fountainRound.glb")
sc_fountain = prepare_fog_model!(mdl_fountain, 1.95_f32)

mdl_pillar = Model.load("assets/models/pillarStone.glb")
sc_pillar = prepare_fog_model!(mdl_pillar, 3.25_f32)

mdl_lantern = Model.load("assets/models/lantern.glb")
sc_lantern = prepare_fog_model!(mdl_lantern, 1.85_f32)

mdl_tree = Model.load("assets/models/tree.glb")
sc_tree = prepare_fog_model!(mdl_tree, 4.10_f32)

mdl_crooked = Model.load("assets/models/treeCrooked.glb")
sc_crooked = prepare_fog_model!(mdl_crooked, 3.75_f32)

# Subdivided causeway bridge (y = 0.0), sunken valley floor (y = -1.65), and high cliff terraces (y = +1.75)
causeway_mesh = Mesh.gen_plane(4.6_f32, 44.0_f32, 6, 36).scale_uvs!(2.0_f32, 18.0_f32)
mdl_causeway = Model.new("causeway", [causeway_mesh], [Material.new(texture: tex_bricks, color: Color.new(235, 232, 224, 255))], [0])

valley_mesh = Mesh.gen_plane(13.0_f32, 44.0_f32, 10, 36).scale_uvs!(5.0_f32, 18.0_f32)
mdl_valley = Model.new("valley_floor", [valley_mesh], [Material.new(texture: tex_grass, color: Color.new(175, 218, 168, 255))], [0])

ridge_mesh = Mesh.gen_plane(7.5_f32, 44.0_f32, 6, 36).scale_uvs!(3.0_f32, 18.0_f32)
mdl_ridge = Model.new("high_ridge", [ridge_mesh], [Material.new(texture: tex_grass, color: Color.new(210, 236, 188, 255))], [0])

marker_mesh = Mesh.gen_cube(0.45_f32, 0.95_f32, 0.45_f32)
mdl_marker = Model.new(
  "dist_beacon",
  [marker_mesh],
  [Material.new(color: Color.new(255, 210, 95, 255), unlit: true)],
  [0]
)

# ------------------------------------------------------------------------------
# 2. Fog Modes, Atmospheric Color Presets & GS Curve Evaluator
# ------------------------------------------------------------------------------
def fog_mode_title(mode : Int32, canopy_flip : Bool) : String
  case mode
  when 0 then "28 // GS 3D FOG - 1: PLANAR CAMERA-Z (GL.z_fog)"
  when 1 then "28 // GS 3D FOG - 2: RADIAL 3D EUCLIDEAN (GL.fog)"
  when 2 then "28 // GS 3D FOG - 3: EXPONENTIAL HAZE (GL.exp_fog)"
  when 3 then "28 // GS 3D FOG - 4: SQUARED-EXP WALL (GL.exp2_fog)"
  when 4
    canopy_flip ? "28 // GS 3D FOG - 5B: WORLD-Y CLOUD CANOPY" : "28 // GS 3D FOG - 5A: WORLD-Y VALLEY GROUND MIST"
  else
    "28 // GS 3D FOG - 6: LAYERED DUAL FOG (Z * Y)"
  end
end

def fog_tab_short(mode : Int32) : String
  case mode
  when 0 then "1:PLANAR-Z"
  when 1 then "2:RADIAL"
  when 2 then "3:EXP"
  when 3 then "4:EXP2"
  when 4 then "5:WORLD-Y"
  else        "6:LAYERED"
  end
end

def fog_palette_name(idx : Int32) : String
  case idx
  when 0 then "Silent Ash"
  when 1 then "Emerald Marsh"
  when 2 then "Golden Dawn"
  when 3 then "Abyssal Blue"
  else        "Crimson Moon"
  end
end

def fog_palette_color(idx : Int32) : Color
  case idx
  when 0 then Color.new(186, 196, 210, 255)
  when 1 then Color.new(118, 178, 152, 255)
  when 2 then Color.new(238, 186, 128, 255)
  when 3 then Color.new(42, 86, 142, 255)
  else        Color.new(168, 72, 92, 255)
  end
end

def fog_formula_note(mode : Int32, canopy_flip : Bool) : String
  case mode
  when 0 then "Formula: F = clamp((z_end - zc) / span) -> edges shift when yawing camera"
  when 1 then "Formula: F = clamp((end - sqrt(x^2+y^2+z^2)) / span) -> yaw-invariant!"
  when 2 then "Formula: F = 255 * exp(-dist * density) -> smooth atmospheric scatter"
  when 3 then "Formula: F = 255 * exp(-(dist * density)^2) -> clear near, dense wall"
  when 4
    canopy_flip ? "Formula: F(world_y) -> clear causeway below, treetops vanish into clouds!" : "Formula: F(world_y) -> dense mist pools in sunken valley; peaks stay clear!"
  else
    "Formula: F = (F_planar_z * F_valley_y) >> 8 -> pooled ground mist + horizon!"
  end
end

# Evaluates exact 0..255 GS FOG transmittance F for the live 2D curve HUD plot
def eval_gs_fog_curve(
  mode : Int32,
  param_t : Float32,
  z_start : Float32,
  z_end : Float32,
  density : Float32,
  y_clear : Float32,
  y_dense : Float32,
) : Int32
  if mode == 0 || mode == 1
    d = param_t * 38.0_f32
    span = z_end - z_start
    span = 0.01_f32 if span < 0.01_f32
    f = ((z_end - d) * 255.0_f32 / span).to_i32
    return f.clamp(0, 255)
  elsif mode == 2 || mode == 3
    d = param_t * 38.0_f32
    u = (d * density).abs
    u = u * u if mode == 3
    denom = 1.0_f32 + u * (1.0_f32 + u * (0.48_f32 + 0.235_f32 * u))
    f = (255.0_f32 / denom).to_i32
    return f.clamp(0, 255)
  elsif mode == 4
    wy = -2.0_f32 + param_t * 6.5_f32
    span = y_dense - y_clear
    span = 0.01_f32 if span.abs < 0.01_f32
    f = ((y_dense - wy) * 255.0_f32 / span).to_i32
    return f.clamp(0, 255)
  else
    d = param_t * 38.0_f32
    span_z = z_end - z_start
    span_z = 0.01_f32 if span_z < 0.01_f32
    fz = ((z_end - d) * 255.0_f32 / span_z).to_i32.clamp(0, 255)
    wy = -0.35_f32
    span_y = y_dense - y_clear
    span_y = -0.01_f32 if span_y.abs < 0.01_f32
    fy = ((y_dense - wy) * 255.0_f32 / span_y).to_i32.clamp(0, 255)
    return ((fz * fy + 255) >> 8).clamp(0, 255)
  end
end

def apply_hardware_fog!(
  enabled : Bool,
  mode : Int32,
  fog_col : Color,
  z_start : Float32,
  z_end : Float32,
  density : Float32,
  y_clear : Float32,
  y_dense : Float32,
) : Nil
  if !enabled
    GL.fog_enabled(false)
    return
  end

  if mode == 0
    GL.z_fog(true, fog_col, z_start, z_end)
  elsif mode == 1
    GL.fog(true, fog_col, z_start, z_end)
  elsif mode == 2
    GL.exp_fog(true, fog_col, density)
  elsif mode == 3
    GL.exp2_fog(true, fog_col, density)
  elsif mode == 4
    GL.height_fog(true, fog_col, y_clear, y_dense)
  else
    GL.layered_fog(true, fog_col, z_start, z_end, y_clear, y_dense)
  end
  nil
end

# ------------------------------------------------------------------------------
# 3. Render 38-Meter Causeway, Sunken Forest Valley & High Terraces
# ------------------------------------------------------------------------------
def render_fog_valley_scene(
  spin_rad : Float32,
  mdl_causeway : Model,
  mdl_valley : Model,
  mdl_ridge : Model,
  mdl_fountain : Model,
  sc_fountain : Float32,
  mdl_pillar : Model,
  sc_pillar : Float32,
  mdl_lantern : Model,
  sc_lantern : Float32,
  mdl_tree : Model,
  sc_tree : Float32,
  mdl_crooked : Model,
  sc_crooked : Float32,
  mdl_marker : Model,
) : Nil
  axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)

  # Central stone causeway (y = 0.0) + left/right sunken grassy valley (y = -1.65) + high outer ridges (y = +1.75)
  Citrine.draw_model(mdl_causeway, Vector3.new(0.0_f32, 0.0_f32, -17.0_f32), 1.0_f32, Color::White)
  Citrine.draw_model(mdl_valley, Vector3.new(-8.6_f32, -1.65_f32, -17.0_f32), 1.0_f32, Color::White)
  Citrine.draw_model(mdl_valley, Vector3.new(8.6_f32, -1.65_f32, -17.0_f32), 1.0_f32, Color::White)
  Citrine.draw_model(mdl_ridge, Vector3.new(-16.5_f32, 1.75_f32, -17.0_f32), 1.0_f32, Color::White)
  Citrine.draw_model(mdl_ridge, Vector3.new(16.5_f32, 1.75_f32, -17.0_f32), 1.0_f32, Color::White)

  # Plaza stone fountains at near (z = -3.5m) and mid-avenue (z = -19.5m)
  fvec = Vector3.new(sc_fountain, sc_fountain, sc_fountain)
  Citrine.draw_model_ex(mdl_fountain, Vector3.new(0.0_f32, 0.0_f32, -3.5_f32), axis_y, spin_rad * 0.25_f32, fvec, Color::White)
  Citrine.draw_model_ex(mdl_fountain, Vector3.new(0.0_f32, 0.0_f32, -19.5_f32), axis_y, -spin_rad * 0.25_f32, fvec, Color::White)

  # 8-Station Colonnade along Z = -2m .. -34m (every 4.5m): Pillars, Lanterns, Sunken Valley Trees & Ridge Spires
  pvec = Vector3.new(sc_pillar, sc_pillar, sc_pillar)
  lvec = Vector3.new(sc_lantern, sc_lantern, sc_lantern)
  tvec = Vector3.new(sc_tree, sc_tree, sc_tree)
  cvec = Vector3.new(sc_crooked, sc_crooked, sc_crooked)

  row = 0
  while row < 8
    z = -2.0_f32 - row.to_f32 * 4.5_f32
    yaw_a = row.to_f32 * 0.75_f32

    # Causeway colonnade stone pillars & wrought-iron lanterns
    if (row & 1) == 0
      Citrine.draw_model_ex(mdl_pillar, Vector3.new(-2.05_f32, 0.0_f32, z), axis_y, 0.0_f32, pvec, Color::White)
      Citrine.draw_model_ex(mdl_pillar, Vector3.new(2.05_f32, 0.0_f32, z), axis_y, 0.0_f32, pvec, Color::White)
    else
      Citrine.draw_model_ex(mdl_lantern, Vector3.new(-1.95_f32, 0.0_f32, z), axis_y, 0.0_f32, lvec, Color::White)
      Citrine.draw_model_ex(mdl_lantern, Vector3.new(1.95_f32, 0.0_f32, z), axis_y, 3.1415927_f32, lvec, Color::White)
    end

    # Sunken valley trees (roots down at y = -1.65m, crowns reaching y = +2.45m!)
    vx_off = 4.8_f32 + (row % 3).to_f32 * 1.95_f32
    if (row & 1) == 0
      Citrine.draw_model_ex(mdl_tree, Vector3.new(-vx_off, -1.65_f32, z - 0.8_f32), axis_y, yaw_a, tvec, Color::White)
      Citrine.draw_model_ex(mdl_crooked, Vector3.new(vx_off + 0.9_f32, -1.65_f32, z + 0.5_f32), axis_y, -yaw_a, cvec, Color::White)
    else
      Citrine.draw_model_ex(mdl_crooked, Vector3.new(-vx_off - 0.8_f32, -1.65_f32, z + 0.4_f32), axis_y, yaw_a, cvec, Color::White)
      Citrine.draw_model_ex(mdl_tree, Vector3.new(vx_off, -1.65_f32, z - 0.6_f32), axis_y, -yaw_a, tvec, Color::White)
    end

    # High cliff-terrace trees & ruins (base at y = +1.75m, crowns reaching y = +5.85m above ground mist!)
    if (row % 2) == 0
      Citrine.draw_model_ex(mdl_tree, Vector3.new(-14.2_f32, 1.75_f32, z - 1.2_f32), axis_y, yaw_a, tvec, Color::White)
      Citrine.draw_model_ex(mdl_tree, Vector3.new(14.2_f32, 1.75_f32, z - 1.2_f32), axis_y, -yaw_a, tvec, Color::White)
    else
      Citrine.draw_model_ex(mdl_pillar, Vector3.new(-13.4_f32, 1.75_f32, z), axis_y, 0.0_f32, pvec, Color::White)
      Citrine.draw_model_ex(mdl_pillar, Vector3.new(13.4_f32, 1.75_f32, z), axis_y, 0.0_f32, pvec, Color::White)
    end

    row += 1
  end

  # Gold distance ruler milestone posts every 8 meters (8m, 16m, 24m, 32m)
  mi = 1
  while mi <= 4
    mz = 4.0_f32 - (mi * 8).to_f32
    Citrine.draw_model_ex(
      mdl_marker,
      Vector3.new(-0.95_f32, 0.48_f32, mz),
      axis_y,
      spin_rad * 0.6_f32,
      Vector3.new(1.0_f32, 1.0_f32, 1.0_f32),
      Color::White
    )
    mi += 1
  end
  nil
end

# ------------------------------------------------------------------------------
# 4. Live GS `F(d) = 0..255` Curve Plotter & Telemetry HUD
# ------------------------------------------------------------------------------
def draw_fog_hud(
  mode : Int32,
  fog_on : Bool,
  pal_idx : Int32,
  fog_col : Color,
  dark_sky : Bool,
  canopy_flip : Bool,
  auto_tour : Bool,
  z_start : Float32,
  z_end : Float32,
  density : Float32,
  y_clear : Float32,
  y_dense : Float32,
) : Nil
  Citrine.draw_rectangle(10, 6, 620, 60, Color.new(10, 14, 24, 214))
  Citrine.draw_rectangle(10, 6, 620, 2, Color.new(110, 220, 255, 255))
  Citrine.draw_text(fog_mode_title(mode, canopy_flip), 16, 11, 10, Color.new(125, 232, 255, 255))

  sky_lbl = dark_sky ? "DARK CONTRAST" : "MATCH FOGCOL"
  fog_state = fog_on ? "ON (PRIM.FGE=1)" : "BYPASSED (OFF)"
  tour_lbl = auto_tour ? "AUTO-GLIDE" : "FREE WALK"
  Citrine.draw_text(
    "FPS:#{Citrine.get_fps} | GS Fog[Sq]:#{fog_state} | Palette[X]:#{fog_palette_name(pal_idx)} | Sky[Tri]:#{sky_lbl} | #{tour_lbl}",
    16, 29, 9, Color.new(210, 224, 244, 255)
  )

  # 6 Mode tabs
  ti = 0
  while ti < 6
    tx = 16 + ti * 101
    act = ti == mode
    Citrine.draw_rectangle(tx, 45, 96, 17, act ? Color.new(32, 74, 112, 242) : Color.new(16, 22, 36, 218))
    Citrine.draw_rectangle_lines(tx, 45, 96, 17, act ? Color.new(120, 230, 255, 255) : Color.new(52, 68, 96, 215))
    Citrine.draw_text(fog_tab_short(ti), tx + 7, 49, 9, act ? Color::White : Color.new(145, 160, 186, 255))
    ti += 1
  end

  # Top-right live GS FOG(0x0A) F = 0..255 transmittance curve plot
  gx = 466
  gy = 74
  gw = 162
  gh = 78
  Citrine.draw_rectangle(gx, gy, gw, gh, Color.new(10, 14, 24, 210))
  Citrine.draw_rectangle_lines(gx, gy, gw, gh, Color.new(88, 138, 188, 225))
  axis_lbl = mode == 4 ? "GS F(Y: -2m..+4.5m)" : "GS F(d: 0m..38m)"
  Citrine.draw_text(axis_lbl, gx + 8, gy + 5, 9, Color.new(255, 222, 115, 255))

  px0 = gx + 10
  py_top = gy + 22
  pw = gw - 20
  ph = gh - 32
  Citrine.draw_line(px0, py_top, px0, py_top + ph, Color.new(90, 108, 138, 255))
  Citrine.draw_line(px0, py_top + ph, px0 + pw, py_top + ph, Color.new(90, 108, 138, 255))

  # FOGCOL swatch inside graph card
  Citrine.draw_rectangle(gx + gw - 26, gy + 5, 18, 10, fog_col)
  Citrine.draw_rectangle_lines(gx + gw - 26, gy + 5, 18, 10, Color::White)

  seg = 0
  steps = 18
  prev_x = px0
  prev_y = py_top
  while seg <= steps
    t_norm = seg.to_f32 / steps.to_f32
    f_val = fog_on ? eval_gs_fog_curve(mode, t_norm, z_start, z_end, density, y_clear, y_dense) : 255
    cx = px0 + ((pw * seg) // steps)
    # Plot Fog Opacity = (255 - F) so 0% fog sits at bottom and 100% dense fog rises to top!
    fog_pct = 255 - f_val
    cy = py_top + ph - ((ph * fog_pct) // 255)
    if seg > 0
      Citrine.draw_line(prev_x, prev_y, cx, cy, Color.new(110, 235, 255, 255))
    end
    prev_x = cx
    prev_y = cy
    seg += 1
  end

  # Bottom telemetry & formula bar
  Citrine.draw_rectangle(10, 372, 620, 70, Color.new(10, 14, 24, 218))
  Citrine.draw_rectangle(10, 372, 620, 2, Color.new(255, 198, 85, 240))
  Citrine.draw_text(fog_formula_note(mode, canopy_flip), 16, 379, 9, Color.new(255, 225, 115, 255))

  zs_i = z_start.to_i32
  ze_i = z_end.to_i32
  dens_milli = (density * 1000.0_f32).to_i32
  yc_t = (y_clear * 10.0_f32).to_i32
  yd_t = (y_dense * 10.0_f32).to_i32
  if mode == 2 || mode == 3
    Citrine.draw_text(
      "Density[U/D]: 0.0#{dens_milli < 10 ? "0" : ""}#{dens_milli} | FOGCOL: RGB(#{fog_col.r},#{fog_col.g},#{fog_col.b})",
      16, 395, 9, Color.new(160, 238, 210, 255)
    )
  elsif mode == 4
    Citrine.draw_text(
      "Y_Clear[L/R]: #{yc_t // 10}.#{yc_t.abs % 10}m -> Y_Dense[U/D]: #{yd_t // 10}.#{yd_t.abs % 10}m | [Sel] Flip Mist/Canopy",
      16, 395, 9, Color.new(160, 238, 210, 255)
    )
  elsif mode == 5
    Citrine.draw_text(
      "Horizon Z: #{zs_i}m..#{ze_i}m | Valley Mist Y: #{yc_t // 10}.#{yc_t.abs % 10}m -> #{yd_t // 10}.#{yd_t.abs % 10}m",
      16, 395, 9, Color.new(160, 238, 210, 255)
    )
  else
    Citrine.draw_text(
      "Near Start[L/R]: #{zs_i}m -> Far End[U/D]: #{ze_i}m | Yaw R-Stick to compare Z vs Radial!",
      16, 395, 9, Color.new(160, 238, 210, 255)
    )
  end

  Citrine.draw_text(
    "[L1/R1] Fog Mode  [L-Stick] Walk  [R-Stick] Look  [D-Pad] Tune  [O] Auto-Tour",
    16, 412, 9, Color.new(186, 198, 222, 255)
  )
  Citrine.draw_text(
    "CC0-1.0 Models: Kenney Fantasy Town (.glb) | Textures: Screaming Brain Studios",
    16, 427, 9, Color.new(140, 155, 182, 255)
  )
  nil
end

# ------------------------------------------------------------------------------
# 5. Main 60 FPS Interactive Loop (`Citrine.delta_time`)
# ------------------------------------------------------------------------------
camera = Camera3D.new(
  position: Vector3.new(0.0_f32, 2.35_f32, 4.2_f32),
  target: Vector3.new(0.0_f32, 1.45_f32, -16.0_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: 54.0_f32
)

fog_mode = 0
pal_idx = 0
fog_on = true
dark_sky = false
canopy_flip = false
auto_tour = true

z_start = 4.0_f32
z_end = 26.0_f32
density = 0.068_f32
mist_clear_y = 1.45_f32
mist_dense_y = -1.55_f32

cam_x = 0.0_f32
cam_y = 2.35_f32
cam_z = 4.2_f32
cam_yaw = 0.0_f32
cam_pitch = -0.06_f32
tour_t = 0.0_f32
spin_rad = 0.0_f32

Citrine.main_loop do
  dt = Citrine.delta_time
  dt = 0.016683_f32 if dt <= 0.0_f32 || dt > 0.25_f32

  if Citrine.button_pressed?(0, Button::R1)
    fog_mode = (fog_mode + 1) % 6
  elsif Citrine.button_pressed?(0, Button::L1)
    fog_mode = (fog_mode + 5) % 6
  end

  if Citrine.button_pressed?(0, Button::Cross)
    pal_idx = (pal_idx + 1) % 5
  end
  if Citrine.button_pressed?(0, Button::Triangle)
    dark_sky = !dark_sky
  end
  if Citrine.button_pressed?(0, Button::Square)
    fog_on = !fog_on
  end
  if Citrine.button_pressed?(0, Button::Select)
    canopy_flip = !canopy_flip
  end
  if Citrine.button_pressed?(0, Button::Circle)
    auto_tour = !auto_tour
  end

  # D-Pad live parameter tuning (scaled cleanly by Citrine.delta_time)
  if fog_mode == 2 || fog_mode == 3
    if Citrine.button_down?(0, Button::Up)
      density = (density + 0.035_f32 * dt).clamp(0.015_f32, 0.22_f32)
    elsif Citrine.button_down?(0, Button::Down)
      density = (density - 0.035_f32 * dt).clamp(0.015_f32, 0.22_f32)
    end
  elsif fog_mode == 4
    if Citrine.button_down?(0, Button::Up)
      mist_dense_y = (mist_dense_y + 1.8_f32 * dt).clamp(-2.5_f32, 3.0_f32)
    elsif Citrine.button_down?(0, Button::Down)
      mist_dense_y = (mist_dense_y - 1.8_f32 * dt).clamp(-2.5_f32, 3.0_f32)
    end
    if Citrine.button_down?(0, Button::Right)
      mist_clear_y = (mist_clear_y + 1.8_f32 * dt).clamp(-0.5_f32, 5.0_f32)
    elsif Citrine.button_down?(0, Button::Left)
      mist_clear_y = (mist_clear_y - 1.8_f32 * dt).clamp(-0.5_f32, 5.0_f32)
    end
  else
    if Citrine.button_down?(0, Button::Up)
      z_end = (z_end + 9.0_f32 * dt).clamp(z_start + 3.0_f32, 42.0_f32)
    elsif Citrine.button_down?(0, Button::Down)
      z_end = (z_end - 9.0_f32 * dt).clamp(z_start + 3.0_f32, 42.0_f32)
    end
    if Citrine.button_down?(0, Button::Right)
      z_start = (z_start + 6.0_f32 * dt).clamp(0.5_f32, z_end - 3.0_f32)
    elsif Citrine.button_down?(0, Button::Left)
      z_start = (z_start - 6.0_f32 * dt).clamp(0.5_f32, z_end - 3.0_f32)
    end
  end

  lx = Citrine.get_analog(0, 0)
  ly = Citrine.get_analog(0, 1)
  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)

  if lx.abs > 0.15_f32 || ly.abs > 0.15_f32
    auto_tour = false
    fwd_x = Math.sin(cam_yaw).to_f32
    fwd_z = -Math.cos(cam_yaw).to_f32
    rgt_x = Math.cos(cam_yaw).to_f32
    rgt_z = Math.sin(cam_yaw).to_f32
    cam_x = (cam_x + (fwd_x * (-ly) + rgt_x * lx) * 6.5_f32 * dt).clamp(-11.0_f32, 11.0_f32)
    cam_z = (cam_z + (fwd_z * (-ly) + rgt_z * lx) * 6.5_f32 * dt).clamp(-31.0_f32, 5.5_f32)
  end

  if rx.abs > 0.14_f32
    cam_yaw += rx * 1.65_f32 * dt
  elsif auto_tour
    # Gentle scenic yaw sweep so Planar-Z vs Radial-3D edge behavior is visible too
    cam_yaw = Math.sin(tour_t * 0.35_f32).to_f32 * 0.24_f32
  end
  if ry.abs > 0.14_f32
    cam_pitch = (cam_pitch - ry * 1.15_f32 * dt).clamp(-0.55_f32, 0.45_f32)
  end

  if Citrine.button_down?(0, Button::R2)
    cam_y = (cam_y + 2.6_f32 * dt).clamp(0.6_f32, 6.8_f32)
  elsif Citrine.button_down?(0, Button::L2)
    cam_y = (cam_y - 2.6_f32 * dt).clamp(0.6_f32, 6.8_f32)
  end

  if auto_tour
    tour_t += dt
    cam_z = -5.5_f32 + Math.cos(tour_t * 0.22_f32).to_f32 * 9.5_f32
    cam_x = Math.sin(tour_t * 0.28_f32).to_f32 * 1.15_f32
  end

  spin_rad += 0.42_f32 * dt
  spin_rad -= 6.2831853_f32 if spin_rad >= 6.2831853_f32

  look_x = Math.sin(cam_yaw).to_f32 * Math.cos(cam_pitch).to_f32
  look_y = Math.sin(cam_pitch).to_f32
  look_z = -Math.cos(cam_yaw).to_f32 * Math.cos(cam_pitch).to_f32
  camera.position = Vector3.new(cam_x, cam_y, cam_z)
  camera.target = Vector3.new(cam_x + look_x * 12.0_f32, cam_y + look_y * 12.0_f32, cam_z + look_z * 12.0_f32)

  eff_y_clear = canopy_flip ? 0.65_f32 : mist_clear_y
  eff_y_dense = canopy_flip ? 3.75_f32 : mist_dense_y
  fog_col = fog_palette_color(pal_idx)
  bg_col = dark_sky ? Color.new(10, 14, 24, 255) : fog_col

  Citrine.draw do
    Citrine.clear_background(bg_col)

    Citrine.draw_3d(camera) do
      apply_hardware_fog!(
        fog_on, fog_mode, fog_col,
        z_start, z_end, density,
        eff_y_clear, eff_y_dense
      )
      render_fog_valley_scene(
        spin_rad,
        mdl_causeway, mdl_valley, mdl_ridge,
        mdl_fountain, sc_fountain,
        mdl_pillar, sc_pillar,
        mdl_lantern, sc_lantern,
        mdl_tree, sc_tree,
        mdl_crooked, sc_crooked,
        mdl_marker
      )
    end

    draw_fog_hud(
      fog_mode, fog_on, pal_idx, fog_col,
      dark_sky, canopy_flip, auto_tour,
      z_start, z_end, density, eff_y_clear, eff_y_dense
    )
  end
end
