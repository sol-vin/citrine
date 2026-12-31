# 26 · Split-Screen Multi-Controller FPS Arena
# Demonstrates:
# - Interactive 4-Port Controller Sign-In Lobby (press X/R2 on any controller to register, optional AI Bots)
# - Dynamic hardware GS SCISSOR_1 split-screen setup matching player count (1P Full / 2P H or V / 3P Triple / 4P Quad)
# - R2 = Shoot (3D hitscan + plasma laser tracer + muzzle flash + recoil + HP/frags/respawn)
# - L2 = Aim Down Sights / ADS (smooth optical FOV zoom-in + centered iron-sight 3D rifle viewmodel + tighter aim)
# - Hardware 24-bit reversed-Z depth-buffered 3D arena walls, pillars, crates, barrels, characters & held guns

require "citrine"
require "citrine/fps"
require "citrine/gl"

SCREEN_WIDTH  = 640
SCREEN_HEIGHT = 448
TARGET_FPS    =  60

MAX_SLOTS              =   4
TRIGGER_JUMP_PAD_NORTH =  20
TRIGGER_JUMP_PAD_SOUTH =  21
TARGET_BEACON_UID      =  30
PLAYER_UID_BASE        = 900

ARENA_HALF_EXTENT = 14.0_f32
WALL_HEIGHT       =  3.2_f32
JUMP_PAD_BOOST_VY = 11.8_f32

HIP_FOV        =     55.0_f32
ADS_FOV        =     34.0_f32
HIP_LOOK_SENS  =     2.55_f32
ADS_LOOK_SENS  =     1.45_f32
FIRE_COOLDOWN  =     0.22_f32
RIFLE_DAMAGE   =           34
MAX_PLAYER_HP  =          100
RAD_TO_DEG_F32 = 57.29578_f32

BG_SKY_COLOR      = Citrine::Color.new(16_u8, 22_u8, 36_u8, 255_u8)
FLOOR_SLAB_COLOR  = Citrine::Color.new(34_u8, 42_u8, 58_u8, 255_u8)
WALL_NORTH_COLOR  = Citrine::Color.new(58_u8, 74_u8, 102_u8, 255_u8)
WALL_EAST_COLOR   = Citrine::Color.new(48_u8, 62_u8, 88_u8, 255_u8)
PILLAR_COLOR      = Citrine::Color.new(88_u8, 108_u8, 142_u8, 255_u8)
JUMP_PAD_COLOR    = Citrine::Color::ORANGE
BEACON_RING_COLOR = Citrine::Color::CYAN
HUD_BADGE_BG      = Citrine::Color.new(8_u8, 12_u8, 22_u8, 205_u8)
LOBBY_CARD_BG     = Citrine::Color.new(20_u8, 28_u8, 46_u8, 232_u8)
LOBBY_EMPTY_BG    = Citrine::Color.new(13_u8, 18_u8, 30_u8, 210_u8)
DIVIDER_BAR_COLOR = Citrine::Color.new(120_u8, 148_u8, 192_u8, 255_u8)

player_palette = StaticArray[
  Citrine::Color.new(240_u8, 70_u8, 88_u8, 255_u8),  # P1 Crimson
  Citrine::Color.new(255_u8, 204_u8, 56_u8, 255_u8), # P2 Gold
  Citrine::Color.new(56_u8, 232_u8, 136_u8, 255_u8), # P3 Spring Green
  Citrine::Color.new(224_u8, 92_u8, 255_u8, 255_u8), # P4 Magenta
]

class_names = StaticArray[
  "KNIGHT",
  "RANGER",
  "ROGUE",
  "MAGE",
]

def split_mode_banner(total_players : Int32, vertical_2p : Bool) : String
  case total_players
  when 0, 1
    "1P FULL SCREEN (640x448)"
  when 2
    vertical_2p ? "2P VERTICAL SPLIT (2x 320x448)" : "2P HORIZONTAL SPLIT (2x 640x224)"
  when 3
    "3P TRIPLE SPLIT (TOP P1 + BOTTOM P2/P3)"
  else
    "4P QUAD SPLIT-SCREEN (4x 320x224)"
  end
end

def choose_layout_for_count(total_players : Int32, vertical_2p : Bool) : Citrine::FPS::SplitLayout
  case total_players
  when 0, 1
    Citrine::FPS::SplitLayout::Full
  when 2
    vertical_2p ? Citrine::FPS::SplitLayout::Vertical2P : Citrine::FPS::SplitLayout::Horizontal2P
  when 3
    Citrine::FPS::SplitLayout::Triple3P
  else
    Citrine::FPS::SplitLayout::Quad4P
  end
end

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "26 - Split-Screen Multi-Controller FPS Arena")
Citrine.set_target_fps(TARGET_FPS)

# Load 3D Weapons, Character Classes & Arena Cover Props (baked CBM2 + shared GS VRAM CBT atlases)
gun_rifle = Citrine.load_model("assets/models/gun_rifle.cbm")
gun_pistol = Citrine.load_model("assets/models/gun_pistol.cbm")
char_knight = Citrine.load_model("assets/models/char_knight.cbm")
char_ranger = Citrine.load_model("assets/models/char_ranger.cbm")
char_rogue = Citrine.load_model("assets/models/char_rogue.cbm")
char_mage = Citrine.load_model("assets/models/char_mage.cbm")
prop_crate = Citrine.load_model("assets/models/prop_crate.cbm")
prop_barrel = Citrine.load_model("assets/models/prop_barrel.cbm")

char_models = StaticArray[
  char_knight,
  char_ranger,
  char_rogue,
  char_mage,
]

# Build 3D Arena Physics & Raycast Collision World
world = Citrine::Collision3D::CollisionWorld3D.new(48, 0)

# Floor & 4 perimeter solid walls
world.add_aabb(Citrine::Vector3.new(0.0_f32, -0.5_f32, 0.0_f32), Citrine::Vector3.new(ARENA_HALF_EXTENT, 0.5_f32, ARENA_HALF_EXTENT))
world.add_aabb(Citrine::Vector3.new(0.0_f32, 1.6_f32, -ARENA_HALF_EXTENT), Citrine::Vector3.new(ARENA_HALF_EXTENT, WALL_HEIGHT * 0.5_f32, 0.5_f32))
world.add_aabb(Citrine::Vector3.new(0.0_f32, 1.6_f32, ARENA_HALF_EXTENT), Citrine::Vector3.new(ARENA_HALF_EXTENT, WALL_HEIGHT * 0.5_f32, 0.5_f32))
world.add_aabb(Citrine::Vector3.new(-ARENA_HALF_EXTENT, 1.6_f32, 0.0_f32), Citrine::Vector3.new(0.5_f32, WALL_HEIGHT * 0.5_f32, ARENA_HALF_EXTENT))
world.add_aabb(Citrine::Vector3.new(ARENA_HALF_EXTENT, 1.6_f32, 0.0_f32), Citrine::Vector3.new(0.5_f32, WALL_HEIGHT * 0.5_f32, ARENA_HALF_EXTENT))

# Four central stone cover pillars
pillar_positions = StaticArray[
  Citrine::Vector3.new(-5.2_f32, 1.3_f32, -5.2_f32),
  Citrine::Vector3.new(5.2_f32, 1.3_f32, -5.2_f32),
  Citrine::Vector3.new(-5.2_f32, 1.3_f32, 5.2_f32),
  Citrine::Vector3.new(5.2_f32, 1.3_f32, 5.2_f32),
]
MAX_SLOTS.times do |pi|
  world.add_aabb(pillar_positions[pi], Citrine::Vector3.new(1.05_f32, 1.3_f32, 1.05_f32))
end

# Four sci-fi supply crate cover positions & four barrel clusters (solid world colliders!)
crate_positions = StaticArray[
  Citrine::Vector3.new(-9.0_f32, 0.0_f32, 0.0_f32),
  Citrine::Vector3.new(9.0_f32, 0.0_f32, 0.0_f32),
  Citrine::Vector3.new(0.0_f32, 0.0_f32, -10.5_f32),
  Citrine::Vector3.new(0.0_f32, 0.0_f32, 10.5_f32),
]
MAX_SLOTS.times do |ci|
  cp = crate_positions[ci]
  world.add_aabb(Citrine::Vector3.new(cp.x, 0.75_f32, cp.z), Citrine::Vector3.new(0.78_f32, 0.75_f32, 0.75_f32))
end

barrel_positions = StaticArray[
  Citrine::Vector3.new(-3.2_f32, 0.0_f32, 0.0_f32),
  Citrine::Vector3.new(3.2_f32, 0.0_f32, 0.0_f32),
  Citrine::Vector3.new(-7.6_f32, 0.0_f32, -1.6_f32),
  Citrine::Vector3.new(7.6_f32, 0.0_f32, 1.6_f32),
]
MAX_SLOTS.times do |bi|
  bp = barrel_positions[bi]
  world.add_cylinder_y(Citrine::Vector3.new(bp.x, 0.56_f32, bp.z), 0.38_f32, 0.56_f32)
end

# Two launch jump-pad triggers & central shootable energy beacon sphere
world.add_aabb(
  Citrine::Vector3.new(0.0_f32, 0.5_f32, -7.2_f32),
  Citrine::Vector3.new(1.35_f32, 0.55_f32, 1.35_f32),
  is_trigger: true,
  user_id: TRIGGER_JUMP_PAD_NORTH
)
world.add_aabb(
  Citrine::Vector3.new(0.0_f32, 0.5_f32, 7.2_f32),
  Citrine::Vector3.new(1.35_f32, 0.55_f32, 1.35_f32),
  is_trigger: true,
  user_id: TRIGGER_JUMP_PAD_SOUTH
)
beacon_collider_idx = world.add_sphere(
  Citrine::Vector3.new(0.0_f32, 1.45_f32, 0.0_f32),
  0.72_f32,
  layer: Citrine::Collision3D::LAYER_INTERACT,
  is_trigger: false,
  user_id: TARGET_BEACON_UID
)

spawn_points = StaticArray[
  Citrine::Vector3.new(-9.5_f32, 0.92_f32, 9.5_f32),
  Citrine::Vector3.new(9.5_f32, 0.92_f32, -9.5_f32),
  Citrine::Vector3.new(-9.5_f32, 0.92_f32, -9.5_f32),
  Citrine::Vector3.new(9.5_f32, 0.92_f32, 9.5_f32),
]
spawn_yaws = StaticArray[0.785_f32, -2.356_f32, 2.356_f32, -0.785_f32]

# Pre-allocate 4 FPSController3D slots inside SplitScreenRig (reconfigured dynamically on match start!)
rig = Citrine::FPS::SplitScreenRig.new(Citrine::FPS::SplitLayout::Full, SCREEN_WIDTH, SCREEN_HEIGHT)
rig.divider_color = DIVIDER_BAR_COLOR
rig.divider_thickness = 2

# Combat & Lobby State Arrays
in_lobby = true
vertical_2p_pref = false
bot_fill_count = 0
active_player_count = 1
world_clock = 0.0_f32
beacon_flash = 0.0_f32

port_signed_in = StaticArray[false, false, false, false]
port_char_choice = StaticArray[0, 1, 2, 3]

slot_is_bot = StaticArray[false, false, false, false]
slot_hw_port = StaticArray[0, 1, 2, 3]
slot_char_idx = StaticArray[0, 1, 2, 3]
slot_color_idx = StaticArray[0, 1, 2, 3]

player_hp = StaticArray[MAX_PLAYER_HP, MAX_PLAYER_HP, MAX_PLAYER_HP, MAX_PLAYER_HP]
scores = StaticArray[0, 0, 0, 0]
jumps = StaticArray[0, 0, 0, 0]
ads_blend = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
fire_timer = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
recoil_amt = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
hit_marker_timer = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
hurt_flash_timer = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]

# 3D Laser Tracer Ring (4 slots — one per player slot, zero heap allocations!)
tracer_ttl = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
tracer_sx = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
tracer_sy = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
tracer_sz = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
tracer_ex = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
tracer_ey = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
tracer_ez = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
bot_want_shoot = StaticArray[false, false, false, false]
bot_want_aim = StaticArray[false, false, false, false]

# Shooter bindings: R2 = Shoot (Primary), L2 = Aim/ADS (polled continuously), Cross = Jump, Circle = Crouch, L3 = Sprint
shooter_bindings = Citrine::FPS::FPSBindings.new(
  jump_button: Citrine::Button::Cross,
  crouch_button: Citrine::Button::Circle,
  sprint_button: Citrine::Button::L3,
  primary_button_a: Citrine::Button::R2,
  primary_button_b: -1,
  primary_button_c: -1,
  secondary_button_a: Citrine::Button::L2,
  secondary_button_b: -1,
  secondary_button_c: -1
)

MAX_SLOTS.times do |idx|
  ctrl = rig.add_player(spawn_points[idx], spawn_yaws[idx], 0.0_f32, port: idx, use_keyboard_mouse: idx == 0)
  ctrl.bindings = shooter_bindings
  ctrl.fov = HIP_FOV
  ctrl.jump_enabled = true
  ctrl.sprint_enabled = true
  ctrl.crouch_enabled = true
  ctrl.head_bob_enabled = true
  ctrl.interact_range = 32.0_f32
  ctrl.interact_radius = 0.12_f32
  ctrl.interact_mask = Citrine::Collision3D::LAYER_INTERACT | Citrine::Collision3D::LAYER_PLAYER

  ctrl.on_jump do |c|
    p_i = c.player_index
    jumps[p_i] = jumps[p_i] + 1
    c.rumble_pulse(1, 130, 0.07_f32)
  end

  ctrl.on_trigger_enter do |c, uid, _ci|
    if uid == TRIGGER_JUMP_PAD_NORTH || uid == TRIGGER_JUMP_PAD_SOUTH
      vel = c.velocity
      c.velocity = Citrine::Vector3.new(vel.x * 1.15_f32, JUMP_PAD_BOOST_VY, vel.z * 1.15_f32)
      c.rumble_pulse(1, 210, 0.12_f32)
    end
  end
end

rig.enable_player_collision!(world, PLAYER_UID_BASE)

# Shared 3D Arena & Viewmodel Renderer (scissored & hardware Z-buffered per active player viewport)
rig.on_render_scene_3d do |viewer, cam, _vp|
  v_idx = viewer.player_index

  # 1. Z-buffered Arena Floor, Grid, Shaded Perimeter Walls & Stone Cover Pillars
  Citrine.draw_cube(0.0_f32, -0.5_f32, 0.0_f32, 28.0_f32, 1.0_f32, 28.0_f32, FLOOR_SLAB_COLOR)
  Citrine.draw_grid(14, 2.0_f32)

  Citrine.draw_cube(0.0_f32, 1.6_f32, -ARENA_HALF_EXTENT, 28.6_f32, WALL_HEIGHT, 0.9_f32, WALL_NORTH_COLOR)
  Citrine.draw_cube(0.0_f32, 1.6_f32, ARENA_HALF_EXTENT, 28.6_f32, WALL_HEIGHT, 0.9_f32, WALL_NORTH_COLOR)
  Citrine.draw_cube(-ARENA_HALF_EXTENT, 1.6_f32, 0.0_f32, 0.9_f32, WALL_HEIGHT, 28.6_f32, WALL_EAST_COLOR)
  Citrine.draw_cube(ARENA_HALF_EXTENT, 1.6_f32, 0.0_f32, 0.9_f32, WALL_HEIGHT, 28.6_f32, WALL_EAST_COLOR)

  MAX_SLOTS.times do |pi|
    pp = pillar_positions[pi]
    Citrine.draw_cube(pp.x, pp.y, pp.z, 2.1_f32, 2.6_f32, 2.1_f32, PILLAR_COLOR)
  end

  # 2. Textured 3D Sci-Fi Supply Crates & Explosive Barrels
  MAX_SLOTS.times do |ci|
    Citrine.draw_model(prop_crate, crate_positions[ci], 1.0_f32, Citrine::Color::WHITE)
    Citrine.draw_model(prop_barrel, barrel_positions[ci], 1.0_f32, Citrine::Color::WHITE)
  end

  # 3. Jump Pads & Central Shootable Energy Beacon
  Citrine.draw_cube(0.0_f32, 0.12_f32, -7.2_f32, 2.5_f32, 0.24_f32, 2.5_f32, JUMP_PAD_COLOR)
  Citrine.draw_cube(0.0_f32, 0.12_f32, 7.2_f32, 2.5_f32, 0.24_f32, 2.5_f32, JUMP_PAD_COLOR)

  beacon_y = 1.45_f32 + (Math.sin(world_clock * 3.2_f32) * 0.22_f32).to_f32
  b_col = beacon_flash > 0.0_f32 ? Citrine::Color::GOLD : BEACON_RING_COLOR
  Citrine.draw_cube(0.0_f32, beacon_y, 0.0_f32, 0.95_f32, 0.95_f32, 0.95_f32, b_col)
  Citrine.draw_cube_wires(0.0_f32, beacon_y, 0.0_f32, 1.32_f32, 1.32_f32, 1.32_f32, Citrine::Color::WHITE)

  # 4. Rival Players: 3D Character Model + Held 3rd-Person Gun + Team Ring
  live_cnt = rig.active_viewport_count
  other_i = 0
  while other_i < live_cnt
    if other_i != v_idx
      other = rig.players[other_i]
      op = other.position
      hull_hy = other.crouching ? 0.52_f32 : 0.9145_f32
      foot_y = op.y - hull_hy
      c_scale_y = other.crouching ? 0.50_f32 : 0.74_f32
      team_col = player_palette[slot_color_idx[other_i]]
      hurt_tint = hurt_flash_timer[other_i] > 0.0_f32 ? Citrine::Color::RED : Citrine::Color::WHITE

      # KayKit character faces +Z in glTF local space -> rotate by (PI - other.yaw) around +Y to match look_direction!
      char_mdl = char_models[slot_char_idx[other_i]]
      Citrine.draw_model_ex(
        char_mdl,
        Citrine::Vector3.new(op.x, foot_y, op.z),
        Citrine::Vector3.up,
        Math::PI.to_f32 - other.yaw,
        Citrine::Vector3.new(0.74_f32, c_scale_y, 0.74_f32),
        hurt_tint
      )

      # Team base indicator plate under feet so team color is unmistakable at long range
      Citrine.draw_cube(op.x, foot_y + 0.03_f32, op.z, 0.85_f32, 0.06_f32, 0.85_f32, team_col)

      # 3rd-person held weapon positioned at rival's right hand & aligned to rival's yaw/pitch
      o_fwd = other.flat_forward
      o_rgt = other.flat_right
      hand_x = op.x + o_rgt.x * 0.34_f32 + o_fwd.x * 0.36_f32
      hand_y = foot_y + (other.crouching ? 0.62_f32 : 0.98_f32)
      hand_z = op.z + o_rgt.z * 0.34_f32 + o_fwd.z * 0.36_f32
      GL.push_matrix
      GL.translate(hand_x, hand_y, hand_z)
      GL.rotate(-other.yaw * RAD_TO_DEG_F32, 0.0_f32, 1.0_f32, 0.0_f32)
      GL.rotate(other.pitch * RAD_TO_DEG_F32, 1.0_f32, 0.0_f32, 0.0_f32)
      GL.rotate(-90.0_f32, 0.0_f32, 1.0_f32, 0.0_f32)
      Citrine.draw_model(gun_pistol, Citrine::Vector3.zero, 0.85_f32, Citrine::Color::WHITE)
      GL.pop_matrix
    end
    other_i += 1
  end

  # 5. Active 3D Plasma Laser Tracer Beams & Impact Sparks (visible to ALL players!)
  ti = 0
  while ti < live_cnt
    if tracer_ttl[ti] > 0.0_f32
      t_col = player_palette[slot_color_idx[ti]]
      sx = tracer_sx[ti]; sy = tracer_sy[ti]; sz = tracer_sz[ti]
      ex = tracer_ex[ti]; ey = tracer_ey[ti]; ez = tracer_ez[ti]

      GL.depth_test(true)
      GL.depth_mask(false)
      GL.blend_mode(GL::BLEND_ADD)
      GL.cull_face(GL::CULL_NONE)
      GL.begin(GL::QUADS)
      GL.color(t_col)
      # Horizontal & vertical crossed glowing beam ribbons
      GL.vertex(sx - 0.025_f32, sy, sz)
      GL.vertex(sx + 0.025_f32, sy, sz)
      GL.vertex(ex + 0.025_f32, ey, ez)
      GL.vertex(ex - 0.025_f32, ey, ez)

      GL.color(Citrine::Color::WHITE)
      GL.vertex(sx, sy - 0.025_f32, sz)
      GL.vertex(sx, sy + 0.025_f32, sz)
      GL.vertex(ex, ey + 0.025_f32, ez)
      GL.vertex(ex, ey - 0.025_f32, ez)
      GL.end
      GL.blend_mode(GL::BLEND_NONE)
      GL.depth_mask(true)

      # Impact spark cube at hit point
      Citrine.draw_cube(ex, ey, ez, 0.20_f32, 0.20_f32, 0.20_f32, t_col)
    end
    ti += 1
  end

  # 6. First-Person 3D Rifle Viewmodel (lerps smoothly into centered ADS iron-sights when holding L2!)
  ads_t = ads_blend[v_idx]
  rec_t = recoil_amt[v_idx]

  # Camera basis vectors (incorporating head-bob from `cam.position`)
  cp = cam.position
  ct = cam.target
  fx = ct.x - cp.x; fy = ct.y - cp.y; fz = ct.z - cp.z
  flen = Math.sqrt(fx * fx + fy * fy + fz * fz).to_f32
  if flen > 0.0001_f32
    fx /= flen; fy /= flen; fz /= flen
  else
    fx = 0.0_f32; fy = 0.0_f32; fz = -1.0_f32
  end
  rgt = viewer.flat_right
  # True camera up = rgt x fwd
  ux = rgt.y * fz - rgt.z * fy
  uy = rgt.z * fx - rgt.x * fz
  uz = rgt.x * fy - rgt.y * fx

  off_r = 0.135_f32 * (1.0_f32 - ads_t)
  off_u = -0.118_f32 - (0.024_f32 * ads_t) + (rec_t * 0.008_f32)
  off_f = 0.520_f32 - (0.045_f32 * ads_t) - (rec_t * 0.042_f32)

  vm_x = cp.x + rgt.x * off_r + ux * off_u + fx * off_f
  vm_y = cp.y + rgt.y * off_r + uy * off_u + fy * off_f
  vm_z = cp.z + rgt.z * off_r + uz * off_u + fz * off_f

  GL.push_matrix
  GL.translate(vm_x, vm_y, vm_z)
  GL.rotate(-viewer.yaw * RAD_TO_DEG_F32, 0.0_f32, 1.0_f32, 0.0_f32)
  GL.rotate((viewer.pitch * RAD_TO_DEG_F32) + (rec_t * 4.2_f32), 1.0_f32, 0.0_f32, 0.0_f32)
  GL.rotate(-90.0_f32, 0.0_f32, 1.0_f32, 0.0_f32)
  Citrine.draw_model(gun_rifle, Citrine::Vector3.zero, 0.52_f32, Citrine::Color::WHITE)
  GL.pop_matrix

  # Muzzle flash glow cube at barrel tip right after firing R2
  if rec_t > 0.62_f32
    muz_f = off_f + 0.42_f32
    mx = cp.x + rgt.x * off_r + ux * (off_u + 0.05_f32) + fx * muz_f
    my = cp.y + rgt.y * off_r + uy * (off_u + 0.05_f32) + fy * muz_f
    mz = cp.z + rgt.z * off_r + uz * (off_u + 0.05_f32) + fz * muz_f
    Citrine.draw_cube(mx, my, mz, 0.09_f32, 0.09_f32, 0.09_f32, Citrine::Color::GOLD)
  end
end

# Per-Viewport 2D Tactical Shooter HUD (Health bar, Frags, ADS zoom badge, Dynamic Crosshair & Hit Marker)
rig.on_render_player_hud do |viewer, vp|
  p_i = viewer.player_index
  accent = player_palette[slot_color_idx[p_i]]
  role_str = slot_is_bot[p_i] ? "BOT" : "PAD #{slot_hw_port[p_i] + 1}"
  cls_str = class_names[slot_char_idx[p_i]]

  # Hurt vignette border flash
  if hurt_flash_timer[p_i] > 0.0_f32
    hurt_col = Citrine::Color.new(235_u8, 40_u8, 50_u8, 95_u8)
    Citrine.draw_rectangle(vp.x, vp.y, vp.width, 6, hurt_col)
    Citrine.draw_rectangle(vp.x, vp.bottom - 6, vp.width, 6, hurt_col)
  end

  Citrine.draw_rectangle(vp.x + 8, vp.y + 8, 194, 44, HUD_BADGE_BG)
  Citrine.draw_text("P#{p_i + 1} #{cls_str} [#{role_str}]", vp.x + 14, vp.y + 12, 10, accent)
  Citrine.draw_text("FRAGS: #{scores[p_i]}   HP: #{player_hp[p_i]}", vp.x + 14, vp.y + 25, 10, Citrine::Color::WHITE)

  # Compact health bar
  hp_w = ((player_hp[p_i].clamp(0, MAX_PLAYER_HP) * 180) // MAX_PLAYER_HP)
  Citrine.draw_rectangle(vp.x + 14, vp.y + 40, 180, 6, Citrine::Color.new(40_u8, 46_u8, 62_u8, 255_u8))
  hp_col = player_hp[p_i] > 35 ? accent : Citrine::Color::RED
  Citrine.draw_rectangle(vp.x + 14, vp.y + 40, hp_w, 6, hp_col) if hp_w > 0

  # Bottom-left prompt inside P1 viewport
  if p_i == 0
    Citrine.draw_rectangle(vp.x + 8, vp.bottom - 22, 232, 16, HUD_BADGE_BG)
    Citrine.draw_text("[L2] AIM  [R2] SHOOT  [SEL] LOBBY", vp.x + 12, vp.bottom - 18, 10, Citrine::Color::LIGHT_GRAY)
  end

  # Dynamic Reticle: tightens into precision ADS optic when holding L2!
  cx = vp.center_x
  cy = vp.center_y
  ads_t = ads_blend[p_i]
  gap = (7.0_f32 - ads_t * 4.0_f32).to_i32
  arm = (6.0_f32 - ads_t * 2.0_f32).to_i32
  on_target = viewer.focused_user_id >= 0
  ret_col = on_target ? Citrine::Color::GOLD : (ads_t > 0.5_f32 ? Citrine::Color::CYAN : Citrine::Color::WHITE)

  Citrine.draw_line(cx - gap - arm, cy, cx - gap, cy, ret_col)
  Citrine.draw_line(cx + gap, cy, cx + gap + arm, cy, ret_col)
  Citrine.draw_line(cx, cy - gap - arm, cx, cy - gap, ret_col)
  Citrine.draw_line(cx, cy + gap, cx, cy + gap + arm, ret_col)

  if ads_t > 0.35_f32
    Citrine.draw_rectangle_lines(cx - 18, cy - 14, 36, 28, Citrine::Color.new(80_u8, 220_u8, 255_u8, 150_u8))
    Citrine.draw_text("ZOOM", cx - 14, cy + 18, 10, Citrine::Color::CYAN)
  end

  # Hit confirmation 'X' marker
  if hit_marker_timer[p_i] > 0.0_f32
    Citrine.draw_line(cx - 6, cy - 6, cx + 6, cy + 6, Citrine::Color::GOLD)
    Citrine.draw_line(cx + 6, cy - 6, cx - 6, cy + 6, Citrine::Color::GOLD)
  end
end

lobby_cam = Citrine::Camera3D.new(
  position: Citrine::Vector3.new(0.0_f32, 2.25_f32, 5.4_f32),
  target: Citrine::Vector3.new(0.0_f32, 1.05_f32, 0.0_f32),
  up: Citrine::Vector3.up,
  fovy: 45.0_f32,
  projection: 0
)

puts "=== Split-Screen FPS Arena Ready (Controller Sign-In Lobby Active) ==="

while Citrine.window_open?
  dt = Citrine.get_delta_time
  dt = 0.016667_f32 if dt <= 0.0_f32
  dt = 0.05_f32 if dt > 0.05_f32
  world_clock += dt
  beacon_flash = (beacon_flash - dt).clamp(0.0_f32, 1.0_f32)

  # Keep shootable floating beacon collider synced to visual bob height
  beacon_live_y = 1.45_f32 + (Math.sin(world_clock * 3.2_f32) * 0.22_f32).to_f32
  world.set_collider_position(beacon_collider_idx, Citrine::Vector3.new(0.0_f32, beacon_live_y, 0.0_f32))

  if in_lobby
    # =========================================================================
    # PHASE 1: 4-CONTROLLER SIGN-IN & SPLIT-SCREEN REGISTRATION LOBBY
    # =========================================================================
    human_count = 0
    start_requested = false

    MAX_SLOTS.times do |port_i|
      # Press X or R2 on any controller (0..3) to register / sign in!
      if Citrine.button_pressed?(port_i, Citrine::Button::Cross) || Citrine.button_pressed?(port_i, Citrine::Button::R2)
        port_signed_in[port_i] = true
      end
      # Press Circle to sign out
      if Citrine.button_pressed?(port_i, Citrine::Button::Circle)
        port_signed_in[port_i] = false
      end
      # D-Pad Up/Down cycles character class (Knight / Ranger / Rogue / Mage) for signed-in pad
      if port_signed_in[port_i]
        if Citrine.button_pressed?(port_i, Citrine::Button::Up)
          port_char_choice[port_i] = (port_char_choice[port_i] + 3) % 4
        elsif Citrine.button_pressed?(port_i, Citrine::Button::Down)
          port_char_choice[port_i] = (port_char_choice[port_i] + 1) % 4
        end
      end
      # Triangle cycles AI Bot fill count (0..3) so solo players can also test 2P/3P/4P split-screen!
      if Citrine.button_pressed?(port_i, Citrine::Button::Triangle)
        bot_fill_count = (bot_fill_count + 1) % 4
      end
      # D-Pad Left/Right toggles 2P Horizontal vs 2P Vertical preference
      if Citrine.button_pressed?(port_i, Citrine::Button::Left) || Citrine.button_pressed?(port_i, Citrine::Button::Right)
        vertical_2p_pref = !vertical_2p_pref
      end
      if Citrine.button_pressed?(port_i, Citrine::Button::Start)
        start_requested = true
        if !port_signed_in[0] && !port_signed_in[1] && !port_signed_in[2] && !port_signed_in[3]
          port_signed_in[port_i] = true
        end
      end
      human_count += 1 if port_signed_in[port_i]
    end

    max_bots_allowed = (MAX_SLOTS - human_count).clamp(0, 3)
    eff_bots = bot_fill_count.clamp(0, max_bots_allowed)
    preview_total = human_count + eff_bots

    if start_requested && preview_total >= 1
      # Pack signed-in human controllers into contiguous split-screen slots 0..(human_count-1), followed by AI bots!
      write_slot = 0
      used_colors = StaticArray[false, false, false, false]

      MAX_SLOTS.times do |port_i|
        if port_signed_in[port_i] && write_slot < MAX_SLOTS
          slot_is_bot[write_slot] = false
          slot_hw_port[write_slot] = port_i
          slot_char_idx[write_slot] = port_char_choice[port_i]
          slot_color_idx[write_slot] = port_i
          used_colors[port_i] = true
          write_slot += 1
        end
      end

      bi = 0
      while bi < eff_bots && write_slot < MAX_SLOTS
        slot_is_bot[write_slot] = true
        slot_hw_port[write_slot] = Citrine::FPS::FPSController3D::PORT_DISABLED
        # Pick distinct color & class for AI bot
        bot_col = 0
        MAX_SLOTS.times do |ci|
          if !used_colors[ci]
            bot_col = ci
            used_colors[ci] = true
            break
          end
        end
        slot_color_idx[write_slot] = bot_col
        slot_char_idx[write_slot] = (bot_col + 1) % 4
        write_slot += 1
        bi += 1
      end

      active_player_count = write_slot.clamp(1, MAX_SLOTS)
      rig.layout = choose_layout_for_count(active_player_count, vertical_2p_pref)

      # Configure each FPSController3D slot & enable solid hulls ONLY for participating players
      MAX_SLOTS.times do |si|
        ctrl = rig.players[si]
        if si < active_player_count
          ctrl.port = slot_hw_port[si]
          ctrl.use_keyboard_mouse = (!slot_is_bot[si] && slot_hw_port[si] == 0)
          ctrl.spawn_at(spawn_points[si], spawn_yaws[si], 0.0_f32)
          ctrl.fov = HIP_FOV
          ctrl.look_sensitivity = HIP_LOOK_SENS
          world.set_collider_enabled(ctrl.body_collider_index, true)
          world.set_collider_position(ctrl.body_collider_index, spawn_points[si])

          if slot_is_bot[si]
            ctrl.input_provider do |c, step_dt|
              b_idx = c.player_index
              # AI Bot seeks nearest rival player & fires R2 bursts!
              my_p = c.position
              best_d2 = 9999.0_f32
              tx = 0.0_f32
              tz = 0.0_f32
              ri = 0
              while ri < active_player_count
                if ri != b_idx
                  rp = rig.players[ri].position
                  dx = rp.x - my_p.x
                  dz = rp.z - my_p.z
                  d2 = dx * dx + dz * dz
                  if d2 < best_d2
                    best_d2 = d2
                    tx = dx
                    tz = dz
                  end
                end
                ri += 1
              end

              desired_yaw = Math.atan2(tx, -tz).to_f32
              diff = desired_yaw - c.yaw
              while diff > Math::PI.to_f32
                diff -= (Math::PI.to_f32 * 2.0_f32)
              end
              while diff < -Math::PI.to_f32
                diff += (Math::PI.to_f32 * 2.0_f32)
              end

              phase = world_clock + b_idx.to_f32 * 1.9_f32
              aligned = diff.abs < 0.24_f32 && best_d2 < 320.0_f32
              bot_want_aim[b_idx] = aligned && best_d2 > 36.0_f32
              bot_want_shoot[b_idx] = aligned && ((phase * 4.0_f32).to_i32 % 3 == 0)

              Citrine::FPS::FPSInputSample.new(
                move_x: (Math.sin(phase * 1.4_f32) * 0.55_f32).to_f32,
                move_fwd: best_d2 > 22.0_f32 ? 0.85_f32 : -0.25_f32,
                look_x: (diff.clamp(-1.0_f32, 1.0_f32) * 2.2_f32 * step_dt).to_f32,
                look_y: (-c.pitch * 1.8_f32 * step_dt).to_f32,
                jump_pressed: ((phase * 1.3_f32).to_i32 % 7 == 0) && c.on_floor,
                sprint_down: best_d2 > 75.0_f32
              )
            end
          else
            ctrl.input_provider = nil
          end
        else
          ctrl.port = Citrine::FPS::FPSController3D::PORT_DISABLED
          ctrl.use_keyboard_mouse = false
          ctrl.input_provider = nil
          world.set_collider_enabled(ctrl.body_collider_index, false)
        end

        player_hp[si] = MAX_PLAYER_HP
        scores[si] = 0
        jumps[si] = 0
        ads_blend[si] = 0.0_f32
        fire_timer[si] = 0.0_f32
        recoil_amt[si] = 0.0_f32
        hit_marker_timer[si] = 0.0_f32
        hurt_flash_timer[si] = 0.0_f32
        tracer_ttl[si] = 0.0_f32
      end

      in_lobby = false
      puts "[CITRINE] Launched FPS Match: #{active_player_count}P -> #{rig.layout}"
    end

    # Render Lobby 3D Stage Showcase + 4-Port Sign-In Cards
    Citrine.begin_drawing
    Citrine.clear_background(BG_SKY_COLOR)
    Citrine.reset_viewport

    Citrine.begin_mode_3d(lobby_cam)
    Citrine.draw_cube(0.0_f32, -0.15_f32, 0.0_f32, 10.0_f32, 0.3_f32, 5.0_f32, FLOOR_SLAB_COLOR)
    Citrine.draw_grid(10, 1.0_f32)
    MAX_SLOTS.times do |port_i|
      ped_x = -2.55_f32 + port_i.to_f32 * 1.70_f32
      p_col = port_signed_in[port_i] ? player_palette[port_i] : Citrine::Color.new(52_u8, 62_u8, 82_u8, 255_u8)
      Citrine.draw_cube(ped_x, 0.06_f32, 0.0_f32, 1.15_f32, 0.12_f32, 1.15_f32, p_col)
      if port_signed_in[port_i]
        Citrine.draw_model_ex(
          char_models[port_char_choice[port_i]],
          Citrine::Vector3.new(ped_x, 0.12_f32, 0.0_f32),
          Citrine::Vector3.up,
          world_clock * 1.1_f32 + port_i.to_f32 * 0.8_f32,
          Citrine::Vector3.new(0.68_f32, 0.68_f32, 0.68_f32),
          Citrine::Color::WHITE
        )
      else
        Citrine.draw_model_ex(
          gun_rifle,
          Citrine::Vector3.new(ped_x, 0.72_f32, 0.0_f32),
          Citrine::Vector3.up,
          world_clock * 1.4_f32 + port_i.to_f32,
          Citrine::Vector3.new(0.85_f32, 0.85_f32, 0.85_f32),
          Citrine::Color::GRAY
        )
      end
    end
    Citrine.end_mode_3d

    # Top Header Banner
    Citrine.draw_rectangle(0, 0, SCREEN_WIDTH, 56, HUD_BADGE_BG)
    Citrine.draw_text("CITRINE ARENA  //  CONTROLLER SIGN-IN LOBBY", 20, 10, 16, Citrine::Color::GOLD)
    Citrine.draw_text("PRESS [X] OR [R2] ON EACH CONTROLLER TO REGISTER  |  [O] LEAVE  |  [UP/DN] HERO", 20, 34, 10, Citrine::Color::CYAN)

    # Four Controller Registration Cards across the bottom half
    MAX_SLOTS.times do |port_i|
      cx = 16 + port_i * 154
      cy = 248
      cw = 146
      ch = 128
      joined = port_signed_in[port_i]
      accent = player_palette[port_i]
      Citrine.draw_rectangle(cx, cy, cw, ch, joined ? LOBBY_CARD_BG : LOBBY_EMPTY_BG)
      Citrine.draw_rectangle_lines(cx, cy, cw, ch, joined ? accent : Citrine::Color::DARK_GRAY)
      Citrine.draw_rectangle(cx, cy, cw, 22, joined ? accent : Citrine::Color.new(38_u8, 46_u8, 66_u8, 255_u8))
      hdr_txt_col = joined ? Citrine::Color::BLACK : Citrine::Color::LIGHT_GRAY
      Citrine.draw_text("CONTROLLER #{port_i + 1}", cx + 14, cy + 6, 10, hdr_txt_col)

      if joined
        Citrine.draw_text("SIGNED IN!", cx + 32, cy + 34, 12, accent)
        Citrine.draw_text("CLASS: #{class_names[port_char_choice[port_i]]}", cx + 16, cy + 58, 10, Citrine::Color::WHITE)
        Citrine.draw_text("WEAPON: RIFLE", cx + 16, cy + 74, 10, Citrine::Color::LIGHT_GRAY)
        Citrine.draw_text("[UP/DN] CLASS", cx + 16, cy + 94, 10, Citrine::Color::CYAN)
        Citrine.draw_text("[O] SIGN OUT", cx + 16, cy + 108, 10, Citrine::Color::GRAY)
      else
        Citrine.draw_text("OPEN SLOT", cx + 34, cy + 42, 10, Citrine::Color::GRAY)
        Citrine.draw_text("PRESS [X]", cx + 36, cy + 68, 12, Citrine::Color::WHITE)
        Citrine.draw_text("TO JOIN MATCH", cx + 22, cy + 88, 10, accent)
      end
    end

    # Footer Split-Screen Auto-Configuration Preview Bar
    Citrine.draw_rectangle(0, 386, SCREEN_WIDTH, 62, HUD_BADGE_BG)
    eff_preview_n = preview_total > 0 ? preview_total : 1
    mode_txt = split_mode_banner(eff_preview_n, vertical_2p_pref)
    Citrine.draw_text("HUMANS: #{human_count}   AI BOTS: #{eff_bots} ([TRIANGLE] +BOT)   ->   #{mode_txt}", 18, 396, 10, Citrine::Color::SPRING_GREEN)
    start_hint = human_count > 0 ? "PRESS [START] TO LAUNCH #{preview_total}P SPLIT-SCREEN ARENA!   ([LEFT/RIGHT]: 2P H/V)" : "SIGN IN WITH [X] THEN PRESS [START] (OR PRESS [START] FOR INSTANT 1P SOLO)"
    Citrine.draw_text(start_hint, 18, 418, 10, Citrine::Color::GOLD)

    Citrine.end_drawing
    next
  end

  # ===========================================================================
  # PHASE 2: ACTIVE SPLIT-SCREEN ARENA GAMEPLAY (L2 AIM ZOOM + R2 SHOOT)
  # ===========================================================================
  return_lobby = false
  pi = 0
  while pi < active_player_count
    hw_p = slot_hw_port[pi]
    if hw_p >= 0 && Citrine.button_pressed?(hw_p, Citrine::Button::Select)
      return_lobby = true
    end
    pi += 1
  end
  if return_lobby || Citrine.button_pressed?(0, Citrine::Button::Select)
    in_lobby = true
    next
  end

  # Per-player L2 ADS Optical Zoom & R2 Shooting before/alongside physics step
  si = 0
  while si < active_player_count
    ctrl = rig.players[si]
    hw_p = slot_hw_port[si]

    fire_timer[si] = (fire_timer[si] - dt).clamp(0.0_f32, 10.0_f32)
    recoil_amt[si] = (recoil_amt[si] - dt * 5.2_f32).clamp(0.0_f32, 1.0_f32)
    hit_marker_timer[si] = (hit_marker_timer[si] - dt).clamp(0.0_f32, 1.0_f32)
    hurt_flash_timer[si] = (hurt_flash_timer[si] - dt).clamp(0.0_f32, 1.0_f32)
    tracer_ttl[si] = (tracer_ttl[si] - dt).clamp(0.0_f32, 1.0_f32)

    # L2 = Aim Down Sights (zoom in FOV 55 -> 34 & tighten aim sensitivity!)
    aiming = if slot_is_bot[si]
               bot_want_aim[si]
             else
               pad_l2 = hw_p >= 0 && Citrine.button_down?(hw_p, Citrine::Button::L2)
               kbm_rmb = ctrl.use_keyboard_mouse && Citrine::Input::USB.mouse_button_down?(1)
               pad_l2 || kbm_rmb
             end
    target_ads = aiming ? 1.0_f32 : 0.0_f32
    ads_blend[si] = ads_blend[si] + (target_ads - ads_blend[si]) * (12.0_f32 * dt).clamp(0.0_f32, 1.0_f32)
    ctrl.fov = HIP_FOV + (ADS_FOV - HIP_FOV) * ads_blend[si]
    ctrl.look_sensitivity = HIP_LOOK_SENS + (ADS_LOOK_SENS - HIP_LOOK_SENS) * ads_blend[si]

    # R2 = Shoot (semi-auto & continuous rapid-fire gated by FIRE_COOLDOWN)
    want_fire = if slot_is_bot[si]
                  bot_want_shoot[si]
                else
                  pad_r2 = hw_p >= 0 && (Citrine.button_pressed?(hw_p, Citrine::Button::R2) || Citrine.button_down?(hw_p, Citrine::Button::R2))
                  kbm_lmb = ctrl.use_keyboard_mouse && (ctrl.mouse_lmb_just_pressed || Citrine::Input::USB.mouse_button_down?(0))
                  pad_r2 || kbm_lmb
                end

    if want_fire && fire_timer[si] <= 0.0_f32
      fire_timer[si] = FIRE_COOLDOWN
      recoil_amt[si] = 1.0_f32
      ctrl.rumble_pulse(1, 185, 0.08_f32)

      ep = ctrl.eye_position
      ld = ctrl.look_direction
      rgt = ctrl.flat_right
      muz_r = 0.14_f32 * (1.0_f32 - ads_blend[si])
      tracer_sx[si] = ep.x + rgt.x * muz_r + ld.x * 0.65_f32
      tracer_sy[si] = ep.y - 0.08_f32 + ld.y * 0.65_f32
      tracer_sz[si] = ep.z + rgt.z * muz_r + ld.z * 0.65_f32

      shot_mask = Citrine::Collision3D::LAYER_WORLD | Citrine::Collision3D::LAYER_PLAYER | Citrine::Collision3D::LAYER_INTERACT
      shot = world.sphere_cast(ep, ld, 0.12_f32, 36.0_f32, shot_mask, false, ctrl.body_collider_index)
      if shot.hit
        tracer_ex[si] = shot.point.x
        tracer_ey[si] = shot.point.y
        tracer_ez[si] = shot.point.z

        uid = shot.user_id
        if uid >= PLAYER_UID_BASE && uid < PLAYER_UID_BASE + active_player_count
          victim_i = uid - PLAYER_UID_BASE
          if victim_i != si
            hit_marker_timer[si] = 0.22_f32
            hurt_flash_timer[victim_i] = 0.28_f32
            victim = rig.players[victim_i]
            victim.apply_knockback(ep, 4.2_f32, 2.0_f32)
            victim.rumble_pulse(1, 230, 0.14_f32)
            new_hp = player_hp[victim_i] - RIFLE_DAMAGE
            if new_hp <= 0
              scores[si] = scores[si] + 1
              player_hp[victim_i] = MAX_PLAYER_HP
              # Respawn victim at corner farthest from shooter
              best_sp = 0
              best_dist = -1.0_f32
              MAX_SLOTS.times do |spi|
                sp = spawn_points[spi]
                ddx = sp.x - ep.x
                ddz = sp.z - ep.z
                dd2 = ddx * ddx + ddz * ddz
                if dd2 > best_dist
                  best_dist = dd2
                  best_sp = spi
                end
              end
              victim.spawn_at(spawn_points[best_sp], spawn_yaws[best_sp], 0.0_f32)
              world.set_collider_position(victim.body_collider_index, spawn_points[best_sp])
            else
              player_hp[victim_i] = new_hp
            end
          end
        elsif uid == TARGET_BEACON_UID
          hit_marker_timer[si] = 0.20_f32
          beacon_flash = 0.25_f32
          scores[si] = scores[si] + 1
        end
      else
        tracer_ex[si] = ep.x + ld.x * 32.0_f32
        tracer_ey[si] = ep.y + ld.y * 32.0_f32
        tracer_ez[si] = ep.z + ld.z * 32.0_f32
      end
      tracer_ttl[si] = 0.11_f32
    end

    si += 1
  end

  rig.step(world, dt)

  # Sync each active player's dynamic LAYER_PLAYER collision hull to their stepped position
  si = 0
  while si < active_player_count
    p = rig.players[si]
    world.set_collider_position(p.body_collider_index, p.position)
    si += 1
  end

  Citrine.begin_drawing
  Citrine.clear_background(BG_SKY_COLOR)
  rig.render
  Citrine.end_drawing
end

world.free!
Citrine.close_window
