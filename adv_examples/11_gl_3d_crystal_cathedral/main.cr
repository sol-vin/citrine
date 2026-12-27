# Citrine PS2 Advanced Example 11: 3D GL Crystal Cathedral — Planar Mirror, Rose Windows & God-Rays
#
# Showcases:
# - Multi-pass 3D `Citrine::GL` planar mirror reflections via `GL.scale(1.0, -1.0, 1.0)`
# - Semi-transparent `STQ` perspective-textured obsidian-marble floor blending over live 3D reflections
# - Rotating stained-glass `TRIANGLE_FAN` + `QUADS` Rose Window, twisted 3D Möbius crystal ribbon,
#   and `Additive` / `PureAdd` / `Subtractive` volumetric coloured god-rays & floor caustics!

require "citrine"
require "./src/config"
require "./src/sim/cathedral_world"
require "./src/render/cathedral_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  CrystalCathedral::Config::SCREEN_WIDTH,
  CrystalCathedral::Config::SCREEN_HEIGHT,
  "Citrine PS2 - 3D GL Crystal Cathedral & Planar Mirror"
)
Citrine.set_target_fps(CrystalCathedral::Config::TARGET_FPS)

world = CrystalCathedral::CathedralWorld.new
renderer = CrystalCathedral::CathedralRenderer.new

debug_puts "[SOAK] INIT GL3DCrystalCathedral PETALS=#{CrystalCathedral::Config::ROSE_PETALS} MOTES=#{CrystalCathedral::Config::MOTE_COUNT} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
