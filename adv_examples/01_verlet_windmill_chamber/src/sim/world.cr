# Top-level autonomous simulation coordinator owning physics, spawner, and telemetry subsystems.

require "../config"
require "../physics/chamber"
require "../physics/windmill"
require "../physics/solver"
require "./spawner"
require "./telemetry"
require "./clock"

module WindmillSim
  class World
    getter pool : Citrine::Physics::VerletPool
    getter grid : Citrine::Physics::SpatialHashGrid
    getter chamber : ChamberGeometry
    getter windmill : WindmillRotor
    getter solver : VerletSolver
    getter spawner : BallSpawner
    getter telemetry : SimTelemetry
    getter clock : SimClock
    getter frame_count : Int32

    def initialize(seed : UInt32 = 0_u32)
      eff_seed = seed == 0_u32 ? (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles) : seed
      eff_seed = 0xC172A1E5_u32 if eff_seed == 0_u32
      @pool = Citrine::Physics::VerletPool.new(Config::POOL_CAPACITY)
      @grid = Citrine::Physics::SpatialHashGrid.new(
        Config::GRID_COLS,
        Config::GRID_ROWS,
        Config::GRID_CELL_SZ,
        Config::POOL_CAPACITY,
        Config::GRID_ORIGIN_X,
        Config::GRID_ORIGIN_Y
      )
      @chamber = ChamberGeometry.new
      @windmill = WindmillRotor.new
      @solver = VerletSolver.new
      @spawner = BallSpawner.new(eff_seed)
      @telemetry = SimTelemetry.new
      @clock = SimClock.new
      @frame_count = 0

      # Seed initial hardware telemetry & spawn cooperative Telemetry Director fiber
      @telemetry.sample_hardware_memory
      @telemetry.start_director_fiber
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1

      # 1. Spawn new ball in NW inlet chute if pool slot free & spawn zone clear
      @spawner.try_spawn(@pool, @chamber, @frame_count)

      # 2. Substepped Verlet integration + spatial grid + windmill + chamber/tubes
      @solver.step_frame(@pool, @grid, @chamber, @windmill)

      # 3. Reap balls exiting down the SE offscreen outlet chute back to pool
      @spawner.reap_exited(@pool, @chamber, @frame_count)

      # 4. Accumulate motion stats & wake cooperative Telemetry Director on heartbeat cadence
      @telemetry.record_frame(
        @frame_count,
        @pool.active_count,
        @spawner.total_spawned,
        @spawner.total_despawned,
        @solver.frame_moved_count,
        @solver.frame_displacement_sum,
        @solver.nan_or_oob_count,
        @windmill.angle_degrees,
        @clock.elapsed_seconds,
        @clock.fps,
        @clock.ee_load_pct
      )
    end

    def shutdown
      @pool.free
      @grid.free
      @chamber.free
      @windmill.free
    end
  end
end
