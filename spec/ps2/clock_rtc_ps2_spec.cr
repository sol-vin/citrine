require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine::Clock PS2 Mechacon Real-Time Clock & Zero-Churn Horology Suite" do
  it "reads live PS2 Mechacon BCD RTC registers, rolls over timezones cleanly, and maintains 0.0 B/frame heap churn" do
    tc = Citrine::Spec::Ps2TestCase.new("clock_rtc_live_and_zero_churn")
    tc.auto_test_harness = true
    tc.enable_r2_elf_audit
    tc.enable_pine_telemetry
    tc.source(<<-CR
      require "citrine"
      require "citrine/clock"

      Citrine.init_window(640, 448, "Clock RTC Spec")

      # 1. Verify BCD decoder & Gregorian civil calendar round-trip across year rollover
      Test.assert_equal(Citrine::Clock.decode_bcd(0x59_u32), 59, "bcd_decode_59")
      Test.assert_equal(Citrine::Clock.decode_bcd(0x26_u32), 26, "bcd_decode_26")
      d_nye = Citrine::Clock.days_from_civil(2026, 12, 31)
      d_nyd = Citrine::Clock.days_from_civil(2027, 1, 1)
      Test.assert_equal(d_nyd - d_nye, 1, "year_boundary_days_delta_1")

      # 2. Warm up 2 frames to latch Mechacon sceCdRC + OSD timezone
      w = 0
      while w < 2
        Citrine.begin_drawing
        Citrine::Clock.update(0.016667_f32)
        Citrine.end_drawing
        w += 1
      end

      Test.assert(Citrine::Clock.year >= 2020 && Citrine::Clock.year <= 2099, "rtc_year_in_valid_century")
      Test.assert(Citrine::Clock.month >= 1 && Citrine::Clock.month <= 12, "rtc_month_in_1_12")
      Test.assert(Citrine::Clock.day >= 1 && Citrine::Clock.day <= 31, "rtc_day_in_1_31")
      Test.assert(Citrine::Clock.hour >= 0 && Citrine::Clock.hour <= 23, "rtc_hour_in_0_23")
      Test.assert(Citrine::Clock.minute >= 0 && Citrine::Clock.minute <= 59, "rtc_minute_in_0_59")
      Test.assert(Citrine::Clock.second >= 0 && Citrine::Clock.second <= 59, "rtc_second_in_0_59")
      Test.assert(Citrine::Clock.raw_bcd_date != 0_u32, "raw_bcd_date_non_zero")

      # 3. Verify 0.0 B/frame steady-state heap churn across 40 frames of Clock.update + timezone switches
      alloc_before = GC.stats.total_bytes
      f = 0
      while f < 40
        Citrine.begin_drawing
        Citrine::Clock.utc_offset_minutes = (f & 1) == 0 ? -480 : 540
        Citrine::Clock.update(0.016667_f32)
        ph = Citrine::Clock.moon_phase
        Citrine.draw_text("\#{Citrine::Clock.year}-\#{Citrine::Clock.month}-\#{Citrine::Clock.day} \#{Citrine::Clock.hour}:\#{Citrine::Clock.minute}:\#{Citrine::Clock.second} (\#{ph})", 20, 20, 14, Color::White)
        Citrine.end_drawing
        f += 1
      end
      alloc_after = GC.stats.total_bytes
      Test.assert_equal(alloc_before, alloc_after, "clock_zero_heap_bytes_allocated_across_40_frames")
    CR
    )

    res = tc.run_and_verify(timeout: 15.seconds)
    res.should_not_have_memory_faults
  end
end
