# Citrine PS2 Advanced Example 09: 3D Citrine::GL Blend Alchemy & GS ALPHA_1 Optical Lab
#
# Showcases:
# - True 3D perspective `Citrine::GL` immediate-mode pipeline with 16-deep 4x4 ModelView matrix stack
# - All 8 OpenGL topologies (`POINTS`, `LINES`, `LINE_STRIP`, `LINE_LOOP`, `TRIANGLES`, `TRIANGLE_STRIP`, `TRIANGLE_FAN`, `QUADS`)
# - PS2 GS `ALPHA_1` (`((A - B) * C >> 7) + D`) hardware RGB Additive, CMY Subtractive, `FIX` X-Ray,
#   `COLCLAMP=0` 8-bit modulo wrap interference, and Two-Pass `CULL_FRONT` -> `CULL_BACK` 3D stained glass!

require "citrine"
require "./src/config"
require "./src/sim/alchemy_world"
require "./src/render/alchemy_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  BlendAlchemy::Config::SCREEN_WIDTH,
  BlendAlchemy::Config::SCREEN_HEIGHT,
  "Citrine PS2 - 3D Citrine::GL Blend Alchemy & GS ALPHA_1 Lab"
)
Citrine.set_target_fps(BlendAlchemy::Config::TARGET_FPS)

world = BlendAlchemy::AlchemyWorld.new
renderer = BlendAlchemy::AlchemyRenderer.new

debug_puts "[SOAK] INIT GL3DBlendAlchemy CHAMBERS=4 PHOTONS=#{BlendAlchemy::Config::PHOTON_COUNT} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
