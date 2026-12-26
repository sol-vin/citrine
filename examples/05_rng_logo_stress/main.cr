require "citrine"
require "citrine/inputmap"
require "citrine/rng"
require "citrine/rng/secure"

# 05 Hardware Entropy RNG Multi-Logo Stress - Citrine PS2
# Demonstrates:
# - Hardware COP0/V-Blank entropy harvesting (Citrine::RNG::Secure.harvest_entropy)
# - Godot-style InputMap actions (Cross: +1 logo, R1: +10 logos, Triangle: reset)
# - Zero-churn 128-object bouncing logo stress test on Sony GS

input_map do
  action :spawn_one, Button::Cross, port: 0
  action :spawn_ten, Button::R1, port: 0
  action :reset, Button::Triangle, port: 0
end

LOGO_COLORS = [
  Color::Red,
  Color::Green,
  Color::Blue,
  Color::Yellow,
  Color::Cyan,
  Color::Magenta,
]

class BouncingLogo
  property pos_x : Int32
  property pos_y : Int32
  property vel_x : Int32
  property vel_y : Int32
  property text_color_idx : Int32
  property bg_color_idx : Int32

  def initialize(@pos_x : Int32, @pos_y : Int32, @vel_x : Int32, @vel_y : Int32, @text_color_idx : Int32, @bg_color_idx : Int32)
  end

  def update(rng : Citrine::RNG::PRNG)
    @pos_x += @vel_x
    @pos_y += @vel_y

    bounced = false
    if @pos_x <= 10
      @pos_x = 10
      @vel_x = -@vel_x
      bounced = true
    elsif @pos_x >= 430
      @pos_x = 430
      @vel_x = -@vel_x
      bounced = true
    end

    if @pos_y <= 10
      @pos_y = 10
      @vel_y = -@vel_y
      bounced = true
    elsif @pos_y >= 360
      @pos_y = 360
      @vel_y = -@vel_y
      bounced = true
    end

    if bounced
      @text_color_idx = (@text_color_idx + rng.rand(1, 5)) % 6
      @bg_color_idx = (@text_color_idx + rng.rand(1, 5)) % 6
    end
  end
end

def spawn_random_logo(rng : Citrine::RNG::PRNG) : BouncingLogo
  rx = rng.rand(40, 400)
  ry = rng.rand(40, 320)
  sx = rng.rand(4, 7)
  sy = rng.rand(3, 6)
  dir_x = (((rng.next_u32 >> 16) & 1) == 0 ? -1 : 1) * sx
  dir_y = (((rng.next_u32 >> 24) & 1) == 0 ? -1 : 1) * sy
  rt_col = rng.rand(0, 5)
  rbg_col = (rt_col + rng.rand(1, 5)) % 6
  BouncingLogo.new(rx, ry, dir_x, dir_y, rt_col, rbg_col)
end

Citrine.init_window(640, 448, "05 RNG Multi-Logo Stress - Citrine PS2")
Citrine.set_target_fps(60)

entropy = Citrine::RNG::Secure.harvest_entropy
rng = Citrine::RNG::PRNG.new(entropy)
logos = [] of BouncingLogo
logos << BouncingLogo.new(240, 200, 7, 6, 3, 2)

Citrine.main_loop do
  pad = Citrine.player(0)

  if (Action.is_pressed?(Actions::SpawnOne) || pad.button_pressed?(Button::Cross)) && logos.size < 128
    puts "[CITRINE] Button Cross (X) pressed!"
    logos << spawn_random_logo(rng)
  end

  if (Action.is_pressed?(Actions::SpawnTen) || pad.button_pressed?(Button::R1)) && logos.size < 128
    puts "[CITRINE] Button R1 pressed!"
    10.times do
      logos << spawn_random_logo(rng) if logos.size < 128
    end
  end

  if Action.is_pressed?(Actions::Reset) || pad.button_pressed?(Button::Triangle)
    puts "[CITRINE] Button Triangle pressed!"
    while logos.size > 1
      logos.pop
    end
  end

  logos.each { |logo| logo.update(rng) }

  Citrine.begin_drawing
  Citrine.clear_background(Color::Black)

  # Screen border
  Citrine.draw_rectangle(0, 0, 640, 6, Color::Gray)
  Citrine.draw_rectangle(0, 442, 640, 6, Color::Gray)
  Citrine.draw_rectangle(0, 0, 6, 448, Color::Gray)
  Citrine.draw_rectangle(634, 0, 6, 448, Color::Gray)

  logos.each do |logo|
    px = logo.pos_x
    py = logo.pos_y
    bg_col = LOGO_COLORS[logo.bg_color_idx]
    txt_col = LOGO_COLORS[logo.text_color_idx]

    Citrine.draw_rectangle(px, py, 190, 44, bg_col)
    Citrine.draw_rectangle(px + 2, py + 2, 186, 40, Color::Black)
    Citrine.draw_rectangle(px + 4, py + 4, 182, 36, bg_col)
    Citrine.draw_text("CITRINE RNG!", px + 16, py + 12, 20, txt_col)
  end

  Citrine.draw_text("LOGOS: #{logos.size} | CROSS: +1 | R1: +10 | TRIANGLE: RESET", 42, 420, 14, Color::Yellow)
  Citrine.end_drawing
end

Citrine.close_window
