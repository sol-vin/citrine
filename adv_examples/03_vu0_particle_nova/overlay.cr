# Dynamic COV1 Code Overlay Entrypoint for Adv Example 03: VU0 3D Particle Nova

require "citrine"
require "./src/config"
require "./src/sim/nova_world"
require "./src/render/nova_renderer"

module NovaOverlayHost
  @@world : ParticleNova::NovaWorld? = nil
  @@renderer : ParticleNova::NovaRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = ParticleNova::NovaWorld.new(seed)
    r = ParticleNova::NovaRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 03_vu0_particle_nova SEED=#{seed}"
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
    debug_puts "[OVL] UNLOAD 03_vu0_particle_nova"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  NovaOverlayHost.init(seed)
end

def __ovl_step : Int32
  NovaOverlayHost.step
end

def __ovl_draw : Int32
  NovaOverlayHost.draw
end

def __ovl_shutdown : Int32
  NovaOverlayHost.shutdown
end
