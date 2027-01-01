# ==============================================================================
# Advanced Showcase 29: Bare-Metal PS2 Real-Time Raytracer (R5900 + COP1 FPU)
# ==============================================================================
# Pushes the PlayStation 2 Emotion Engine (294.912 MHz MIPS R5900 + COP1 FPU)
# and Graphics Synthesizer (`DMA2 GIF IMAGE` + `TEX1_1` Hardware Bilinear Upscale)
# to deliver real-time multi-bounce analytic raytracing:
#
#   - Snell's Law + Schlick Fresnel Dielectric Crystal Glass Refraction (`IOR 1.52`)
#     with internal Beer-Lambert tinting & translucent caustic shadow transmission
#   - Multi-Bounce Mirror & Colored Metallic Reflections (`0..3` bounces)
#   - Analytic Spheres, Kay-Kajiya 3-Slab AABB Monoliths, and Procedural Floors
#     (Glossy Marble Checkerboard, Neon Synthwave Grid, Polished Obsidian Mirror)
#   - Colored Point & Directional Lights with Any-Hit Shadows & x^32 Specular
#   - 4 Real-Time PS2 Performance & Super-Resolution Modes:
#       1. `128x96`  Full-Frame (60 FPS locked)
#       2. `160x112` Full-Frame
#       3. `224x160` 2x Temporal Checkerboard Interleaved (60 FPS high clarity)
#       4. `320x224` 4-Way Progressive + Stationary RGSS Sub-Pixel Anti-Aliasing
#   - Flexible Screen Sizing (`Circle`: `640x448` Full, `512x358` Cinema, `384x268` Crisp)
#   - All camera & orbital motion scaled strictly by `Citrine.delta_time`
# ==============================================================================

require "citrine"
require "citrine/raytracer"

include Citrine

Citrine.init_window(640, 448, "PS2 Bare-Metal Real-Time Raytracer")

def scene_title(idx : Int32) : String
  case idx
  when 0 then "29 // PS2 RAYTRACER - 1: CHROME & FRESNEL GLASS"
  when 1 then "29 // PS2 RAYTRACER - 2: CORNELL BOX & MONOLITHS"
  when 2 then "29 // PS2 RAYTRACER - 3: SYNTHWAVE MIRROR OCEAN"
  else        "29 // PS2 RAYTRACER - 4: 3-BOUNCE MIRROR MATRIX"
  end
end

def scene_tab_label(idx : Int32) : String
  case idx
  when 0 then "1:GLASS ORRERY"
  when 1 then "2:CORNELL BOX"
  when 2 then "3:SYNTH OCEAN"
  else        "4:MIRROR HALL"
  end
end

def perf_mode_label(idx : Int32) : String
  case idx
  when 0 then "128x96 2X CHECKER"
  when 1 then "160x112 2X CHECKER"
  when 2 then "160x112 FULL FRAME"
  else        "256x176 4X RGSS AA"
  end
end

def viewport_mode_label(idx : Int32) : String
  case idx
  when 0 then "640x448 FULL"
  when 1 then "512x358 CINEMA"
  else        "384x268 NATIVE+"
  end
end

def apply_perf_mode!(rt : Raytracer::Engine, perf_idx : Int32, bilinear : Bool) : Nil
  if perf_idx == 0
    rt.set_resolution!(128, 96, Raytracer::ReconMode::Checkerboard2x, bilinear)
  elsif perf_idx == 1
    rt.set_resolution!(160, 112, Raytracer::ReconMode::Checkerboard2x, bilinear)
  elsif perf_idx == 2
    rt.set_resolution!(160, 112, Raytracer::ReconMode::FullFrame, bilinear)
  else
    rt.set_resolution!(256, 176, Raytracer::ReconMode::ProgressiveRGSS4, bilinear)
  end
  nil
end

# ------------------------------------------------------------------------------
# Scene Builders (Zero Heap Allocations — Writes Directly Into Pre-Allocated SoA)
# ------------------------------------------------------------------------------
def build_scene_0_orrery!(rt : Raytracer::Engine, t : Float32) : Nil
  rt.clear_primitives!
  rt.set_sky(Color.new(14, 28, 68, 255), Color.new(155, 196, 240, 255))
  rt.set_floor(0.0_f32, 0.34_f32, Color.new(232, 226, 214, 255), Raytracer::FloorStyle::MarbleCheck)
  rt.set_ambient(0.18_f32)

  # Central floating IOR 1.52 refractive crystal glass sphere (bobbing gently)
  glass_y = 1.38_f32 + Math.sin(t * 1.15_f32).to_f32 * 0.14_f32
  rt.add_sphere(
    Vector3.new(0.0_f32, glass_y, 0.65_f32),
    0.96_f32,
    Color.new(215, 246, 255, 255),
    0.15_f32,
    Raytracer::MaterialKind::Glass,
    1.52_f32
  )

  # Rear pure chrome mirror master sphere
  rt.add_sphere(
    Vector3.new(-1.55_f32, 1.18_f32, -1.65_f32),
    1.15_f32,
    Color.new(242, 246, 255, 255),
    0.88_f32,
    Raytracer::MaterialKind::Metallic
  )

  # Brushed 24K gold metallic sphere
  rt.add_sphere(
    Vector3.new(1.68_f32, 1.02_f32, -1.45_f32),
    1.00_f32,
    Color.new(255, 200, 78, 255),
    0.76_f32,
    Raytracer::MaterialKind::Metallic
  )

  # Orbiting satellite spheres (crimson, emerald, cobalt, amethyst)
  a0 = t * 0.72_f32
  rt.add_sphere(
    Vector3.new(Math.cos(a0).to_f32 * 2.75_f32, 0.56_f32, Math.sin(a0).to_f32 * 2.45_f32 - 0.3_f32),
    0.55_f32,
    Color.new(245, 58, 78, 255),
    0.42_f32,
    Raytracer::MaterialKind::Metallic
  )

  a1 = a0 + 2.094395_f32
  rt.add_sphere(
    Vector3.new(Math.cos(a1).to_f32 * 2.75_f32, 0.56_f32, Math.sin(a1).to_f32 * 2.45_f32 - 0.3_f32),
    0.55_f32,
    Color.new(52, 232, 148, 255),
    0.35_f32,
    Raytracer::MaterialKind::Diffuse
  )

  a2 = a0 + 4.188790_f32
  rt.add_sphere(
    Vector3.new(Math.cos(a2).to_f32 * 2.75_f32, 0.56_f32, Math.sin(a2).to_f32 * 2.45_f32 - 0.3_f32),
    0.55_f32,
    Color.new(75, 145, 255, 255),
    0.48_f32,
    Raytracer::MaterialKind::Metallic
  )

  # Orbiting emissive light orb + physical point light synced to its position!
  lx = Math.cos(-t * 0.85_f32).to_f32 * 3.25_f32
  lz = Math.sin(-t * 0.85_f32).to_f32 * 2.65_f32 + 0.2_f32
  ly = 2.65_f32 + Math.sin(t * 1.4_f32).to_f32 * 0.35_f32
  rt.add_sphere(
    Vector3.new(lx, ly, lz),
    0.22_f32,
    Color.new(255, 215, 130, 255),
    0.0_f32,
    Raytracer::MaterialKind::Emissive,
    2.2_f32
  )

  # Flanking architectural AABB stone/metal monolith columns
  rt.add_box(
    Vector3.new(-3.85_f32, 0.0_f32, -3.25_f32),
    Vector3.new(-3.05_f32, 2.85_f32, -2.45_f32),
    Color.new(175, 188, 214, 255),
    0.28_f32,
    Raytracer::MaterialKind::Diffuse
  )
  rt.add_box(
    Vector3.new(3.05_f32, 0.0_f32, -3.25_f32),
    Vector3.new(3.85_f32, 2.85_f32, -2.45_f32),
    Color.new(175, 188, 214, 255),
    0.28_f32,
    Raytracer::MaterialKind::Diffuse
  )

  rt.add_point_light(Vector3.new(lx, ly, lz), Color.new(255, 195, 105, 255), 1.35_f32, 16.0_f32)
  rt.add_directional_light(Vector3.new(0.48_f32, 0.82_f32, 0.38_f32), Color.new(255, 244, 224, 255), 0.72_f32)
  rt.add_point_light(Vector3.new(-2.8_f32, 2.4_f32, 2.2_f32), Color.new(95, 205, 255, 255), 0.80_f32, 14.0_f32)
  nil
end

def build_scene_1_cornell!(rt : Raytracer::Engine, t : Float32) : Nil
  rt.clear_primitives!
  rt.set_sky(Color.new(10, 12, 22, 255), Color.new(26, 30, 48, 255))
  rt.set_floor(0.0_f32, 0.22_f32, Color.new(225, 222, 214, 255), Raytracer::FloorStyle::MarbleCheck)
  rt.set_ambient(0.20_f32)

  # Classic Cornell Left Red Wall, Right Cyan Wall, Rear Ivory Wall, and Ceiling Plinth
  rt.add_box(
    Vector3.new(-3.75_f32, 0.0_f32, -3.80_f32),
    Vector3.new(-3.35_f32, 4.20_f32, 2.80_f32),
    Color.new(228, 48, 56, 255),
    0.10_f32,
    Raytracer::MaterialKind::Diffuse
  )
  rt.add_box(
    Vector3.new(3.35_f32, 0.0_f32, -3.80_f32),
    Vector3.new(3.75_f32, 4.20_f32, 2.80_f32),
    Color.new(42, 198, 225, 255),
    0.10_f32,
    Raytracer::MaterialKind::Diffuse
  )
  rt.add_box(
    Vector3.new(-3.40_f32, 0.0_f32, -3.95_f32),
    Vector3.new(3.40_f32, 4.20_f32, -3.50_f32),
    Color.new(224, 220, 210, 255),
    0.16_f32,
    Raytracer::MaterialKind::Diffuse
  )
  # Tall reflective monolith box inside the Cornell chamber
  rt.add_box(
    Vector3.new(-1.85_f32, 0.0_f32, -2.15_f32),
    Vector3.new(-0.65_f32, 2.65_f32, -0.95_f32),
    Color.new(235, 240, 250, 255),
    0.65_f32,
    Raytracer::MaterialKind::Metallic
  )
  # Short pedestal under the refractive glass sphere
  rt.add_box(
    Vector3.new(0.55_f32, 0.0_f32, -0.55_f32),
    Vector3.new(1.85_f32, 0.72_f32, 0.75_f32),
    Color.new(225, 205, 168, 255),
    0.12_f32,
    Raytracer::MaterialKind::Diffuse
  )

  # Refractive glass sphere atop pedestal + chrome & copper spheres
  rt.add_sphere(
    Vector3.new(1.20_f32, 1.54_f32, 0.10_f32),
    0.80_f32,
    Color.new(224, 248, 255, 255),
    0.14_f32,
    Raytracer::MaterialKind::Glass,
    1.50_f32
  )
  rt.add_sphere(
    Vector3.new(-1.45_f32, 0.68_f32, 0.85_f32),
    0.68_f32,
    Color.new(255, 178, 82, 255),
    0.82_f32,
    Raytracer::MaterialKind::Metallic
  )

  # Gently swaying ceiling fixture point light + cool rim light
  sway_x = Math.sin(t * 0.95_f32).to_f32 * 1.15_f32
  sway_z = Math.cos(t * 0.65_f32).to_f32 * 0.75_f32 - 0.65_f32
  rt.add_sphere(
    Vector3.new(sway_x, 3.45_f32, sway_z),
    0.24_f32,
    Color.new(255, 245, 215, 255),
    0.0_f32,
    Raytracer::MaterialKind::Emissive,
    2.4_f32
  )
  rt.add_point_light(Vector3.new(sway_x, 3.35_f32, sway_z), Color.new(255, 236, 200, 255), 1.55_f32, 18.0_f32)
  rt.add_point_light(Vector3.new(-2.2_f32, 1.8_f32, 1.8_f32), Color.new(255, 105, 120, 255), 0.55_f32, 11.0_f32)
  rt.add_point_light(Vector3.new(2.2_f32, 1.8_f32, 1.8_f32), Color.new(90, 215, 255, 255), 0.55_f32, 11.0_f32)
  nil
end

def build_scene_2_synthwave!(rt : Raytracer::Engine, t : Float32) : Nil
  rt.clear_primitives!
  rt.set_sky(Color.new(18, 6, 46, 255), Color.new(245, 64, 152, 255))
  rt.set_floor(0.0_f32, 0.58_f32, Color.new(55, 242, 255, 255), Raytracer::FloorStyle::SynthGrid)
  rt.set_ambient(0.22_f32)

  # Giant blazing synthwave sunset orb on the horizon
  rt.add_sphere(
    Vector3.new(0.0_f32, 2.25_f32, -14.5_f32),
    3.65_f32,
    Color.new(255, 142, 58, 255),
    0.0_f32,
    Raytracer::MaterialKind::Emissive,
    1.85_f32
  )

  # Hovering liquid-chrome hero sphere + crystal lens + twin cyber obelisks
  rt.add_sphere(
    Vector3.new(0.0_f32, 1.25_f32 + Math.sin(t * 1.3_f32).to_f32 * 0.18_f32, -0.65_f32),
    1.05_f32,
    Color.new(235, 245, 255, 255),
    0.92_f32,
    Raytracer::MaterialKind::Metallic
  )
  rt.add_sphere(
    Vector3.new(-1.95_f32, 0.85_f32 + Math.cos(t * 1.1_f32).to_f32 * 0.15_f32, 0.55_f32),
    0.72_f32,
    Color.new(255, 120, 235, 255),
    0.16_f32,
    Raytracer::MaterialKind::Glass,
    1.48_f32
  )
  rt.add_sphere(
    Vector3.new(1.95_f32, 0.85_f32 + Math.sin(t * 1.1_f32 + 1.2_f32).to_f32 * 0.15_f32, 0.55_f32),
    0.72_f32,
    Color.new(80, 235, 255, 255),
    0.85_f32,
    Raytracer::MaterialKind::Metallic
  )

  i = 0
  while i < 3
    zf = -2.2_f32 - i.to_f32 * 3.1_f32
    h = 2.5_f32 + i.to_f32 * 0.55_f32
    rt.add_box(
      Vector3.new(-4.35_f32, 0.0_f32, zf - 0.38_f32),
      Vector3.new(-3.55_f32, h, zf + 0.38_f32),
      Color.new(42, 26, 78, 255),
      0.55_f32,
      Raytracer::MaterialKind::Metallic
    )
    rt.add_box(
      Vector3.new(3.55_f32, 0.0_f32, zf - 0.38_f32),
      Vector3.new(4.35_f32, h, zf + 0.38_f32),
      Color.new(42, 26, 78, 255),
      0.55_f32,
      Raytracer::MaterialKind::Metallic
    )
    i += 1
  end

  rt.add_directional_light(Vector3.new(0.0_f32, 0.24_f32, -0.97_f32), Color.new(255, 132, 72, 255), 1.15_f32)
  rt.add_point_light(Vector3.new(-2.6_f32, 2.2_f32, 2.2_f32), Color.new(255, 65, 210, 255), 1.25_f32, 16.0_f32)
  rt.add_point_light(Vector3.new(2.6_f32, 2.2_f32, 2.2_f32), Color.new(60, 240, 255, 255), 1.25_f32, 16.0_f32)
  nil
end

def build_scene_3_mirror_matrix!(rt : Raytracer::Engine, t : Float32) : Nil
  rt.clear_primitives!
  rt.set_sky(Color.new(8, 16, 34, 255), Color.new(62, 108, 168, 255))
  rt.set_floor(0.0_f32, 0.68_f32, Color.new(36, 46, 66, 255), Raytracer::FloorStyle::Obsidian)
  rt.set_ambient(0.16_f32)

  # 12-sphere reflective & refractive lattice for stress-testing 3-bounce recursive reflections!
  ring = 0
  while ring < 8
    ang = ring.to_f32 * 0.7853982_f32 + t * 0.32_f32
    rad = 2.25_f32
    sx = Math.cos(ang).to_f32 * rad
    sz = Math.sin(ang).to_f32 * rad
    sy = 0.88_f32 + Math.sin(t * 1.4_f32 + ring.to_f32 * 0.8_f32).to_f32 * 0.16_f32
    col = if (ring & 3) == 0
            Color.new(245, 248, 255, 255)
          elsif (ring & 3) == 1
            Color.new(255, 202, 86, 255)
          elsif (ring & 3) == 2
            Color.new(95, 225, 255, 255)
          else
            Color.new(255, 105, 185, 255)
          end
    rt.add_sphere(Vector3.new(sx, sy, sz), 0.66_f32, col, 0.88_f32, Raytracer::MaterialKind::Metallic)
    ring += 1
  end

  # Central stacked crystal-glass & mirror core
  rt.add_sphere(
    Vector3.new(0.0_f32, 0.92_f32, 0.0_f32),
    0.85_f32,
    Color.new(220, 248, 255, 255),
    0.15_f32,
    Raytracer::MaterialKind::Glass,
    1.52_f32
  )
  rt.add_sphere(
    Vector3.new(0.0_f32, 2.38_f32 + Math.sin(t * 1.2_f32).to_f32 * 0.12_f32, 0.0_f32),
    0.58_f32,
    Color.new(255, 240, 210, 255),
    0.92_f32,
    Raytracer::MaterialKind::Metallic
  )

  # Two orbiting emissive beacon orbs
  bx = Math.cos(-t * 0.9_f32).to_f32 * 3.4_f32
  bz = Math.sin(-t * 0.9_f32).to_f32 * 3.4_f32
  rt.add_sphere(Vector3.new(bx, 2.6_f32, bz), 0.20_f32, Color.new(255, 185, 95, 255), 0.0_f32, Raytracer::MaterialKind::Emissive, 2.3_f32)
  rt.add_sphere(Vector3.new(-bx, 2.2_f32, -bz), 0.20_f32, Color.new(95, 235, 255, 255), 0.0_f32, Raytracer::MaterialKind::Emissive, 2.3_f32)

  rt.add_directional_light(Vector3.new(0.35_f32, 0.88_f32, 0.32_f32), Color.new(235, 242, 255, 255), 0.65_f32)
  rt.add_point_light(Vector3.new(bx, 2.6_f32, bz), Color.new(255, 185, 95, 255), 1.45_f32, 18.0_f32)
  rt.add_point_light(Vector3.new(-bx, 2.2_f32, -bz), Color.new(95, 235, 255, 255), 1.35_f32, 18.0_f32)
  nil
end

def draw_raytracer_hud(
  rt : Raytracer::Engine,
  scene_idx : Int32,
  perf_idx : Int32,
  vp_idx : Int32,
  paused : Bool,
) : Nil
  Citrine.draw_rectangle(10, 6, 620, 58, Color.new(8, 12, 22, 208))
  Citrine.draw_rectangle(10, 6, 620, 2, Color.new(95, 215, 255, 255))
  Citrine.draw_text(scene_title(scene_idx), 16, 11, 10, Color.new(125, 232, 255, 255))

  fps = Citrine.get_fps
  fps_eff = fps > 0 ? fps : 60
  rays = rt.last_rays_traced
  krays_per_sec = (rays * fps_eff) // 1000
  mr_whole = krays_per_sec // 1000
  mr_frac = (krays_per_sec % 1000) // 10
  mr_pad = mr_frac < 10 ? "0" : ""
  ee_ms_tenths = rt.last_trace_us // 100
  ms_w = ee_ms_tenths // 10
  ms_f = ee_ms_tenths % 10
  filt_lbl = rt.bilinear_upscale ? "BILINEAR" : "NEAREST"

  Citrine.draw_text(
    "FPS:#{fps} | EE:#{ms_w}.#{ms_f}ms | Rays:#{rays} (#{mr_whole}.#{mr_pad}#{mr_frac} MRay/s) | GS:#{filt_lbl}",
    16, 28, 9, Color.new(210, 224, 245, 255)
  )

  ti = 0
  while ti < 4
    tx = 16 + ti * 152
    act = ti == scene_idx
    Citrine.draw_rectangle(tx, 43, 146, 17, act ? Color.new(32, 74, 112, 240) : Color.new(16, 22, 36, 215))
    Citrine.draw_rectangle_lines(tx, 43, 146, 17, act ? Color.new(115, 228, 255, 255) : Color.new(52, 68, 96, 215))
    Citrine.draw_text(scene_tab_label(ti), tx + 10, 47, 9, act ? Color::White : Color.new(145, 160, 188, 255))
    ti += 1
  end

  Citrine.draw_rectangle(10, 376, 620, 66, Color.new(8, 12, 22, 214))
  Citrine.draw_rectangle(10, 376, 620, 2, Color.new(255, 196, 85, 240))

  shad_lbl = rt.shadow_mode == Raytracer::ShadowMode::Off ? "OFF" : (rt.shadow_mode == Raytracer::ShadowMode::Hard ? "KEY+CAUSTIC" : "ALL LIGHTS")
  state_lbl = paused ? "PAUSED (4X AA)" : "LIVE"
  Citrine.draw_text(
    "Mode[X]: #{perf_mode_label(perf_idx)} | Bounces[U/D]: #{rt.max_bounces} | Shadows[Sq]: #{shad_lbl}",
    16, 383, 9, Color.new(255, 225, 115, 255)
  )
  Citrine.draw_text(
    "Screen[O]: #{viewport_mode_label(vp_idx)} | Sph:#{rt.sphere_count} Box:#{rt.box_count} Lit:#{rt.light_count} | #{state_lbl}",
    16, 399, 9, Color.new(155, 238, 210, 255)
  )
  Citrine.draw_text(
    "[L1/R1] Scene  [L/R-Stick] Orbit/Zoom  [L2/R2] Height  [Tri] Filter  [Start] Pause",
    16, 417, 9, Color.new(182, 196, 220, 255)
  )
  nil
end

# ------------------------------------------------------------------------------
# Main 60 FPS Interactive PS2 Raytracing Loop
# ------------------------------------------------------------------------------
# Start in 160x112 2x Temporal Checkerboard (8,960 primary pixels/frame -> crisp & responsive!)
rt = Raytracer::Engine.new(160, 112, bilinear: true)
rt.recon_mode = Raytracer::ReconMode::Checkerboard2x
rt.max_bounces = 2
rt.shadow_mode = Raytracer::ShadowMode::Hard

camera = Camera3D.new(
  position: Vector3.new(0.0_f32, 2.35_f32, 5.45_f32),
  target: Vector3.new(0.0_f32, 1.10_f32, -0.35_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: 50.0_f32
)

scene_idx = 0
perf_idx = 1 # 160x112 2x Checkerboard default
vp_idx = 0
bilinear = true
paused = false

sim_time = 0.35_f32
cam_yaw = 0.22_f32
cam_dist = 5.45_f32
cam_height = 2.25_f32

Citrine.main_loop do
  dt = Citrine.delta_time
  dt = 0.016683_f32 if dt <= 0.0_f32 || dt > 0.25_f32

  if Citrine.button_pressed?(0, Button::R1)
    scene_idx = (scene_idx + 1) % 4
    cam_yaw = scene_idx == 1 ? 0.0_f32 : 0.22_f32
    cam_dist = scene_idx == 1 ? 5.15_f32 : (scene_idx == 3 ? 6.10_f32 : 5.45_f32)
    cam_height = scene_idx == 2 ? 1.85_f32 : 2.25_f32
    rt.max_bounces = scene_idx == 3 ? 3 : 2
    rt.invalidate_history!
  elsif Citrine.button_pressed?(0, Button::L1)
    scene_idx = (scene_idx + 3) % 4
    cam_yaw = scene_idx == 1 ? 0.0_f32 : 0.22_f32
    cam_dist = scene_idx == 1 ? 5.15_f32 : (scene_idx == 3 ? 6.10_f32 : 5.45_f32)
    cam_height = scene_idx == 2 ? 1.85_f32 : 2.25_f32
    rt.max_bounces = scene_idx == 3 ? 3 : 2
    rt.invalidate_history!
  end

  if Citrine.button_pressed?(0, Button::Cross)
    perf_idx = (perf_idx + 1) % 4
    apply_perf_mode!(rt, perf_idx, bilinear)
  end

  if Citrine.button_pressed?(0, Button::Up)
    rt.max_bounces = (rt.max_bounces + 1).clamp(0, 3)
    rt.invalidate_history!
  elsif Citrine.button_pressed?(0, Button::Down)
    rt.max_bounces = (rt.max_bounces - 1).clamp(0, 3)
    rt.invalidate_history!
  end

  if Citrine.button_pressed?(0, Button::Square)
    rt.shadow_mode = if rt.shadow_mode == Raytracer::ShadowMode::Hard
                       Raytracer::ShadowMode::AllLights
                     elsif rt.shadow_mode == Raytracer::ShadowMode::AllLights
                       Raytracer::ShadowMode::Off
                     else
                       Raytracer::ShadowMode::Hard
                     end
    rt.invalidate_history!
  end

  if Citrine.button_pressed?(0, Button::Triangle)
    bilinear = !bilinear
    apply_perf_mode!(rt, perf_idx, bilinear)
  end

  if Citrine.button_pressed?(0, Button::Circle)
    vp_idx = (vp_idx + 1) % 3
  end

  if Citrine.button_pressed?(0, Button::Start)
    paused = !paused
  end

  lx = Citrine.get_analog(0, 0)
  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)
  if lx.abs > 0.14_f32
    cam_yaw += lx * 1.35_f32 * dt
  elsif !paused && scene_idx != 1
    cam_yaw += 0.08_f32 * dt
  end
  if rx.abs > 0.14_f32
    cam_yaw += rx * 1.15_f32 * dt
  end
  if ry.abs > 0.14_f32
    cam_dist = (cam_dist + ry * 3.8_f32 * dt).clamp(2.8_f32, 10.5_f32)
  end
  if Citrine.button_down?(0, Button::R2)
    cam_height = (cam_height + 2.2_f32 * dt).clamp(0.55_f32, 5.5_f32)
  elsif Citrine.button_down?(0, Button::L2)
    cam_height = (cam_height - 2.2_f32 * dt).clamp(0.55_f32, 5.5_f32)
  end

  # Keep camera inside Cornell room bounds when viewing Scene 2
  eff_yaw = scene_idx == 1 ? cam_yaw.clamp(-0.48_f32, 0.48_f32) : cam_yaw
  camera.position = Vector3.new(
    Math.sin(eff_yaw).to_f32 * cam_dist,
    cam_height,
    Math.cos(eff_yaw).to_f32 * cam_dist
  )
  camera.target = Vector3.new(0.0_f32, scene_idx == 1 ? 1.45_f32 : 1.05_f32, scene_idx == 2 ? -1.4_f32 : -0.45_f32)

  if !paused
    sim_time += dt
  end

  if scene_idx == 0
    build_scene_0_orrery!(rt, sim_time)
  elsif scene_idx == 1
    build_scene_1_cornell!(rt, sim_time)
  elsif scene_idx == 2
    build_scene_2_synthwave!(rt, sim_time)
  else
    build_scene_3_mirror_matrix!(rt, sim_time)
  end

  rt.render!(camera, !paused)

  Citrine.draw do
    Citrine.clear_background(Color.new(6, 8, 16, 255))

    if vp_idx == 0
      rt.present(0, 0, 640, 448)
    elsif vp_idx == 1
      Citrine.draw_rectangle_lines(62, 43, 516, 362, Color.new(95, 205, 255, 220))
      rt.present(64, 45, 512, 358)
    else
      Citrine.draw_rectangle_lines(126, 88, 388, 272, Color.new(255, 205, 95, 220))
      rt.present(128, 90, 384, 268)
    end

    draw_raytracer_hud(rt, scene_idx, perf_idx, vp_idx, paused)
  end
end
