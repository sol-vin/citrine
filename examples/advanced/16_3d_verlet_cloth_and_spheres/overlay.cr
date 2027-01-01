# Dynamic COV1 Code Overlay Entrypoint for Adv Example 02: 3D Verlet Cloth & Spheres

require "citrine"
require "./src/config"
require "./src/sim/cloth_world"
require "./src/render/scene_renderer"

overlay do
  world : Cloth3DSim::ClothWorld? = nil
  renderer : Cloth3DSim::SceneRenderer? = nil

  init do |seed|
    w = Cloth3DSim::ClothWorld.new(seed)
    world = w
    renderer = Cloth3DSim::SceneRenderer.new(w)
    debug_puts "[OVL] INIT 02_3d_verlet_cloth_and_spheres SEED=#{seed}"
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
    if r = renderer
      r.free
    end
    if w = world
      w.free
    end
    renderer = nil
    world = nil
    debug_puts "[OVL] UNLOAD 02_3d_verlet_cloth_and_spheres"
  end
end
