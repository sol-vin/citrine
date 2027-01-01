# Dynamic COV1 Code Overlay Entrypoint for Adv Example 08: Classic Windows 95 3D FlowerBox

require "citrine"
require "./src/config"
require "./src/sim/flowerbox_world"
require "./src/render/flowerbox_renderer"

overlay do
  world : FlowerBoxSim::FlowerBoxWorld? = nil
  renderer : FlowerBoxSim::FlowerBoxRenderer? = nil

  init do |seed|
    w = FlowerBoxSim::FlowerBoxWorld.new(seed)
    world = w
    renderer = FlowerBoxSim::FlowerBoxRenderer.new
    debug_puts "[OVL] INIT 08_win95_3d_flowerbox SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 08_win95_3d_flowerbox"
  end
end
