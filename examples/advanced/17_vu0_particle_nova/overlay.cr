# Dynamic COV1 Code Overlay Entrypoint for Adv Example 03: VU0 3D Particle Nova

require "citrine"
require "./src/config"
require "./src/sim/nova_world"
require "./src/render/nova_renderer"

overlay do
  world : ParticleNova::NovaWorld? = nil
  renderer : ParticleNova::NovaRenderer? = nil

  init do |seed|
    world = ParticleNova::NovaWorld.new(seed)
    renderer = ParticleNova::NovaRenderer.new
    debug_puts "[OVL] INIT 03_vu0_particle_nova SEED=#{seed}"
  end

  step do
    if w = world
      w.step_frame
    end
  end

  draw do
    if (w = world) && (r = renderer)
      r.draw(w)
      w.clock.end_work
    end
  end

  shutdown do
    if w = world
      w.free
    end
    renderer = nil
    world = nil
    debug_puts "[OVL] UNLOAD 03_vu0_particle_nova"
  end
end
