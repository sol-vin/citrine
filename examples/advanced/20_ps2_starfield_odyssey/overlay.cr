# Dynamic COV1 Code Overlay Entrypoint for Adv Example 06: 3D Starfield Odyssey

require "citrine"
require "./src/config"
require "./src/sim/starfield_textures"
require "./src/sim/starfield_world"
require "./src/render/starfield_renderer"

overlay do
  textures : StarfieldSim::StarfieldTextures? = nil
  world : StarfieldSim::StarfieldWorld? = nil
  renderer : StarfieldSim::StarfieldRenderer? = nil

  init do |seed|
    textures = StarfieldSim::StarfieldTextures.new
    w = StarfieldSim::StarfieldWorld.new(seed)
    world = w
    renderer = StarfieldSim::StarfieldRenderer.new
    debug_puts "[OVL] INIT 06_ps2_starfield_odyssey SEED=#{w.initial_seed}"
  end

  step do
    if w = world
      w.step_frame
    end
  end

  draw do
    if (w = world) && (r = renderer) && (t = textures)
      r.draw(w, t)
      w.clock.end_work
    end
  end

  shutdown do
    if w = world
      w.free
    end
    if t = textures
      t.free
    end
    renderer = nil
    world = nil
    textures = nil
    debug_puts "[OVL] UNLOAD 06_ps2_starfield_odyssey"
  end
end
