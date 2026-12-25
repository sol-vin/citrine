require "citrine"
require "citrine/rng"

# 03 Entity Fibers - Citrine PS2
# Demonstrates: Cooperative multitasking with Citrine Fibers (Citrine.spawn),
# 25 independent coroutine state machines, dynamic screen-fitting grid layout,
# interactive DualShock 2 turbo boost / direction reverse / pause, and live lap telemetry.

MAX_ENTITIES = 25

COLORS = [
  Color::Red,
  Color::Orange,
  Color::Yellow,
  Color::Green,
  Color::Cyan,
  Color::Magenta,
]

module FiberWorld
  class_property paused : Bool = false
  class_property turbo : Bool = false
  class_property reverse_dir : Bool = false
end

class Entity
  property box_x : Int32
  property box_y : Int32
  property box_size : Int32
  property dot_x : Int32
  property dot_y : Int32
  property dot_radius : Int32
  property speed : Int32
  property corner : Int32
  property laps : Int32
  property color_idx : Int32

  def initialize(@box_x : Int32, @box_y : Int32, @box_size : Int32, @speed : Int32, @corner : Int32 = 0, @color_idx : Int32 = 0)
    @dot_radius = @box_size // 8
    pad = @dot_radius + 3
    min_x = @box_x + pad
    max_x = @box_x + @box_size - pad
    min_y = @box_y + pad
    max_y = @box_y + @box_size - pad

    case @corner
    when 0
      @dot_x = min_x
      @dot_y = min_y
    when 1
      @dot_x = max_x
      @dot_y = min_y
    when 2
      @dot_x = max_x
      @dot_y = max_y
    when 3
      @dot_x = min_x
      @dot_y = max_y
    else
      @dot_x = min_x
      @dot_y = min_y
      @corner = 0
    end

    @laps = 0
  end

  def update
    return if FiberWorld.paused

    step = FiberWorld.turbo ? (@speed * 2) : @speed
    pad = @dot_radius + 3
    min_x = @box_x + pad
    max_x = @box_x + @box_size - pad
    min_y = @box_y + pad
    max_y = @box_y + @box_size - pad

    if !FiberWorld.reverse_dir
      case @corner
      when 0
        @dot_x += step
        if @dot_x >= max_x
          @dot_x = max_x
          @corner = 1
        end
      when 1
        @dot_y += step
        if @dot_y >= max_y
          @dot_y = max_y
          @corner = 2
        end
      when 2
        @dot_x -= step
        if @dot_x <= min_x
          @dot_x = min_x
          @corner = 3
        end
      else
        @dot_y -= step
        if @dot_y <= min_y
          @dot_y = min_y
          @corner = 0
          @laps += 1
          @color_idx = (@color_idx + 1) % 6
        end
      end
    else
      case @corner
      when 0
        @dot_y += step
        if @dot_y >= max_y
          @dot_y = max_y
          @corner = 3
        end
      when 3
        @dot_x += step
        if @dot_x >= max_x
          @dot_x = max_x
          @corner = 2
        end
      when 2
        @dot_y -= step
        if @dot_y <= min_y
          @dot_y = min_y
          @corner = 1
        end
      else
        @dot_x -= step
        if @dot_x <= min_x
          @dot_x = min_x
          @corner = 0
          @laps += 1
          @color_idx = (@color_idx + 1) % 6
        end
      end
    end
  end
end

Citrine.init_window(640, 448, "03 Entity Fibers - Citrine PS2")
Citrine.set_target_fps(60)

screen_w = 640
screen_h = 448
margin_x = 16
margin_top = 42
margin_bottom = 38
spacing = 6

avail_w = screen_w - (margin_x * 2)
avail_h = screen_h - margin_top - margin_bottom

cols = 1
while cols * cols < MAX_ENTITIES
  cols += 1
end
rows = (MAX_ENTITIES + cols - 1) // cols

w_space = avail_w - ((cols - 1) * spacing)
h_space = avail_h - ((rows - 1) * spacing)
cand_w = w_space // cols
cand_h = h_space // rows
box_size = cand_w < cand_h ? cand_w : cand_h

total_grid_w = (cols * box_size) + ((cols - 1) * spacing)
total_grid_h = (rows * box_size) + ((rows - 1) * spacing)

origin_x = (screen_w - total_grid_w) // 2
origin_y = margin_top + (avail_h - total_grid_h) // 2

entities = [] of Entity
MAX_ENTITIES.times do |i|
  c = i % cols
  r = i // cols
  bx = origin_x + c * (box_size + spacing)
  by = origin_y + r * (box_size + spacing)
  spd = Citrine.rand(1, 4)
  corner = Citrine.rand(0, 3)
  color_idx = Citrine.rand(0, 5)
  entities << Entity.new(bx, by, box_size, spd, corner, color_idx)
end

entities.each do |e|
  Citrine.spawn do
    while true
      e.update
      Citrine.yield
    end
  end
end

BG_COLOR   = Color.new(10_u8, 14_u8, 22_u8, 255_u8)
FOOTER_COL = Color.new(18_u8, 24_u8, 38_u8, 255_u8)

Citrine.main_loop do
  pad = Citrine.player(0)
  FiberWorld.turbo = pad.button_down?(Button::Cross)
  if pad.button_pressed?(Button::Square)
    FiberWorld.reverse_dir = !FiberWorld.reverse_dir
  end
  if pad.button_pressed?(Button::Start)
    FiberWorld.paused = !FiberWorld.paused
  end

  total_laps = 0
  entities.each do |e|
    total_laps += e.laps
  end

  Citrine.begin_drawing
  Citrine.clear_background(BG_COLOR)

  # Header Bar
  Citrine.draw_rectangle(0, 0, 640, 34, Color::Blue)
  Citrine.draw_rectangle(0, 34, 640, 2, Color::White)
  Citrine.draw_text("CITRINE PS2: 25 COOPERATIVE FIBERS", 20, 9, 16, Color::White)
  Citrine.draw_text("TOTAL LAPS: #{total_laps}", 486, 12, 10, Color::Yellow)

  # Render each entity box, inner fill, lap counter, and orbiting dot
  entities.each do |e|
    col = COLORS[e.color_idx]
    Citrine.draw_rectangle(e.box_x, e.box_y, e.box_size, e.box_size, Color::DarkGray)
    Citrine.draw_rectangle(e.box_x + 1, e.box_y + 1, e.box_size - 2, e.box_size - 2, Color::Black)
    Citrine.draw_text(e.laps.to_s, e.box_x + (e.box_size // 2) - 4, e.box_y + (e.box_size // 2) - 4, 10, Color::White)
    Citrine.draw_circle(e.dot_x, e.dot_y, e.dot_radius, col)
  end

  # Footer Controls
  Citrine.draw_rectangle(0, 416, 640, 32, FOOTER_COL)
  mode_label = FiberWorld.paused ? "PAUSED" : (FiberWorld.turbo ? "2X TURBO" : "RUNNING")
  dir_label = FiberWorld.reverse_dir ? "CCW" : "CW"
  Citrine.draw_text("HOLD [X]: 2X TURBO  |  [SQUARE]: REVERSE (#{dir_label})  |  [START]: #{mode_label}", 34, 428, 10, Color::Cyan)

  Citrine.end_drawing
end

Citrine.close_window
