# Autonomous Ball Spawner (NW Inlet Chute) & Offscreen Deleter (SE Outlet Chute)
# Maintains strict bounded pool occupancy by only spawning when a slot is free and the inlet mouth is clear.

require "../config"
require "../physics/chamber"

module WindmillSim
  class BallSpawner
    getter total_spawned : Int32
    getter total_despawned : Int32
    getter last_spawn_frame : Int32
    getter last_despawn_frame : Int32
    getter completed_lifetimes_sum : Int32

    @rng : Citrine::RNG::PRNG
    @cooldown : Int32
    @next_color : Int32

    def initialize(seed : UInt32 = 0xC172A1E5_u32)
      @rng = Citrine::RNG::PRNG.new(seed)
      @total_spawned = 0
      @total_despawned = 0
      @last_spawn_frame = 0
      @last_despawn_frame = 0
      @completed_lifetimes_sum = 0
      @cooldown = 0
      @next_color = 0
    end

    # Checks if any active ball is currently inside the spawn clearance circle near the NW inlet mouth.
    private def spawn_zone_clear?(pool : Citrine::Physics::VerletPool, sx : Float32, sy : Float32) : Bool
      cap = pool.capacity
      pa = pool.active
      px = pool.x
      py = pool.y
      clear_sq = Config::SPAWN_CLEARANCE_SQ
      i = 0
      while i < cap
        if pa[i] != 0
          dx = px[i] - sx
          dy = py[i] - sy
          return false if (dx * dx + dy * dy) < clear_sq
        end
        i += 1
      end
      true
    end

    # Attempts to spawn a new ball at the top of the NW 45-deg inlet chute if pool has capacity.
    def try_spawn(pool : Citrine::Physics::VerletPool, chamber : ChamberGeometry, frame : Int32) : Bool
      if @cooldown > 0
        @cooldown -= 1
        return false
      end
      return false if pool.full?

      s2 = Config::INV_SQRT2
      # Randomize slight lateral offset across the 45-deg inlet chute for chaotic mixing
      lat_jit = (@rng.next_float - 0.5_f32) * 20.0_f32
      u_pos = Config::SPAWN_U_POS - @rng.next_float * 8.0_f32

      sx = chamber.cx - u_pos * s2 + lat_jit * s2
      sy = chamber.cy - u_pos * s2 - lat_jit * s2
      return false unless spawn_zone_clear?(pool, sx, sy)

      rad = Config::BALL_RADIUS_MIN + @rng.next_float * (Config::BALL_RADIUS_MAX - Config::BALL_RADIUS_MIN)
      # Initial velocity nudging ball down the 45-deg inlet chute toward chamber center
      init_speed = 0.55_f32 + @rng.next_float * 0.35_f32
      vx = init_speed * s2 + (@rng.next_float - 0.5_f32) * 0.15_f32
      vy = init_speed * s2 + (@rng.next_float - 0.5_f32) * 0.15_f32

      slot = pool.spawn(sx, sy, vx, vy, rad, @next_color)
      if slot >= 0
        @total_spawned += 1
        @last_spawn_frame = frame
        @next_color = (@next_color + 1) % 6
        @cooldown = Config::SPAWN_INTERVAL_FRAMES
        return true
      end
      false
    end

    # Deletes balls that have exited down the SE 45-deg outlet chute past the offscreen boundary,
    # returning their slots to `pool` so fresh balls can spawn.
    def reap_exited(pool : Citrine::Physics::VerletPool, chamber : ChamberGeometry, frame : Int32) : Int32
      despawned_now = 0
      cap = pool.capacity
      pa = pool.active
      px = pool.x
      py = pool.y
      ages = pool.age_frames
      cx = chamber.cx
      cy = chamber.cy
      s2 = Config::INV_SQRT2
      limit_u = Config::DESPAWN_MARGIN_U

      i = 0
      while i < cap
        if pa[i] != 0
          bx = px[i]
          by = py[i]
          u_out = ((bx - cx) + (by - cy)) * s2
          if u_out > limit_u || bx > 656.0_f32 || by > 464.0_f32
            @completed_lifetimes_sum += ages[i]
            if pool.despawn(i)
              @total_despawned += 1
              @last_despawn_frame = frame
              despawned_now += 1
            end
          end
        end
        i += 1
      end
      despawned_now
    end
  end
end
