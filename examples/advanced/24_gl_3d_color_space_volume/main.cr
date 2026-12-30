# Citrine PS2 Advanced Example 10: 3D Color-Space Gamuts & STQ Tomographic Volume Slicer
#
# Showcases:
# - Dominant-axis back-to-front 3D RGB Color-Space Cube (`(x,y,z)` mapped directly to `(R,G,B)`)
# - 3D HSV Cylindrical/Conical Chromatic Gamut with two-pass translucent shells & complementary double-helix
# - 20-Slice Camera-Aligned `STQ` Perspective-Textured Tomographic Volumetric Nebula under Alpha, Additive, & Subtractive blending!

require "citrine"
require "./src/config"
require "./src/sim/volume_world"
require "./src/render/volume_renderer"

Citrine.boot_screen(false)
Citrine.init_window(
  ColorSpaceVolume::Config::SCREEN_WIDTH,
  ColorSpaceVolume::Config::SCREEN_HEIGHT,
  "Citrine PS2 - 3D Color-Space Gamuts & Tomographic Volume Slicer"
)
Citrine.set_target_fps(ColorSpaceVolume::Config::TARGET_FPS)

world = ColorSpaceVolume::VolumeWorld.new
renderer = ColorSpaceVolume::VolumeRenderer.new

debug_puts "[SOAK] INIT GL3DColorSpaceVolume MODES=3 SLICES=#{ColorSpaceVolume::Config::TOMO_SLICES} SEED=#{world.initial_seed}"

Citrine.main_loop do
  world.step_frame

  Citrine.begin_drawing
  renderer.draw(world)
  world.clock.end_work
  Citrine.end_drawing
end

world.free
Citrine.close_window
