# Dynamic COV1 Code Overlay Entrypoint for Adv Example 04: Classic Win95 3D Pipes

require "citrine"
require "./src/config"
require "./src/sim/pipes_world"
require "./src/render/pipes_renderer"

module PipesOverlayHost
  @@world : Pipes3DSim::PipesWorld? = nil
  @@renderer : Pipes3DSim::PipesRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = Pipes3DSim::PipesWorld.new(seed)
    r = Pipes3DSim::PipesRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 04_win95_3d_pipes SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 04_win95_3d_pipes"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  PipesOverlayHost.init(seed)
end

def __ovl_step : Int32
  PipesOverlayHost.step
end

def __ovl_draw : Int32
  PipesOverlayHost.draw
end

def __ovl_shutdown : Int32
  PipesOverlayHost.shutdown
end
