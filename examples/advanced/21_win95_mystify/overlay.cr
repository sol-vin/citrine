# Dynamic COV1 Code Overlay Entrypoint for Adv Example 07: Classic Windows 95 Mystify

require "citrine"
require "./src/config"
require "./src/sim/mystify_world"
require "./src/render/mystify_renderer"

overlay do
  world : MystifySim::MystifyWorld? = nil
  renderer : MystifySim::MystifyRenderer? = nil

  init do |seed|
    w = MystifySim::MystifyWorld.new(seed)
    world = w
    renderer = MystifySim::MystifyRenderer.new
    debug_puts "[OVL] INIT 07_win95_mystify SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 07_win95_mystify"
  end
end
