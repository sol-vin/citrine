# Citrine PS2 Example 11: Metaprogramming & Data-Oriented ECS Architecture
# Demonstrates Crystal AST macros, citrine_ecs! generated component structs & archetype masks,
# and fsm! finite-state-machine jump tables in an interactive multi-drone arena.

require "citrine"
require "citrine/inputmap"

# 1. Metaprogramming: Custom Crystal Macro for coordinate clamping
macro clamp_bound(val, min_v, max_v)
  if {{val}} < {{min_v}}
    {{min_v}}
  elsif {{val}} > {{max_v}}
    {{max_v}}
  else
    {{val}}
  end
end

# 2. Metaprogramming: citrine_ecs! generates typed value structs (Position, Velocity, Health, Renderable)
#    plus COMPONENT_* IDs, MASK_* archetype bitmasks, and TOTAL_COMPONENTS!
citrine_ecs! do
  component Position, x: Int32, y: Int32
  component Velocity, vx: Int32, vy: Int32
  component Health, hp: Int32, max_hp: Int32
  component Renderable, w: Int32, h: Int32, color: Int32
end

# 3. Metaprogramming: Declarative Finite State Machine
fsm PlayerAI, initial: :idle do
  state :idle
  state :moving
  state :attacking
end

input_map do
  action :attack, Button::Cross, port: 0
  action :respawn, Button::Triangle, port: 0
end

ACTOR_MASK = MASK_POSITION | MASK_VELOCITY | MASK_HEALTH | MASK_RENDERABLE

class EcsWorld
  getter masks : Array(Int32)
  getter positions : Array(Position)
  getter velocities : Array(Velocity)
  getter healths : Array(Health)
  getter visuals : Array(Renderable)

  def initialize
    @masks = [] of Int32
    @positions = [] of Position
    @velocities = [] of Velocity
    @healths = [] of Health
    @visuals = [] of Renderable
  end

  def spawn_actor(pos : Position, vel : Velocity, hp : Health, vis : Renderable) : Int32
    id = @masks.size
    @masks << ACTOR_MASK
    @positions << pos
    @velocities << vel
    @healths << hp
    @visuals << vis
    id
  end

  def count : Int32
    @masks.size
  end

  def reset_drones!
    i = 1
    while i < @masks.size
      @masks[i] = ACTOR_MASK
      @healths[i] = Health.new(80, 80)
      i += 1
    end
  end
end

Citrine.init_window(640, 448, "11 Metaprogramming & ECS - Citrine PS2")
Citrine.set_target_fps(60)

world = EcsWorld.new

# Entity 0: Player Hero
player_id = world.spawn_actor(
  Position.new(300, 220),
  Velocity.new(0, 0),
  Health.new(100, 100),
  Renderable.new(36, 36, Color::Green)
)

# Entities 1..4: Autonomous Patrol Drones
world.spawn_actor(Position.new(110, 90), Velocity.new(3, 2), Health.new(80, 80), Renderable.new(34, 24, Color::Red))
world.spawn_actor(Position.new(460, 110), Velocity.new(-3, 2), Health.new(80, 80), Renderable.new(34, 24, Color::Orange))
world.spawn_actor(Position.new(140, 290), Velocity.new(4, -2), Health.new(80, 80), Renderable.new(34, 24, Color::Magenta))
world.spawn_actor(Position.new(450, 280), Velocity.new(-2, -3), Health.new(80, 80), Renderable.new(34, 24, Color::Red))

player_ai_state = STATE_IDLE
attack_timer = 0
score = 0

BG_DARK   = Color.new(12_u8, 16_u8, 26_u8, 255_u8)
ARENA_BG  = Color.new(16_u8, 22_u8, 36_u8, 255_u8)
ARENA_BRD = Color.new(48_u8, 68_u8, 110_u8, 255_u8)

Citrine.main_loop do
  pad = Citrine.player(0)

  if Action.is_pressed?(Actions::Respawn) || pad.button_pressed?(Button::Triangle)
    world.reset_drones!
  end

  # 1. Input System -> updates Player Velocity component
  vx = 0
  vy = 0
  vx -= 4 if pad.button_down?(Button::Left)
  vx += 4 if pad.button_down?(Button::Right)
  vy -= 4 if pad.button_down?(Button::Up)
  vy += 4 if pad.button_down?(Button::Down)
  world.velocities[player_id] = Velocity.new(vx, vy)

  is_moving = (vx != 0 || vy != 0)
  just_attacked = false

  if Action.is_pressed?(Actions::Attack) || pad.button_pressed?(Button::Cross)
    player_ai_state = STATE_ATTACKING
    attack_timer = 14
    just_attacked = true
  elsif attack_timer > 0
    attack_timer -= 1
    player_ai_state = STATE_IDLE if attack_timer == 0
  elsif is_moving
    player_ai_state = STATE_MOVING
  else
    player_ai_state = STATE_IDLE
  end

  # 2. Movement & Arena Bounce System across all entities matching (MASK_POSITION | MASK_VELOCITY)
  move_query = MASK_POSITION | MASK_VELOCITY
  idx = 0
  while idx < world.count
    if (world.masks[idx] & move_query) == move_query
      p = world.positions[idx]
      v = world.velocities[idx]
      nx = p.x + v.vx
      ny = p.y + v.vy

      if idx == player_id
        nx = clamp_bound(nx, 36, 568)
        ny = clamp_bound(ny, 56, 326)
        world.positions[idx] = Position.new(nx, ny)
      else
        nvx = v.vx
        nvy = v.vy
        if nx < 36 || nx > 570
          nvx = -nvx
          nx = clamp_bound(nx, 36, 570)
        end
        if ny < 58 || ny > 336
          nvy = -nvy
          ny = clamp_bound(ny, 58, 336)
        end
        world.positions[idx] = Position.new(nx, ny)
        world.velocities[idx] = Velocity.new(nvx, nvy)
      end
    end
    idx += 1
  end

  # 3. Combat Pulse System (damages drones within 68px radius on Cross attack!)
  p_pos = world.positions[player_id]
  pcx = p_pos.x + 18
  pcy = p_pos.y + 18
  active_drones = 0
  idx = 1
  while idx < world.count
    if (world.masks[idx] & MASK_HEALTH) != 0
      active_drones += 1
      if just_attacked
        dp = world.positions[idx]
        dx = (dp.x + 17) - pcx
        dy = (dp.y + 12) - pcy
        if (dx * dx + dy * dy) <= 5600
          hp_comp = world.healths[idx]
          new_hp = hp_comp.hp - 40
          if new_hp <= 0
            world.masks[idx] = 0 # Deactivate destroyed drone entity!
            active_drones -= 1
            score += 100
          else
            world.healths[idx] = Health.new(new_hp, hp_comp.max_hp)
            score += 25
          end
        end
      end
    end
    idx += 1
  end

  # 4. Render System
  Citrine.begin_drawing
  Citrine.clear_background(BG_DARK)

  Citrine.draw_rectangle(0, 0, 640, 36, Color::Blue)
  Citrine.draw_text("CITRINE PS2: METAPROGRAMMING, ECS (#{TOTAL_COMPONENTS} COMPS) & FSM", 24, 10, 16, Color::White)

  # Arena Bounds
  Citrine.draw_rectangle(28, 48, 584, 320, ARENA_BG)
  Citrine.draw_rectangle_lines(28, 48, 584, 320, ARENA_BRD)

  # Render AI Drones matching (MASK_POSITION | MASK_RENDERABLE | MASK_HEALTH)
  render_query = MASK_POSITION | MASK_RENDERABLE | MASK_HEALTH
  idx = 1
  while idx < world.count
    if (world.masks[idx] & render_query) == render_query
      dp = world.positions[idx]
      dv = world.visuals[idx]
      dh = world.healths[idx]
      Citrine.draw_rectangle(dp.x, dp.y, dv.w, dv.h, dv.color)
      Citrine.draw_circle(dp.x + (dv.w // 2), dp.y + (dv.h // 2), 5, Color::Yellow)
      Citrine.draw_rectangle(dp.x, dp.y + dv.h + 4, dv.w, 5, Color::DarkGray)
      Citrine.draw_rectangle(dp.x, dp.y + dv.h + 4, (dh.hp * dv.w) // dh.max_hp, 5, Color::Green)
    end
    idx += 1
  end

  # Render Player Entity + FSM Attack Shockwave
  player_color = if player_ai_state == STATE_ATTACKING
                   Color::Yellow
                 elsif player_ai_state == STATE_MOVING
                   Color::Cyan
                 else
                   Color::Green
                 end

  Citrine.draw_rectangle(p_pos.x, p_pos.y, 36, 36, player_color)
  Citrine.draw_rectangle(p_pos.x + 4, p_pos.y + 4, 28, 28, Color::Black)
  Citrine.draw_rectangle(p_pos.x + 8, p_pos.y + 8, 20, 20, player_color)

  if player_ai_state == STATE_ATTACKING
    Citrine.draw_circle(pcx, pcy, 44, Color::Yellow)
    Citrine.draw_circle(pcx, pcy, 40, ARENA_BG)
    Citrine.draw_line(pcx - 52, pcy, pcx + 52, pcy, Color::Red)
    Citrine.draw_line(pcx, pcy - 52, pcx, pcy + 52, Color::Red)
  end

  # Footer HUD Card
  Citrine.draw_rectangle(28, 376, 584, 58, Color::DarkGray)
  Citrine.draw_rectangle(30, 378, 580, 54, Color::Black)

  state_label = if player_ai_state == STATE_ATTACKING
                  "ATTACKING"
                elsif player_ai_state == STATE_MOVING
                  "MOVING"
                else
                  "IDLE"
                end

  Citrine.draw_text("FSM: #{state_label}  |  DRONES ALIVE: #{active_drones}/4  |  SCORE: #{score}", 44, 388, 12, player_color)
  Citrine.draw_text("D-PAD: Move Hero   |   CROSS: Pulse Attack   |   TRIANGLE: Respawn Drones", 44, 412, 10, Color::White)

  Citrine.end_drawing
end

Citrine.close_window
