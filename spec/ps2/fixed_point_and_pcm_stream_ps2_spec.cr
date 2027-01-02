require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Hardware Q16.16 FixedPoint & SPU2 Audio::PcmStream Suite" do
  it "executes exact 64-bit Q16.16 FixedPoint mul16/div16 edge cases and zero-allocation SPU2 PcmStream ring streaming on live PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("fixed_point_and_pcm_stream_ps2")
    tc.boot_screen = false
    tc.enable_r2_elf_audit
    tc.enable_pine_telemetry
    src = <<-CR
      require "citrine"
      require "citrine/physics"
      require "citrine/audio"

      boot_screen false
      Test.init("fixed_point_and_pcm_stream_ps2")

      # 1. Signed Q16.16 FixedPoint hardware mul16 & Citrine_FixedDiv16 edge cases
      a = FixedPoint.from_float(3.5_f32)
      b = FixedPoint.from_float(-2.25_f32)
      Test.assert_equal(-516096, (a * b).raw, "3.5 * -2.25 == -7.875 (-516096 raw)")
      Test.assert_equal(294912, (FixedPoint.from_float(15.75_f32) / a).raw, "15.75 / 3.5 == 4.5 (294912 raw)")
      Test.assert_equal(294912, (FixedPoint.from_float(-15.75_f32) / FixedPoint.from_float(-3.5_f32)).raw, "neg / neg == +4.5")
      Test.assert_equal(-294912, (FixedPoint.from_float(-15.75_f32) / a).raw, "neg / pos == -4.5")

      # Large world coordinate multiply without 32-bit overflow: 12000.5 * -2.5 == -30001.25
      big_a = FixedPoint.from_raw((12000 << 16) | 0x8000)
      big_b = FixedPoint.from_float(-2.5_f32)
      Test.assert_equal(-((30001 << 16) | 0x4000), (big_a * big_b).raw, "large Q16.16 64-bit HI:LO multiply")

      # Divide-by-zero saturation guard
      Test.assert_equal(2147483647, FixedPoint.div16(FixedPoint::ONE, 0), "+div/0 saturates to Int32::MAX")
      Test.assert_equal(-2147483648, FixedPoint.div16(-FixedPoint::ONE, 0), "-div/0 saturates to Int32::MIN")

      # Comparisons, unary -, and abs
      Test.assert(b < a, "negative < positive")
      Test.assert_equal(b.abs.raw, (-b).raw, "abs matches unary negation for negative FixedPoint")

      # 2. Direct Filter-1 Sony SPU2 ADPCM block encoder + zero-allocation Audio::PcmStream
      pcm_interleaved = Pointer(Int16).malloc(28 * 16 * 2)
      i = 0
      while i < (28 * 16)
        sample = (((i % 28) * 1800) - 24000).to_i16
        pcm_interleaved[i * 2] = sample
        pcm_interleaved[(i * 2) + 1] = (-sample).to_i16
        i += 1
      end

      adpcm_out = Pointer(UInt8).malloc(16 * 16)
      h1 = 0
      Citrine::Audio.encode_adpcm_blocks(pcm_interleaved, 16, 2, 2, adpcm_out, pointerof(h1))
      # Loop flag byte (byte 1 of each 16B SPU2 block) must carry sustain bit 0x02
      Test.assert_equal(0x02_u8, adpcm_out[1], "SPU2 ADPCM block flags byte == 0x02")
      GC.free(adpcm_out.as(Void*))

      stream = Citrine::Audio::PcmStream.open(22_050, stereo: true, volume: 0x2800)
      Test.assert_equal(1882, stream.pitch_reg, "22050 Hz -> PS2 SPU2 48kHz PITCH 1882 (0x075A)")
      pushed_init = stream.push_interleaved(pcm_interleaved, 16 * 28)
      Test.assert_equal(16, pushed_init, "pushed 16 stereo ADPCM blocks")

      Citrine.init_window(640, 448, "PcmStream Spec")
      Citrine.set_target_fps(60)
      heap_steady_start = 0

      frames = 0
      while frames < 16
        frames += 1
        need = stream.needed_frames(24)
        if need > 0
          cap_f = need <= (16 * 28) ? need : (16 * 28)
          stream.push_interleaved(pcm_interleaved, cap_f)
        end
        Citrine.begin_drawing
        Citrine.clear_background(Citrine::Color::BLACK)
        Citrine.end_drawing
        if frames == 2
          heap_steady_start = GC.stats.heap_size - GC.stats.free_bytes
        end
      end

      heap_steady_end = GC.stats.heap_size - GC.stats.free_bytes
      Test.assert_equal(heap_steady_start, heap_steady_end, "0 B/frame steady-state heap allocation during PcmStream")

      nax_l = Citrine.voice_nax(22)
      nax_r = Citrine.voice_nax(23)
      Test.assert(nax_l >= 0x0C000 && nax_l < 0x10000, "Voice 22 Left NAX inside [0x0C000..0x0FFFF]")
      Test.assert(nax_r >= 0x10400 && nax_r < 0x14400, "Voice 23 Right NAX inside [0x10400..0x143FF]")
      blk_l = ((nax_l - 0x0C000) >> 4) & 1023
      blk_r = ((nax_r - 0x10400) >> 4) & 1023
      drift = (blk_l - blk_r).abs
      drift = 1024 - drift if drift > 512
      Test.assert(drift <= 4, "Voices 22 & 23 remain stereo lock-stepped within <= 4 ADPCM blocks")

      stream.pause
      Test.assert(stream.paused?, "PcmStream paused state")
      stream.resume
      Test.assert(!stream.paused?, "PcmStream resumed state")
      stream.close
      GC.free(pcm_interleaved.as(Void*))

      Test.close
    CR
    tc.source(src)

    res = tc.run_and_verify(timeout: 9.seconds)
    res.should_verify_memory_map
    res.should_not_have_memory_faults
    res.should_advance_frames(10_u32)
  end
end
