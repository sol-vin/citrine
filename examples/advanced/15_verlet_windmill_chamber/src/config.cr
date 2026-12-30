# Configuration constants for the autonomous Verlet Windmill Chamber PS2 stress test.

module WindmillSim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # Central circular chamber geometry
    CHAMBER_CX      =      320.0_f32
    CHAMBER_CY      =      224.0_f32
    CHAMBER_RADIUS  =      140.0_f32
    TUBE_HALF_WIDTH =       24.0_f32
    INLET_LENGTH    =      105.0_f32
    OUTLET_LENGTH   =      195.0_f32
    CORNER_PIN_R    =        3.0_f32
    INV_SQRT2       = 0.70710678_f32

    # Spinning 4-blade windmill inside the chamber (32 px annular clearance prevents wedging)
    BLADE_COUNT      =         4
    BLADE_LENGTH     = 108.0_f32
    BLADE_HALF_THICK =   5.5_f32
    HUB_RADIUS       =  16.0_f32
    OMEGA_BASE       = 0.036_f32 # rad/frame clockwise (~2.16 rad/s at 60 FPS)
    OMEGA_MOD_AMP    = 0.010_f32 # gentle oscillation prevents periodic ball traps
    OMEGA_MOD_PERIOD = 0.018_f32

    # Verlet solver & pool parameters (multiple of 4 for COP2/VU0 4-wide SIMD)
    POOL_CAPACITY   =        128
    SUBSTEPS        =          4
    GRAVITY_Y       =   0.34_f32
    DAMPING         = 0.9965_f32
    MAX_SUBSTEP_VEL =    5.2_f32
    WALL_BOUNCE     =   0.52_f32
    BLADE_BOUNCE    =   0.68_f32
    BLADE_GRIP      =   0.30_f32
    BALL_RESPONSE   =   0.85_f32

    # Spawner & outlet deletion thresholds
    SPAWN_INTERVAL_FRAMES =       4
    BALL_RADIUS_MIN       = 6.8_f32
    BALL_RADIUS_MAX       = 8.4_f32
    DESPAWN_MARGIN_U      = CHAMBER_RADIUS + OUTLET_LENGTH - 12.0_f32
    SPAWN_U_POS           = CHAMBER_RADIUS + INLET_LENGTH - 22.0_f32
    SPAWN_CLEARANCE_SQ    = 440.0_f32 # ~21 px clear radius at inlet spawn point

    # Spatial Hash Grid covering playfield + offscreen outlet margin
    GRID_ORIGIN_X =  64.0_f32
    GRID_ORIGIN_Y = -16.0_f32
    GRID_CELL_SZ  =  24.0_f32
    GRID_COLS     =        26
    GRID_ROWS     =        22

    # Autonomous telemetry & soak verification cadence
    HEARTBEAT_INTERVAL = 120 # frames (every 2s at 60 FPS)
    HISTORY_CAPACITY   =  32
  end
end
