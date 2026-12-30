# Dynamic COV1 Code Overlay Entrypoint for Adv Example 11: 3D GL Crystal Cathedral

require "citrine"
require "./src/config"
require "./src/sim/cathedral_world"
require "./src/render/cathedral_renderer"

module CrystalCathedralOverlayHost
  @@world : CrystalCathedral::CathedralWorld? = nil
  @@renderer : CrystalCathedral::CathedralRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = CrystalCathedral::CathedralWorld.new(seed)
    r = CrystalCathedral::CathedralRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 11_gl_3d_crystal_cathedral SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 11_gl_3d_crystal_cathedral"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  CrystalCathedralOverlayHost.init(seed)
end

def __ovl_step : Int32
  CrystalCathedralOverlayHost.step
end

def __ovl_draw : Int32
  CrystalCathedralOverlayHost.draw
end

def __ovl_shutdown : Int32
  CrystalCathedralOverlayHost.shutdown
end
