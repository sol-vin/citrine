# Dynamic COV1 Code Overlay Entrypoint for Adv Example 10: 3D Color-Space Gamuts & Volume Slicer

require "citrine"
require "./src/config"
require "./src/sim/volume_world"
require "./src/render/volume_renderer"

module ColorSpaceVolumeOverlayHost
  @@world : ColorSpaceVolume::VolumeWorld? = nil
  @@renderer : ColorSpaceVolume::VolumeRenderer? = nil

  def self.init(seed : UInt32) : Int32
    w = ColorSpaceVolume::VolumeWorld.new(seed)
    r = ColorSpaceVolume::VolumeRenderer.new
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 10_gl_3d_color_space_volume SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 10_gl_3d_color_space_volume"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  ColorSpaceVolumeOverlayHost.init(seed)
end

def __ovl_step : Int32
  ColorSpaceVolumeOverlayHost.step
end

def __ovl_draw : Int32
  ColorSpaceVolumeOverlayHost.draw
end

def __ovl_shutdown : Int32
  ColorSpaceVolumeOverlayHost.shutdown
end
