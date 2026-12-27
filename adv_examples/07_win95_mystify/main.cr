# Citrine PS2 Advanced Example 07: Classic Windows 95 "Mystify Your Mind" Screensaver
#
# Showcases:
# - GS Hardware Additive Blending (`Citrine.set_blend_mode(2)`) over 24-deep phosphor polygon trails
# - Smooth HSV harmonic color cycling seeded from PS2 Real-Time Clock & hardware entropy
# - Live toggle / auto-cycle between Classic 2D Phosphor Wireframe and 3D Neon Depth-Ribbon Tunnel!

require "citrine"
require "./src/config"
require "./src/sim/mystify_world"
require "./src/render/mystify_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  MystifySim::Config::SCREEN_WIDTH,
  MystifySim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Classic Windows 95 Mystify Screensaver"
)
Citrine.set_target_fps(MystifySim::Config::TARGET_FPS)

world = MystifySim::MystifyWorld.new
renderer = MystifySim::MystifyRenderer.new

debug_puts "[SOAK] INIT Win95Mystify POLYS=#{world.active_polys} VERTS=#{world.vert_count} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
