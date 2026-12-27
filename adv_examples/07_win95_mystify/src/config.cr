# Citrine PS2 Advanced Example 07 — Classic Windows 95 "Mystify Your Mind" Configuration

module MystifySim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # Bouncing polygon ensembles & ring-buffered phosphor trails
    NUM_POLYS   =  3
    MAX_VERTS   =  6
    TRAIL_DEPTH = 24

    # Safe bounce bounds inside 640x448 NTSC frame
    MIN_X =  18.0_f32
    MAX_X = 622.0_f32
    MIN_Y =  36.0_f32
    MAX_Y = 434.0_f32

    # 3D Ribbon Tunnel SoA capacity:
    # Up to NUM_POLYS * (TRAIL_DEPTH - 1) * MAX_VERTS quads -> 3 * 23 * 6 = 414 quads (828 tris)
    # Using shared vertices per ring: NUM_POLYS * TRAIL_DEPTH * MAX_VERTS = 432 verts!
    MAX_RIBBON_VERTS = NUM_POLYS * TRAIL_DEPTH * MAX_VERTS
    MAX_RIBBON_TRIS  = NUM_POLYS * (TRAIL_DEPTH - 1) * MAX_VERTS * 2

    MODE_CYCLE_FRAMES  = 840 # Auto-switch 2D Wireframe <-> 3D Neon Ribbon Tunnel every 14s
    HEARTBEAT_INTERVAL =  60
  end
end
