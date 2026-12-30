require "citrine"
require "citrine/draw2d"
require "citrine/draw3d"
require "./src/model_macros"
require "./src/catalog"

# ==============================================================================
# Advanced 03 — Multi-Format 3D Model Viewer (`examples/advanced/03_multi_format_model_viewer`)
# ==============================================================================
# Features:
#   - Compile-Time Multi-Format 3D Disc Packing (`add_model`, `add_model_dir`,
#     `add_model_collection`, `CITRINE_MODEL_CATALOG`) across `.glb`, `.gltf`,
#     `.obj`+`.mtl`, `.fbx`, `.dae` (Collada), and `.stl`
#   - Zero-GC Atomic Slab Binary Catalog (`CMDL` v2) supporting 5,000+ models in
#     < 600 KB EE RDRAM with O(1) lazy decoding & instant pack/format jumping
#   - On-Demand Optical `CBM2` + `.cbt` Streaming with Zero-Leak GS VRAM Recycling
#   - Hardware Textured / Multi-Material Gouraud Studio Lighting, Unlit Albedo,
#     3D Triangle Wireframe, and Clay Normal Inspection Modes
#   - Hands-Free Automated Hardware Stress-Soak Tour (`Select + Cross` or ENV)
#   - 3-Tier `1:1` Pixel-Grid Pan-Unicode `CBF2` HUD (`m3x6`, `Boutique9x9`, `m6x11`+`Vonwaon16`)
#
# DualShock 2 Controls:
#   L1 / R1             - Previous / Next 3D Model on Disc (Page -/+7 in Catalog)
#   L2 / R2 (in Catalog)- Jump Previous / Next Asset Pack (Speed -/+ in Stress Tour)
#   Triangle            - Open / Close 3D Disc Catalog Drawer
#   Left Stick / DPAD   - Orbit Camera Azimuth & Elevation
#   Right Stick / L2/R2 - Zoom Camera In/Out (Right Stick X: Manual Model Spin)
#   Cross               - Toggle Turntable Auto-Spin (or Load Model in Catalog)
#   Square              - Cycle Shading Mode (or Jump by 3D Format inside Catalog)
#   Circle              - Cycle Texture Filter: Auto -> Nearest -> Bilinear (Close Catalog)
#   Select              - Cycle Stage Guides: Grid + 3D AABB -> Grid -> Clean Studio
#   Select + Cross      - Toggle Automated Hands-Free Stress-Soak Tour Mode
#   Start               - Reset Camera Orbit, Zoom & Turntable Angle
# ==============================================================================

add_model "models_src/glb/windmill.glb", "Fantasy Windmill (風車)", "Architecture", "Kenney • CC0"
add_model "models_src/gltf/chest_gold.gltf", "Golden Treasure Chest (宝箱)", "Dungeon Props", "KayKit • CC0"
add_model "models_src/obj/sword_shield_gold.obj", "Royal Sword & Shield", "Weapons & Gear", "KayKit • CC0"
add_model "models_src/fbx/barrel_large_decorated.fbx", "Ironbound Oak Barrel", "Dungeon Props", "KayKit • CC0"
add_model "models_src/dae/stallRed.dae", "Merchant Market Stall", "Architecture", "Kenney • CC0"
add_model "models_src/stl/fountainRound.stl", "Town Plaza Fountain", "Monuments", "Kenney • CC0"
add_model "models_src/glb/cart.glb", "Wooden Merchant Cart", "Vehicles", "Kenney • CC0"
build_model_disc!

catalog = ModelCatalog.load(CATALOG_BIN_PATH)

Citrine.init_window(640, 448, "Citrine 3D Model Viewer")
Citrine.set_target_fps(60)

# Load 3-tier 1:1 pixel-grid pan-Unicode fonts with explicit NEAREST sampling (`TEX1_1 = 0x00`)
ui_micro_font = Font.load(UI_MICRO_FONT_PATH, true)
ui_font = Font.load(UI_FONT_PATH, true)
ui_title_font = Font.load(UI_TITLE_FONT_PATH, true)
micro_sz = ui_micro_font.size
body_sz = ui_font.size
title_sz = ui_title_font.size

# Saved original per-material properties for non-destructive live Shading & Filter overrides
orig_textures = [] of Texture?
orig_colors = [] of Color
orig_unlit = [] of Bool
orig_nearest = [] of Bool

def snapshot_materials(mdl : Model, texs : Array(Texture?), cols : Array(Color), unlits : Array(Bool), near : Array(Bool)) : Nil
  texs.clear
  cols.clear
  unlits.clear
  near.clear
  i = 0
  while i < mdl.materials.size
    mt = mdl.materials[i]
    texs << mt.texture
    cols << mt.color
    unlits << mt.unlit
    near << mt.nearest_filter
    i += 1
  end
end

# render_mode: 0 = Gouraud Lit, 1 = Unlit Albedo, 2 = 3D Wireframe, 3 = Clay Normals
# filter_mode: 0 = Material Auto, 1 = Force Nearest Pixel, 2 = Force Bilinear
def apply_material_overrides(
  mdl : Model,
  render_mode : Int32,
  filter_mode : Int32,
  texs : Array(Texture?),
  cols : Array(Color),
  unlits : Array(Bool),
  near : Array(Bool),
) : Nil
  clay_col = Color.new(224_u8, 230_u8, 240_u8, 255_u8)
  i = 0
  while i < mdl.materials.size
    mt = mdl.materials[i]
    if render_mode == 3
      mt.texture = nil
      mt.color = clay_col
      mt.unlit = false
      mt.wireframe = false
    else
      mt.texture = texs[i]
      mt.color = cols[i]
      mt.wireframe = (render_mode == 2)
      mt.unlit = (render_mode == 1) ? true : unlits[i]
    end

    if filter_mode == 1
      mt.nearest_filter = true
    elsif filter_mode == 2
      mt.nearest_filter = false
    else
      mt.nearest_filter = near[i]
    end
    i += 1
  end
end

def restore_materials_for_unload(mdl : Model, texs : Array(Texture?)) : Nil
  i = 0
  while i < mdl.materials.size && i < texs.size
    mdl.materials[i].texture = texs[i]
    i += 1
  end
end

def format_badge_color(fmt : String) : Color
  if fmt == "GLB"
    Color.new(46_u8, 204_u8, 113_u8, 255_u8)
  elsif fmt == "GLTF"
    Color.new(52_u8, 172_u8, 224_u8, 255_u8)
  elsif fmt == "OBJ"
    Color.new(255_u8, 159_u8, 67_u8, 255_u8)
  elsif fmt == "FBX"
    Color.new(165_u8, 94_u8, 234_u8, 255_u8)
  elsif fmt == "DAE"
    Color.new(255_u8, 107_u8, 129_u8, 255_u8)
  else
    Color.new(247_u8, 183_u8, 49_u8, 255_u8)
  end
end

def format_name_by_slot(slot : Int32) : String
  if slot == 0
    "GLB"
  elsif slot == 1
    "GLTF"
  elsif slot == 2
    "OBJ"
  elsif slot == 3
    "FBX"
  elsif slot == 4
    "DAE"
  else
    "STL"
  end
end

def render_mode_name(mode : Int32) : String
  if mode == 0
    "GOURAUD LIT"
  elsif mode == 1
    "UNLIT ALBEDO"
  elsif mode == 2
    "3D WIREFRAME"
  else
    "CLAY NORMALS"
  end
end

def filter_mode_name(mode : Int32) : String
  if mode == 0
    "TEX: AUTO"
  elsif mode == 1
    "TEX: NEAREST"
  else
    "TEX: BILINEAR"
  end
end

def scale_alpha(base_a : Int32, mult : Float32) : UInt8
  v = (base_a.to_f32 * mult + 0.5_f32).to_i32
  v = 0 if v < 0
  v = 255 if v > 255
  v.to_u8
end

def rgba(r : Int32, g : Int32, b : Int32, a : Int32, mult : Float32) : Color
  Color.new(
    r.clamp(0, 255).to_u8,
    g.clamp(0, 255).to_u8,
    b.clamp(0, 255).to_u8,
    scale_alpha(a, mult)
  )
end

active_idx = 0
cur_entry = catalog.entry_at(0)
cur_model = Citrine.load_model(cur_entry.cbm_path)
snapshot_materials(cur_model, orig_textures, orig_colors, orig_unlit, orig_nearest)
free_vram_blks = Texture.vram_free_blocks
heap_kb = (GC.stats.heap_size + 1023) >> 10

render_mode = 0
filter_mode = 0
stage_guides = 0 # 0 = Grid + 3D Bounds Box, 1 = Grid Only, 2 = Clean Studio
auto_spin = true

drawer_open = false
drawer_cursor = 0
drawer_scroll = 0
drawer_fmt_slot = 0

# Automated Hardware Stress-Soak Tour State
stress_tour = STRESS_TOUR_DEFAULT
stress_cadence = 12 # Frames per model during Stress Tour (12 frames = 5 models/sec at 60 FPS!)
stress_timer = 0
stress_streamed = 1

# Studio Orbit Camera (`target` centered on normalized turntable height `y = 1.15`)
cam_yaw = 0.55_f32
cam_pitch = 0.36_f32
cam_dist = 5.8_f32
cam_target_y = 1.15_f32
turntable_rot = 0.35_f32

cam = Camera3D.new(
  position: Vector3.new(0.0_f32, 2.8_f32, 5.8_f32),
  target: Vector3.new(0.0_f32, cam_target_y, 0.0_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: 42.0_f32,
  projection: 0
)

acc_r_f = cur_entry.acc_r.to_f32
acc_g_f = cur_entry.acc_g.to_f32
acc_b_f = cur_entry.acc_b.to_f32

anim_time_f = 0.0_f32
stick_nav_cd = 0
toast_text = stress_tour ? "STRESS SOAK TOUR: ACTIVE" : ""
toast_timer = stress_tour ? 120 : 0
y_axis = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)

puts "[VIEWER] INIT MODELS=#{MODEL_COUNT} PACKS=#{PACK_COUNT} SHARED_TEX=#{TOTAL_TEXTURE_COUNT} HEAP_KB=#{heap_kb} VRAM_BLK=#{free_vram_blks}"

Citrine.main_loop do
  pad = Citrine.player(0)
  anim_time_f += 0.0166667_f32
  stick_nav_cd -= 1 if stick_nav_cd > 0
  toast_timer -= 1 if toast_timer > 0

  lx = Citrine.get_analog(0, 0)
  ly = Citrine.get_analog(0, 1)
  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)

  p_cross = pad.button_pressed?(Button::Cross)
  p_circle = pad.button_pressed?(Button::Circle)
  p_square = pad.button_pressed?(Button::Square)
  p_triangle = pad.button_pressed?(Button::Triangle)
  p_up = pad.button_pressed?(Button::Up)
  p_down = pad.button_pressed?(Button::Down)
  p_left = pad.button_pressed?(Button::Left)
  p_right = pad.button_pressed?(Button::Right)
  p_l1 = pad.button_pressed?(Button::L1)
  p_r1 = pad.button_pressed?(Button::R1)
  p_l2 = pad.button_pressed?(Button::L2)
  p_r2 = pad.button_pressed?(Button::R2)
  p_start = pad.button_pressed?(Button::Start)
  p_select = pad.button_pressed?(Button::Select)

  d_up = pad.button_down?(Button::Up)
  d_down = pad.button_down?(Button::Down)
  d_left = pad.button_down?(Button::Left)
  d_right = pad.button_down?(Button::Right)
  d_l2 = pad.button_down?(Button::L2)
  d_r2 = pad.button_down?(Button::R2)
  d_select = pad.button_down?(Button::Select)

  nav_up = p_up
  nav_down = p_down
  if stick_nav_cd <= 0
    if ly < -0.52_f32
      nav_up = true
      stick_nav_cd = 9
    elsif ly > 0.52_f32
      nav_down = true
      stick_nav_cd = 9
    end
  end

  # Select + Cross (or Select + Start): Toggle Hands-Free Stress-Soak Tour Mode!
  toggled_stress = false
  if d_select && (p_cross || p_start)
    stress_tour = !stress_tour
    stress_timer = 0
    drawer_open = false if stress_tour
    toggled_stress = true
    toast_text = stress_tour ? "STRESS SOAK TOUR: ON (#{stress_cadence}F)" : "STRESS SOAK TOUR: PAUSED"
    toast_timer = 110
    puts "[STRESS] TOUR=#{stress_tour ? 1 : 0} STREAMED=#{stress_streamed} IDX=#{active_idx}"
  end

  if p_triangle && !toggled_stress
    drawer_open = !drawer_open
    if drawer_open
      stress_tour = false
      drawer_cursor = active_idx
      if drawer_cursor < drawer_scroll
        drawer_scroll = drawer_cursor
      elsif drawer_cursor >= drawer_scroll + 7
        drawer_scroll = drawer_cursor - 6
      end
    end
  end

  want_switch_idx = -1

  if drawer_open
    # =========================================================================
    # Scrollable 3D Disc Catalog Drawer (`Triangle` — instant 5,000-model browsing)
    # =========================================================================
    if nav_up
      drawer_cursor = (drawer_cursor - 1 + MODEL_COUNT) % MODEL_COUNT
    elsif nav_down
      drawer_cursor = (drawer_cursor + 1) % MODEL_COUNT
    elsif p_l1 || p_left
      drawer_cursor = (drawer_cursor - 7).clamp(0, MODEL_COUNT - 1)
    elsif p_r1 || p_right
      drawer_cursor = (drawer_cursor + 7).clamp(0, MODEL_COUNT - 1)
    elsif p_l2
      drawer_cursor = catalog.jump_pack(drawer_cursor, -1)
    elsif p_r2
      drawer_cursor = catalog.jump_pack(drawer_cursor, 1)
    elsif p_square
      want_fmt = format_name_by_slot(drawer_fmt_slot)
      drawer_fmt_slot = (drawer_fmt_slot + 1) % 6
      drawer_cursor = catalog.next_with_format(drawer_cursor, want_fmt)
      toast_text = "FORMAT JUMP: #{want_fmt}"
      toast_timer = 75
    end

    if drawer_cursor < drawer_scroll
      drawer_scroll = drawer_cursor
    elsif drawer_cursor >= drawer_scroll + 7
      drawer_scroll = drawer_cursor - 6
    end

    if p_circle
      drawer_open = false
    elsif (p_cross || p_start) && !toggled_stress
      if drawer_cursor != active_idx
        want_switch_idx = drawer_cursor
      end
      drawer_open = false
    end
  elsif !toggled_stress
    # =========================================================================
    # Live 3D Turntable Orbit, Zoom, Material Inspector & Stress Tour Controls
    # =========================================================================
    if p_l1 && MODEL_COUNT > 1
      want_switch_idx = (active_idx - 1 + MODEL_COUNT) % MODEL_COUNT
      stress_timer = 0
    elsif p_r1 && MODEL_COUNT > 1
      want_switch_idx = (active_idx + 1) % MODEL_COUNT
      stress_timer = 0
    end

    if stress_tour
      if p_l2
        stress_cadence = (stress_cadence + 6).clamp(4, 90)
        toast_text = "SOAK CADENCE: #{stress_cadence} FRAMES"
        toast_timer = 75
      elsif p_r2
        stress_cadence = (stress_cadence - 6).clamp(4, 90)
        toast_text = "SOAK CADENCE: #{stress_cadence} FRAMES"
        toast_timer = 75
      end
    end

    if p_cross
      auto_spin = !auto_spin
      toast_text = auto_spin ? "TURNTABLE: AUTO-SPIN" : "TURNTABLE: PAUSED"
      toast_timer = 75
    end

    if p_square
      render_mode = (render_mode + 1) % 4
      apply_material_overrides(cur_model, render_mode, filter_mode, orig_textures, orig_colors, orig_unlit, orig_nearest)
      toast_text = "SHADING: #{render_mode_name(render_mode)}"
      toast_timer = 90
    end

    if p_circle
      filter_mode = (filter_mode + 1) % 3
      apply_material_overrides(cur_model, render_mode, filter_mode, orig_textures, orig_colors, orig_unlit, orig_nearest)
      toast_text = filter_mode_name(filter_mode)
      toast_timer = 90
    end

    # Trigger stage_guides cycle ONLY on standalone Select release/tap (not Select+Cross combo)
    if p_select && !p_cross && !p_start
      stage_guides = (stage_guides + 1) % 3
      toast_text = if stage_guides == 0
                     "STAGE: GRID + 3D AABB"
                   elsif stage_guides == 1
                     "STAGE: TURNTABLE GRID"
                   else
                     "STAGE: CLEAN STUDIO"
                   end
      toast_timer = 85
    end

    if p_start
      cam_yaw = 0.55_f32
      cam_pitch = 0.36_f32
      cam_dist = 5.8_f32
      turntable_rot = 0.35_f32
      toast_text = "CAMERA RESET"
      toast_timer = 70
    end

    # Orbit azimuth & elevation (`Left Stick` or `DPAD`)
    if d_left
      cam_yaw -= 0.032_f32
    elsif d_right
      cam_yaw += 0.032_f32
    end
    if lx.abs > 0.16_f32
      cam_yaw += lx * 0.042_f32
    end

    if d_up
      cam_pitch = (cam_pitch + 0.025_f32).clamp(-0.08_f32, 1.32_f32)
    elsif d_down
      cam_pitch = (cam_pitch - 0.025_f32).clamp(-0.08_f32, 1.32_f32)
    end
    if ly.abs > 0.16_f32
      cam_pitch = (cam_pitch - ly * 0.032_f32).clamp(-0.08_f32, 1.32_f32)
    end

    # Zoom (`L2 / R2` when not in Stress Tour, or `Right Stick Y`) & Manual Spin (`Right Stick X`)
    if !stress_tour
      if d_l2
        cam_dist = (cam_dist + 0.09_f32).clamp(2.5_f32, 12.5_f32)
      elsif d_r2
        cam_dist = (cam_dist - 0.09_f32).clamp(2.5_f32, 12.5_f32)
      end
    end
    if ry.abs > 0.18_f32
      cam_dist = (cam_dist + ry * 0.11_f32).clamp(2.5_f32, 12.5_f32)
    end
    if rx.abs > 0.18_f32
      turntable_rot += rx * 0.045_f32
    end
  end

  # Automated Hands-Free Stress-Soak Tour Stepping
  if stress_tour && !drawer_open && want_switch_idx < 0 && MODEL_COUNT > 1
    stress_timer += 1
    if stress_timer >= stress_cadence
      stress_timer = 0
      want_switch_idx = (active_idx + 1) % MODEL_COUNT
      # Rotate shading mode every 8th model during soak to stress Gouraud, Unlit, Wireframe & Clay paths
      if (stress_streamed & 7) == 0
        render_mode = (render_mode + 1) % 4
      end
    end
  end

  # Stream new model on demand from optical disc, freeing previous GS VRAM textures first!
  if want_switch_idx >= 0 && want_switch_idx < MODEL_COUNT && want_switch_idx != active_idx
    restore_materials_for_unload(cur_model, orig_textures)
    cur_model.unload
    orig_textures.clear
    GC.collect

    active_idx = want_switch_idx
    cur_entry = catalog.entry_at(active_idx)
    cur_model = Citrine.load_model(cur_entry.cbm_path)
    snapshot_materials(cur_model, orig_textures, orig_colors, orig_unlit, orig_nearest)
    apply_material_overrides(cur_model, render_mode, filter_mode, orig_textures, orig_colors, orig_unlit, orig_nearest)
    free_vram_blks = Texture.vram_free_blocks
    heap_kb = (GC.stats.heap_size + 1023) >> 10
    stress_streamed += 1

    if !stress_tour
      toast_text = "[#{cur_entry.format_tag}] #{cur_entry.title}"
      toast_timer = 95
    elsif stress_streamed <= 5 || (stress_streamed % 15) == 0
      puts "[STRESS] STREAMED=#{stress_streamed} IDX=#{active_idx}/#{MODEL_COUNT} FMT=#{cur_entry.format_tag} TRIS=#{cur_entry.triangle_count} HEAP_KB=#{heap_kb} VRAM_BLK=#{free_vram_blks} FPS=#{Citrine.get_fps}"
    end
  end

  if auto_spin
    turntable_rot += stress_tour ? 0.045_f32 : 0.014_f32
    if turntable_rot > 6.2831853_f32
      turntable_rot -= 6.2831853_f32
    end
  end

  # Smoothly adapt studio backdrop accent to active (or hovered browser) model
  theme_ent = drawer_open ? catalog.entry_at(drawer_cursor) : cur_entry
  acc_r_f += (theme_ent.acc_r.to_f32 - acc_r_f) * 0.12_f32
  acc_g_f += (theme_ent.acc_g.to_f32 - acc_g_f) * 0.12_f32
  acc_b_f += (theme_ent.acc_b.to_f32 - acc_b_f) * 0.12_f32
  acc_ri = acc_r_f.to_i32.clamp(0, 255)
  acc_gi = acc_g_f.to_i32.clamp(0, 255)
  acc_bi = acc_b_f.to_i32.clamp(0, 255)

  # Center camera vertically on half of the normalized model height
  norm_h = (cur_entry.max_y - cur_entry.min_y) * cur_entry.norm_scale
  target_y_goal = (norm_h * 0.48_f32).clamp(0.45_f32, 1.85_f32)
  cam_target_y += (target_y_goal - cam_target_y) * 0.18_f32

  cos_p = Math.cos(cam_pitch)
  sin_p = Math.sin(cam_pitch)
  cam.target.x = 0.0_f32
  cam.target.y = cam_target_y
  cam.target.z = 0.0_f32
  cam.position.x = Math.sin(cam_yaw) * cos_p * cam_dist
  cam.position.y = cam_target_y + sin_p * cam_dist
  cam.position.z = Math.cos(cam_yaw) * cos_p * cam_dist

  # ===========================================================================
  # RENDER PASS (`640x448` @ 60 FPS)
  # ===========================================================================
  Citrine.begin_drawing

  # 1. Studio 14-band dark ambient gradient backdrop
  bi = 0
  while bi < 14
    t = bi.to_f32 / 13.0_f32
    glow = (1.0_f32 - (t - 0.35_f32).abs * 1.3_f32).clamp(0.0_f32, 1.0_f32)
    br = (11.0_f32 + acc_r_f * 0.13_f32 * glow).to_i32.clamp(0, 255)
    bg = (14.0_f32 + acc_g_f * 0.13_f32 * glow).to_i32.clamp(0, 255)
    bb = (22.0_f32 + acc_b_f * 0.15_f32 * glow).to_i32.clamp(0, 255)
    Citrine.draw_rectangle(0, bi * 32, 640, 32, Color.new(br.to_u8, bg.to_u8, bb.to_u8, 255_u8))
    bi += 1
  end

  # 2. 3D Perspective Turntable Stage
  Citrine.begin_mode_3d(cam)

  if stage_guides <= 1
    Citrine.draw_grid(12, 0.5_f32)
  end

  # Center-pinned & floor-grounded world position for `DrawModelEx`
  s = cur_entry.norm_scale
  cos_r = Math.cos(turntable_rot)
  sin_r = Math.sin(turntable_rot)
  cx = cur_entry.center_x
  cz = cur_entry.center_z
  px = -s * (cx * cos_r + cz * sin_r)
  py = -s * cur_entry.min_y
  pz = -s * (-cx * sin_r + cz * cos_r)

  Citrine.draw_model_ex(
    cur_model,
    Vector3.new(px, py, pz),
    y_axis,
    turntable_rot,
    Vector3.new(s, s, s),
    Color::White
  )

  # Optional 3D Axis-Aligned Bounding Box overlay (`stage_guides == 0`)
  if stage_guides == 0
    bw = ((cur_entry.max_x - cur_entry.min_x) * s).clamp(0.05_f32, 8.0_f32)
    bh = ((cur_entry.max_y - cur_entry.min_y) * s).clamp(0.05_f32, 8.0_f32)
    bl = ((cur_entry.max_z - cur_entry.min_z) * s).clamp(0.05_f32, 8.0_f32)
    Citrine.draw_cube_wires(
      0.0_f32,
      bh * 0.5_f32,
      0.0_f32,
      bw,
      bh,
      bl,
      Color.new(acc_ri.to_u8, acc_gi.to_u8, acc_bi.to_u8, 130_u8)
    )
  end

  Citrine.end_mode_3d

  # 3. Crisp 3-Tier `1:1` Pan-Unicode Studio HUD Chrome
  c_bar = Color.new(10_u8, 12_u8, 18_u8, 226_u8)
  c_panel = Color.new(12_u8, 15_u8, 23_u8, 204_u8)
  c_line = Color.new(255_u8, 255_u8, 255_u8, 26_u8)
  c_white = Color.new(246_u8, 248_u8, 252_u8, 255_u8)
  c_sub = Color.new(178_u8, 186_u8, 202_u8, 255_u8)
  c_dim = Color.new(118_u8, 126_u8, 144_u8, 255_u8)
  c_acc = Color.new(acc_ri.to_u8, acc_gi.to_u8, acc_bi.to_u8, 255_u8)
  fmt_col = format_badge_color(cur_entry.format_tag)

  # --- Top Studio Header (`y = 0..42`) ---
  Citrine.draw_rectangle(0, 0, 640, 42, c_bar)
  Citrine.draw_rectangle(0, 42, 640, 1, c_line)

  Citrine.draw_rectangle(14, 9, 36, 24, fmt_col)
  ui_micro_font.draw_centered(cur_entry.format_tag, 32, 18, micro_sz, Color.new(10_u8, 12_u8, 16_u8, 255_u8))

  pack_num = catalog.pack_number_for(active_idx)
  idx_hdr = PACK_COUNT > 1 ? "#{cur_entry.num_label}/#{catalog.count_label}  •  PACK #{pack_num}/#{PACK_COUNT}" : "#{cur_entry.num_label}/#{catalog.count_label}"
  ui_micro_font.draw(idx_hdr, 58, 8, micro_sz, c_acc)
  ui_title_font.draw_marquee(cur_entry.title, 58, 17, 340, anim_time_f, title_sz, c_white, 28.0_f32)

  # Top-right Shading Mode & Sampler Filter Status Pills
  Citrine.draw_rectangle(414, 8, 108, 12, Color.new(26_u8, 32_u8, 46_u8, 235_u8))
  Citrine.draw_rectangle(414, 8, 2, 12, c_acc)
  ui_micro_font.draw_centered(render_mode_name(render_mode), 469, 11, micro_sz, c_white)

  Citrine.draw_rectangle(528, 8, 98, 12, Color.new(26_u8, 32_u8, 46_u8, 235_u8))
  ui_micro_font.draw_centered(filter_mode_name(filter_mode), 577, 11, micro_sz, filter_mode > 0 ? c_acc : c_sub)

  ui_font.draw_right(cur_entry.subtitle_label, 626, 25, body_sz, c_sub)

  # --- Left Compact 3D Telemetry & Stress-Soak Card (`x = 14..206, y = 54..242`) ---
  if !drawer_open
    Citrine.draw_rectangle(14, 54, 192, 188, c_panel)
    Citrine.draw_rectangle(14, 54, 192, 2, stress_tour ? Color.new(46_u8, 213_u8, 115_u8, 255_u8) : c_acc)

    if stress_tour
      Citrine.draw_rectangle(20, 60, 180, 13, Color.new(28_u8, 84_u8, 52_u8, 230_u8))
      ui_micro_font.draw_centered("STRESS SOAK • #{stress_streamed} STREAMED", 110, 64, micro_sz, Color.new(123_u8, 237_u8, 159_u8, 255_u8))
    else
      ui_micro_font.draw("3D GEOMETRY & UV TELEMETRY", 22, 63, micro_sz, c_acc)
    end
    ui_micro_font.draw(cur_entry.features_label, 22, 77, micro_sz, fmt_col)

    Citrine.draw_rectangle(22, 89, 176, 1, c_line)

    ui_micro_font.draw("POLYGONS", 22, 96, micro_sz, c_dim)
    ui_micro_font.draw_right(cur_entry.poly_label, 198, 96, micro_sz, c_white)

    ui_micro_font.draw("SUB-DATA", 22, 110, micro_sz, c_dim)
    ui_micro_font.draw_right(cur_entry.mesh_mat_label, 198, 110, micro_sz, c_sub)

    ui_micro_font.draw("BOUNDS", 22, 124, micro_sz, c_dim)
    ui_micro_font.draw_right(cur_entry.dims_label, 198, 124, micro_sz, c_sub)

    ui_micro_font.draw("PAYLOAD", 22, 138, micro_sz, c_dim)
    ui_micro_font.draw_right(cur_entry.mem_label, 198, 138, micro_sz, c_sub)

    free_kb = (free_vram_blks + 3) >> 2
    ui_micro_font.draw("GS VRAM FREE", 22, 152, micro_sz, c_dim)
    ui_micro_font.draw_right("#{free_kb} KB (#{free_vram_blks} BLK)", 198, 152, micro_sz, c_acc)

    ui_micro_font.draw("EE HEAP / FPS", 22, 166, micro_sz, c_dim)
    ui_micro_font.draw_right("#{heap_kb} KB • #{Citrine.get_fps} FPS", 198, 166, micro_sz, c_sub)

    Citrine.draw_rectangle(22, 179, 176, 1, c_line)

    # Material Swatch Chips + Material / Texture Name (`10px` pan-Unicode body tier)
    ui_micro_font.draw("MATERIALS", 22, 186, micro_sz, c_dim)
    sw_n = cur_entry.swatch_count
    si = 0
    while si < sw_n
      sr = cur_entry.swatches_rgb[si * 3]
      sg = cur_entry.swatches_rgb[si * 3 + 1]
      sb = cur_entry.swatches_rgb[si * 3 + 2]
      sx = 198 - (sw_n - si) * 14
      Citrine.draw_rectangle(sx - 1, 184, 11, 11, c_white)
      Citrine.draw_rectangle(sx, 185, 9, 9, Color.new(sr.to_u8, sg.to_u8, sb.to_u8, 255_u8))
      si += 1
    end

    ui_font.draw_ellipsis(cur_entry.materials_label, 22, 200, 176, body_sz, c_white)

    spin_lbl = stress_tour ? "SEL+X: STOP SOAK" : (auto_spin ? "SEL+X: SOAK TOUR" : "TURNTABLE: PAUSED")
    ui_micro_font.draw(spin_lbl, 22, 224, micro_sz, stress_tour ? Color.new(46_u8, 213_u8, 115_u8, 255_u8) : fmt_col)
    ui_micro_font.draw_right("▲ CATALOG (#{MODEL_COUNT})", 198, 224, micro_sz, c_sub)
  end

  # --- Toast Action Pill (`y = 54`, Top-Right — `ui_font` 10px pan-Unicode) ---
  if toast_timer > 0 && !toast_text.empty?
    t_alpha = toast_timer < 18 ? (toast_timer.to_f32 / 18.0_f32) : 1.0_f32
    tw = (ui_font.measure(toast_text, body_sz) + 22).clamp(92, 340)
    tx = 626 - tw
    Citrine.draw_rectangle(tx, 54, tw, 22, rgba(14, 18, 28, 232, t_alpha))
    Citrine.draw_rectangle(tx, 54, 3, 22, rgba(acc_ri, acc_gi, acc_bi, 255, t_alpha))
    ui_font.draw_ellipsis(toast_text, tx + 11, 59, tw - 18, body_sz, rgba(246, 248, 255, 255, t_alpha))
  end

  # --- Interactive 3D Disc Catalog Overlay (`Triangle`) ---
  if drawer_open
    Citrine.draw_rectangle(32, 54, 576, 344, Color.new(10_u8, 13_u8, 21_u8, 244_u8))
    Citrine.draw_rectangle(32, 54, 576, 2, c_acc)

    ui_title_font.draw("3D Disc Catalog", 48, 64, title_sz, c_white)
    page_cur = (drawer_cursor // 7) + 1
    page_tot = (MODEL_COUNT + 6) // 7
    cur_p_num = catalog.pack_number_for(drawer_cursor)
    ui_micro_font.draw_right(
      "MODEL #{drawer_cursor + 1}/#{MODEL_COUNT}  •  PACK #{cur_p_num}/#{PACK_COUNT} (L2/R2)  •  PAGE #{page_cur}/#{page_tot} (L1/R1)",
      592,
      70,
      micro_sz,
      c_sub
    )
    Citrine.draw_rectangle(48, 86, 544, 1, c_line)

    r_i = 0
    while r_i < 7
      mi = drawer_scroll + r_i
      if mi < MODEL_COUNT
        me = catalog.entry_at(mi)
        ry_p = 94 + r_i * 41
        is_sel = (mi == drawer_cursor)
        is_loaded = (mi == active_idx)
        m_fmt_col = format_badge_color(me.format_tag)

        if is_sel
          Citrine.draw_rectangle(48, ry_p, 544, 37, Color.new(30_u8, 38_u8, 56_u8, 255_u8))
          Citrine.draw_rectangle(48, ry_p, 3, 37, c_acc)
        else
          Citrine.draw_rectangle(48, ry_p, 544, 37, Color.new(17_u8, 21_u8, 32_u8, 226_u8))
        end

        ui_micro_font.draw(me.num_label, 56, ry_p + 15, micro_sz, is_loaded ? m_fmt_col : c_dim)

        # Format chip (`GLB` / `GLTF` / `OBJ` / `FBX` / `DAE` / `STL`)
        Citrine.draw_rectangle(84, ry_p + 9, 34, 18, m_fmt_col)
        ui_micro_font.draw_centered(me.format_tag, 101, ry_p + 15, micro_sz, Color.new(10_u8, 12_u8, 16_u8, 255_u8))

        t_col = is_loaded ? m_fmt_col : c_white
        if is_sel
          ui_font.draw_marquee(me.title, 128, ry_p + 6, 252, anim_time_f, body_sz, t_col, 28.0_f32)
        else
          ui_font.draw_ellipsis(me.title, 128, ry_p + 6, 252, body_sz, t_col)
        end
        ui_font.draw_ellipsis(me.subtitle_label, 128, ry_p + 21, 252, body_sz, c_dim)

        sw_c = me.swatch_count
        k = 0
        while k < sw_c
          sr = me.swatches_rgb[k * 3]
          sg = me.swatches_rgb[k * 3 + 1]
          sb = me.swatches_rgb[k * 3 + 2]
          sx = 394 + k * 12
          Citrine.draw_rectangle(sx, ry_p + 13, 9, 9, Color.new(sr.to_u8, sg.to_u8, sb.to_u8, 255_u8))
          k += 1
        end

        ui_micro_font.draw_right(me.poly_label, 582, ry_p + 9, micro_sz, is_sel ? c_white : c_sub)
        ui_micro_font.draw_right(me.mem_label, 582, ry_p + 22, micro_sz, c_dim)
      end
      r_i += 1
    end
  end

  # --- Bottom DualShock 2 Shortcut Strip (`y = 416..448`) ---
  Citrine.draw_rectangle(0, 416, 640, 32, c_bar)
  Citrine.draw_rectangle(0, 416, 640, 1, c_line)
  hint = if drawer_open
           "X: LOAD   O/▲: CLOSE   L1/R1: PAGE   L2/R2: PREV/NEXT PACK   ■: JUMP FORMAT"
         elsif stress_tour
           "SEL+X: PAUSE SOAK   L2/R2: SOAK SPEED   ■: SHADING   O: FILTER   ▲: CATALOG (#{MODEL_COUNT})"
         else
           "L1/R1: PREV/NEXT   ▲: CATALOG (#{MODEL_COUNT})   ■: SHADING   O: FILTER   SEL+X: SOAK TOUR   L2/R2: ZOOM"
         end
  ui_micro_font.draw_centered(hint, 320, 429, micro_sz, c_sub)

  Citrine.end_drawing
end

restore_materials_for_unload(cur_model, orig_textures)
cur_model.unload
ui_micro_font.unload
ui_font.unload
ui_title_font.unload
Citrine.close_window
