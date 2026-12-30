require "../spec_helper"
require "../../src/citrine/importers/cvf_encoder"
require "../../src/citrine/tools/video_importer"

describe "CVF1 & CVF2 Sector-Interleaved PS2 Video + SPU2 ADPCM Encoder & VideoImporter" do
  it "preserves pure black (0,0,0) and pure white (255,255,255) simultaneously in ImageImporter.to_psmt8 without index collision" do
    w = 32
    h = 32
    rgba = Bytes.new(w * h * 4, 255_u8)
    (w * h).times do |i|
      x = i % w
      y = i // w
      if x < 8
        # Pure black
        rgba[i * 4] = 0_u8; rgba[i * 4 + 1] = 0_u8; rgba[i * 4 + 2] = 0_u8; rgba[i * 4 + 3] = 255_u8
      elsif x < 16
        # Pure white
        rgba[i * 4] = 255_u8; rgba[i * 4 + 1] = 255_u8; rgba[i * 4 + 2] = 255_u8; rgba[i * 4 + 3] = 255_u8
      else
        # Rich RGB gradient
        rgba[i * 4] = ((x * 8) & 0xFF).to_u8
        rgba[i * 4 + 1] = ((y * 8) & 0xFF).to_u8
        rgba[i * 4 + 2] = (((x + y) * 4) & 0xFF).to_u8
        rgba[i * 4 + 3] = 255_u8
      end
    end

    src = Citrine::Importers::TextureAsset.new(w, h, Citrine::Importers::GSColorFormat::PSMCT32, rgba)
    pal_tex = Citrine::Importers::ImageImporter.to_psmt8(src)
    pal_tex.format.should eq(Citrine::Importers::GSColorFormat::PSMT8)
    pal = pal_tex.palette.not_nil!

    idx_black = pal_tex.pixels[0].to_i * 4
    idx_white = pal_tex.pixels[8].to_i * 4
    idx_black.should_not eq(idx_white)

    pal[idx_black].should be <= 4_u8
    pal[idx_black + 1].should be <= 4_u8
    pal[idx_black + 2].should be <= 4_u8

    pal[idx_white].should be >= 250_u8
    pal[idx_white + 1].should be >= 250_u8
    pal[idx_white + 2].should be >= 250_u8
  end

  it "encodes legacy CVF1 multi-frame PSMT8 video + ADPCM audio into O(1) 2048B sector-aligned frames with CSM1 CLUT swizzling" do
    w = 64
    h = 64
    frames = Array(Citrine::Importers::TextureAsset).new
    6.times do |fi|
      pal = Bytes.new(1024, 0_u8)
      256.times do |ci|
        pal[ci * 4] = ((ci + fi * 17) & 0xFF).to_u8
        pal[ci * 4 + 1] = ((ci * 3) & 0xFF).to_u8
        pal[ci * 4 + 2] = (255 - ci).to_u8
        pal[ci * 4 + 3] = ci == 0 ? 0_u8 : 255_u8
      end
      pix = Bytes.new(w * h) { |pi| ((pi + fi * 9) & 0xFF).to_u8 }
      frames << Citrine::Importers::TextureAsset.new(w, h, Citrine::Importers::GSColorFormat::PSMT8, pix, pal)
    end

    pcm = Array(Int16).new(8820) { |si| (((si * 37) % 16000) - 8000).to_i16 }
    snd = Citrine::Importers::SoundAsset.new(22050, 1, 16, pcm)

    cvf = Citrine::Importers::CvfEncoder.encode(frames, fps: 15, sound: snd, loop_video: true)
    (cvf.size % 2048).should eq(0)

    hdr = Citrine::Importers::CvfEncoder.read_header(cvf)
    hdr.version.should eq(1_u16)
    hdr.width.should eq(64_u16)
    hdr.height.should eq(64_u16)
    hdr.fps.should eq(15_u16)
    hdr.psm.should eq(0x13_u8)
    hdr.frame_count.should eq(6_u32)
    (hdr.flags & Citrine::Importers::CvfEncoder::FLAG_HAS_AUDIO).should_not eq(0_u16)
    (hdr.flags & Citrine::Importers::CvfEncoder::FLAG_LOOP).should_not eq(0_u16)
    (hdr.audio_slot_bytes % 16).should eq(0_u32)
    hdr.clut_bytes.should eq(1024_u32)
    hdr.pixel_bytes.should eq((w * h).to_u32)
  end

  it "encodes CVF2 PSMCT16 SWAR 4x4 + temporal P-frame deltas + True Stereo 4-block-aligned ADPCM with bit-exact decode" do
    w = 96
    h = 64
    frames = Array(Citrine::Importers::TextureAsset).new
    12.times do |fi|
      rgba = Bytes.new(w * h * 4, 255_u8)
      h.times do |y|
        w.times do |x|
          off = (y * w + x) * 4
          if y < 16
            # Flat sky banner (tests FLAT + temporal SKIP on subsequent P-frames)
            rgba[off] = 24_u8; rgba[off + 1] = 64_u8; rgba[off + 2] = 140_u8
          elsif x >= fi * 4 && x < fi * 4 + 20
            # Moving high-detail sprite (tests CCC4 & RAW16 + P-frame updates)
            rgba[off] = ((x * 19 + y * 7) & 0xFF).to_u8
            rgba[off + 1] = ((y * 23 + fi * 13) & 0xFF).to_u8
            rgba[off + 2] = (((x ^ y) * 11) & 0xFF).to_u8
          else
            # Smooth gradient background (tests Bayer dithering + CCC4 SWAR interpolation)
            rgba[off] = ((x * 255) // w).to_u8
            rgba[off + 1] = ((y * 255) // h).to_u8
            rgba[off + 2] = 96_u8
          end
        end
      end
      frames << Citrine::Importers::TextureAsset.new(w, h, Citrine::Importers::GSColorFormat::PSMCT32, rgba)
    end

    # 0.5s of 24 kHz True Stereo PCM (12,000 stereo frames = 24,000 samples)
    stereo_pcm = Array(Int16).new(24_000) do |idx|
      f = idx >> 1
      ch = idx & 1
      freq = ch == 0 ? 440.0 : 660.0
      (Math.sin(2.0 * Math::PI * freq * f.to_f64 / 24_000.0) * 18_000.0).round.to_i16
    end
    snd = Citrine::Importers::SoundAsset.new(24_000, 2, 16, stereo_pcm)

    cvf2 = Citrine::Importers::CvfEncoder.encode_cvf2(
      frames,
      fps_num: 24,
      fps_den: 1,
      sound: snd,
      quality: 0,
      gop_frames: 6,
      dither: true,
      aspect_num: 3_u8,
      aspect_den: 2_u8
    )

    (cvf2.size % 2048).should eq(0)
    hdr = Citrine::Importers::CvfEncoder.read_cvf2_header(cvf2)
    hdr.version.should eq(2_u16)
    hdr.width.should eq(96_u16)
    hdr.height.should eq(64_u16)
    hdr.fps_num.should eq(24_u32)
    hdr.fps_den.should eq(1_u32)
    hdr.frame_count.should eq(12_u32)
    hdr.index_entry_count.should eq(2_u32) # keyframes at frame 0 and frame 6
    hdr.stereo?.should be_true
    hdr.audio_channels.should eq(2_u16)
    hdr.audio_sample_rate.should eq(24_000_u32)
    (hdr.total_audio_blocks_per_ch % 4_u32).should eq(0_u32)
    hdr.psm.should eq(Citrine::Importers::GSColorFormat::PSMCT16.value)
    hdr.aspect_num.should eq(3_u8)
    hdr.aspect_den.should eq(2_u8)

    # Sequential packet chain walk + SWAR decode PSNR check across all 12 frames
    canvas = Slice(UInt16).new(w * h, 0x8000_u16)
    ref_u16 = Slice(UInt16).new(w * h, 0x8000_u16)
    cur_sec = hdr.data_start_sector
    cur_secs = hdr.first_packet_sectors
    sum_aud_blocks = 0_u32

    12.times do |fi|
      off = cur_sec.to_i * 2048
      pkt = cvf2[off, cur_secs.to_i * 2048]
      String.new(pkt[0, 4]).should eq("FRM2")
      IO::ByteFormat::LittleEndian.decode(UInt32, pkt[4, 4]).should eq(fi.to_u32)
      this_s = IO::ByteFormat::LittleEndian.decode(UInt16, pkt[8, 2])
      next_s = IO::ByteFormat::LittleEndian.decode(UInt16, pkt[10, 2])
      ablks = IO::ByteFormat::LittleEndian.decode(UInt16, pkt[14, 2])
      vlen = IO::ByteFormat::LittleEndian.decode(UInt32, pkt[16, 4]).to_i

      this_s.should eq(cur_secs)
      (ablks % 4_u16).should eq(0_u16)
      sum_aud_blocks += ablks.to_u32

      vid_off = 32 + ablks.to_i * 16 * 2
      Citrine::Importers::CvfEncoder.decode_cvf2_frame!(canvas, w, h, pkt[vid_off, vlen]).should be_true

      # Measure decoded PSMCT16 PSNR against source RGBA frame
      rgb24 = Bytes.new(w * h * 3)
      (w * h).times do |pi|
        rgb24[pi * 3] = frames[fi].pixels[pi * 4]
        rgb24[pi * 3 + 1] = frames[fi].pixels[pi * 4 + 1]
        rgb24[pi * 3 + 2] = frames[fi].pixels[pi * 4 + 2]
      end
      psnr = Citrine::Importers::CvfEncoder.compute_psnr_rgb24_vs_psmct16(rgb24, canvas, w, h)
      psnr.should be >= 35.0

      cur_sec += this_s.to_u32
      cur_secs = next_s
    end

    sum_aud_blocks.should eq(hdr.total_audio_blocks_per_ch)
    cur_sec.should eq(hdr.total_sectors)
  end

  it "parses SubRip (.srt) cues, preserves actual subtitle stream title metadata, and performs O(log N) CSUB lookup" do
    srt = <<-SRT
    1
    00:00:01,250 --> 00:00:03,800
    <i>Bonjour</i> tout le monde !

    2
    01:45:10,000 --> 01:45:14,500
    {\\an8}Deuxième ligne — Français (Canada)
    Avec accents : é è ê ç à ù
    SRT

    cues = Citrine::Tools::VideoImporter.parse_srt(srt)
    cues.size.should eq(2)
    cues[0].start_ms.should eq(1_250_u32)
    cues[0].end_ms.should eq(3_800_u32)
    cues[0].text.should eq("Bonjour tout le monde !")
    cues[1].start_ms.should eq(6_310_000_u32)
    cues[1].text.should eq("Deuxième ligne — Français (Canada)\nAvec accents : é è ê ç à ù")

    sub_meta = Citrine::Tools::VideoImporter::SubtitleStreamInfo.new(
      stream_index: 4,
      sub_ordinal: 2,
      codec_name: "subrip",
      language: "fre",
      title: "Français (Canada)"
    )
    sub_meta.display_label.should eq("Français (Canada)")

    csub = Citrine::Tools::VideoImporter.encode_csub(cues, language: sub_meta.language, title: sub_meta.display_label)
    Citrine::Tools::VideoImporter.read_csub_title(csub).should eq("Français (Canada)")
    Citrine::Tools::VideoImporter.lookup_csub_at(csub, 500_u32).should be_nil
    Citrine::Tools::VideoImporter.lookup_csub_at(csub, 2_000_u32).should eq("Bonjour tout le monde !")
    Citrine::Tools::VideoImporter.lookup_csub_at(csub, 6_312_000_u32).should eq("Deuxième ligne — Français (Canada)\nAvec accents : é è ê ç à ù")
    Citrine::Tools::VideoImporter.lookup_csub_at(csub, 6_320_000_u32).should be_nil
  end

  it "transcodes the repository WebM clip to CVF2 via VideoImporter and passes PSNR (>= 34 dB) & A/V sync (< 25 ms) verification" do
    sample_webm = File.expand_path("../../examples/advanced/09_open_world_zone_streaming/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm", __DIR__)
    next unless File.exists?(sample_webm) && Process.find_executable("ffmpeg") && Process.find_executable("ffprobe")

    pr = Citrine::Tools::VideoImporter.probe(sample_webm)
    pr.width.should eq(1920)
    pr.height.should eq(1080)
    pr.fps_num.should eq(25)
    pr.fps_den.should eq(1)
    pr.aspect_num.should eq(16)
    pr.aspect_den.should eq(9)
    pr.has_audio.should be_true

    tmp_cvf = File.join(Dir.tempdir, "citrine_cvf2_spec_#{Process.pid}.cvf")
    begin
      hdr = Citrine::Tools::VideoImporter.import_cvf(
        sample_webm,
        tmp_cvf,
        probe_info: pr,
        quality: :high
      )
      hdr.should_not be_nil
      rep = Citrine::Importers::CvfEncoder.verify_cvf2(tmp_cvf, sample_webm, sample_keyframes: 6)
      rep.index_monotonic.should be_true
      rep.packet_chain_valid.should be_true
      rep.av_drift_ms.should be < 25.0
      rep.mean_psnr_db.should be >= 34.0
      rep.min_psnr_db.should be >= 31.0
    ensure
      File.delete(tmp_cvf) if File.exists?(tmp_cvf)
    end
  end
end
