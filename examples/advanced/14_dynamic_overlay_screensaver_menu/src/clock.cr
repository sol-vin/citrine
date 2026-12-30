# Hardware Wall-Clock & EE Load Profiler for 00_adv_example_menu
# Uses the PS2 Emotion Engine 294.912 MHz COP0 Count cycle counter so the 12-second
# menu idle trigger and 180-second (3-minute) per-example showcase timer track exact
# wall-clock seconds regardless of frame workload or disc seek latency.

require "citrine"

module AdvMenu
  class MenuClock
    EE_CLOCK_HZ       = 294_912_000
    FRAME_BUDGET_60HZ =   4_915_200

    getter total_seconds : Int32
    getter mode_seconds : Int32
    getter fps : Int32
    getter ee_load_pct : Int32

    @last_cycles : UInt32
    @work_start : UInt32
    @total_rem : Int32
    @mode_rem : Int32
    @sec_frames : Int32
    @work_avg : Int32
    @initialized : Bool

    def initialize
      @total_seconds = 0
      @mode_seconds = 0
      @fps = 60
      @ee_load_pct = 0
      @last_cycles = 0_u32
      @work_start = 0_u32
      @total_rem = 0
      @mode_rem = 0
      @sec_frames = 0
      @work_avg = 0
      @initialized = false
    end

    def reset_mode_timer
      @mode_seconds = 0
      @mode_rem = 0
      @last_cycles = Citrine.cpu_cycles
    end

    def begin_frame
      now = Citrine.cpu_cycles
      if !@initialized
        @initialized = true
        @last_cycles = now
        @work_start = now
        return
      end

      delta = (now &- @last_cycles).to_i32
      @last_cycles = now
      @work_start = now

      # Clamp huge single-frame deltas (> 0.5s, e.g. immediately after an optical disc .OVL load)
      if delta > 0
        clamped = delta > (EE_CLOCK_HZ // 2) ? (EE_CLOCK_HZ // 60) : delta
        @total_rem += clamped
        @mode_rem += clamped
        @sec_frames += 1

        while @total_rem >= EE_CLOCK_HZ
          @total_rem -= EE_CLOCK_HZ
          @total_seconds += 1
          @fps = @sec_frames
          @sec_frames = 0
        end

        while @mode_rem >= EE_CLOCK_HZ
          @mode_rem -= EE_CLOCK_HZ
          @mode_seconds += 1
        end
      end
    end

    def end_work
      now = Citrine.cpu_cycles
      work = (now &- @work_start).to_i32
      if work > 0 && work < EE_CLOCK_HZ
        @work_avg = @work_avg == 0 ? work : (@work_avg * 7 + work) // 8
        @ee_load_pct = @work_avg // (FRAME_BUDGET_60HZ // 100)
      end
    end
  end
end
