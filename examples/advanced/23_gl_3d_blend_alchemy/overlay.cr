# Dynamic COV1 Code Overlay Entrypoint for Adv Example 09: 3D Citrine::GL Blend Alchemy

require "citrine"
require "./src/config"
require "./src/sim/alchemy_world"
require "./src/render/alchemy_renderer"

module BlendAlchemyOverlayHost
  @@world : BlendAlchemy::AlchemyWorld? = nil
  @@renderer : BlendAlchemy::AlchemyRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = BlendAlchemy::AlchemyWorld.new(seed)
    r = BlendAlchemy::AlchemyRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 09_gl_3d_blend_alchemy SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 09_gl_3d_blend_alchemy"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  BlendAlchemyOverlayHost.init(seed)
end

def __ovl_step : Int32
  BlendAlchemyOverlayHost.step
end

def __ovl_draw : Int32
  BlendAlchemyOverlayHost.draw
end

def __ovl_shutdown : Int32
  BlendAlchemyOverlayHost.shutdown
end
