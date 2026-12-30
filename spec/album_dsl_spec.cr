require "./spec_helper"
require "file_utils"
require "../src/citrine/parser/dsl_parser"
require "../src/citrine/compiler/macro_expander"
require "../src/citrine/compiler/tool_runner"
require "../src/citrine/compiler/bytecode_compiler"
require "../src/citrine/importers/cas_encoder"
require "../src/citrine/importers/font_importer"
require "../src/stubs/citrine/audio"

describe "Citrine Audio Subsystem, Compile-Time Tools, Stereo CAS & Unicode CBF2 Fonts" do
  describe "Audio Bus Mixer" do
    it "manages independent volume levels per mixing bus" do
      Citrine::Audio.reset_buses
      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::Master, 1.0_f32)
      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::Music, 0.75_f32)
      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::SFX, 0.5_f32)
      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::Voice, 0.9_f32)

      Citrine::Audio.bus_volume(Citrine::Audio::Bus::Music).should eq(0.75_f32)
      Citrine::Audio.bus_volume(Citrine::Audio::Bus::SFX).should eq(0.5_f32)
      Citrine::Audio.effective_volume(Citrine::Audio::Bus::Music).should eq(0.75_f32)
      Citrine::Audio.effective_volume(Citrine::Audio::Bus::SFX).should eq(0.5_f32)

      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::Master, 0.5_f32)
      Citrine::Audio.effective_volume(Citrine::Audio::Bus::Music).should eq(0.375_f32)
      Citrine::Audio.effective_hw_volume(Citrine::Audio::Bus::Music).should eq((0.375_f32 * 255).round.to_i)
    end

    it "supports muting and unmuting individual audio buses" do
      Citrine::Audio.reset_buses
      Citrine::Audio.bus_muted?(Citrine::Audio::Bus::SFX).should be_false

      Citrine::Audio.mute_bus(Citrine::Audio::Bus::SFX)
      Citrine::Audio.bus_muted?(Citrine::Audio::Bus::SFX).should be_true
      Citrine::Audio.effective_volume(Citrine::Audio::Bus::SFX).should eq(0.0_f32)
      Citrine::Audio.effective_hw_volume(Citrine::Audio::Bus::SFX).should eq(0)

      Citrine::Audio.unmute_bus(Citrine::Audio::Bus::SFX)
      Citrine::Audio.bus_muted?(Citrine::Audio::Bus::SFX).should be_false
      Citrine::Audio.effective_volume(Citrine::Audio::Bus::SFX).should eq(1.0_f32)
    end
  end

  describe "Sound Domain Model & Positional Audio" do
    it "calculates 2D spatial attenuation and panning for Sound" do
      sound = Citrine::Audio::Sound.new(1_u16, "sfx/laser.cas")
      sound.handle.should eq(1_u16)
      sound.path.should eq("sfx/laser.cas")

      vol, pitch, pan = Citrine::Audio.calculate_positional(100.0_f32, 100.0_f32, 100.0_f32, 100.0_f32, 200.0_f32)
      vol.should eq(1.0_f32)
      pitch.should eq(1.0_f32)
      pan.should eq(0.0_f32)

      vol2, _pitch2, pan2 = Citrine::Audio.calculate_positional(100.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 200.0_f32)
      vol2.should be < 1.0_f32
      pan2.should be > 0.0_f32

      _vol3, _pitch3, pan3 = Citrine::Audio.calculate_positional(0.0_f32, 0.0_f32, 100.0_f32, 0.0_f32, 200.0_f32)
      pan3.should be < 0.0_f32
    end
  end

  describe "Streaming Music Engine" do
    it "manages playback state and transport commands" do
      Citrine::Audio.stop_music
      Citrine::Audio.music_playing?.should be_false

      Citrine::Audio.play_music(2)
      Citrine::Audio.music_playing?.should be_true
      Citrine::Audio.current_music_track.should eq(2)

      Citrine::Audio.pause_music
      Citrine::Audio.music_playing?.should be_false

      Citrine::Audio.resume_music
      Citrine::Audio.music_playing?.should be_true

      Citrine::Audio.seek_music(45.5_f32)
      Citrine::Audio.music_time.should eq(45.5_f32)

      Citrine::Audio.stop_music
      Citrine::Audio.music_playing?.should be_false
      Citrine::Audio.music_time.should eq(0.0_f32)
    end
  end

  describe "Retired Citrine.album & Compile-Time Citrine Tools" do
    it "confirms legacy Citrine.album built-in macro expansion has been retired from core Citrine" do
      source = "require \"citrine\"\nx = Citrine.album\n"
      expander = Citrine::MacroExpander.new("retired_check.cr")
      expanded = expander.expand(Crystal::Parser.new(source).parse)
      expanded.to_s.should_not contain("Citrine::Audio::Album.new")
    end

    it "compiles, caches, and executes user-written citrine tools via {{ run(...) }} and ingests DiscManifest directives" do
      tmp_proj = File.join(Dir.tempdir, "citrine_tool_spec_#{Process.pid}_#{Random.rand(1000..9999)}")
      Dir.mkdir_p(File.join(tmp_proj, "tools"))
      Dir.mkdir_p(File.join(tmp_proj, "src"))

      begin
        File.write(File.join(tmp_proj, "tools", "emit_meta.cr"), <<-CR)
          require "citrine/tools"
          label = ARGV[0]? || "default"
          blob_path = Citrine::Tools.cache_path("gen/hello.bin")
          File.write(blob_path, "HELLO_PS2")
          Citrine::Tools.emit_disc_file(blob_path, "data/hello.bin", loose: true)
          puts %(GENERATED_TOOL_LABEL = "\#{label.upcase}")
          puts "GENERATED_TOOL_MAGIC = 42"
        CR

        File.write(File.join(tmp_proj, "src", "macros.cr"), <<-CR)
          macro bake_custom_label(tag = "spotify")
            {{ run("../tools/emit_meta.cr", tag) }}
          end
        CR

        main_path = File.join(tmp_proj, "main.cr")
        File.write(main_path, <<-CR)
          require "citrine"
          require "./src/macros"
          bake_custom_label "hakita"
          puts GENERATED_TOOL_LABEL
          puts GENERATED_TOOL_MAGIC
        CR

        Citrine::ISO::DiscManifest.reset!
        Citrine::ToolRunner.reset_session!
        prog = Citrine::DslParser.new(main_path).parse(File.read(main_path))
        cbc = Citrine::BytecodeCompiler.new(main_path).compile(prog)
        cbc.size.should be > 32

        Citrine::ISO::DiscManifest.current.has_file?("data/hello.bin").should be_true
        Citrine::ISO::DiscManifest.current.loose_patterns.should contain("data/hello.bin")

        cached_bins = Dir.children(File.join(tmp_proj, ".citrine", "tools"))
        cached_bins.any?(&.starts_with?("emit_meta_")).should be_true
      ensure
        FileUtils.rm_rf(tmp_proj) if Dir.exists?(tmp_proj)
      end
    end
  end

  describe "True Stereo CasEncoder & Multi-Page Unicode CBF2 FontImporter" do
    it "encodes stereo 16-bit PCM into 512-Left + 512-Right SPU2 ADPCM banks with accurate CAS\\1 metadata" do
      samples = Array(Int16).new(64_000)
      32_000.times do |fi|
        l = (Math.sin(fi.to_f64 * 0.08) * 18_000.0).to_i16
        r = (Math.cos(fi.to_f64 * 0.05) * 18_000.0).to_i16
        samples << l
        samples << r
      end
      snd = Citrine::Importers::SoundAsset.new(32_000, 2, 16, samples)
      cfg = Citrine::Importers::CasConfig.new(channels: 2, loop_audio: false, sample_rate: 32_000)
      cas_bytes = Citrine::Importers::CasEncoder.encode(snd, cfg)

      cas_bytes.size.should eq(2048 + 3 * 16_384)
      hdr = Citrine::Importers::CasHeader.read(IO::Memory.new(cas_bytes))
      hdr.channels.should eq(2_u16)
      hdr.flags.should eq(0x0002_u16)
      hdr.sample_rate.should eq(32_000_u32)
      hdr.total_blocks.should eq(3_072_u32)
      hdr.duration_ms.should eq(1_000_u32)
    end

    it "rasterizes Japanese Kanji, Hiragana, Katakana, and ASCII into a compact CBF2 multi-script font" do
      ttf_path = "examples/advanced/01_optical_music_player/assets/fonts/BoutiqueBitmap9x9.ttf"
      fb_path = "examples/advanced/01_optical_music_player/assets/fonts/VonwaonBitmap-16px.ttf"
      File.exists?(ttf_path).should be_true
      corpus = "ネオ東京 アンディとロックとベンガルトラとウィスキー 完全版「バンドBについて」 夜韻 創業"
      font = Citrine::Importers::FontImporter.import_unicode_ttf(
        File.read(ttf_path).to_slice,
        point_size: 16,
        name: "boutique_cjk16",
        presets: [:ascii, :hiragana, :katakana, :cjk_symbols],
        corpus: corpus,
        fallback_fonts: [File.read(fb_path).to_slice],
        pixel_snap: true
      )

      font.page_count.should be >= 1
      font.glyphs.has_key?('東'.ord).should be_true
      font.glyphs.has_key?('京'.ord).should be_true
      font.glyphs.has_key?('夜'.ord).should be_true
      font.glyphs.has_key?('韻'.ord).should be_true

      cbf_bytes = font.to_cbf
      String.new(cbf_bytes[0, 4]).should eq("CBF2")
    end

    it "compiles upgraded 10_cd_player via project-only add_album / build_music_disc! macros" do
      Citrine::ISO::DiscManifest.reset!
      Citrine::ToolRunner.reset_session!
      main_file = "examples/advanced/01_optical_music_player/main.cr"
      prog = Citrine::DslParser.new(main_file).parse(File.read(main_file))
      compiler = Citrine::BytecodeCompiler.new(main_file)
      cbc_bytes = compiler.compile(prog)
      cbc_bytes.size.should be > 64

      manifest = Citrine::ISO::DiscManifest.current
      manifest.has_file?("albums/library.bin").should be_true
      manifest.has_file?("albums/ui_font.cbf").should be_true
      manifest.has_file?("albums/a000/cover.cbt").should be_true
      cas_entries = manifest.data_files.select { |df| df.target_name.ends_with?(".cas") }
      cas_entries.size.should eq(13)
    end
  end
end
