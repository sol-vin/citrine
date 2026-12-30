# Citrine PS2 Advanced Example 03: Massive 2,048+ Particle 3D VU0 Nova
#
# Showcases:
# - 4-wide COP2 / VU0 Macro Mode 3D force-field particle integration (`VU0.particle_step_3d`)
# - True PS2 GS Hardware Additive Alpha Blending (`ALPHA_1 = 0x48`, `PRIM = 0x46`)
# - Direct UCAB GIF DMA sprite flusher (`VU0.flush_particles_3d`) emitting 2,048-4,096 glowing 3D sprites
# - 4 choreographed force regimes (Volcanic Fountain, Twin Attractors, Cyber Vortex, Supernova Shock)
# - Real COP0 Count HH:MM:SS hardware clock, live FPS & EE% load, and 0 B/frame heap leak architecture

require "citrine"
require "./src/config"
require "./src/sim/nova_world"
require "./src/render/nova_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  ParticleNova::Config::SCREEN_WIDTH,
  ParticleNova::Config::SCREEN_HEIGHT,
  "Citrine PS2 - VU0 3D Particle Nova"
)
Citrine.set_target_fps(ParticleNova::Config::TARGET_FPS)

world = ParticleNova::NovaWorld.new
renderer = ParticleNova::NovaRenderer.new

debug_puts "[SOAK] INIT ParticleNova3D PARTS=#{ParticleNova::Config::DEFAULT_PARTICLES} MAX=#{ParticleNova::Config::MAX_PARTICLES}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
