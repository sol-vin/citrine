require "citrine"

# 01 Hello World - Citrine PS2
# Renders live frame counter, Emotion Engine / Graphics Synthesizer telemetry,
# interactive DualShock 2 accent cycling, and a blinking [LIVE] hardware status badge.

Citrine.init_window(640, 448, "01 Hello World - Citrine PS2")
Citrine.set_target_fps(60)

BG_DARK   = Color.new(10_u8, 14_u8, 24_u8, 255_u8)
CARD_FILL = Color.new(18_u8, 24_u8, 38_u8, 255_u8)
CARD_LINE = Color.new(54_u8, 78_u8, 126_u8, 255_u8)

current_frame_number = 0
theme_idx = 0

Citrine.main_loop do
  current_frame_number += 1
  pad = Citrine.player(0)

  if pad.button_pressed?(Button::Cross)
    theme_idx = (theme_idx + 1) % 4
  end

  accent = case theme_idx
           when 0 then Color::Cyan
           when 1 then Color::Yellow
           when 2 then Color::Green
           else        Color::Magenta
           end

  elapsed_sec = current_frame_number // 60
  is_blink_on = (current_frame_number % 60) < 30
  circle_col = is_blink_on ? Color::Red : Color::DarkGray

  Citrine.begin_drawing
  Citrine.clear_background(BG_DARK)

  # Top Hardware Banner
  Citrine.draw_rectangle(0, 0, 640, 44, Color::Blue)
  Citrine.draw_text("CITRINE PS2 SDK  -  01 HELLO WORLD", 24, 14, 16, Color::White)

  # [LIVE] Indicator with Blinking Circle (toggles every 30 frames)
  Citrine.draw_circle(522, 22, 5, circle_col)
  Citrine.draw_rectangle(536, 11, 80, 22, Color::DarkGray)
  Citrine.draw_text("[LIVE]", 548, 15, 14, is_blink_on ? Color::White : Color::LightGray)

  # Main Greeting Card
  Citrine.draw_rectangle(64, 92, 512, 232, CARD_FILL)
  Citrine.draw_rectangle_lines(64, 92, 512, 232, accent)
  Citrine.draw_text("HELLO WORLD FROM CRYSTAL ON PLAYSTATION 2!", 92, 120, 16, accent)
  Citrine.draw_text("Hello World \n Frame: #{current_frame_number}", 216, 166, 18, Color::White)
  Citrine.draw_text("UPTIME: #{elapsed_sec}s   |   TARGET: 60 FPS NTSC (640x448)", 128, 226, 10, Color::LightGray)

  # Animated Progress Pulse Bar
  pulse_w = ((current_frame_number % 120) * 448) // 120
  Citrine.draw_rectangle(96, 262, 448, 10, Color::DarkGray)
  Citrine.draw_rectangle(96, 262, pulse_w, 10, accent)
  Citrine.draw_text("EE R5900 @ 294.912 MHz  |  16 KB SPRAM  |  GS 4 MB eDRAM", 124, 290, 10, Color::Yellow)

  # Footer Controls
  Citrine.draw_rectangle(64, 356, 512, 44, CARD_FILL)
  Citrine.draw_rectangle_lines(64, 356, 512, 44, CARD_LINE)
  Citrine.draw_text("PRESS [CROSS] ON DUALSHOCK 2 TO CYCLE ACCENT PALETTE", 118, 373, 10, Color::White)

  Citrine.end_drawing
end

Citrine.close_window
