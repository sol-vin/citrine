# ==============================================================================
# Advanced 07 — Immediate-Mode Console UI (`examples/advanced/07_immediate_mode_console_ui`)
# ==============================================================================
# Demonstrates `require "citrine/ui"`: `panel`, `button`, `slider_float`, `slider_int`,
# `checkbox`, and `progress_bar` driven by DualShock 2 D-Pad focus navigation.

require "citrine"
require "citrine/ui"

SCREEN_WIDTH         =       640
SCREEN_HEIGHT        =       448
TARGET_FPS           =        60
HEADER_HEIGHT        =        36
WIDGET_COUNT         =         6
DEFAULT_VOLUME       =  0.80_f32
DEFAULT_DIFFICULTY   =         3
MIN_DIFFICULTY       =         1
MAX_DIFFICULTY       =         5
INITIAL_MANA_PCT     =  65.0_f32
RESET_MANA_PCT       =  12.0_f32
MAX_MANA_PCT         = 100.0_f32
MANA_REGEN_PER_TIER  =  0.15_f32
CONFIRM_RUMBLE_POWER =    180_u8
PREVIEW_WIDE_WIDTH   =       160
PREVIEW_STD_WIDTH    =       120
PREVIEW_HEIGHT       =        90
PREVIEW_CENTER_X     =       506
PREVIEW_TOP_Y        =       256

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "Immediate-Mode Console UI - Citrine PS2")
Citrine.set_target_fps(TARGET_FPS)

BG_COLOR     = Color.new(16_u8, 20_u8, 30_u8, 255_u8)
HEADER_COLOR = Color.new(28_u8, 38_u8, 60_u8, 255_u8)
FOOTER_BG    = Color.new(22_u8, 28_u8, 42_u8, 240_u8)
STATUS_GOLD  = Color::Gold
STATUS_MUTED = Color.new(170_u8, 184_u8, 210_u8, 255_u8)

sound_vol = DEFAULT_VOLUME
rumble_enabled = true
widescreen_enabled = false
difficulty = DEFAULT_DIFFICULTY
mana = INITIAL_MANA_PCT
dialog_status = "Status: READY"

Citrine::UI.focus_id = 0

Citrine.main_loop do
  pad = Citrine.player(0)

  # Navigate across the 6 focusable widgets via Citrine::UI
  if pad.button_pressed?(Button::Down)
    Citrine::UI.navigate_next(WIDGET_COUNT)
  elsif pad.button_pressed?(Button::Up)
    Citrine::UI.navigate_prev(WIDGET_COUNT)
  end

  # Live mana reserve cycles dynamically at a rate scaled by Difficulty Tier
  mana += MANA_REGEN_PER_TIER * difficulty.to_f32
  mana = RESET_MANA_PCT if mana > MAX_MANA_PCT

  Citrine.begin_drawing
  Citrine.clear_background(BG_COLOR)

  # Top Banner
  Citrine.draw_rectangle(0, 0, SCREEN_WIDTH, HEADER_HEIGHT, HEADER_COLOR)
  Citrine.draw_text("CITRINE PS2: IMMEDIATE-MODE GUI & FOCUS ENGINE", 24, 10, 16, Color::White)

  # Left Panel: Interactive Configuration Controls
  Citrine::UI.scope do |ui|
    ui.panel(24, 52, 356, 330, "SYSTEM CONFIGURATION")

    ui.label("Audio & DualShock Settings:", 42, 86, 10)
    sound_vol = ui.slider_float("Master Volume", sound_vol, 0.0_f32, 1.0_f32, 42, 102, 220)
    rumble_enabled = ui.checkbox("DualShock 2 Vibration", rumble_enabled, 42, 138)
    widescreen_enabled = ui.checkbox("16:9 Anamorphic Aspect", widescreen_enabled, 42, 166)

    ui.label("Gameplay Parameters:", 42, 200, 10)
    difficulty = ui.slider_int("Difficulty Tier", difficulty, MIN_DIFFICULTY, MAX_DIFFICULTY, 42, 216, 220)

    ui.label("Live Mana Regen Preview:", 42, 256, 10)
    ui.progress_bar(mana, MAX_MANA_PCT, 42, 274, 312, 16)

    if ui.button("Apply & Save", 42, 316, 148, 30)
      dialog_status = "Saved: Vol=#{(sound_vol * 100.0_f32).round.to_i}% Tier=#{difficulty}"
      if rumble_enabled
        Citrine.set_rumble(0, CONFIRM_RUMBLE_POWER, 0_u8)
      end
    else
      Citrine.set_rumble(0, 0_u8, 0_u8)
    end

    if ui.button("Reset Defaults", 206, 316, 148, 30)
      sound_vol = DEFAULT_VOLUME
      rumble_enabled = true
      widescreen_enabled = false
      difficulty = DEFAULT_DIFFICULTY
      dialog_status = "Restored Factory Defaults"
    end
  end

  # Right Panel: Live Preview & Active Profile Summary
  Citrine::UI.panel(396, 52, 220, 330, "LIVE TELEMETRY")
  Citrine.draw_text("FOCUSED WIDGET: ##{Citrine::UI.focus_id + 1} / #{WIDGET_COUNT}", 412, 92, 10, Color::Cyan)
  Citrine.draw_text("VOLUME: #{(sound_vol * 100.0_f32).round.to_i}%", 412, 120, 10, Color::White)
  Citrine.draw_text("RUMBLE: #{rumble_enabled ? "ENABLED" : "OFF"}", 412, 144, 10, rumble_enabled ? Color::Green : Color::Gray)
  Citrine.draw_text("ASPECT: #{widescreen_enabled ? "16:9 WIDE" : "4:3 NTSC"}", 412, 168, 10, Color::Yellow)
  Citrine.draw_text("DIFFICULTY: TIER #{difficulty}", 412, 192, 10, Color::Orange)
  Citrine.draw_text("MANA RESERVE: #{mana.to_i}%", 412, 216, 10, Color::Green)

  # Visual Aspect Ratio Preview Box inside Telemetry Card
  prev_w = widescreen_enabled ? PREVIEW_WIDE_WIDTH : PREVIEW_STD_WIDTH
  prev_x = PREVIEW_CENTER_X - (prev_w // 2)
  Citrine.draw_rectangle(prev_x, PREVIEW_TOP_Y, prev_w, PREVIEW_HEIGHT, Color::Black)
  Citrine.draw_rectangle_lines(prev_x, PREVIEW_TOP_Y, prev_w, PREVIEW_HEIGHT, Color::Cyan)
  Citrine.draw_circle(PREVIEW_CENTER_X, PREVIEW_TOP_Y + (PREVIEW_HEIGHT // 2), 10 + difficulty * 3, Color::Cyan)

  # Footer Status Banner
  Citrine.draw_rectangle(24, 394, 592, 38, FOOTER_BG)
  Citrine.draw_text(dialog_status, 36, 402, 10, STATUS_GOLD)
  Citrine.draw_text("UP/DOWN: Focus   |   LEFT/RIGHT: Adjust Slider   |   CROSS: Activate", 36, 418, 10, STATUS_MUTED)

  Citrine.end_drawing
end

Citrine.close_window
