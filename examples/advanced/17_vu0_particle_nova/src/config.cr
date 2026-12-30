# Configuration for Advanced Example 03: Massive 3D VU0 Additive Particle Nova.

module ParticleNova
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    # Pre-allocated 4,096-particle 16B-aligned SoA pool (2,048 default, Cross toggles 4,096 overdrive!)
    MAX_PARTICLES     = 4096
    DEFAULT_PARTICLES = 2048

    MODE_CYCLE_FRAMES  = 360 # auto-cycle force field every 6s at 60 FPS
    HEARTBEAT_INTERVAL = 120
  end
end
