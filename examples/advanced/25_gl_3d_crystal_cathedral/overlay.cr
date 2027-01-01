# Dynamic COV1 Code Overlay Entrypoint for Adv Example 11: 3D GL Crystal Cathedral

require "citrine"
require "./src/config"
require "./src/sim/cathedral_world"
require "./src/render/cathedral_renderer"

overlay do
  world : CrystalCathedral::CathedralWorld? = nil
  renderer : CrystalCathedral::CathedralRenderer? = nil

  init do |seed|
    w = CrystalCathedral::CathedralWorld.new(seed)
    world = w
    renderer = CrystalCathedral::CathedralRenderer.new
    debug_puts "[OVL] INIT 11_gl_3d_crystal_cathedral SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 11_gl_3d_crystal_cathedral"
  end
end
