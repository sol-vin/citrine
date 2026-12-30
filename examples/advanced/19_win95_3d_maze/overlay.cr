# Dynamic COV1 Code Overlay Entrypoint for Adv Example 05: Classic Windows 95 3D Maze

require "citrine"
require "./src/config"
require "./src/sim/maze_textures"
require "./src/sim/maze_world"
require "./src/render/maze_renderer"

module MazeOverlayHost
  @@textures : Maze3DSim::MazeTextures? = nil
  @@world : Maze3DSim::MazeWorld? = nil
  @@renderer : Maze3DSim::MazeRenderer? = nil

  def self.init(seed : UInt32) : Int32
    t = Maze3DSim::MazeTextures.new
    w = Maze3DSim::MazeWorld.new(seed)
    r = Maze3DSim::MazeRenderer.new
    @@textures = t
    @@world = w
    @@renderer = r
    debug_puts "[OVL] INIT 05_win95_3d_maze SEED=#{w.initial_seed}"
    1
  end

  def self.step : Int32
    if w = @@world
      w.step_frame
    end
    1
  end

  def self.draw : Int32
    if (w = @@world) && (r = @@renderer) && (t = @@textures)
      r.draw(w, t)
      w.clock.end_work
    end
    1
  end

  def self.shutdown : Int32
    if w = @@world
      w.free
    end
    if t = @@textures
      t.free
    end
    @@renderer = nil
    @@world = nil
    @@textures = nil
    debug_puts "[OVL] UNLOAD 05_win95_3d_maze"
    1
  end
end

def __ovl_init(seed : UInt32) : Int32
  MazeOverlayHost.init(seed)
end

def __ovl_step : Int32
  MazeOverlayHost.step
end

def __ovl_draw : Int32
  MazeOverlayHost.draw
end

def __ovl_shutdown : Int32
  MazeOverlayHost.shutdown
end
