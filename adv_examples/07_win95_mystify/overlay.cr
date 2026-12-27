# Dynamic COV1 Code Overlay Entrypoint for Adv Example 07: Classic Windows 95 Mystify

require "citrine"
require "./src/config"
require "./src/sim/mystify_world"
require "./src/render/mystify_renderer"

module MystifyOverlayHost
  @@world : MystifySim::MystifyWorld? = nil
  @@renderer : MystifySim::MystifyRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = MystifySim::MystifyWorld.new(seed)
    r = MystifySim::MystifyRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 07_win95_mystify SEED=#{w.initial_seed}"
    1
  end

  def self.step : Int32
    if w = @@world
      w.step_frame
    end
    1
  end

  def self.draw : Int32
    if (w = @@world) && (r = @@renderer)
      r.draw(w)
      w.clock.end_work
    end
    1
  end

  def self.shutdown : Int32
    if w = @@world
      w.free
    end
    @@renderer = nil
    @@world = nil
    debug_puts "[OVL] UNLOAD 07_win95_mystify"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  MystifyOverlayHost.init(seed)
end

def __ovl_step : Int32
  MystifyOverlayHost.step
end

def __ovl_draw : Int32
  MystifyOverlayHost.draw
end

def __ovl_shutdown : Int32
  MystifyOverlayHost.shutdown
end
