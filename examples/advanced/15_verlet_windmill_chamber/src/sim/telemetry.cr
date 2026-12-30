# Autonomous Soak Telemetry, Canary Auditor, and Cooperative Telemetry Director Fiber
# Exercises Tier-2 VM Context Arenas (`Citrine.make_vm_context`), `Citrine.spawn`,
# `Citrine::Channel(Int32)`, `RingHistory(Int32)`, and direct SPRAM/RDRAM canary checks.

require "citrine"
require "../config"
require "./ring_history"

module WindmillSim
  enum HealthStatus
    Nominal
    Warning
    Fault
  end

  class SimTelemetry
    getter heartbeats_emitted : Int32
    getter window_displacement_int : Int32
    getter cumulative_displacement_int : Int32
    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_total_alloc_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32
    getter status : HealthStatus
    getter disp_history : RingHistory(Int32)
    getter despawn_history : RingHistory(Int32)
    getter channel : Citrine::Channel(Int32)

    # Snapshot fields pushed before waking the cooperative telemetry fiber
    property snap_frame : Int32
    property snap_active : Int32
    property snap_spawned : Int32
    property snap_despawned : Int32
    property snap_moved : Int32
    property snap_oob : Int32
    property snap_angle : Int32
    property snap_elapsed_sec : Int32
    property snap_fps : Int32
    property snap_ee_pct : Int32

    @window_disp_acc : Float32

    def initialize
      @heartbeats_emitted = 0
      @window_disp_acc = 0.0_f32
      @window_displacement_int = 0
      @cumulative_displacement_int = 0
      @canaries_ok = true
      @last_live_bytes = 0
      @last_total_alloc_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @status = HealthStatus::Nominal
      @disp_history = RingHistory(Int32).new(Config::HISTORY_CAPACITY, 0)
      @despawn_history = RingHistory(Int32).new(Config::HISTORY_CAPACITY, 0)
      @channel = Citrine::Channel(Int32).new(4)

      @snap_frame = 0
      @snap_active = 0
      @snap_spawned = 0
      @snap_despawned = 0
      @snap_moved = 0
      @snap_oob = 0
      @snap_angle = 0
      @snap_elapsed_sec = 0
      @snap_fps = 60
      @snap_ee_pct = 0
    end

    # Reads all 5 hardware canaries and SPRAM heap/GC counters directly from PS2 memory.
    def sample_hardware_memory
      c_primary = Pointer(UInt32).new(0x70000000_u32)[0]
      c_mid = Pointer(UInt32).new(0x70003000_u32)[0]
      c_end = Pointer(UInt32).new(0x70003FFC_u32)[0]
      c_scratch = Pointer(UInt32).new(0x0047FFF0_u32)[0]
      c_stack = Pointer(UInt32).new(0x01F00000_u32)[0]

      @canaries_ok = (c_primary == 0xDEADBEEF_u32) &&
                     (c_mid == 0xCAFEBABE_u32) &&
                     (c_end == 0xDEADC0DE_u32) &&
                     (c_scratch == 0xC1725C2A_u32) &&
                     (c_stack == 0xBEEFCAFE_u32)

      heap_top = Pointer(UInt32).new(0x7000008C_u32)[0]
      free_b = Pointer(UInt32).new(0x700000B4_u32)[0]
      mapped = heap_top >= 0x00A00000_u32 ? (heap_top - 0x00A00000_u32) : 0_u32
      @last_live_bytes = mapped > free_b ? (mapped - free_b).to_i32 : 0
      @last_total_alloc_bytes = Pointer(UInt32).new(0x70000064_u32)[0].to_i32
      @last_gc_cycles = Pointer(UInt32).new(0x700000B8_u32)[0].to_i32
      @last_explicit_allocs = Pointer(UInt32).new(0x700000BC_u32)[0].to_i32
    end

    def record_frame(
      frame : Int32,
      active : Int32,
      spawned : Int32,
      despawned : Int32,
      moved : Int32,
      disp_sum : Float32,
      oob : Int32,
      angle_deg : Int32,
      elapsed_sec : Int32,
      fps : Int32,
      ee_pct : Int32,
    )
      @window_disp_acc += disp_sum

      if frame > 0 && (frame % Config::HEARTBEAT_INTERVAL == 0)
        @snap_frame = frame
        @snap_active = active
        @snap_spawned = spawned
        @snap_despawned = despawned
        @snap_moved = moved
        @snap_oob = oob
        @snap_angle = angle_deg
        @snap_elapsed_sec = elapsed_sec
        @snap_fps = fps
        @snap_ee_pct = ee_pct
        @window_displacement_int = @window_disp_acc.to_i32
        @cumulative_displacement_int += @window_displacement_int
        @window_disp_acc = 0.0_f32

        if @channel.count < @channel.capacity
          @channel.send(frame)
        end
        Citrine.yield
      end
    end

    # Emits a structured heartbeat inside a Tier-2 VM Context Arena so transient digest strings
    # are reclaimed in O(1) on exit with zero permanent heap growth.
    def process_heartbeat(tick_frame : Int32)
      sample_hardware_memory
      @heartbeats_emitted += 1
      @disp_history.push(@window_displacement_int)
      @despawn_history.push(@snap_despawned)

      if !@canaries_ok || @snap_oob > 0
        @status = HealthStatus::Fault
      elsif @window_displacement_int <= 0 && tick_frame > 180
        @status = HealthStatus::Warning
      else
        @status = HealthStatus::Nominal
      end

      c_str = @canaries_ok ? "OK" : "FAIL"
      sec = @snap_elapsed_sec
      hh = sec // 3600
      mm = (sec % 3600) // 60
      ss = sec % 60
      h0 = hh // 10
      h1 = hh % 10
      m0 = mm // 10
      m1 = mm % 10
      s0 = ss // 10
      s1 = ss % 10
      Citrine.make_vm_context(:telemetry_digest) do
        msg = "[SOAK] FRAME=#{tick_frame} ACTIVE=#{@snap_active}/#{Config::POOL_CAPACITY} SPAWN=#{@snap_spawned} DEL=#{@snap_despawned} MOVED=#{@snap_moved} WDISP=#{@window_displacement_int} CDISP=#{@cumulative_displacement_int} OOB=#{@snap_oob} ANG=#{@snap_angle} LIVE_B=#{@last_live_bytes} TOT_B=#{@last_total_alloc_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@snap_fps} EE_PCT=#{@snap_ee_pct}"
        debug_puts msg
      end
    end

    # Spawns the cooperative Telemetry Director fiber.
    def start_director_fiber
      Citrine.spawn do
        while true
          if tick = @channel.try_receive
            process_heartbeat(tick)
          else
            Citrine.yield
          end
        end
      end
    end
  end
end
