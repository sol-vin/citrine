# ==============================================================================
# Example 31: Box3D C17 3D Rigid-Body Physics Arena (sol-vin/box3d-cr C-ABI)
# ==============================================================================
# Target: Sony PlayStation 2 (MIPS R5900 EE + Graphics Synthesizer Hardware 3D)
#
# Demonstrates importing the standalone `sol-vin/box3d-cr` Crystal shard
# (`require "box3d"`) into a Citrine PS2 application—compiling all 55 unmodified
# upstream C17 translation units of Erin Catto's Box3D physics engine 100%
# in-process via Citrine's embedded Clang 24 MIPS R5900 bridge (`PATH=""` on
# desktop and inside Citrine Web Studio WebAssembly!):
#   - Shared `lib LibBox3D` structs, enums, 32-byte `aligned_alloc` pools,
#     by-value `b3WorldId`/`b3BodyId`/`b3Vec3`/`b3Quat`/`b3BoxHull`/`b3RayResult`
#     MIPS O32 aggregate passing & `sret` returns, and high-level `Box3D::World`,
#     `Box3D::Body`, `Box3D::Hull`, and `Box3D::Shape` wrappers.
#   - Dynamic 3D boxes, spheres, capsules, and `Box3D::Hull.cylinder` pillars
#     tumbling down angled ramps and stacking inside a 3D containment arena.
#   - Sweeping 3D laser sight (`world.cast_ray_closest`) visualizing real-time
#     ray-vs-hull/sphere/capsule hit points and surface normals.
#   - Interactive radial shockwave explosions (`world.explode`), body cannon
#     spawning, and 4 gravity presets at 60 FPS on the Emotion Engine.
#
# DualShock 2 Controls:
#   - Cross (X)        : Detonate radial 3D shockwave (`world.explode`)
#   - Square           : Launch high-velocity 3D rigid body into the stack
#   - Triangle         : Cycle Gravity (Earth -9.81 / Moon -2.2 / Zero-G / Invert)
#   - Circle           : Reset & re-drop 3D tower + ramp cascade
#   - L1 / R1 / Sticks : Orbit & zoom 3D camera around the physics arena
#   - Start            : Pause / resume physics simulation
# ==============================================================================

require "citrine"
require "box3d"

Citrine.init_window(640, 448, "Citrine PS2 - Box3D C17 3D Rigid-Body Physics")
Citrine.set_target_fps(60)

SHAPE_BOX      = 0
SHAPE_SPHERE   = 1
SHAPE_CAPSULE  = 2
SHAPE_CYLINDER = 3

class RigidActor
  property body : Box3D::Body
  property kind : Int32
  property sx : Float32
  property sy : Float32
  property sz : Float32
  property color : Color

  def initialize(
    @body : Box3D::Body,
    @kind : Int32,
    @sx : Float32,
    @sy : Float32,
    @sz : Float32,
    @color : Color,
  )
  end
end

def gravity_label(mode : Int32) : String
  case mode
  when 0 then "EARTH (-9.81 m/s2)"
  when 1 then "LUNAR (-2.20 m/s2)"
  when 2 then "ZERO-G (0.00 m/s2)"
  else        "INVERT (+3.80 m/s2)"
  end
end

def gravity_vec_for(mode : Int32) : Box3D::Vec3
  case mode
  when 0 then Box3D::Vec3.new(0.0_f32, -9.81_f32, 0.0_f32)
  when 1 then Box3D::Vec3.new(0.0_f32, -2.20_f32, 0.0_f32)
  when 2 then Box3D::Vec3.new(0.0_f32, 0.00_f32, 0.0_f32)
  else        Box3D::Vec3.new(0.0_f32, 3.80_f32, 0.0_f32)
  end
end

def actor_palette(idx : Int32) : Color
  case idx % 6
  when 0 then Color.new(245, 108, 88, 255)
  when 1 then Color.new(88, 198, 255, 255)
  when 2 then Color.new(255, 206, 84, 255)
  when 3 then Color.new(118, 236, 154, 255)
  when 4 then Color.new(196, 132, 255, 255)
  else        Color.new(255, 152, 92, 255)
  end
end

def wake_all_actors(actors : Array(RigidActor)) : Nil
  i = 0
  while i < actors.size
    actors[i].body.awake = true
    i += 1
  end
  nil
end

def reset_arena_stack(
  actors : Array(RigidActor),
  world : Box3D::World,
  cyl_hull : Box3D::Hull,
) : Nil
  i = 0
  while i < actors.size
    actors[i].body.destroy
    i += 1
  end
  actors.clear

  # 1. Central 3x3x2 Jenga-style 3D crate tower (6 crates)
  layer = 0
  slot = 0
  while layer < 3
    yb = 0.55_f32 + layer.to_f32 * 0.92_f32
    side = -1
    while side <= 1
      if side != 0
        offset_f = side.to_f32 * 0.62_f32
        pos = (layer & 1) == 0 ? Box3D::Vec3.new(offset_f, yb, 0.0_f32) : Box3D::Vec3.new(0.0_f32, yb, offset_f)
        rot = (layer & 1) == 0 ? Box3D::Quat.identity : Box3D::Quat.from_axis_angle(Box3D::Vec3.new(0.0_f32, 1.0_f32, 0.0_f32), Box3D::PI * 0.5_f32)
        hx = 0.42_f32
        hy = 0.42_f32
        hz = 0.95_f32
        b = world.create_dynamic_box(pos, hx, hy, hz, rotation: rot, friction: 0.65_f32, restitution: 0.12_f32)
        actors << RigidActor.new(b, SHAPE_BOX, hx * 2.0_f32, hy * 2.0_f32, hz * 2.0_f32, actor_palette(slot))
        slot += 1
      end
      side += 2
    end
    layer += 1
  end

  # 2. Rolling spheres cascading down the left & right angled ramps (4 spheres)
  si = 0
  while si < 4
    on_left = (si & 1) == 0
    rx = on_left ? (-3.35_f32 - (si // 2).to_f32 * 0.55_f32) : (3.35_f32 + (si // 2).to_f32 * 0.55_f32)
    rz = (si - 1).to_f32 * 0.45_f32
    ry = 3.15_f32 + si.to_f32 * 0.65_f32
    rad = 0.42_f32
    sb = world.create_dynamic_sphere(Box3D::Vec3.new(rx, ry, rz), rad, friction: 0.35_f32, restitution: 0.52_f32)
    actors << RigidActor.new(sb, SHAPE_SPHERE, rad * 2.0_f32, rad * 2.0_f32, rad * 2.0_f32, actor_palette(slot))
    slot += 1
    si += 1
  end

  # 3. Tumbling capsules & convex cylinder hull pillars (4 bodies)
  ci = 0
  while ci < 2
    cx = (ci == 0 ? -1.15_f32 : 1.15_f32)
    tilt = Box3D::Quat.from_euler(0.28_f32, ci.to_f32 * 0.9_f32, -0.22_f32)
    cb = world.create_dynamic_capsule(
      Box3D::Vec3.new(cx, 4.35_f32 + ci.to_f32 * 0.7_f32, -0.65_f32),
      0.42_f32,
      0.28_f32,
      rotation: tilt,
      restitution: 0.25_f32
    )
    actors << RigidActor.new(cb, SHAPE_CAPSULE, 0.56_f32, 1.40_f32, 0.56_f32, actor_palette(slot))
    slot += 1
    ci += 1
  end

  hi = 0
  while hi < 2
    hx_p = (hi == 0 ? -0.75_f32 : 0.75_f32)
    hb = world.create_body(
      kind: Box3D::BodyKind::Dynamic,
      position: Box3D::Vec3.new(hx_p, 4.8_f32 + hi.to_f32 * 0.75_f32, 0.75_f32),
      rotation: Box3D::Quat.from_euler(0.18_f32, 0.4_f32, 0.25_f32 * (hi == 0 ? 1.0_f32 : -1.0_f32))
    )
    hb.add_hull(cyl_hull, density: 1.1_f32, friction: 0.6_f32, restitution: 0.18_f32)
    actors << RigidActor.new(hb, SHAPE_CYLINDER, 0.76_f32, 1.10_f32, 0.76_f32, actor_palette(slot))
    slot += 1
    hi += 1
  end
  nil
end

# ------------------------------------------------------------------------------
# 1. Procedural Checkerboard Floor & Shaded 3D Primitive Models
# ------------------------------------------------------------------------------
chk_pixels = Array(UInt32).new(64 * 64, 0_u32)
py = 0
while py < 64
  px = 0
  while px < 64
    tile_even = (((px >> 3) + (py >> 3)) & 1) == 0
    grid_edge = ((px & 7) == 0) || ((py & 7) == 0)
    if grid_edge
      chk_pixels[py * 64 + px] = 0x803A2C22_u32
    elsif tile_even
      chk_pixels[py * 64 + px] = 0x805C4A3A_u32
    else
      chk_pixels[py * 64 + px] = 0x8042352A_u32
    end
    px += 1
  end
  py += 1
end
tex_checker = Texture.create_rgba32(64, 64, chk_pixels)

mdl_floor = Model.new(
  "arena_floor",
  [Mesh.gen_cube(12.0_f32, 0.6_f32, 12.0_f32).scale_uvs!(6.0_f32, 6.0_f32)],
  [Material.new(texture: tex_checker, color: Color.new(235, 240, 250, 255))],
  [0]
)
mdl_unit_box = Model.new(
  "unit_box",
  [Mesh.gen_cube(1.0_f32, 1.0_f32, 1.0_f32)],
  [Material.new(color: Color::White)],
  [0]
)
mdl_unit_sphere = Model.new(
  "unit_sphere",
  [Mesh.gen_sphere(0.5_f32, 10, 12)],
  [Material.new(color: Color::White)],
  [0]
)
mdl_unit_cyl = Model.new(
  "unit_cyl",
  [Mesh.gen_cylinder(0.5_f32, 1.0_f32, 12)],
  [Material.new(color: Color::White)],
  [0]
)

# ------------------------------------------------------------------------------
# 2. Initialize Box3D World, Static 3D Arena & Dynamic Rigid-Body Stack
# ------------------------------------------------------------------------------
ver = Box3D.engine_version
puts "[31_box3d_rigid_body_physics] Box3D v#{ver} initialized (double_prec=#{Box3D.double_precision?})"

world = Box3D::World.new(gravity: gravity_vec_for(0))

# Static arena floor (top surface at y = 0.0) + 4 low perimeter containment curbs + ceiling cap
world.create_static_box(Box3D::Vec3.new(0.0_f32, -0.3_f32, 0.0_f32), 6.0_f32, 0.3_f32, 6.0_f32, friction: 0.75_f32)
world.create_static_box(Box3D::Vec3.new(0.0_f32, 0.55_f32, -5.85_f32), 6.0_f32, 0.55_f32, 0.2_f32)
world.create_static_box(Box3D::Vec3.new(0.0_f32, 0.55_f32, 5.85_f32), 6.0_f32, 0.55_f32, 0.2_f32)
world.create_static_box(Box3D::Vec3.new(-5.85_f32, 0.55_f32, 0.0_f32), 0.2_f32, 0.55_f32, 6.0_f32)
world.create_static_box(Box3D::Vec3.new(5.85_f32, 0.55_f32, 0.0_f32), 0.2_f32, 0.55_f32, 6.0_f32)
world.create_static_box(Box3D::Vec3.new(0.0_f32, 9.5_f32, 0.0_f32), 6.5_f32, 0.3_f32, 6.5_f32)

# Two angled 3D deflector ramps feeding bodies toward the central tower
ramp_left_rot = Box3D::Quat.from_axis_angle(Box3D::Vec3.new(0.0_f32, 0.0_f32, 1.0_f32), -0.36_f32)
ramp_right_rot = Box3D::Quat.from_axis_angle(Box3D::Vec3.new(0.0_f32, 0.0_f32, 1.0_f32), 0.36_f32)
world.create_static_box(Box3D::Vec3.new(-3.3_f32, 1.75_f32, 0.0_f32), 1.65_f32, 0.14_f32, 1.55_f32, rotation: ramp_left_rot, friction: 0.4_f32)
world.create_static_box(Box3D::Vec3.new(3.3_f32, 1.75_f32, 0.0_f32), 1.65_f32, 0.14_f32, 1.55_f32, rotation: ramp_right_rot, friction: 0.4_f32)

# Shared 10-sided convex cylinder hull (`b3CreateCylinder`)
cyl_hull = Box3D::Hull.cylinder(1.10_f32, 0.38_f32, 0.0_f32, 10)

actors = Array(RigidActor).new(16)
reset_arena_stack(actors, world, cyl_hull)

camera = Camera3D.new(
  position: Vector3.new(0.0_f32, 5.4_f32, 9.6_f32),
  target: Vector3.new(0.0_f32, 1.5_f32, 0.0_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: 50.0_f32
)

cam_yaw = 0.35_f32
cam_dist = 9.8_f32
cam_height = 5.3_f32
gravity_mode = 0
paused = false
blast_flash = 0
recycle_cursor = 0
frame_idx = 0

# ------------------------------------------------------------------------------
# 3. 60 FPS Simulation & Hardware GS 3D Render Loop
# ------------------------------------------------------------------------------
Citrine.main_loop do
  frame_idx += 1
  dt = 1.0_f32 / 60.0_f32

  if Citrine.button_pressed?(0, Button::Start)
    paused = !paused
  end

  if Citrine.button_pressed?(0, Button::Circle)
    reset_arena_stack(actors, world, cyl_hull)
    blast_flash = 8
  end

  if Citrine.button_pressed?(0, Button::Triangle)
    gravity_mode = (gravity_mode + 1) % 4
    world.gravity = gravity_vec_for(gravity_mode)
    wake_all_actors(actors)
  end

  # Sweeping 3D laser raycast across the central arena
  sweep_ang = frame_idx.to_f32 * 0.025_f32
  laser_origin = Box3D::Vec3.new(
    Math.cos(sweep_ang).to_f32 * 4.4_f32,
    4.6_f32,
    Math.sin(sweep_ang).to_f32 * 4.4_f32
  )
  laser_target = Box3D::Vec3.new(
    Math.sin(sweep_ang * 1.7_f32).to_f32 * 1.4_f32,
    0.15_f32,
    Math.cos(sweep_ang * 1.3_f32).to_f32 * 1.4_f32
  )
  laser_delta = laser_target - laser_origin
  ray_hit = world.cast_ray_closest(laser_origin, laser_delta)

  # Cross (X): Detonate radial 3D explosion at laser hit (or arena center)
  if Citrine.button_pressed?(0, Button::Cross)
    blast_pos = ray_hit.hit ? ray_hit.point : Box3D::Vec3.new(0.0_f32, 0.5_f32, 0.0_f32)
    world.explode(blast_pos, radius: 5.5_f32, impulse_per_area: 26.0_f32, falloff: 2.0_f32)
    blast_flash = 16
  end

  # Square: Recycle oldest actor slot as a high-speed cannon projectile aimed at the stack
  if Citrine.button_pressed?(0, Button::Square) && actors.size > 0
    idx = recycle_cursor % actors.size
    recycle_cursor += 1
    act = actors[idx]
    spawn_pos = Box3D::Vec3.new(
      Math.sin(cam_yaw).to_f32 * 4.6_f32,
      3.4_f32,
      Math.cos(cam_yaw).to_f32 * 4.6_f32
    )
    inward = (Box3D::Vec3.new(0.0_f32, 1.3_f32, 0.0_f32) - spawn_pos).normalized
    act.body.set_transform(spawn_pos, Box3D::Quat.from_euler(0.4_f32, cam_yaw, 0.25_f32))
    act.body.linear_velocity = inward * 10.5_f32
    act.body.angular_velocity = Box3D::Vec3.new(3.5_f32, 5.0_f32, -2.5_f32)
    act.body.awake = true
  end

  # Camera orbit & zoom controls
  lx = Citrine.get_analog(0, 0)
  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)
  if Citrine.button_down?(0, Button::L1) || Citrine.button_down?(0, Button::Left)
    cam_yaw -= 1.4_f32 * dt
  elsif Citrine.button_down?(0, Button::R1) || Citrine.button_down?(0, Button::Right)
    cam_yaw += 1.4_f32 * dt
  elsif lx.abs > 0.15_f32
    cam_yaw += lx * 1.6_f32 * dt
  elsif rx.abs > 0.15_f32
    cam_yaw += rx * 1.6_f32 * dt
  elsif !paused
    cam_yaw += 0.18_f32 * dt
  end

  if Citrine.button_down?(0, Button::Up)
    cam_height = (cam_height + 2.5_f32 * dt).clamp(2.2_f32, 8.8_f32)
  elsif Citrine.button_down?(0, Button::Down)
    cam_height = (cam_height - 2.5_f32 * dt).clamp(2.2_f32, 8.8_f32)
  elsif ry.abs > 0.15_f32
    cam_dist = (cam_dist + ry * 4.0_f32 * dt).clamp(5.5_f32, 14.5_f32)
  end

  if !paused
    world.step(dt, 4)
  end
  blast_flash -= 1 if blast_flash > 0

  camera.position = Vector3.new(
    Math.sin(cam_yaw).to_f32 * cam_dist,
    cam_height,
    Math.cos(cam_yaw).to_f32 * cam_dist
  )

  stats = world.stats

  Citrine.draw do
    bg_r = blast_flash > 0 ? (22 + blast_flash * 3).clamp(22, 72) : 18
    Citrine.clear_background(Color.new(bg_r, 24, 38, 255))

    Citrine.draw_3d(camera) do
      axis_y = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
      axis_z = Vector3.new(0.0_f32, 0.0_f32, 1.0_f32)
      one_scale = Vector3.new(1.0_f32, 1.0_f32, 1.0_f32)

      # Static arena floor, perimeter curbs & angled ramps
      Citrine.draw_model_ex(mdl_floor, Vector3.new(0.0_f32, -0.3_f32, 0.0_f32), axis_y, 0.0_f32, one_scale, Color::White)
      curb_col = Color.new(72, 92, 124, 255)
      Draw3D.cube(0.0_f32, 0.55_f32, -5.85_f32, 12.0_f32, 1.1_f32, 0.4_f32, curb_col)
      Draw3D.cube(0.0_f32, 0.55_f32, 5.85_f32, 12.0_f32, 1.1_f32, 0.4_f32, curb_col)
      Draw3D.cube(-5.85_f32, 0.55_f32, 0.0_f32, 0.4_f32, 1.1_f32, 12.0_f32, curb_col)
      Draw3D.cube(5.85_f32, 0.55_f32, 0.0_f32, 0.4_f32, 1.1_f32, 12.0_f32, curb_col)

      ramp_scale = Vector3.new(3.3_f32, 0.28_f32, 3.1_f32)
      ramp_col = Color.new(124, 152, 196, 255)
      Citrine.draw_model_ex(mdl_unit_box, Vector3.new(-3.3_f32, 1.75_f32, 0.0_f32), axis_z, -0.36_f32, ramp_scale, ramp_col)
      Citrine.draw_model_ex(mdl_unit_box, Vector3.new(3.3_f32, 1.75_f32, 0.0_f32), axis_z, 0.36_f32, ramp_scale, ramp_col)

      # Dynamic 3D rigid bodies driven directly by Box3D quaternions & world transforms
      ai = 0
      while ai < actors.size
        act = actors[ai]
        p = act.body.position
        q = act.body.rotation
        ax = q.rotation_axis
        ang_rad = q.rotation_angle_radians

        pos_v = Vector3.new(p.x, p.y, p.z)
        axis_v = Vector3.new(ax.x, ax.y, ax.z)
        sc_v = Vector3.new(act.sx, act.sy, act.sz)
        tint = act.body.awake? ? act.color : Color.new(
          (act.color.r.to_i32 * 6 // 10),
          (act.color.g.to_i32 * 6 // 10),
          (act.color.b.to_i32 * 6 // 10),
          255
        )

        if act.kind == SHAPE_SPHERE
          Citrine.draw_model_ex(mdl_unit_sphere, pos_v, axis_v, ang_rad, sc_v, tint)
        elsif act.kind == SHAPE_CAPSULE || act.kind == SHAPE_CYLINDER
          Citrine.draw_model_ex(mdl_unit_cyl, pos_v, axis_v, ang_rad, sc_v, tint)
        else
          Citrine.draw_model_ex(mdl_unit_box, pos_v, axis_v, ang_rad, sc_v, tint)
        end
        ai += 1
      end

      # 3D Raycast Laser Emitter & Surface Hit Beacon
      Draw3D.cube(laser_origin.x, laser_origin.y, laser_origin.z, 0.22_f32, 0.22_f32, 0.22_f32, Color.new(90, 240, 255, 255))
      end_pt = ray_hit.hit ? ray_hit.point : (laser_origin + laser_delta)
      steps = 8
      si_beam = 1
      while si_beam <= steps
        t_b = si_beam.to_f32 / steps.to_f32
        bx = laser_origin.x + (end_pt.x - laser_origin.x) * t_b
        by = laser_origin.y + (end_pt.y - laser_origin.y) * t_b
        bz = laser_origin.z + (end_pt.z - laser_origin.z) * t_b
        Draw3D.cube(bx, by, bz, 0.08_f32, 0.08_f32, 0.08_f32, Color.new(255, 92, 118, 255))
        si_beam += 1
      end
      if ray_hit.hit
        hp = ray_hit.point
        hn = ray_hit.normal
        Draw3D.cube(hp.x, hp.y, hp.z, 0.24_f32, 0.24_f32, 0.24_f32, Color.new(255, 238, 92, 255))
        Draw3D.cube(
          hp.x + hn.x * 0.35_f32,
          hp.y + hn.y * 0.35_f32,
          hp.z + hn.z * 0.35_f32,
          0.14_f32, 0.14_f32, 0.14_f32,
          Color.new(110, 255, 170, 255)
        )
      end
    end

    # Top Telemetry Header
    Citrine.draw_rectangle(10, 8, 620, 48, Color.new(10, 14, 24, 218))
    Citrine.draw_rectangle(10, 8, 620, 2, Color.new(98, 214, 255, 255))
    Citrine.draw_text(
      "31 · BOX3D C17 3D PHYSICS (v#{ver}) • IN-PROCESS CLANG 24 R5900 C-ABI",
      18, 14, 11, Color.new(126, 228, 255, 255)
    )
    Citrine.draw_text(
      "FPS:#{Citrine.get_fps} | Bodies:#{stats.body_count} (Awake:#{stats.awake_body_count}) | Contacts:#{stats.contact_count} | SAT:#{stats.sat_call_count} | Mem:#{stats.byte_count // 1024}KB",
      18, 34, 9, Color.new(210, 224, 245, 255)
    )

    # Bottom Controls & Raycast Telemetry Bar
    Citrine.draw_rectangle(10, 384, 620, 56, Color.new(10, 14, 24, 218))
    Citrine.draw_rectangle(10, 384, 620, 2, Color.new(255, 196, 88, 240))
    ray_txt = if ray_hit.hit
                "RAY HIT frac=#{(ray_hit.fraction * 100.0_f32).to_i}% y=#{(ray_hit.point.y * 100.0_f32).to_i}cm (BVH:#{ray_hit.node_visits}n)"
              else
                "RAY MISS"
              end
    Citrine.draw_text(
      "Gravity[Tri]: #{gravity_label(gravity_mode)} | #{ray_txt}#{paused ? " [PAUSED]" : ""}",
      18, 392, 9, Color.new(255, 224, 120, 255)
    )
    Citrine.draw_text(
      "[X] Explode  [Sq] Cannon Body  [Tri] Gravity  [O] Reset Tower  [L1/R1/Sticks] Orbit",
      18, 412, 9, Color.new(168, 232, 198, 255)
    )
  end
end
