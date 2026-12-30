# Dynamic COV1 Code Overlay Entrypoint for Adv Example 01: Verlet Windmill Chamber

require "citrine"
require "citrine/rng"
require "citrine/physics/verlet"
require "./src/config"
require "./src/sim/world"
require "./src/render/chamber_renderer"
require "./src/render/hud_renderer"

module WindmillOverlayHost
  @@world : WindmillSim::World? = nil
  @@chamber_renderer : WindmillSim::ChamberRenderer? = nil
  @@hud_renderer : WindmillSim::HudRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = WindmillSim::World.new(seed)
    cr = WindmillSim::ChamberRenderer.new(w.chamber)
    hr = WindmillSim::HudRenderer.new
    @@world = w
    @@chamber_renderer = cr
    @@hud_renderer = hr
    debug_puts "[OVL] INIT 01_verlet_windmill_chamber SEED=#{seed}"
    1
  end

  def self.step : Int32
    if w = @@world
      w.step_frame
    end
    1
  end

  def self.draw : Int32
    if (w = @@world) && (cr = @@chamber_renderer) && (hr = @@hud_renderer)
      cr.draw(w)
      hr.draw(w)
      w.clock.end_work
    end
    1
  end

  def self.shutdown : Int32
    if cr = @@chamber_renderer
      cr.free
    end
    if w = @@world
      w.shutdown
    end
    @@chamber_renderer = nil
    @@hud_renderer = nil
    @@world = nil
    debug_puts "[OVL] UNLOAD 01_verlet_windmill_chamber"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  WindmillOverlayHost.init(seed)
end

def __ovl_step : Int32
  WindmillOverlayHost.step
end

def __ovl_draw : Int32
  WindmillOverlayHost.draw
end

def __ovl_shutdown : Int32
  WindmillOverlayHost.shutdown
end
