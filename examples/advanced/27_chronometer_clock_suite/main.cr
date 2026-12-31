# ==============================================================================
# Citrine PS2 Advanced Showcase 27: Chronometer & Horology Suite
# ==============================================================================
# Live System-Time Clock powered by the Sony PlayStation 2 CDVD Mechacon
# Real-Time Clock (`sceCdReadClock` / `CIO.IRX` `CMD_READ_RTC`) and EE BIOS OSD
# Timezone (`GetOsdConfigParam`), with 60 Hz sub-second VSync interpolation and
# 6 interactive visualization modes:
#
#   [1] WALL      — Swiss Railway Horology Face (Moon Phase + Small-Sec + Date)
#   [2] DIGITAL   — VFD 7-Segment Desk Clock + Weekday Strip + 4-City World Time
#   [3] POLAR     — 6-Ring Concentric Sweeping Polar Arc Chronograph
#   [4] BINARY    — BCD Binary Matrix + Live PS2 Mechacon Register Inspector
#   [5] 3D SUN    — 3D Celestial Sundial & Solar/Lunar Orrery (Reversed-Z 3D)
#   [6] WORD+FLIP — Backlit Typographic Word Clock + Mechanical Split-Flap Cards
#
# Controls:
#   L1 / R1 or Left / Right : Switch Clock Visualization Mode (1..6)
#   Up / Down               : Cycle Timezone (BIOS Local, UTC, PST..JST..SYD)
#   Cross [X]               : Toggle Smooth 60 Hz Sweep vs 1 Hz Quartz Tick
#   Triangle [/\]           : Toggle 12-Hour / 24-Hour Display
#   Square [[]]             : Cycle Phosphor / Dial Accent Theme (4 Themes)
#   Circle [O] / R3         : Start/Pause Stopwatch / Reset Stopwatch
#   Right Stick (Mode 5)    : Orbit & Tilt 3D Sundial Camera
# ==============================================================================

require "citrine"
require "citrine/draw2d"
require "citrine/draw3d"
require "citrine/clock"

# ------------------------------------------------------------------------------
# Theme Palettes (0: Cyber Cyan, 1: Amber VFD, 2: Emerald Phosphor, 3: Royal Gold)
# ------------------------------------------------------------------------------
def theme_name(t : Int32) : String
  case t
  when 0 then "CYBER CYAN"
  when 1 then "AMBER VFD"
  when 2 then "EMERALD"
  else        "ROYAL GOLD"
  end
end

def theme_primary(t : Int32) : Color
  case t
  when 0 then Color.new(0_u8, 224_u8, 255_u8)
  when 1 then Color.new(255_u8, 174_u8, 36_u8)
  when 2 then Color.new(46_u8, 236_u8, 148_u8)
  else        Color.new(250_u8, 208_u8, 82_u8)
  end
end

def theme_secondary(t : Int32) : Color
  case t
  when 0 then Color.new(88_u8, 140_u8, 255_u8)
  when 1 then Color.new(255_u8, 98_u8, 46_u8)
  when 2 then Color.new(0_u8, 192_u8, 212_u8)
  else        Color.new(224_u8, 126_u8, 58_u8)
  end
end

def theme_dim(t : Int32) : Color
  case t
  when 0 then Color.new(18_u8, 44_u8, 62_u8)
  when 1 then Color.new(54_u8, 34_u8, 14_u8)
  when 2 then Color.new(16_u8, 48_u8, 36_u8)
  else        Color.new(52_u8, 44_u8, 20_u8)
  end
end

def mode_short_label(m : Int32) : String
  case m
  when 0 then "1:WALL"
  when 1 then "2:DIGITAL"
  when 2 then "3:POLAR"
  when 3 then "4:BINARY"
  when 4 then "5:3D SUN"
  else        "6:WORD+FLIP"
  end
end

def mode_full_title(m : Int32) : String
  case m
  when 0 then "SWISS RAILWAY WALL CHRONOMETER"
  when 1 then "VFD 7-SEGMENT DIGITAL DESK CLOCK"
  when 2 then "CONCENTRIC POLAR ARC CHRONOGRAPH"
  when 3 then "PS2 MECHACON BCD BINARY MATRIX"
  when 4 then "3D CELESTIAL SUNDIAL & ORRERY"
  else        "ILLUMINATED WORD & SPLIT-FLAP"
  end
end

# ------------------------------------------------------------------------------
# World Timezone Presets (Index 0 = PS2 BIOS / Host Local Timezone)
# ------------------------------------------------------------------------------
def tz_preset_label(idx : Int32) : String
  case idx
  when 0 then "LOCAL"
  when 1 then "UTC"
  when 2 then "PST"
  when 3 then "MST"
  when 4 then "CST"
  when 5 then "EST"
  when 6 then "BRT"
  when 7 then "CET"
  when 8 then "IST"
  when 9 then "JST"
  else        "AEDT"
  end
end

def tz_preset_minutes(idx : Int32, bios_min : Int32) : Int32
  case idx
  when 0 then bios_min
  when 1 then 0
  when 2 then -480
  when 3 then -420
  when 4 then -360
  when 5 then -300
  when 6 then -180
  when 7 then 60
  when 8 then 330
  when 9 then 540
  else        660
  end
end

def moon_phase_label(phase : Float32) : String
  if phase < 0.0625_f32 || phase >= 0.9375_f32
    "NEW MOON"
  elsif phase < 0.1875_f32
    "WAXING CRESC"
  elsif phase < 0.3125_f32
    "FIRST QUARTER"
  elsif phase < 0.4375_f32
    "WAXING GIBB"
  elsif phase < 0.5625_f32
    "FULL MOON"
  elsif phase < 0.6875_f32
    "WANING GIBB"
  elsif phase < 0.8125_f32
    "LAST QUARTER"
  else
    "WANING CRESC"
  end
end

def hex_nibble_char(n : Int32) : String
  case n & 0x0F
  when  0 then "0"
  when  1 then "1"
  when  2 then "2"
  when  3 then "3"
  when  4 then "4"
  when  5 then "5"
  when  6 then "6"
  when  7 then "7"
  when  8 then "8"
  when  9 then "9"
  when 10 then "A"
  when 11 then "B"
  when 12 then "C"
  when 13 then "D"
  when 14 then "E"
  else         "F"
  end
end

def draw_hex_byte(prefix : String, byte_val : UInt32, x : Int32, y : Int32, sz : Int32, col : Color)
  hi = hex_nibble_char(((byte_val >> 4) & 0x0F_u32).to_i32)
  lo = hex_nibble_char((byte_val & 0x0F_u32).to_i32)
  Citrine.draw_text("#{prefix}0x#{hi}#{lo}", x, y, sz, col)
end

def effective_second(smooth_sweep : Bool) : Float32
  sc = Citrine::Clock.second
  sub = Citrine::Clock.subsecond
  if smooth_sweep
    sc.to_f32 + sub
  else
    bounce = sub < 0.08_f32 ? (Math.sin(sub * 39.27_f32).to_f32 * 0.14_f32) : 0.0_f32
    sc.to_f32 + bounce
  end
end

def draw_tz_offset_line(tz_idx : Int32, x : Int32, y : Int32, sz : Int32, col : Color)
  tz_off = Citrine::Clock.utc_offset_minutes
  tz_sign = tz_off >= 0 ? "+" : "-"
  tz_abs = tz_off >= 0 ? tz_off : -tz_off
  tz_h = tz_abs // 60
  tz_m = tz_abs % 60
  Citrine.draw_text("#{tz_preset_label(tz_idx)} (UTC#{tz_sign}#{tz_h // 10}#{tz_h % 10}:#{tz_m // 10}#{tz_m % 10})", x, y, sz, col)
end

# ------------------------------------------------------------------------------
# Geometric Helpers: Tapered Clock Hands, Polar Arcs, Moon Disc & 7-Segment
# ------------------------------------------------------------------------------
def draw_hand_polygon(
  cx : Float32, cy : Float32,
  angle_rad : Float32,
  tip_len : Float32, tail_len : Float32,
  base_half_w : Float32, tip_half_w : Float32,
  col : Color,
)
  dx = Math.cos(angle_rad).to_f32
  dy = Math.sin(angle_rad).to_f32
  px = -dy
  py = dx

  bx = cx - dx * tail_len
  by = cy - dy * tail_len
  tx = cx + dx * tip_len
  ty = cy + dy * tip_len

  b1x = bx + px * base_half_w
  b1y = by + py * base_half_w
  b2x = bx - px * base_half_w
  b2y = by - py * base_half_w

  t1x = tx + px * tip_half_w
  t1y = ty + py * tip_half_w
  t2x = tx - px * tip_half_w
  t2y = ty - py * tip_half_w

  Citrine.draw_triangle(b1x, b1y, t1x, t1y, t2x, t2y, col)
  Citrine.draw_triangle(b1x, b1y, t2x, t2y, b2x, b2y, col)
end

def draw_polar_ring_arc(
  cx : Float32, cy : Float32,
  r_in : Float32, r_out : Float32,
  fraction : Float32,
  segments : Int32,
  track_col : Color,
  fill_col : Color,
  cap_col : Color,
)
  pi2 = Math::PI.to_f32 * 2.0_f32
  start_ang = -Math::PI.to_f32 * 0.5_f32

  bg_steps = 36
  i = 0
  while i < bg_steps
    a0 = start_ang + (i.to_f32 / bg_steps.to_f32) * pi2
    a1 = start_ang + ((i + 1).to_f32 / bg_steps.to_f32) * pi2
    c0 = Math.cos(a0).to_f32
    s0 = Math.sin(a0).to_f32
    c1 = Math.cos(a1).to_f32
    s1 = Math.sin(a1).to_f32

    Citrine.draw_triangle(cx + c0 * r_in, cy + s0 * r_in, cx + c0 * r_out, cy + s0 * r_out, cx + c1 * r_out, cy + s1 * r_out, track_col)
    Citrine.draw_triangle(cx + c0 * r_in, cy + s0 * r_in, cx + c1 * r_out, cy + s1 * r_out, cx + c1 * r_in, cy + s1 * r_in, track_col)
    i += 1
  end

  clamped = fraction < 0.005_f32 ? 0.005_f32 : (fraction > 1.0_f32 ? 1.0_f32 : fraction)
  eff_steps = (segments.to_f32 * clamped).to_i32
  eff_steps = 1 if eff_steps < 1
  sweep = clamped * pi2

  k = 0
  while k < eff_steps
    a0 = start_ang + (k.to_f32 / eff_steps.to_f32) * sweep
    a1 = start_ang + ((k + 1).to_f32 / eff_steps.to_f32) * sweep
    c0 = Math.cos(a0).to_f32
    s0 = Math.sin(a0).to_f32
    c1 = Math.cos(a1).to_f32
    s1 = Math.sin(a1).to_f32

    Citrine.draw_triangle(cx + c0 * r_in, cy + s0 * r_in, cx + c0 * r_out, cy + s0 * r_out, cx + c1 * r_out, cy + s1 * r_out, fill_col)
    Citrine.draw_triangle(cx + c0 * r_in, cy + s0 * r_in, cx + c1 * r_out, cy + s1 * r_out, cx + c1 * r_in, cy + s1 * r_in, fill_col)
    k += 1
  end

  tip_ang = start_ang + sweep
  mid_r = (r_in + r_out) * 0.5_f32
  cap_r = (r_out - r_in) * 0.52_f32
  Citrine.draw_circle((cx + Math.cos(tip_ang).to_f32 * mid_r).to_i32, (cy + Math.sin(tip_ang).to_f32 * mid_r).to_i32, cap_r, cap_col)
end

def seg7_mask(digit : Int32) : Int32
  case digit
  when 0 then 0x3F
  when 1 then 0x06
  when 2 then 0x5B
  when 3 then 0x4F
  when 4 then 0x66
  when 5 then 0x6D
  when 6 then 0x7D
  when 7 then 0x07
  when 8 then 0x7F
  when 9 then 0x6F
  else        0x00
  end
end

def draw_seg7_hbar(x : Float32, y : Float32, len : Float32, thick : Float32, col : Color)
  ht = thick * 0.5_f32
  Citrine.draw_triangle(x, y, x + ht, y - ht, x + ht, y + ht, col)
  Citrine.draw_rectangle((x + ht).to_i32, (y - ht).to_i32, (len - thick).to_i32, thick.to_i32, col)
  Citrine.draw_triangle(x + len, y, x + len - ht, y - ht, x + len - ht, y + ht, col)
end

def draw_seg7_vbar(x : Float32, y : Float32, len : Float32, thick : Float32, col : Color)
  ht = thick * 0.5_f32
  Citrine.draw_triangle(x, y, x - ht, y + ht, x + ht, y + ht, col)
  Citrine.draw_rectangle((x - ht).to_i32, (y + ht).to_i32, thick.to_i32, (len - thick).to_i32, col)
  Citrine.draw_triangle(x, y + len, x - ht, y + len - ht, x + ht, y + len - ht, col)
end

def draw_seg7_digit(digit : Int32, x : Int32, y : Int32, w : Int32, h : Int32, thick : Int32, on_col : Color, off_col : Color)
  mask = seg7_mask(digit)
  fx = x.to_f32
  fy = y.to_f32
  fw = w.to_f32
  fh = h.to_f32
  ft = thick.to_f32
  half_h = fh * 0.5_f32
  pad = ft * 0.6_f32
  hlen = fw - pad * 2.0_f32
  vlen = half_h - pad * 1.4_f32

  draw_seg7_hbar(fx + pad, fy + ft * 0.5_f32, hlen, ft, (mask & 0x01) != 0 ? on_col : off_col)
  draw_seg7_hbar(fx + pad, fy + half_h, hlen, ft, (mask & 0x40) != 0 ? on_col : off_col)
  draw_seg7_hbar(fx + pad, fy + fh - ft * 0.5_f32, hlen, ft, (mask & 0x08) != 0 ? on_col : off_col)
  draw_seg7_vbar(fx + ft * 0.5_f32, fy + pad * 0.8_f32, vlen, ft, (mask & 0x20) != 0 ? on_col : off_col)
  draw_seg7_vbar(fx + fw - ft * 0.5_f32, fy + pad * 0.8_f32, vlen, ft, (mask & 0x02) != 0 ? on_col : off_col)
  draw_seg7_vbar(fx + ft * 0.5_f32, fy + half_h + pad * 0.6_f32, vlen, ft, (mask & 0x10) != 0 ? on_col : off_col)
  draw_seg7_vbar(fx + fw - ft * 0.5_f32, fy + half_h + pad * 0.6_f32, vlen, ft, (mask & 0x04) != 0 ? on_col : off_col)
end

def draw_moon_disc(cx : Int32, cy : Int32, r : Int32, phase : Float32)
  dark_col = Color.new(22_u8, 28_u8, 42_u8)
  lit_col = Color.new(242_u8, 236_u8, 206_u8)
  Citrine.draw_circle(cx, cy, (r + 2).to_f32, Color.new(90_u8, 106_u8, 136_u8))
  Citrine.draw_circle(cx, cy, r.to_f32, dark_col)

  fr = r.to_f32
  cos_p = Math.cos(phase * Math::PI.to_f32 * 2.0_f32).to_f32
  waxing = phase <= 0.5_f32

  dy = -r
  while dy <= r
    fdy = dy.to_f32
    rem = fr * fr - fdy * fdy
    if rem > 0.0_f32
      hw = Math.sqrt(rem).to_f32
      term = hw * (-cos_p)
      x0 = waxing ? (cx.to_f32 - term).to_i32 : (cx.to_f32 - hw).to_i32
      x1 = waxing ? (cx.to_f32 + hw).to_i32 : (cx.to_f32 + term).to_i32
      if x1 > x0
        Citrine.draw_rectangle(x0, cy + dy, x1 - x0, 1, lit_col)
      end
    end
    dy += 1
  end
end

# ------------------------------------------------------------------------------
# Word Clock 10x11 Matrix Lookup (`row` 0..9, `col` 0..10)
# ------------------------------------------------------------------------------
def word_grid_row(r : Int32) : String
  case r
  when 0 then "ITKISASAMPM"
  when 1 then "ACQUARTERDC"
  when 2 then "TWENTYFIVEX"
  when 3 then "HALFSTENFTO"
  when 4 then "PASTERUNINE"
  when 5 then "ONESIXTHREE"
  when 6 then "FOURFIVETWO"
  when 7 then "EIGHTELEVEN"
  when 8 then "SEVENTWELVE"
  else        "TENSEOCLOCK"
  end
end

def word_cell_lit?(r : Int32, c : Int32, bucket : Int32, disp_hr12 : Int32, is_pm : Bool) : Bool
  return true if r == 0 && (c == 0 || c == 1 || c == 3 || c == 4)
  return true if !is_pm && r == 0 && (c == 7 || c == 8)
  return true if is_pm && r == 0 && (c == 9 || c == 10)

  case bucket
  when 0     then return true if r == 9 && c >= 5 && c <= 10
  when 1, 11 then return true if r == 2 && c >= 6 && c <= 9
  when 2, 10 then return true if r == 3 && c >= 5 && c <= 7
  when 3, 9  then return true if r == 1 && c >= 2 && c <= 8
  when 4, 8  then return true if r == 2 && c >= 0 && c <= 5
  when 5, 7  then return true if r == 2 && c >= 0 && c <= 9
  when 6     then return true if r == 3 && c >= 0 && c <= 3
  end

  if bucket >= 1 && bucket <= 6
    return true if r == 4 && c >= 0 && c <= 3
  elsif bucket >= 7 && bucket <= 11
    return true if r == 3 && c >= 9 && c <= 10
  end

  case disp_hr12
  when  1 then return true if r == 5 && c >= 0 && c <= 2
  when  2 then return true if r == 6 && c >= 8 && c <= 10
  when  3 then return true if r == 5 && c >= 6 && c <= 10
  when  4 then return true if r == 6 && c >= 0 && c <= 3
  when  5 then return true if r == 6 && c >= 4 && c <= 7
  when  6 then return true if r == 5 && c >= 3 && c <= 5
  when  7 then return true if r == 8 && c >= 0 && c <= 4
  when  8 then return true if r == 7 && c >= 0 && c <= 4
  when  9 then return true if r == 4 && c >= 7 && c <= 10
  when 10 then return true if r == 9 && c >= 0 && c <= 2
  when 11 then return true if r == 7 && c >= 5 && c <= 10
  when 12 then return true if r == 8 && c >= 5 && c <= 10
  end

  false
end

# ==============================================================================
# Mode 1: Swiss Railway Wall Chronometer
# ==============================================================================
def render_mode_wall(theme_idx : Int32, tz_idx : Int32, smooth_sweep : Bool, use_24h : Bool, sw_running : Bool, sw_elapsed : Float32)
  c_pri = theme_primary(theme_idx)
  c_sec = theme_secondary(theme_idx)
  c_dim = theme_dim(theme_idx)
  c_card = Color.new(17_u8, 22_u8, 33_u8)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_muted = Color.new(132_u8, 146_u8, 174_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)

  yr = Citrine::Clock.year
  mon = Citrine::Clock.month
  day = Citrine::Clock.day
  dow = Citrine::Clock.day_of_week
  doy = Citrine::Clock.day_of_year
  diy = Citrine::Clock.days_in_year
  hr24 = Citrine::Clock.hour
  disp_hr = use_24h ? hr24 : Citrine::Clock.hour_12
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second
  sub = Citrine::Clock.subsecond
  ms = Citrine::Clock.millisecond
  lunar = Citrine::Clock.moon_phase

  eff_sec = effective_second(smooth_sweep)
  eff_min = mn.to_f32 + (eff_sec / 60.0_f32)
  eff_hr12 = (hr24 % 12).to_f32 + (eff_min / 60.0_f32)

  cx = 212.0_f32
  cy = 238.0_f32
  icx = 212
  icy = 238

  Citrine.draw_circle(icx, icy, 162.0_f32, Color.new(54_u8, 64_u8, 82_u8))
  Citrine.draw_circle(icx, icy, 156.0_f32, Color.new(98_u8, 112_u8, 136_u8))
  Citrine.draw_circle(icx, icy, 150.0_f32, Color.new(30_u8, 36_u8, 48_u8))
  Citrine.draw_circle(icx, icy, 145.0_f32, Color.new(18_u8, 22_u8, 32_u8))

  # 9 o'clock Lunar Phase Sub-Dial
  lcx = icx - 62
  Citrine.draw_circle(lcx, icy, 31.0_f32, Color.new(46_u8, 56_u8, 76_u8))
  Citrine.draw_circle(lcx, icy, 29.0_f32, Color.new(12_u8, 15_u8, 24_u8))
  draw_moon_disc(lcx, icy - 3, 15, lunar)
  Citrine.draw_text("LUNAR", lcx - 17, icy + 15, 8, c_muted)

  # 6 o'clock Small-Seconds Sub-Dial
  scy = icy + 64
  Citrine.draw_circle(icx, scy, 31.0_f32, Color.new(46_u8, 56_u8, 76_u8))
  Citrine.draw_circle(icx, scy, 29.0_f32, Color.new(13_u8, 17_u8, 26_u8))
  st = 0
  while st < 12
    sa = st.to_f32 * (Math::PI.to_f32 / 6.0_f32) - Math::PI.to_f32 * 0.5_f32
    Citrine.draw_line(
      (cx + Math.cos(sa).to_f32 * 22.0_f32).to_i32,
      (scy.to_f32 + Math.sin(sa).to_f32 * 22.0_f32).to_i32,
      (cx + Math.cos(sa).to_f32 * 27.0_f32).to_i32,
      (scy.to_f32 + Math.sin(sa).to_f32 * 27.0_f32).to_i32,
      c_muted
    )
    st += 1
  end
  sub_ang = (sc.to_f32 + sub) * (Math::PI.to_f32 / 30.0_f32) - Math::PI.to_f32 * 0.5_f32
  draw_hand_polygon(cx, scy.to_f32, sub_ang, 23.0_f32, 5.0_f32, 1.8_f32, 0.7_f32, c_pri)
  Citrine.draw_circle(icx, scy, 2.5_f32, Color::White)

  # 3 o'clock Date Window
  Citrine.draw_rectangle(icx + 34, icy - 11, 56, 22, Color.new(10_u8, 13_u8, 20_u8))
  Citrine.draw_rectangle_lines(icx + 34, icy - 11, 56, 22, c_pri)
  Citrine.draw_text("#{Citrine::Clock.weekday_short(dow)} #{day // 10}#{day % 10}", icx + 39, icy - 5, 10, Color::White)

  Citrine.draw_text("CITRINE", icx - 24, icy - 64, 10, c_pri)
  Citrine.draw_text("CHRONOMETER", icx - 35, icy - 51, 8, c_muted)

  tk = 0
  while tk < 60
    ang = tk.to_f32 * (Math::PI.to_f32 / 30.0_f32) - Math::PI.to_f32 * 0.5_f32
    ca = Math.cos(ang).to_f32
    sa = Math.sin(ang).to_f32
    if (tk % 5) == 0
      px = -sa
      py = ca
      hw = (tk % 15) == 0 ? 3.4_f32 : 2.3_f32
      b_col = (tk % 15) == 0 ? c_pri : Color::White
      x0a = cx + ca * 123.0_f32 + px * hw
      y0a = cy + sa * 123.0_f32 + py * hw
      x0b = cx + ca * 123.0_f32 - px * hw
      y0b = cy + sa * 123.0_f32 - py * hw
      x1a = cx + ca * 140.0_f32 + px * hw
      y1a = cy + sa * 140.0_f32 + py * hw
      x1b = cx + ca * 140.0_f32 - px * hw
      y1b = cy + sa * 140.0_f32 - py * hw
      Citrine.draw_triangle(x0a, y0a, x1a, y1a, x1b, y1b, b_col)
      Citrine.draw_triangle(x0a, y0a, x1b, y1b, x0b, y0b, b_col)

      h_lbl = (tk // 5) == 0 ? 12 : (tk // 5)
      nx = (cx + ca * 106.0_f32).to_i32 - (h_lbl >= 10 ? 7 : 4)
      ny = (cy + sa * 106.0_f32).to_i32 - 6
      Citrine.draw_text("#{h_lbl}", nx, ny, 12, c_soft)
    else
      Citrine.draw_line(
        (cx + ca * 133.0_f32).to_i32,
        (cy + sa * 133.0_f32).to_i32,
        (cx + ca * 140.0_f32).to_i32,
        (cy + sa * 140.0_f32).to_i32,
        Color.new(110_u8, 124_u8, 148_u8)
      )
    end
    tk += 1
  end

  hr_ang = eff_hr12 * (Math::PI.to_f32 / 6.0_f32) - Math::PI.to_f32 * 0.5_f32
  mn_ang = eff_min * (Math::PI.to_f32 / 30.0_f32) - Math::PI.to_f32 * 0.5_f32
  sc_ang = eff_sec * (Math::PI.to_f32 / 30.0_f32) - Math::PI.to_f32 * 0.5_f32

  shadow_col = Color.new(6_u8, 8_u8, 14_u8)
  draw_hand_polygon(cx + 2.0_f32, cy + 3.0_f32, hr_ang, 82.0_f32, 18.0_f32, 5.2_f32, 2.4_f32, shadow_col)
  draw_hand_polygon(cx + 2.0_f32, cy + 3.0_f32, mn_ang, 118.0_f32, 22.0_f32, 3.8_f32, 1.5_f32, shadow_col)

  draw_hand_polygon(cx, cy, hr_ang, 82.0_f32, 18.0_f32, 5.2_f32, 2.4_f32, Color.new(234_u8, 240_u8, 250_u8))
  draw_hand_polygon(cx, cy, hr_ang, 70.0_f32, 0.0_f32, 2.0_f32, 1.0_f32, c_pri)

  draw_hand_polygon(cx, cy, mn_ang, 118.0_f32, 22.0_f32, 3.8_f32, 1.5_f32, Color.new(244_u8, 248_u8, 255_u8))
  draw_hand_polygon(cx, cy, mn_ang, 104.0_f32, 0.0_f32, 1.5_f32, 0.8_f32, c_pri)

  sec_red = Color.new(238_u8, 52_u8, 58_u8)
  draw_hand_polygon(cx, cy, sc_ang, 108.0_f32, 28.0_f32, 1.7_f32, 1.1_f32, sec_red)
  Citrine.draw_circle((cx + Math.cos(sc_ang).to_f32 * 96.0_f32).to_i32, (cy + Math.sin(sc_ang).to_f32 * 96.0_f32).to_i32, 6.2_f32, sec_red)
  Citrine.draw_circle(icx, icy, 6.5_f32, sec_red)
  Citrine.draw_circle(icx, icy, 2.8_f32, Color::White)

  # Right Telemetry Card
  Citrine.draw_rectangle(394, 72, 228, 332, c_card)
  Citrine.draw_rectangle_lines(394, 72, 228, 332, c_border)
  Citrine.draw_rectangle(395, 73, 226, 22, c_dim)
  Citrine.draw_text("HOROLOGY TELEMETRY", 404, 78, 11, c_pri)

  suf = use_24h ? "24H" : (Citrine::Clock.pm? ? "PM" : "AM")
  c10 = (ms // 100) % 10
  c1 = (ms // 10) % 10
  Citrine.draw_text("#{disp_hr // 10}#{disp_hr % 10}:#{mn // 10}#{mn % 10}:#{sc // 10}#{sc % 10}.#{c10}#{c1}", 406, 106, 20, Color::White)
  Citrine.draw_text(suf, 584, 111, 11, c_pri)
  Citrine.draw_text("#{Citrine::Clock.weekday_name(dow)}", 406, 134, 11, c_sec)
  Citrine.draw_text("#{Citrine::Clock.month_short(mon)} #{day // 10}#{day % 10}, #{yr}", 406, 149, 12, c_soft)

  Citrine.draw_line(404, 170, 612, 170, c_border)
  Citrine.draw_text("MOTION:", 406, 178, 10, c_muted)
  Citrine.draw_text(smooth_sweep ? "60 HZ MECHANICAL SWEEP" : "1 HZ QUARTZ STEPPING", 462, 178, 10, c_pri)
  Citrine.draw_text("ZONE:", 406, 194, 10, c_muted)
  draw_tz_offset_line(tz_idx, 462, 194, 10, c_soft)

  day_pct = (hr24 * 3600 + mn * 60 + sc).to_f32 / 86400.0_f32
  yr_pct = doy.to_f32 / diy.to_f32
  Citrine.draw_text("SOLAR DAY PROGRESS", 406, 218, 9, c_muted)
  Citrine.draw_rectangle(406, 231, 204, 10, Color.new(10_u8, 13_u8, 20_u8))
  Citrine.draw_rectangle(407, 232, (202.0_f32 * day_pct).to_i32, 8, c_pri)
  Citrine.draw_rectangle_lines(406, 231, 204, 10, c_border)

  Citrine.draw_text("YEAR DAY #{doy} / #{diy}", 406, 249, 9, c_muted)
  Citrine.draw_rectangle(406, 262, 204, 10, Color.new(10_u8, 13_u8, 20_u8))
  Citrine.draw_rectangle(407, 263, (202.0_f32 * yr_pct).to_i32, 8, c_sec)
  Citrine.draw_rectangle_lines(406, 262, 204, 10, c_border)

  lunar_pct = ((1.0_f32 - Math.cos(lunar * Math::PI.to_f32 * 2.0_f32).to_f32) * 50.0_f32).to_i32
  Citrine.draw_line(404, 282, 612, 282, c_border)
  Citrine.draw_text("LUNAR: #{moon_phase_label(lunar)} (#{lunar_pct}%)", 406, 290, 10, c_soft)

  Citrine.draw_line(404, 312, 612, 312, c_border)
  Citrine.draw_text("CHRONOGRAPH [#{sw_running ? "RUNNING" : "READY"}]", 406, 320, 10, sw_running ? c_pri : c_muted)
  sw_tot = sw_elapsed.to_i32
  sw_m = (sw_tot // 60) % 100
  sw_s = sw_tot % 60
  sw_cs = ((sw_elapsed - sw_tot.to_f32) * 100.0_f32).to_i32
  sw_cs = 99 if sw_cs > 99
  Citrine.draw_text("#{sw_m // 10}#{sw_m % 10}:#{sw_s // 10}#{sw_s % 10}.#{sw_cs // 10}#{sw_cs % 10}", 406, 338, 18, Color::White)
  Citrine.draw_text("[O] Start/Stop   [SELECT/R3] Reset", 406, 382, 9, c_muted)
end

# ==============================================================================
# Mode 2: VFD 7-Segment Retro Digital Desk Clock & 4-City World Time
# ==============================================================================
def render_mode_digital(theme_idx : Int32, tz_idx : Int32, smooth_sweep : Bool, use_24h : Bool)
  c_pri = theme_primary(theme_idx)
  c_sec = theme_secondary(theme_idx)
  c_dim = theme_dim(theme_idx)
  c_card = Color.new(17_u8, 22_u8, 33_u8)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_muted = Color.new(132_u8, 146_u8, 174_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)

  yr = Citrine::Clock.year
  mon = Citrine::Clock.month
  day = Citrine::Clock.day
  dow = Citrine::Clock.day_of_week
  doy = Citrine::Clock.day_of_year
  diy = Citrine::Clock.days_in_year
  disp_hr = use_24h ? Citrine::Clock.hour : Citrine::Clock.hour_12
  is_pm = Citrine::Clock.pm?
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second
  sub = Citrine::Clock.subsecond
  ms = Citrine::Clock.millisecond

  Citrine.draw_rectangle(22, 70, 596, 206, Color.new(8_u8, 12_u8, 18_u8))
  Citrine.draw_rectangle_lines(22, 70, 596, 206, c_pri)
  Citrine.draw_rectangle_lines(25, 73, 590, 200, c_dim)

  wd = 0
  while wd < 7
    wx = 38 + wd * 82
    if wd == dow
      Citrine.draw_rectangle(wx - 6, 80, 56, 18, c_dim)
      Citrine.draw_rectangle_lines(wx - 6, 80, 56, 18, c_pri)
    end
    Citrine.draw_text(Citrine::Clock.weekday_short(wd), wx + 8, 84, 10, wd == dow ? c_pri : Color.new(44_u8, 56_u8, 72_u8))
    wd += 1
  end

  ghost_col = Color.new(18_u8, 28_u8, 36_u8)
  dy_top = 114
  h10 = disp_hr // 10
  h1 = disp_hr % 10

  draw_seg7_digit((!use_24h && h10 == 0) ? -1 : h10, 44, dy_top, 56, 104, 10, c_pri, ghost_col)
  draw_seg7_digit(h1, 110, dy_top, 56, 104, 10, c_pri, ghost_col)

  colon_on = (!smooth_sweep && sub < 0.55_f32) || (smooth_sweep && sub < 0.72_f32)
  col_c = colon_on ? c_pri : ghost_col
  Citrine.draw_circle(182, dy_top + 34, 5.0_f32, col_c)
  Citrine.draw_circle(182, dy_top + 70, 5.0_f32, col_c)

  draw_seg7_digit(mn // 10, 198, dy_top, 56, 104, 10, c_pri, ghost_col)
  draw_seg7_digit(mn % 10, 264, dy_top, 56, 104, 10, c_pri, ghost_col)

  Citrine.draw_circle(336, dy_top + 34, 5.0_f32, col_c)
  Citrine.draw_circle(336, dy_top + 70, 5.0_f32, col_c)

  draw_seg7_digit(sc // 10, 352, dy_top, 56, 104, 10, c_pri, ghost_col)
  draw_seg7_digit(sc % 10, 418, dy_top, 56, 104, 10, c_pri, ghost_col)

  Citrine.draw_circle(486, dy_top + 98, 3.5_f32, c_sec)
  draw_seg7_digit((ms // 100) % 10, 496, dy_top + 48, 26, 54, 5, c_sec, ghost_col)
  draw_seg7_digit((ms // 10) % 10, 528, dy_top + 48, 26, 54, 5, c_sec, ghost_col)

  am_active = !use_24h && !is_pm
  pm_active = !use_24h && is_pm
  Citrine.draw_rectangle(496, dy_top, 42, 18, am_active ? c_dim : Color.new(12_u8, 16_u8, 22_u8))
  Citrine.draw_rectangle_lines(496, dy_top, 42, 18, am_active ? c_pri : ghost_col)
  Citrine.draw_text("AM", 508, dy_top + 4, 10, am_active ? c_pri : Color.new(40_u8, 50_u8, 64_u8))

  Citrine.draw_rectangle(544, dy_top, 42, 18, pm_active ? c_dim : Color.new(12_u8, 16_u8, 22_u8))
  Citrine.draw_rectangle_lines(544, dy_top, 42, 18, pm_active ? c_pri : ghost_col)
  Citrine.draw_text("PM", 556, dy_top + 4, 10, pm_active ? c_pri : Color.new(40_u8, 50_u8, 64_u8))

  Citrine.draw_rectangle(562, dy_top + 24, 38, 16, use_24h ? c_dim : Color.new(12_u8, 16_u8, 22_u8))
  Citrine.draw_text("24H", 569, dy_top + 27, 10, use_24h ? c_pri : Color.new(40_u8, 50_u8, 64_u8))

  Citrine.draw_text("#{yr}-#{mon // 10}#{mon % 10}-#{day // 10}#{day % 10} | #{Citrine::Clock.month_short(mon)} #{day // 10}#{day % 10} | DAY #{doy}/#{diy}", 44, 237, 10, c_soft)
  draw_tz_offset_line(tz_idx, 428, 237, 10, c_pri)

  Citrine.draw_rectangle(44, 256, 552, 8, ghost_col)
  Citrine.draw_rectangle(44, 256, (552.0_f32 * ((sc.to_f32 + sub) / 60.0_f32)).to_i32, 8, c_pri)

  # 4-City Synchronized World Time Strip
  utc_min_day = Citrine::Clock.utc_hour * 60 + Citrine::Clock.utc_minute
  ci = 0
  while ci < 4
    wx = 22 + ci * 151
    city_name = case ci
                when 0 then "SAN FRANCISCO"
                when 1 then "NEW YORK"
                when 2 then "LONDON (UTC)"
                else        "TOKYO (PS2 RTC)"
                end
    city_tag = case ci
               when 0 then "UTC-08:00"
               when 1 then "UTC-05:00"
               when 2 then "UTC+00:00"
               else        "UTC+09:00"
               end
    city_off = case ci
               when 0 then -480
               when 1 then -300
               when 2 then 0
               else        540
               end

    cm = utc_min_day + city_off
    day_shift = "UTC DAY"
    if cm < 0
      cm += 1440
      day_shift = "UTC -1 DAY"
    elsif cm >= 1440
      cm -= 1440
      day_shift = "UTC +1 DAY"
    end
    ch24 = cm // 60
    cmn = cm % 60
    ch_disp = use_24h ? ch24 : ((ch24 % 12) == 0 ? 12 : (ch24 % 12))

    Citrine.draw_rectangle(wx, 288, 143, 114, c_card)
    Citrine.draw_rectangle_lines(wx, 288, 143, 114, c_border)
    Citrine.draw_rectangle(wx + 1, 289, 141, 20, c_dim)
    Citrine.draw_text(city_name, wx + 8, 294, 9, c_pri)
    Citrine.draw_text("#{ch_disp // 10}#{ch_disp % 10}:#{cmn // 10}#{cmn % 10}:#{sc // 10}#{sc % 10}", wx + 10, 322, 18, Color::White)
    if !use_24h
      Citrine.draw_text(ch24 >= 12 ? "PM" : "AM", wx + 112, 327, 10, c_sec)
    end
    Citrine.draw_text(city_tag, wx + 10, 356, 10, c_muted)
    Citrine.draw_text(day_shift, wx + 10, 374, 9, c_soft)
    ci += 1
  end
end

# ==============================================================================
# Mode 3: Concentric Polar Arc Chronograph
# ==============================================================================
def render_mode_polar(theme_idx : Int32, smooth_sweep : Bool, use_24h : Bool)
  c_pri = theme_primary(theme_idx)
  c_sec = theme_secondary(theme_idx)
  c_dim = theme_dim(theme_idx)
  c_card = Color.new(17_u8, 22_u8, 33_u8)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)
  track_bg = Color.new(20_u8, 26_u8, 38_u8)

  mon = Citrine::Clock.month
  day = Citrine::Clock.day
  dim = Citrine::Clock.days_in_month
  dow = Citrine::Clock.day_of_week
  hr24 = Citrine::Clock.hour
  disp_hr = use_24h ? hr24 : Citrine::Clock.hour_12
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second
  c10 = (Citrine::Clock.millisecond // 100) % 10

  eff_sec = effective_second(smooth_sweep)
  eff_min = mn.to_f32 + (eff_sec / 60.0_f32)
  eff_hr12 = (hr24 % 12).to_f32 + (eff_min / 60.0_f32)

  f_sec = eff_sec / 60.0_f32
  f_min = eff_min / 60.0_f32
  f_hr = use_24h ? ((hr24.to_f32 + eff_min / 60.0_f32) / 24.0_f32) : (eff_hr12 / 12.0_f32)
  f_dow = (dow + 1).to_f32 / 7.0_f32
  f_day = day.to_f32 / dim.to_f32
  f_mon = mon.to_f32 / 12.0_f32

  c_r3 = Color.new(178_u8, 102_u8, 255_u8)
  c_r4 = Color.new(255_u8, 118_u8, 148_u8)
  c_r5 = Color.new(255_u8, 198_u8, 68_u8)
  c_r6 = Color.new(72_u8, 234_u8, 162_u8)

  draw_polar_ring_arc(212.0_f32, 238.0_f32, 145.0_f32, 160.0_f32, f_sec, 64, track_bg, c_pri, Color::White)
  draw_polar_ring_arc(212.0_f32, 238.0_f32, 125.0_f32, 140.0_f32, f_min, 56, track_bg, c_sec, Color::White)
  draw_polar_ring_arc(212.0_f32, 238.0_f32, 105.0_f32, 120.0_f32, f_hr, 48, track_bg, c_r3, Color::White)
  draw_polar_ring_arc(212.0_f32, 238.0_f32, 85.0_f32, 100.0_f32, f_dow, 36, track_bg, c_r4, Color::White)
  draw_polar_ring_arc(212.0_f32, 238.0_f32, 65.0_f32, 80.0_f32, f_day, 36, track_bg, c_r5, Color::White)
  draw_polar_ring_arc(212.0_f32, 238.0_f32, 45.0_f32, 60.0_f32, f_mon, 28, track_bg, c_r6, Color::White)

  Citrine.draw_circle(212, 238, 40.0_f32, Color.new(13_u8, 17_u8, 26_u8))
  Citrine.draw_text("#{disp_hr // 10}#{disp_hr % 10}:#{mn // 10}#{mn % 10}", 184, 224, 16, Color::White)
  Citrine.draw_text(":#{sc // 10}#{sc % 10}", 198, 244, 12, c_pri)

  Citrine.draw_rectangle(394, 72, 228, 332, c_card)
  Citrine.draw_rectangle_lines(394, 72, 228, 332, c_border)
  Citrine.draw_rectangle(395, 73, 226, 22, c_dim)
  Citrine.draw_text("POLAR TEMPORAL RINGS", 404, 79, 10, c_pri)

  ri = 0
  while ri < 6
    ry_row = 104 + ri * 49
    r_col = case ri
            when 0 then c_pri
            when 1 then c_sec
            when 2 then c_r3
            when 3 then c_r4
            when 4 then c_r5
            else        c_r6
            end
    r_frac = case ri
             when 0 then f_sec
             when 1 then f_min
             when 2 then f_hr
             when 3 then f_dow
             when 4 then f_day
             else        f_mon
             end
    pct_i = (r_frac * 100.0_f32).to_i32

    Citrine.draw_rectangle(406, ry_row, 8, 34, r_col)
    case ri
    when 0
      Citrine.draw_text("R1: SECONDS (#{sc // 10}#{sc % 10}.#{c10}s / 60s)", 422, ry_row + 1, 9, c_soft)
    when 1
      Citrine.draw_text("R2: MINUTES (#{mn // 10}#{mn % 10}m / 60m)", 422, ry_row + 1, 9, c_soft)
    when 2
      Citrine.draw_text("R3: HOURS (#{disp_hr // 10}#{disp_hr % 10}h / #{use_24h ? 24 : 12}h)", 422, ry_row + 1, 9, c_soft)
    when 3
      Citrine.draw_text("R4: WEEKDAY (#{Citrine::Clock.weekday_short(dow)} #{dow + 1}/7)", 422, ry_row + 1, 9, c_soft)
    when 4
      Citrine.draw_text("R5: MONTH DAY (#{day // 10}#{day % 10} / #{dim})", 422, ry_row + 1, 9, c_soft)
    else
      Citrine.draw_text("R6: MONTH (#{Citrine::Clock.month_short(mon)} #{mon // 10}#{mon % 10}/12)", 422, ry_row + 1, 9, c_soft)
    end

    Citrine.draw_rectangle(422, ry_row + 18, 152, 10, track_bg)
    Citrine.draw_rectangle(422, ry_row + 18, (152.0_f32 * r_frac).to_i32, 10, r_col)
    Citrine.draw_rectangle_lines(422, ry_row + 18, 152, 10, c_border)
    Citrine.draw_text("#{pct_i}%", 580, ry_row + 18, 10, r_col)
    ri += 1
  end
end

# ==============================================================================
# Mode 4: PS2 Mechacon BCD Binary Matrix & Hardware Register Inspector
# ==============================================================================
def render_mode_binary(theme_idx : Int32)
  c_pri = theme_primary(theme_idx)
  c_sec = theme_secondary(theme_idx)
  c_dim = theme_dim(theme_idx)
  c_card = Color.new(17_u8, 22_u8, 33_u8)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_muted = Color.new(132_u8, 146_u8, 174_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)

  yr = Citrine::Clock.year
  mon = Citrine::Clock.month
  day = Citrine::Clock.day
  dow = Citrine::Clock.day_of_week
  hr24 = Citrine::Clock.hour
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second
  ms = Citrine::Clock.millisecond

  Citrine.draw_rectangle(22, 72, 378, 332, c_card)
  Citrine.draw_rectangle_lines(22, 72, 378, 332, c_border)
  Citrine.draw_rectangle(23, 73, 376, 22, c_dim)
  Citrine.draw_text("BCD BINARY MATRIX (24-HOUR)", 32, 79, 10, c_pri)

  rb = 0
  while rb < 4
    Citrine.draw_text("#{8 >> rb}", 36, 132 + rb * 46, 14, c_muted)
    rb += 1
  end

  bc = 0
  while bc < 6
    col_val = case bc
              when 0 then hr24 // 10
              when 1 then hr24 % 10
              when 2 then mn // 10
              when 3 then mn % 10
              when 4 then sc // 10
              else        sc % 10
              end
    max_bits = case bc
               when 0    then 2
               when 2, 4 then 3
               else           4
               end
    bx = 66 + bc * 50 + (bc // 2) * 14
    col_hdr = case bc
              when 0 then "H10"
              when 1 then "H1"
              when 2 then "M10"
              when 3 then "M1"
              when 4 then "S10"
              else        "S1"
              end
    Citrine.draw_text(col_hdr, bx + 6, 102, 10, c_muted)

    rr = 0
    while rr < 4
      bit_idx = 3 - rr
      ry_cell = 122 + rr * 46
      valid_cell = bit_idx < max_bits
      bit_on = ((col_val >> bit_idx) & 1) != 0

      if !valid_cell
        Citrine.draw_rectangle_lines(bx + 4, ry_cell + 4, 30, 30, Color.new(28_u8, 34_u8, 48_u8))
      elsif bit_on
        Citrine.draw_rectangle(bx, ry_cell, 38, 38, c_dim)
        Citrine.draw_rectangle_lines(bx, ry_cell, 38, 38, c_pri)
        Citrine.draw_circle(bx + 19, ry_cell + 19, 12.0_f32, c_pri)
        Citrine.draw_circle(bx + 19, ry_cell + 19, 5.0_f32, Color::White)
      else
        Citrine.draw_rectangle(bx, ry_cell, 38, 38, Color.new(12_u8, 16_u8, 24_u8))
        Citrine.draw_rectangle_lines(bx, ry_cell, 38, 38, c_border)
        Citrine.draw_circle(bx + 19, ry_cell + 19, 5.0_f32, Color.new(32_u8, 40_u8, 56_u8))
      end
      rr += 1
    end

    Citrine.draw_text("#{col_val}", bx + 14, 310, 16, c_pri)
    bc += 1
  end

  Citrine.draw_line(34, 338, 388, 338, c_border)
  Citrine.draw_text("10-BIT SUB-SECOND COUNTER (#{ms} MS)", 36, 346, 10, c_muted)
  mb = 0
  while mb < 10
    bit_shift = 9 - mb
    mx = 36 + mb * 35
    m_on = ((ms >> bit_shift) & 1) != 0
    Citrine.draw_rectangle(mx, 364, 28, 20, m_on ? c_sec : Color.new(12_u8, 16_u8, 24_u8))
    Citrine.draw_rectangle_lines(mx, 364, 28, 20, m_on ? Color::White : c_border)
    Citrine.draw_text("#{1 << bit_shift}", mx + 2, 387, 8, c_muted)
    mb += 1
  end

  # Right Panel: Live Sony PS2 Mechacon `sceCdCLOCK` Hardware Register Inspector
  Citrine.draw_rectangle(410, 72, 212, 332, c_card)
  Citrine.draw_rectangle_lines(410, 72, 212, 332, c_border)
  Citrine.draw_rectangle(411, 73, 210, 22, c_dim)
  Citrine.draw_text("MECHACON RTC REGS", 420, 79, 10, c_pri)

  raw_d = Citrine::Clock.raw_bcd_date
  raw_t = Citrine::Clock.raw_bcd_time
  Citrine.draw_text("CIO.IRX CMD_READ_RTC (JST)", 420, 104, 9, c_sec)
  draw_hex_byte("STAT : ", raw_t & 0xFF_u32, 420, 124, 10, c_soft)
  draw_hex_byte("SEC  : ", (raw_t >> 8) & 0xFF_u32, 420, 142, 10, c_pri)
  draw_hex_byte("MIN  : ", (raw_t >> 16) & 0xFF_u32, 420, 160, 10, c_pri)
  draw_hex_byte("HOUR : ", (raw_t >> 24) & 0xFF_u32, 420, 178, 10, c_pri)
  draw_hex_byte("DAY  : ", (raw_d >> 8) & 0xFF_u32, 420, 196, 10, c_soft)
  draw_hex_byte("MON  : ", (raw_d >> 16) & 0xFF_u32, 420, 214, 10, c_soft)
  draw_hex_byte("YEAR : ", (raw_d >> 24) & 0xFF_u32, 420, 232, 10, c_soft)

  Citrine.draw_line(420, 254, 610, 254, c_border)
  Citrine.draw_text("EE OSD SYSCALL #75/#111", 420, 262, 9, c_sec)
  Citrine.draw_text("BIOS TZ: #{Citrine::Clock.bios_offset_minutes} MIN", 420, 280, 10, c_soft)
  Citrine.draw_text("ACTIVE : #{Citrine::Clock.utc_offset_minutes} MIN", 420, 298, 10, c_pri)

  Citrine.draw_line(420, 320, 610, 320, c_border)
  uh = Citrine::Clock.utc_hour
  um = Citrine::Clock.utc_minute
  Citrine.draw_text("UTC: #{uh // 10}#{uh % 10}:#{um // 10}#{um % 10}:#{sc // 10}#{sc % 10}", 420, 330, 11, c_soft)
  Citrine.draw_text("LOC: #{hr24 // 10}#{hr24 % 10}:#{mn // 10}#{mn % 10}:#{sc // 10}#{sc % 10}", 420, 350, 12, Color::White)
  Citrine.draw_text("#{yr}-#{mon // 10}#{mon % 10}-#{day // 10}#{day % 10} (#{Citrine::Clock.weekday_short(dow)})", 420, 374, 10, c_pri)
end

# ==============================================================================
# Mode 5: 3D Celestial Sundial & Solar/Lunar Orrery (Hardware Reversed-Z 3D)
# ==============================================================================
def render_mode_sundial_3d(theme_idx : Int32, smooth_sweep : Bool, use_24h : Bool, cam_yaw : Float32, cam_pitch : Float32)
  c_pri = theme_primary(theme_idx)
  c_sec = theme_secondary(theme_idx)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_muted = Color.new(132_u8, 146_u8, 174_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)

  yr = Citrine::Clock.year
  mon = Citrine::Clock.month
  day = Citrine::Clock.day
  dow = Citrine::Clock.day_of_week
  hr24 = Citrine::Clock.hour
  disp_hr = use_24h ? hr24 : Citrine::Clock.hour_12
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second

  eff_sec = effective_second(smooth_sweep)
  eff_min = mn.to_f32 + (eff_sec / 60.0_f32)
  eff_hr12 = (hr24 % 12).to_f32 + (eff_min / 60.0_f32)

  cam_dist = 13.5_f32
  cam = Camera3D.new(
    Vector3.new(
      Math.sin(cam_yaw).to_f32 * Math.cos(cam_pitch).to_f32 * cam_dist,
      Math.sin(cam_pitch).to_f32 * cam_dist,
      Math.cos(cam_yaw).to_f32 * Math.cos(cam_pitch).to_f32 * cam_dist
    ),
    Vector3.new(0.0_f32, 0.6_f32, 0.0_f32),
    Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
    46.0_f32,
    0
  )

  Citrine.begin_mode_3d(cam)
  Citrine.draw_grid(14, 1.2_f32)

  Citrine.draw_cube(0.0_f32, -0.35_f32, 0.0_f32, 10.6_f32, 0.35_f32, 10.6_f32, Color.new(34_u8, 42_u8, 58_u8))
  Citrine.draw_cube_wires(0.0_f32, -0.35_f32, 0.0_f32, 10.6_f32, 0.35_f32, 10.6_f32, c_border)
  Citrine.draw_cube(0.0_f32, -0.10_f32, 0.0_f32, 9.2_f32, 0.22_f32, 9.2_f32, Color.new(48_u8, 58_u8, 78_u8))
  Citrine.draw_cube_wires(0.0_f32, -0.10_f32, 0.0_f32, 9.2_f32, 0.22_f32, 9.2_f32, c_pri)

  cur_h12 = hr24 % 12
  hi = 0
  while hi < 12
    hang = hi.to_f32 * (Math::PI.to_f32 / 6.0_f32) - Math::PI.to_f32 * 0.5_f32
    ox = Math.cos(hang).to_f32 * 3.9_f32
    oz = Math.sin(hang).to_f32 * 3.9_f32
    is_cardinal = (hi % 3) == 0
    ob_h = is_cardinal ? 1.15_f32 : 0.72_f32
    ob_w = is_cardinal ? 0.42_f32 : 0.28_f32
    ob_col = (hi == cur_h12) ? c_pri : (is_cardinal ? Color.new(224_u8, 232_u8, 246_u8) : Color.new(124_u8, 138_u8, 166_u8))
    Citrine.draw_cube(ox, ob_h * 0.5_f32, oz, ob_w, ob_h, ob_w, ob_col)
    Citrine.draw_cube_wires(ox, ob_h * 0.5_f32, oz, ob_w, ob_h, ob_w, Color.new(20_u8, 26_u8, 38_u8))
    hi += 1
  end

  Citrine.draw_cube(0.0_f32, 0.18_f32, 0.0_f32, 0.65_f32, 0.36_f32, 0.65_f32, c_sec)
  Citrine.draw_triangle_3d_native(0.0_f32, 0.05_f32, 0.6_f32, 0.0_f32, 2.35_f32, -0.75_f32, -0.14_f32, 0.05_f32, -0.85_f32, Color.new(236_u8, 184_u8, 72_u8))
  Citrine.draw_triangle_3d_native(0.0_f32, 0.05_f32, 0.6_f32, 0.14_f32, 0.05_f32, -0.85_f32, 0.0_f32, 2.35_f32, -0.75_f32, Color.new(196_u8, 144_u8, 46_u8))

  sh_ang = eff_hr12 * (Math::PI.to_f32 / 6.0_f32) - Math::PI.to_f32 * 0.5_f32
  sdx = Math.cos(sh_ang).to_f32
  sdz = Math.sin(sh_ang).to_f32
  spx = -sdz * 0.28_f32
  spz = sdx * 0.28_f32
  Citrine.draw_triangle_3d_native(spx, 0.03_f32, spz, -spx, 0.03_f32, -spz, sdx * 3.75_f32, 0.03_f32, sdz * 3.75_f32, Color.new(14_u8, 18_u8, 28_u8))

  mn3_ang = eff_min * (Math::PI.to_f32 / 30.0_f32) - Math::PI.to_f32 * 0.5_f32
  Citrine.draw_cube(Math.cos(mn3_ang).to_f32 * 3.05_f32, 0.14_f32, Math.sin(mn3_ang).to_f32 * 3.05_f32, 0.24_f32, 0.24_f32, 0.24_f32, c_pri)
  sc3_ang = eff_sec * (Math::PI.to_f32 / 30.0_f32) - Math::PI.to_f32 * 0.5_f32
  Citrine.draw_cube(Math.cos(sc3_ang).to_f32 * 2.35_f32, 0.10_f32, Math.sin(sc3_ang).to_f32 * 2.35_f32, 0.16_f32, 0.16_f32, 0.16_f32, Color.new(240_u8, 64_u8, 68_u8))

  day_frac = (hr24.to_f32 + eff_min / 60.0_f32) / 24.0_f32
  sun_orbit = day_frac * Math::PI.to_f32 * 2.0_f32 - Math::PI.to_f32 * 0.5_f32
  sun_x = -Math.cos(sun_orbit).to_f32 * 5.6_f32
  sun_y = Math.sin(sun_orbit).to_f32 * 3.6_f32 + 1.4_f32
  sun_z = -Math.sin(sun_orbit).to_f32 * 2.4_f32
  if sun_y > 0.15_f32
    Citrine.draw_cube(sun_x, sun_y, sun_z, 0.78_f32, 0.78_f32, 0.78_f32, Color.new(255_u8, 214_u8, 64_u8))
    Citrine.draw_cube_wires(sun_x, sun_y, sun_z, 1.05_f32, 1.05_f32, 1.05_f32, Color.new(255_u8, 156_u8, 42_u8))
  end

  moon_orbit = sun_orbit + Math::PI.to_f32
  moon_x = -Math.cos(moon_orbit).to_f32 * 5.6_f32
  moon_y = Math.sin(moon_orbit).to_f32 * 3.6_f32 + 1.4_f32
  moon_z = -Math.sin(moon_orbit).to_f32 * 2.4_f32
  if moon_y > 0.15_f32
    Citrine.draw_cube(moon_x, moon_y, moon_z, 0.56_f32, 0.56_f32, 0.56_f32, Color.new(210_u8, 224_u8, 250_u8))
    Citrine.draw_cube_wires(moon_x, moon_y, moon_z, 0.76_f32, 0.76_f32, 0.76_f32, c_pri)
  end

  Citrine.end_mode_3d

  Citrine.draw_rectangle(20, 72, 228, 76, Color.new(14_u8, 18_u8, 28_u8, 220_u8))
  Citrine.draw_rectangle_lines(20, 72, 228, 76, c_pri)
  Citrine.draw_text("#{disp_hr // 10}#{disp_hr % 10}:#{mn // 10}#{mn % 10}:#{sc // 10}#{sc % 10}", 30, 80, 20, Color::White)
  phase_tod = if hr24 >= 5 && hr24 < 8
                "DAWN / GOLDEN RISING"
              elsif hr24 >= 8 && hr24 < 16
                "DAYLIGHT / SOLAR ARC"
              elsif hr24 >= 16 && hr24 < 20
                "DUSK / TWILIGHT"
              else
                "NIGHT / LUNAR TRANSIT"
              end
  Citrine.draw_text(phase_tod, 30, 108, 10, c_pri)
  Citrine.draw_text("#{Citrine::Clock.weekday_short(dow)} #{Citrine::Clock.month_short(mon)} #{day // 10}#{day % 10}, #{yr}", 30, 126, 10, c_soft)

  Citrine.draw_rectangle(418, 72, 202, 54, Color.new(14_u8, 18_u8, 28_u8, 220_u8))
  Citrine.draw_rectangle_lines(418, 72, 202, 54, c_border)
  Citrine.draw_text("3D ORRERY LEGEND", 428, 78, 10, c_sec)
  Citrine.draw_text("Shadow=Hour | Cube=Min/Sec", 428, 94, 9, c_soft)
  Citrine.draw_text("[R-STICK] Orbit 3D Sundial", 428, 109, 9, c_muted)
end

# ==============================================================================
# Mode 6: Illuminated Typographic Word Clock + Mechanical Split-Flap Cards
# ==============================================================================
def render_mode_word_flip(theme_idx : Int32, tz_idx : Int32, use_24h : Bool, sw_running : Bool, sw_elapsed : Float32)
  c_pri = theme_primary(theme_idx)
  c_sec = theme_secondary(theme_idx)
  c_dim = theme_dim(theme_idx)
  c_card = Color.new(17_u8, 22_u8, 33_u8)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_muted = Color.new(132_u8, 146_u8, 174_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)

  yr = Citrine::Clock.year
  mon = Citrine::Clock.month
  day = Citrine::Clock.day
  dow = Citrine::Clock.day_of_week
  hr24 = Citrine::Clock.hour
  disp_hr = use_24h ? hr24 : Citrine::Clock.hour_12
  is_pm = Citrine::Clock.pm?
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second
  sub = Citrine::Clock.subsecond

  Citrine.draw_rectangle(22, 72, 330, 332, Color.new(13_u8, 16_u8, 24_u8))
  Citrine.draw_rectangle_lines(22, 72, 330, 332, c_border)

  bucket = mn // 5
  rem_pips = mn % 5
  word_hr = hr24 % 12
  word_hr = (word_hr + 1) % 12 if bucket >= 7
  word_hr = 12 if word_hr == 0

  Citrine.draw_circle(34, 84, 4.0_f32, rem_pips >= 1 ? c_pri : Color.new(32_u8, 38_u8, 52_u8))
  Citrine.draw_circle(340, 84, 4.0_f32, rem_pips >= 2 ? c_pri : Color.new(32_u8, 38_u8, 52_u8))
  Citrine.draw_circle(340, 392, 4.0_f32, rem_pips >= 3 ? c_pri : Color.new(32_u8, 38_u8, 52_u8))
  Citrine.draw_circle(34, 392, 4.0_f32, rem_pips >= 4 ? c_pri : Color.new(32_u8, 38_u8, 52_u8))

  wr = 0
  while wr < 10
    row_str = word_grid_row(wr)
    wc = 0
    while wc < 11
      gx = 44 + wc * 26
      gy = 94 + wr * 29
      if word_cell_lit?(wr, wc, bucket, word_hr, is_pm)
        Citrine.draw_rectangle(gx - 3, gy - 2, 20, 22, c_dim)
        Citrine.draw_text(row_str[wc, 1], gx + 2, gy + 2, 14, Color::White)
      else
        Citrine.draw_text(row_str[wc, 1], gx + 2, gy + 2, 14, Color.new(38_u8, 46_u8, 62_u8))
      end
      wc += 1
    end
    wr += 1
  end

  # Right Panel: Mechanical Split-Flap Cards
  Citrine.draw_rectangle(364, 72, 256, 332, c_card)
  Citrine.draw_rectangle_lines(364, 72, 256, 332, c_border)
  Citrine.draw_rectangle(365, 73, 254, 22, c_dim)
  Citrine.draw_text("SPLIT-FLAP CHRONOGRAPH", 376, 79, 10, c_pri)

  fi = 0
  while fi < 3
    fx_card = 376 + fi * 80
    fy_card = 114
    d_a = fi == 0 ? (disp_hr // 10) : (fi == 1 ? (mn // 10) : (sc // 10))
    d_b = fi == 0 ? (disp_hr % 10) : (fi == 1 ? (mn % 10) : (sc % 10))
    lbl = fi == 0 ? "HOURS" : (fi == 1 ? "MINUTES" : "SECONDS")

    Citrine.draw_rectangle(fx_card, fy_card, 72, 102, Color.new(10_u8, 12_u8, 18_u8))
    Citrine.draw_rectangle(fx_card + 3, fy_card + 3, 66, 46, Color.new(28_u8, 34_u8, 46_u8))
    Citrine.draw_rectangle(fx_card + 3, fy_card + 53, 66, 46, Color.new(22_u8, 27_u8, 38_u8))
    Citrine.draw_rectangle_lines(fx_card, fy_card, 72, 102, c_border)

    flap_ghost = Color.new(34_u8, 40_u8, 54_u8)
    draw_seg7_digit(d_a, fx_card + 8, fy_card + 14, 24, 74, 5, Color::White, flap_ghost)
    draw_seg7_digit(d_b, fx_card + 40, fy_card + 14, 24, 74, 5, Color::White, flap_ghost)

    flipping = (fi == 2 && sub < 0.18_f32) || (fi == 1 && sc == 0 && sub < 0.22_f32) || (fi == 0 && mn == 0 && sc == 0 && sub < 0.25_f32)
    if flipping
      fold_y = fy_card + 6 + ((sub / 0.22_f32) * 86.0_f32).to_i32
      Citrine.draw_line(fx_card + 3, fold_y, fx_card + 69, fold_y, c_pri)
    end

    Citrine.draw_rectangle(fx_card, fy_card + 49, 72, 4, Color.new(8_u8, 10_u8, 14_u8))
    Citrine.draw_rectangle(fx_card + 1, fy_card + 47, 4, 8, c_muted)
    Citrine.draw_rectangle(fx_card + 67, fy_card + 47, 4, 8, c_muted)
    Citrine.draw_text(lbl, fx_card + 12, fy_card + 110, 9, c_muted)
    fi += 1
  end

  Citrine.draw_line(376, 244, 608, 244, c_border)
  Citrine.draw_text("#{Citrine::Clock.weekday_name(dow)}", 378, 256, 13, c_pri)
  Citrine.draw_text("#{Citrine::Clock.month_name(mon)} #{day // 10}#{day % 10}, #{yr}", 378, 276, 13, Color::White)
  Citrine.draw_text("ZONE: ", 378, 304, 10, c_muted)
  draw_tz_offset_line(tz_idx, 418, 304, 10, c_soft)
  Citrine.draw_text("CORNER PIPS: +#{rem_pips} MIN EXACT", 378, 322, 10, c_sec)

  Citrine.draw_line(376, 344, 608, 344, c_border)
  sw2_tot = sw_elapsed.to_i32
  sw2_m = (sw2_tot // 60) % 100
  sw2_s = sw2_tot % 60
  sw2_cs = ((sw_elapsed - sw2_tot.to_f32) * 100.0_f32).to_i32
  sw2_cs = 99 if sw2_cs > 99
  Citrine.draw_text("STOPWATCH: #{sw2_m // 10}#{sw2_m % 10}:#{sw2_s // 10}#{sw2_s % 10}.#{sw2_cs // 10}#{sw2_cs % 10}", 378, 356, 12, sw_running ? c_pri : c_muted)
  Citrine.draw_text("THEME: #{theme_name(theme_idx)}", 378, 378, 10, c_pri)
end

# ==============================================================================
# Application Entry & Main Loop
# ==============================================================================
Citrine.init_window(640, 448, "Citrine PS2 - Chronometer & Horology Suite")
Citrine.set_target_fps(60)

mode_idx = 0
tz_idx = 0
theme_idx = 0
smooth_sweep = true
use_24h = false

sw_running = false
sw_elapsed = 0.0_f32
tick_flash = 0.0_f32

cam_yaw = 0.55_f32
cam_pitch = 0.62_f32
stick_nav_cd = 0.0_f32

Citrine::Clock.update(0.016_f32)

while Citrine.window_open?
  dt = Citrine.get_frame_time
  dt = 0.016667_f32 if dt <= 0.0_f32 || dt > 0.25_f32

  stick_nav_cd -= dt if stick_nav_cd > 0.0_f32
  tick_flash -= dt * 3.2_f32 if tick_flash > 0.0_f32
  tick_flash = 0.0_f32 if tick_flash < 0.0_f32

  if sw_running
    sw_elapsed += dt
    sw_elapsed = 0.0_f32 if sw_elapsed >= 36000.0_f32
  end

  left_hit = Citrine.button_pressed?(0, Button::Left) || Citrine.button_pressed?(0, Button::L1) ||
             Citrine.button_pressed?(1, Button::Left) || Citrine.button_pressed?(1, Button::L1)
  right_hit = Citrine.button_pressed?(0, Button::Right) || Citrine.button_pressed?(0, Button::R1) ||
              Citrine.button_pressed?(1, Button::Right) || Citrine.button_pressed?(1, Button::R1)
  up_hit = Citrine.button_pressed?(0, Button::Up) || Citrine.button_pressed?(1, Button::Up)
  down_hit = Citrine.button_pressed?(0, Button::Down) || Citrine.button_pressed?(1, Button::Down)

  lx = Citrine.get_analog(0, 0)
  ly = Citrine.get_analog(0, 1)
  if stick_nav_cd <= 0.0_f32
    if lx < -0.65_f32
      left_hit = true
      stick_nav_cd = 0.22_f32
    elsif lx > 0.65_f32
      right_hit = true
      stick_nav_cd = 0.22_f32
    elsif ly < -0.65_f32
      up_hit = true
      stick_nav_cd = 0.22_f32
    elsif ly > 0.65_f32
      down_hit = true
      stick_nav_cd = 0.22_f32
    end
  end

  if left_hit
    mode_idx = (mode_idx + 5) % 6
  elsif right_hit
    mode_idx = (mode_idx + 1) % 6
  end

  if up_hit
    tz_idx = (tz_idx + 1) % 11
  elsif down_hit
    tz_idx = (tz_idx + 10) % 11
  end

  if Citrine.button_pressed?(0, Button::Cross) || Citrine.button_pressed?(1, Button::Cross)
    smooth_sweep = !smooth_sweep
  end
  if Citrine.button_pressed?(0, Button::Triangle) || Citrine.button_pressed?(1, Button::Triangle)
    use_24h = !use_24h
  end
  if Citrine.button_pressed?(0, Button::Square) || Citrine.button_pressed?(1, Button::Square)
    theme_idx = (theme_idx + 1) % 4
  end
  if Citrine.button_pressed?(0, Button::Circle) || Citrine.button_pressed?(1, Button::Circle)
    sw_running = !sw_running
  end
  if Citrine.button_pressed?(0, Button::R3) || Citrine.button_pressed?(0, Button::Select)
    sw_running = false
    sw_elapsed = 0.0_f32
  end

  rx = Citrine.get_analog(0, 2)
  ry = Citrine.get_analog(0, 3)
  if rx.abs > 0.15_f32
    cam_yaw += rx * dt * 1.8_f32
  elsif mode_idx == 4
    cam_yaw += dt * 0.18_f32
  end
  if ry.abs > 0.15_f32
    cam_pitch += ry * dt * 1.1_f32
    cam_pitch = 0.22_f32 if cam_pitch < 0.22_f32
    cam_pitch = 1.25_f32 if cam_pitch > 1.25_f32
  end

  if tz_idx == 0
    Citrine::Clock.use_bios_timezone!
  else
    Citrine::Clock.utc_offset_minutes = tz_preset_minutes(tz_idx, Citrine::Clock.bios_offset_minutes)
  end

  if Citrine::Clock.update(dt)
    tick_flash = 1.0_f32
  end

  c_pri = theme_primary(theme_idx)
  c_dim = theme_dim(theme_idx)
  c_border = Color.new(48_u8, 60_u8, 84_u8)
  c_muted = Color.new(132_u8, 146_u8, 174_u8)
  c_soft = Color.new(214_u8, 224_u8, 240_u8)

  Citrine.begin_drawing

  if mode_idx == 4
    solar_hr = Citrine::Clock.hour.to_f32 + (Citrine::Clock.minute.to_f32 / 60.0_f32)
    daylight = ((Math.cos((solar_hr - 12.0_f32) * (Math::PI.to_f32 / 12.0_f32)).to_f32) + 1.0_f32) * 0.5_f32
    Citrine.clear_background(Color.new(
      (10.0_f32 + daylight * 34.0_f32).to_i32.to_u8,
      (13.0_f32 + daylight * 62.0_f32).to_i32.to_u8,
      (24.0_f32 + daylight * 104.0_f32).to_i32.to_u8
    ))
  else
    Citrine.clear_background(Color.new(10_u8, 13_u8, 20_u8))
  end

  case mode_idx
  when 0
    render_mode_wall(theme_idx, tz_idx, smooth_sweep, use_24h, sw_running, sw_elapsed)
  when 1
    render_mode_digital(theme_idx, tz_idx, smooth_sweep, use_24h)
  when 2
    render_mode_polar(theme_idx, smooth_sweep, use_24h)
  when 3
    render_mode_binary(theme_idx)
  when 4
    render_mode_sundial_3d(theme_idx, smooth_sweep, use_24h, cam_yaw, cam_pitch)
  else
    render_mode_word_flip(theme_idx, tz_idx, use_24h, sw_running, sw_elapsed)
  end

  # Top Header Chrome (`y = 0..62`) & Bottom Controls Footer (`y = 416..448`)
  Citrine.draw_rectangle(0, 0, 640, 38, Color.new(14_u8, 18_u8, 28_u8))
  Citrine.draw_line(0, 38, 640, 38, c_pri)

  Citrine.draw_circle(18, 19, 4.0_f32 + tick_flash * 2.5_f32, tick_flash > 0.15_f32 ? Color::White : c_pri)
  Citrine.draw_text(mode_full_title(mode_idx), 32, 13, 11, Color::White)

  disp_hr = use_24h ? Citrine::Clock.hour : Citrine::Clock.hour_12
  mn = Citrine::Clock.minute
  sc = Citrine::Clock.second
  Citrine.draw_text("#{disp_hr // 10}#{disp_hr % 10}:#{mn // 10}#{mn % 10}:#{sc // 10}#{sc % 10}", 410, 12, 12, c_pri)
  Citrine.draw_text("#{tz_preset_label(tz_idx)}", 512, 13, 10, c_soft)
  Citrine.draw_text("#{Citrine.get_fps} FPS", 574, 13, 10, Color.new(80_u8, 232_u8, 136_u8))

  mi = 0
  while mi < 6
    tx = 12 + mi * 103
    is_sel = (mi == mode_idx)
    Citrine.draw_rectangle(tx, 42, 99, 18, is_sel ? c_dim : Color.new(15_u8, 19_u8, 28_u8))
    Citrine.draw_rectangle_lines(tx, 42, 99, 18, is_sel ? c_pri : c_border)
    Citrine.draw_text(mode_short_label(mi), tx + 8, 46, 9, is_sel ? Color::White : c_muted)
    mi += 1
  end

  Citrine.draw_rectangle(0, 416, 640, 32, Color.new(14_u8, 18_u8, 28_u8))
  Citrine.draw_line(0, 416, 640, 416, c_border)
  Citrine.draw_text("[L1/R1] Mode  [UP/DN] Zone  [X] Sweep/Tick  [TRI] 12/24H  [SQ] Theme  [O] Chrono", 18, 427, 10, c_soft)

  Citrine.end_drawing
end
