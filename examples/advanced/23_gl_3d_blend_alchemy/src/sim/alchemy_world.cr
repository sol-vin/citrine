# 3D Citrine::GL Blend Alchemy & PlayStation 2 GS ALPHA_1 Optical Laboratory State
#
# Precomputes zero-churn trig tables, outward-CCW 3D icosahedron & octahedron meshes,
# and 3D orbiting photon particles so steady-state execution allocates 0 bytes/frame.

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"

module BlendAlchemy
  class AlchemyWorld
    getter clock : SimClock
    getter frame_count : Int32
    getter initial_seed : UInt32

    getter chamber : Int32        # 0=RGB Additive, 1=CMY Subtractive, 2=2-Pass Glass, 3=FIX+Modulo
    getter blend_override : Int32 # 0=Chamber Auto, 1..6=Manual BlendMode override
    getter colclamp_on : Bool
    getter zmsk_readonly : Bool
    getter auto_cycle : Bool
    getter show_hud : Bool

    getter cam_yaw : Float32
    getter cam_pitch : Float32
    getter cam_dist : Float32
    getter anim_deg : Float32

    # Precomputed trig tables for rings & spotlight cones
    getter ring_cos : Pointer(Float32)
    getter ring_sin : Pointer(Float32)
    getter cone_cos : Pointer(Float32)
    getter cone_sin : Pointer(Float32)

    # Outward-CCW unit icosahedron (12 verts, 20 faces) & octahedron (6 verts, 8 faces)
    getter ico_vx : Pointer(Float32)
    getter ico_vy : Pointer(Float32)
    getter ico_vz : Pointer(Float32)
    getter ico_idx : Pointer(Int32)

    getter oct_vx : Pointer(Float32)
    getter oct_vy : Pointer(Float32)
    getter oct_vz : Pointer(Float32)
    getter oct_idx : Pointer(Int32)

    # 3D Photon particle cloud
    getter ph_x : Pointer(Float32)
    getter ph_y : Pointer(Float32)
    getter ph_z : Pointer(Float32)
    getter ph_phase : Pointer(Float32)
    getter ph_hue : Pointer(Int32)

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    @chamber_timer : Int32
    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      hw_seed = seed != 0_u32 ? seed : (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles)
      hw_seed = 0x09A1C4E3_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      @clock = SimClock.new
      @frame_count = 0
      @chamber = @rng.next_int(0, Config::NUM_CHAMBERS - 1)
      @chamber_timer = 0
      @blend_override = 0
      @colclamp_on = true
      @zmsk_readonly = true
      @auto_cycle = true
      @show_hud = true

      @cam_yaw = @rng.next_f32 * 6.283185_f32
      @cam_pitch = 0.42_f32
      @cam_dist = 7.2_f32
      @anim_deg = @rng.next_f32 * 360.0_f32

      @ring_cos = Pointer(Float32).malloc(Config::RING_SEGMENTS + 1, 0.0_f32)
      @ring_sin = Pointer(Float32).malloc(Config::RING_SEGMENTS + 1, 0.0_f32)
      @cone_cos = Pointer(Float32).malloc(Config::CONE_SLICES + 1, 0.0_f32)
      @cone_sin = Pointer(Float32).malloc(Config::CONE_SLICES + 1, 0.0_f32)

      @ico_vx = Pointer(Float32).malloc(12, 0.0_f32)
      @ico_vy = Pointer(Float32).malloc(12, 0.0_f32)
      @ico_vz = Pointer(Float32).malloc(12, 0.0_f32)
      @ico_idx = Pointer(Int32).malloc(60, 0)

      @oct_vx = Pointer(Float32).malloc(6, 0.0_f32)
      @oct_vy = Pointer(Float32).malloc(6, 0.0_f32)
      @oct_vz = Pointer(Float32).malloc(6, 0.0_f32)
      @oct_idx = Pointer(Int32).malloc(24, 0)

      @ph_x = Pointer(Float32).malloc(Config::PHOTON_COUNT, 0.0_f32)
      @ph_y = Pointer(Float32).malloc(Config::PHOTON_COUNT, 0.0_f32)
      @ph_z = Pointer(Float32).malloc(Config::PHOTON_COUNT, 0.0_f32)
      @ph_phase = Pointer(Float32).malloc(Config::PHOTON_COUNT, 0.0_f32)
      @ph_hue = Pointer(Int32).malloc(Config::PHOTON_COUNT, 0)

      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      build_trig_tables
      build_polyhedra
      init_photons
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def build_trig_tables
      i = 0
      while i <= Config::RING_SEGMENTS
        ang = (i.to_f32 / Config::RING_SEGMENTS.to_f32) * 6.2831853_f32
        @ring_cos[i] = Math.cos(ang)
        @ring_sin[i] = Math.sin(ang)
        i += 1
      end

      j = 0
      while j <= Config::CONE_SLICES
        ang = (j.to_f32 / Config::CONE_SLICES.to_f32) * 6.2831853_f32
        @cone_cos[j] = Math.cos(ang)
        @cone_sin[j] = Math.sin(ang)
        j += 1
      end
    end

    private def set_v3(vx : Pointer(Float32), vy : Pointer(Float32), vz : Pointer(Float32), idx : Int32, x : Float32, y : Float32, z : Float32)
      len = Math.sqrt(x * x + y * y + z * z)
      inv = len > 0.0001_f32 ? (1.0_f32 / len) : 1.0_f32
      vx[idx] = x * inv
      vy[idx] = y * inv
      vz[idx] = z * inv
    end

    private def set_outward_face(vx : Pointer(Float32), vy : Pointer(Float32), vz : Pointer(Float32), idx_buf : Pointer(Int32), f : Int32, a : Int32, b : Int32, c : Int32)
      ax = vx[a]; ay = vy[a]; az = vz[a]
      e1x = vx[b] - ax; e1y = vy[b] - ay; e1z = vz[b] - az
      e2x = vx[c] - ax; e2y = vy[c] - ay; e2z = vz[c] - az
      nx = e1y * e2z - e1z * e2y
      ny = e1z * e2x - e1x * e2z
      nz = e1x * e2y - e1y * e2x
      dot = nx * ax + ny * ay + nz * az
      base = f * 3
      idx_buf[base] = a
      if dot >= 0.0_f32
        idx_buf[base + 1] = b
        idx_buf[base + 2] = c
      else
        idx_buf[base + 1] = c
        idx_buf[base + 2] = b
      end
    end

    private def build_polyhedra
      # Unit Octahedron (6 vertices, 8 faces)
      set_v3(@oct_vx, @oct_vy, @oct_vz, 0, 0.0_f32, 1.0_f32, 0.0_f32)
      set_v3(@oct_vx, @oct_vy, @oct_vz, 1, 0.0_f32, -1.0_f32, 0.0_f32)
      set_v3(@oct_vx, @oct_vy, @oct_vz, 2, 1.0_f32, 0.0_f32, 0.0_f32)
      set_v3(@oct_vx, @oct_vy, @oct_vz, 3, -1.0_f32, 0.0_f32, 0.0_f32)
      set_v3(@oct_vx, @oct_vy, @oct_vz, 4, 0.0_f32, 0.0_f32, 1.0_f32)
      set_v3(@oct_vx, @oct_vy, @oct_vz, 5, 0.0_f32, 0.0_f32, -1.0_f32)

      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 0, 0, 4, 2)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 1, 0, 2, 5)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 2, 0, 5, 3)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 3, 0, 3, 4)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 4, 1, 2, 4)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 5, 1, 5, 2)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 6, 1, 3, 5)
      set_outward_face(@oct_vx, @oct_vy, @oct_vz, @oct_idx, 7, 1, 4, 3)

      # Unit Icosahedron (12 vertices, 20 faces)
      phi = 1.618034_f32
      set_v3(@ico_vx, @ico_vy, @ico_vz, 0, -1.0_f32, phi, 0.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 1, 1.0_f32, phi, 0.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 2, -1.0_f32, -phi, 0.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 3, 1.0_f32, -phi, 0.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 4, 0.0_f32, -1.0_f32, phi)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 5, 0.0_f32, 1.0_f32, phi)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 6, 0.0_f32, -1.0_f32, -phi)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 7, 0.0_f32, 1.0_f32, -phi)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 8, phi, 0.0_f32, -1.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 9, phi, 0.0_f32, 1.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 10, -phi, 0.0_f32, -1.0_f32)
      set_v3(@ico_vx, @ico_vy, @ico_vz, 11, -phi, 0.0_f32, 1.0_f32)

      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 0, 0, 11, 5)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 1, 0, 5, 1)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 2, 0, 1, 7)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 3, 0, 7, 10)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 4, 0, 10, 11)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 5, 1, 5, 9)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 6, 5, 11, 4)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 7, 11, 10, 2)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 8, 10, 7, 6)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 9, 7, 1, 8)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 10, 3, 9, 4)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 11, 3, 4, 2)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 12, 3, 2, 6)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 13, 3, 6, 8)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 14, 3, 8, 9)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 15, 4, 9, 5)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 16, 2, 4, 11)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 17, 6, 2, 10)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 18, 8, 6, 7)
      set_outward_face(@ico_vx, @ico_vy, @ico_vz, @ico_idx, 19, 9, 8, 1)
    end

    private def init_photons
      i = 0
      while i < Config::PHOTON_COUNT
        @ph_phase[i] = @rng.next_f32 * 6.283185_f32
        @ph_hue[i] = i % 3
        r = 0.65_f32 + @rng.next_f32 * 1.95_f32
        ang = @ph_phase[i]
        @ph_x[i] = Math.cos(ang) * r
        @ph_y[i] = -0.7_f32 + @rng.next_f32 * 2.1_f32
        @ph_z[i] = Math.sin(ang) * r
        i += 1
      end
    end

    def active_blend_mode_for(default_mode : BlendMode) : BlendMode
      if @blend_override == 1
        BlendMode::Alpha
      elsif @blend_override == 2
        BlendMode::Additive
      elsif @blend_override == 3
        BlendMode::Subtractive
      elsif @blend_override == 4
        BlendMode::FixedMix
      elsif @blend_override == 5
        BlendMode::Difference
      elsif @blend_override == 6
        BlendMode::PureAdd
      else
        default_mode
      end
    end

    def active_colclamp : Bool
      if @chamber == 3 && @colclamp_on
        # In Chamber 3 auto-showcase, pulse COLCLAMP=0 for second half of chamber cycle so user sees modulo fringes!
        (@chamber_timer % 300) < 170
      else
        @colclamp_on
      end
    end

    def pulsed_fix_value : Int32
      s = Math.sin(@frame_count.to_f32 * 0.045_f32)
      v = 56 + (s * 42.0_f32).to_i32
      v < 16 ? 16 : (v > 116 ? 116 : v)
    end

    def chamber_name : String
      if @chamber == 0
        "1/4 RGB ADDITIVE LIGHT CONES (Cs*As + Cd)"
      elsif @chamber == 1
        "2/4 CMY SUBTRACTIVE FILTERS (Cd - Cs*As)"
      elsif @chamber == 2
        "3/4 2-PASS CULL STAINED-GLASS POLYHEDRA"
      else
        "4/4 PS2 FIX X-RAY GIMBAL & COLCLAMP=0 WRAP"
      end
    end

    def blend_override_name : String
      if @blend_override == 0
        "AUTO"
      elsif @blend_override == 1
        "ALPHA (0x44)"
      elsif @blend_override == 2
        "ADD (0x48)"
      elsif @blend_override == 3
        "SUB (0x42)"
      elsif @blend_override == 4
        "FIX (0x64)"
      elsif @blend_override == 5
        "DIFF (0x01)"
      else
        "PURE+ (0x68)"
      end
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      @chamber_timer += 1

      handle_input

      if @auto_cycle && @chamber_timer >= Config::CHAMBER_DURATION_FR
        @chamber = (@chamber + 1) % Config::NUM_CHAMBERS
        @chamber_timer = 0
      end

      @anim_deg += 0.85_f32
      while @anim_deg >= 360.0_f32
        @anim_deg -= 360.0_f32
      end

      @cam_yaw += 0.0065_f32
      while @cam_yaw >= 6.2831853_f32
        @cam_yaw -= 6.2831853_f32
      end

      # Animate 3D photon particles
      t = @frame_count.to_f32 * 0.025_f32
      i = 0
      while i < Config::PHOTON_COUNT
        ph = @ph_phase[i] + t * (0.6_f32 + (i % 5).to_f32 * 0.14_f32)
        rad = 0.75_f32 + 1.45_f32 * (0.5_f32 + 0.5_f32 * Math.sin(ph * 0.7_f32 + i.to_f32))
        @ph_x[i] = Math.cos(ph) * rad
        @ph_z[i] = Math.sin(ph) * rad
        @ph_y[i] = -0.55_f32 + 1.15_f32 * (0.5_f32 + 0.5_f32 * Math.cos(ph * 1.15_f32))
        i += 1
      end

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
      end
    end

    private def handle_input
      if Citrine.button_pressed?(0, Button::Triangle)
        @chamber = (@chamber + 1) % Config::NUM_CHAMBERS
        @chamber_timer = 0
      end
      if Citrine.button_pressed?(0, Button::Circle)
        @blend_override = (@blend_override + 1) % 7
      end
      if Citrine.button_pressed?(0, Button::Square)
        @colclamp_on = !@colclamp_on
      end
      if Citrine.button_pressed?(0, Button::Cross)
        @zmsk_readonly = !@zmsk_readonly
      end
      if Citrine.button_pressed?(0, Button::Select)
        @show_hud = !@show_hud
      end

      if Citrine.button_down?(0, Button::Left)
        @cam_yaw -= 0.028_f32
      elsif Citrine.button_down?(0, Button::Right)
        @cam_yaw += 0.028_f32
      end
      if Citrine.button_down?(0, Button::Up)
        @cam_pitch += 0.018_f32
        @cam_pitch = 1.15_f32 if @cam_pitch > 1.15_f32
      elsif Citrine.button_down?(0, Button::Down)
        @cam_pitch -= 0.018_f32
        @cam_pitch = -0.15_f32 if @cam_pitch < -0.15_f32
      end

      lx = Citrine.get_analog(0, 0)
      ly = Citrine.get_analog(0, 1)
      if lx.abs > 0.2_f32
        @cam_yaw += lx * 0.032_f32
      end
      if ly.abs > 0.2_f32
        @cam_pitch -= ly * 0.022_f32
        @cam_pitch = 1.15_f32 if @cam_pitch > 1.15_f32
        @cam_pitch = -0.15_f32 if @cam_pitch < -0.15_f32
      end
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
            Citrine.make_vm_context(:alchemy_telemetry) do
              msg = "[SOAK] FRAME=#{tick} CHAMBER=#{@chamber} OVR=#{@blend_override} CLAMP=#{@colclamp_on ? 1 : 0} ZMSK=#{@zmsk_readonly ? 1 : 0} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @ring_cos.free; @ring_sin.free
      @cone_cos.free; @cone_sin.free
      @ico_vx.free; @ico_vy.free; @ico_vz.free; @ico_idx.free
      @oct_vx.free; @oct_vy.free; @oct_vz.free; @oct_idx.free
      @ph_x.free; @ph_y.free; @ph_z.free; @ph_phase.free; @ph_hue.free
    end
  end
end
