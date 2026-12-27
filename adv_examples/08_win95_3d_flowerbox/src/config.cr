# Citrine PS2 Advanced Example 08 — Classic Windows 95 OpenGL "3D FlowerBox" Configuration

module FlowerBoxSim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # 6 subdivided cube faces: 8x8 quads (9x9 = 81 vertices, 128 triangles per face)
    NUM_FACES      = 6
    GRID_DIV       = 8
    FACE_STRIDE    = GRID_DIV + 1
    VERTS_PER_FACE = FACE_STRIDE * FACE_STRIDE
    TRIS_PER_FACE  = GRID_DIV * GRID_DIV * 2

    TOTAL_VERTS = NUM_FACES * VERTS_PER_FACE # 486 vertices
    TOTAL_TRIS  = NUM_FACES * TRIS_PER_FACE  # 768 Gouraud Z-buffered triangles

    SHAPE_CYCLE_FRAMES = 660 # Auto-evolve harmonic preset every 11s
    HEARTBEAT_INTERVAL =  60
  end
end
