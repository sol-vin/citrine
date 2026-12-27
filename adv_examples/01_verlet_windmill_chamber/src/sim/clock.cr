# Real-time PS2 Emotion Engine hardware wall-clock timer & frame profiler.
# Uses COP0 Count ($9 via `Citrine.cpu_cycles`, 294.912 MHz on EE R5900) with
# overflow-safe 32-bit unsigned delta accumulation and zero heap allocations.

require "citrine"

module WindmillSim
  class SimClock
    EE_CLOCK_HZ       = 294_912_000
    FRAME_BUDGET_60HZ =   4_915_200

    getter elapsed_seconds : Int32
    getter fps : Int32
    getter ee_load_pct : Int32
    getter work_cycles_avg : Int32

    @last_cycles : UInt32
    @work_start : UInt32
    @cycle_rem : Int32
    @sec_frames : Int32
    @initialized : Bool

    def initialize
      @elapsed_seconds = 0
      @fps = 60
      @ee_load_pct = 0
      @work_cycles_avg = 0
      @last_cycles = 0_u32
      @work_start = 0_u32
      @cycle_rem = 0
      @sec_frames = 0
      @initialized = false
    end

    # Called at the start of each main_loop iteration to advance real wall-clock
    # time and measure actual frames-per-second from COP0 Count.
    def begin_frame
      now = Citrine.cpu_cycles
      if !@initialized
        @initialized = true
        @last_cycles = now
        @work_start = now
        return
      end

      # 32-bit modulo subtraction (`subu`): positive in Int32 for any frame < 7.28 s
      delta = (now &- @last_cycles).to_i32
      @last_cycles = now
      @work_start = now

      if delta > 0
        @cycle_rem += delta
        @sec_frames += 1

        # Roll over every 294,912,000 EE cycles (= 1 real second)
        if @cycle_rem >= EE_CLOCK_HZ
          while @cycle_rem >= EE_CLOCK_HZ
            @cycle_rem -= EE_CLOCK_HZ
            @elapsed_seconds += 1
          end
          @fps = @sec_frames
          @sec_frames = 0
        elsif @elapsed_seconds == 0 && @sec_frames == 10
          # Early first-second FPS estimate so HUD reflects live cadence immediately
          if @cycle_rem > 0
            @fps = (EE_CLOCK_HZ // (@cycle_rem // 10))
          end
        end
      end
    end

    # Called after physics + draw command submission (just before VSync in `end_drawing`)
    # to compute active EE CPU utilization % of a 60 Hz (16.68 ms) frame budget.
    def end_work
      now = Citrine.cpu_cycles
      work = (now &- @work_start).to_i32
      if work > 0
        if @work_cycles_avg == 0
          @work_cycles_avg = work
        else
          @work_cycles_avg = (@work_cycles_avg * 7 + work) // 8
        end
        @ee_load_pct = (@work_cycles_avg // (FRAME_BUDGET_60HZ // 100))
      end
    end

    def hours : Int32
      @elapsed_seconds // 3600
    end

    def minutes : Int32
      (@elapsed_seconds % 3600) // 60
    end

    def seconds : Int32
      @elapsed_seconds % 60
    end
  end
end
