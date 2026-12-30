require "./spec_helper"
require "../src/citrine/parser/dsl_parser"
require "../src/citrine/compiler/bytecode_compiler"
require "../src/stubs/citrine"
require "../src/stubs/citrine/rng"
require "../src/stubs/citrine/physics/verlet"
require "../examples/advanced/15_verlet_windmill_chamber/src/config"
require "../examples/advanced/15_verlet_windmill_chamber/src/physics/chamber"
require "../examples/advanced/15_verlet_windmill_chamber/src/physics/windmill"
require "../examples/advanced/15_verlet_windmill_chamber/src/physics/solver"
require "../examples/advanced/15_verlet_windmill_chamber/src/sim/ring_history"
require "../examples/advanced/15_verlet_windmill_chamber/src/sim/spawner"

describe "Citrine Fast Verlet Pool & Windmill Chamber Physics" do
  it "recycles VerletPool slots in O(1) without exceeding capacity" do
    pool = Citrine::Physics::VerletPool.new(4)
    begin
      s0 = pool.spawn(10.0_f32, 20.0_f32, 1.0_f32, 0.0_f32, 7.0_f32, 0)
      s1 = pool.spawn(30.0_f32, 20.0_f32, 0.0_f32, 1.0_f32, 7.0_f32, 1)
      s2 = pool.spawn(50.0_f32, 20.0_f32, 0.0_f32, 0.0_f32, 7.0_f32, 2)
      s3 = pool.spawn(70.0_f32, 20.0_f32, 0.0_f32, 0.0_f32, 7.0_f32, 3)
      s4 = pool.spawn(90.0_f32, 20.0_f32, 0.0_f32, 0.0_f32, 7.0_f32, 4)

      s0.should be >= 0
      s3.should be >= 0
      s4.should eq(-1)
      pool.full?.should be_true
      pool.active_count.should eq(4)

      pool.despawn(s1).should be_true
      pool.despawn(s1).should be_false
      pool.full?.should be_false
      pool.active_count.should eq(3)

      reused = pool.spawn(15.0_f32, 25.0_f32, 0.5_f32, 0.5_f32, 8.0_f32, 5)
      reused.should eq(s1)
      pool.active_count.should eq(4)
    ensure
      pool.free
    end
  end

  it "separates overlapping balls via SpatialHashGrid in O(N)" do
    pool = Citrine::Physics::VerletPool.new(8)
    grid = Citrine::Physics::SpatialHashGrid.new(16, 16, 24.0_f32, 8)
    begin
      a = pool.spawn(100.0_f32, 100.0_f32, 0.0_f32, 0.0_f32, 8.0_f32, 0)
      b = pool.spawn(106.0_f32, 100.0_f32, 0.0_f32, 0.0_f32, 8.0_f32, 1)

      6.times do
        grid.rebuild(pool)
        grid.resolve_collisions(pool, 0.9_f32)
      end

      dist = (pool.x[b] - pool.x[a]).abs
      dist.should be >= 15.5_f32
    ensure
      grid.free
      pool.free
    end
  end

  it "transfers kinematic tangential velocity from spinning windmill blades" do
    pool = Citrine::Physics::VerletPool.new(4)
    windmill = WindmillSim::WindmillRotor.new
    begin
      # Place a stationary ball directly ahead of blade 0's clockwise sweep (initial angle = 0.38 rad)
      target_ang = windmill.angle + 0.14_f32
      bx = windmill.cx + Math.cos(target_ang) * 70.0_f32
      by = windmill.cy + Math.sin(target_ang) * 70.0_f32
      idx = pool.spawn(bx, by, 0.0_f32, 0.0_f32, 8.0_f32, 0)

      # Spin blades across the ball
      25.times do
        omega_sub = windmill.advance_substep(0.25_f32)
        pool.integrate_substep(0.0625_f32, 0.0_f32, 0.0_f32, 1.0_f32, 10.0_f32)
        windmill.resolve_ball(pool, idx, omega_sub)
      end

      # Ball must have been swept and gained velocity
      pool.dist_moved[idx].should be > 5.0_f32
    ensure
      windmill.free
      pool.free
    end
  end

  it "runs full autonomous inlet -> windmill chamber -> offscreen outlet recycling loop" do
    pool = Citrine::Physics::VerletPool.new(WindmillSim::Config::POOL_CAPACITY)
    grid = Citrine::Physics::SpatialHashGrid.new(
      WindmillSim::Config::GRID_COLS,
      WindmillSim::Config::GRID_ROWS,
      WindmillSim::Config::GRID_CELL_SZ,
      WindmillSim::Config::POOL_CAPACITY,
      WindmillSim::Config::GRID_ORIGIN_X,
      WindmillSim::Config::GRID_ORIGIN_Y
    )
    chamber = WindmillSim::ChamberGeometry.new
    windmill = WindmillSim::WindmillRotor.new
    solver = WindmillSim::VerletSolver.new
    spawner = WindmillSim::BallSpawner.new(0xC172A1E5_u32)

    begin
      total_disp = 0.0_f64
      frames = 1200 # 20 simulated seconds at 60 FPS
      frames.times do |f|
        spawner.try_spawn(pool, chamber, f + 1)
        solver.step_frame(pool, grid, chamber, windmill)
        spawner.reap_exited(pool, chamber, f + 1)
        total_disp += solver.frame_displacement_sum.to_f64
        pool.active_count.should be <= WindmillSim::Config::POOL_CAPACITY
      end

      solver.nan_or_oob_count.should eq(0)
      spawner.total_spawned.should be > WindmillSim::Config::POOL_CAPACITY
      spawner.total_despawned.should be >= 10
      total_disp.should be > 10_000.0
    ensure
      windmill.free
      chamber.free
      grid.free
      pool.free
    end
  end

  it "compiles compound constant expressions and instance-method Citrine.spawn self-capture accurately" do
    src = <<-CR
      require "citrine"

      module ConstBox
        A = 140.0_f32
        B = 195.0_f32
        C = A + B - 12.0_f32
        MASK = (1 << 4) | 3
      end

      class Worker
        @ch : Citrine::Channel(Int32)
        def initialize
          @ch = Citrine::Channel(Int32).new(4)
        end
        def start
          Citrine.spawn do
            if v = @ch.try_receive
              debug_puts "got \#{v}"
            end
          end
        end
      end

      x = ConstBox::C
      m = ConstBox::MASK
      w = Worker.new
      w.start
    CR

    parser = Citrine::DslParser.new("const_and_spawn_test.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("const_and_spawn_test.cr")
    compiler.compile(prog)

    # ConstBox::C = 140 + 195 - 12 = 323.0_f32 must be in constant pool (NOT folded to 0!)
    has_323 = compiler.constants.any? { |c| c.type == Citrine::ConstType::Float32 && (c.float_val - 323.0_f32).abs < 0.01_f32 }
    has_323.should be_true

    # Spawned fiber inside Worker#start must capture `self` (argc == 1)
    fiber_fn = compiler.functions.find { |f| f.name.starts_with?("__fiber_") }
    fiber_fn.should_not be_nil
    fiber_fn.not_nil!.argc.should eq(1_u8)
  end
end
