# Citrine PS2 Advanced Example 02: Live 3D Verlet Cloth & Gravity Spheres
#
# Showcases:
# - 4-wide COP2 / VU0 Macro Mode 3D Verlet integration (`VU0.verlet_3d_integrate`)
# - Native R5900 / COP1 3D distance constraint relaxation (`VU0.verlet_3d_solve_constraints`)
# - Real PS2 GS 32-bit hardware Z-buffer (`ZBUF_1 PSMZ32`) + Gouraud-shaded 3D triangles (`draw_batch_3d`)
# - Two-way soft-body cloth <-> 3D gravity sphere collisions + metallic pedestal collider
# - Real COP0 Count HH:MM:SS hardware clock, live FPS & EE% load, and 0 B/frame leak architecture

require "citrine"
require "./src/config"
require "./src/sim/cloth_world"
require "./src/render/scene_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  Cloth3DSim::Config::SCREEN_WIDTH,
  Cloth3DSim::Config::SCREEN_HEIGHT,
  "Citrine PS2 - 3D Verlet Cloth & Spheres"
)
Citrine.set_target_fps(Cloth3DSim::Config::TARGET_FPS)

world = Cloth3DSim::ClothWorld.new
renderer = Cloth3DSim::SceneRenderer.new(world)

debug_puts "[SOAK] INIT VerletCloth3D NODES=#{Cloth3DSim::Config::CLOTH_NODES} SPHERES=#{Cloth3DSim::Config::SPHERE_COUNT}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

renderer.free
world.free
Citrine.close_window
