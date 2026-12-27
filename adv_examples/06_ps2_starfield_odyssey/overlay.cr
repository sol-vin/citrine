# Dynamic COV1 Code Overlay Entrypoint for Adv Example 06: 3D Starfield Odyssey

require "citrine"
require "./src/config"
require "./src/sim/starfield_textures"
require "./src/sim/starfield_world"
require "./src/render/starfield_renderer"

module StarfieldOverlayHost
  @@textures : StarfieldSim::StarfieldTextures? = nil
  @@world : StarfieldSim::StarfieldWorld? = nil
  @@renderer : StarfieldSim::StarfieldRenderer? = nil

  def self.init(seed : UInt32) : Int32
    t = StarfieldSim::StarfieldTextures.new
    w = StarfieldSim::StarfieldWorld.new(seed)
    r = StarfieldSim::StarfieldRenderer.new
    @@textures = t
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 06_ps2_starfield_odyssey SEED=#{w.initial_seed}"
    1
  end

  def self.step : Int32
    if w = @@world
      w.step_frame
    end
    1
  end

  def self.draw : Int32
    if (w = @@world) && (r = @@renderer) && (t = @@textures)
      r.draw(w, t)
      w.clock.end_work
    end
    1
  end

  def self.shutdown : Int32
    if w = @@world
      w.free
    end
    if t = @@textures
      t.free
    end
    @@renderer = nil
    @@world = nil
    @@textures = nil
    debug_puts "[OVL] UNLOAD 06_ps2_starfield_odyssey"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  StarfieldOverlayHost.init(seed)
end

def __ovl_step : Int32
  StarfieldOverlayHost.step
end

def __ovl_draw : Int32
  StarfieldOverlayHost.draw
end

def __ovl_shutdown : Int32
  StarfieldOverlayHost.shutdown
end
