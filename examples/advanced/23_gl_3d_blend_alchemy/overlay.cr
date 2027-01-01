# Dynamic COV1 Code Overlay Entrypoint for Adv Example 09: 3D Citrine::GL Blend Alchemy

require "citrine"
require "./src/config"
require "./src/sim/alchemy_world"
require "./src/render/alchemy_renderer"

overlay do
  world : BlendAlchemy::AlchemyWorld? = nil
  renderer : BlendAlchemy::AlchemyRenderer? = nil

  init do |seed|
    w = BlendAlchemy::AlchemyWorld.new(seed)
    world = w
    renderer = BlendAlchemy::AlchemyRenderer.new
    debug_puts "[OVL] INIT 09_gl_3d_blend_alchemy SEED=#{w.initial_seed}"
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
    debug_puts "[OVL] UNLOAD 09_gl_3d_blend_alchemy"
  end
end
