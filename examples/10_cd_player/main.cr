require "citrine"
require "citrine/draw2d"
require "citrine/audio"

# 10 CD Player: Night Tempo - Moonrise CD-DA Album Player
# Demonstrates multi-track optical ADPCM (.cas) streaming on PlayStation 2.
# All 13 tracks from "Moonrise" (Track 02..14 on mixed-mode disc).
#
# CONTROLS:
#   Cross       - Play / Pause (preserves playback position)
#   Circle      - Stop (resets playback position to 0:00)
#   Square      - Toggle Loop mode (ON/OFF)
#   Triangle    - Toggle High-Res Album Art Showcase View
#   Select      - Toggle Tracklist Queue Drawer
#   R2 (held)   - Fast Forward (4x scrub)
#   L2 (held)   - Rewind (4x scrub)
#   R1          - Jump forward 10 seconds (+10s)
#   L1          - Jump back 10 seconds (-10s)
#   DPAD Right  - Next Track
#   DPAD Left   - Previous Track
#   DPAD Up     - Volume +
#   DPAD Down   - Volume -

# Code-first Disc Asset Baking DSL
Citrine.bake_stream_album "album/", bitrate: 96.kbps
Citrine.bake_texture "album/cover.jpg", "cover.cbt", 512, 512, 8

# Compile-time loaded Album and Track domain model
album = Citrine.album
total_tracks = album.size
total_tracks = 1 if total_tracks <= 0
album_header = album.header
album_title_up = album.title.upcase

# Pre-cache static per-track UI strings once at startup to eliminate redundant per-frame heap churn
track_titles = album.track_titles
track_opt_strs = album.optical_tracks
track_dur_strs = album.track_dur_strings
track_dur_secs = [] of Int32
album.each do |tr|
  d_s = tr.duration.to_i
  d_s = 1 if d_s <= 0
  track_dur_secs << d_s
end

Citrine.init_window(640, 448, "#{album.artist} - #{album.title} (Citrine PS2 Stream Player)")
Citrine.set_target_fps(60)

# Load album cover texture (512x512 High-Res GS CLUT8) and query actual dimensions
cover_tex = Citrine.load_texture("cover.cbt")
cover_w = Citrine.texture_query(cover_tex, 1)
cover_h = Citrine.texture_query(cover_tex, 2)
cover_w = 512 if cover_w <= 0
cover_h = 512 if cover_h <= 0

# Pre-allocated color palette
BG_DARK        = Color.new(12_u8, 14_u8, 22_u8, 255_u8)
CARD_FILL      = Color.new(20_u8, 24_u8, 36_u8, 255_u8)
FOOTER_FILL    = Color.new(16_u8, 20_u8, 30_u8, 255_u8)
DISC_RING_DARK = Color.new(24_u8, 28_u8, 48_u8, 255_u8)
VINYL_OUTER    = Color.new(20_u8, 20_u8, 26_u8, 255_u8)
VINYL_GROOVE   = Color.new(35_u8, 35_u8, 45_u8, 255_u8)
QUEUE_ROW_HI   = Color.new(32_u8, 46_u8, 76_u8, 255_u8)

track_idx = 0
transport_state = 0 # 0=PLAYING, 1=PAUSED, 2=STOPPED
scrub_mode = 0      # 0=NONE, 1=FAST FORWARD, 2=REWIND
is_looping = false
art_showcase = false
show_tracklist = false
elapsed_frames = 0
elapsed_sec = 0
master_vol = 240
frame_pulse = 0

# Start playing Track 0 (Stream Track 0) and set initial volume
Citrine::Audio.set_volume(master_vol)
album.play(track_idx)

Citrine.main_loop do
  pad = Citrine.player(0)
  frame_pulse = (frame_pulse + 1) % 60
  dur = track_dur_secs[track_idx]

  # 1. Transport: Play / Pause (Cross)
  if pad.button_pressed?(Button::Cross)
    if transport_state == 0
      transport_state = 1 # PAUSED
      Citrine::Audio.pause_stream
    elsif transport_state == 1
      transport_state = 0 # PLAYING
      Citrine::Audio.resume_stream
    else
      transport_state = 0 # PLAYING from STOPPED
      elapsed_frames = 0
      elapsed_sec = 0
      album.play(track_idx)
    end
  end

  # 2. Transport: Stop (Circle)
  if pad.button_pressed?(Button::Circle)
    transport_state = 2 # STOPPED
    scrub_mode = 0
    elapsed_frames = 0
    elapsed_sec = 0
    Citrine::Audio.stop_stream
  end

  # 3. Transport: Toggle Loop (Square)
  if pad.button_pressed?(Button::Square)
    is_looping = !is_looping
  end

  # 4. Views: High-Res Album Art Showcase (Triangle) / Tracklist Drawer (Select)
  if pad.button_pressed?(Button::Triangle)
    art_showcase = !art_showcase
  end
  if pad.button_pressed?(Button::Select)
    show_tracklist = !show_tracklist
  end

  # 5. Track Selection: Next (DPAD Right) / Previous (DPAD Left)
  if pad.button_pressed?(Button::Right)
    track_idx = (track_idx + 1) % total_tracks
    dur = track_dur_secs[track_idx]
    elapsed_frames = 0
    elapsed_sec = 0
    scrub_mode = 0
    if transport_state == 0
      album.play(track_idx)
    else
      transport_state = 2
      Citrine::Audio.stop_stream
    end
  elsif pad.button_pressed?(Button::Left)
    track_idx = (track_idx + total_tracks - 1) % total_tracks
    dur = track_dur_secs[track_idx]
    elapsed_frames = 0
    elapsed_sec = 0
    scrub_mode = 0
    if transport_state == 0
      album.play(track_idx)
    else
      transport_state = 2
      Citrine::Audio.stop_stream
    end
  end

  # 6. Seeking: Fast Forward (R2 held) / Rewind (L2 held)
  was_scrubbing = scrub_mode != 0
  if pad.button_down?(Button::R2) && transport_state != 2
    elapsed_frames += 4
    max_frames = dur * 60
    if elapsed_frames > max_frames
      elapsed_frames = max_frames
    end
    elapsed_sec = elapsed_frames // 60
    scrub_mode = 1
  elsif pad.button_down?(Button::L2) && transport_state != 2
    elapsed_frames -= 4
    if elapsed_frames < 0
      elapsed_frames = 0
    end
    elapsed_sec = elapsed_frames // 60
    scrub_mode = 2
  else
    scrub_mode = 0
    if was_scrubbing && transport_state != 2
      Citrine::Audio.seek_music(elapsed_sec)
    end
  end

  # 7. Jump: +10s (R1) / -10s (L1)
  if pad.button_pressed?(Button::R1) && transport_state != 2
    elapsed_frames += 600
    max_frames = dur * 60
    if elapsed_frames > max_frames
      elapsed_frames = max_frames
    end
    elapsed_sec = elapsed_frames // 60
    Citrine::Audio.seek_music(elapsed_sec)
  elsif pad.button_pressed?(Button::L1) && transport_state != 2
    elapsed_frames -= 600
    if elapsed_frames < 0
      elapsed_frames = 0
    end
    elapsed_sec = elapsed_frames // 60
    Citrine::Audio.seek_music(elapsed_sec)
  end

  # 8. Volume: Up (DPAD Up) / Down (DPAD Down)
  if pad.button_pressed?(Button::Up)
    master_vol += 16
    master_vol = 255 if master_vol > 255
    Citrine::Audio.set_volume(master_vol)
  elsif pad.button_pressed?(Button::Down)
    master_vol -= 16
    master_vol = 0 if master_vol < 0
    Citrine::Audio.set_volume(master_vol)
  end

  # 9. Advance playback timer at 60 FPS
  is_playing = (transport_state == 0)
  if is_playing && scrub_mode == 0
    elapsed_frames += 1
    elapsed_sec = elapsed_frames // 60
    if elapsed_sec >= dur
      if is_looping
        elapsed_frames = 0
        elapsed_sec = 0
        album.play(track_idx)
      elsif track_idx + 1 < total_tracks
        track_idx += 1
        dur = track_dur_secs[track_idx]
        elapsed_frames = 0
        elapsed_sec = 0
        album.play(track_idx)
      else
        transport_state = 2 # STOPPED at end of album
        is_playing = false
        elapsed_sec = dur
        elapsed_frames = dur * 60
        Citrine::Audio.stop_stream
      end
    end
  end

  # Current Track Metadata Descriptors
  track_title = track_titles[track_idx]
  opt_str = track_opt_strs[track_idx]
  dur_str = track_dur_strs[track_idx]

  status_mode = if scrub_mode == 1
                  3
                elsif scrub_mode == 2
                  4
                else
                  transport_state
                end

  status_str = case status_mode
               when 0 then "PLAYING"
               when 1 then "PAUSED"
               when 2 then "STOPPED"
               when 3 then "FAST FORWARD >>"
               when 4 then "REWIND <<"
               else        "STANDBY"
               end

  status_col = case status_mode
               when 0 then Color::Green
               when 1 then Color::Yellow
               when 2 then Color::Red
               when 3 then Color::Cyan
               when 4 then Color::Orange
               else        Color::White
               end

  el_min = elapsed_sec // 60
  el_sec = elapsed_sec % 60
  time_sec_str = el_sec < 10 ? "0#{el_sec}" : "#{el_sec}"
  time_min_str = el_min < 10 ? "0#{el_min}" : "#{el_min}"
  time_str = "TIME: #{time_min_str}:#{time_sec_str} / #{dur_str}"

  scrub_w = (dur > 0) ? ((elapsed_sec * 576) // dur) : 0
  scrub_w = 0 if scrub_w < 0
  scrub_w = 576 if scrub_w > 576

  Citrine.begin_drawing
  Citrine.clear_background(BG_DARK)

  if art_showcase
    # =========================================================================
    # High-Resolution Album Art Showcase Mode (Draw2D Pipeline)
    # =========================================================================
    Citrine.draw_rectangle(0, 0, 640, 36, Color::Blue)
    Citrine.draw_text("ALBUM ART SHOWCASE: #{album_title_up}", 32, 10, 16, Color::White)

    # Dynamic Spinning Vinyl Record peeking out from behind album sleeve
    vinyl_shift = is_playing ? ((frame_pulse < 30) ? 2 : 0) : 0
    vinyl_x = 240 + vinyl_shift
    vinyl_y = 174
    Citrine.draw_circle(vinyl_x, vinyl_y, 95, VINYL_OUTER)
    Citrine.draw_circle(vinyl_x, vinyl_y, 88, VINYL_GROOVE)
    Citrine.draw_circle(vinyl_x, vinyl_y, 65, VINYL_OUTER)
    Citrine.draw_circle(vinyl_x, vinyl_y, 35, Color::Yellow)
    Citrine.draw_circle(vinyl_x, vinyl_y, 8, BG_DARK)

    # High-Resolution 512x512 Cover Art (232x232 centered inside 240x240 sleeve card)
    Citrine.draw_rectangle(32, 54, 240, 240, Color::DarkGray)
    Citrine.draw_rectangle(34, 56, 236, 236, Color::Black)
    Citrine.draw_texture_pro(cover_tex, 0, 0, cover_w, cover_h, 36, 58, 232, 232, 0.0_f32, 0, 0, Color::White)

    # Showcase Metadata Panel
    Citrine.draw_rectangle(344, 54, 264, 240, Color::DarkGray)
    Citrine.draw_rectangle(346, 56, 260, 236, CARD_FILL)
    Citrine.draw_text(album_header, 356, 66, 10, Color::Yellow)
    Citrine.draw_text(track_title, 356, 86, 10, Color::White)
    Citrine.draw_text(opt_str, 356, 106, 10, Color::LightGray)
    Citrine.draw_text("STATUS: #{status_str}  #{is_looping ? "[LOOP: ON]" : "[LOOP: OFF]"}", 356, 126, 10, status_col)
    Citrine.draw_text(time_str, 356, 146, 12, Color::Cyan)
    Citrine.draw_text("TEXTURE: 512x512 High-Res PSMT8 CLUT8", 356, 172, 10, Color::Green)
    Citrine.draw_text("PIPELINE: Draw2D Hardware Accelerated", 356, 192, 10, Color::LightGray)
    Citrine.draw_text("DISC: Red Book Multi-Track Mixed Mode", 356, 212, 10, Color::LightGray)
    Citrine.draw_text("PRESS TRIANGLE TO RETURN TO PLAYER", 356, 236, 10, Color::Yellow)

    # Scrubber Bar in showcase
    Citrine.draw_rectangle(32, 308, 576, 8, Color::DarkGray)
    Citrine.draw_rectangle(32, 308, scrub_w, 8, Color::Cyan)

    # Footer
    Citrine.draw_rectangle(32, 328, 576, 96, Color::DarkGray)
    Citrine.draw_rectangle(34, 330, 572, 92, FOOTER_FILL)
    Citrine.draw_text("TRIANGLE: Return to Player Controls   CROSS: Play/Pause   CIRCLE: Stop", 46, 342, 10, Color::Yellow)
    Citrine.draw_text("DPAD LEFT/RIGHT: Prev/Next Track   DPAD UP/DOWN: Master Volume +/-", 46, 364, 10, Color::Cyan)
    Citrine.draw_text("L1/R1: +/- 10s Skip   L2/R2 (Hold): 4x Rewind / Fast Forward", 46, 386, 10, Color::LightGray)
    Citrine.draw_text("SQUARE: Toggle Loop Mode   (13 High-Fidelity Audio Tracks)", 46, 408, 10, Color::LightGray)
  else
    # =========================================================================
    # Standard Player View (with Crisp High-Res Downsampling via Draw2D)
    # =========================================================================
    Citrine.draw_rectangle(0, 0, 640, 36, Color::Blue)
    Citrine.draw_text("CITRINE PS2: OPTICAL AUDIO STREAM PLAYER", 32, 10, 16, Color::White)

    # Dynamic CD Optical Indicator
    Citrine.draw_circle(590, 18, 10, DISC_RING_DARK)
    Citrine.draw_circle(590, 18, 4, is_playing ? Color::Green : Color::Yellow)
    Citrine.draw_line(578, 18, 602, 18, Color::Cyan)
    Citrine.draw_line(590, 6, 590, 30, Color::Cyan)

    # Album Cover Card (High-Res 512x512 downsampled to 138x138 inside 146x146 card)
    Citrine.draw_rectangle(32, 48, 146, 146, Color::DarkGray)
    Citrine.draw_rectangle(34, 50, 142, 142, Color::Black)
    Citrine.draw_texture_pro(cover_tex, 0, 0, cover_w, cover_h, 36, 52, 138, 138, 0.0_f32, 0, 0, Color::White)

    # Track Info Card
    Citrine.draw_rectangle(188, 48, 420, 146, Color::DarkGray)
    Citrine.draw_rectangle(190, 50, 416, 142, CARD_FILL)

    Citrine.draw_text(album_header, 204, 58, 10, Color::Yellow)
    Citrine.draw_text(track_title, 204, 78, 10, Color::White)
    Citrine.draw_text(opt_str, 204, 98, 10, Color::LightGray)
    Citrine.draw_text("STATUS: #{status_str}  #{is_looping ? "[LOOP: ON]" : "[LOOP: OFF]"}", 204, 118, 10, status_col)
    Citrine.draw_text(time_str, 204, 138, 12, Color::Cyan)
    next_idx = (track_idx + 1) % total_tracks
    Citrine.draw_text("UP NEXT: #{track_titles[next_idx]}", 204, 166, 10, Color::Green)

    # Timeline Scrubber Bar
    Citrine.draw_rectangle(32, 204, 576, 10, Color::DarkGray)
    Citrine.draw_rectangle(32, 204, scrub_w, 10, Color::Cyan)
    Citrine.draw_rectangle(32 + scrub_w - 3, 200, 6, 18, Color::White)

    # Volume Bar Meter
    Citrine.draw_text("VOL:", 32, 226, 10, Color::LightGray)
    Citrine.draw_rectangle(68, 227, 130, 8, Color::DarkGray)
    vol_w = (master_vol * 130) // 255
    Citrine.draw_rectangle(68, 227, vol_w, 8, Color::Yellow)
    Citrine.draw_text("#{master_vol * 100 // 255}%", 206, 226, 10, Color::Yellow)
    Citrine.draw_text("TRACK #{track_idx + 1} OF #{total_tracks}", 490, 226, 10, Color::Green)

    if show_tracklist
      # Interactive 5-Row Rolling Tracklist Queue Drawer
      Citrine.draw_rectangle(32, 244, 576, 104, Color::DarkGray)
      Citrine.draw_rectangle(34, 246, 572, 100, FOOTER_FILL)
      row_i = -2
      while row_i <= 2
        q_idx = (track_idx + row_i + total_tracks) % total_tracks
        ry = 250 + (row_i + 2) * 19
        if row_i == 0
          Citrine.draw_rectangle(38, ry - 2, 564, 18, QUEUE_ROW_HI)
          Citrine.draw_text("> #{track_titles[q_idx]}", 46, ry, 10, Color::Cyan)
          Citrine.draw_text(track_dur_strs[q_idx], 554, ry, 10, Color::Yellow)
        else
          Citrine.draw_text("  #{track_titles[q_idx]}", 46, ry, 10, Color::LightGray)
          Citrine.draw_text(track_dur_strs[q_idx], 554, ry, 10, Color::Gray)
        end
        row_i += 1
      end
    else
      # Spectrum Equalizer (Visual profile per track - 16 retro spectrum bars)
      eq_x = 34
      eq_active = is_playing || scrub_mode != 0
      while eq_x < 600
        bar_idx = (eq_x - 34) // 36
        eq_h = eq_active ? (10 + ((bar_idx * 13 + track_idx * 17 + frame_pulse) % 65)) : 6
        eq_col = eq_active ? Color::Green : Color::DarkGray
        Citrine.draw_rectangle(eq_x, 345 - eq_h, 26, eq_h, eq_col)
        eq_x += 36
      end
    end

    # Footer Controls & Status Card
    Citrine.draw_rectangle(32, 356, 576, 76, Color::DarkGray)
    Citrine.draw_rectangle(34, 358, 572, 72, FOOTER_FILL)
    Citrine.draw_text("CROSS: Play/Pause  CIRCLE: Stop  SQUARE: Loop  TRIANGLE: Art  SELECT: Queue", 42, 368, 10, Color::Yellow)
    Citrine.draw_text("DPAD LEFT/RIGHT: Prev/Next Track   DPAD UP/DOWN: Master Volume +/-", 46, 388, 10, Color::Cyan)
    Citrine.draw_text("L1/R1: +/- 10s   L2/R2 (Hold): Rewind/Fast Forward   (13 Optical CAS Tracks)", 46, 408, 10, Color::LightGray)
  end

  Citrine.end_drawing
end

Citrine.close_window
