# Citrine PS2 Advanced Stress Example 01: Autonomous Verlet Windmill Chamber
#
# Multi-file long-run engine & memory-integrity stress test:
# - High-speed SoA Verlet physics (`citrine/physics/verlet`) with 4 substeps/frame & spatial hash grid
# - Central circular chamber (R = 140) with spinning 4-blade kinematic windmill
# - Diagonal 45-deg NW inlet chute (spawns balls under gravity) & SE outlet chute (deletes balls offscreen)
# - Bounded 48-ball pool with O(1) slot recycling & continuous motion verification
# - Exercises all 4 Citrine memory tiers:
#     Tier 1: Per-frame Scratch Pool (HUD string interpolation rewound every V-Blank)
#     Tier 2: VM Context Arena (`Citrine.make_vm_context(:telemetry_digest)`)
#     Tier 3: Explicit Atomic `Pointer(Float32)` / `Pointer(Int32)` SoA physics buffers
#     Tier 4: Managed GC Heap (Crystal classes, generic `RingHistory(T)`, `Channel(Int32)`, cooperative fiber)

require "citrine"
require "citrine/rng"
require "citrine/physics/verlet"
require "./src/config"
require "./src/sim/world"
require "./src/render/chamber_renderer"
require "./src/render/hud_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  WindmillSim::Config::SCREEN_WIDTH,
  WindmillSim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Verlet Windmill Chamber Soak Test"
)
Citrine.set_target_fps(WindmillSim::Config::TARGET_FPS)

world = WindmillSim::World.new
chamber_renderer = WindmillSim::ChamberRenderer.new(world.chamber)
hud_renderer = WindmillSim::HudRenderer.new

debug_puts "[SOAK] INIT VerletWindmillChamber POOL=#{WindmillSim::Config::POOL_CAPACITY} SUBSTEPS=#{WindmillSim::Config::SUBSTEPS}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  chamber_renderer.draw(world)
  hud_renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

chamber_renderer.free
world.shutdown
Citrine.close_window
