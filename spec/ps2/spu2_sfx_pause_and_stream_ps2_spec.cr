require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/importers/sound_importer"
require "../../src/citrine/importers/cas_encoder"

describe "PS2 SPU2 Polyphonic .VAG SFX Pause/Resume & Multi-Bank .CAS Stream FIFO Drain" do
  it "freezes and resumes polyphonic .vag SFX and .cas streams at the exact SPU2 NAX address and streams Bank 2+ cleanly" do
    tc = Citrine::Spec::Ps2TestCase.new("spu2_sfx_pause_resume_and_stream_drain_ps2")
    tc.boot_screen = false
    tc.auto_test_harness = true

    # 1. Bake a 2.2-second 22,050 Hz one-shot .vag SFX (~48,510 samples) + a 256 KB dummy .vag to exercise large SPU2 Core 1 uploads
    sfx_samples = Array(Int16).new(48_510) do |i|
      (Math.sin(i.to_f64 * 0.08) * 18_000.0).to_i16
    end
    sfx_asset = Citrine::Importers::SoundAsset.new(22_050, 1, 16, sfx_samples)
    tc.add_iso_file("sfx/ghost_fade.vag", sfx_asset.to_vag("ghost_fade", false))

    pad_samples = Array(Int16).new(110_250) { |i| ((i * 97) % 12_000 - 6_000).to_i16 }
    pad_asset = Citrine::Importers::SoundAsset.new(22_050, 1, 16, pad_samples)
    tc.add_iso_file("sfx/architect_vo.vag", pad_asset.to_vag("architect_vo", false))

    # 2. Bake a 6.5-second 24,000 Hz looping mono .cas stream (6 banks = 96 KB > 32 KB SPU2 ring!)
    cas_samples = Array(Int16).new(24_000 * 7) do |i|
      (Math.sin(i.to_f64 * 0.05) * 16_000.0).to_i16
    end
    cas_asset = Citrine::Importers::SoundAsset.new(24_000, 1, 16, cas_samples)
    cas_cfg = Citrine::Importers::CasConfig.new(bitrate: 96_000, channels: 1, loop_audio: true)
    tc.add_iso_file("music/architect_stream.cas", Citrine::Importers::CasEncoder.encode(cas_asset, cas_cfg))

    tc.source(<<-'CRYSTAL')
      require "citrine"
      require "citrine/audio"

      Citrine.init_window(640, 448, "SPU2 Pause & Stream Drain Hardware Spec")

      big_vo = Audio.load_voice("sfx/architect_vo.vag")
      ghost_sfx = Audio.load_sfx("sfx/ghost_fade.vag")
      Test.assert(big_vo.valid?, "big_vo_loaded")
      Test.assert(ghost_sfx.valid?, "ghost_sfx_loaded")

      Audio.master_volume = 0.85_f32
      Audio.play_music("music/architect_stream.cas", loop: true)
      ghost_sfx.play

      frame = 0
      nax_play_a = 0
      nax_play_b = 0
      nax_pause_a = 0
      nax_pause_b = 0
      str_pause_a = 0
      str_pause_b = 0
      nax_resume_a = 0
      saw_bank_b = false

      while frame < 190
        Citrine.begin_drawing
        Citrine.clear_background(Color::Black)

        str_nax = Citrine.voice_nax(0)
        if str_nax >= 0x19000 && str_nax < 0x1D000
          saw_bank_b = true
        end

        if frame == 8
          nax_play_a = Citrine.voice_nax(2)
        elsif frame == 18
          nax_play_b = Citrine.voice_nax(2)
          Test.assert(nax_play_a >= 0x24000, "sfx_voice2_nax_in_pool")
          Test.assert(nax_play_b > nax_play_a, "sfx_voice2_advances_before_pause")
          Audio.pause_all
        elsif frame == 22
          nax_pause_a = Citrine.voice_nax(2)
          str_pause_a = Citrine.voice_nax(0)
        elsif frame == 46
          nax_pause_b = Citrine.voice_nax(2)
          str_pause_b = Citrine.voice_nax(0)
          Test.assert_equal(nax_pause_a, nax_pause_b, "sfx_voice2_nax_frozen_while_paused")
          Test.assert_equal(str_pause_a, str_pause_b, "stream_voice0_nax_frozen_while_paused")
          # Adjust master volume while paused, then resume!
          Audio.master_volume = 0.45_f32
          Audio.resume_all
        elsif frame == 60
          nax_resume_a = Citrine.voice_nax(2)
          Test.assert(nax_resume_a > nax_pause_b, "sfx_voice2_resumes_from_frozen_nax")
        end

        Citrine.end_drawing
        frame += 1
      end

      Test.assert(saw_bank_b, "stream_voice0_entered_bank_b_0x19000")
      Audio.stop_all
      ghost_sfx.unload
      big_vo.unload
      Test.pass("spu2_audio_clean_teardown")
      Test.close
    CRYSTAL

    tc.compile
    res = tc.boot_pcsx2(timeout: 18.seconds)
    res.should_pass(
      "big_vo_loaded",
      "ghost_sfx_loaded",
      "sfx_voice2_nax_in_pool",
      "sfx_voice2_advances_before_pause",
      "sfx_voice2_nax_frozen_while_paused",
      "stream_voice0_nax_frozen_while_paused",
      "sfx_voice2_resumes_from_frozen_nax",
      "stream_voice0_entered_bank_b_0x19000",
      "spu2_audio_clean_teardown"
    )
    res.lines.any?(&.includes?(">>> Stream bank 2 to 0x15000")).should be_true
    res.should_not_have_memory_faults
  end
end
