# ==============================================================================
# Advanced 14 — Dynamic `COV1` Code Overlay Showcase & Screensaver Menu
# ==============================================================================
# Compiles ALL 11 3D & hardware showcases (`15`..`25`) into separate `COV1` MIPS
# R5900 overlay binaries (`OVL/EX01.OVL` .. `OVL/EX11.OVL`) on the optical disc,
# operated by ONE single `Citrine.main_loop`:
# - Strictly 1 active overlay resides in PS2 RAM at a time (0 B overlay code while on the menu!).
# - Unloading an overlay runs its `shutdown` hook, reaps overlay fibers, frees GS VRAM textures,
#   rewinds the Tier-2 VM Context Arena, wipes `.ovl_text`/`.ovl_rodata`/`.ovl_bss` to zero, and
#   flushes/invalidates the R5900 D-Cache & 16 KB I-Cache.
# - Left unattended (12s idle on menu), automatically plays through every showcase for 3 minutes
#   (`180` COP0 hardware seconds) each in a non-repeating RTC-seeded Fisher-Yates shuffled rotation!

require "citrine"
require "./src/config"
require "./src/menu_app"
require "./src/menu_renderer"

overlays do
  mount "../15_verlet_windmill_chamber/overlay.cr", as: "OVL/EX01.OVL"
  mount "../16_3d_verlet_cloth_and_spheres/overlay.cr", as: "OVL/EX02.OVL"
  mount "../17_vu0_particle_nova/overlay.cr", as: "OVL/EX03.OVL"
  mount "../18_win95_3d_pipes/overlay.cr", as: "OVL/EX04.OVL"
  mount "../19_win95_3d_maze/overlay.cr", as: "OVL/EX05.OVL"
  mount "../20_ps2_starfield_odyssey/overlay.cr", as: "OVL/EX06.OVL"
  mount "../21_win95_mystify/overlay.cr", as: "OVL/EX07.OVL"
  mount "../22_win95_3d_flowerbox/overlay.cr", as: "OVL/EX08.OVL"
  mount "../23_gl_3d_blend_alchemy/overlay.cr", as: "OVL/EX09.OVL"
  mount "../24_gl_3d_color_space_volume/overlay.cr", as: "OVL/EX10.OVL"
  mount "../25_gl_3d_crystal_cathedral/overlay.cr", as: "OVL/EX11.OVL"
end

Citrine.boot_screen(false)
Citrine.init_window(
  AdvMenu::Config::SCREEN_WIDTH,
  AdvMenu::Config::SCREEN_HEIGHT,
  "Citrine PS2 - Dynamic Overlay Showcase & Screensaver Suite"
)
Citrine.set_target_fps(AdvMenu::Config::TARGET_FPS)

app = AdvMenu::MenuApp.new
renderer = AdvMenu::MenuRenderer.new

debug_puts "[SOAK] INIT AdvExampleMenu OVERLAYS=11 SEED=#{app.playlist.initial_seed} ACTIVE_OVL=#{Overlay.active_id}"

Citrine.main_loop do
  app.step_frame

  Citrine.begin_drawing
  renderer.draw(app)
  app.clock.end_work
  Citrine.end_drawing
end

app.free
Citrine.close_window
