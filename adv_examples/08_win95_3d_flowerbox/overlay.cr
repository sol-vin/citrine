# Dynamic COV1 Code Overlay Entrypoint for Adv Example 08: Classic Windows 95 3D FlowerBox

require "citrine"
require "./src/config"
require "./src/sim/flowerbox_world"
require "./src/render/flowerbox_renderer"

module FlowerBoxOverlayHost
  @@world : FlowerBoxSim::FlowerBoxWorld? = nil
  @@renderer : FlowerBoxSim::FlowerBoxRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = FlowerBoxSim::FlowerBoxWorld.new(seed)
    r = FlowerBoxSim::FlowerBoxRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 08_win95_3d_flowerbox SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 08_win95_3d_flowerbox"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  FlowerBoxOverlayHost.init(seed)
end

def __ovl_step : Int32
  FlowerBoxOverlayHost.step
end

def __ovl_draw : Int32
  FlowerBoxOverlayHost.draw
end

def __ovl_shutdown : Int32
  FlowerBoxOverlayHost.shutdown
end
