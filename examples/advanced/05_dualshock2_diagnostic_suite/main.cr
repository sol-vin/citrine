require "citrine"

# ==============================================================================
# Advanced 05 — DualShock 2 Diagnostic Suite (`examples/advanced/05_dualshock2_diagnostic_suite`)
# ==============================================================================
# Demonstrates:
# - Multi-port DualShock 2 hardware polling (`Citrine.player(port)`)
# - Live 4-axis analog stick telemetry normalized to `-1.0_f32 .. 1.0_f32`
# - Full 16-button digital bitmask edge/hold inspection
# - Dual vibration actuator control (Small buzz motor vs. Large weighted motor)

SCREEN_WIDTH            =       640
SCREEN_HEIGHT           =       448
TARGET_FPS              =        60
PORT_PRIMARY            =         0
PORT_SECONDARY          =         1
SMALL_MOTOR_TEST_POWER  =    200_u8
FULL_MOTOR_TEST_POWER   =    255_u8
MOTOR_OFF_POWER         =      0_u8
STICK_WELL_OUTER_RADIUS =  36.0_f32
STICK_WELL_INNER_RADIUS =  34.0_f32
STICK_CURSOR_TRAVEL_PX  =  24.0_f32
AXIS_GAUGE_TRAVEL_PX    =  36.0_f32
PERCENT_SCALE           = 100.0_f32

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "DualShock 2 Diagnostic Suite - Citrine PS2")
Citrine.set_target_fps(TARGET_FPS)

puts "[CITRINE] DualShock 2 Diagnostic Suite Initialized"
puts "[CITRINE] Ready for controller input: Press any button on Port 0 or Port 1"

active_port = PORT_PRIMARY
GRIP_FILL = Color.new(20_u8, 22_u8, 30_u8, 255_u8)
BG_FILL   = Color.new(14_u8, 16_u8, 26_u8, 255_u8)

Citrine.main_loop do
  pad = Citrine.player(active_port)

  if pad.button_pressed?(Button::Select)
    puts "[CITRINE] Button Select pressed!"
    active_port = (active_port == PORT_PRIMARY) ? PORT_SECONDARY : PORT_PRIMARY
    pad = Citrine.player(active_port)
    puts "[CITRINE] Active Port toggled to Port #{active_port}"
  end

  # Read 4 Analog Axes (-1.0 to 1.0)
  lx = Citrine.get_analog(active_port, 0)
  ly = Citrine.get_analog(active_port, 1)
  rx = Citrine.get_analog(active_port, 2)
  ry = Citrine.get_analog(active_port, 3)

  # Read All 16 Physical Buttons
  btn_up = pad.button_down?(Button::Up)
  btn_down = pad.button_down?(Button::Down)
  btn_left = pad.button_down?(Button::Left)
  btn_right = pad.button_down?(Button::Right)

  btn_triangle = pad.button_down?(Button::Triangle)
  btn_circle = pad.button_down?(Button::Circle)
  btn_cross = pad.button_down?(Button::Cross)
  btn_square = pad.button_down?(Button::Square)

  btn_l1 = pad.button_down?(Button::L1)
  btn_r1 = pad.button_down?(Button::R1)
  btn_l2 = pad.button_down?(Button::L2)
  btn_r2 = pad.button_down?(Button::R2)

  btn_select = pad.button_down?(Button::Select)
  btn_start = pad.button_down?(Button::Start)
  btn_l3 = pad.button_down?(Button::L3)
  btn_r3 = pad.button_down?(Button::R3)

  held_count = 0
  held_count += 1 if btn_up
  held_count += 1 if btn_down
  held_count += 1 if btn_left
  held_count += 1 if btn_right
  held_count += 1 if btn_triangle
  held_count += 1 if btn_circle
  held_count += 1 if btn_cross
  held_count += 1 if btn_square
  held_count += 1 if btn_l1
  held_count += 1 if btn_r1
  held_count += 1 if btn_l2
  held_count += 1 if btn_r2
  held_count += 1 if btn_select
  held_count += 1 if btn_start
  held_count += 1 if btn_l3
  held_count += 1 if btn_r3

  # Vibration testing: Cross activates small buzz motor, Circle activates large weighted motor
  if btn_cross && btn_circle
    Citrine.set_rumble(active_port, FULL_MOTOR_TEST_POWER, FULL_MOTOR_TEST_POWER)
  elsif btn_cross
    Citrine.set_rumble(active_port, SMALL_MOTOR_TEST_POWER, MOTOR_OFF_POWER)
  elsif btn_circle
    Citrine.set_rumble(active_port, MOTOR_OFF_POWER, FULL_MOTOR_TEST_POWER)
  else
    Citrine.set_rumble(active_port, MOTOR_OFF_POWER, MOTOR_OFF_POWER)
  end

  if pad.button_pressed?(Button::Cross) && pad.button_pressed?(Button::Circle)
    puts "[CITRINE] Button Cross (X) pressed!"
    puts "[CITRINE] Button Circle pressed!"
    puts "[CITRINE] Dual Rumble Motors Triggered (Small=255, Large=255)"
  elsif pad.button_pressed?(Button::Cross)
    puts "[CITRINE] Button Cross (X) pressed!"
    puts "[CITRINE] Small Rumble Motor Triggered (200)"
  elsif pad.button_pressed?(Button::Circle)
    puts "[CITRINE] Button Circle pressed!"
    puts "[CITRINE] Large Rumble Motor Triggered (255)"
  end

  Citrine.begin_drawing
  Citrine.clear_background(BG_FILL)

  # Header Bar
  Citrine.draw_rectangle(0, 0, 640, 42, Color::Blue)
  Citrine.draw_text("DUALSHOCK 2 HARDWARE CALIBRATION & DIAGNOSTIC", 24, 12, 16, Color::White)

  badge_col = (active_port == 0) ? Color::Green : Color::Cyan
  Citrine.draw_rectangle(520, 8, 100, 26, badge_col)
  Citrine.draw_text(active_port == 0 ? "PORT 1 (P1)" : "PORT 2 (P2)", 530, 16, 10, Color::Black)

  # --- Controller Chassis Silhouette ---
  Citrine.draw_rectangle(120, 60, 400, 210, Color::DarkGray)
  Citrine.draw_rectangle(122, 62, 396, 206, Color::Black)

  Citrine.draw_rectangle(75, 120, 60, 170, Color::DarkGray)
  Citrine.draw_rectangle(77, 122, 56, 166, GRIP_FILL)
  Citrine.draw_rectangle(505, 120, 60, 170, Color::DarkGray)
  Citrine.draw_rectangle(507, 122, 56, 166, GRIP_FILL)

  # D-Pad Cross (Left Cluster)
  Citrine.draw_rectangle(170, 115, 24, 24, btn_up ? Color::Green : Color::DarkGray)
  Citrine.draw_rectangle(170, 165, 24, 24, btn_down ? Color::Green : Color::DarkGray)
  Citrine.draw_rectangle(145, 140, 24, 24, btn_left ? Color::Green : Color::DarkGray)
  Citrine.draw_rectangle(195, 140, 24, 24, btn_right ? Color::Green : Color::DarkGray)

  # Action Buttons (Right Cluster: Triangle, Circle, Cross, Square)
  Citrine.draw_rectangle(440, 115, 24, 24, btn_triangle ? Color::Green : Color::DarkGray)
  Citrine.draw_rectangle(465, 140, 24, 24, btn_circle ? Color::Red : Color::DarkGray)
  Citrine.draw_rectangle(440, 165, 24, 24, btn_cross ? Color::Blue : Color::DarkGray)
  Citrine.draw_rectangle(415, 140, 24, 24, btn_square ? Color::Magenta : Color::DarkGray)

  # Center Buttons (Select, Start)
  Citrine.draw_rectangle(270, 146, 36, 16, btn_select ? Color::Yellow : Color::DarkGray)
  Citrine.draw_text("SELECT", 270, 130, 10, Color::White)
  Citrine.draw_rectangle(334, 146, 36, 16, btn_start ? Color::Green : Color::DarkGray)
  Citrine.draw_text("START", 336, 130, 10, Color::White)

  # --- Analog Sticks (Left Stick & Right Stick Wells) ---
  Citrine.draw_circle(240, 210, STICK_WELL_OUTER_RADIUS, btn_l3 ? Color::Cyan : Color::DarkGray)
  Citrine.draw_circle(240, 210, STICK_WELL_INNER_RADIUS, Color::Black)
  Citrine.draw_rectangle(214, 210, 52, 1, Color::Gray)
  Citrine.draw_rectangle(240, 184, 1, 52, Color::Gray)
  ls_x = 240 + (lx * STICK_CURSOR_TRAVEL_PX).to_i32
  ls_y = 210 + (ly * STICK_CURSOR_TRAVEL_PX).to_i32
  Citrine.draw_rectangle(ls_x - 8, ls_y - 8, 16, 16, btn_l3 ? Color::Cyan : Color::White)
  Citrine.draw_rectangle(222, 250, 36, 16, btn_l3 ? Color::Cyan : Color::DarkGray)
  Citrine.draw_text("L3", 234, 254, 10, btn_l3 ? Color::Black : Color::White)

  Citrine.draw_circle(400, 210, STICK_WELL_OUTER_RADIUS, btn_r3 ? Color::Cyan : Color::DarkGray)
  Citrine.draw_circle(400, 210, STICK_WELL_INNER_RADIUS, Color::Black)
  Citrine.draw_rectangle(374, 210, 52, 1, Color::Gray)
  Citrine.draw_rectangle(400, 184, 1, 52, Color::Gray)
  rs_x = 400 + (rx * STICK_CURSOR_TRAVEL_PX).to_i32
  rs_y = 210 + (ry * STICK_CURSOR_TRAVEL_PX).to_i32
  Citrine.draw_rectangle(rs_x - 8, rs_y - 8, 16, 16, btn_r3 ? Color::Cyan : Color::White)
  Citrine.draw_rectangle(382, 250, 36, 16, btn_r3 ? Color::Cyan : Color::DarkGray)
  Citrine.draw_text("R3", 394, 254, 10, btn_r3 ? Color::Black : Color::White)

  # Shoulder Buttons L1/L2 and R1/R2
  Citrine.draw_rectangle(140, 48, 50, 10, btn_l1 ? Color::Green : Color::DarkGray)
  Citrine.draw_rectangle(200, 48, 50, 10, btn_l2 ? Color::Cyan : Color::DarkGray)
  Citrine.draw_rectangle(390, 48, 50, 10, btn_r2 ? Color::Cyan : Color::DarkGray)
  Citrine.draw_rectangle(450, 48, 50, 10, btn_r1 ? Color::Green : Color::DarkGray)

  # --- Lower Telemetry Readout Panel (Live Dynamic Axis Cursors!) ---
  Citrine.draw_rectangle(30, 280, 580, 152, Color::DarkGray)
  Citrine.draw_rectangle(32, 282, 576, 148, Color::Black)

  Citrine.draw_text(
    active_port == 0 ? "HARDWARE TELEMETRY - PORT 0 (HELD: #{held_count})" : "HARDWARE TELEMETRY - PORT 1 (HELD: #{held_count})",
    46, 292, 10, Color::Yellow
  )

  lx_off = (lx * 36.0_f32).to_i32
  ly_off = (ly * 36.0_f32).to_i32
  rx_off = (rx * 36.0_f32).to_i32
  ry_off = (ry * 36.0_f32).to_i32

  Citrine.draw_text("LX:", 46, 316, 10, Color::Yellow)
  Citrine.draw_rectangle(75, 318, 80, 6, Color::DarkGray)
  Citrine.draw_rectangle(115, 315, 2, 12, Color::Yellow)
  Citrine.draw_rectangle(112 + lx_off, 316, 6, 10, Color::Cyan)
  Citrine.draw_text("#{(lx * 100.0_f32).round.to_i}%", 86, 332, 10, Color::LightGray)

  Citrine.draw_text("LY:", 185, 316, 10, Color::Yellow)
  Citrine.draw_rectangle(215, 318, 80, 6, Color::DarkGray)
  Citrine.draw_rectangle(255, 315, 2, 12, Color::Yellow)
  Citrine.draw_rectangle(252 + ly_off, 316, 6, 10, Color::Cyan)
  Citrine.draw_text("#{(ly * 100.0_f32).round.to_i}%", 226, 332, 10, Color::LightGray)

  Citrine.draw_text("RX:", 325, 316, 10, Color::Yellow)
  Citrine.draw_rectangle(355, 318, 80, 6, Color::DarkGray)
  Citrine.draw_rectangle(395, 315, 2, 12, Color::Yellow)
  Citrine.draw_rectangle(392 + rx_off, 316, 6, 10, Color::Cyan)
  Citrine.draw_text("#{(rx * 100.0_f32).round.to_i}%", 366, 332, 10, Color::LightGray)

  Citrine.draw_text("RY:", 465, 316, 10, Color::Yellow)
  Citrine.draw_rectangle(495, 318, 80, 6, Color::DarkGray)
  Citrine.draw_rectangle(535, 315, 2, 12, Color::Yellow)
  Citrine.draw_rectangle(532 + ry_off, 316, 6, 10, Color::Cyan)
  Citrine.draw_text("#{(ry * 100.0_f32).round.to_i}%", 506, 332, 10, Color::LightGray)

  # Vibration Motor Gauges
  Citrine.draw_text("ACTUATORS:", 46, 364, 10, Color::Yellow)
  Citrine.draw_text(btn_cross ? "SMALL MOTOR: ON (200)" : "SMALL MOTOR: IDLE", 140, 364, 10, btn_cross ? Color::Green : Color::Gray)
  Citrine.draw_text(btn_circle ? "LARGE MOTOR: ON (255)" : "LARGE MOTOR: IDLE", 360, 364, 10, btn_circle ? Color::Red : Color::Gray)

  Citrine.draw_text("SELECT: Switch Port   |   CROSS: Small Rumble   |   CIRCLE: Large Rumble", 46, 404, 10, Color::White)

  Citrine.end_drawing
end

Citrine.close_window
