# Dynamic COV1 Code Overlay Entrypoint for Adv Example 01: Verlet Windmill Chamber

require "citrine"
require "citrine/rng"
require "citrine/physics/verlet"
require "./src/config"
require "./src/sim/world"
require "./src/render/chamber_renderer"
require "./src/render/hud_renderer"

overlay do
  world : WindmillSim::World? = nil
  chamber_renderer : WindmillSim::ChamberRenderer? = nil
  hud_renderer : WindmillSim::HudRenderer? = nil

  init do |seed|
    w = WindmillSim::World.new(seed)
    world = w
    chamber_renderer = WindmillSim::ChamberRenderer.new(w.chamber)
    hud_renderer = WindmillSim::HudRenderer.new
    debug_puts "[OVL] INIT 01_verlet_windmill_chamber SEED=#{seed}"
  end

  step do
    if w = world
      w.step_frame
    end
  end

  draw do
    if (w = world) && (cr = chamber_renderer) && (hr = hud_renderer)
      cr.draw(w)
      hr.draw(w)
      w.clock.end_work
    end
  end

  shutdown do
    if cr = chamber_renderer
      cr.free
    end
    if w = world
      w.shutdown
    end
    chamber_renderer = nil
    hud_renderer = nil
    world = nil
    debug_puts "[OVL] UNLOAD 01_verlet_windmill_chamber"
  end
end
