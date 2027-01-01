# Dynamic COV1 Code Overlay Entrypoint for Adv Example 10: 3D Color-Space Gamuts & Volume Slicer

require "citrine"
require "./src/config"
require "./src/sim/volume_world"
require "./src/render/volume_renderer"

overlay do
  world : ColorSpaceVolume::VolumeWorld? = nil
  renderer : ColorSpaceVolume::VolumeRenderer? = nil

  init do |seed|
    w = ColorSpaceVolume::VolumeWorld.new(seed)
    world = w
    renderer = ColorSpaceVolume::VolumeRenderer.new
    debug_puts "[OVL] INIT 10_gl_3d_color_space_volume SEED=#{w.initial_seed}"
  end

  step do
    if w = world
      w.step_frame
    end
  end

  draw do
    if (w = world) && (r = renderer)
      r.draw(w)
      w.clock.end_work
    end
  end

  shutdown do
    if w = world
      w.free
    end
    renderer = nil
    world = nil
    debug_puts "[OVL] UNLOAD 10_gl_3d_color_space_volume"
  end
end
