require "citrine"
require "citrine/assets"
require "citrine/gl"

# ==============================================================================
# Advanced 09 — Open-World Zone PAK Streaming & Live FMV (`09_open_world_zone_streaming`)
# ==============================================================================
# Demonstrates:
# - Pack-by-default `.PAK` (`CPA1`) archives + zero-gap `side_by_side` physical LBA layout
# - GTA-style physical asset duplication (`replicate "shared/**"`) across `:downtown` and `:docks`
# - Laser-head-aware `Citrine::VFS` automatically resolving the nearest physical DVD replica
# - Scoped `Citrine::Assets` lifecycle (`:downtown` <-> `:docks` zero-leak GS VRAM streaming)
# - Interactive 3D Coastal Boulevard exploration + live `CVF2` stereo FMV broadcast (both on a
#   3D Downtown Plaza Jumbotron screen and toggleable fullscreen via `[START]`)

SCREEN_WIDTH  =      640
SCREEN_HEIGHT =      448
TARGET_FPS    =       60
CAMERA_FOV_Y  = 50.0_f32

WORLD_MIN_X = -16.5_f32
WORLD_MAX_X =  16.5_f32
WORLD_MIN_Z = -26.0_f32
WORLD_MAX_Z =  26.0_f32

FMV_VIEW_X =  64
FMV_VIEW_Y =  56
FMV_VIEW_W = 512
FMV_VIEW_H = 288

Citrine.disc_layout do
  pack_by_default true

  zone :downtown, pack: "DOWNTOWN.PAK" do
    place "downtown/**"
    replicate "shared/**"
  end

  zone :docks, pack: "DOCKS.PAK" do
    place "docks/**"
    replicate "shared/**"
  end

  side_by_side "DOWNTOWN.PAK", "DOCKS.PAK"
end

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "Open-World Zone Streaming & FMV - Citrine PS2")
Citrine.set_target_fps(TARGET_FPS)

z_downtown = Citrine.zone_id(:downtown)
z_docks = Citrine.zone_id(:docks)

# Start directly in the interactive 3D Downtown Skyline district!
active_zone_sym = :downtown
zone_switches = 0
Assets.enter_zone(z_downtown)

# Active Zone Scoped Models (downtown slots vs docks slots, swapped cleanly via Assets.unload_scope)
dt_bldg_a = Assets.model("downtown/building_a.cbm", :downtown)
dt_bldg_d = Assets.model("downtown/building_d.cbm", :downtown)
dt_bldg_f = Assets.model("downtown/building_f.cbm", :downtown)
dt_bldg_h = Assets.model("downtown/building_h.cbm", :downtown)
dt_police = Assets.model("downtown/police_car.cbm", :downtown)

dk_crane = Model.new
dk_depot = Model.new
dk_lander = Model.new
dk_truck = Model.new
dk_containers = Model.new

shared_lamp = Assets.model("shared/streetlamp.cbm", :downtown)
shared_tree = Assets.model("shared/tree.cbm", :downtown)
zone_sign = Assets.texture("downtown/sign.cbt", :downtown)
horn_sfx = Assets.sound("sfx/horn.vag", :global)

# Stream CVF2 Stereo FMV continuously onto the 3D Downtown Plaza Jumbotron (press START for fullscreen!)
fmv = VideoStream.open("fmv/intro.cvf", loop: true)
fullscreen_fmv = false
fmv.play if fmv.valid?

# Explorer position & orbit camera along Citrine Coastal Boulevard (Z < 0 = Downtown, Z > 0 = Harbor Docks)
player_x = 0.0_f32
player_z = -11.5_f32
player_yaw = 0.0_f32 # 0 = looking North (-Z toward Downtown towers), PI = looking South (+Z toward Docks)
cam_yaw = 0.0_f32
cam_pitch = 0.24_f32
world_time = 0.0_f32
stream_banner_timer = 1.6_f32

SKY_DOWNTOWN = Color.new(20_u8, 28_u8, 48_u8, 255_u8)
SKY_DOCKS    = Color.new(16_u8, 34_u8, 52_u8, 255_u8)
ASPHALT_COL  = Color.new(36_u8, 40_u8, 48_u8, 255_u8)
SIDEWALK_COL = Color.new(86_u8, 92_u8, 104_u8, 255_u8)
GRASS_COL    = Color.new(38_u8, 74_u8, 52_u8, 255_u8)
PIER_COL     = Color.new(66_u8, 74_u8, 86_u8, 255_u8)
OCEAN_COL    = Color.new(18_u8, 68_u8, 118_u8, 255_u8)
LANE_MARK    = Color.new(235_u8, 196_u8, 52_u8, 255_u8)
BRIDGE_GLOW  = Color.new(56_u8, 220_u8, 255_u8, 255_u8)
BANNER_COL   = Color.new(12_u8, 18_u8, 32_u8, 228_u8)

Citrine.main_loop do
  pad = Citrine.player(0)
  dt = Citrine.get_delta_time
  dt = 0.016667_f32 if dt <= 0.0_f32
  dt = 0.05_f32 if dt > 0.05_f32
  world_time += dt
  stream_banner_timer = (stream_banner_timer - dt).clamp(0.0_f32, 4.0_f32)

  # Keep CVF2 FMV texture updating smoothly for both the 3D Jumbotron and Fullscreen Cinema mode
  if fmv.valid?
    fmv.update(dt)
  end

  # Toggle Fullscreen CVF2 Stereo FMV Broadcast overlay with [START]
  if pad.button_pressed?(Button::Start) && fmv.valid?
    fullscreen_fmv = !fullscreen_fmv
  end

  # Honk SPU2 ADPCM horn with [CROSS]
  if pad.button_pressed?(Button::Cross)
    horn_sfx.play
  end

  if !fullscreen_fmv
    # Orbit camera with Right Stick or L1/R1
    rx = pad.right_x
    ry = pad.right_y
    rx = 0.0_f32 if rx.abs < 0.16_f32
    ry = 0.0_f32 if ry.abs < 0.16_f32
    turn_btn = (pad.button_down?(Button::R1) ? 1.0_f32 : 0.0_f32) - (pad.button_down?(Button::L1) ? 1.0_f32 : 0.0_f32)
    cam_yaw += (rx + turn_btn * 0.85_f32) * 2.2_f32 * dt
    cam_pitch = (cam_pitch + ry * 1.4_f32 * dt).clamp(0.08_f32, 0.78_f32)

    # Move explorer along Coastal Boulevard with Left Stick or D-Pad (hold R2 for turbo!)
    lx = pad.left_x
    ly = pad.left_y
    lx = 0.0_f32 if lx.abs < 0.16_f32
    ly = 0.0_f32 if ly.abs < 0.16_f32
    lx -= 1.0_f32 if pad.button_down?(Button::Left)
    lx += 1.0_f32 if pad.button_down?(Button::Right)
    ly -= 1.0_f32 if pad.button_down?(Button::Up)
    ly += 1.0_f32 if pad.button_down?(Button::Down)

    move_mag = Math.sqrt(lx * lx + ly * ly).to_f32
    if move_mag > 0.05_f32
      nx = lx / (move_mag > 1.0_f32 ? move_mag : 1.0_f32)
      ny = ly / (move_mag > 1.0_f32 ? move_mag : 1.0_f32)
      speed = pad.button_down?(Button::R2) ? 14.5_f32 : 8.5_f32

      fwd_x = Math.sin(cam_yaw).to_f32
      fwd_z = -Math.cos(cam_yaw).to_f32
      rgt_x = Math.cos(cam_yaw).to_f32
      rgt_z = Math.sin(cam_yaw).to_f32

      vx = (fwd_x * (-ny) + rgt_x * nx) * speed
      vz = (fwd_z * (-ny) + rgt_z * nx) * speed
      player_x = (player_x + vx * dt).clamp(WORLD_MIN_X, WORLD_MAX_X)
      player_z = (player_z + vz * dt).clamp(WORLD_MIN_Z, WORLD_MAX_Z)
      player_yaw = Math.atan2(vx, -vz).to_f32
    end

    # Instant Fast-Travel across districts with [TRIANGLE]
    want_zone = active_zone_sym
    if pad.button_pressed?(Button::Triangle)
      if active_zone_sym == :downtown
        player_x = 0.0_f32
        player_z = 11.5_f32
        player_yaw = Math::PI.to_f32
        cam_yaw = Math::PI.to_f32
        want_zone = :docks
      else
        player_x = 0.0_f32
        player_z = -11.5_f32
        player_yaw = 0.0_f32
        cam_yaw = 0.0_f32
        want_zone = :downtown
      end
    elsif active_zone_sym == :downtown && player_z > 1.2_f32
      want_zone = :docks
    elsif active_zone_sym == :docks && player_z < -1.2_f32
      want_zone = :downtown
    end

    # Seamless Optical .PAK Zone Streaming + Scoped GS VRAM Unloading!
    if want_zone != active_zone_sym
      if want_zone == :docks
        Assets.unload_scope(:downtown)
        active_zone_sym = :docks
        Assets.enter_zone(z_docks)
        dk_crane = Assets.model("docks/crane_drill.cbm", :docks)
        dk_depot = Assets.model("docks/cargo_depot.cbm", :docks)
        dk_lander = Assets.model("docks/lander.cbm", :docks)
        dk_truck = Assets.model("docks/spacetruck.cbm", :docks)
        dk_containers = Assets.model("docks/containers.cbm", :docks)
        shared_lamp = Assets.model("shared/streetlamp.cbm", :docks)
        shared_tree = Assets.model("shared/tree.cbm", :docks)
        zone_sign = Assets.texture("docks/sign.cbt", :docks)
      else
        Assets.unload_scope(:docks)
        active_zone_sym = :downtown
        Assets.enter_zone(z_downtown)
        dt_bldg_a = Assets.model("downtown/building_a.cbm", :downtown)
        dt_bldg_d = Assets.model("downtown/building_d.cbm", :downtown)
        dt_bldg_f = Assets.model("downtown/building_f.cbm", :downtown)
        dt_bldg_h = Assets.model("downtown/building_h.cbm", :downtown)
        dt_police = Assets.model("downtown/police_car.cbm", :downtown)
        shared_lamp = Assets.model("shared/streetlamp.cbm", :downtown)
        shared_tree = Assets.model("shared/tree.cbm", :downtown)
        zone_sign = Assets.texture("downtown/sign.cbt", :downtown)
      end
      zone_switches += 1
      stream_banner_timer = 2.0_f32
      puts "[CITRINE] Streamed Zone -> #{active_zone_sym} (GS Free Blocks: #{Texture.vram_free_blocks})"
    end
  end

  prop_lba = VFS.resolve_lba("shared/streetlamp.cbm")
  head_lba = VFS.last_optical_lba
  vram_free = Texture.vram_free_blocks

  cam_dist = 8.2_f32
  cp_cos = Math.cos(cam_pitch).to_f32
  cam_pos = Vector3.new(
    player_x - Math.sin(cam_yaw).to_f32 * cp_cos * cam_dist,
    1.5_f32 + Math.sin(cam_pitch).to_f32 * cam_dist,
    player_z + Math.cos(cam_yaw).to_f32 * cp_cos * cam_dist
  )
  cam = Camera3D.new(
    position: cam_pos,
    target: Vector3.new(player_x, 1.35_f32, player_z),
    up: Vector3.up,
    fovy: CAMERA_FOV_Y,
    projection: 0
  )

  Citrine.begin_drawing
  Citrine.clear_background(active_zone_sym == :downtown ? SKY_DOWNTOWN : SKY_DOCKS)

  if fullscreen_fmv
    Citrine.draw_rectangle(0, 0, SCREEN_WIDTH, 42, BANNER_COL)
    Citrine.draw_text("CVF2 STEREO BROADCAST  -  [START] RETURN TO 3D CITY", 24, 14, 12, Color::Gold)
    fmv.draw_fitted(FMV_VIEW_X, FMV_VIEW_Y, FMV_VIEW_W, FMV_VIEW_H, 0)
    Citrine.draw_rectangle_lines(FMV_VIEW_X - 2, FMV_VIEW_Y - 2, FMV_VIEW_W + 4, FMV_VIEW_H + 4, Color::Cyan)
    Citrine.draw_rectangle(0, 404, SCREEN_WIDTH, 44, BANNER_COL)
    Citrine.draw_text("256x144 PSMCT16 BAYER CVF2 + 24kHz STEREO SPU2 RING  |  FRAME #{fmv.current_frame}/#{fmv.frame_count}", 24, 418, 10, Color::Cyan)
  else
    Citrine.begin_mode_3d(cam)

    # 1. Shared Coastal Boulevard Roadway, Sidewalks & Z=0 District Streaming Gate Bridge
    Citrine.draw_cube(0.0_f32, -0.18_f32, -14.0_f32, 38.0_f32, 0.30_f32, 28.0_f32, GRASS_COL)
    Citrine.draw_cube(0.0_f32, -0.18_f32, 14.0_f32, 38.0_f32, 0.30_f32, 28.0_f32, PIER_COL)
    Citrine.draw_cube(0.0_f32, -0.32_f32, 31.0_f32, 56.0_f32, 0.25_f32, 18.0_f32, OCEAN_COL)

    # Central 8m-wide asphalt highway + left/right sidewalks
    Citrine.draw_cube(0.0_f32, -0.02_f32, 0.0_f32, 7.6_f32, 0.08_f32, 56.0_f32, ASPHALT_COL)
    Citrine.draw_cube(-4.7_f32, 0.03_f32, 0.0_f32, 1.8_f32, 0.14_f32, 56.0_f32, SIDEWALK_COL)
    Citrine.draw_cube(4.7_f32, 0.03_f32, 0.0_f32, 1.8_f32, 0.14_f32, 56.0_f32, SIDEWALK_COL)

    # Dashed yellow highway center line
    dash_i = -6
    while dash_i <= 6
      Citrine.draw_cube(0.0_f32, 0.03_f32, dash_i.to_f32 * 3.8_f32, 0.22_f32, 0.04_f32, 1.7_f32, LANE_MARK)
      dash_i += 1
    end

    # Glowing Z = 0 Zone Boundary Gantry Archway
    Citrine.draw_cube(-4.8_f32, 2.4_f32, 0.0_f32, 0.55_f32, 4.8_f32, 0.55_f32, SIDEWALK_COL)
    Citrine.draw_cube(4.8_f32, 2.4_f32, 0.0_f32, 0.55_f32, 4.8_f32, 0.55_f32, SIDEWALK_COL)
    Citrine.draw_cube(0.0_f32, 4.65_f32, 0.0_f32, 10.2_f32, 0.45_f32, 0.65_f32, BRIDGE_GLOW)

    if active_zone_sym == :downtown
      # -----------------------------------------------------------------------
      # DISTRICT 1: DOWNTOWN SKYLINE (`DOWNTOWN.PAK` + `citybits` shared atlas)
      # -----------------------------------------------------------------------
      # West Skyline Block
      dt_bldg_h.draw(Vector3.new(-9.5_f32, 0.0_f32, -20.5_f32), 3.0_f32, Color::White)
      dt_bldg_d.draw(Vector3.new(-9.5_f32, 0.0_f32, -13.5_f32), 2.8_f32, Color::White)
      dt_bldg_f.draw(Vector3.new(-9.5_f32, 0.0_f32, -6.5_f32), 2.7_f32, Color::White)

      # East Skyline Block
      dt_bldg_h.draw_ex(Vector3.new(9.5_f32, 0.0_f32, -20.5_f32), Vector3.up, Math::PI.to_f32, Vector3.new(3.0_f32, 3.2_f32, 3.0_f32), Color::White)
      dt_bldg_f.draw_ex(Vector3.new(9.5_f32, 0.0_f32, -13.5_f32), Vector3.up, Math::PI.to_f32, Vector3.new(2.8_f32, 2.8_f32, 2.8_f32), Color::White)
      dt_bldg_a.draw_ex(Vector3.new(9.5_f32, 0.0_f32, -6.5_f32), Vector3.up, Math::PI.to_f32, Vector3.new(2.7_f32, 2.7_f32, 2.7_f32), Color::White)

      # North Plaza Backdrop Skyscrapers
      dt_bldg_d.draw(Vector3.new(-3.4_f32, 0.0_f32, -25.5_f32), 3.1_f32, Color::White)
      dt_bldg_h.draw(Vector3.new(3.4_f32, 0.0_f32, -25.5_f32), 3.3_f32, Color::White)

      # Animated Patrol Police Car with flashing red/blue lightbar
      patrol_z = -12.5_f32 + (Math.sin(world_time * 0.75_f32) * 7.5_f32).to_f32
      patrol_dir = Math.cos(world_time * 0.75_f32) >= 0.0 ? 0.0_f32 : Math::PI.to_f32
      dt_police.draw_ex(Vector3.new(1.9_f32, 0.16_f32, patrol_z), Vector3.up, patrol_dir, Vector3.new(2.7_f32, 2.7_f32, 2.7_f32), Color::White)
      siren_col = ((world_time * 7.0_f32).to_i32 & 1) == 0 ? Color::Red : Color::Blue
      Citrine.draw_cube(1.9_f32, 1.22_f32, patrol_z, 0.45_f32, 0.14_f32, 0.22_f32, siren_col)

      # Replicated Shared Boulevard Streetlamps & Trees (streamed from DOWNTOWN.PAK replica!)
      li = 0
      while li < 4
        lz = -4.5_f32 - li.to_f32 * 5.2_f32
        shared_lamp.draw(Vector3.new(-4.5_f32, 0.10_f32, lz), 1.45_f32, Color::White)
        shared_lamp.draw(Vector3.new(4.5_f32, 0.10_f32, lz), 1.45_f32, Color::White)
        shared_tree.draw(Vector3.new(-5.8_f32, 0.0_f32, lz - 2.4_f32), 2.1_f32, Color::White)
        shared_tree.draw(Vector3.new(5.8_f32, 0.0_f32, lz - 2.4_f32), 2.1_f32, Color::White)
        li += 1
      end

      # Player Cruiser Vehicle (Downtown Interceptor)
      dt_police.draw_ex(
        Vector3.new(player_x, 0.16_f32, player_z),
        Vector3.up,
        Math::PI.to_f32 - player_yaw,
        Vector3.new(2.8_f32, 2.8_f32, 2.8_f32),
        Color::Cyan
      )
    else
      # -----------------------------------------------------------------------
      # DISTRICT 2: HARBOR SPACEPORT DOCKS (`DOCKS.PAK` + `spacebits` atlas)
      # -----------------------------------------------------------------------
      # Rotating Heavy Extraction Crane (radians — smooth 0.55 rad/s harbor rotation!)
      crane_rad = (world_time * 0.55_f32) % (Math::PI.to_f32 * 2.0_f32)
      dk_crane.draw_ex(Vector3.new(-9.5_f32, 0.0_f32, 16.5_f32), Vector3.up, crane_rad, Vector3.new(3.0_f32, 3.0_f32, 3.0_f32), Color::White)

      # Port Cargo Warehouses
      dk_depot.draw(Vector3.new(-9.8_f32, 0.0_f32, 8.0_f32), 2.9_f32, Color::White)
      dk_depot.draw_ex(Vector3.new(9.8_f32, 0.0_f32, 8.0_f32), Vector3.up, Math::PI.to_f32, Vector3.new(2.9_f32, 2.9_f32, 2.9_f32), Color::White)

      # Waterfront Orbital Shuttle Landing Pad & Lander Spacecraft
      Citrine.draw_cube(9.5_f32, 0.06_f32, 18.0_f32, 6.4_f32, 0.14_f32, 6.4_f32, SIDEWALK_COL)
      Citrine.draw_cube_wires(9.5_f32, 0.14_f32, 18.0_f32, 5.6_f32, 0.08_f32, 5.6_f32, LANE_MARK)
      lander_bob = (Math.sin(world_time * 1.8_f32) * 0.08_f32).to_f32
      dk_lander.draw(Vector3.new(9.5_f32, 0.15_f32 + lander_bob, 18.0_f32), 3.1_f32, Color::White)

      # Stacked Shipping Container Yards
      dk_containers.draw(Vector3.new(-8.6_f32, 0.0_f32, 22.0_f32), 4.2_f32, Color::White)
      dk_containers.draw(Vector3.new(-11.2_f32, 0.0_f32, 22.0_f32), 4.2_f32, Color::White)
      dk_containers.draw(Vector3.new(8.6_f32, 0.0_f32, 12.8_f32), 3.8_f32, Color::White)

      # Autonomous Dockyard Hauler Space-Truck
      hauler_x = (Math.sin(world_time * 0.65_f32) * 5.2_f32).to_f32
      hauler_yaw = Math.cos(world_time * 0.65_f32) >= 0.0 ? (Math::PI.to_f32 * 0.5_f32) : (-Math::PI.to_f32 * 0.5_f32)
      dk_truck.draw_ex(Vector3.new(hauler_x, 0.22_f32, 21.5_f32), Vector3.up, hauler_yaw, Vector3.new(2.7_f32, 2.7_f32, 2.7_f32), Color::White)

      # Replicated Shared Pier Streetlamps & Trees (streamed from DOCKS.PAK physical replica!)
      li = 0
      while li < 4
        lz = 4.5_f32 + li.to_f32 * 5.2_f32
        shared_lamp.draw(Vector3.new(-4.5_f32, 0.10_f32, lz), 1.45_f32, Color::White)
        shared_lamp.draw(Vector3.new(4.5_f32, 0.10_f32, lz), 1.45_f32, Color::White)
        shared_tree.draw(Vector3.new(-5.8_f32, 0.0_f32, lz + 1.8_f32), 1.9_f32, Color::White)
        li += 1
      end

      # Player Cruiser Vehicle (Harbor Space-Truck)
      dk_truck.draw_ex(
        Vector3.new(player_x, 0.22_f32, player_z),
        Vector3.up,
        Math::PI.to_f32 - player_yaw,
        Vector3.new(2.8_f32, 2.8_f32, 2.8_f32),
        Color::Gold
      )
    end

    Citrine.end_mode_3d

    # Top Optical Streaming & VFS Replica Telemetry Banner
    Citrine.draw_rectangle(0, 0, SCREEN_WIDTH, 58, BANNER_COL)
    zone_col = active_zone_sym == :downtown ? Color::SpringGreen : Color::Gold
    zone_title = active_zone_sym == :downtown ? "ACTIVE PAK: DOWNTOWN.PAK (SKYLINE PLAZA)" : "ACTIVE PAK: DOCKS.PAK (HARBOR SPACEPORT)"
    Citrine.draw_text(zone_title, 16, 8, 14, zone_col)
    Citrine.draw_text("HEAD LBA: #{head_lba}  |  REPLICA LBA: #{prop_lba}  |  GS FREE: #{vram_free}  |  SWAPS: #{zone_switches}", 16, 28, 10, Color::Cyan)

    # Boulevard Zone Radar Strip (Downtown -26..0 <-> Docks 0..+26)
    Citrine.draw_rectangle(16, 44, 520, 8, Color.new(34_u8, 42_u8, 62_u8, 255_u8))
    Citrine.draw_rectangle(276, 42, 3, 12, BRIDGE_GLOW)
    marker_px = 16 + (((player_z - WORLD_MIN_Z) / (WORLD_MAX_Z - WORLD_MIN_Z)) * 514.0_f32).to_i32.clamp(0, 514)
    Citrine.draw_rectangle(marker_px, 43, 6, 10, zone_col)
    _ = zone_sign.width
    Citrine.draw_rectangle(548, 10, 78, 38, Color.new(22_u8, 32_u8, 52_u8, 255_u8))
    Citrine.draw_rectangle_lines(548, 10, 78, 38, zone_col)
    Citrine.draw_text(active_zone_sym == :downtown ? "SKYLINE" : "HARBOR", 558, 16, 10, zone_col)
    Citrine.draw_text(active_zone_sym == :downtown ? "ZONE #1" : "ZONE #2", 558, 31, 10, Color::White)

    # Live Picture-in-Picture CVF2 FMV Broadcast Feed in Top-Right Corner
    if fmv.valid?
      Citrine.draw_rectangle(518, 64, 110, 74, BANNER_COL)
      fmv.draw_fitted(522, 68, 102, 56, 0)
      Citrine.draw_rectangle_lines(518, 64, 110, 74, zone_col)
      Citrine.draw_text("LIVE CVF2 [START]", 523, 126, 8, Color::Cyan)
    end

    # Toast notification whenever a seamless .PAK zone stream occurs
    if stream_banner_timer > 0.0_f32
      Citrine.draw_rectangle(148, 66, 344, 24, Color.new(16_u8, 44_u8, 64_u8, 230_u8))
      Citrine.draw_rectangle_lines(148, 66, 344, 24, zone_col)
      msg = active_zone_sym == :downtown ? "STREAMED DOWNTOWN.PAK (DOCKS VRAM FREED)" : "STREAMED DOCKS.PAK (DOWNTOWN VRAM FREED)"
      Citrine.draw_text(msg, 162, 73, 10, Color::White)
    end

    # Bottom Controls Bar
    Citrine.draw_rectangle(0, 412, SCREEN_WIDTH, 36, BANNER_COL)
    Citrine.draw_text("[L-STICK] DRIVE ACROSS BRIDGE  |  [R-STICK] ORBIT  |  [TRIANGLE] WARP ZONE  |  [X] HORN  |  [START] FMV", 14, 424, 10, Color::LightGray)
  end

  Citrine.end_drawing
end
