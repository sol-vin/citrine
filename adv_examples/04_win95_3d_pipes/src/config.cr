# Configuration for Advanced Example 04: Classic Windows 95 "3D Pipes" Screensaver.

module Pipes3DSim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # 3D occupancy lattice (12 x 10 x 12 = 1,440 cells)
    GRID_X       = 12
    GRID_Y       = 10
    GRID_Z       = 12
    GRID_TOTAL   = GRID_X * GRID_Y * GRID_Z
    CELL_SPACING = 1.25_f32

    # Pipe & joint geometry
    PIPE_RADIUS  = 0.25_f32
    JOINT_RADIUS = 0.36_f32
    VALVE_RADIUS = 0.48_f32
    PIPE_SIDES   =        8

    # Pre-allocated single-batch Gouraud Z-buffered mesh capacity (zero runtime heap allocs)
    MAX_VERTS     = 4800
    MAX_TRIS      = 5600
    RESET_VERTS   = 4200
    RESET_TRIS    = 5000
    RESET_PAUSE   =   45 # frames to admire finished pipe sculpture before fresh clear
    GROW_INTERVAL =    2 # frames between growth steps (~30 segs/sec across active pipes!)
    MAX_PIPES     =    4 # up to 4 concurrent growing pipe heads (varied 2..4 per reset!)
    NUM_COLORS    =    8 # 8 classic Windows 95 OpenGL metallic pipe materials

    HEARTBEAT_INTERVAL = 120
  end
end
