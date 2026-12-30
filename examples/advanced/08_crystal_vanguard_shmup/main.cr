require "citrine"
require "citrine/audio"
require "citrine/rng"
require "citrine/inputmap"

# ==============================================================================
# Advanced 08 — Crystal Vanguard Arcade Shmup (`examples/advanced/08_crystal_vanguard_shmup`)
# ==============================================================================
# Demonstrates idiomatic Crystal + Citrine PS2 SDK working in harmony:
# - Polymorphic OOP hierarchy (`Enemy` -> `ScoutEnemy`, `InterceptorEnemy`, `DreadnoughtEnemy`)
# - Generic `RingFeed(T)` combat event log, value `struct` bullets/sparks/stars, and `enum` game phases
# - Cooperative `Citrine.spawn` Wave Director fiber + `Channel(Int32)` spawn dispatch
# - DualShock 2 Left Analog Stick + D-Pad piloting, auto-fire (`Cross`), Nova Bomb (`Circle`), & Rumble
# - Hardware SPU2 `.vag` ADPCM polyphonic sound effects (`laser.vag`, `boom.vag`)

Citrine.bake_spu2_sound "assets/laser.vag", "laser.vag"
Citrine.bake_spu2_sound "assets/boom.vag", "boom.vag"

input_map do
  action :fire_laser, Button::Cross, port: 0
  action :nova_bomb, Button::Circle, port: 0
  action :restart_game, Button::Start, port: 0
end

enum GamePhase
  Playing
  GameOver
end

# Generic bounded ring log showcasing Crystal generics in real gameplay
class RingFeed(T)
  getter items : Array(T)
  getter capacity : Int32

  def initialize(@capacity : Int32 = 3)
    @items = [] of T
  end

  def push(val : T)
    if @items.size >= @capacity
      @items.delete_at(0)
    end
    @items << val
  end

  def clear
    @items.clear
  end
end

struct StarDot
  property x : Int32
  property y : Int32
  property speed : Int32
  property bright : Bool

  def initialize(@x : Int32, @y : Int32, @speed : Int32, @bright : Bool)
  end
end

struct LaserBolt
  property x : Int32
  property y : Int32
  property vy : Int32
  property friendly : Bool
  property active : Bool

  def initialize(@x : Int32 = 0, @y : Int32 = 0, @vy : Int32 = -10, @friendly : Bool = true, @active : Bool = false)
  end
end

struct Spark
  property x : Int32
  property y : Int32
  property vx : Int32
  property vy : Int32
  property ttl : Int32
  property color : Int32

  def initialize(@x : Int32 = 0, @y : Int32 = 0, @vx : Int32 = 0, @vy : Int32 = 0, @ttl : Int32 = 0, @color : Int32 = Color::Yellow)
  end
end

abstract class Enemy
  property x : Int32
  property y : Int32
  property hp : Int32
  property radius : Int32
  property points : Int32
  property tick : Int32
  property alive : Bool

  def initialize(@x : Int32, @y : Int32, @hp : Int32, @radius : Int32, @points : Int32)
    @tick = 0
    @alive = true
  end

  def step(player_x : Int32)
    @tick += 1
  end

  def render
  end
end

class ScoutEnemy < Enemy
  def initialize(x : Int32, y : Int32)
    super(x, y, 1, 13, 100)
  end

  def step(player_x : Int32)
    super(player_x)
    @y += 3
    @x += ((@tick % 40) < 20) ? 2 : -2
    @alive = false if @y > 430
  end

  def render
    Citrine.draw_triangle(@x, @y + 13, @x - 13, @y - 11, @x + 13, @y - 11, Color::Red)
    Citrine.draw_circle(@x, @y - 2, 4, Color::Yellow)
  end
end

class InterceptorEnemy < Enemy
  def initialize(x : Int32, y : Int32)
    super(x, y, 2, 15, 250)
  end

  def step(player_x : Int32)
    super(player_x)
    @y += 2
    if @x < player_x - 4
      @x += 2
    elsif @x > player_x + 4
      @x -= 2
    end
    @alive = false if @y > 430
  end

  def render
    Citrine.draw_quad(@x, @y - 14, @x + 15, @y, @x, @y + 14, @x - 15, @y, Color::Magenta)
    Citrine.draw_circle(@x, @y, 5, Color::Cyan)
  end
end

class DreadnoughtEnemy < Enemy
  def initialize(x : Int32, y : Int32)
    super(x, y, 5, 22, 600)
  end

  def step(player_x : Int32)
    super(player_x)
    @y += 1
    @alive = false if @y > 436
  end

  def render
    Citrine.draw_rectangle(@x - 22, @y - 14, 44, 28, Color::Orange)
    Citrine.draw_rectangle(@x - 16, @y - 10, 32, 20, Color::Black)
    Citrine.draw_rectangle(@x - 12, @y - 6, (@hp * 24) // 5, 12, Color::Red)
  end
end

Citrine.init_window(640, 448, "20 Crystal Vanguard - PS2 Arcade Starfighter")
Citrine.set_target_fps(60)

laser_sfx = Citrine::Audio::Sound.load("laser.vag")
boom_sfx = Citrine::Audio::Sound.load("boom.vag")

SPACE_BG = Color.new(6_u8, 8_u8, 18_u8, 255_u8)
HUD_BG   = Color.new(14_u8, 20_u8, 36_u8, 240_u8)
HUD_LINE = Color.new(54_u8, 82_u8, 136_u8, 255_u8)

# Pre-allocate parallax starfield, bullet pool, and explosion spark pool
stars = [] of StarDot
28.times do |i|
  sx = 24 + ((i * 97) % 592)
  sy = 42 + ((i * 67) % 368)
  spd = 1 + (i % 3)
  stars << StarDot.new(sx, sy, spd, spd == 3)
end

bullets = Array(LaserBolt).new(24) { LaserBolt.new }
sparks = Array(Spark).new(24) { Spark.new }
enemies = [] of Enemy
feed = RingFeed(String).new(2)
feed.push("SECTOR ALPHA CLEAR FOR LAUNCH")

# Cooperative Wave Director Fiber communicating over a CSP Channel!
wave_chan = Citrine::Channel(Int32).new(8)
Citrine.spawn do
  wave_step = 0
  while true
    cadence = 34
    c = 0
    while c < cadence
      Citrine.yield
      c += 1
    end
    if wave_chan.count < wave_chan.capacity
      wave_chan.send(wave_step)
    end
    wave_step += 1
  end
end

phase = GamePhase::Playing
ship_x = 320
ship_y = 368
shields = 3
nova_bombs = 2
score = 0
wave_num = 1
combo = 0
fire_cd = 0
rumble_ttl = 0
invuln_ttl = 0
spark_cursor = 0

Citrine.main_loop do
  pad = Citrine.player(0)

  # Decay DualShock 2 rumble & temporary hit invulnerability
  if rumble_ttl > 0
    rumble_ttl -= 1
    Citrine.set_rumble(0, 0_u8, 0_u8) if rumble_ttl == 0
  end
  invuln_ttl -= 1 if invuln_ttl > 0
  fire_cd -= 1 if fire_cd > 0

  # Scroll parallax starfield
  s_idx = 0
  while s_idx < stars.size
    st = stars[s_idx]
    ny = st.y + st.speed
    ny = 40 if ny > 408
    stars[s_idx] = StarDot.new(st.x, ny, st.speed, st.bright)
    s_idx += 1
  end

  if phase == GamePhase::GameOver
    if Action.is_pressed?(Actions::RestartGame) || pad.button_pressed?(Button::Start) || pad.button_pressed?(Button::Cross)
      phase = GamePhase::Playing
      ship_x = 320
      ship_y = 368
      shields = 3
      nova_bombs = 2
      score = 0
      wave_num = 1
      combo = 0
      enemies.clear
      feed.clear
      feed.push("RELAUNCHED VANGUARD MK-II")
    end
  else
    # 1. DualShock 2 Analog + D-Pad Piloting
    lx = Citrine.get_analog(0, 0)
    ly = Citrine.get_analog(0, 1)
    dx = (lx.abs > 0.18_f32) ? (lx * 6.0_f32).to_i32 : 0
    dy = (ly.abs > 0.18_f32) ? (ly * 5.0_f32).to_i32 : 0
    dx -= 5 if pad.button_down?(Button::Left)
    dx += 5 if pad.button_down?(Button::Right)
    dy -= 4 if pad.button_down?(Button::Up)
    dy += 4 if pad.button_down?(Button::Down)

    ship_x = (ship_x + dx).clamp(36, 604)
    ship_y = (ship_y + dy).clamp(96, 392)

    # 2. Twin Plasma Cannons (Cross held)
    if (Action.is_down?(Actions::FireLaser) || pad.button_down?(Button::Cross)) && fire_cd == 0
      spawned_pair = 0
      b_i = 0
      while b_i < bullets.size && spawned_pair < 2
        if !bullets[b_i].active
          ox = (spawned_pair == 0) ? -10 : 10
          bullets[b_i] = LaserBolt.new(ship_x + ox, ship_y - 14, -11, true, true)
          spawned_pair += 1
        end
        b_i += 1
      end
      fire_cd = 7
      laser_sfx.play if laser_sfx.valid?
    end

    # 3. Nova Smart-Bomb (Circle pressed)
    if (Action.is_pressed?(Actions::NovaBomb) || pad.button_pressed?(Button::Circle)) && nova_bombs > 0
      nova_bombs -= 1
      cleared = 0
      enemies.each do |en|
        if en.alive
          en.alive = false
          score += en.points
          cleared += 1
        end
      end
      feed.push("NOVA DETONATED (+#{cleared} HOSTILES)")
      boom_sfx.play if boom_sfx.valid?
      Citrine.set_rumble(0, 220_u8, 255_u8)
      rumble_ttl = 14
    end

    # 4. Drain Wave Director Fiber Channel -> Spawn Polymorphic Enemy Squadron
    while step_token = wave_chan.try_receive
      if enemies.size < 14
        spawn_x = 64 + ((step_token * 137) % 512)
        kind = step_token % 6
        if kind == 5
          enemies << DreadnoughtEnemy.new(spawn_x, 48)
        elsif kind == 2 || kind == 4
          enemies << InterceptorEnemy.new(spawn_x, 48)
        else
          enemies << ScoutEnemy.new(spawn_x, 48)
        end
        if step_token > 0 && (step_token % 12) == 0
          wave_num += 1
          feed.push("WAVE #{wave_num} ENGAGED!")
        end
      end
    end

    # 5. Step Laser Bolts & Resolve Collisions
    b_i = 0
    while b_i < bullets.size
      blt = bullets[b_i]
      if blt.active
        ny = blt.y + blt.vy
        if ny < 36 || ny > 414
          bullets[b_i] = LaserBolt.new
        else
          hit_any = false
          enemies.each do |en|
            if !hit_any && en.alive
              ex_d = (blt.x - en.x).abs
              ey_d = (ny - en.y).abs
              if ex_d <= en.radius + 4 && ey_d <= en.radius + 6
                hit_any = true
                en.hp -= 1
                if en.hp <= 0
                  en.alive = false
                  combo += 1
                  pts = en.points + (combo * 15)
                  score += pts
                  boom_sfx.play if boom_sfx.valid?
                  4.times do |k|
                    svx = (k < 2 ? -3 : 3)
                    svy = (k.even? ? -3 : 3)
                    sparks[spark_cursor] = Spark.new(en.x, en.y, svx, svy, 14, Color::Yellow)
                    spark_cursor = (spark_cursor + 1) % sparks.size
                  end
                end
              end
            end
          end
          bullets[b_i] = hit_any ? LaserBolt.new : LaserBolt.new(blt.x, ny, blt.vy, true, true)
        end
      end
      b_i += 1
    end

    # 6. Step Polymorphic Enemies & Check Hull Collisions
    enemies.each do |en|
      if en.alive
        en.step(ship_x)
        if en.alive && invuln_ttl == 0
          if (en.x - ship_x).abs <= (en.radius + 12) && (en.y - ship_y).abs <= (en.radius + 12)
            en.alive = false
            shields -= 1
            combo = 0
            invuln_ttl = 50
            Citrine.set_rumble(0, 200_u8, 200_u8)
            rumble_ttl = 12
            boom_sfx.play if boom_sfx.valid?
            if shields <= 0
              phase = GamePhase::GameOver
              feed.push("HULL BREACH - PRESS START")
            else
              feed.push("SHIELD HIT! (#{shields} REMAINING)")
            end
          end
        end
      end
    end
    enemies.reject! { |en| !en.alive }
  end

  # Step Explosion Sparks
  sp_i = 0
  while sp_i < sparks.size
    sp = sparks[sp_i]
    if sp.ttl > 0
      sparks[sp_i] = Spark.new(sp.x + sp.vx, sp.y + sp.vy, sp.vx, sp.vy, sp.ttl - 1, sp.color)
    end
    sp_i += 1
  end

  # =========================================================================
  # Render 60 FPS Arcade Frame
  # =========================================================================
  Citrine.begin_drawing
  Citrine.clear_background(SPACE_BG)

  # Parallax Starfield
  stars.each do |st|
    Citrine.draw_rectangle(st.x, st.y, 2, st.bright ? 3 : 2, st.bright ? Color::Cyan : Color::Gray)
  end

  # Laser Bolts
  bullets.each do |blt|
    if blt.active
      Citrine.draw_rectangle(blt.x - 1, blt.y - 6, 3, 12, Color::Cyan)
    end
  end

  # Polymorphic Enemy Squadron
  enemies.each(&.render)

  # Explosion Sparks
  sparks.each do |sp|
    if sp.ttl > 0
      Citrine.draw_circle(sp.x, sp.y, 3, sp.color)
    end
  end

  # Vanguard Starfighter Chassis (blinks during post-hit invulnerability)
  if phase == GamePhase::Playing && (invuln_ttl % 6) < 4
    Citrine.draw_triangle(ship_x, ship_y - 18, ship_x - 16, ship_y + 14, ship_x + 16, ship_y + 14, Color::Cyan)
    Citrine.draw_triangle(ship_x, ship_y - 8, ship_x - 7, ship_y + 10, ship_x + 7, ship_y + 10, Color::White)
    Citrine.draw_circle(ship_x, ship_y + 16, 4, Color::Orange)
  end

  # Top Tactical HUD
  Citrine.draw_rectangle(0, 0, 640, 38, HUD_BG)
  Citrine.draw_line(0, 38, 640, 38, HUD_LINE)
  Citrine.draw_text("SCORE: #{score}", 18, 12, 14, Color::Yellow)
  Citrine.draw_text("WAVE #{wave_num}  (x#{combo})", 244, 12, 14, Color::Cyan)
  Citrine.draw_text("SHIELDS: #{shields}   NOVA: #{nova_bombs}", 438, 14, 10, shields > 1 ? Color::Green : Color::Red)

  if phase == GamePhase::GameOver
    Citrine.draw_rectangle(140, 168, 360, 104, HUD_BG)
    Citrine.draw_rectangle_lines(140, 168, 360, 104, Color::Red)
    Citrine.draw_text("MISSION TERMINATED", 198, 188, 16, Color::Red)
    Citrine.draw_text("FINAL SCORE: #{score}   (WAVE #{wave_num})", 194, 218, 10, Color::Yellow)
    Citrine.draw_text("PRESS [START] OR [CROSS] TO RELAUNCH", 178, 244, 10, Color::White)
  end

  # Bottom Comms Feed & Controls Bar
  Citrine.draw_rectangle(0, 412, 640, 36, HUD_BG)
  Citrine.draw_line(0, 412, 640, 412, HUD_LINE)
  last_msg = feed.items.empty? ? "READY" : feed.items.last
  Citrine.draw_text(last_msg, 18, 424, 10, Color::Green)
  Citrine.draw_text("STICK/DPAD: Move  |  HOLD [X]: Fire  |  [O]: Nova", 334, 424, 10, Color::LightGray)

  Citrine.end_drawing
end

Citrine.close_window
