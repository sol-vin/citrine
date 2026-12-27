# Citrine PS2 Advanced Example 04: Classic Windows 95 "3D Pipes" Screensaver
#
# Showcases:
# - True PS2 GS 32-bit hardware Z-buffer (`ZBUF_1 PSMZ32`, `TEST_1 GEQUAL`) for overlapping 3D pipes
# - Hardware Gouraud-shaded metallic cylinders, 90-deg ball-joint elbows, & golden valve Easter eggs
# - Single-call incremental UCAB GIF DMA mesh submission (`Citrine.draw_batch_3d`) up to 5,000+ triangles
# - Autonomous infinite lattice growth & clean reset cycle with 0 B/frame steady-state heap churn
# - Real COP0 Count HH:MM:SS screensaver uptime clock, live FPS & EE% load, & DualShock 2 controls

require "citrine"
require "./src/config"
require "./src/sim/pipes_world"
require "./src/render/pipes_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  Pipes3DSim::Config::SCREEN_WIDTH,
  Pipes3DSim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Classic 3D Pipes Screensaver"
)
Citrine.set_target_fps(Pipes3DSim::Config::TARGET_FPS)

world = Pipes3DSim::PipesWorld.new
renderer = Pipes3DSim::PipesRenderer.new

debug_puts "[SOAK] INIT Win95Pipes3D GRID=#{Pipes3DSim::Config::GRID_X}x#{Pipes3DSim::Config::GRID_Y}x#{Pipes3DSim::Config::GRID_Z} MAX_TRIS=#{Pipes3DSim::Config::MAX_TRIS}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
