# PS2 3D Starfield Odyssey Simulation World
# - 1,024 3D Doppler-shifted warp-streak stars (batched Gouraud + hardware additive ABE + PSMZ32 Z-test)
# - Up to 3 simultaneous 3D STQ UV-mapped Planets (Gas Giants, Terrestrial Worlds, Volcanic Exoplanets)
# - Tilted translucent Saturnian 3D Ring Systems (Cassini division alpha-blended annulus)
# - Orbiting 3D Gouraud-shaded Moons revolving around active planets
# - 14 tumbling 3D multi-faceted rocky/crystalline Asteroids
# - 2 blazing 3D Comets shedding a 64-particle additive cyan-gold ion tail stream
# - 6 deep-space volumetric 3D Nebula plasma clouds
# Zero per-frame heap allocations in steady state.

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"

module StarfieldSim
  class StarfieldWorld
    PHASE_CRUISE    = 0
    PHASE_ASTEROIDS = 1
    PHASE_RING_SKIM = 2
    PHASE_HYPERWARP = 3

    # 1) 1,024 3D Warp-Streak Stars (3,072 verts, 1,024 Gouraud ABE triangles)
    getter star_vx : Pointer(Float32)
    getter star_vy : Pointer(Float32)
    getter star_vz : Pointer(Float32)
    getter star_col : Pointer(UInt32)
    getter star_idx : Pointer(Int32)
    getter star_desc : Pointer(UInt32)

    # 2) Scratch single-planet STQ batch (reused per active planet so each can bind its own texture!)
    getter pl_vx : Pointer(Float32)
    getter pl_vy : Pointer(Float32)
    getter pl_vz : Pointer(Float32)
    getter pl_vu : Pointer(Float32)
    getter pl_vv : Pointer(Float32)
    getter pl_col : Pointer(UInt32)
    getter pl_idx : Pointer(Int32)
    getter pl_desc : Pointer(UInt32)

    # 3) Scratch planetary ring annulus STQ batch
    getter ring_vx : Pointer(Float32)
    getter ring_vy : Pointer(Float32)
    getter ring_vz : Pointer(Float32)
    getter ring_vu : Pointer(Float32)
    getter ring_vv : Pointer(Float32)
    getter ring_col : Pointer(UInt32)
    getter ring_idx : Pointer(Int32)
    getter ring_desc : Pointer(UInt32)

    # 4) Orbiting 3D Moons Gouraud batch (up to 4 moons batched together)
    getter moon_vx : Pointer(Float32)
    getter moon_vy : Pointer(Float32)
    getter moon_vz : Pointer(Float32)
    getter moon_col : Pointer(UInt32)
    getter moon_idx : Pointer(Int32)
    getter moon_desc : Pointer(UInt32)
    getter active_moon_tris : Int32

    # 5) 14 Tumbling 3D Faceted Asteroids Gouraud batch
    getter ast_vx : Pointer(Float32)
    getter ast_vy : Pointer(Float32)
    getter ast_vz : Pointer(Float32)
    getter ast_col : Pointer(UInt32)
    getter ast_idx : Pointer(Int32)
    getter ast_desc : Pointer(UInt32)

    # 6) Volumetric 3D Nebula Billboards (STQ additive + read-only Z)
    getter neb_vx : Pointer(Float32)
    getter neb_vy : Pointer(Float32)
    getter neb_vz : Pointer(Float32)
    getter neb_vu : Pointer(Float32)
    getter neb_vv : Pointer(Float32)
    getter neb_col : Pointer(UInt32)
    getter neb_idx : Pointer(Int32)
    getter neb_desc : Pointer(UInt32)

    # 7) Blazing 3D Comets + 64 Ion-Tail Billboards (STQ additive + read-only Z)
    getter tail_vx : Pointer(Float32)
    getter tail_vy : Pointer(Float32)
    getter tail_vz : Pointer(Float32)
    getter tail_vu : Pointer(Float32)
    getter tail_vv : Pointer(Float32)
    getter tail_col : Pointer(UInt32)
    getter tail_idx : Pointer(Int32)
    getter tail_desc : Pointer(UInt32)

    # Starship 3D camera & flight telemetry
    getter clock : SimClock
    getter frame_count : Int32
    getter initial_seed : UInt32
    getter phase : Int32
    getter warp_speed : Float32
    getter cam_x : Float32
    getter cam_y : Float32
    getter cam_z : Float32
    getter cam_tx : Float32
    getter cam_ty : Float32
    getter cam_roll : Float32
    getter cam_fov : Float32
    getter planets_passed : Int32
    getter show_hud : Bool

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    # Internal Star state
    @st_x : Pointer(Float32)
    @st_y : Pointer(Float32)
    @st_z : Pointer(Float32)
    @st_r : Pointer(Int32)
    @st_g : Pointer(Int32)
    @st_b : Pointer(Int32)

    # Unit UV-sphere template for fast planet & moon transformation
    @unit_sph_x : Pointer(Float32)
    @unit_sph_y : Pointer(Float32)
    @unit_sph_z : Pointer(Float32)

    @unit_moon_x : Pointer(Float32)
    @unit_moon_y : Pointer(Float32)
    @unit_moon_z : Pointer(Float32)

    # Active Planet slots (MAX_PLANETS = 3)
    @pl_active : Pointer(Int32)
    @pl_kind : Pointer(Int32)
    @pl_has_ring : Pointer(Int32)
    @pl_x : Pointer(Float32)
    @pl_y : Pointer(Float32)
    @pl_z : Pointer(Float32)
    @pl_rad : Pointer(Float32)
    @pl_spin : Pointer(Float32)
    @pl_spin_vel : Pointer(Float32)
    @pl_tilt_x : Pointer(Float32)
    @pl_tilt_z : Pointer(Float32)
    @pl_moon_ang : Pointer(Float32)
    @pl_moon_dist : Pointer(Float32)
    @pl_moon_rad : Pointer(Float32)

    # Asteroid template & per-asteroid state
    @unit_ast_x : Pointer(Float32)
    @unit_ast_y : Pointer(Float32)
    @unit_ast_z : Pointer(Float32)
    @ast_px : Pointer(Float32)
    @ast_py : Pointer(Float32)
    @ast_pz : Pointer(Float32)
    @ast_scale : Pointer(Float32)
    @ast_rx : Pointer(Float32)
    @ast_ry : Pointer(Float32)
    @ast_vrx : Pointer(Float32)
    @ast_vry : Pointer(Float32)
    @ast_tint : Pointer(Int32)

    # Nebulae state
    @neb_px : Pointer(Float32)
    @neb_py : Pointer(Float32)
    @neb_pz : Pointer(Float32)
    @neb_rad : Pointer(Float32)
    @neb_tint : Pointer(UInt32)

    # Comet & ion-tail particle state
    @com_x : Pointer(Float32)
    @com_y : Pointer(Float32)
    @com_z : Pointer(Float32)
    @com_vx : Pointer(Float32)
    @com_vy : Pointer(Float32)
    @com_vz : Pointer(Float32)
    @tp_x : Pointer(Float32)
    @tp_y : Pointer(Float32)
    @tp_z : Pointer(Float32)
    @tp_life : Pointer(Float32)
    @tp_rad : Pointer(Float32)
    @tp_kind : Pointer(Int32)
    @tp_cursor : Int32

    @phase_timer : Int32
    @steer_x : Float32
    @steer_y : Float32
    @target_speed : Float32
    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      hw_seed = seed != 0_u32 ? seed : (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles)
      hw_seed = 0x57A2F1E1_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      # 1. Stars
      sv = Config::NUM_STARS * 3
      @star_vx = Pointer(Float32).malloc(sv, 0.0_f32)
      @star_vy = Pointer(Float32).malloc(sv, 0.0_f32)
      @star_vz = Pointer(Float32).malloc(sv, 0.0_f32)
      @star_col = Pointer(UInt32).malloc(sv, 0x80FFFFFF_u32)
      @star_idx = Pointer(Int32).malloc(sv, 0)
      @star_desc = Pointer(UInt32).malloc(8, 0_u32)
      @st_x = Pointer(Float32).malloc(Config::NUM_STARS, 0.0_f32)
      @st_y = Pointer(Float32).malloc(Config::NUM_STARS, 0.0_f32)
      @st_z = Pointer(Float32).malloc(Config::NUM_STARS, 0.0_f32)
      @st_r = Pointer(Int32).malloc(Config::NUM_STARS, 255)
      @st_g = Pointer(Int32).malloc(Config::NUM_STARS, 255)
      @st_b = Pointer(Int32).malloc(Config::NUM_STARS, 255)

      # 2. Planet UV-Sphere scratch & unit sphere
      @pl_vx = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @pl_vy = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @pl_vz = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @pl_vu = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @pl_vv = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @pl_col = Pointer(UInt32).malloc(Config::PLANET_VERTS, 0x80808080_u32)
      @pl_idx = Pointer(Int32).malloc(Config::PLANET_TRIS * 3, 0)
      @pl_desc = Pointer(UInt32).malloc(10, 0_u32)
      @unit_sph_x = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @unit_sph_y = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)
      @unit_sph_z = Pointer(Float32).malloc(Config::PLANET_VERTS, 0.0_f32)

      # 3. Ring annulus scratch
      @ring_vx = Pointer(Float32).malloc(Config::RING_VERTS, 0.0_f32)
      @ring_vy = Pointer(Float32).malloc(Config::RING_VERTS, 0.0_f32)
      @ring_vz = Pointer(Float32).malloc(Config::RING_VERTS, 0.0_f32)
      @ring_vu = Pointer(Float32).malloc(Config::RING_VERTS, 0.0_f32)
      @ring_vv = Pointer(Float32).malloc(Config::RING_VERTS, 0.0_f32)
      @ring_col = Pointer(UInt32).malloc(Config::RING_VERTS, 0x78909090_u32)
      @ring_idx = Pointer(Int32).malloc(Config::RING_TRIS * 3, 0)
      @ring_desc = Pointer(UInt32).malloc(10, 0_u32)

      # 4. Moons
      @moon_vx = Pointer(Float32).malloc(Config::MAX_MOON_VERTS, 0.0_f32)
      @moon_vy = Pointer(Float32).malloc(Config::MAX_MOON_VERTS, 0.0_f32)
      @moon_vz = Pointer(Float32).malloc(Config::MAX_MOON_VERTS, 0.0_f32)
      @moon_col = Pointer(UInt32).malloc(Config::MAX_MOON_VERTS, 0x80C0C0C0_u32)
      @moon_idx = Pointer(Int32).malloc(Config::MAX_MOON_TRIS * 3, 0)
      @moon_desc = Pointer(UInt32).malloc(8, 0_u32)
      @unit_moon_x = Pointer(Float32).malloc(Config::MOON_VERTS_ONE, 0.0_f32)
      @unit_moon_y = Pointer(Float32).malloc(Config::MOON_VERTS_ONE, 0.0_f32)
      @unit_moon_z = Pointer(Float32).malloc(Config::MOON_VERTS_ONE, 0.0_f32)

      # Planet slot arrays
      @pl_active = Pointer(Int32).malloc(Config::MAX_PLANETS, 0)
      @pl_kind = Pointer(Int32).malloc(Config::MAX_PLANETS, 0)
      @pl_has_ring = Pointer(Int32).malloc(Config::MAX_PLANETS, 0)
      @pl_x = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.0_f32)
      @pl_y = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.0_f32)
      @pl_z = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.0_f32)
      @pl_rad = Pointer(Float32).malloc(Config::MAX_PLANETS, 3.0_f32)
      @pl_spin = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.0_f32)
      @pl_spin_vel = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.02_f32)
      @pl_tilt_x = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.35_f32)
      @pl_tilt_z = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.25_f32)
      @pl_moon_ang = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.0_f32)
      @pl_moon_dist = Pointer(Float32).malloc(Config::MAX_PLANETS, 6.0_f32)
      @pl_moon_rad = Pointer(Float32).malloc(Config::MAX_PLANETS, 0.7_f32)

      # 5. Asteroids
      @ast_vx = Pointer(Float32).malloc(Config::MAX_AST_VERTS, 0.0_f32)
      @ast_vy = Pointer(Float32).malloc(Config::MAX_AST_VERTS, 0.0_f32)
      @ast_vz = Pointer(Float32).malloc(Config::MAX_AST_VERTS, 0.0_f32)
      @ast_col = Pointer(UInt32).malloc(Config::MAX_AST_VERTS, 0x80808080_u32)
      @ast_idx = Pointer(Int32).malloc(Config::MAX_AST_TRIS * 3, 0)
      @ast_desc = Pointer(UInt32).malloc(8, 0_u32)
      @unit_ast_x = Pointer(Float32).malloc(Config::AST_VERTS_ONE, 0.0_f32)
      @unit_ast_y = Pointer(Float32).malloc(Config::AST_VERTS_ONE, 0.0_f32)
      @unit_ast_z = Pointer(Float32).malloc(Config::AST_VERTS_ONE, 0.0_f32)
      @ast_px = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.0_f32)
      @ast_py = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.0_f32)
      @ast_pz = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.0_f32)
      @ast_scale = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 1.0_f32)
      @ast_rx = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.0_f32)
      @ast_ry = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.0_f32)
      @ast_vrx = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.03_f32)
      @ast_vry = Pointer(Float32).malloc(Config::NUM_ASTEROIDS, 0.04_f32)
      @ast_tint = Pointer(Int32).malloc(Config::NUM_ASTEROIDS, 0)

      # 6. Nebulae
      @neb_vx = Pointer(Float32).malloc(Config::MAX_NEB_VERTS, 0.0_f32)
      @neb_vy = Pointer(Float32).malloc(Config::MAX_NEB_VERTS, 0.0_f32)
      @neb_vz = Pointer(Float32).malloc(Config::MAX_NEB_VERTS, 0.0_f32)
      @neb_vu = Pointer(Float32).malloc(Config::MAX_NEB_VERTS, 0.0_f32)
      @neb_vv = Pointer(Float32).malloc(Config::MAX_NEB_VERTS, 0.0_f32)
      @neb_col = Pointer(UInt32).malloc(Config::MAX_NEB_VERTS, 0x50804090_u32)
      @neb_idx = Pointer(Int32).malloc(Config::MAX_NEB_TRIS * 3, 0)
      @neb_desc = Pointer(UInt32).malloc(10, 0_u32)
      @neb_px = Pointer(Float32).malloc(Config::NUM_NEBULAE, 0.0_f32)
      @neb_py = Pointer(Float32).malloc(Config::NUM_NEBULAE, 0.0_f32)
      @neb_pz = Pointer(Float32).malloc(Config::NUM_NEBULAE, 0.0_f32)
      @neb_rad = Pointer(Float32).malloc(Config::NUM_NEBULAE, 18.0_f32)
      @neb_tint = Pointer(UInt32).malloc(Config::NUM_NEBULAE, 0x48904070_u32)

      # 7. Comets & Ion Tail Billboards
      @tail_vx = Pointer(Float32).malloc(Config::MAX_TAIL_VERTS, 0.0_f32)
      @tail_vy = Pointer(Float32).malloc(Config::MAX_TAIL_VERTS, 0.0_f32)
      @tail_vz = Pointer(Float32).malloc(Config::MAX_TAIL_VERTS, 0.0_f32)
      @tail_vu = Pointer(Float32).malloc(Config::MAX_TAIL_VERTS, 0.0_f32)
      @tail_vv = Pointer(Float32).malloc(Config::MAX_TAIL_VERTS, 0.0_f32)
      @tail_col = Pointer(UInt32).malloc(Config::MAX_TAIL_VERTS, 0x80FFFFFF_u32)
      @tail_idx = Pointer(Int32).malloc(Config::MAX_TAIL_TRIS * 3, 0)
      @tail_desc = Pointer(UInt32).malloc(10, 0_u32)
      @com_x = Pointer(Float32).malloc(Config::NUM_COMETS, 0.0_f32)
      @com_y = Pointer(Float32).malloc(Config::NUM_COMETS, 0.0_f32)
      @com_z = Pointer(Float32).malloc(Config::NUM_COMETS, 0.0_f32)
      @com_vx = Pointer(Float32).malloc(Config::NUM_COMETS, 0.0_f32)
      @com_vy = Pointer(Float32).malloc(Config::NUM_COMETS, 0.0_f32)
      @com_vz = Pointer(Float32).malloc(Config::NUM_COMETS, 0.0_f32)
      @tp_x = Pointer(Float32).malloc(Config::COMET_TAIL_PARTS, 0.0_f32)
      @tp_y = Pointer(Float32).malloc(Config::COMET_TAIL_PARTS, 0.0_f32)
      @tp_z = Pointer(Float32).malloc(Config::COMET_TAIL_PARTS, 0.0_f32)
      @tp_life = Pointer(Float32).malloc(Config::COMET_TAIL_PARTS, 0.0_f32)
      @tp_rad = Pointer(Float32).malloc(Config::COMET_TAIL_PARTS, 0.5_f32)
      @tp_kind = Pointer(Int32).malloc(Config::COMET_TAIL_PARTS, 0)
      @tp_cursor = 0

      @clock = SimClock.new
      @frame_count = 0
      @phase = PHASE_CRUISE
      @phase_timer = 0
      @warp_speed = 0.85_f32
      @target_speed = 0.85_f32
      @cam_x = 0.0_f32
      @cam_y = 0.0_f32
      @cam_z = 0.0_f32
      @cam_tx = 0.0_f32
      @cam_ty = 0.0_f32
      @cam_roll = 0.0_f32
      @cam_fov = 48.0_f32
      @steer_x = 0.0_f32
      @steer_y = 0.0_f32
      @planets_passed = 0
      @active_moon_tris = 0
      @show_hud = true
      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(8)
      @freed = false

      init_templates_and_descriptors
      seed_universe
      update_all_meshes
      sample_hardware_memory
      start_telemetry_fiber
    end

    def planet_active?(slot : Int32) : Bool
      @pl_active[slot] != 0
    end

    def planet_kind(slot : Int32) : Int32
      @pl_kind[slot]
    end

    def planet_has_ring?(slot : Int32) : Bool
      @pl_has_ring[slot] != 0
    end

    private def rand_sym : Float32
      @rng.next_f32 * 2.0_f32 - 1.0_f32
    end

    private def pack_col(r : Int32, g : Int32, b : Int32, a : Int32 = 0x80) : UInt32
      cr = r < 0 ? 0 : (r > 255 ? 255 : r)
      cg = g < 0 ? 0 : (g > 255 ? 255 : g)
      cb = b < 0 ? 0 : (b > 255 ? 255 : b)
      (a.to_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
    end

    private def init_templates_and_descriptors
      # Star triangle indices (0..3071 sequential)
      i = 0
      while i < Config::NUM_STARS * 3
        @star_idx[i] = i
        i += 1
      end
      @star_desc[0] = (Config::NUM_STARS * 3).to_u32
      @star_desc[1] = Config::NUM_STARS.to_u32
      @star_desc[2] = @star_vx.address.to_u32
      @star_desc[3] = @star_vy.address.to_u32
      @star_desc[4] = @star_vz.address.to_u32
      @star_desc[5] = @star_col.address.to_u32
      @star_desc[6] = @star_idx.address.to_u32
      @star_desc[7] = 12_u32 # flags = 4 (Gouraud IIP) | 8 (Alpha Blend ABE)

      # Planet unit UV-sphere (11 x 17 = 187 verts, 320 tris)
      pi = 3.14159265_f32
      r = 0
      while r <= Config::PLANET_RINGS
        v = r.to_f32 / Config::PLANET_RINGS.to_f32
        phi = v * pi
        sp = Math.sin(phi)
        cp = Math.cos(phi)
        s = 0
        while s <= Config::PLANET_SEGS
          u = s.to_f32 / Config::PLANET_SEGS.to_f32
          theta = u * 2.0_f32 * pi
          vi = r * (Config::PLANET_SEGS + 1) + s
          @unit_sph_x[vi] = sp * Math.cos(theta)
          @unit_sph_y[vi] = cp
          @unit_sph_z[vi] = sp * Math.sin(theta)
          @pl_vu[vi] = u
          @pl_vv[vi] = v
          s += 1
        end
        r += 1
      end

      ti = 0
      r = 0
      stride = Config::PLANET_SEGS + 1
      while r < Config::PLANET_RINGS
        s = 0
        while s < Config::PLANET_SEGS
          a = r * stride + s
          b = a + 1
          c = a + stride
          d = c + 1
          @pl_idx[ti] = a; @pl_idx[ti + 1] = c; @pl_idx[ti + 2] = b
          @pl_idx[ti + 3] = b; @pl_idx[ti + 4] = c; @pl_idx[ti + 5] = d
          ti += 6
          s += 1
        end
        r += 1
      end
      @pl_desc[0] = Config::PLANET_VERTS.to_u32
      @pl_desc[1] = Config::PLANET_TRIS.to_u32
      @pl_desc[2] = @pl_vx.address.to_u32
      @pl_desc[3] = @pl_vy.address.to_u32
      @pl_desc[4] = @pl_vz.address.to_u32
      @pl_desc[5] = @pl_vu.address.to_u32
      @pl_desc[6] = @pl_vv.address.to_u32
      @pl_desc[7] = @pl_col.address.to_u32
      @pl_desc[8] = @pl_idx.address.to_u32
      @pl_desc[9] = 6_u32 # flags = 2 (bilinear) | 4 (Gouraud lit!)

      # Planetary Ring Annulus indices & UVs (U = 0 inner, U = 1 outer)
      s = 0
      while s < Config::RING_SEGS
        v_in = s * 2
        v_out = v_in + 1
        vn_in = ((s + 1) % Config::RING_SEGS) * 2
        vn_out = vn_in + 1
        @ring_vu[v_in] = 0.02_f32
        @ring_vv[v_in] = (s & 1) == 0 ? 0.1_f32 : 0.9_f32
        @ring_vu[v_out] = 0.98_f32
        @ring_vv[v_out] = @ring_vv[v_in]

        bi = s * 6
        @ring_idx[bi] = v_in; @ring_idx[bi + 1] = v_out; @ring_idx[bi + 2] = vn_out
        @ring_idx[bi + 3] = v_in; @ring_idx[bi + 4] = vn_out; @ring_idx[bi + 5] = vn_in
        s += 1
      end
      @ring_desc[0] = Config::RING_VERTS.to_u32
      @ring_desc[1] = Config::RING_TRIS.to_u32
      @ring_desc[2] = @ring_vx.address.to_u32
      @ring_desc[3] = @ring_vy.address.to_u32
      @ring_desc[4] = @ring_vz.address.to_u32
      @ring_desc[5] = @ring_vu.address.to_u32
      @ring_desc[6] = @ring_vv.address.to_u32
      @ring_desc[7] = @ring_col.address.to_u32
      @ring_desc[8] = @ring_idx.address.to_u32
      @ring_desc[9] = 62_u32 # flags = 2(bilinear) | 4(Gouraud) | 8(ABE) | 16(alpha cutout) | 32(clamp)

      # Moon unit sphere (6x8)
      r = 0
      while r <= Config::MOON_RINGS
        phi = (r.to_f32 / Config::MOON_RINGS.to_f32) * pi
        sp = Math.sin(phi)
        cp = Math.cos(phi)
        s = 0
        while s <= Config::MOON_SEGS
          theta = (s.to_f32 / Config::MOON_SEGS.to_f32) * 2.0_f32 * pi
          vi = r * (Config::MOON_SEGS + 1) + s
          @unit_moon_x[vi] = sp * Math.cos(theta)
          @unit_moon_y[vi] = cp
          @unit_moon_z[vi] = sp * Math.sin(theta)
          s += 1
        end
        r += 1
      end

      m = 0
      mstride = Config::MOON_SEGS + 1
      while m < Config::MAX_MOONS
        vbase = m * Config::MOON_VERTS_ONE
        tbase = m * Config::MOON_TRIS_ONE * 3
        ti = 0
        r = 0
        while r < Config::MOON_RINGS
          s = 0
          while s < Config::MOON_SEGS
            a = vbase + r * mstride + s
            b = a + 1
            c = a + mstride
            d = c + 1
            @moon_idx[tbase + ti] = a; @moon_idx[tbase + ti + 1] = c; @moon_idx[tbase + ti + 2] = b
            @moon_idx[tbase + ti + 3] = b; @moon_idx[tbase + ti + 4] = c; @moon_idx[tbase + ti + 5] = d
            ti += 6
            s += 1
          end
          r += 1
        end
        m += 1
      end
      @moon_desc[0] = 0_u32
      @moon_desc[1] = 0_u32
      @moon_desc[2] = @moon_vx.address.to_u32
      @moon_desc[3] = @moon_vy.address.to_u32
      @moon_desc[4] = @moon_vz.address.to_u32
      @moon_desc[5] = @moon_col.address.to_u32
      @moon_desc[6] = @moon_idx.address.to_u32
      @moon_desc[7] = 4_u32 # Gouraud Z-buffered

      # Asteroid unit craggy 14-vertex polyhedron (2 poles + 2 staggered 6-vert rings = 24 tris)
      @unit_ast_x[0] = 0.0_f32; @unit_ast_y[0] = 1.08_f32; @unit_ast_z[0] = 0.05_f32
      @unit_ast_x[13] = -0.06_f32; @unit_ast_y[13] = -1.04_f32; @unit_ast_z[13] = 0.0_f32
      k = 0
      while k < 6
        ang1 = k.to_f32 * (pi / 3.0_f32)
        ang2 = ang1 + (pi / 6.0_f32)
        j1 = 0.82_f32 + ((k * 37) % 11).to_f32 * 0.032_f32
        j2 = 0.78_f32 + (((k + 3) * 53) % 11).to_f32 * 0.035_f32
        @unit_ast_x[1 + k] = Math.cos(ang1) * 0.88_f32 * j1
        @unit_ast_y[1 + k] = 0.44_f32 * j1
        @unit_ast_z[1 + k] = Math.sin(ang1) * 0.88_f32 * j1
        @unit_ast_x[7 + k] = Math.cos(ang2) * 0.90_f32 * j2
        @unit_ast_y[7 + k] = -0.44_f32 * j2
        @unit_ast_z[7 + k] = Math.sin(ang2) * 0.90_f32 * j2
        k += 1
      end

      ai = 0
      while ai < Config::NUM_ASTEROIDS
        vb = ai * Config::AST_VERTS_ONE
        tb = ai * Config::AST_TRIS_ONE * 3
        k = 0
        while k < 6
          kn = (k + 1) % 6
          u0 = vb + 1 + k
          u1 = vb + 1 + kn
          l0 = vb + 7 + k
          l1 = vb + 7 + kn
          # Top cap (6 tris)
          o = tb + k * 12
          @ast_idx[o] = vb; @ast_idx[o + 1] = u0; @ast_idx[o + 2] = u1
          # Mid band (12 tris)
          @ast_idx[o + 3] = u0; @ast_idx[o + 4] = l0; @ast_idx[o + 5] = u1
          @ast_idx[o + 6] = u1; @ast_idx[o + 7] = l0; @ast_idx[o + 8] = l1
          # Bottom cap (6 tris)
          @ast_idx[o + 9] = l0; @ast_idx[o + 10] = vb + 13; @ast_idx[o + 11] = l1
          k += 1
        end
        ai += 1
      end
      @ast_desc[0] = Config::MAX_AST_VERTS.to_u32
      @ast_desc[1] = Config::MAX_AST_TRIS.to_u32
      @ast_desc[2] = @ast_vx.address.to_u32
      @ast_desc[3] = @ast_vy.address.to_u32
      @ast_desc[4] = @ast_vz.address.to_u32
      @ast_desc[5] = @ast_col.address.to_u32
      @ast_desc[6] = @ast_idx.address.to_u32
      @ast_desc[7] = 4_u32

      # Nebula quads (6 quads)
      init_quad_uv_and_indices(@neb_vu, @neb_vv, @neb_idx, Config::NUM_NEBULAE)
      @neb_desc[0] = Config::MAX_NEB_VERTS.to_u32
      @neb_desc[1] = Config::MAX_NEB_TRIS.to_u32
      @neb_desc[2] = @neb_vx.address.to_u32
      @neb_desc[3] = @neb_vy.address.to_u32
      @neb_desc[4] = @neb_vz.address.to_u32
      @neb_desc[5] = @neb_vu.address.to_u32
      @neb_desc[6] = @neb_vv.address.to_u32
      @neb_desc[7] = @neb_col.address.to_u32
      @neb_desc[8] = @neb_idx.address.to_u32
      @neb_desc[9] = 126_u32 # 2(bilinear)|4(Gouraud)|8(ABE)|16(cutout)|32(clamp)|64(ZMSK read-only Z)

      # Comet + tail quads (66 quads)
      init_quad_uv_and_indices(@tail_vu, @tail_vv, @tail_idx, Config::MAX_TAIL_QUADS)
      @tail_desc[0] = Config::MAX_TAIL_VERTS.to_u32
      @tail_desc[1] = Config::MAX_TAIL_TRIS.to_u32
      @tail_desc[2] = @tail_vx.address.to_u32
      @tail_desc[3] = @tail_vy.address.to_u32
      @tail_desc[4] = @tail_vz.address.to_u32
      @tail_desc[5] = @tail_vu.address.to_u32
      @tail_desc[6] = @tail_vv.address.to_u32
      @tail_desc[7] = @tail_col.address.to_u32
      @tail_desc[8] = @tail_idx.address.to_u32
      @tail_desc[9] = 126_u32
    end

    private def init_quad_uv_and_indices(vu : Pointer(Float32), vv : Pointer(Float32), idx : Pointer(Int32), quads : Int32)
      q = 0
      while q < quads
        vb = q * 4
        tb = q * 6
        vu[vb] = 0.0_f32; vv[vb] = 0.0_f32
        vu[vb + 1] = 1.0_f32; vv[vb + 1] = 0.0_f32
        vu[vb + 2] = 1.0_f32; vv[vb + 2] = 1.0_f32
        vu[vb + 3] = 0.0_f32; vv[vb + 3] = 1.0_f32
        idx[tb] = vb; idx[tb + 1] = vb + 1; idx[tb + 2] = vb + 2
        idx[tb + 3] = vb; idx[tb + 4] = vb + 2; idx[tb + 5] = vb + 3
        q += 1
      end
    end

    private def respawn_star(i : Int32, random_z : Bool)
      # Keep an inner clear flight corridor right on the camera nose so stars whiz AROUND the cockpit!
      sx = rand_sym * Config::STAR_SPAN_X
      sy = rand_sym * Config::STAR_SPAN_Y
      if sx.abs < 1.6_f32 && sy.abs < 1.6_f32
        sx = sx >= 0.0_f32 ? sx + 2.4_f32 : sx - 2.4_f32
      end
      @st_x[i] = sx
      @st_y[i] = sy
      @st_z[i] = random_z ? (Config::STAR_Z_MIN + @rng.next_f32 * (Config::STAR_Z_MAX - Config::STAR_Z_MIN)) : (Config::STAR_Z_MAX - @rng.next_f32 * 14.0_f32)

      spec = @rng.next_int(0, 99)
      if spec < 28
        # O/B Blue-Cyan supergiant
        @st_r[i] = 155; @st_g[i] = 210; @st_b[i] = 255
      elsif spec < 64
        # A/F Crisp pure white star
        @st_r[i] = 240; @st_g[i] = 245; @st_b[i] = 255
      elsif spec < 86
        # G Warm golden sun
        @st_r[i] = 255; @st_g[i] = 222; @st_b[i] = 156
      else
        # K/M Amber-rose giant
        @st_r[i] = 255; @st_g[i] = 156; @st_b[i] = 120
      end
    end

    private def spawn_planet(slot : Int32, z_pos : Float32, force_ringed : Bool = false)
      @pl_active[slot] = 1
      kind = force_ringed ? 0 : @rng.next_int(0, 2)
      @pl_kind[slot] = kind
      @pl_has_ring[slot] = (force_ringed || kind == 0 || @rng.next_int(0, 2) == 0) ? 1 : 0

      side = (slot & 1) == 0 ? 1.0_f32 : -1.0_f32
      side = -side if (@planets_passed & 1) == 1
      rad = kind == 0 ? (4.6_f32 + @rng.next_f32 * 2.2_f32) : (2.8_f32 + @rng.next_f32 * 1.7_f32)
      @pl_rad[slot] = rad
      # Offset laterally so the starship skims breathtakingly close past the lit limb & rings!
      @pl_x[slot] = side * (rad * 1.45_f32 + 2.2_f32 + @rng.next_f32 * 4.5_f32)
      @pl_y[slot] = rand_sym * 4.8_f32
      @pl_z[slot] = z_pos
      @pl_spin[slot] = @rng.next_f32 * 6.28318_f32
      @pl_spin_vel[slot] = 0.012_f32 + @rng.next_f32 * 0.016_f32
      @pl_tilt_x[slot] = 0.28_f32 + @rng.next_f32 * 0.42_f32
      @pl_tilt_z[slot] = rand_sym * 0.48_f32
      @pl_moon_ang[slot] = @rng.next_f32 * 6.28318_f32
      @pl_moon_dist[slot] = @pl_has_ring[slot] != 0 ? (rad * 2.55_f32) : (rad * 1.85_f32)
      @pl_moon_rad[slot] = 0.48_f32 + @rng.next_f32 * 0.42_f32
    end

    private def respawn_asteroid(i : Int32, random_z : Bool)
      ang = @rng.next_f32 * 6.28318_f32
      dist = 3.2_f32 + @rng.next_f32 * 18.0_f32
      @ast_px[i] = Math.cos(ang) * dist
      @ast_py[i] = Math.sin(ang) * dist * 0.72_f32
      @ast_pz[i] = random_z ? (10.0_f32 + @rng.next_f32 * 115.0_f32) : (118.0_f32 + @rng.next_f32 * 24.0_f32)
      @ast_scale[i] = 0.55_f32 + @rng.next_f32 * 1.25_f32
      @ast_rx[i] = @rng.next_f32 * 6.28318_f32
      @ast_ry[i] = @rng.next_f32 * 6.28318_f32
      @ast_vrx[i] = 0.02_f32 + @rng.next_f32 * 0.045_f32
      @ast_vry[i] = 0.025_f32 + @rng.next_f32 * 0.05_f32
      @ast_tint[i] = @rng.next_int(0, 2)
    end

    private def respawn_nebula(i : Int32, random_z : Bool)
      @neb_px[i] = rand_sym * 36.0_f32
      @neb_py[i] = rand_sym * 22.0_f32
      @neb_pz[i] = random_z ? (28.0_f32 + i.to_f32 * 18.0_f32) : (128.0_f32 + @rng.next_f32 * 18.0_f32)
      @neb_rad[i] = 15.0_f32 + @rng.next_f32 * 14.0_f32
      pal = (i + @rng.next_int(0, 3)) & 3
      @neb_tint[i] = if pal == 0
                       pack_col(160, 56, 220, 0x36) # Magenta-violet nebula
                     elsif pal == 1
                       pack_col(42, 162, 235, 0x34) # Cyan Orion reflection cloud
                     elsif pal == 2
                       pack_col(235, 96, 68, 0x30) # Carina amber-crimson cloud
                     else
                       pack_col(64, 210, 168, 0x30) # Emerald pulsar veil
                     end
    end

    private def respawn_comet(c : Int32, random_z : Bool)
      side = c == 0 ? -1.0_f32 : 1.0_f32
      @com_x[c] = side * (14.0_f32 + @rng.next_f32 * 10.0_f32)
      @com_y[c] = (c == 0 ? 7.5_f32 : -6.5_f32) + rand_sym * 4.0_f32
      @com_z[c] = random_z ? (36.0_f32 + c.to_f32 * 44.0_f32) : (122.0_f32 + @rng.next_f32 * 18.0_f32)
      @com_vx[c] = -side * (0.16_f32 + @rng.next_f32 * 0.12_f32)
      @com_vy[c] = rand_sym * 0.06_f32
      @com_vz[c] = -(0.55_f32 + @rng.next_f32 * 0.35_f32)
    end

    private def seed_universe
      i = 0
      while i < Config::NUM_STARS
        respawn_star(i, true)
        i += 1
      end

      spawn_planet(0, 42.0_f32, true)
      spawn_planet(1, 88.0_f32, false)
      spawn_planet(2, 134.0_f32, false)

      i = 0
      while i < Config::NUM_ASTEROIDS
        respawn_asteroid(i, true)
        i += 1
      end

      i = 0
      while i < Config::NUM_NEBULAE
        respawn_nebula(i, true)
        i += 1
      end

      respawn_comet(0, true)
      respawn_comet(1, true)
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      @phase_timer += 1

      # DualShock 2 controls
      if Citrine.button_pressed?(0, Button::Select)
        @show_hud = !@show_hud
      end
      if Citrine.button_pressed?(0, Button::Triangle)
        @phase = (@phase + 1) & 3
        @phase_timer = 0
      end
      if Citrine.button_pressed?(0, Button::Circle)
        spawn_planet(0, 56.0_f32, true)
      end

      if @phase_timer >= Config::PHASE_DURATION_FRAMES
        @phase_timer = 0
        @phase = (@phase + 1) & 3
      end

      lx = Citrine.get_analog(0, 0)
      ly = Citrine.get_analog(0, 1)
      lx -= 0.85_f32 if Citrine.button_down?(0, Button::Left)
      lx += 0.85_f32 if Citrine.button_down?(0, Button::Right)
      ly -= 0.85_f32 if Citrine.button_down?(0, Button::Up)
      ly += 0.85_f32 if Citrine.button_down?(0, Button::Down)
      lx = 0.0_f32 if lx.abs < 0.12_f32
      ly = 0.0_f32 if ly.abs < 0.12_f32
      @steer_x = @steer_x * 0.90_f32 + lx * 0.95_f32
      @steer_y = @steer_y * 0.90_f32 - ly * 0.75_f32

      hyper_btn = Citrine.button_down?(0, Button::Cross)
      @target_speed = if hyper_btn || @phase == PHASE_HYPERWARP
                        2.65_f32
                      elsif @phase == PHASE_ASTEROIDS
                        1.18_f32
                      elsif @phase == PHASE_RING_SKIM
                        0.78_f32
                      else
                        0.92_f32
                      end
      @warp_speed += (@target_speed - @warp_speed) * 0.055_f32
      target_fov = @warp_speed > 1.7_f32 ? 60.0_f32 : 48.0_f32
      @cam_fov += (target_fov - @cam_fov) * 0.05_f32

      # Smooth cinematic starship S-curve weave & banking roll!
      t = @frame_count.to_f32 * 0.016_f32
      weave_x = Math.sin(t * 0.75_f32) * 3.4_f32 + @steer_x * 6.0_f32
      weave_y = Math.cos(t * 0.52_f32) * 2.1_f32 + @steer_y * 4.2_f32
      vel_x = weave_x - @cam_x
      @cam_x = weave_x
      @cam_y = weave_y
      @cam_z = 0.0_f32
      @cam_tx = @cam_x * 0.65_f32 + Math.cos(t * 0.75_f32) * 2.2_f32
      @cam_ty = @cam_y * 0.65_f32 - Math.sin(t * 0.52_f32) * 1.3_f32
      target_roll = -vel_x * 2.4_f32 + Math.sin(t * 0.42_f32) * 0.24_f32 - @steer_x * 0.42_f32
      @cam_roll += (target_roll - @cam_roll) * 0.08_f32

      # Advance planets (star Z advance is fused into update_all_meshes to avoid a second 640-star VM pass)
      pl_dz = @warp_speed * 0.62_f32
      s = 0
      while s < Config::MAX_PLANETS
        if @pl_active[s] != 0
          @pl_z[s] -= pl_dz
          @pl_spin[s] += @pl_spin_vel[s]
          @pl_moon_ang[s] += 0.032_f32
          if @pl_z[s] < -14.0_f32
            @planets_passed += 1
            furthest = 85.0_f32
            k = 0
            while k < Config::MAX_PLANETS
              furthest = @pl_z[k] if k != s && @pl_active[k] != 0 && @pl_z[k] > furthest
              k += 1
            end
            spawn_planet(s, furthest + 42.0_f32 + @rng.next_f32 * 16.0_f32, @phase == PHASE_RING_SKIM)
          end
        end
        s += 1
      end

      # Advance asteroids
      ast_dz = @warp_speed * (@phase == PHASE_ASTEROIDS ? 1.15_f32 : 0.78_f32)
      i = 0
      while i < Config::NUM_ASTEROIDS
        @ast_pz[i] -= ast_dz
        @ast_rx[i] += @ast_vrx[i]
        @ast_ry[i] += @ast_vry[i]
        if @ast_pz[i] < -4.0_f32
          respawn_asteroid(i, false)
        end
        i += 1
      end

      # Advance nebulae
      neb_dz = @warp_speed * 0.34_f32
      i = 0
      while i < Config::NUM_NEBULAE
        @neb_pz[i] -= neb_dz
        if @neb_pz[i] < 4.0_f32
          respawn_nebula(i, false)
        end
        i += 1
      end

      # Advance comets & emit ion-tail particles
      c = 0
      while c < Config::NUM_COMETS
        @com_x[c] += @com_vx[c]
        @com_y[c] += @com_vy[c]
        @com_z[c] += @com_vz[c] - @warp_speed * 0.48_f32
        if @com_z[c] < -3.0_f32 || @com_x[c].abs > 56.0_f32
          respawn_comet(c, false)
        else
          # Emit 1 ion-tail puff per comet per frame into ring buffer
          idx = @tp_cursor
          @tp_cursor = (@tp_cursor + 1) % Config::COMET_TAIL_PARTS
          @tp_x[idx] = @com_x[c] + rand_sym * 0.16_f32
          @tp_y[idx] = @com_y[c] + rand_sym * 0.16_f32
          @tp_z[idx] = @com_z[c] + 0.35_f32
          @tp_life[idx] = 1.0_f32
          @tp_rad[idx] = 0.62_f32
          @tp_kind[idx] = c
        end
        c += 1
      end

      i = 0
      while i < Config::COMET_TAIL_PARTS
        if @tp_life[i] > 0.0_f32
          @tp_life[i] -= 0.032_f32
          @tp_z[i] -= (@warp_speed * 0.38_f32 - 0.18_f32)
          @tp_rad[i] += 0.028_f32
          @tp_life[i] = 0.0_f32 if @tp_life[i] < 0.0_f32
        end
        i += 1
      end

      update_all_meshes

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
        Citrine.yield
      end
    end

    # Builds per-planet transformed STQ sphere (and optional ring annulus) right before draw call!
    def build_planet_mesh(slot : Int32)
      px = @pl_x[slot]
      py = @pl_y[slot]
      pz = @pl_z[slot]
      rad = @pl_rad[slot]
      cs = Math.cos(@pl_spin[slot])
      sn = Math.sin(@pl_spin[slot])
      ctx = Math.cos(@pl_tilt_x[slot])
      stx = Math.sin(@pl_tilt_x[slot])

      # Directional sunlight from upper-left-front (-0.62, +0.58, -0.52)
      lx = -0.62_f32
      ly = 0.58_f32
      lz = -0.52_f32

      pl_vx = @pl_vx
      pl_vy = @pl_vy
      pl_vz = @pl_vz
      pl_col = @pl_col
      unit_x = @unit_sph_x
      unit_y = @unit_sph_y
      unit_z = @unit_sph_z

      i = 0
      while i < Config::PLANET_VERTS
        ux = unit_x[i]
        uy = unit_y[i]
        uz = unit_z[i]

        # Spin around Y, then axial tilt around X
        rx = ux * cs - uz * sn
        rz0 = ux * sn + uz * cs
        ry = uy * ctx - rz0 * stx
        rz = uy * stx + rz0 * ctx

        pl_vx[i] = px + rx * rad
        pl_vy[i] = py + ry * rad
        pl_vz[i] = pz + rz * rad

        ndotl = rx * lx + ry * ly + rz * lz
        lit = ndotl > 0.0_f32 ? ndotl : 0.0_f32
        # MODULATE vertex color: cr in 26..174, cg in 26..170, cb in 36..180 (guaranteed 0..255)
        cr = (26.0_f32 + lit * 148.0_f32).to_i32
        cg = (26.0_f32 + lit * 144.0_f32).to_i32
        cb = (36.0_f32 + lit * 144.0_f32).to_i32
        pl_col[i] = 0x80000000_u32 | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
        i += 1
      end
    end

    def build_ring_mesh(slot : Int32)
      return if @pl_has_ring[slot] == 0
      px = @pl_x[slot]
      py = @pl_y[slot]
      pz = @pl_z[slot]
      rad = @pl_rad[slot]
      ctx = Math.cos(@pl_tilt_x[slot])
      stx = Math.sin(@pl_tilt_x[slot])
      lx = -0.62_f32
      lz = -0.52_f32

      rin = rad * 1.34_f32
      rout = rad * 2.38_f32
      ctz = Math.cos(@pl_tilt_z[slot])
      stz = Math.sin(@pl_tilt_z[slot])
      ring_vx = @ring_vx
      ring_vy = @ring_vy
      ring_vz = @ring_vz
      ring_col = @ring_col

      # Incremental 20-segment rotor (18 deg step: cos = 0.9510565, sin = 0.3090170)
      ang0 = @pl_spin[slot] * 0.35_f32
      ca = Math.cos(ang0)
      sa = Math.sin(ang0)
      dcos = 0.9510565_f32
      dsin = 0.3090170_f32
      c_lit = 0x76948A8E_u32
      c_dark = 0x764A4044_u32

      s = 0
      while s < Config::RING_SEGS
        y1 = -sa * stx
        z1 = sa * ctx
        bx = ca * ctz - y1 * stz
        by = ca * stz + y1 * ctz
        bz = z1

        v_in = s * 2
        v_out = v_in + 1
        ring_vx[v_in] = px + bx * rin
        ring_vy[v_in] = py + by * rin
        ring_vz[v_in] = pz + bz * rin
        ring_vx[v_out] = px + bx * rout
        ring_vy[v_out] = py + by * rout
        ring_vz[v_out] = pz + bz * rout

        c_ring = (ca * lx + bz * lz) > -0.35_f32 ? c_lit : c_dark
        ring_col[v_in] = c_ring
        ring_col[v_out] = c_ring

        nca = ca * dcos - sa * dsin
        sa = sa * dcos + ca * dsin
        ca = nca
        s += 1
      end
    end

    private def update_all_meshes
      # Camera-aligned right/up half-width offset for 3D warp-streak star ribbons
      cr = Math.cos(@cam_roll)
      sr = Math.sin(@cam_roll)
      ws = @warp_speed
      hyper = ws > 1.7_f32
      streak = 0.45_f32 + ws * (ws * 2.15_f32)
      inv_z_fade = 0.72_f32 / Config::STAR_Z_MAX

      star_vx = @star_vx
      star_vy = @star_vy
      star_vz = @star_vz
      star_col = @star_col
      st_x = @st_x
      st_y = @st_y
      st_z = @st_z
      st_r = @st_r
      st_g = @st_g
      st_b = @st_b

      i = 0
      while i < Config::NUM_STARS
        sz = st_z[i] - ws
        if sz <= Config::STAR_Z_MIN
          respawn_star(i, false)
          sz = st_z[i]
        else
          st_z[i] = sz
        end

        sx = st_x[i]
        sy = st_y[i]
        # Scale angular head thickness gently with Z so distant stars still rasterize >= 1.5 px wide!
        hw = 0.032_f32 + sz * 0.0024_f32
        ox = cr * hw
        oy = sr * hw

        vb = i * 3
        star_vx[vb] = sx - ox
        star_vy[vb] = sy - oy
        star_vz[vb] = sz

        star_vx[vb + 1] = sx + ox
        star_vy[vb + 1] = sy + oy
        star_vz[vb + 1] = sz

        star_vx[vb + 2] = sx
        star_vy[vb + 2] = sy
        star_vz[vb + 2] = sz + streak

        # Distance brightness & Doppler blue-shift during Hyperwarp
        fade = 1.15_f32 - sz * inv_z_fade
        fade = 0.30_f32 if fade < 0.30_f32
        fade = 1.0_f32 if fade > 1.0_f32
        sr_c = (st_r[i].to_f32 * fade).to_i32
        sg_c = (st_g[i].to_f32 * fade).to_i32
        sb_c = (st_b[i].to_f32 * fade).to_i32
        if hyper
          sr_c = (sr_c * 3) >> 2
          sg_c = sg_c + 24
          sb_c = 255
        end
        hr = sr_c + 36; hr = 255 if hr > 255
        hg = sg_c + 36; hg = 255 if hg > 255
        hb = sb_c + 36; hb = 255 if hb > 255
        head_col = 0x7A000000_u32 | (hb.to_u32 << 16) | (hg.to_u32 << 8) | hr.to_u32
        tail_col = 0x10000000_u32 | ((sb_c >> 1).to_u32 << 16) | ((sg_c // 3).to_u32 << 8) | (sr_c >> 2).to_u32
        star_col[vb] = head_col
        star_col[vb + 1] = head_col
        star_col[vb + 2] = tail_col
        i += 1
      end

      # Orbiting 3D Moons around active planets
      moon_vx = @moon_vx
      moon_vy = @moon_vy
      moon_vz = @moon_vz
      moon_col = @moon_col
      unit_mx = @unit_moon_x
      unit_my = @unit_moon_y
      unit_mz = @unit_moon_z
      moon_slot = 0
      s = 0
      while s < Config::MAX_PLANETS
        if @pl_active[s] != 0 && moon_slot < Config::MAX_MOONS
          ang = @pl_moon_ang[s]
          md = @pl_moon_dist[s]
          mr = @pl_moon_rad[s]
          mx = @pl_x[s] + Math.cos(ang) * md
          my = @pl_y[s] + Math.sin(ang * 0.7_f32) * (md * 0.28_f32)
          mz = @pl_z[s] + Math.sin(ang) * md

          vb = moon_slot * Config::MOON_VERTS_ONE
          vi = 0
          while vi < Config::MOON_VERTS_ONE
            nx = unit_mx[vi]
            ny = unit_my[vi]
            nz = unit_mz[vi]
            moon_vx[vb + vi] = mx + nx * mr
            moon_vy[vb + vi] = my + ny * mr
            moon_vz[vb + vi] = mz + nz * mr
            lit = nx * -0.62_f32 + ny * 0.58_f32 + nz * -0.52_f32
            lit = 0.0_f32 if lit < 0.0_f32
            v = (44.0_f32 + lit * 196.0_f32).to_i32
            vb_c = v + 14; vb_c = 255 if vb_c > 255
            moon_col[vb + vi] = 0x80000000_u32 | (vb_c.to_u32 << 16) | ((v + 4).to_u32 << 8) | v.to_u32
            vi += 1
          end
          moon_slot += 1
        end
        s += 1
      end
      @active_moon_tris = moon_slot * Config::MOON_TRIS_ONE
      @moon_desc[0] = (moon_slot * Config::MOON_VERTS_ONE).to_u32
      @moon_desc[1] = @active_moon_tris.to_u32

      # Tumbling 3D Asteroids
      ast_vx = @ast_vx
      ast_vy = @ast_vy
      ast_vz = @ast_vz
      ast_col = @ast_col
      unit_ax = @unit_ast_x
      unit_ay = @unit_ast_y
      unit_az = @unit_ast_z
      ai = 0
      while ai < Config::NUM_ASTEROIDS
        px = @ast_px[ai]
        py = @ast_py[ai]
        pz = @ast_pz[ai]
        sc = @ast_scale[ai]
        cx = Math.cos(@ast_rx[ai]); sx_a = Math.sin(@ast_rx[ai])
        cy = Math.cos(@ast_ry[ai]); sy_a = Math.sin(@ast_ry[ai])
        tint = @ast_tint[ai]
        vb = ai * Config::AST_VERTS_ONE

        vi = 0
        while vi < Config::AST_VERTS_ONE
          ux = unit_ax[vi]
          uy = unit_ay[vi]
          uz = unit_az[vi]
          # Rotate X then Y
          y1 = uy * cx - uz * sx_a
          z1 = uy * sx_a + uz * cx
          rx = ux * cy + z1 * sy_a
          rz = -ux * sy_a + z1 * cy

          ast_vx[vb + vi] = px + rx * sc
          ast_vy[vb + vi] = py + y1 * sc
          ast_vz[vb + vi] = pz + rz * sc

          lit = (rx * -0.60_f32 + y1 * 0.58_f32 + rz * -0.54_f32)
          lit = 0.0_f32 if lit < 0.0_f32
          base = (42.0_f32 + lit * 168.0_f32).to_i32
          if tint == 0
            ar = base + 18; ar = 255 if ar > 255
            ast_col[vb + vi] = 0x80000000_u32 | ((base - 10).to_u32 << 16) | ((base + 6).to_u32 << 8) | ar.to_u32
          elsif tint == 1
            ab = base + 28; ab = 255 if ab > 255
            ast_col[vb + vi] = 0x80000000_u32 | (ab.to_u32 << 16) | ((base + 8).to_u32 << 8) | (base - 8).to_u32
          else
            ast_col[vb + vi] = 0x80000000_u32 | ((base + 12).to_u32 << 16) | ((base + 10).to_u32 << 8) | (base + 10).to_u32
          end
          vi += 1
        end
        ai += 1
      end

      # Camera-facing Nebula billboards
      rx_b = cr
      ry_b = sr
      ux_b = -sr
      uy_b = cr

      i = 0
      while i < Config::NUM_NEBULAE
        write_billboard(
          @neb_vx, @neb_vy, @neb_vz, @neb_col, i,
          @neb_px[i], @neb_py[i], @neb_pz[i],
          @neb_rad[i], rx_b, ry_b, ux_b, uy_b, @neb_tint[i]
        )
        i += 1
      end

      # Comet glowing heads (quads 0..1) + 64 Ion-Tail billboards (quads 2..65)
      c = 0
      while c < Config::NUM_COMETS
        head_c = c == 0 ? pack_col(200, 248, 255, 0x80) : pack_col(255, 224, 156, 0x80)
        write_billboard(
          @tail_vx, @tail_vy, @tail_vz, @tail_col, c,
          @com_x[c], @com_y[c], @com_z[c],
          1.25_f32, rx_b, ry_b, ux_b, uy_b, head_c
        )
        c += 1
      end

      i = 0
      while i < Config::COMET_TAIL_PARTS
        qi = Config::NUM_COMETS + i
        life = @tp_life[i]
        if life <= 0.01_f32
          write_billboard(@tail_vx, @tail_vy, @tail_vz, @tail_col, qi, 0.0_f32, 0.0_f32, -50.0_f32, 0.01_f32, rx_b, ry_b, ux_b, uy_b, 0_u32)
        else
          a = (life * 92.0_f32).to_i32
          tc = if @tp_kind[i] == 0
                 pack_col((70.0_f32 * life).to_i32, (195.0_f32 * life).to_i32, 255, a)
               else
                 pack_col(255, (176.0_f32 * life).to_i32, (82.0_f32 * life).to_i32, a)
               end
          write_billboard(
            @tail_vx, @tail_vy, @tail_vz, @tail_col, qi,
            @tp_x[i], @tp_y[i], @tp_z[i],
            @tp_rad[i], rx_b, ry_b, ux_b, uy_b, tc
          )
        end
        i += 1
      end
    end

    private def write_billboard(
      vx : Pointer(Float32), vy : Pointer(Float32), vz : Pointer(Float32), col : Pointer(UInt32),
      quad_idx : Int32, cx : Float32, cy : Float32, cz : Float32,
      rad : Float32, rx : Float32, ry : Float32, ux : Float32, uy : Float32, c : UInt32,
    )
      vb = quad_idx * 4
      dx_r = rx * rad; dy_r = ry * rad
      dx_u = ux * rad; dy_u = uy * rad

      vx[vb] = cx - dx_r + dx_u; vy[vb] = cy - dy_r + dy_u; vz[vb] = cz
      vx[vb + 1] = cx + dx_r + dx_u; vy[vb + 1] = cy + dy_r + dy_u; vz[vb + 1] = cz
      vx[vb + 2] = cx + dx_r - dx_u; vy[vb + 2] = cy + dy_r - dy_u; vz[vb + 2] = cz
      vx[vb + 3] = cx - dx_r - dx_u; vy[vb + 3] = cy - dy_r - dy_u; vz[vb + 3] = cz

      col[vb] = c; col[vb + 1] = c; col[vb + 2] = c; col[vb + 3] = c
    end

    def sample_hardware_memory
      c0 = Pointer(UInt32).new(0x70000000_u32)[0]
      c1 = Pointer(UInt32).new(0x70003000_u32)[0]
      c2 = Pointer(UInt32).new(0x70003FFC_u32)[0]
      c3 = Pointer(UInt32).new(0x0047FFF0_u32)[0]
      c4 = Pointer(UInt32).new(0x01F00000_u32)[0]
      @canaries_ok = (c0 == 0xDEADBEEF_u32) && (c1 == 0xCAFEBABE_u32) && (c2 == 0xDEADC0DE_u32) &&
                     (c3 == 0xC1725C2A_u32) && (c4 == 0xBEEFCAFE_u32)
      heap_top = Pointer(UInt32).new(0x7000008C_u32)[0]
      free_b = Pointer(UInt32).new(0x700000B4_u32)[0]
      mapped = heap_top >= 0x00A00000_u32 ? (heap_top - 0x00A00000_u32) : 0_u32
      @last_live_bytes = mapped > free_b ? (mapped - free_b).to_i32 : 0
      @last_gc_cycles = Pointer(UInt32).new(0x700000B8_u32)[0].to_i32
      @last_explicit_allocs = Pointer(UInt32).new(0x700000BC_u32)[0].to_i32
    end

    private def start_telemetry_fiber
      Citrine.spawn do
        while true
          if tick = @channel.try_receive
            sample_hardware_memory
            c_str = @canaries_ok ? "OK" : "FAIL"
            hh = @clock.hours; mm = @clock.minutes; ss = @clock.seconds
            h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
            Citrine.make_vm_context(:starfield_telemetry) do
              msg = "[SOAK] FRAME=#{tick} STARS=#{Config::NUM_STARS} FLYBY=#{@planets_passed} PHASE=#{@phase} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
              debug_puts msg
            end
          else
            Citrine.yield
          end
        end
      end
    end

    def free
      return if @freed
      @freed = true
      @star_vx.free; @star_vy.free; @star_vz.free; @star_col.free; @star_idx.free; @star_desc.free
      @st_x.free; @st_y.free; @st_z.free; @st_r.free; @st_g.free; @st_b.free
      @pl_vx.free; @pl_vy.free; @pl_vz.free; @pl_vu.free; @pl_vv.free; @pl_col.free; @pl_idx.free; @pl_desc.free
      @unit_sph_x.free; @unit_sph_y.free; @unit_sph_z.free
      @ring_vx.free; @ring_vy.free; @ring_vz.free; @ring_vu.free; @ring_vv.free; @ring_col.free; @ring_idx.free; @ring_desc.free
      @moon_vx.free; @moon_vy.free; @moon_vz.free; @moon_col.free; @moon_idx.free; @moon_desc.free
      @unit_moon_x.free; @unit_moon_y.free; @unit_moon_z.free
      @pl_active.free; @pl_kind.free; @pl_has_ring.free; @pl_x.free; @pl_y.free; @pl_z.free
      @pl_rad.free; @pl_spin.free; @pl_spin_vel.free; @pl_tilt_x.free; @pl_tilt_z.free
      @pl_moon_ang.free; @pl_moon_dist.free; @pl_moon_rad.free
      @ast_vx.free; @ast_vy.free; @ast_vz.free; @ast_col.free; @ast_idx.free; @ast_desc.free
      @unit_ast_x.free; @unit_ast_y.free; @unit_ast_z.free
      @ast_px.free; @ast_py.free; @ast_pz.free; @ast_scale.free; @ast_rx.free; @ast_ry.free; @ast_vrx.free; @ast_vry.free; @ast_tint.free
      @neb_vx.free; @neb_vy.free; @neb_vz.free; @neb_vu.free; @neb_vv.free; @neb_col.free; @neb_idx.free; @neb_desc.free
      @neb_px.free; @neb_py.free; @neb_pz.free; @neb_rad.free; @neb_tint.free
      @tail_vx.free; @tail_vy.free; @tail_vz.free; @tail_vu.free; @tail_vv.free; @tail_col.free; @tail_idx.free; @tail_desc.free
      @com_x.free; @com_y.free; @com_z.free; @com_vx.free; @com_vy.free; @com_vz.free
      @tp_x.free; @tp_y.free; @tp_z.free; @tp_life.free; @tp_rad.free; @tp_kind.free
    end
  end
end
