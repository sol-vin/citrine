# Citrine PS2 Advanced Example 05: Classic Windows 95 "3D Maze" Screensaver
#
# Showcases:
# - True PS2 GS Hardware Perspective-Correct `STQ` (`S=u/z, T=v/z, Q=1/z`) 3D Texture Mapping
# - Sutherland-Hodgman Near-Plane 3D Polygon Clipping + 32-bit Hardware Z-Buffer (`PSMZ32`)
# - Procedural GS VRAM Brick Walls, Oak Plank Floor, Stone Ceiling, Fractal Panels, Smiley & Rat Billboards
# - Autonomous Wall-Follower Solver + Floating Spinning OpenGL Polyhedra that flip `Camera3D#up` 180 deg!

require "citrine"
require "./src/config"
require "./src/sim/maze_textures"
require "./src/sim/maze_world"
require "./src/render/maze_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  Maze3DSim::Config::SCREEN_WIDTH,
  Maze3DSim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Classic Windows 95 3D Maze Screensaver"
)
Citrine.set_target_fps(Maze3DSim::Config::TARGET_FPS)

textures = Maze3DSim::MazeTextures.new
world = Maze3DSim::MazeWorld.new
renderer = Maze3DSim::MazeRenderer.new

debug_puts "[SOAK] INIT Win95Maze3D GRID=#{Maze3DSim::Config::MAZE_W}x#{Maze3DSim::Config::MAZE_H} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world, textures)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
textures.free
Citrine.close_window
