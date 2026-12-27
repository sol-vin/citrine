# 3D GL Crystal Cathedral Simulation & Multi-Pass Optical State
# Precomputes rose-window trig tables, stained-glass jewel colors, and 3D dust motes with 0 B/frame heap churn.

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"
require "./cathedral_textures"

module CrystalCathedral
  class CathedralWorld
    getter clock : SimClock
    getter textures : CathedralTextures
    getter frame_count : Int32
    getter initial_seed : UInt32

    getter light_theme : Int32 # 0=Golden Dawn (Additive), 1=Astral Prism (PureAdd+Fix), 2=Solar Eclipse (Subtractive)
    getter floor_mode : Int32  # 0=Crystal Mirror (alpha 148), 1=Polished Marble (alpha 196), 2=Solid Stone (alpha 252)
    getter show_godrays : Bool
    getter show_mirror : Bool
    getter show_hud : Bool

    getter cam_yaw : Float32
    getter cam_pitch : Float32
    getter rose_deg : Float32
    getter mobius_deg : Float32

    # Precomputed 16-petal rose window trig & jewel palette
    getter rose_cos : Pointer(Float32)
    getter rose_sin : Pointer(Float32)
    getter petal_r : Pointer(Int32)
    getter petal_g : Pointer(Int32)
    getter petal_b : Pointer(Int32)

    # Precomputed 32-segment Möbius crystal ribbon unit circle
    getter mob_cos : Pointer(Float32)
    getter mob_sin : Pointer(Float32)
    getter mob_half_cos : Pointer(Float32)
    getter mob_half_sin : Pointer(Float32)

    # Floating 3D golden/prism dust motes in sunbeams
    getter mote_x : Pointer(Float32)
    getter mote_y : Pointer(Float32)
    getter mote_z : Pointer(Float32)
    getter mote_phase : Pointer(Float32)

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    @theme_timer : Int32
    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      hw_seed = seed != 0_u32 ? seed : (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles)
      hw_seed = 0x11CA74ED_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      @clock = SimClock.new
      @textures = CathedralTextures.new
      @frame_count = 0
      @light_theme = @rng.next_int(0, Config::NUM_THEMES - 1)
      @theme_timer = 0
      @floor_mode = 0
      @show_godrays = true
      @show_mirror = true
      @show_hud = true

      @cam_yaw = -0.35_f32 + @rng.next_f32 * 0.70_f32
      @cam_pitch = 0.24_f32
      @rose_deg = @rng.next_f32 * 360.0_f32
      @mobius_deg = @rng.next_f32 * 360.0_f32

      rp = Config::ROSE_PETALS + 1
      @rose_cos = Pointer(Float32).malloc(rp, 0.0_f32)
      @rose_sin = Pointer(Float32).malloc(rp, 0.0_f32)
      @petal_r = Pointer(Int32).malloc(rp, 255)
      @petal_g = Pointer(Int32).malloc(rp, 128)
      @petal_b = Pointer(Int32).malloc(rp, 64)

      ms = Config::MOBIUS_SEGMENTS + 1
      @mob_cos = Pointer(Float32).malloc(ms, 0.0_f32)
      @mob_sin = Pointer(Float32).malloc(ms, 0.0_f32)
      @mob_half_cos = Pointer(Float32).malloc(ms, 0.0_f32)
      @mob_half_sin = Pointer(Float32).malloc(ms, 0.0_f32)

      @mote_x = Pointer(Float32).malloc(Config::MOTE_COUNT, 0.0_f32)
      @mote_y = Pointer(Float32).malloc(Config::MOTE_COUNT, 0.0_f32)
      @mote_z = Pointer(Float32).malloc(Config::MOTE_COUNT, 0.0_f32)
      @mote_phase = Pointer(Float32).malloc(Config::MOTE_COUNT, 0.0_f32)

      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      build_tables
      init_motes
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def build_tables
      i = 0
      while i <= Config::ROSE_PETALS
        ang = (i.to_f32 / Config::ROSE_PETALS.to_f32) * 6.2831853_f32
        @rose_cos[i] = Math.cos(ang)
        @rose_sin[i] = Math.sin(ang)
        k = i % 4
        if k == 0
          @petal_r[i] = 255; @petal_g[i] = 68; @petal_b[i] = 118 # Ruby Crimson
        elsif k == 1
          @petal_r[i] = 255; @petal_g[i] = 196; @petal_b[i] = 46 # Citrine Gold
        elsif k == 2
          @petal_r[i] = 52; @petal_g[i] = 182; @petal_b[i] = 255 # Chartres Sapphire
        else
          @petal_r[i] = 54; @petal_g[i] = 232; @petal_b[i] = 168 # Emerald Beryl
        end
        i += 1
      end

      j = 0
      while j <= Config::MOBIUS_SEGMENTS
        u = (j.to_f32 / Config::MOBIUS_SEGMENTS.to_f32) * 6.2831853_f32
        @mob_cos[j] = Math.cos(u)
        @mob_sin[j] = Math.sin(u)
        @mob_half_cos[j] = Math.cos(u * 0.5_f32)
        @mob_half_sin[j] = Math.sin(u * 0.5_f32)
        j += 1
      end
    end

    private def init_motes
      i = 0
      while i < Config::MOTE_COUNT
        @mote_phase[i] = @rng.next_f32 * 6.283185_f32
        @mote_x[i] = -1.8_f32 + @rng.next_f32 * 3.6_f32
        @mote_y[i] = 0.25_f32 + @rng.next_f32 * 2.8_f32
        @mote_z[i] = -2.8_f32 + @rng.next_f32 * 4.8_f32
        i += 1
      end
    end

    def floor_alpha : Int32
      if @floor_mode == 0
        152
      elsif @floor_mode == 1
        198
      else
        250
      end
    end

    def theme_name : String
      if @light_theme == 0
        "1/3 GOLDEN DAWN (ADDITIVE GOD-RAYS)"
      elsif @light_theme == 1
        "2/3 ASTRAL PRISM (PUREADD + FIX)"
      else
        "3/3 SOLAR ECLIPSE (SUBTRACTIVE BEAMS)"
      end
    end

    def floor_mode_name : String
      if @floor_mode == 0
        "CRYSTAL MIRROR (59%)"
      elsif @floor_mode == 1
        "POLISHED MARBLE (78%)"
      else
        "SOLID SLATE (98%)"
      end
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      @theme_timer += 1

      handle_input

      if @theme_timer >= Config::THEME_DURATION_FR
        @light_theme = (@light_theme + 1) % Config::NUM_THEMES
        @theme_timer = 0
      end

      @rose_deg += 0.45_f32
      while @rose_deg >= 360.0_f32
        @rose_deg -= 360.0_f32
      end

      @mobius_deg += 1.05_f32
      while @mobius_deg >= 360.0_f32
        @mobius_deg -= 360.0_f32
      end

      # Gentle autonomous camera sway down the cathedral nave
      if !Citrine.button_down?(0, Button::Left) && !Citrine.button_down?(0, Button::Right)
        @cam_yaw = Math.sin(@frame_count.to_f32 * 0.0065_f32) * 0.56_f32
      end

      t = @frame_count.to_f32 * 0.02_f32
      i = 0
      while i < Config::MOTE_COUNT
        ph = @mote_phase[i] + t
        @mote_y[i] = 0.25_f32 + 2.55_f32 * (0.5_f32 + 0.5_f32 * Math.sin(ph * 0.7_f32 + i.to_f32))
        @mote_x[i] = Math.sin(ph * 0.9_f32 + i.to_f32 * 1.3_f32) * 1.75_f32
        @mote_z[i] = -2.6_f32 + ((i.to_f32 / Config::MOTE_COUNT.to_f32) * 4.8_f32) + Math.cos(ph) * 0.25_f32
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
        @light_theme = (@light_theme + 1) % Config::NUM_THEMES
        @theme_timer = 0
      end
      if Citrine.button_pressed?(0, Button::Circle)
        @floor_mode = (@floor_mode + 1) % 3
      end
      if Citrine.button_pressed?(0, Button::Square)
        @show_godrays = !@show_godrays
      end
      if Citrine.button_pressed?(0, Button::Cross)
        @show_mirror = !@show_mirror
      end
      if Citrine.button_pressed?(0, Button::Select)
        @show_hud = !@show_hud
      end

      if Citrine.button_down?(0, Button::Left)
        @cam_yaw -= 0.024_f32
        @cam_yaw = -1.05_f32 if @cam_yaw < -1.05_f32
      elsif Citrine.button_down?(0, Button::Right)
        @cam_yaw += 0.024_f32
        @cam_yaw = 1.05_f32 if @cam_yaw > 1.05_f32
      end
      if Citrine.button_down?(0, Button::Up)
        @cam_pitch += 0.016_f32
        @cam_pitch = 0.72_f32 if @cam_pitch > 0.72_f32
      elsif Citrine.button_down?(0, Button::Down)
        @cam_pitch -= 0.016_f32
        @cam_pitch = 0.08_f32 if @cam_pitch < 0.08_f32
      end

      lx = Citrine.get_analog(0, 0)
      ly = Citrine.get_analog(0, 1)
      if lx.abs > 0.2_f32
        @cam_yaw += lx * 0.028_f32
        @cam_yaw = -1.05_f32 if @cam_yaw < -1.05_f32
        @cam_yaw = 1.05_f32 if @cam_yaw > 1.05_f32
      end
      if ly.abs > 0.2_f32
        @cam_pitch -= ly * 0.02_f32
        @cam_pitch = 0.72_f32 if @cam_pitch > 0.72_f32
        @cam_pitch = 0.08_f32 if @cam_pitch < 0.08_f32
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
            Citrine.make_vm_context(:cathedral_telemetry) do
              msg = "[SOAK] FRAME=#{tick} THEME=#{@light_theme} FLOOR=#{@floor_mode} MIRROR=#{@show_mirror ? 1 : 0} RAYS=#{@show_godrays ? 1 : 0} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @rose_cos.free; @rose_sin.free
      @petal_r.free; @petal_g.free; @petal_b.free
      @mob_cos.free; @mob_sin.free
      @mob_half_cos.free; @mob_half_sin.free
      @mote_x.free; @mote_y.free; @mote_z.free; @mote_phase.free
    end
  end
end
