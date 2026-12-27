# Configuration for Advanced Example 02: 3D Verlet Cloth & Gravity Spheres.

module Cloth3DSim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # 14x14 suspended 3D Verlet cloth grid (196 nodes, 338 Gouraud triangles)
    CLOTH_W          = 14
    CLOTH_H          = 14
    CLOTH_NODES      = CLOTH_W * CLOTH_H # 196 (exact multiple of 4 for COP2/VU0 SIMD!)
    CLOTH_SPACING    = 0.56_f32
    CLOTH_Y_TOP      =  2.6_f32
    CONSTRAINT_ITERS =        4

    # Physics
    GRAVITY_Y     =    -11.5_f32
    CLOTH_DAMPING =    0.986_f32
    DT_STEP       = 0.016667_f32

    # Central metallic pedestal collider sphere beneath the cloth
    PEDESTAL_Y = -1.65_f32
    PEDESTAL_R =  1.65_f32

    # Falling 3D Verlet spheres interacting two-way with cloth & pedestal
    SPHERE_COUNT       =       16
    SPHERE_RADIUS_MIN  = 0.42_f32
    SPHERE_RADIUS_MAX  = 0.58_f32
    SPHERE_SPAWN_Y     =  5.6_f32
    SPHERE_DESPAWN_Y   = -5.2_f32
    SPHERE_SPAWN_EVERY =       22

    # Autonomous mode cycling & soak cadence
    PIN_CYCLE_FRAMES   = 540 # switch pin topology every ~9s
    HEARTBEAT_INTERVAL = 120
  end
end
