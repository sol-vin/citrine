require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/importers/cvf_encoder"
require "../../src/citrine/tools/video_importer"

describe "PS2 Hardware Execution: CVF2 SWAR PSMCT16 VideoStream + SPU2 Stereo Ring + CSUB Subtitles" do
  it "streams CVF2 variable-sector video + True Stereo SPU2 ADPCM audio with SD_VA_NAX clock sync, keyframe seeking, and zero heap leaks on PS2" do
    # Build a 36-frame (1.5s @ 24 fps, GOP=12 -> 3 keyframes at 0, 12, 24) 128x80 16:9 CVF2 stream
    w = 128
    h = 80
    frames = Array(Citrine::Importers::TextureAsset).new
    36.times do |fi|
      rgba = Bytes.new(w * h * 4, 255_u8)
      h.times do |y|
        w.times do |x|
          off = (y * w + x) * 4
          if x >= (fi * 3) % w && x < ((fi * 3) % w) + 24
            rgba[off] = 240_u8
            rgba[off + 1] = ((y * 3) & 0xFF).to_u8
            rgba[off + 2] = 64_u8
          else
            rgba[off] = ((x * 2) & 0xFF).to_u8
            rgba[off + 1] = ((y * 2) & 0xFF).to_u8
            rgba[off + 2] = 96_u8
          end
        end
      end
      frames << Citrine::Importers::TextureAsset.new(w, h, Citrine::Importers::GSColorFormat::PSMCT32, rgba)
    end

    # 1.5s of 24 kHz True Stereo PCM (36,000 stereo frames = 72,000 samples)
    stereo_pcm = Array(Int16).new(72_000) do |idx|
      f = idx >> 1
      ch = idx & 1
      freq = ch == 0 ? 440.0 : 554.37
      (Math.sin(2.0 * Math::PI * freq * f.to_f64 / 24_000.0) * 14_000.0).round.to_i16
    end
    snd = Citrine::Importers::SoundAsset.new(24_000, 2, 16, stereo_pcm)

    cvf2_bytes = Citrine::Importers::CvfEncoder.encode_cvf2(
      frames,
      fps_num: 24,
      fps_den: 1,
      sound: snd,
      quality: 1,
      gop_frames: 12,
      dither: true,
      aspect_num: 16_u8,
      aspect_den: 9_u8
    )

    cues = [
      Citrine::Tools::VideoImporter::SubtitleCue.new(100_u32, 700_u32, "First Cinema Cue"),
      Citrine::Tools::VideoImporter::SubtitleCue.new(800_u32, 1450_u32, "Deuxième Ligne\nFrançais (Canada)"),
    ]
    csub_bytes = Citrine::Tools::VideoImporter.encode_csub(cues, language: "fre", title: "Français (Canada)")

    tc = Citrine::Spec::Ps2TestCase.new("cvf2_dvd_video_stream")
    tc.auto_test_harness = true
    tc.pack_extra = false
    tc.add_iso_file("videos/feature.cvf", cvf2_bytes)
    tc.add_iso_file("videos/sub_fr.csub", csub_bytes)

    tc.source <<-CR
      require "citrine/video"

      Citrine.init_window(640, 448, "CVF2 DVD Video Hardware Spec")
      Citrine.set_target_fps(60)

      free_vram_init = Texture.vram_free_blocks
      Test.assert_equal(7424, free_vram_init, "cvf2_vram_initial_7424")
      spu_free_init = Citrine.free_memory
      Test.assert_equal(1_949_696, spu_free_init, "cvf2_spu_sfx_pool_untouched_1949696")

      vid = VideoStream.open("videos/feature.cvf")
      Test.assert(vid.valid?, "cvf2_opened_valid")
      Test.assert_equal(2, vid.cvf_version, "cvf2_version_2")
      Test.assert_equal(128, vid.width, "cvf2_width_128")
      Test.assert_equal(80, vid.height, "cvf2_height_80")
      Test.assert_equal(36, vid.frame_count, "cvf2_frame_count_36")
      Test.assert_equal(3, vid.keyframe_count, "cvf2_3_gop_keyframes")
      Test.assert_equal(16, vid.aspect_num, "cvf2_aspect_16")
      Test.assert_equal(9, vid.aspect_den, "cvf2_aspect_9")
      Test.assert(vid.stereo?, "cvf2_true_stereo_audio")
      Test.assert_equal(24000, vid.audio_sample_rate, "cvf2_24khz_audio")

      # Verify 24h+ overflow-safe 32-bit clock math at 2h 54m 33.6s (10,473,600 ms)
      Test.assert_equal(1500, vid.duration_ms, "cvf2_duration_1500ms")
      Test.assert_equal(251366, vid.ms_to_frame(10_473_600), "cvf2_overflow_safe_3h_ms_to_frame")

      vid.volume = 0.85_f32
      Test.assert(vid.play, "cvf2_play_started")

      GC.collect
      heap_before = GC.stats.heap_size

      # Stream 32 real 60 Hz VSync frames (~533 ms -> should advance hardware SPU2 SD_VA_NAX & video frames!)
      fi = 0
      while fi < 32
        vid.update(0.016667_f32)
        Citrine.begin_drawing
        Citrine.clear_background(Color::Black)
        vid.draw_fitted(0, 0, 640, 448, fi % 5)
        Citrine.end_drawing
        fi += 1
      end

      Test.assert(vid.elapsed_ms >= 250, "cvf2_spu2_nax_clock_advanced_ms")
      Test.assert(vid.current_frame >= 6, "cvf2_video_frames_decoded_and_presented")

      # Test pause -> scrub keyframe -> resume
      vid.pause
      Test.assert(vid.paused?, "cvf2_paused_state")
      Test.assert(vid.seek_ms(1050), "cvf2_keyframe_seek_1050ms")
      Test.assert_equal(24, vid.current_frame, "cvf2_landed_on_gop_keyframe_24")
      vid.resume
      Test.assert(vid.playing?, "cvf2_resumed_after_paused_scrub")

      # Test exact P-frame roll-forward seek_frame(15) (keyframe 12 + 3 P-frames -> 15)
      Test.assert(vid.seek_frame(15), "cvf2_exact_pframe_seek_15")
      Test.assert_equal(15, vid.current_frame, "cvf2_current_frame_exact_15")

      # Step a few more frames after seek and verify zero per-frame heap growth!
      k = 0
      while k < 12
        vid.update(0.016667_f32)
        Citrine.begin_drawing
        vid.draw_fitted(0, 0, 640, 448, 0)
        Citrine.end_drawing
        k += 1
      end

      GC.collect
      heap_after = GC.stats.heap_size
      Test.assert(heap_after <= heap_before + 512, "cvf2_zero_per_frame_heap_growth")

      # Verify CSUB binary subtitle metadata title read on PS2
      csub_sz = File.size("videos/sub_fr.csub")
      Test.assert(csub_sz > 32, "csub_file_present_on_disc")
      csub_buf = Bytes.new(csub_sz)
      File.read_at("videos/sub_fr.csub", 0, csub_buf, csub_sz)
      tlen = csub_buf[6].to_i32 | (csub_buf[7].to_i32 << 8)
      ccnt = csub_buf[8].to_i32 | (csub_buf[9].to_i32 << 8)
      Test.assert_equal(2, ccnt, "csub_2_cues")
      sub_title = String.new(csub_buf.to_unsafe + 16 + ccnt * 16, tlen)
      Test.assert(sub_title == "Français (Canada)", "csub_preserves_actual_utf8_track_title")
      GC.free(csub_buf.to_unsafe.as(Void*))

      vid.close
      Test.assert_equal(free_vram_init, Texture.vram_free_blocks, "cvf2_100pct_gs_vram_reclaimed")
    CR

    tc.run_and_verify(timeout: 35.seconds)
  end
end
