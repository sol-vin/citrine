# Dynamic COV1 Code Overlay Entrypoint for Adv Example 02: 3D Verlet Cloth & Spheres

require "citrine"
require "./src/config"
require "./src/sim/cloth_world"
require "./src/render/scene_renderer"

module ClothOverlayHost
  @@world : Cloth3DSim::ClothWorld? = nil
  @@renderer : Cloth3DSim::SceneRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = Cloth3DSim::ClothWorld.new(seed)
    r = Cloth3DSim::SceneRenderer.new(w)
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 02_3d_verlet_cloth_and_spheres SEED=#{seed}"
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
    if r = @@renderer
      r.free
    end
    if w = @@world
      w.free
    end
    @@renderer = nil
    @@world = nil
    debug_puts "[OVL] UNLOAD 02_3d_verlet_cloth_and_spheres"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  ClothOverlayHost.init(seed)
end

def __ovl_step : Int32
  ClothOverlayHost.step
end

def __ovl_draw : Int32
  ClothOverlayHost.draw
end

def __ovl_shutdown : Int32
  ClothOverlayHost.shutdown
end
