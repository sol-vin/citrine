# Citrine PS2 Advanced Example 10 — 3D Color-Space Gamuts & Tomographic Volume Slicer Configuration

module ColorSpaceVolume
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    NUM_MODES          =   3
    MODE_DURATION_FR   = 660 # 11 seconds per 3D color-space mode
    CUBE_SLICES        =  14
    TOMO_SLICES        =  20
    HUE_SEGMENTS       =  24
    HEARTBEAT_INTERVAL =  60
  end
end
