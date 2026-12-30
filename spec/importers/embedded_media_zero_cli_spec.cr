require "../spec_helper"
require "../../src/citrine/importers/embedded_media"
require "../../src/citrine/importers/fluorite_media"
require "../../src/citrine/importers/texture_conditioner"
require "../../src/citrine/importers/cas_encoder"
require "../../src/citrine/importers/cvf_encoder"
require "../../src/citrine/tools/music_importer"
require "../../src/citrine/tools/video_importer"
require "../../src/citrine/tools/texture_importer"
require "../../src/citrine/cradare2/r5900_disassembler"
require "../../src/citrine/debugger/radare2_bridge"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"

describe "Citrine Embedded Media & R5900 Disassembler (Zero External CLI Subprocesses)" do
  it "operates 100% in-process with PATH='' across images, audio, video, and MIPS R5900 ELF disassembly" do
    orig_path = ENV["PATH"]?
    tmp_dir = File.join(Dir.tempdir, "citrine_zero_cli_spec_#{Random::Secure.hex(4)}")
    Dir.mkdir_p(tmp_dir)

    begin
      # Wipe PATH completely so any hidden Process.run("ffmpeg" / "ffprobe" / "radare2") would fail immediately!
      ENV["PATH"] = ""

      Citrine::Importers::EmbeddedMedia.available?.should be_true
      Citrine::Importers::EmbeddedMedia.version.should contain("ffmpeg-7.")
      Citrine::Importers::FluoriteMedia.ffmpeg_installed?.should be_true
      Citrine::Importers::FluoriteMedia.ffprobe_installed?.should be_true
      Citrine::Debugger::Radare2Bridge.available?.should be_true

      # 1. Image decoding (PNG + JPEG) & TextureConditioner -> .cbt + opaque crop detection
      png_src = "assets/cc0_library/textures/spritesheet_lasers.png"
      jpg_src = "examples/advanced/01_optical_music_player/album/cover.jpg"

      crop = Citrine::Importers::TextureConditioner.detect_opaque_crop(png_src)
      crop.should_not be_nil
      crop.not_nil!.width.should be > 0

      cbt_png_out = File.join(tmp_dir, "lasers.cbt")
      info_png = Citrine::Importers::TextureConditioner.condition_to_cbt(png_src, cbt_png_out, max_dim: 128)
      File.exists?(cbt_png_out).should be_true
      info_png.pot_width.should be >= 16

      cbt_jpg_out = File.join(tmp_dir, "cover.cbt")
      info_jpg = Citrine::Importers::TextureConditioner.condition_to_cbt(jpg_src, cbt_jpg_out, max_dim: 128)
      File.exists?(cbt_jpg_out).should be_true
      info_jpg.pot_width.should eq(128)

      # 2. Audio probing & transcoding (OGG + WAV -> .vag, .cas, CD-DA .raw)
      ogg_src = "assets/cc0_library/music/alpha_dance_loop.ogg"
      wav_src = "assets/cc0_library/sfx/alert_chime.wav"

      trk_probe = Citrine::Tools::MusicImporter.probe(ogg_src)
      trk_probe.duration_seconds.should be > 1.0
      trk_probe.sample_rate.should be > 8000

      vag_out = File.join(tmp_dir, "alert.vag")
      Citrine::Tools::MusicImporter.import_sfx(wav_src, vag_out, sample_rate: 22_050).should be_true
      File.size(vag_out).should be > 64

      cas_out = File.join(tmp_dir, "alpha.cas")
      cas_hdr = Citrine::Tools::MusicImporter.import_stream(ogg_src, cas_out, sample_rate: 24_000, stereo: true)
      cas_hdr.should_not be_nil
      cas_hdr.not_nil!.channels.should eq(2_u8)

      cdda_out = File.join(tmp_dir, "alpha_cdda.raw")
      Citrine::Importers::FluoriteMedia.convert_cdda(
        ogg_src,
        cdda_out,
        Citrine::Importers::FluoriteMedia::CddaConfig.new(duration_seconds: 0.5)
      ).should be_true
      (File.size(cdda_out) % 2352).should eq(0)

      # 3. Video probing, poster .cbt, CVF2 encoding + PSNR verification, and MPEG-2 .pss encoding
      webm_src = "examples/advanced/09_open_world_zone_streaming/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm"
      vprobe = Citrine::Tools::VideoImporter.probe(webm_src)
      vprobe.width.should be > 64
      vprobe.height.should be > 64
      vprobe.duration_seconds.should be > 1.0

      poster_out = File.join(tmp_dir, "poster.cbt")
      pbytes, _pal = Citrine::Tools::VideoImporter.extract_poster_cbt(webm_src, poster_out, vprobe.duration_seconds, width: 128, height: 64)
      pbytes.should be > 128

      cvf_out = File.join(tmp_dir, "clip.cvf")
      cvf_cfg = Citrine::Importers::CvfEncoder::Cvf2EncodeConfig.new(
        width: 160,
        height: 112,
        fps_num: 12,
        fps_den: 1,
        audio_rate: 22_050,
        audio_channels: 2,
        duration_sec: 1.0
      )
      cvf_hdr = Citrine::Importers::CvfEncoder.encode_cvf2_from_ffmpeg(webm_src, cvf_out, cvf_cfg)
      cvf_hdr.should_not be_nil
      cvf_hdr.not_nil!.frame_count.should be >= 8

      acc = Citrine::Importers::CvfEncoder.verify_cvf2(cvf_out, webm_src, sample_keyframes: 2)
      acc.index_monotonic.should be_true
      acc.packet_chain_valid.should be_true
      acc.mean_psnr_db.should be > 20.0

      pss_out = File.join(tmp_dir, "clip.pss")
      st_pss, dvd_meta = Citrine::Importers::FluoriteMedia.convert_video(
        webm_src,
        pss_out,
        Citrine::Importers::FluoriteMedia::VideoConfig.new(fps: 12, width: 160, height: 112, dvd_track: true)
      )
      st_pss.success?.should be_true
      dvd_meta.should_not be_nil
      (File.size(pss_out) % 2048).should eq(0)

      # 4. Pure-Crystal MIPS R5900 + MMI Disassembler & ELF32 Memory Map Auditor
      src = "require \"citrine\"\nCitrine.init_window(640, 448, \"Disasm\")\nx = 42\nputs x\n"
      prog = Citrine::DslParser.new("disasm_test.cr").parse(src)
      cbc = Citrine::BytecodeCompiler.new("disasm_test.cr").compile(prog)
      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc)

      elf_path = File.join(tmp_dir, "test_game.elf")
      File.write(elf_path, elf_bytes)

      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map(elf_path)
      audit.valid.should be_true
      audit.errors.should be_empty

      dis_lines = Citrine::Debugger::Radare2Bridge.disassemble_bytes(elf_bytes, "main", 32)
      dis_lines.size.should eq(32)

      # Verify R5900 128-bit LQ/SQ and MMI instruction decoding directly
      lq_line = Citrine::Cradare2::R5900Disassembler.decode_instruction(0x7BC40010_u32, 0x00100100_u32)
      lq_line.mnemonic.should eq("lq")
      sq_line = Citrine::Cradare2::R5900Disassembler.decode_instruction(0x7FC40020_u32, 0x00100104_u32)
      sq_line.mnemonic.should eq("sq")
      paddw_line = Citrine::Cradare2::R5900Disassembler.decode_instruction(0x70853008_u32, 0x00100108_u32)
      paddw_line.mnemonic.should eq("paddw")
    ensure
      ENV["PATH"] = orig_path || ""
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end
end
