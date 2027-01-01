# Dynamic COV1 Code Overlay Entrypoint for Adv Example 05: Classic Windows 95 3D Maze

require "citrine"
require "./src/config"
require "./src/sim/maze_textures"
require "./src/sim/maze_world"
require "./src/render/maze_renderer"

overlay do
  textures : Maze3DSim::MazeTextures? = nil
  world : Maze3DSim::MazeWorld? = nil
  renderer : Maze3DSim::MazeRenderer? = nil

  init do |seed|
    textures = Maze3DSim::MazeTextures.new
    w = Maze3DSim::MazeWorld.new(seed)
    world = w
    renderer = Maze3DSim::MazeRenderer.new
    debug_puts "[OVL] INIT 05_win95_3d_maze SEED=#{w.initial_seed}"
  end

  step do
    if w = world
      w.step_frame
    end
  end

  draw do
    if (w = world) && (r = renderer) && (t = textures)
      r.draw(w, t)
      w.clock.end_work
    end
  end

  shutdown do
    if w = world
      w.free
    end
    if t = textures
      t.free
    end
    renderer = nil
    world = nil
    textures = nil
    debug_puts "[OVL] UNLOAD 05_win95_3d_maze"
  end
end
