require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/subsystems/controller"

describe "Citrine PS2 Language Parity: Strings, Arrays & Multi-Frame Transport" do
  it "verifies string interpolation, numeric expressions, and leading-zero formatting on PS2 hardware" do
    tc = Citrine::Spec::Ps2TestCase.new("lang_string_formatting_test")
    tc.source(<<-CR
      track_name = "Overture"
      total_sec = 132
      min = total_sec // 60
      sec = total_sec % 60
      sec_str = sec < 10 ? "0\#{sec}" : "\#{sec}"
      time_display = "Time: 0\#{min}:\#{sec_str}"
      debug_puts time_display

      opt_track = 2
      opt_str = "Optical Track 0\#{opt_track} (CD-DA AUDIO/2352)"
      debug_puts opt_str

      vol = 240
      vol_str = "Volume: \#{vol}/255"
      debug_puts vol_str

      debug_puts "[CITRINE TEST] String formatting completed: PASS"
    CR
    )
    bytes, _sm = tc.compile
    bytes.size.should be > 18

    result = tc.boot_pcsx2(timeout: 12.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("Time: 02:12")
    result.should_have_output("Optical Track 02 (CD-DA AUDIO/2352)")
    result.should_have_output("Volume: 240/255")
    result.should_have_output("[CITRINE TEST] String formatting completed: PASS")
  end

  it "verifies array indexing with string and float arrays on PS2 hardware" do
    tc = Citrine::Spec::Ps2TestCase.new("lang_array_indexing_test")
    tc.source(<<-CR
      titles = ["Overture", "Come On!", "Level Off"]
      durations = [132.0_f32, 209.5_f32, 216.0_f32]

      idx = 1
      t1 = titles[idx]
      d1 = durations[idx]
      debug_puts "Array Title 1: \#{t1}"
      debug_puts "Array Dur 1: \#{d1.to_i}s"

      next_idx = (idx + 1) % 3
      t_next = titles[next_idx]
      debug_puts "Array Next: \#{t_next}"

      prev_idx = (idx + 2) % 3
      t_prev = titles[prev_idx]
      debug_puts "Array Prev: \#{t_prev}"

      debug_puts "[CITRINE TEST] Array indexing completed: PASS"
    CR
    )
    bytes, _sm = tc.compile
    bytes.size.should be > 18

    result = tc.boot_pcsx2(timeout: 12.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("Array Title 1: Come On!")
    result.should_have_output("Array Dur 1: 209s")
    result.should_have_output("Array Next: Level Off")
    result.should_have_output("Array Prev: Overture")
    result.should_have_output("[CITRINE TEST] Array indexing completed: PASS")
  end

  it "executes multi-frame transport state machine with simulated Cross, Right, and Circle inputs on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("lang_multiframe_transport_test")

    tc.inject_input(frame: 15, button: Citrine::PadButton::Cross, duration: 2)
    tc.inject_input(frame: 35, button: Citrine::PadButton::Cross, duration: 2)
    tc.inject_input(frame: 55, button: Citrine::PadButton::Right, duration: 2)
    tc.inject_input(frame: 75, button: Citrine::PadButton::Circle, duration: 2)

    tc.source(<<-CR
      require "citrine"

      Citrine.init_window(640, 448, "Transport State Machine Test")

      track_idx = 0
      is_playing = true
      frames = 0

      Citrine.main_loop do
        pad = Citrine.player(0)
        frames += 1

        if pad.button_pressed?(Button::Cross)
          if is_playing
            is_playing = false
            debug_puts "[CITRINE TEST] State: PAUSED (Position preserved)"
          else
            is_playing = true
            debug_puts "[CITRINE TEST] State: RESUMED"
          end
        end

        if pad.button_pressed?(Button::Right)
          track_idx = (track_idx + 1) % 13
          is_playing = true
          debug_puts "[CITRINE TEST] State: NEXT TRACK (Track \#{track_idx + 1})"
        end

        if pad.button_pressed?(Button::Circle)
          is_playing = false
          debug_puts "[CITRINE TEST] State: STOPPED (Position reset)"
        end

        Citrine.begin_drawing
        Citrine.clear_background(Color::Black)
        Citrine.draw_rectangle(10, 10, 100, 20, is_playing ? Color::Green : Color::Yellow)
        Citrine.end_drawing

        if frames >= 90
          debug_puts "[CITRINE TEST] Multi-frame transport test completed: PASS"
          break
        end
      end

      Citrine.close_window
    CR
    )

    result = tc.boot_pcsx2(timeout: 10.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("[CITRINE] Button Cross (X) pressed!")
    result.should_have_output("[CITRINE] Button Right pressed!")
    result.should_have_output("[CITRINE] Button Circle pressed!")
  end

  it "verifies UTF-8 Japanese Unicode strings, StringUtil character indexing, and array indexing on PS2 hardware" do
    tc = Citrine::Spec::Ps2TestCase.new("lang_unicode_strings_and_arrays_test")
    tc.source(<<-'CR'
      require "citrine"
      require "citrine/string"

      ALBUM_TITLES = [
        "Moonrise",
        "ネオ東京 (Neo Tokyo)",
        "完全版「バンドBについて」",
        "夜韻 Night Tempo"
      ]

      t1 = ALBUM_TITLES[1]
      t2 = ALBUM_TITLES[2]
      chars_t1 = Citrine::StringUtil.utf8_char_count(t1)
      trunc_t2 = Citrine::StringUtil.truncate_utf8(t2, 10)
      header = "NIGHT TEMPO".upcase

      debug_puts "Header: #{header}"
      debug_puts "Total Albums: #{ALBUM_TITLES.size}"
      debug_puts "Neo Tokyo Chars: #{chars_t1}"
      debug_puts "Truncated Equal: #{trunc_t2 == "完全版「バンド..."}"
      debug_puts "Truncated Bytes: #{trunc_t2.bytesize}"
      debug_puts "Truncated Chars: #{Citrine::StringUtil.utf8_char_count(trunc_t2)}"
      debug_puts "[CITRINE TEST] Unicode string & array metadata test completed: PASS"
    CR
    )

    bytes, _sm = tc.compile
    bytes.size.should be > 18

    result = tc.boot_pcsx2(timeout: 12.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("Header: NIGHT TEMPO")
    result.should_have_output("Total Albums: 4")
    result.should_have_output("Neo Tokyo Chars: 16")
    result.should_have_output("Truncated Equal: true")
    result.should_have_output("Truncated Bytes: 24")
    result.should_have_output("Truncated Chars: 10")
    result.should_have_output("[CITRINE TEST] Unicode string & array metadata test completed: PASS")
  end
end
