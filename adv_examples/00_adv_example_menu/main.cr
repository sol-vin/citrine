# Citrine PS2 Advanced Example 00: Dynamic Code Overlay Showcase & Screensaver Menu
#
# Compiles ALL 8 `adv_examples` (`01`..`08`) into separate `COV1` MIPS R5900 overlay binaries
# (`OVL/EX01.OVL` .. `OVL/EX08.OVL`) on the optical disc, operated by ONE single `Citrine.main_loop`:
# - Strictly 1 active example resides in PS2 RAM at a time (0 B example code while on the menu!).
# - Unloading an example invokes `__ovl_shutdown`, reaps overlay fibers, frees GS VRAM textures,
#   rewinds the Tier-2 VM Context Arena, wipes `.ovl_text`/`.ovl_rodata`/`.ovl_bss` to zero, and
#   flushes/invalidates the R5900 D-Cache & 16 KB I-Cache.
# - Left unattended (12s idle on menu), automatically plays through every example for 3 minutes
#   (`180` COP0 hardware seconds) each in a non-repeating RTC-seeded Fisher-Yates shuffled rotation!

require "citrine"
require "./src/config"
require "./src/menu_app"
require "./src/menu_renderer"

Citrine.register_overlay(1, "OVL/EX01.OVL", "../01_verlet_windmill_chamber/overlay.cr")
Citrine.register_overlay(2, "OVL/EX02.OVL", "../02_3d_verlet_cloth_and_spheres/overlay.cr")
Citrine.register_overlay(3, "OVL/EX03.OVL", "../03_vu0_particle_nova/overlay.cr")
Citrine.register_overlay(4, "OVL/EX04.OVL", "../04_win95_3d_pipes/overlay.cr")
Citrine.register_overlay(5, "OVL/EX05.OVL", "../05_win95_3d_maze/overlay.cr")
Citrine.register_overlay(6, "OVL/EX06.OVL", "../06_ps2_starfield_odyssey/overlay.cr")
Citrine.register_overlay(7, "OVL/EX07.OVL", "../07_win95_mystify/overlay.cr")
Citrine.register_overlay(8, "OVL/EX08.OVL", "../08_win95_3d_flowerbox/overlay.cr")
Citrine.register_overlay(9, "OVL/EX09.OVL", "../09_gl_3d_blend_alchemy/overlay.cr")
Citrine.register_overlay(10, "OVL/EX10.OVL", "../10_gl_3d_color_space_volume/overlay.cr")
Citrine.register_overlay(11, "OVL/EX11.OVL", "../11_gl_3d_crystal_cathedral/overlay.cr")

Citrine.boot_screen(false)
Citrine.init_window(
  AdvMenu::Config::SCREEN_WIDTH,
  AdvMenu::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Dynamic Overlay Showcase & Screensaver Suite"
)
Citrine.set_target_fps(AdvMenu::Config::TARGET_FPS)

app = AdvMenu::MenuApp.new
renderer = AdvMenu::MenuRenderer.new

debug_puts "[SOAK] INIT AdvExampleMenu OVERLAYS=11 SEED=#{app.playlist.initial_seed} ACTIVE_OVL=#{Citrine.overlay_active_id}"

Citrine.main_loop do
  app.step_frame

  Citrine.begin_drawing
  renderer.draw(app)
  app.clock.end_work
  Citrine.end_drawing
end

app.free
Citrine.close_window
