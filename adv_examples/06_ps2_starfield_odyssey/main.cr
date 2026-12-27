# Citrine PS2 Advanced Example 06: 3D Starfield Odyssey Screensaver
#
# Spruces up the classic Windows Starfield screensaver for maximum PS2 GS/EE usage:
# - 1,024 3D Doppler-shifted warp-streak stars with GS hardware additive blending
# - Hardware Z-buffered perspective-correct STQ 3D Planets (Gas Giants, Oceans, Lava Worlds)
# - Translucent tilted 3D Saturnian Ring Systems + Orbiting 3D Moons
# - Tumbling 3D Faceted Asteroids, Blazing Comets with Ion Tails, & Volumetric 3D Nebulae!

require "citrine"
require "./src/config"
require "./src/sim/starfield_textures"
require "./src/sim/starfield_world"
require "./src/render/starfield_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  StarfieldSim::Config::SCREEN_WIDTH,
  StarfieldSim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - 3D Starfield Odyssey Screensaver"
)
Citrine.set_target_fps(StarfieldSim::Config::TARGET_FPS)

textures = StarfieldSim::StarfieldTextures.new
world = StarfieldSim::StarfieldWorld.new
renderer = StarfieldSim::StarfieldRenderer.new

debug_puts "[SOAK] INIT StarfieldOdyssey3D STARS=#{StarfieldSim::Config::NUM_STARS} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world, textures)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
textures.free
Citrine.close_window
