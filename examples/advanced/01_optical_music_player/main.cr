require "citrine"
require "citrine/draw2d"
require "citrine/audio"
require "./src/music_macros"
require "./src/library"

# ==============================================================================
# Advanced 01 — Optical Music Player (`examples/advanced/01_optical_music_player`)
# ==============================================================================
# Features:
#   - Project-local `citrine tools` macros (`add_album`, `add_tracks`, `add_collection`)
#   - 1.00 MB GS VRAM (`512x512` 32-bit truecolor `PSMCT32`) Center-Stage Cover Art
#   - True Hardware Stereo SPU2 ADPCM Optical Streaming (28-bit bank counts, 24h+ safe)
#   - 3-Tier 1:1 Pixel-Grid Pan-Unicode CBF2 Typography (`m3x6`, `BoutiqueBitmap9x9` 10px, `m6x11`+`Vonwaon16`)
#   - Conditional Album Library Grid (shown ONLY when `ALBUM_COUNT > 1`)
#   - Smooth Idle Auto-Fade into Zen Cover Art Showcase (wakes on any stick/button)
#
# DualShock 2 Controls:
#   Cross             - Play focused track / Pause & Resume active track
#   DPAD Up / Down    - Browse tracklist (or navigate Library Grid)
#   DPAD Left / Right - Previous / Next track (or navigate Library Grid)
#   L1 / R1           - Skip -10s / +10s (-5m / +5m with Select; Page -/+ in Library)
#   L2 / R2 (Hold)    - Smooth accelerated Rewind / Fast-Forward scrub
#   Square            - Cycle Repeat (Off -> Repeat Album -> Repeat Track)
#   Circle            - Toggle Shuffle (or close Library Grid)
#   Triangle          - Open/Close Album Library (when >1 album) or Zen Art Showcase
#   Right Stick Y     - Master Volume +/- (or hold Select + DPAD Up/Down)
# ==============================================================================

add_album "album"
build_music_disc!

SCREEN_WIDTH          = 640
SCREEN_HEIGHT         = 448
TARGET_FPS            =  60
DEFAULT_HERO_ART_DIM  = 512
DEFAULT_MASTER_VOLUME = 232

library = MusicLibrary.load(LIBRARY_BIN_PATH)
albums = library.albums

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "Citrine Optical Music Player")
Citrine.set_target_fps(TARGET_FPS)

# Load 3-tier pixel-grid fonts with explicit hardware NEAREST sampling (`TEX1_1 = 0x00`)
# and draw every tier at its exact baked `@size` (`1:1` integer texels, zero stem distortion).
ui_micro_font = Font.load(UI_MICRO_FONT_PATH, true)
ui_font = Font.load(UI_FONT_PATH, true)
ui_title_font = Font.load(UI_TITLE_FONT_PATH, true)
micro_sz = ui_micro_font.size
body_sz = ui_font.size
title_sz = ui_title_font.size

thumb_cache = ThumbSheetCache.new

# Active playback & UI navigation state
playing_album_idx = 0
playing_track_idx = 0
focus_track_idx = 0
track_scroll_top = 0

grid_open = false
grid_cursor_idx = 0
grid_scroll_row = 0

# Transport: 0 = PLAYING, 1 = PAUSED, 2 = STOPPED
transport_state = 0
repeat_mode = 1 # 0 = OFF, 1 = REPEAT ALBUM, 2 = REPEAT ONE
shuffle_on = false
zen_manual = false

elapsed_sec_f = 0.0_f32
scrub_dir = 0
scrub_hold_frames = 0
master_vol = DEFAULT_MASTER_VOLUME

# Smooth Idle Auto-Fade (fades controls out after 4.5s = 270 idle frames)
IDLE_FADE_THRESHOLD = 270
idle_frames = 0
ui_alpha_f = 1.0_f32
anim_time_f = 0.0_f32
stick_nav_cd = 0
shuffle_rng = 0x517CC1B7

# Load initial album's 1.00 MB (512x512 PSMCT32) hero cover art & seed theme palette
# Keep raw GS integer texture handle in SPRAM so Tier-1 per-frame Scratch resets never clobber it!
cur_album = albums[0]
hero_tex = Citrine.load_texture(cur_album.cover_path)
hero_w = hero_tex > 0 ? Citrine.texture_query(hero_tex, 1) : DEFAULT_HERO_ART_DIM
hero_h = hero_tex > 0 ? Citrine.texture_query(hero_tex, 2) : DEFAULT_HERO_ART_DIM

bg_top_r = cur_album.top_r.to_f32
bg_top_g = cur_album.top_g.to_f32
bg_top_b = cur_album.top_b.to_f32
bg_bot_r = cur_album.bot_r.to_f32
bg_bot_g = cur_album.bot_g.to_f32
bg_bot_b = cur_album.bot_b.to_f32
acc_r_f = cur_album.acc_r.to_f32
acc_g_f = cur_album.acc_g.to_f32
acc_b_f = cur_album.acc_b.to_f32

# Helper lambdas / methods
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

# Start streaming Track 0 immediately on boot
Citrine::Audio.set_volume(master_vol)
Citrine::Audio.play_music(cur_album.tracks[0].cas_path)

Citrine.main_loop do
  pad = Citrine.player(0)
  anim_time_f += 0.0166667_f32
  stick_nav_cd -= 1 if stick_nav_cd > 0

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
  p_start = pad.button_pressed?(Button::Start)
  p_select = pad.button_pressed?(Button::Select)

  d_l2 = pad.button_down?(Button::L2)
  d_r2 = pad.button_down?(Button::R2)
  d_select = pad.button_down?(Button::Select)
  d_up = pad.button_down?(Button::Up)
  d_down = pad.button_down?(Button::Down)

  any_stick = lx.abs > 0.18_f32 || ly.abs > 0.18_f32 || rx.abs > 0.18_f32 || ry.abs > 0.18_f32
  any_btn = p_cross || p_circle || p_square || p_triangle || p_up || p_down || p_left || p_right ||
            p_l1 || p_r1 || p_start || p_select || d_l2 || d_r2

  # Left Stick discrete menu navigation with auto-repeat cooldown
  nav_up = p_up
  nav_down = p_down
  nav_left = p_left
  nav_right = p_right
  if stick_nav_cd <= 0
    if ly < -0.52_f32
      nav_up = true
      stick_nav_cd = 11
    elsif ly > 0.52_f32
      nav_down = true
      stick_nav_cd = 11
    elsif lx < -0.52_f32
      nav_left = true
      stick_nav_cd = 11
    elsif lx > 0.52_f32
      nav_right = true
      stick_nav_cd = 11
    end
  end

  # Idle Auto-Fade & Wake Logic
  if any_btn || any_stick
    idle_frames = 0
    if zen_manual && !p_triangle
      zen_manual = false
    end
  else
    idle_frames += 1
  end

  want_zen = !grid_open && (zen_manual || idle_frames >= IDLE_FADE_THRESHOLD)
  if want_zen
    ui_alpha_f -= 0.022_f32
    ui_alpha_f = 0.0_f32 if ui_alpha_f < 0.0_f32
  else
    ui_alpha_f += 0.09_f32
    ui_alpha_f = 1.0_f32 if ui_alpha_f > 1.0_f32
  end

  cur_album = albums[playing_album_idx]
  cur_tracks = cur_album.tracks
  cur_track_count = cur_tracks.size
  cur_track = cur_tracks[playing_track_idx]
  cur_dur_f = cur_track.duration_sec.to_f32
  cur_dur_f = 1.0_f32 if cur_dur_f < 1.0_f32

  # Master Volume: Right Stick Y or Select + DPAD Up/Down
  if ry.abs > 0.22_f32
    vol_step = (-ry * 3.2_f32).round.to_i
    if vol_step != 0
      master_vol = (master_vol + vol_step).clamp(0, 255)
      Citrine::Audio.set_volume(master_vol)
    end
  elsif d_select && (p_up || p_down)
    master_vol = (master_vol + (p_up ? 16 : -16)).clamp(0, 255)
    Citrine::Audio.set_volume(master_vol)
    nav_up = false
    nav_down = false
  end

  # Triangle: Toggle Album Library Grid ONLY when `ALBUM_COUNT > 1`; otherwise toggle Zen Art Showcase
  if p_triangle
    if ALBUM_COUNT > 1
      grid_open = !grid_open
      if grid_open
        grid_cursor_idx = playing_album_idx
        zen_manual = false
      end
    else
      zen_manual = !zen_manual
    end
  end

  if ALBUM_COUNT > 1 && grid_open
    # =========================================================================
    # Multi-Album Library Grid Navigation (`4` columns x `2` visible rows)
    # =========================================================================
    if nav_left && (grid_cursor_idx % 4) > 0
      grid_cursor_idx -= 1
    elsif nav_right && (grid_cursor_idx % 4) < 3 && (grid_cursor_idx + 1) < ALBUM_COUNT
      grid_cursor_idx += 1
    elsif nav_up && (grid_cursor_idx - 4) >= 0
      grid_cursor_idx -= 4
    elsif nav_down && (grid_cursor_idx + 4) < ALBUM_COUNT
      grid_cursor_idx += 4
    end

    if p_l1
      grid_cursor_idx = (grid_cursor_idx - 8).clamp(0, ALBUM_COUNT - 1)
    elsif p_r1
      grid_cursor_idx = (grid_cursor_idx + 8).clamp(0, ALBUM_COUNT - 1)
    end

    cur_row = grid_cursor_idx // 4
    if cur_row < grid_scroll_row
      grid_scroll_row = cur_row
    elsif cur_row > grid_scroll_row + 1
      grid_scroll_row = cur_row - 1
    end

    if p_circle || p_select
      grid_open = false
    elsif p_cross || p_start
      if grid_cursor_idx != playing_album_idx
        playing_album_idx = grid_cursor_idx
        cur_album = albums[playing_album_idx]
        cur_tracks = cur_album.tracks
        cur_track_count = cur_tracks.size
        playing_track_idx = 0
        focus_track_idx = 0
        track_scroll_top = 0
        elapsed_sec_f = 0.0_f32
        scrub_dir = 0
        scrub_hold_frames = 0
        transport_state = 0

        # Swap 1.00 MB PSMCT32 Hero Cover cleanly (free previous 4,096 GS blocks before loading next!)
        Citrine.unload_texture(hero_tex) if hero_tex > 0
        hero_tex = Citrine.load_texture(cur_album.cover_path)
        hero_w = hero_tex > 0 ? Citrine.texture_query(hero_tex, 1) : 512
        hero_h = hero_tex > 0 ? Citrine.texture_query(hero_tex, 2) : 512
        Citrine::Audio.play_music(cur_tracks[0].cas_path)
      end
      grid_open = false
    end
  else
    # =========================================================================
    # Now Playing Transport & Tracklist Navigation
    # =========================================================================
    if p_square
      repeat_mode = (repeat_mode + 1) % 3
    end

    if p_circle
      shuffle_on = !shuffle_on
    end

    if nav_up && !d_select
      focus_track_idx = (focus_track_idx - 1 + cur_track_count) % cur_track_count
    elsif nav_down && !d_select
      focus_track_idx = (focus_track_idx + 1) % cur_track_count
    end

    # Keep focused track inside 8-row visible scroll window
    if focus_track_idx < track_scroll_top
      track_scroll_top = focus_track_idx
    elsif focus_track_idx >= track_scroll_top + 8
      track_scroll_top = focus_track_idx - 7
    end

    if p_cross || p_start
      if focus_track_idx != playing_track_idx
        playing_track_idx = focus_track_idx
        cur_track = cur_tracks[playing_track_idx]
        cur_dur_f = cur_track.duration_sec.to_f32
        elapsed_sec_f = 0.0_f32
        scrub_dir = 0
        transport_state = 0
        Citrine::Audio.play_music(cur_track.cas_path)
      elsif transport_state == 0
        transport_state = 1
        Citrine::Audio.pause_stream
      elsif transport_state == 1
        transport_state = 0
        Citrine::Audio.resume_stream
      else
        transport_state = 0
        elapsed_sec_f = 0.0_f32
        Citrine::Audio.play_music(cur_track.cas_path)
      end
    end

    # Previous / Next Track (`DPAD Left` / `DPAD Right`)
    if nav_right || nav_left
      if nav_left && elapsed_sec_f > 4.0_f32
        # Spotify behavior: Left after >4s rewinds current track to 0:00
        elapsed_sec_f = 0.0_f32
        Citrine::Audio.seek_music(0.0_f32) if transport_state != 2
      else
        if shuffle_on && cur_track_count > 1
          shuffle_rng = (shuffle_rng ^ (shuffle_rng << 13)) ^ ((shuffle_rng >> 17) & 0x7FFF)
          step = 1 + ((shuffle_rng & 0x7FFFFFFF) % (cur_track_count - 1))
          playing_track_idx = (playing_track_idx + step) % cur_track_count
        elsif nav_right
          playing_track_idx = (playing_track_idx + 1) % cur_track_count
        else
          playing_track_idx = (playing_track_idx - 1 + cur_track_count) % cur_track_count
        end
        focus_track_idx = playing_track_idx
        if focus_track_idx < track_scroll_top
          track_scroll_top = focus_track_idx
        elsif focus_track_idx >= track_scroll_top + 8
          track_scroll_top = focus_track_idx - 7
        end
        cur_track = cur_tracks[playing_track_idx]
        cur_dur_f = cur_track.duration_sec.to_f32
        elapsed_sec_f = 0.0_f32
        scrub_dir = 0
        transport_state = 0
        Citrine::Audio.play_music(cur_track.cas_path)
      end
    end

    # Quick Jump (`L1` / `R1`: +/-10s, or +/-5 min when holding `Select` on long mixes!)
    if (p_r1 || p_l1) && transport_state != 2
      jump_s = d_select ? 300.0_f32 : 10.0_f32
      elapsed_sec_f += p_r1 ? jump_s : -jump_s
      elapsed_sec_f = 0.0_f32 if elapsed_sec_f < 0.0_f32
      elapsed_sec_f = cur_dur_f - 0.5_f32 if elapsed_sec_f >= cur_dur_f
      elapsed_sec_f = 0.0_f32 if elapsed_sec_f < 0.0_f32
      Citrine::Audio.seek_music(elapsed_sec_f)
    end

    # Smooth Accelerated Timeline Scrubbing (`L2` / `R2` held: ramps 8x -> 60x -> 600x for 6-hour epics!)
    was_scrubbing = scrub_dir != 0
    if (d_r2 || d_l2) && transport_state != 2
      scrub_dir = d_r2 ? 1 : -1
      scrub_hold_frames += 1
      mult = if scrub_hold_frames < 45
               8.0_f32
             elsif scrub_hold_frames < 120
               32.0_f32
             elsif cur_dur_f >= 1800.0_f32 && scrub_hold_frames >= 180
               600.0_f32
             else
               90.0_f32
             end
      elapsed_sec_f += (scrub_dir.to_f32 * mult) / 60.0_f32
      elapsed_sec_f = 0.0_f32 if elapsed_sec_f < 0.0_f32
      elapsed_sec_f = cur_dur_f - 0.5_f32 if elapsed_sec_f >= cur_dur_f
      elapsed_sec_f = 0.0_f32 if elapsed_sec_f < 0.0_f32
      # Live preview audio seek every 18 frames while scrubbing
      if (scrub_hold_frames % 18) == 0
        Citrine::Audio.seek_music(elapsed_sec_f)
      end
    else
      scrub_dir = 0
      scrub_hold_frames = 0
      if was_scrubbing && transport_state != 2
        Citrine::Audio.seek_music(elapsed_sec_f)
      end
    end
  end

  # Advance playback clock & handle automatic track/album progression
  if transport_state == 0 && scrub_dir == 0
    elapsed_sec_f += 0.0166667_f32
    if elapsed_sec_f >= cur_dur_f
      if repeat_mode == 2
        # Repeat One
        elapsed_sec_f = 0.0_f32
        Citrine::Audio.play_music(cur_track.cas_path)
      elsif shuffle_on && cur_track_count > 1
        shuffle_rng = (shuffle_rng ^ (shuffle_rng << 13)) ^ ((shuffle_rng >> 17) & 0x7FFF)
        playing_track_idx = (playing_track_idx + 1 + ((shuffle_rng & 0x7FFFFFFF) % (cur_track_count - 1))) % cur_track_count
        focus_track_idx = playing_track_idx
        cur_track = cur_tracks[playing_track_idx]
        elapsed_sec_f = 0.0_f32
        Citrine::Audio.play_music(cur_track.cas_path)
      elsif playing_track_idx + 1 < cur_track_count
        playing_track_idx += 1
        focus_track_idx = playing_track_idx
        if focus_track_idx >= track_scroll_top + 8
          track_scroll_top = focus_track_idx - 7
        end
        cur_track = cur_tracks[playing_track_idx]
        elapsed_sec_f = 0.0_f32
        Citrine::Audio.play_music(cur_track.cas_path)
      elsif repeat_mode == 1
        # Repeat Album (or advance to next album when multi-album collection!)
        if ALBUM_COUNT > 1
          playing_album_idx = (playing_album_idx + 1) % ALBUM_COUNT
          cur_album = albums[playing_album_idx]
          cur_tracks = cur_album.tracks
          cur_track_count = cur_tracks.size
          Citrine.unload_texture(hero_tex) if hero_tex > 0
          hero_tex = Citrine.load_texture(cur_album.cover_path)
          hero_w = hero_tex > 0 ? Citrine.texture_query(hero_tex, 1) : 512
          hero_h = hero_tex > 0 ? Citrine.texture_query(hero_tex, 2) : 512
        end
        playing_track_idx = 0
        focus_track_idx = 0
        track_scroll_top = 0
        cur_track = cur_tracks[0]
        elapsed_sec_f = 0.0_f32
        Citrine::Audio.play_music(cur_track.cas_path)
      else
        transport_state = 2
        elapsed_sec_f = cur_dur_f
        Citrine::Audio.stop_stream
      end
    end
  end

  # Smoothly lerp ambient Spotify background & accent colors toward active (or hovered library) album
  theme_alb = (ALBUM_COUNT > 1 && grid_open) ? albums[grid_cursor_idx] : cur_album
  bg_top_r += (theme_alb.top_r.to_f32 - bg_top_r) * 0.08_f32
  bg_top_g += (theme_alb.top_g.to_f32 - bg_top_g) * 0.08_f32
  bg_top_b += (theme_alb.top_b.to_f32 - bg_top_b) * 0.08_f32
  bg_bot_r += (theme_alb.bot_r.to_f32 - bg_bot_r) * 0.08_f32
  bg_bot_g += (theme_alb.bot_g.to_f32 - bg_bot_g) * 0.08_f32
  bg_bot_b += (theme_alb.bot_b.to_f32 - bg_bot_b) * 0.08_f32
  acc_r_f += (theme_alb.acc_r.to_f32 - acc_r_f) * 0.10_f32
  acc_g_f += (theme_alb.acc_g.to_f32 - acc_g_f) * 0.10_f32
  acc_b_f += (theme_alb.acc_b.to_f32 - acc_b_f) * 0.10_f32

  acc_ri = acc_r_f.to_i32.clamp(0, 255)
  acc_gi = acc_g_f.to_i32.clamp(0, 255)
  acc_bi = acc_b_f.to_i32.clamp(0, 255)

  # Smoothstep Zen glide factor (`0.0` = active HUD, `1.0` = controls faded out & cover art center-stage)
  zen_raw = 1.0_f32 - ui_alpha_f
  zen_s = zen_raw * zen_raw * (3.0_f32 - 2.0_f32 * zen_raw)

  # ===========================================================================
  # RENDERING (`640x448` @ 60 FPS)
  # ===========================================================================
  Citrine.begin_drawing

  # 1. Smooth 14-band vertical Spotify ambient wash gradient
  band_i = 0
  while band_i < 14
    t = band_i.to_f32 / 13.0_f32
    # Bias wash toward top 45% of screen like Spotify Desktop/TV
    wash = 1.0_f32 - t
    wash_sq = wash * wash
    br = (bg_bot_r + (bg_top_r - bg_bot_r) * wash_sq).to_i32.clamp(0, 255)
    bg = (bg_bot_g + (bg_top_g - bg_bot_g) * wash_sq).to_i32.clamp(0, 255)
    bb = (bg_bot_b + (bg_top_b - bg_bot_b) * wash_sq).to_i32.clamp(0, 255)
    Citrine.draw_rectangle(0, band_i * 32, 640, 32, Color.new(br.to_u8, bg.to_u8, bb.to_u8, 255_u8))
    band_i += 1
  end

  # 2. Hero Cover Art Geometry (smoothly glides `(26, 48) 232x232` -> Center Stage `(152, 56) 336x336` on idle!)
  cov_x = (26.0_f32 + (152.0_f32 - 26.0_f32) * zen_s + 0.5_f32).to_i32
  cov_y = (48.0_f32 + (56.0_f32 - 48.0_f32) * zen_s + 0.5_f32).to_i32
  cov_sz = (232.0_f32 + (336.0_f32 - 232.0_f32) * zen_s + 0.5_f32).to_i32

  unless ALBUM_COUNT > 1 && grid_open
    # Soft layered ambient glow & drop shadow behind Center-Stage 1 MB PSMCT32 Cover Art
    Citrine.draw_rectangle(cov_x - 14, cov_y - 10, cov_sz + 28, cov_sz + 28, Color.new(acc_ri.to_u8, acc_gi.to_u8, acc_bi.to_u8, 18_u8))
    Citrine.draw_rectangle(cov_x - 7, cov_y - 4, cov_sz + 14, cov_sz + 16, Color.new(acc_ri.to_u8, acc_gi.to_u8, acc_bi.to_u8, 28_u8))
    Citrine.draw_rectangle(cov_x + 4, cov_y + 8, cov_sz, cov_sz, Color.new(0_u8, 0_u8, 0_u8, 150_u8))
    Citrine.draw_rectangle(cov_x - 2, cov_y - 2, cov_sz + 4, cov_sz + 4, Color.new(38_u8, 40_u8, 48_u8, 210_u8))

    if hero_tex > 0
      cw = hero_w > 0 ? hero_w : 512
      ch = hero_h > 0 ? hero_h : 512
      Citrine.draw_texture_pro(hero_tex, 0, 0, cw, ch, cov_x, cov_y, cov_sz, cov_sz, 0.0_f32, 0, 0, Color::White, 0)
    else
      Citrine.draw_rectangle(cov_x, cov_y, cov_sz, cov_sz, Color.new(28_u8, 30_u8, 38_u8, 255_u8))
    end
  end

  # 3. Foreground HUD Chrome (fades smoothly to alpha 0 in Zen mode!)
  if ui_alpha_f > 0.01_f32
    c_white = rgba(255, 255, 255, 255, ui_alpha_f)
    c_sub = rgba(179, 179, 186, 255, ui_alpha_f)
    c_dim = rgba(122, 124, 134, 255, ui_alpha_f)
    c_acc = rgba(acc_ri, acc_gi, acc_bi, 255, ui_alpha_f)
    c_green = rgba(30, 215, 96, 255, ui_alpha_f)
    c_panel = rgba(18, 18, 22, 212, ui_alpha_f)
    c_panel_hi = rgba(42, 44, 54, 225, ui_alpha_f)
    c_bar_bg = rgba(12, 12, 15, 242, ui_alpha_f)

    # --- Top Navigation Header ---
    # Spotify-style accent soundwave pill on top-left
    Citrine.draw_circle(34, 22, 10, c_green)
    Citrine.draw_rectangle(29, 19, 11, 2, rgba(10, 10, 12, 240, ui_alpha_f))
    Citrine.draw_rectangle(30, 22, 9, 2, rgba(10, 10, 12, 240, ui_alpha_f))
    Citrine.draw_rectangle(31, 25, 7, 2, rgba(10, 10, 12, 240, ui_alpha_f))

    if ALBUM_COUNT > 1
      # Multi-Album Navigation Pills (shown ONLY when `ALBUM_COUNT > 1`!)
      np_bg = grid_open ? rgba(28, 28, 34, 190, ui_alpha_f) : rgba(255, 255, 255, 36, ui_alpha_f)
      lib_bg = grid_open ? c_acc : rgba(28, 28, 34, 210, ui_alpha_f)
      lib_fg = grid_open ? rgba(10, 10, 14, 255, ui_alpha_f) : c_white

      Citrine.draw_rectangle(54, 11, 106, 22, np_bg)
      ui_font.draw_centered("Now Playing", 107, 17, body_sz, grid_open ? c_sub : c_white)

      Citrine.draw_rectangle(168, 11, 158, 22, lib_bg)
      ui_font.draw_centered("Library (#{ALBUM_COUNT}) [▲]", 247, 17, body_sz, lib_fg)
    else
      ui_font.draw("NOW PLAYING", 52, 17, body_sz, c_sub)
    end

    # Stream quality badge on top-right (`m3x6` 1:1 micro chrome)
    sr_khz = cur_track.sample_rate // 1000
    ch_tag = cur_track.channels == 2 ? "STEREO" : "MONO"
    ui_micro_font.draw_right("#{sr_khz}KHZ #{ch_tag} • 32-BIT ART", 614, 18, micro_sz, c_dim)

    if ALBUM_COUNT > 1 && grid_open
      # =======================================================================
      # MULTI-ALBUM SPOTIFY LIBRARY SELECTOR GRID (`ALBUM_COUNT > 1` ONLY!)
      # =======================================================================
      ui_title_font.draw("Your Library", 26, 44, title_sz, c_white)
      page_cur = (grid_cursor_idx // 8) + 1
      page_tot = (ALBUM_COUNT + 7) // 8
      ui_micro_font.draw_right("ALBUM #{grid_cursor_idx + 1}/#{ALBUM_COUNT}  •  PAGE #{page_cur}/#{page_tot} (L1/R1)", 614, 50, micro_sz, c_sub)

      # Render `4 x 2` visible album cards
      vis_r = 0
      while vis_r < 2
        row_idx = grid_scroll_row + vis_r
        vis_c = 0
        while vis_c < 4
          a_idx = row_idx * 4 + vis_c
          if a_idx < ALBUM_COUNT
            galb = albums[a_idx]
            cx = 26 + vis_c * 150
            cy = 72 + vis_r * 136
            is_sel = (a_idx == grid_cursor_idx)
            is_playing_alb = (a_idx == playing_album_idx)

            if is_sel
              Citrine.draw_rectangle(cx - 2, cy - 2, 142, 128, c_acc)
              Citrine.draw_rectangle(cx, cy, 138, 124, rgba(36, 38, 48, 248, ui_alpha_f))
            else
              Citrine.draw_rectangle(cx, cy, 138, 124, rgba(22, 22, 28, 222, ui_alpha_f))
            end

            # Cover thumbnail (`74x74`) from 2-slot LRU `256x256` PSMT8 sheet cache
            tx = cx + 32
            ty = cy + 8
            Citrine.draw_rectangle(tx - 1, ty - 1, 76, 76, rgba(0, 0, 0, 160, ui_alpha_f))
            thumb_cache.draw_thumb(galb.thumb_page, galb.thumb_cell, tx, ty, 74, 74, c_white)

            # Spotify floating green play badge on active/selected card
            if is_playing_alb || is_sel
              badge_col = is_playing_alb ? c_green : c_acc
              Citrine.draw_circle(tx + 62, ty + 62, 10, badge_col)
              Citrine.draw_triangle(tx + 59, ty + 57, tx + 59, ty + 67, tx + 67, ty + 62, rgba(10, 10, 12, 255, ui_alpha_f))
            end

            # UTF-8 Album Title (marquee when hovered, ellipsis otherwise), Artist (`10px` 1x), & Track Count (`m3x6` 1x)
            if is_sel
              ui_font.draw_marquee(galb.title, cx + 8, cy + 89, 122, anim_time_f, body_sz, c_white, 30.0_f32)
            else
              ui_font.draw_ellipsis(galb.title, cx + 8, cy + 89, 122, body_sz, c_white)
            end
            ui_font.draw_ellipsis(galb.artist, cx + 8, cy + 105, 100, body_sz, c_sub)
            ui_micro_font.draw_right("#{galb.tracks.size}", cx + 130, cy + 107, micro_sz, is_playing_alb ? c_green : c_dim)
          end
          vis_c += 1
        end
        vis_r += 1
      end
    else
      # =======================================================================
      # NOW PLAYING ALBUM HEADER & SCROLLABLE 8-ROW UTF-8 TRACKLIST PANEL
      # =======================================================================
      # Split 3-tier album caption beneath 232x232 hero cover art:
      #   Line 1: Album Title (`16px` pan-Unicode title tier)
      #   Line 2: Multilingual Artist (`10px` pan-Unicode body tier)
      #   Line 3: Song count & total runtime (`m3x6` micro tier — never clipped by long artist names)
      ui_title_font.draw_marquee(cur_album.title, 26, 287, 232, anim_time_f, title_sz, c_white, 28.0_f32)
      ui_font.draw_ellipsis(cur_album.artist, 26, 307, 232, body_sz, c_sub)
      ui_micro_font.draw(cur_album.stats_label, 26, 323, micro_sz, c_dim)

      # Right-side Spotify Tracklist Card (`x = 274..614, y = 48..334`)
      Citrine.draw_rectangle(274, 48, 340, 286, c_panel)
      Citrine.draw_rectangle(274, 71, 340, 1, rgba(255, 255, 255, 22, ui_alpha_f))
      ui_micro_font.draw("#", 286, 57, micro_sz, c_dim)
      ui_micro_font.draw("TITLE", 310, 57, micro_sz, c_dim)
      ui_micro_font.draw_right("TIME", 602, 57, micro_sz, c_dim)

      row = 0
      while row < 8
        t_idx = track_scroll_top + row
        if t_idx < cur_track_count
          tr = cur_tracks[t_idx]
          ry_pos = 76 + row * 31
          is_act = (t_idx == playing_track_idx)
          is_foc = (t_idx == focus_track_idx)

          if is_foc
            Citrine.draw_rectangle(280, ry_pos, 328, 28, c_panel_hi)
            Citrine.draw_rectangle(280, ry_pos, 3, 28, c_acc)
          elsif is_act
            Citrine.draw_rectangle(280, ry_pos, 328, 28, rgba(30, 215, 96, 24, ui_alpha_f))
          end

          if is_act && transport_state == 0
            # Animated 3-bar Spotify green equalizer indicator
            b0 = 4 + (((anim_time_f * 13.0_f32).to_i32) % 11)
            b1 = 5 + (((anim_time_f * 19.0_f32 + 4.0_f32).to_i32) % 12)
            b2 = 4 + (((anim_time_f * 15.0_f32 + 8.0_f32).to_i32) % 10)
            Citrine.draw_rectangle(286, ry_pos + 21 - b0, 2, b0, c_green)
            Citrine.draw_rectangle(290, ry_pos + 21 - b1, 2, b1, c_green)
            Citrine.draw_rectangle(294, ry_pos + 21 - b2, 2, b2, c_green)
          else
            ui_micro_font.draw(tr.num_label, 286, ry_pos + 10, micro_sz, is_act ? c_green : c_dim)
          end

          title_col = is_act ? c_green : c_white
          if is_foc || is_act
            ui_font.draw_marquee(tr.title, 310, ry_pos + 9, 252, anim_time_f, body_sz, title_col, 28.0_f32)
          else
            ui_font.draw_ellipsis(tr.title, 310, ry_pos + 9, 252, body_sz, title_col)
          end
          ui_micro_font.draw_right(tr.duration_label, 602, ry_pos + 10, micro_sz, is_foc ? c_white : c_sub)
        end
        row += 1
      end

      # Minimal scrollbar thumb when album has > 8 tracks
      if cur_track_count > 8
        sb_h = (8 * 246) // cur_track_count
        sb_h = 18 if sb_h < 18
        max_top = cur_track_count - 8
        sb_y = 78 + ((track_scroll_top * (246 - sb_h)) // max_top)
        Citrine.draw_rectangle(610, 78, 3, 246, rgba(255, 255, 255, 18, ui_alpha_f))
        Citrine.draw_rectangle(610, sb_y, 3, sb_h, c_acc)
      end
    end

    # =========================================================================
    # BOTTOM SPOTIFY NOW-PLAYING TRANSPORT BAR (`y = 346..448`)
    # =========================================================================
    Citrine.draw_rectangle(0, 346, 640, 102, c_bar_bg)
    Citrine.draw_rectangle(0, 346, 640, 1, rgba(255, 255, 255, 24, ui_alpha_f))

    # Left column: Now Playing Track Title (`16px` 1x) & Artist (`10px` 1x)
    ui_title_font.draw_marquee(cur_track.title, 20, 356, 184, anim_time_f, title_sz, c_white, 28.0_f32)
    ui_font.draw_ellipsis(cur_track.artist, 20, 377, 184, body_sz, c_sub)

    # Center column: Transport Icons (Shuffle, Prev, Circular Play/Pause, Next, Repeat)
    shuf_col = shuffle_on ? c_green : c_dim
    ui_micro_font.draw("SHF", 232, 362, micro_sz, shuf_col)
    if shuffle_on
      Citrine.draw_circle(238, 374, 2, c_green)
    end

    # Prev icon (`|<`)
    Citrine.draw_rectangle(274, 359, 2, 12, c_white)
    Citrine.draw_triangle(286, 359, 276, 365, 286, 371, c_white)

    # Center circular Spotify Play / Pause button (`cx = 320, cy = 365, r = 14`)
    Citrine.draw_circle(320, 365, 14, c_white)
    dark_icon = rgba(12, 12, 16, 255, ui_alpha_f)
    if transport_state == 0
      Citrine.draw_rectangle(315, 359, 3, 12, dark_icon)
      Citrine.draw_rectangle(322, 359, 3, 12, dark_icon)
    else
      Citrine.draw_triangle(316, 358, 316, 372, 327, 365, dark_icon)
    end

    # Next icon (`>|`)
    Citrine.draw_triangle(354, 359, 354, 371, 364, 365, c_white)
    Citrine.draw_rectangle(365, 359, 2, 12, c_white)

    # Repeat badge (`RPT` / `RPT 1`)
    rep_lbl = repeat_mode == 2 ? "RPT 1" : "RPT"
    rep_col = repeat_mode > 0 ? c_green : c_dim
    ui_micro_font.draw(rep_lbl, 392, 362, micro_sz, rep_col)
    if repeat_mode > 0
      Citrine.draw_circle(400, 374, 2, c_green)
    end

    # Interactive Scrubber Bar + Elapsed / Duration Timestamps (`H:MM:SS` or `M:SS` in `m3x6` 1x)
    el_int = elapsed_sec_f.to_i32
    el_lbl = TimeFmt.format(el_int)
    ui_micro_font.draw_right(el_lbl, 198, 400, micro_sz, scrub_dir != 0 ? c_acc : c_sub)

    bar_x = 206
    bar_y = 401
    bar_w = 228
    prog_ratio = (elapsed_sec_f / cur_dur_f).clamp(0.0_f32, 1.0_f32)
    fill_w = (prog_ratio * bar_w.to_f32 + 0.5_f32).to_i32

    Citrine.draw_rectangle(bar_x, bar_y, bar_w, 5, rgba(72, 74, 84, 220, ui_alpha_f))
    if fill_w > 0
      Citrine.draw_rectangle(bar_x, bar_y, fill_w, 5, scrub_dir != 0 ? c_green : c_acc)
    end
    Citrine.draw_circle(bar_x + fill_w, bar_y + 2, scrub_dir != 0 ? 6 : 4, c_white)
    ui_micro_font.draw(cur_track.duration_label, 442, 400, micro_sz, c_sub)

    # Right column: Volume Pill & Bar
    vol_pct = (master_vol * 100) // 255
    ui_micro_font.draw("VOL #{vol_pct}%", 510, 362, micro_sz, c_sub)
    Citrine.draw_rectangle(510, 378, 106, 5, rgba(72, 74, 84, 220, ui_alpha_f))
    vol_fill = (master_vol * 106) // 255
    Citrine.draw_rectangle(510, 378, vol_fill, 5, c_green)
    Citrine.draw_circle(510 + vol_fill, 380, 3, c_white)

    # Concise contextual DualShock 2 button hint strip along bottom edge (`m3x6` 1x)
    hint = if ALBUM_COUNT > 1 && grid_open
             "X: PLAY ALBUM   O/▲: BACK   L1/R1: PAGE   DPAD/STICK: NAVIGATE"
           elsif ALBUM_COUNT > 1
             "X: PLAY/PAUSE   ▲: LIBRARY (#{ALBUM_COUNT})   ■: REPEAT   O: SHUFFLE   L1/R1: ±10S   L2/R2: SCRUB"
           else
             "X: PLAY/PAUSE   ■: REPEAT   O: SHUFFLE   L1/R1: ±10S   L2/R2: SCRUB   ▲: ZEN COVER"
           end
    ui_micro_font.draw_centered(hint, 320, 427, micro_sz, c_dim)
  end

  Citrine.end_drawing
end

Citrine.unload_texture(hero_tex) if hero_tex > 0
thumb_cache.unload_all
ui_micro_font.unload
ui_font.unload
ui_title_font.unload
Citrine.close_window
