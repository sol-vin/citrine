# 3D Color-Space Gamuts (RGB Cube / HSV Cone) & STQ Tomographic Volume Simulation State
# Zero steady-state heap allocations: precomputes hue wheel RGBs and trig tables once at init.

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"
require "./volume_textures"

module ColorSpaceVolume
  class VolumeWorld
    getter clock : SimClock
    getter textures : VolumeTextures
    getter frame_count : Int32
    getter initial_seed : UInt32

    getter space_mode : Int32   # 0=3D RGB Cube Volume, 1=3D HSV Cone & Helix, 2=STQ Tomographic Nebula
    getter blend_regime : Int32 # 0=Mode Auto, 1=Alpha, 2=Additive, 3=Subtractive
    getter dense_slices : Bool
    getter show_lattice : Bool
    getter show_hud : Bool

    getter cam_yaw : Float32
    getter cam_pitch : Float32
    getter cam_dist : Float32
    getter slice_sweep : Float32
    getter spin_deg : Float32

    # Precomputed 24-segment HSV hue wheel trig & pure saturated RGB bytes
    getter hue_cos : Pointer(Float32)
    getter hue_sin : Pointer(Float32)
    getter hue_r : Pointer(Int32)
    getter hue_g : Pointer(Int32)
    getter hue_b : Pointer(Int32)

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    @mode_timer : Int32
    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      hw_seed = seed != 0_u32 ? seed : (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles)
      hw_seed = 0x10C01025_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      @clock = SimClock.new
      @textures = VolumeTextures.new
      @frame_count = 0
      @space_mode = @rng.next_int(0, Config::NUM_MODES - 1)
      @mode_timer = 0
      @blend_regime = 0
      @dense_slices = true
      @show_lattice = true
      @show_hud = true

      @cam_yaw = @rng.next_f32 * 6.283185_f32
      @cam_pitch = 0.44_f32
      @cam_dist = 6.5_f32
      @slice_sweep = 0.0_f32
      @spin_deg = @rng.next_f32 * 360.0_f32

      n = Config::HUE_SEGMENTS + 1
      @hue_cos = Pointer(Float32).malloc(n, 0.0_f32)
      @hue_sin = Pointer(Float32).malloc(n, 0.0_f32)
      @hue_r = Pointer(Int32).malloc(n, 255)
      @hue_g = Pointer(Int32).malloc(n, 0)
      @hue_b = Pointer(Int32).malloc(n, 0)

      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      build_hue_wheel
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def build_hue_wheel
      i = 0
      while i <= Config::HUE_SEGMENTS
        frac = (i % Config::HUE_SEGMENTS).to_f32 / Config::HUE_SEGMENTS.to_f32
        ang = frac * 6.2831853_f32
        @hue_cos[i] = Math.cos(ang)
        @hue_sin[i] = Math.sin(ang)

        # Pure HSV (h = frac * 6, s = 1, v = 1) -> RGB 0..255
        h6 = frac * 6.0_f32
        sec = h6.to_i32
        f = h6 - sec.to_f32
        q = ((1.0_f32 - f) * 255.0_f32).to_i32
        t = (f * 255.0_f32).to_i32
        if sec == 0
          @hue_r[i] = 255; @hue_g[i] = t; @hue_b[i] = 0
        elsif sec == 1
          @hue_r[i] = q; @hue_g[i] = 255; @hue_b[i] = 0
        elsif sec == 2
          @hue_r[i] = 0; @hue_g[i] = 255; @hue_b[i] = t
        elsif sec == 3
          @hue_r[i] = 0; @hue_g[i] = q; @hue_b[i] = 255
        elsif sec == 4
          @hue_r[i] = t; @hue_g[i] = 0; @hue_b[i] = 255
        else
          @hue_r[i] = 255; @hue_g[i] = 0; @hue_b[i] = q
        end
        i += 1
      end
    end

    def resolved_blend_mode(default_mode : BlendMode) : BlendMode
      if @blend_regime == 1
        BlendMode::Alpha
      elsif @blend_regime == 2
        BlendMode::Additive
      elsif @blend_regime == 3
        BlendMode::Subtractive
      else
        default_mode
      end
    end

    def mode_title : String
      if @space_mode == 0
        "1/3 3D RGB COLOR-SPACE CUBE VOLUME"
      elsif @space_mode == 1
        "2/3 3D HSV CHROMATIC CONE & DOUBLE HELIX"
      else
        "3/3 20-SLICE STQ TOMOGRAPHIC NEBULA VOLUME"
      end
    end

    def regime_name : String
      if @blend_regime == 0
        "AUTO"
      elsif @blend_regime == 1
        "ALPHA ATTENUATION"
      elsif @blend_regime == 2
        "ADDITIVE EMISSION"
      else
        "SUBTRACTIVE INK"
      end
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      @mode_timer += 1

      handle_input

      if @mode_timer >= Config::MODE_DURATION_FR
        @space_mode = (@space_mode + 1) % Config::NUM_MODES
        @mode_timer = 0
      end

      @cam_yaw += 0.0075_f32
      while @cam_yaw >= 6.2831853_f32
        @cam_yaw -= 6.2831853_f32
      end

      @spin_deg += 0.7_f32
      while @spin_deg >= 360.0_f32
        @spin_deg -= 360.0_f32
      end

      @slice_sweep = Math.sin(@frame_count.to_f32 * 0.03_f32)

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
      end
    end

    private def handle_input
      if Citrine.button_pressed?(0, Button::Triangle)
        @space_mode = (@space_mode + 1) % Config::NUM_MODES
        @mode_timer = 0
      end
      if Citrine.button_pressed?(0, Button::Circle)
        @blend_regime = (@blend_regime + 1) % 4
      end
      if Citrine.button_pressed?(0, Button::Square)
        @dense_slices = !@dense_slices
      end
      if Citrine.button_pressed?(0, Button::Cross)
        @show_lattice = !@show_lattice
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
        @cam_pitch = 1.18_f32 if @cam_pitch > 1.18_f32
      elsif Citrine.button_down?(0, Button::Down)
        @cam_pitch -= 0.018_f32
        @cam_pitch = -0.55_f32 if @cam_pitch < -0.55_f32
      end

      lx = Citrine.get_analog(0, 0)
      ly = Citrine.get_analog(0, 1)
      @cam_yaw += lx * 0.032_f32 if lx.abs > 0.2_f32
      if ly.abs > 0.2_f32
        @cam_pitch -= ly * 0.022_f32
        @cam_pitch = 1.18_f32 if @cam_pitch > 1.18_f32
        @cam_pitch = -0.55_f32 if @cam_pitch < -0.55_f32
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
            Citrine.make_vm_context(:volume_telemetry) do
              msg = "[SOAK] FRAME=#{tick} SPACE=#{@space_mode} REGIME=#{@blend_regime} DENSE=#{@dense_slices ? 1 : 0} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @textures.free
      @hue_cos.free; @hue_sin.free
      @hue_r.free; @hue_g.free; @hue_b.free
    end
  end
end
