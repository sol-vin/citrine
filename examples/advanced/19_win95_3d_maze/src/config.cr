# Configuration for Advanced Example 05: Classic Windows 95 "3D Maze" Screensaver.

module Maze3DSim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # Maze grid dimensions (12 x 12 = 144 cells)
    MAZE_W      = 12
    MAZE_H      = 12
    MAZE_CELLS  = MAZE_W * MAZE_H
    CELL_SIZE   = 2.40_f32
    WALL_HEIGHT = 1.90_f32
    EYE_HEIGHT  = 0.95_f32

    # Autonomous wall-follower solver timing (frames)
    WALK_FRAMES  = 22
    TURN_FRAMES  = 16
    INTRO_FRAMES = 32
    OUTRO_FRAMES = 48
    FLIP_FRAMES  = 26

    # Static textured 3D batch capacities (pre-allocated Tier-3 buffers, 0 B/frame heap churn)
    MAX_WALL_VERTS  = 1600
    MAX_WALL_TRIS   =  800
    MAX_PANEL_VERTS =  160
    MAX_PANEL_TRIS  =   80
    MAX_FLOOR_VERTS =  640
    MAX_FLOOR_TRIS  =  320

    # Floating spinning OpenGL polyhedra & roaming rats
    NUM_POLYHEDRA = 2
    POLY_VERTS    = 6 * 2
    POLY_TRIS     = 8 * 2

    HEARTBEAT_INTERVAL = 120
  end
end
