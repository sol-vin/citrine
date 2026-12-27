# Citrine PS2 Advanced Example 08: Classic Windows 95 OpenGL "3D FlowerBox" Screensaver
#
# Showcases:
# - Continuous 486-vertex / 768-triangle subdivided cube morphing (`Cube <-> Sphere <-> Blooming 3D Flower`)
# - Real-time finite-difference surface tangent cross-product normals + Blinn-Phong metallic Gouraud shading
# - Hardware 32-bit Z-buffer (`PSMZ32`) & zero steady-state heap allocations!

require "citrine"
require "./src/config"
require "./src/sim/flowerbox_world"
require "./src/render/flowerbox_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  FlowerBoxSim::Config::SCREEN_WIDTH,
  FlowerBoxSim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Classic Windows 95 3D FlowerBox Screensaver"
)
Citrine.set_target_fps(FlowerBoxSim::Config::TARGET_FPS)

world = FlowerBoxSim::FlowerBoxWorld.new
renderer = FlowerBoxSim::FlowerBoxRenderer.new

debug_puts "[SOAK] INIT Win95FlowerBox3D VERTS=#{FlowerBoxSim::Config::TOTAL_VERTS} TRIS=#{FlowerBoxSim::Config::TOTAL_TRIS} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
