require "citrine"
require "citrine/assets"

# ==============================================================================
# Advanced 09 — Open-World Zone Streaming & FMV (`examples/advanced/09_open_world_zone_streaming`)
# ==============================================================================
# Demonstrates:
# - Pack-by-default `.PAK` (`CPA1`) archives + zero-gap `side_by_side` physical LBA layout
# - GTA-style physical asset duplication (`replicate "shared/**"`) across `:downtown` and `:docks`
# - Laser-head-aware `Citrine::VFS` automatically picking the nearest physical DVD replica
# - Scoped `Citrine::Assets` lifecycle (`:downtown` vs `:docks` GS VRAM + SPU2 unloading)
# - Sector-interleaved `Citrine::VideoStream` (`CVF1` `.cvf`) FMV cutscene playback

SCREEN_WIDTH      =       640
SCREEN_HEIGHT     =       448
TARGET_FPS        =        60
CAMERA_FOV_Y      =  45.0_f32
SPIN_DEG_PER_SEC  =  35.0_f32
FULL_TURN_DEGREES = 360.0_f32
WORLD_GRID_SLICES =        12
FMV_VIEW_X        =        80
FMV_VIEW_Y        =        56
FMV_VIEW_W        =       480
FMV_VIEW_H        =       336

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

active_zone_sym = :downtown
Assets.enter_zone(z_downtown)

current_model = Assets.model("downtown/tower.cbm", :downtown)
shared_prop = Assets.model("shared/streetlamp.cbm", :downtown)
zone_sign = Assets.texture("downtown/sign.cbt", :downtown)
horn_sfx = Assets.sound("sfx/horn.vag", :global)

fmv = VideoStream.open("fmv/intro.cvf", loop: true)
playing_fmv = fmv.valid?
fmv.play if playing_fmv

cam = Camera3D.new(
  position: Vector3.new(0.0_f32, 3.5_f32, 9.0_f32),
  target: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
  fovy: CAMERA_FOV_Y,
  projection: 0
)

BG_WORLD   = Color.new(16_u8, 20_u8, 32_u8, 255_u8)
BANNER_COL = Color.new(24_u8, 34_u8, 56_u8, 240_u8)
spin = 0.0_f32

Citrine.main_loop do
  pad = Citrine.player(0)
  dt = Citrine.get_delta_time

  # Toggle FMV overlay with Start
  if pad.button_pressed?(Button::Start) && fmv.valid?
    playing_fmv = !playing_fmv
    if playing_fmv
      fmv.play
    else
      fmv.pause
    end
  end

  # Seamless GTA-style zone transition with Triangle (zero long seeks for replicated props!)
  if pad.button_pressed?(Button::Triangle)
    if active_zone_sym == :downtown
      Assets.unload_scope(:downtown)
      active_zone_sym = :docks
      Assets.enter_zone(z_docks)
      current_model = Assets.model("docks/crane.cbm", :docks)
      shared_prop = Assets.model("shared/streetlamp.cbm", :docks)
      zone_sign = Assets.texture("docks/sign.cbt", :docks)
    else
      Assets.unload_scope(:docks)
      active_zone_sym = :downtown
      Assets.enter_zone(z_downtown)
      current_model = Assets.model("downtown/tower.cbm", :downtown)
      shared_prop = Assets.model("shared/streetlamp.cbm", :downtown)
      zone_sign = Assets.texture("downtown/sign.cbt", :downtown)
    end
  end

  # Trigger dynamic SPU2 SFX with Cross
  if pad.button_pressed?(Button::Cross)
    horn_sfx.play
  end

  spin += SPIN_DEG_PER_SEC * dt
  spin -= FULL_TURN_DEGREES if spin >= FULL_TURN_DEGREES

  if playing_fmv
    fmv.update(dt)
  end

  prop_lba = VFS.resolve_lba("shared/streetlamp.cbm")
  head_lba = VFS.last_optical_lba
  vram_free = Texture.vram_free_blocks

  Citrine.begin_drawing
  Citrine.clear_background(BG_WORLD)

  if playing_fmv
    Citrine.draw_rectangle(0, 0, SCREEN_WIDTH, 38, BANNER_COL)
    Citrine.draw_text("CVF1 STREAMING FMV  -  PRESS [START] FOR 3D WORLD", 28, 12, 16, Color::Yellow)
    fmv.draw(FMV_VIEW_X, FMV_VIEW_Y, FMV_VIEW_W, FMV_VIEW_H)
    Citrine.draw_rectangle(0, 410, SCREEN_WIDTH, 38, BANNER_COL)
    Citrine.draw_text("SECTOR-INTERLEAVED VIDEO + SPU2 ADPCM AUDIO  |  [START]: ENTER ZONE", 36, 424, 10, Color::Cyan)
  else
    Citrine.begin_mode_3d(cam)
    Citrine.draw_grid(WORLD_GRID_SLICES, 1.0_f32)
    current_model.draw_ex(
      Vector3.new(-1.8_f32, 0.0_f32, 0.0_f32),
      Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
      spin,
      Vector3.new(1.0_f32, 1.0_f32, 1.0_f32),
      Color::White
    )
    shared_prop.draw(Vector3.new(2.0_f32, 0.0_f32, 0.5_f32), 1.0_f32, Color::Cyan)
    Citrine.end_mode_3d

    Citrine.draw_rectangle(0, 0, 640, 56, BANNER_COL)
    zone_label = active_zone_sym == :downtown ? "ZONE: DOWNTOWN.PAK" : "ZONE: DOCKS.PAK"
    Citrine.draw_text(zone_label, 20, 10, 16, Color::Green)
    Citrine.draw_text("OPTICAL HEAD LBA: #{head_lba}   |   NEAREST REPLICA LBA: #{prop_lba}", 20, 34, 10, Color::Cyan)
    zone_sign.draw(564, 12, Color::White)

    Citrine.draw_rectangle(0, 412, 640, 36, BANNER_COL)
    Citrine.draw_text("GS FREE BLOCKS: #{vram_free}  |  [TRIANGLE] SWITCH ZONE  |  [X] HORN  |  [START] FMV", 20, 424, 10, Color::LightGray)
  end

  Citrine.end_drawing
end
