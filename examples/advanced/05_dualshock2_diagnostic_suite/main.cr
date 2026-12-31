require "citrine"

# ==============================================================================
# Advanced 05 — DualShock 2 4-Port Overlay Diagnostic Suite
# (`examples/advanced/05_dualshock2_diagnostic_suite`)
# ==============================================================================
# Demonstrates:
# - Simultaneous 4-port DualShock 2 polling (`Citrine.player(0..3)`, `Citrine.get_analog(0..3, 0..3)`)
# - Color-coded multi-controller button illumination (including split-color multi-port overlap!)
# - Independent per-port colored analog stick vector cursors with zero button interception

SCREEN_WIDTH            =      640
SCREEN_HEIGHT           =      448
TARGET_FPS              =       60
PORT_COUNT              =        4
STICK_WELL_OUTER_RADIUS = 38.0_f32
STICK_WELL_INNER_RADIUS = 35.0_f32
STICK_CURSOR_TRAVEL_PX  = 26.0_f32
STICK_ACTIVE_EPSILON    = 0.02_f32

BG_FILL         = Color.new(12_u8, 15_u8, 24_u8, 255_u8)
HEADER_BG       = Color.new(20_u8, 30_u8, 56_u8, 255_u8)
PANEL_BG        = Color.new(16_u8, 20_u8, 32_u8, 255_u8)
PANEL_BORDER    = Color.new(54_u8, 68_u8, 98_u8, 255_u8)
CHASSIS_OUTER   = Color.new(46_u8, 56_u8, 78_u8, 255_u8)
CHASSIS_INNER   = Color.new(18_u8, 22_u8, 34_u8, 255_u8)
GRIP_FILL       = Color.new(22_u8, 27_u8, 40_u8, 255_u8)
BTN_IDLE_FILL   = Color.new(34_u8, 42_u8, 58_u8, 255_u8)
BTN_IDLE_BORDER = Color.new(68_u8, 82_u8, 110_u8, 255_u8)
GAUGE_BG        = Color.new(28_u8, 34_u8, 48_u8, 255_u8)

# Signature colors for Ports 1..4 (hardware ports 0..3)
P1_COLOR = Color.new(46_u8, 224_u8, 118_u8, 255_u8) # Port 1: Emerald Green
P2_COLOR = Color.new(0_u8, 212_u8, 255_u8, 255_u8)  # Port 2: Electric Cyan
P3_COLOR = Color.new(255_u8, 206_u8, 42_u8, 255_u8) # Port 3: Solar Gold
P4_COLOR = Color.new(255_u8, 86_u8, 204_u8, 255_u8) # Port 4: Neon Magenta

P1_DIM = Color.new(24_u8, 96_u8, 56_u8, 255_u8)
P2_DIM = Color.new(16_u8, 88_u8, 112_u8, 255_u8)
P3_DIM = Color.new(112_u8, 90_u8, 22_u8, 255_u8)
P4_DIM = Color.new(110_u8, 38_u8, 90_u8, 255_u8)

def port_color(port : Int32) : Color
  case port
  when 0 then P1_COLOR
  when 1 then P2_COLOR
  when 2 then P3_COLOR
  else        P4_COLOR
  end
end

def port_dim_color(port : Int32) : Color
  case port
  when 0 then P1_DIM
  when 1 then P2_DIM
  when 2 then P3_DIM
  else        P4_DIM
  end
end

# Returns a 4-bit port mask (bit 0..3) indicating which ports currently hold `btn`.
def poll_button_mask(btn : Button) : Int32
  mask = 0
  p = 0
  while p < PORT_COUNT
    if Citrine.button_down?(p, btn)
      mask |= (1 << p)
    end
    p += 1
  end
  mask
end

# Draws a button illuminated by whichever port(s) are pressing it (splits into equal color stripes when multiple ports press at once!).
def draw_overlay_button(
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  port_mask : Int32,
  label : String = "",
  label_dx : Int32 = 6,
  label_dy : Int32 = 6,
) : Nil
  if port_mask == 0
    Citrine.draw_rectangle(x, y, w, h, BTN_IDLE_FILL)
    Citrine.draw_rectangle_lines(x, y, w, h, BTN_IDLE_BORDER)
    if !label.empty?
      Citrine.draw_text(label, x + label_dx, y + label_dy, 10, Color::LightGray)
    end
    return
  end

  active_cnt = 0
  p = 0
  while p < PORT_COUNT
    active_cnt += 1 if (port_mask & (1 << p)) != 0
    p += 1
  end

  slot_i = 0
  first_col = Color::White
  p = 0
  while p < PORT_COUNT
    if (port_mask & (1 << p)) != 0
      col = port_color(p)
      first_col = col if slot_i == 0
      sx0 = x + (w * slot_i) // active_cnt
      sx1 = x + (w * (slot_i + 1)) // active_cnt
      Citrine.draw_rectangle(sx0, y, sx1 - sx0, h, col)
      slot_i += 1
    end
    p += 1
  end

  Citrine.draw_rectangle_lines(x, y, w, h, active_cnt > 1 ? Color::White : first_col)
  if !label.empty?
    Citrine.draw_text(label, x + label_dx, y + label_dy, 10, Color::Black)
  end
end

# Draws an analog stick well with 4 independent per-port colored cursors & radial deflection vectors.
def draw_stick_well(
  cx : Int32,
  cy : Int32,
  click_mask : Int32,
  click_label : String,
  ax_x0 : Float32, ax_y0 : Float32,
  ax_x1 : Float32, ax_y1 : Float32,
  ax_x2 : Float32, ax_y2 : Float32,
  ax_x3 : Float32, ax_y3 : Float32,
) : Nil
  ring_col = CHASSIS_OUTER
  p = 0
  while p < PORT_COUNT
    if (click_mask & (1 << p)) != 0
      ring_col = port_color(p)
      break
    end
    p += 1
  end

  Citrine.draw_circle(cx, cy, STICK_WELL_OUTER_RADIUS, ring_col)
  Citrine.draw_circle(cx, cy, STICK_WELL_INNER_RADIUS, Color::Black)
  Citrine.draw_line(cx - 28, cy, cx + 28, cy, BTN_IDLE_FILL)
  Citrine.draw_line(cx, cy - 28, cx, cy + 28, BTN_IDLE_FILL)

  # Render each port's analog cursor (parked quadrant pips when idle; vivid colored vector + cursor when moving!)
  p = 0
  while p < PORT_COUNT
    sx = case p
         when 0 then ax_x0
         when 1 then ax_x1
         when 2 then ax_x2
         else        ax_x3
         end
    sy = case p
         when 0 then ax_y0
         when 1 then ax_y1
         when 2 then ax_y2
         else        ax_y3
         end
    clicked = (click_mask & (1 << p)) != 0
    moving = sx.abs > STICK_ACTIVE_EPSILON || sy.abs > STICK_ACTIVE_EPSILON

    if moving || clicked
      col = port_color(p)
      px = cx + (sx * STICK_CURSOR_TRAVEL_PX).to_i32
      py = cy + (sy * STICK_CURSOR_TRAVEL_PX).to_i32
      Citrine.draw_line(cx, cy, px, py, col)
      Citrine.draw_rectangle(px - 6, py - 6, 12, 12, col)
      Citrine.draw_rectangle_lines(px - 7, py - 7, 14, 14, Color::White)
    else
      # Subtle 4-corner resting pips around center so all 4 ports remain visible without covering the origin
      rest_dx = (p & 1) == 0 ? -6 : 3
      rest_dy = (p & 2) == 0 ? -6 : 3
      Citrine.draw_rectangle(cx + rest_dx, cy + rest_dy, 4, 4, port_dim_color(p))
    end
    p += 1
  end

  draw_overlay_button(cx - 18, cy + 41, 36, 15, click_mask, click_label, 11, 3)
end

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "DualShock 2 4-Port Diagnostic Suite - Citrine PS2")
Citrine.set_target_fps(TARGET_FPS)

puts "[CITRINE] DualShock 2 Diagnostic Suite Initialized"
puts "[CITRINE] 4-Port Overlay Active: P1=Green, P2=Cyan, P3=Gold, P4=Magenta"

lx_vals = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
ly_vals = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
rx_vals = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
ry_vals = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
held_counts = StaticArray[0, 0, 0, 0]

Citrine.main_loop do
  # Diagnostic console edge logging across all 4 ports (zero UI interception!)
  PORT_COUNT.times do |p|
    puts "[CITRINE] Button Select pressed!" if Citrine.button_pressed?(p, Button::Select)
    puts "[CITRINE] Button Start pressed!" if Citrine.button_pressed?(p, Button::Start)
    puts "[CITRINE] Button Cross (X) pressed!" if Citrine.button_pressed?(p, Button::Cross)
    puts "[CITRINE] Button Circle pressed!" if Citrine.button_pressed?(p, Button::Circle)
    puts "[CITRINE] Button Square pressed!" if Citrine.button_pressed?(p, Button::Square)
    puts "[CITRINE] Button Triangle pressed!" if Citrine.button_pressed?(p, Button::Triangle)

    lx_vals[p] = Citrine.get_analog(p, 0)
    ly_vals[p] = Citrine.get_analog(p, 1)
    rx_vals[p] = Citrine.get_analog(p, 2)
    ry_vals[p] = Citrine.get_analog(p, 3)
  end

  # Poll 4-port bitmasks for all 16 DualShock 2 buttons
  m_up = poll_button_mask(Button::Up)
  m_down = poll_button_mask(Button::Down)
  m_left = poll_button_mask(Button::Left)
  m_right = poll_button_mask(Button::Right)

  m_triangle = poll_button_mask(Button::Triangle)
  m_circle = poll_button_mask(Button::Circle)
  m_cross = poll_button_mask(Button::Cross)
  m_square = poll_button_mask(Button::Square)

  m_l1 = poll_button_mask(Button::L1)
  m_r1 = poll_button_mask(Button::R1)
  m_l2 = poll_button_mask(Button::L2)
  m_r2 = poll_button_mask(Button::R2)

  m_select = poll_button_mask(Button::Select)
  m_start = poll_button_mask(Button::Start)
  m_l3 = poll_button_mask(Button::L3)
  m_r3 = poll_button_mask(Button::R3)

  PORT_COUNT.times do |p|
    bit = 1 << p
    cnt = 0
    cnt += 1 if (m_up & bit) != 0
    cnt += 1 if (m_down & bit) != 0
    cnt += 1 if (m_left & bit) != 0
    cnt += 1 if (m_right & bit) != 0
    cnt += 1 if (m_triangle & bit) != 0
    cnt += 1 if (m_circle & bit) != 0
    cnt += 1 if (m_cross & bit) != 0
    cnt += 1 if (m_square & bit) != 0
    cnt += 1 if (m_l1 & bit) != 0
    cnt += 1 if (m_r1 & bit) != 0
    cnt += 1 if (m_l2 & bit) != 0
    cnt += 1 if (m_r2 & bit) != 0
    cnt += 1 if (m_select & bit) != 0
    cnt += 1 if (m_start & bit) != 0
    cnt += 1 if (m_l3 & bit) != 0
    cnt += 1 if (m_r3 & bit) != 0
    held_counts[p] = cnt
  end

  Citrine.begin_drawing
  Citrine.clear_background(BG_FILL)

  # Top Header & 4-Port Color Legend Badges
  Citrine.draw_rectangle(0, 0, SCREEN_WIDTH, 40, HEADER_BG)
  Citrine.draw_text("DUALSHOCK 2  4-PORT OVERLAY", 16, 12, 14, Color::White)

  PORT_COUNT.times do |p|
    bx = 344 + p * 72
    p_col = port_color(p)
    stick_act = lx_vals[p].abs > STICK_ACTIVE_EPSILON || ly_vals[p].abs > STICK_ACTIVE_EPSILON ||
                rx_vals[p].abs > STICK_ACTIVE_EPSILON || ry_vals[p].abs > STICK_ACTIVE_EPSILON
    is_live = held_counts[p] > 0 || stick_act
    Citrine.draw_rectangle(bx, 8, 66, 24, is_live ? p_col : port_dim_color(p))
    Citrine.draw_rectangle_lines(bx, 8, 66, 24, p_col)
    Citrine.draw_text("PORT #{p + 1}", bx + 11, 15, 10, is_live ? Color::Black : Color::White)
  end

  # --- Controller Chassis Silhouette ---
  Citrine.draw_rectangle(116, 68, 408, 198, CHASSIS_OUTER)
  Citrine.draw_rectangle(118, 70, 404, 194, CHASSIS_INNER)

  Citrine.draw_rectangle(72, 124, 58, 150, CHASSIS_OUTER)
  Citrine.draw_rectangle(74, 126, 54, 146, GRIP_FILL)
  Citrine.draw_rectangle(510, 124, 58, 150, CHASSIS_OUTER)
  Citrine.draw_rectangle(512, 126, 54, 146, GRIP_FILL)

  # Shoulder Triggers (L2 / L1 on Left, R2 / R1 on Right)
  draw_overlay_button(134, 46, 56, 16, m_l2, "L2", 20, 3)
  draw_overlay_button(198, 46, 56, 16, m_l1, "L1", 20, 3)
  draw_overlay_button(386, 46, 56, 16, m_r2, "R2", 20, 3)
  draw_overlay_button(450, 46, 56, 16, m_r1, "R1", 20, 3)

  # D-Pad Cross (Left Cluster)
  draw_overlay_button(168, 104, 26, 24, m_up, "U", 9, 7)
  draw_overlay_button(168, 156, 26, 24, m_down, "D", 9, 7)
  draw_overlay_button(140, 130, 26, 24, m_left, "L", 9, 7)
  draw_overlay_button(196, 130, 26, 24, m_right, "R", 9, 7)

  # Face Action Cluster (Right Cluster: Triangle, Circle, Cross, Square)
  draw_overlay_button(446, 104, 26, 24, m_triangle, "^", 9, 7)
  draw_overlay_button(474, 130, 26, 24, m_circle, "O", 9, 7)
  draw_overlay_button(446, 156, 26, 24, m_cross, "X", 9, 7)
  draw_overlay_button(418, 130, 26, 24, m_square, "[]", 7, 7)

  # Center Buttons (Select & Start — never intercepted, always light up directly!)
  draw_overlay_button(264, 134, 48, 18, m_select, "SELECT", 5, 4)
  draw_overlay_button(328, 134, 48, 18, m_start, "START", 8, 4)

  # Dual Analog Stick Wells with 4 Per-Port Colored Cursors
  draw_stick_well(
    240, 206, m_l3, "L3",
    lx_vals[0], ly_vals[0],
    lx_vals[1], ly_vals[1],
    lx_vals[2], ly_vals[2],
    lx_vals[3], ly_vals[3]
  )
  draw_stick_well(
    400, 206, m_r3, "R3",
    rx_vals[0], ry_vals[0],
    rx_vals[1], ry_vals[1],
    rx_vals[2], ry_vals[2],
    rx_vals[3], ry_vals[3]
  )

  # --- Bottom 4-Port Live Telemetry Table ---
  Citrine.draw_rectangle(20, 282, 600, 154, PANEL_BG)
  Citrine.draw_rectangle_lines(20, 282, 600, 154, PANEL_BORDER)

  Citrine.draw_text("PORT", 34, 292, 10, Color::LightGray)
  Citrine.draw_text("LEFT STICK (LX / LY)", 114, 292, 10, Color::LightGray)
  Citrine.draw_text("RIGHT STICK (RX / RY)", 318, 292, 10, Color::LightGray)
  Citrine.draw_text("HELD BUTTONS", 522, 292, 10, Color::LightGray)
  Citrine.draw_line(30, 306, 610, 306, PANEL_BORDER)

  PORT_COUNT.times do |p|
    ry_row = 314 + p * 29
    p_col = port_color(p)
    lx_p = (lx_vals[p] * 100.0_f32).round.to_i
    ly_p = (ly_vals[p] * 100.0_f32).round.to_i
    rx_p = (rx_vals[p] * 100.0_f32).round.to_i
    ry_p = (ry_vals[p] * 100.0_f32).round.to_i

    # Port color swatch & label
    Citrine.draw_rectangle(34, ry_row + 1, 10, 14, p_col)
    Citrine.draw_text("P#{p + 1}", 50, ry_row + 3, 10, p_col)

    # Left Stick X/Y mini bar + readout
    Citrine.draw_rectangle(114, ry_row + 5, 68, 6, GAUGE_BG)
    Citrine.draw_rectangle(148, ry_row + 3, 1, 10, PANEL_BORDER)
    Citrine.draw_rectangle(146 + (lx_vals[p] * 30.0_f32).to_i32, ry_row + 3, 5, 10, p_col)
    Citrine.draw_text("#{lx_p}%, #{ly_p}%", 190, ry_row + 3, 10, Color::White)

    # Right Stick X/Y mini bar + readout
    Citrine.draw_rectangle(318, ry_row + 5, 68, 6, GAUGE_BG)
    Citrine.draw_rectangle(352, ry_row + 3, 1, 10, PANEL_BORDER)
    Citrine.draw_rectangle(350 + (rx_vals[p] * 30.0_f32).to_i32, ry_row + 3, 5, 10, p_col)
    Citrine.draw_text("#{rx_p}%, #{ry_p}%", 394, ry_row + 3, 10, Color::White)

    # Active button count badge
    h_cnt = held_counts[p]
    Citrine.draw_text(h_cnt > 0 ? "#{h_cnt} ACTIVE" : "IDLE", 528, ry_row + 3, 10, h_cnt > 0 ? p_col : Color::Gray)
  end

  Citrine.end_drawing
end

Citrine.close_window
