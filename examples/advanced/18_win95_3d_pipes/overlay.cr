# Dynamic COV1 Code Overlay Entrypoint for Adv Example 04: Classic Win95 3D Pipes

require "citrine"
require "./src/config"
require "./src/sim/pipes_world"
require "./src/render/pipes_renderer"

overlay do
  world : Pipes3DSim::PipesWorld? = nil
  renderer : Pipes3DSim::PipesRenderer? = nil

  init do |seed|
    w = Pipes3DSim::PipesWorld.new(seed)
    world = w
    renderer = Pipes3DSim::PipesRenderer.new
    debug_puts "[OVL] INIT 04_win95_3d_pipes SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 04_win95_3d_pipes"
  end
end
