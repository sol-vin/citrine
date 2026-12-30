# 26 · Split-Screen Multi-Controller FPS Arena
# Demonstrates Citrine::FPS callback extensibility, hardware GS SCISSOR_1 split-screen viewports
# (1P Full / 2P Horizontal / 2P Vertical / 4P Quad), DualShock 2 Port 0 & Port 1 isolation,
# procedural AI bot `input_provider` Procs, jump-pad triggers, sprint/crouch, and player-vs-player hulls.
require "citrine"
require "citrine/fps"

SCREEN_WIDTH  = 640
SCREEN_HEIGHT = 448
TARGET_FPS    =  60

TRIGGER_JUMP_PAD_NORTH = 20
TRIGGER_JUMP_PAD_SOUTH = 21
TRIGGER_BEACON_CENTER  = 30

PLAYER_COUNT         =        4
JUMP_PAD_BOOST_VY    = 11.8_f32
ARENA_HALF_EXTENT    = 14.0_f32
WALL_HEIGHT          =  3.0_f32
PLAYER_MARKER_WIDTH  = 0.72_f32
PLAYER_MARKER_HEIGHT = 1.70_f32

BG_SKY_COLOR      = Citrine::Color.new(16_u8, 22_u8, 36_u8, 255_u8)
FLOOR_SLAB_COLOR  = Citrine::Color.new(34_u8, 42_u8, 58_u8, 255_u8)
WALL_BORDER_COLOR = Citrine::Color.new(58_u8, 72_u8, 96_u8, 255_u8)
PILLAR_COLOR      = Citrine::Color.new(86_u8, 104_u8, 136_u8, 255_u8)
JUMP_PAD_COLOR    = Citrine::Color::ORANGE
BEACON_RING_COLOR = Citrine::Color::CYAN
HUD_BADGE_BG      = Citrine::Color.new(8_u8, 12_u8, 20_u8, 196_u8)
DIVIDER_BAR_COLOR = Citrine::Color.new(110_u8, 135_u8, 175_u8, 255_u8)

PLAYER_PALETTE = StaticArray[
  Citrine::Color::CRIMSON,
  Citrine::Color::GOLD,
  Citrine::Color::SPRING_GREEN,
  Citrine::Color::MAGENTA,
]

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "26 - Split-Screen Multi-Controller FPS Arena")
Citrine.set_target_fps(TARGET_FPS)

world = Citrine::Collision3D::CollisionWorld3D.new(32, 0)
# Floor & 4 perimeter arena walls
world.add_aabb(Citrine::Vector3.new(0.0_f32, -0.5_f32, 0.0_f32), Citrine::Vector3.new(ARENA_HALF_EXTENT, 0.5_f32, ARENA_HALF_EXTENT))
world.add_aabb(Citrine::Vector3.new(0.0_f32, 1.5_f32, -ARENA_HALF_EXTENT), Citrine::Vector3.new(ARENA_HALF_EXTENT, WALL_HEIGHT, 0.5_f32))
world.add_aabb(Citrine::Vector3.new(0.0_f32, 1.5_f32, ARENA_HALF_EXTENT), Citrine::Vector3.new(ARENA_HALF_EXTENT, WALL_HEIGHT, 0.5_f32))
world.add_aabb(Citrine::Vector3.new(-ARENA_HALF_EXTENT, 1.5_f32, 0.0_f32), Citrine::Vector3.new(0.5_f32, WALL_HEIGHT, ARENA_HALF_EXTENT))
world.add_aabb(Citrine::Vector3.new(ARENA_HALF_EXTENT, 1.5_f32, 0.0_f32), Citrine::Vector3.new(0.5_f32, WALL_HEIGHT, ARENA_HALF_EXTENT))

# Four cover pillars
world.add_aabb(Citrine::Vector3.new(-5.0_f32, 1.2_f32, -5.0_f32), Citrine::Vector3.new(1.1_f32, 1.2_f32, 1.1_f32))
world.add_aabb(Citrine::Vector3.new(5.0_f32, 1.2_f32, -5.0_f32), Citrine::Vector3.new(1.1_f32, 1.2_f32, 1.1_f32))
world.add_aabb(Citrine::Vector3.new(-5.0_f32, 1.2_f32, 5.0_f32), Citrine::Vector3.new(1.1_f32, 1.2_f32, 1.1_f32))
world.add_aabb(Citrine::Vector3.new(5.0_f32, 1.2_f32, 5.0_f32), Citrine::Vector3.new(1.1_f32, 1.2_f32, 1.1_f32))

# Two launch jump-pad triggers & central scoring beacon trigger
world.add_aabb(
  Citrine::Vector3.new(0.0_f32, 0.5_f32, -7.5_f32),
  Citrine::Vector3.new(1.4_f32, 0.6_f32, 1.4_f32),
  is_trigger: true,
  user_id: TRIGGER_JUMP_PAD_NORTH
)
world.add_aabb(
  Citrine::Vector3.new(0.0_f32, 0.5_f32, 7.5_f32),
  Citrine::Vector3.new(1.4_f32, 0.6_f32, 1.4_f32),
  is_trigger: true,
  user_id: TRIGGER_JUMP_PAD_SOUTH
)
world.add_aabb(
  Citrine::Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  Citrine::Vector3.new(2.0_f32, 1.2_f32, 2.0_f32),
  layer: Citrine::Collision3D::LAYER_INTERACT,
  is_trigger: true,
  user_id: TRIGGER_BEACON_CENTER
)

rig = Citrine::FPS::SplitScreenRig.new(Citrine::FPS::SplitLayout::Quad4P, SCREEN_WIDTH, SCREEN_HEIGHT)
rig.divider_color = DIVIDER_BAR_COLOR
rig.divider_thickness = 2

scores = StaticArray[0, 0, 0, 0]
jumps = StaticArray[0, 0, 0, 0]
bot_clock = 0.0_f32

spawn_points = StaticArray[
  Citrine::Vector3.new(-8.0_f32, 0.92_f32, 8.0_f32),
  Citrine::Vector3.new(8.0_f32, 0.92_f32, 8.0_f32),
  Citrine::Vector3.new(-8.0_f32, 0.92_f32, -8.0_f32),
  Citrine::Vector3.new(8.0_f32, 0.92_f32, -8.0_f32),
]
spawn_yaws = StaticArray[0.78_f32, -0.78_f32, 2.35_f32, -2.35_f32]

PLAYER_COUNT.times do |idx|
  # P1 = Pad 0 + KB/Mouse, P2 = Pad 1, P3 & P4 = AI Bot `input_provider` Procs
  port = idx < 2 ? idx : Citrine::FPS::FPSController3D::PORT_DISABLED
  ctrl = rig.add_player(spawn_points[idx], spawn_yaws[idx], 0.0_f32, port: port, use_keyboard_mouse: idx == 0)
  ctrl.bindings = Citrine::FPS::FPSBindings.tactical_shooter
  ctrl.jump_enabled = true
  ctrl.sprint_enabled = true
  ctrl.crouch_enabled = true
  ctrl.head_bob_enabled = true
  ctrl.interact_range = 4.5_f32
  ctrl.interact_mask = Citrine::Collision3D::LAYER_INTERACT | Citrine::Collision3D::LAYER_PLAYER

  # Callback 1: Locomotion jump telemetry & DualShock 2 rumble pulse
  ctrl.on_jump do |c|
    p_i = c.player_index
    jumps[p_i] = jumps[p_i] + 1
    c.rumble_pulse(1, 140, 0.08_f32)
  end

  # Callback 2: Per-player trigger enter (Jump Pads + Central Beacon Score)
  ctrl.on_trigger_enter do |c, uid, _ci|
    if uid == TRIGGER_JUMP_PAD_NORTH || uid == TRIGGER_JUMP_PAD_SOUTH
      vel = c.velocity
      c.velocity = Citrine::Vector3.new(vel.x * 1.15_f32, JUMP_PAD_BOOST_VY, vel.z * 1.15_f32)
      c.rumble_pulse(1, 220, 0.14_f32)
    elsif uid == TRIGGER_BEACON_CENTER
      p_i = c.player_index
      scores[p_i] = scores[p_i] + 1
    end
  end

  # Callback 3: Primary interact tag boost when gazing at beacon or rival player hull
  ctrl.on_primary_interact do |c, hit|
    if hit.hit
      p_i = c.player_index
      scores[p_i] = scores[p_i] + 2
      c.rumble_pulse(1, 180, 0.10_f32)
    end
  end

  # Callback 4: Autonomous AI patrol `input_provider` Proc for Players 3 & 4
  if idx >= 2
    ctrl.input_provider do |c, dt|
      phase = bot_clock + c.player_index.to_f32 * 1.85_f32
      want_jump = ((phase * 1.7_f32).to_i32 % 5 == 0) && c.on_floor
      Citrine::FPS::FPSInputSample.new(
        move_x: (Math.sin(phase * 1.3_f32) * 0.45_f32).to_f32,
        move_fwd: 0.88_f32,
        look_x: (Math.cos(phase * 0.9_f32) * 1.35_f32 * dt).to_f32,
        look_y: (Math.sin(phase * 1.6_f32) * 0.18_f32 * dt).to_f32,
        jump_pressed: want_jump,
        sprint_down: Math.sin(phase * 0.6_f32) > 0.2
      )
    end
  end
end

rig.enable_player_collision!(world)

# Shared 3D Arena Renderer invoked automatically inside each player's scissored GS sub-viewport
rig.on_render_scene_3d do |viewer, _cam, _vp|
  Citrine.draw_cube(0.0_f32, -0.5_f32, 0.0_f32, 28.0_f32, 1.0_f32, 28.0_f32, FLOOR_SLAB_COLOR)
  Citrine.draw_grid(14, 2.0_f32)

  # Cover pillars
  Citrine.draw_cube(-5.0_f32, 1.2_f32, -5.0_f32, 2.2_f32, 2.4_f32, 2.2_f32, PILLAR_COLOR)
  Citrine.draw_cube(5.0_f32, 1.2_f32, -5.0_f32, 2.2_f32, 2.4_f32, 2.2_f32, PILLAR_COLOR)
  Citrine.draw_cube(-5.0_f32, 1.2_f32, 5.0_f32, 2.2_f32, 2.4_f32, 2.2_f32, PILLAR_COLOR)
  Citrine.draw_cube(5.0_f32, 1.2_f32, 5.0_f32, 2.2_f32, 2.4_f32, 2.2_f32, PILLAR_COLOR)

  # Perimeter markers, jump pads, and central scoring beacon
  Citrine.draw_cube(0.0_f32, 1.0_f32, -ARENA_HALF_EXTENT, 28.0_f32, 2.0_f32, 0.8_f32, WALL_BORDER_COLOR)
  Citrine.draw_cube(0.0_f32, 1.0_f32, ARENA_HALF_EXTENT, 28.0_f32, 2.0_f32, 0.8_f32, WALL_BORDER_COLOR)
  Citrine.draw_cube(0.0_f32, 0.12_f32, -7.5_f32, 2.6_f32, 0.24_f32, 2.6_f32, JUMP_PAD_COLOR)
  Citrine.draw_cube(0.0_f32, 0.12_f32, 7.5_f32, 2.6_f32, 0.24_f32, 2.6_f32, JUMP_PAD_COLOR)

  beacon_y = 1.25_f32 + (Math.sin(bot_clock * 3.0_f32) * 0.25_f32).to_f32
  Citrine.draw_cube(0.0_f32, beacon_y, 0.0_f32, 1.1_f32, 1.1_f32, 1.1_f32, BEACON_RING_COLOR)
  Citrine.draw_cube_wires(0.0_f32, beacon_y, 0.0_f32, 1.5_f32, 1.5_f32, 1.5_f32, Citrine::Color::WHITE)

  # Draw rival players' 3D avatars in every other player's viewport
  PLAYER_COUNT.times do |other_i|
    next if other_i == viewer.player_index
    other = rig.players[other_i]
    op = other.position
    avatar_h = other.crouching ? (PLAYER_MARKER_HEIGHT * 0.58_f32) : PLAYER_MARKER_HEIGHT
    Citrine.draw_cube(op.x, op.y, op.z, PLAYER_MARKER_WIDTH, avatar_h, PLAYER_MARKER_WIDTH, PLAYER_PALETTE[other_i])
    Citrine.draw_cube_wires(op.x, op.y, op.z, PLAYER_MARKER_WIDTH + 0.06_f32, avatar_h + 0.06_f32, PLAYER_MARKER_WIDTH + 0.06_f32, Citrine::Color::WHITE)
  end
end

# Shared Per-Viewport 2D HUD Callback (scissored cleanly inside each player's quadrant!)
rig.on_render_player_hud do |viewer, vp|
  p_i = viewer.player_index
  accent = PLAYER_PALETTE[p_i]
  Citrine.draw_rectangle(vp.x + 8, vp.y + 8, 178, 34, HUD_BADGE_BG)
  role = p_i < 2 ? "PAD #{p_i + 1}" : "AI BOT"
  Citrine.draw_text("P#{p_i + 1} [#{role}] PTS:#{scores[p_i]}", vp.x + 14, vp.y + 12, 10, accent)
  stance = viewer.crouching ? "CROUCH" : (viewer.sprinting ? "SPRINT" : (viewer.on_floor ? "GROUND" : "AIR"))
  Citrine.draw_text("#{stance} JMP:#{jumps[p_i]}", vp.x + 14, vp.y + 26, 10, Citrine::Color::LIGHT_GRAY)

  # Reticle centered inside this player's sub-viewport (lights up gold when gazing at a target!)
  ret_col = viewer.focused_user_id >= 0 ? Citrine::Color::GOLD : Citrine::Color::WHITE
  cx = vp.center_x
  cy = vp.center_y
  Citrine.draw_line(cx - 5, cy, cx + 5, cy, ret_col)
  Citrine.draw_line(cx, cy - 5, cx, cy + 5, ret_col)
end

layout_modes = StaticArray[
  Citrine::FPS::SplitLayout::Quad4P,
  Citrine::FPS::SplitLayout::Horizontal2P,
  Citrine::FPS::SplitLayout::Vertical2P,
  Citrine::FPS::SplitLayout::Triple3P,
  Citrine::FPS::SplitLayout::Full,
]
layout_idx = 0

puts "=== Split-Screen FPS Arena Ready (SELECT cycles 4P / 2P-H / 2P-V / 3P / 1P) ==="

while Citrine.window_open?
  dt = Citrine.get_delta_time
  dt = 0.016667_f32 if dt <= 0.0_f32
  bot_clock += dt

  # Press SELECT on Pad 0 or Pad 1 to cycle split-screen layout live
  if Citrine.button_pressed?(0, Citrine::Button::Select) || Citrine.button_pressed?(1, Citrine::Button::Select)
    layout_idx = (layout_idx + 1) % layout_modes.size
    rig.layout = layout_modes[layout_idx]
    puts "Switched SplitLayout -> #{rig.layout}"
  end

  rig.step(world, dt)

  Citrine.begin_drawing
  Citrine.clear_background(BG_SKY_COLOR)
  rig.render
  Citrine.end_drawing
end

world.free!
Citrine.close_window
