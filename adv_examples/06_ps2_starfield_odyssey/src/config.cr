# Citrine PS2 Advanced Example 06 — 3D Starfield Odyssey Configuration

module StarfieldSim
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # 3D Warp-Streaked Starfield
    NUM_STARS   =       640
    STAR_Z_MIN  =   1.4_f32
    STAR_Z_MAX  = 138.0_f32
    STAR_SPAN_X =  76.0_f32
    STAR_SPAN_Y =  54.0_f32

    # 3D UV-Sphere Planet Template (8 lat rings x 14 lon segs -> 9*15 = 135 verts, 224 tris)
    MAX_PLANETS  =  3
    PLANET_RINGS =  8
    PLANET_SEGS  = 14
    PLANET_VERTS = (PLANET_RINGS + 1) * (PLANET_SEGS + 1)
    PLANET_TRIS  = PLANET_RINGS * PLANET_SEGS * 2

    # 3D Planetary Ring Annulus (20 segs -> 40 verts, 40 double-sided triangles)
    RING_SEGS  = 20
    RING_VERTS = RING_SEGS * 2
    RING_TRIS  = RING_SEGS * 2

    # Orbiting 3D Moons (up to 3 simultaneous moons, 5x8 UV sphere = 54 verts, 80 tris each)
    MAX_MOONS      = 3
    MOON_RINGS     = 5
    MOON_SEGS      = 8
    MOON_VERTS_ONE = (MOON_RINGS + 1) * (MOON_SEGS + 1)
    MOON_TRIS_ONE  = MOON_RINGS * MOON_SEGS * 2
    MAX_MOON_VERTS = MAX_MOONS * MOON_VERTS_ONE
    MAX_MOON_TRIS  = MAX_MOONS * MOON_TRIS_ONE

    # Tumbling 3D Faceted Asteroids (10 asteroids x 14 verts / 24 tris = 140 verts, 240 tris)
    NUM_ASTEROIDS = 10
    AST_VERTS_ONE = 14
    AST_TRIS_ONE  = 24
    MAX_AST_VERTS = NUM_ASTEROIDS * AST_VERTS_ONE
    MAX_AST_TRIS  = NUM_ASTEROIDS * AST_TRIS_ONE

    # Blazing 3D Comets & Additive Ion-Tail Billboards (2 comets + 48 tail quads = 200 verts, 100 tris)
    NUM_COMETS       =  2
    COMET_TAIL_PARTS = 48
    MAX_TAIL_QUADS   = NUM_COMETS + COMET_TAIL_PARTS
    MAX_TAIL_VERTS   = MAX_TAIL_QUADS * 4
    MAX_TAIL_TRIS    = MAX_TAIL_QUADS * 2

    # Volumetric 3D Nebula Billboards (6 nebulae = 24 verts, 12 tris)
    NUM_NEBULAE   = 6
    MAX_NEB_VERTS = NUM_NEBULAE * 4
    MAX_NEB_TRIS  = NUM_NEBULAE * 2

    PHASE_DURATION_FRAMES = 420 # 7 seconds per flight regime
    HEARTBEAT_INTERVAL    =  60
  end
end
