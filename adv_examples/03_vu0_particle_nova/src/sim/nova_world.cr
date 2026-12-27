# 3D VU0 SIMD Particle Storm Simulation World (2,048 default / 4,096 overdrive)
# Uses COP2/VU0 Macro Mode 4-wide force-field integration + direct UCAB GIF DMA additive flushing.

require "citrine"
require "citrine/rng"
require "citrine/hardware/vu0"
require "../config"
require "./clock"

module ParticleNova
  class NovaWorld
    getter px : Pointer(Float32)
    getter py : Pointer(Float32)
    getter pz : Pointer(Float32)
    getter vx : Pointer(Float32)
    getter vy : Pointer(Float32)
    getter vz : Pointer(Float32)
    getter life : Pointer(Float32)
    getter max_life : Pointer(Float32)
    getter seed : Pointer(UInt32)
    getter part_desc : Pointer(UInt32)

    getter active_count : Int32
    getter last_drawn : Int32
    getter mode : Int32
    getter frame_count : Int32
    getter clock : SimClock
    getter cam_angle : Float32
    getter cam_height : Float32
    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    @rng : Citrine::RNG::PRNG
    @sim_time : Float32
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      eff_seed = seed == 0_u32 ? (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles) : seed
      eff_seed = 0x90FA2048_u32 if eff_seed == 0_u32
      cap = Config::MAX_PARTICLES
      @px = Pointer(Float32).malloc(cap, 0.0_f32)
      @py = Pointer(Float32).malloc(cap, 0.0_f32)
      @pz = Pointer(Float32).malloc(cap, 0.0_f32)
      @vx = Pointer(Float32).malloc(cap, 0.0_f32)
      @vy = Pointer(Float32).malloc(cap, 0.0_f32)
      @vz = Pointer(Float32).malloc(cap, 0.0_f32)
      @life = Pointer(Float32).malloc(cap, 0.0_f32)
      @max_life = Pointer(Float32).malloc(cap, 2.0_f32)
      @seed = Pointer(UInt32).malloc(cap, 0_u32)

      @active_count = Config::DEFAULT_PARTICLES
      @last_drawn = 0
      @mode = 0
      @frame_count = 0
      @clock = SimClock.new
      @cam_angle = 0.4_f32
      @cam_height = 5.2_f32
      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0

      @rng = Citrine::RNG::PRNG.new(eff_seed)
      @sim_time = 0.0_f32
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      # Populate 12-word 16B-aligned VU0 particle descriptor
      @part_desc = Pointer(UInt32).malloc(12, 0_u32)
      @part_desc[0] = @active_count.to_u32
      @part_desc[1] = (@px.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[2] = (@py.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[3] = (@pz.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[4] = (@vx.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[5] = (@vy.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[6] = (@vz.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[7] = (@life.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[8] = (@max_life.address & 0xFFFFFFFF_u32).to_u32
      @part_desc[9] = (@seed.address & 0xFFFFFFFF_u32).to_u32

      seed_particles
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def seed_particles
      cap = Config::MAX_PARTICLES
      i = 0
      while i < cap
        ml = 1.4_f32 + @rng.next_float * 2.1_f32
        @max_life[i] = ml
        @life[i] = @rng.next_float * ml
        @seed[i] = ((i.to_u32 &* 747796405_u32) &+ 2891336453_u32) ^ 0xA5A51234_u32

        # Initial fountain spray distribution
        ang = @rng.next_float * 6.2831853_f32
        spd = 0.6_f32 + @rng.next_float * 2.8_f32
        @px[i] = Math.cos(ang) * @rng.next_float * 0.4_f32
        @py[i] = 0.2_f32 + @rng.next_float * 4.5_f32
        @pz[i] = Math.sin(ang) * @rng.next_float * 0.4_f32
        @vx[i] = Math.cos(ang) * spd
        @vy[i] = 4.5_f32 + @rng.next_float * 5.5_f32
        @vz[i] = Math.sin(ang) * spd
        i += 1
      end
    end

    def set_drawn(n : Int32)
      @last_drawn = n
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      dt = 0.016667_f32
      @sim_time += dt

      pad = Citrine.player(0)
      lx = pad.analog_x
      ly = pad.analog_y
      if lx.abs > 0.15_f32
        @cam_angle += lx * 0.045_f32
      else
        @cam_angle += 0.011_f32
      end
      if ly.abs > 0.15_f32
        @cam_height -= ly * 0.15_f32
        @cam_height = 1.5_f32 if @cam_height < 1.5_f32
        @cam_height = 11.0_f32 if @cam_height > 11.0_f32
      end

      if pad.button_pressed?(Button::Cross)
        @active_count = @active_count == Config::DEFAULT_PARTICLES ? Config::MAX_PARTICLES : Config::DEFAULT_PARTICLES
        @part_desc[0] = @active_count.to_u32
      end
      if pad.button_pressed?(Button::Triangle) || pad.button_pressed?(Button::Right)
        @mode = (@mode + 1) % 4
      end
      if pad.button_pressed?(Button::Left)
        @mode = (@mode + 3) % 4
      end

      # Autonomous choreography cycling
      if @frame_count > 0 && (@frame_count % Config::MODE_CYCLE_FRAMES == 0)
        @mode = (@mode + 1) % 4
      end

      # Update dynamic orbiting attractor coordinates in descriptor slots 10 & 11
      f_desc = Pointer(Float32).new(@part_desc.address)
      f_desc[10] = Math.cos(@sim_time * 1.45_f32) * 3.4_f32
      f_desc[11] = Math.sin(@sim_time * 1.15_f32) * 3.4_f32
      pulse = Math.sin(@sim_time * 3.2_f32) * 0.14_f32

      # 4-wide COP2/VU0 Macro Mode force-field integration + auto-respawn
      if Citrine::Hardware::VU0.particle_step_3d(@part_desc, @mode, dt, pulse) == 0
        # Host Crystal fallback
        cnt = @active_count
        i = 0
        while i < cnt
          @vy[i] = @vy[i] - 9.8_f32 * dt
          @px[i] = @px[i] + @vx[i] * dt
          @py[i] = @py[i] + @vy[i] * dt
          @pz[i] = @pz[i] + @vz[i] * dt
          if @py[i] < 0.0_f32
            @py[i] = 0.0_f32
            @vy[i] = -@vy[i] * 0.58_f32 if @vy[i] < 0.0_f32
          end
          @life[i] = @life[i] - dt
          if @life[i] <= 0.0_f32
            @life[i] = @max_life[i]
            @px[i] = 0.0_f32; @py[i] = 0.2_f32; @pz[i] = 0.0_f32
            @vy[i] = 6.5_f32
          end
          i += 1
        end
      end

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
        Citrine.yield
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
            Citrine.make_vm_context(:nova_telemetry) do
              msg = "[SOAK] FRAME=#{tick} PARTS=#{@active_count} DRAWN=#{@last_drawn} MODE=#{@mode} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @px.free; @py.free; @pz.free
      @vx.free; @vy.free; @vz.free
      @life.free; @max_life.free; @seed.free; @part_desc.free
    end
  end
end
