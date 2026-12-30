require "citrine"
require "citrine/draw2d"
require "citrine/video"
require "./src/video_macros"
require "./src/catalog"

# ==============================================================================
# Advanced 02 — DVD Cinema Video Player (`examples/advanced/02_dvd_cinema_video_player`)
# ==============================================================================
# Features:
#   - `CVF2` Variable-Sector `PSMCT16` (32,768-color + 4x4 Bayer dithering) SWAR Video
#   - Continuous Hardware True Stereo SPU2 ADPCM Ring Buffer + `SD_VA_NAX` Master Clock
#   - Multi-Gigabyte DVD-5 UDF Extent Streaming & O(1) Keyframe Seeking (>2 GiB safe)
#   - Multi-Language UTF-8 Subtitles (`.csub`) displaying actual stream `title` metadata
#   - Auto-Hiding Glassmorphic Cinema OSD + Interactive Chapter & Disc Title Browser
#
# DualShock 2 Controls:
#   Cross / Start     - Play / Pause (or jump to selected Chapter / Title in menu)
#   L1 / R1           - Skip -10s / +10s (Hold Select + L1/R1: Prev / Next Chapter)
#   L2 / R2 (Hold)    - Smooth accelerated Rewind / Fast-Forward live keyframe scrub
#   Square            - Cycle Subtitle Tracks (reads actual track names) -> Off
#   Circle            - Cycle Aspect Ratio (Auto Fit -> 16:9 -> 4:3 -> Zoom -> Stretch)
#   Triangle          - Open / Close DVD Chapter & Disc Title Browser
#   Right Stick Y     - Master Stereo Volume +/- (or Hold Select + DPAD Up/Down)
# ==============================================================================

add_video "../09_open_world_zone_streaming/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm", "TV Broadcast Reflection"
build_video_disc!

SCREEN_WIDTH            =      640
SCREEN_HEIGHT           =      448
TARGET_FPS              =       60
SHORT_CLIP_AUTO_LOOP_MS =   45_000
DEFAULT_POSTER_WIDTH    =      256
DEFAULT_POSTER_HEIGHT   =      144
DEFAULT_VOLUME_PERCENT  =       90
DEFAULT_VOLUME_GAIN     = 0.90_f32

catalog = VideoCatalog.load(CATALOG_BIN_PATH)
videos = catalog.videos

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "Citrine DVD Cinema Player")
Citrine.set_target_fps(TARGET_FPS)

ui_font = Font.load(UI_FONT_PATH, true)
sub_player = ActiveSubtitlePlayer.new

active_vid_idx = 0
cur_vid = videos[0]
loop_clip = (VIDEO_COUNT == 1 && cur_vid.duration_ms < SHORT_CLIP_AUTO_LOOP_MS)
stream = VideoStream.open(cur_vid.cvf_path, loop_clip)

poster_tex = Citrine.load_texture(cur_vid.poster_path)
poster_w = poster_tex > 0 ? Citrine.texture_query(poster_tex, 1) : DEFAULT_POSTER_WIDTH
poster_h = poster_tex > 0 ? Citrine.texture_query(poster_tex, 2) : DEFAULT_POSTER_HEIGHT

# Active subtitle index: -1 = Off, 0..subtitles.size-1 = active track
active_sub_idx = cur_vid.subtitles.size > 0 ? 0 : -1
if active_sub_idx >= 0
  sub_player.load_track(cur_vid.subtitles[0])
end

# Aspect mode: 0=Auto Fit (DAR), 1=16:9 Widescreen, 2=4:3 CRT, 3=Zoom/Fill, 4=Full Stretch
aspect_mode = 0

# Chapter / Title Browser Modal state
menu_open = false
menu_tab = 0 # 0 = Chapters, 1 = Disc Titles (when VIDEO_COUNT > 1)
chap_cursor = 0
chap_scroll = 0
title_cursor = 0
title_scroll = 0

# Master Volume (`0..100`%)
vol_pct = DEFAULT_VOLUME_PERCENT
stream.volume = DEFAULT_VOLUME_GAIN
stream.play

# Scrubbing & Auto-Hide OSD state
scrub_dir = 0
scrub_hold_frames = 0
scrub_cursor_ms = 0
scrub_acc_f = 0.0_f32

IDLE_HIDE_FRAMES = 210 # 3.5 seconds at 60 FPS
idle_frames = 0
osd_alpha_f = 1.0_f32
toast_text = ""
toast_timer = 0
anim_time_f = 0.0_f32
stick_nav_cd = 0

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

def aspect_mode_label(mode : Int32, anum : Int32, aden : Int32) : String
  if mode == 0
    "Auto (#{anum}:#{aden})"
  elsif mode == 1
    "16:9 Wide"
  elsif mode == 2
    "4:3 CRT"
  elsif mode == 3
    "Zoom Fill"
  else
    "Stretch"
  end
end

Citrine.main_loop do
  pad = Citrine.player(0)
  dt = Citrine.get_delta_time
  dt = 0.016667_f32 if dt <= 0.0001_f32 || dt > 0.25_f32
  anim_time_f += dt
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
  p_start = pad.button_pressed?(Button::Start)
  p_select = pad.button_pressed?(Button::Select)

  d_l2 = pad.button_down?(Button::L2)
  d_r2 = pad.button_down?(Button::R2)
  d_select = pad.button_down?(Button::Select)

  any_stick = lx.abs > 0.20_f32 || ly.abs > 0.20_f32 || rx.abs > 0.20_f32 || ry.abs > 0.20_f32
  any_btn = p_cross || p_circle || p_square || p_triangle || p_up || p_down || p_left || p_right ||
            p_l1 || p_r1 || p_start || p_select || d_l2 || d_r2

  nav_up = p_up
  nav_down = p_down
  nav_left = p_left
  nav_right = p_right
  if stick_nav_cd <= 0
    if ly < -0.52_f32
      nav_up = true; stick_nav_cd = 11
    elsif ly > 0.52_f32
      nav_down = true; stick_nav_cd = 11
    elsif lx < -0.52_f32
      nav_left = true; stick_nav_cd = 11
    elsif lx > 0.52_f32
      nav_right = true; stick_nav_cd = 11
    end
  end

  if any_btn || any_stick
    idle_frames = 0
  else
    idle_frames += 1
  end

  cur_vid = videos[active_vid_idx]
  dur_ms = stream.duration_ms > 0 ? stream.duration_ms : cur_vid.duration_ms
  dur_ms = 1000 if dur_ms <= 0

  # Master Stereo Volume (`Right Stick Y` or `Select + DPAD Up/Down`)
  if ry.abs > 0.24_f32
    v_step = (-ry * 1.8_f32).round.to_i
    if v_step != 0
      vol_pct = (vol_pct + v_step).clamp(0, 100)
      stream.volume = vol_pct.to_f32 * 0.01_f32
      toast_text = "VOLUME: #{vol_pct}%"
      toast_timer = 75
    end
  elsif d_select && (p_up || p_down)
    vol_pct = (vol_pct + (p_up ? 5 : -5)).clamp(0, 100)
    stream.volume = vol_pct.to_f32 * 0.01_f32
    toast_text = "VOLUME: #{vol_pct}%"
    toast_timer = 75
    nav_up = false
    nav_down = false
  end

  # Square: Cycle Subtitle Tracks displaying their actual stream metadata titles!
  if p_square
    sub_total = cur_vid.subtitles.size
    if sub_total > 0
      active_sub_idx += 1
      if active_sub_idx >= sub_total
        active_sub_idx = -1
        sub_player.unload
        toast_text = "SUBTITLES: Off"
      else
        smeta = cur_vid.subtitles[active_sub_idx]
        sub_player.load_track(smeta)
        toast_text = "SUBTITLES: #{sub_player.track_title}"
      end
    else
      toast_text = "SUBTITLES: None on Disc"
    end
    toast_timer = 110
  end

  # Triangle: Toggle DVD Chapter / Title Browser Modal
  if p_triangle
    menu_open = !menu_open
    if menu_open
      chap_cursor = cur_vid.chapter_index_at(stream.elapsed_ms)
      title_cursor = active_vid_idx
      menu_tab = 0
    end
  end

  switch_to_video = -1
  jump_to_ms = -1

  if menu_open
    # =========================================================================
    # DVD Chapter & Multi-Title Browser Navigation
    # =========================================================================
    if VIDEO_COUNT > 1 && (p_l1 || p_r1)
      menu_tab = 1 - menu_tab
    end

    if menu_tab == 0
      ch_cnt = cur_vid.chapters.size
      if nav_up && chap_cursor > 0
        chap_cursor -= 1
      elsif nav_down && chap_cursor + 1 < ch_cnt
        chap_cursor += 1
      elsif nav_left && chap_cursor >= 6
        chap_cursor -= 6
      elsif nav_right && chap_cursor + 6 < ch_cnt
        chap_cursor += 6
      end

      if chap_cursor < chap_scroll
        chap_scroll = chap_cursor
      elsif chap_cursor >= chap_scroll + 6
        chap_scroll = chap_cursor - 5
      end

      if p_circle
        menu_open = false
      elsif p_cross || p_start
        jump_to_ms = cur_vid.chapters[chap_cursor].start_ms
        menu_open = false
        toast_text = "CHAPTER #{chap_cursor + 1}: #{cur_vid.chapters[chap_cursor].title}"
        toast_timer = 110
      end
    else
      if nav_up && title_cursor > 0
        title_cursor -= 1
      elsif nav_down && title_cursor + 1 < VIDEO_COUNT
        title_cursor += 1
      end

      if title_cursor < title_scroll
        title_scroll = title_cursor
      elsif title_cursor >= title_scroll + 5
        title_scroll = title_cursor - 4
      end

      if p_circle
        menu_open = false
      elsif p_cross || p_start
        if title_cursor != active_vid_idx
          switch_to_video = title_cursor
        end
        menu_open = false
      end
    end
  else
    # =========================================================================
    # Active Cinema Playback Transport Controls
    # =========================================================================
    if p_circle
      aspect_mode = (aspect_mode + 1) % 5
      toast_text = "ASPECT: #{aspect_mode_label(aspect_mode, stream.aspect_num, stream.aspect_den)}"
      toast_timer = 100
    end

    if p_cross || p_start
      if stream.finished?
        stream.play
        toast_text = "REPLAY"
      elsif stream.paused?
        stream.resume
        toast_text = "PLAY"
      elsif stream.playing?
        stream.pause
        toast_text = "PAUSED"
      else
        stream.play
        toast_text = "PLAY"
      end
      toast_timer = 75
    end

    # L1 / R1: ±10s Quick Skip (or Select + L1/R1: Previous / Next Chapter!)
    if p_l1 || p_r1
      cur_ms = stream.elapsed_ms
      if d_select && cur_vid.chapters.size > 1
        c_idx = cur_vid.chapter_index_at(cur_ms)
        target_ci = if p_r1
                      (c_idx + 1).clamp(0, cur_vid.chapters.size - 1)
                    else
                      # If > 3s into current chapter, restart current chapter; else go to previous chapter
                      (cur_ms - cur_vid.chapters[c_idx].start_ms > 3000) ? c_idx : (c_idx - 1).clamp(0, cur_vid.chapters.size - 1)
                    end
        jump_to_ms = cur_vid.chapters[target_ci].start_ms
        toast_text = "CH #{target_ci + 1}: #{cur_vid.chapters[target_ci].title}"
      else
        # Scale skip step intelligently: ±10s for clips/episodes, ±30s with DPAD Left/Right or ±10s on L1/R1
        step_ms = dur_ms < 30_000 ? 2_000 : 10_000
        jump_to_ms = (cur_ms + (p_r1 ? step_ms : -step_ms)).clamp(0, dur_ms - 100)
        toast_text = p_r1 ? "+#{step_ms // 1000}s" : "-#{step_ms // 1000}s"
      end
      toast_timer = 80
    elsif p_left || p_right
      step_ms = dur_ms >= 1_800_000 ? 60_000 : (dur_ms < 30_000 ? 2_000 : 15_000)
      jump_to_ms = (stream.elapsed_ms + (p_right ? step_ms : -step_ms)).clamp(0, dur_ms - 100)
      lbl_s = step_ms >= 60_000 ? "1m" : "#{step_ms // 1000}s"
      toast_text = p_right ? "+#{lbl_s}" : "-#{lbl_s}"
      toast_timer = 80
    end

    # L2 / R2 (Hold): Smooth Accelerated Live Keyframe Visual Scrubbing (`4x -> 16x -> 60x -> 240x`)
    want_scrub = (d_r2 ? 1 : 0) - (d_l2 ? 1 : 0)
    if want_scrub != 0
      if scrub_dir == 0
        scrub_cursor_ms = stream.elapsed_ms
        scrub_hold_frames = 0
        scrub_acc_f = 0.0_f32
      end
      scrub_dir = want_scrub
      scrub_hold_frames += 1

      mult = if dur_ms >= 1_800_000
               if scrub_hold_frames < 35
                 8.0_f32
               elsif scrub_hold_frames < 90
                 32.0_f32
               elsif scrub_hold_frames < 160
                 96.0_f32
               else
                 240.0_f32
               end
             else
               if scrub_hold_frames < 40
                 3.0_f32
               elsif scrub_hold_frames < 100
                 8.0_f32
               else
                 20.0_f32
               end
             end

      scrub_acc_f += dt * 1000.0_f32 * mult * scrub_dir.to_f32
      delta_ms = scrub_acc_f.to_i32
      if delta_ms.abs >= 200
        scrub_acc_f -= delta_ms.to_f32
        scrub_cursor_ms = (scrub_cursor_ms + delta_ms).clamp(0, dur_ms - 80)
        # Live-update decoded keyframe every 4 frames while holding trigger!
        if (scrub_hold_frames & 3) == 1
          stream.scrub_ms(scrub_cursor_ms)
        end
      end
      toast_text = scrub_dir > 0 ? "FAST FORWARD #{mult.to_i32}x" : "REWIND #{mult.to_i32}x"
      toast_timer = 20
    elsif scrub_dir != 0
      stream.seek_ms(scrub_cursor_ms)
      scrub_dir = 0
      scrub_hold_frames = 0
      scrub_acc_f = 0.0_f32
    end
  end

  # Apply queued title switch
  if switch_to_video >= 0 && switch_to_video < VIDEO_COUNT
    stream.close
    Citrine.unload_texture(poster_tex) if poster_tex > 0
    sub_player.unload

    active_vid_idx = switch_to_video
    cur_vid = videos[active_vid_idx]
    loop_clip = (VIDEO_COUNT == 1 && cur_vid.duration_ms < 45_000)
    stream = VideoStream.open(cur_vid.cvf_path, loop_clip)
    stream.volume = vol_pct.to_f32 * 0.01_f32
    stream.play

    poster_tex = Citrine.load_texture(cur_vid.poster_path)
    poster_w = poster_tex > 0 ? Citrine.texture_query(poster_tex, 1) : 256
    poster_h = poster_tex > 0 ? Citrine.texture_query(poster_tex, 2) : 144

    active_sub_idx = cur_vid.subtitles.size > 0 ? 0 : -1
    if active_sub_idx >= 0
      sub_player.load_track(cur_vid.subtitles[0])
    end
    dur_ms = stream.duration_ms > 0 ? stream.duration_ms : cur_vid.duration_ms
    toast_text = "PLAYING: #{cur_vid.title}"
    toast_timer = 120
  elsif jump_to_ms >= 0
    was_fin = stream.finished?
    stream.seek_ms(jump_to_ms)
    if was_fin
      stream.play
      stream.seek_ms(jump_to_ms)
    end
  end

  # Step streaming CVF2 video + hardware SPU2 stereo ring when not actively scrubbing
  if scrub_dir == 0
    ok_step = stream.update(dt)
    if !ok_step && stream.finished? && VIDEO_COUNT > 1 && active_vid_idx + 1 < VIDEO_COUNT
      # Auto-advance multi-title DVD playlist
      stream.close
      Citrine.unload_texture(poster_tex) if poster_tex > 0
      sub_player.unload
      active_vid_idx += 1
      cur_vid = videos[active_vid_idx]
      stream = VideoStream.open(cur_vid.cvf_path, false)
      stream.volume = vol_pct.to_f32 * 0.01_f32
      stream.play
      poster_tex = Citrine.load_texture(cur_vid.poster_path)
      poster_w = poster_tex > 0 ? Citrine.texture_query(poster_tex, 1) : 256
      poster_h = poster_tex > 0 ? Citrine.texture_query(poster_tex, 2) : 144
      active_sub_idx = cur_vid.subtitles.size > 0 ? 0 : -1
      sub_player.load_track(cur_vid.subtitles[0]) if active_sub_idx >= 0
    end
  end

  disp_ms = scrub_dir != 0 ? scrub_cursor_ms : stream.elapsed_ms
  disp_ms = dur_ms if disp_ms > dur_ms
  sub_player.update_time(disp_ms)

  # Smooth OSD auto-hide fade (`osd_alpha_f`: 1.0 visible -> 0.0 unobstructed cinema)
  keep_osd = menu_open || stream.paused? || stream.finished? || scrub_dir != 0 || idle_frames < IDLE_HIDE_FRAMES
  if keep_osd
    osd_alpha_f += 0.10_f32
    osd_alpha_f = 1.0_f32 if osd_alpha_f > 1.0_f32
  else
    osd_alpha_f -= 0.03_f32
    osd_alpha_f = 0.0_f32 if osd_alpha_f < 0.0_f32
  end

  # ===========================================================================
  # RENDER PASS (`640x448` @ 60 FPS)
  # ===========================================================================
  Citrine.begin_drawing
  Citrine.clear_background(Color::Black)

  # 1. Hardware-bilinear CVF2 Cinema Frame
  stream.draw_fitted(0, 0, 640, 448, aspect_mode, Color::White)

  # 2. Live Multi-Language UTF-8 Cinema Subtitles (always visible, gently shifts above OSD bar when OSD is up!)
  if active_sub_idx >= 0 && sub_player.has_active_cue && !menu_open
    osd_lift = (osd_alpha_f * 58.0_f32).to_i32
    two_lines = !sub_player.line2.empty?
    box_h = two_lines ? 44 : 26
    base_y = (two_lines ? 384 : 400) - osd_lift

    w1 = ui_font.measure(sub_player.line1, 15)
    w2 = two_lines ? ui_font.measure(sub_player.line2, 15) : 0
    max_tw = w1 > w2 ? w1 : w2
    box_w = (max_tw + 28).clamp(64, 608)
    box_x = 320 - (box_w >> 1)

    Citrine.draw_rectangle(box_x, base_y, box_w, box_h, Color.new(6_u8, 8_u8, 12_u8, 188_u8))
    ui_font.draw_centered(sub_player.line1, 321, base_y + 6, 15, Color::Black)
    ui_font.draw_centered(sub_player.line1, 320, base_y + 5, 15, Color.new(250_u8, 250_u8, 245_u8, 255_u8))
    if two_lines
      ui_font.draw_centered(sub_player.line2, 321, base_y + 24, 15, Color::Black)
      ui_font.draw_centered(sub_player.line2, 320, base_y + 23, 15, Color.new(250_u8, 250_u8, 245_u8, 255_u8))
    end
  end

  # 3. Top-Right Action Toast Pill (e.g. `SUBTITLES: Français (Canada)` / `ASPECT: Auto (4:3)`)
  if toast_timer > 0 && !toast_text.empty?
    t_alpha = toast_timer < 20 ? (toast_timer.to_f32 / 20.0_f32) : 1.0_f32
    tw = (ui_font.measure(toast_text, 13) + 24).clamp(80, 380)
    tx = 622 - tw
    ty = osd_alpha_f > 0.15_f32 ? 48 : 16
    Citrine.draw_rectangle(tx, ty, tw, 24, rgba(14, 18, 28, 224, t_alpha))
    Citrine.draw_rectangle(tx, ty, 3, 24, rgba(cur_vid.acc_r, cur_vid.acc_g, cur_vid.acc_b, 255, t_alpha))
    ui_font.draw_clipped(toast_text, tx + 10, ty + 5, tw - 16, 13, rgba(245, 248, 255, 255, t_alpha))
  end

  # 4. Auto-Hiding Glassmorphic DVD Transport OSD
  if osd_alpha_f > 0.01_f32
    c_bar = rgba(10, 12, 18, 214, osd_alpha_f)
    c_line = rgba(255, 255, 255, 26, osd_alpha_f)
    c_white = rgba(246, 248, 252, 255, osd_alpha_f)
    c_sub = rgba(176, 186, 204, 240, osd_alpha_f)
    c_dim = rgba(124, 134, 152, 220, osd_alpha_f)
    c_acc = rgba(cur_vid.acc_r, cur_vid.acc_g, cur_vid.acc_b, 255, osd_alpha_f)
    c_gold = rgba(255, 204, 72, 255, osd_alpha_f)

    # Top Header Strip (`y = 0..40`)
    Citrine.draw_rectangle(0, 0, 640, 40, c_bar)
    Citrine.draw_rectangle(0, 40, 640, 1, c_line)

    # DVD Disc Pill + Title + Current Chapter Badge
    Citrine.draw_rectangle(16, 10, 42, 20, c_acc)
    ui_font.draw_centered("DVD", 37, 13, 12, rgba(8, 10, 14, 255, osd_alpha_f))

    ch_idx = cur_vid.chapter_index_at(disp_ms)
    ch_label = if cur_vid.chapters.size > 1
                 "CH #{ch_idx + 1}/#{cur_vid.chapters.size} • #{cur_vid.chapters[ch_idx].title}"
               else
                 cur_vid.tech_badge
               end
    ui_font.draw_clipped(cur_vid.title, 68, 5, 310, 15, c_white)
    ui_font.draw_clipped(ch_label, 68, 22, 330, 11, c_sub)
    ui_font.draw_right(cur_vid.tech_badge, 622, 13, 11, c_dim)

    # Bottom Cinema Transport Strip (`y = 368..448`)
    Citrine.draw_rectangle(0, 368, 640, 80, c_bar)
    Citrine.draw_rectangle(0, 368, 640, 1, c_line)

    # Elapsed Timestamp | Timeline Scrubber with DVD Chapter Tick Marks | Total Duration
    el_str = TimecodeFmt.format_ms(disp_ms)
    ui_font.draw(el_str, 18, 376, 13, scrub_dir != 0 ? c_gold : c_white)
    ui_font.draw_right(cur_vid.duration_label, 622, 376, 13, c_sub)

    bar_x = 84
    bar_y = 381
    bar_w = 472
    Citrine.draw_rectangle(bar_x, bar_y, bar_w, 6, rgba(64, 72, 88, 220, osd_alpha_f))

    # Exact 32-bit overflow-safe progress fill (`disp_ms / dur_ms` safe up to 24+ hours!)
    fill_w = if dur_ms >= 100_000
               ((disp_ms // 100) * bar_w) // (dur_ms // 100)
             else
               (disp_ms * bar_w) // dur_ms
             end
    fill_w = fill_w.clamp(0, bar_w)
    if fill_w > 0
      Citrine.draw_rectangle(bar_x, bar_y, fill_w, 6, scrub_dir != 0 ? c_gold : c_acc)
    end

    # Chapter tick notches along timeline bar
    if cur_vid.chapters.size > 1
      ci_t = 1
      while ci_t < cur_vid.chapters.size
        c_ms = cur_vid.chapters[ci_t].start_ms
        tx_pos = if dur_ms >= 100_000
                   bar_x + (((c_ms // 100) * bar_w) // (dur_ms // 100))
                 else
                   bar_x + ((c_ms * bar_w) // dur_ms)
                 end
        if tx_pos > bar_x + 2 && tx_pos < bar_x + bar_w - 2
          Citrine.draw_rectangle(tx_pos, bar_y - 2, 2, 10, rgba(255, 255, 255, 165, osd_alpha_f))
        end
        ci_t += 1
      end
    end

    Citrine.draw_circle(bar_x + fill_w, bar_y + 3, scrub_dir != 0 ? 6 : 4, c_white)

    # Transport Status Row (`y = 400..424`): Play/Pause circle + Subtitle Pill + Aspect Pill + Volume
    Citrine.draw_circle(30, 412, 11, c_white)
    dark_ic = rgba(10, 12, 18, 255, osd_alpha_f)
    if stream.playing?
      Citrine.draw_rectangle(26, 407, 3, 10, dark_ic)
      Citrine.draw_rectangle(32, 407, 3, 10, dark_ic)
    else
      Citrine.draw_triangle(27, 406, 27, 418, 36, 412, dark_ic)
    end

    state_str = if scrub_dir > 0
                  "FFWD"
                elsif scrub_dir < 0
                  "RWND"
                elsif stream.finished?
                  "ENDED"
                elsif stream.paused?
                  "PAUSED"
                else
                  "PLAYING"
                end
    ui_font.draw(state_str, 48, 405, 13, scrub_dir != 0 ? c_gold : c_white)

    # Subtitle Track Pill (`[■]` + actual track metadata name!)
    sub_lbl = active_sub_idx >= 0 ? sub_player.track_title : (cur_vid.subtitles.size > 0 ? "Off" : "None")
    Citrine.draw_rectangle(124, 401, 188, 22, rgba(26, 32, 46, 220, osd_alpha_f))
    ui_font.draw_clipped("■ Sub: #{sub_lbl}", 132, 405, 174, 12, active_sub_idx >= 0 ? c_acc : c_dim)

    # Aspect Ratio Pill (`[O]`)
    asp_lbl = aspect_mode_label(aspect_mode, stream.aspect_num, stream.aspect_den)
    Citrine.draw_rectangle(320, 401, 138, 22, rgba(26, 32, 46, 220, osd_alpha_f))
    ui_font.draw_clipped("O #{asp_lbl}", 328, 405, 124, 12, c_sub)

    # Master Volume Bar
    ui_font.draw("VOL #{vol_pct}%", 472, 405, 12, c_sub)
    Citrine.draw_rectangle(536, 410, 86, 4, rgba(64, 72, 88, 220, osd_alpha_f))
    v_fill = (vol_pct * 86) // 100
    Citrine.draw_rectangle(536, 410, v_fill, 4, c_acc)

    # Bottom DualShock 2 Shortcut Strip
    menu_hint = VIDEO_COUNT > 1 ? "▲: Menu" : "▲: Chapters"
    ui_font.draw_centered("X: Play/Pause  L1/R1: -/+10s  L2/R2: Scrub  ■: Subs  O: Aspect  #{menu_hint}", 320, 427, 12, c_dim)
  end

  # 5. Interactive DVD Chapter & Multi-Title Browser Overlay (`Triangle`)
  if menu_open
    Citrine.draw_rectangle(44, 52, 552, 304, Color.new(12_u8, 15_u8, 24_u8, 242_u8))
    Citrine.draw_rectangle(44, 52, 552, 2, Color.new(cur_vid.acc_r.to_u8, cur_vid.acc_g.to_u8, cur_vid.acc_b.to_u8, 255_u8))

    acc_solid = Color.new(cur_vid.acc_r.to_u8, cur_vid.acc_g.to_u8, cur_vid.acc_b.to_u8, 255_u8)
    white_solid = Color.new(248_u8, 250_u8, 255_u8, 255_u8)
    sub_solid = Color.new(172_u8, 182_u8, 200_u8, 255_u8)
    dim_solid = Color.new(118_u8, 128_u8, 146_u8, 255_u8)

    # Tabs: Chapters | Disc Titles (when VIDEO_COUNT > 1)
    Citrine.draw_rectangle(58, 64, 148, 24, menu_tab == 0 ? acc_solid : Color.new(26_u8, 32_u8, 46_u8, 255_u8))
    ui_font.draw_centered("Chapters (#{cur_vid.chapters.size})", 132, 69, 13, menu_tab == 0 ? Color::Black : sub_solid)

    if VIDEO_COUNT > 1
      Citrine.draw_rectangle(214, 64, 158, 24, menu_tab == 1 ? acc_solid : Color.new(26_u8, 32_u8, 46_u8, 255_u8))
      ui_font.draw_centered("Disc Titles (#{VIDEO_COUNT}) [L1/R1]", 293, 69, 12, menu_tab == 1 ? Color::Black : sub_solid)
    end

    # Poster Thumbnail Card on Left (`x = 58..234, y = 100..336`)
    if poster_tex > 0
      Citrine.draw_rectangle(58, 100, 178, 102, Color::Black)
      Citrine.draw_texture_pro(poster_tex, 0, 0, poster_w, poster_h, 60, 102, 174, 98, 0.0_f32, 0.0_f32, 0.0_f32, Color::White, 0)
    end
    ui_font.draw_clipped(cur_vid.title, 58, 212, 178, 14, white_solid)
    ui_font.draw_clipped("Runtime: #{cur_vid.duration_label}", 58, 232, 178, 12, sub_solid)
    ui_font.draw_clipped("Audio: #{cur_vid.audio_label}", 58, 250, 178, 11, dim_solid)
    ui_font.draw_clipped("Subtitles: #{cur_vid.subtitles.size} track(s)", 58, 268, 178, 11, dim_solid)
    ui_font.draw_clipped("Keyframes: #{cur_vid.keyframe_count}", 58, 286, 178, 11, dim_solid)
    ui_font.draw_clipped("X: Select   O/▲: Close", 58, 324, 178, 11, acc_solid)

    # Right List (`x = 250..582, y = 100..338`)
    if menu_tab == 0
      active_ch = cur_vid.chapter_index_at(disp_ms)
      r_i = 0
      while r_i < 6
        ci = chap_scroll + r_i
        if ci < cur_vid.chapters.size
          ch = cur_vid.chapters[ci]
          ry_p = 100 + r_i * 39
          is_sel = (ci == chap_cursor)
          is_now = (ci == active_ch)

          if is_sel
            Citrine.draw_rectangle(250, ry_p, 332, 35, Color.new(36_u8, 46_u8, 66_u8, 255_u8))
            Citrine.draw_rectangle(250, ry_p, 3, 35, acc_solid)
          else
            Citrine.draw_rectangle(250, ry_p, 332, 35, Color.new(20_u8, 25_u8, 36_u8, 230_u8))
          end

          ui_font.draw(ch.num_label, 262, ry_p + 10, 13, is_now ? acc_solid : dim_solid)
          ui_font.draw_clipped(ch.title, 292, ry_p + 10, 212, 13, is_now ? acc_solid : white_solid)
          ui_font.draw_right(ch.time_label, 572, ry_p + 11, 12, is_sel ? white_solid : sub_solid)
        end
        r_i += 1
      end
    else
      r_i = 0
      while r_i < 5
        ti = title_scroll + r_i
        if ti < VIDEO_COUNT
          ve = videos[ti]
          ry_p = 100 + r_i * 46
          is_sel = (ti == title_cursor)
          is_now = (ti == active_vid_idx)

          if is_sel
            Citrine.draw_rectangle(250, ry_p, 332, 42, Color.new(36_u8, 46_u8, 66_u8, 255_u8))
            Citrine.draw_rectangle(250, ry_p, 3, 42, acc_solid)
          else
            Citrine.draw_rectangle(250, ry_p, 332, 42, Color.new(20_u8, 25_u8, 36_u8, 230_u8))
          end

          ui_font.draw_clipped(ve.title, 262, ry_p + 6, 240, 14, is_now ? acc_solid : white_solid)
          ui_font.draw_clipped(ve.tech_badge, 262, ry_p + 24, 240, 11, dim_solid)
          ui_font.draw_right(ve.duration_label, 572, ry_p + 13, 12, sub_solid)
        end
        r_i += 1
      end
    end
  end

  Citrine.end_drawing
end

sub_player.unload
Citrine.unload_texture(poster_tex) if poster_tex > 0
stream.close
Citrine.close_window
