# Substepped Verlet Physics Solver orchestrating integration, spatial grid collisions,
# kinematic windmill blades, chamber/tube constraints, and numerical sanity checks.

require "../config"
require "./chamber"
require "./windmill"

module WindmillSim
  class VerletSolver
    getter frame_displacement_sum : Float32
    getter frame_moved_count : Int32
    getter nan_or_oob_count : Int32
    getter last_avg_speed : Float32

    def initialize
      @frame_displacement_sum = 0.0_f32
      @frame_moved_count = 0
      @nan_or_oob_count = 0
      @last_avg_speed = 0.0_f32
    end

    def step_frame(
      pool : Citrine::Physics::VerletPool,
      grid : Citrine::Physics::SpatialHashGrid,
      chamber : ChamberGeometry,
      windmill : WindmillRotor,
    )
      windmill.update_frame_speed

      substeps = Config::SUBSTEPS
      inv_sub = 1.0_f32 / substeps.to_f32
      dt_sq = inv_sub * inv_sub

      # Snapshot pre-frame positions via dist_moved baseline (cached SoA pointers)
      cap = pool.capacity
      pa = pool.active
      px = pool.x
      py = pool.y
      pox = pool.old_x
      poy = pool.old_y
      pdist = pool.dist_moved

      prev_dist_sum = 0.0_f32
      i = 0
      while i < cap
        if pa[i] != 0
          prev_dist_sum += pdist[i]
        end
        i += 1
      end

      s = 0
      while s < substeps
        omega_sub = windmill.advance_substep(inv_sub)

        # 1. Verlet integration (4-wide COP2/VU0 Macro Mode SIMD on PS2)
        pool.integrate_substep(
          dt_sq,
          0.0_f32,
          Config::GRAVITY_Y,
          Config::DAMPING,
          Config::MAX_SUBSTEP_VEL
        )

        # 2. O(N) Spatial Hash Grid rebuild & 3x3 ball-ball collisions (128-bit MMI + R5900 native)
        grid.step(pool, Config::BALL_RESPONSE)

        # 3. Batched Windmill hub & 4 rotating capsule blades + circular chamber & 45-deg chutes
        windmill.resolve_all(pool, omega_sub)
        chamber.resolve_all(pool)

        s += 1
      end

      pool.advance_ages

      # Compute frame motion telemetry & verify zero NaN / out-of-bounds escapes
      after_dist_sum = 0.0_f32
      moved = 0
      spd_sum = 0.0_f32
      active_n = 0

      j = 0
      while j < cap
        if pa[j] != 0
          active_n += 1
          bx = px[j]
          by = py[j]
          # NaN check (`bx != bx`) and generous playfield sanity envelope
          if bx != bx || by != by || bx < -120.0_f32 || bx > 760.0_f32 || by < -120.0_f32 || by > 600.0_f32
            @nan_or_oob_count += 1
          end

          vx = bx - pox[j]
          vy = by - poy[j]
          step_mag = vx.abs + vy.abs
          moved += 1 if step_mag > 0.02_f32
          spd_sum += step_mag * substeps.to_f32
          after_dist_sum += pdist[j]
        end
        j += 1
      end

      delta_d = after_dist_sum - prev_dist_sum
      @frame_displacement_sum = delta_d > 0.0_f32 ? delta_d : 0.0_f32
      @frame_moved_count = moved
      @last_avg_speed = active_n > 0 ? (spd_sum / active_n.to_f32) : 0.0_f32
    end
  end
end
