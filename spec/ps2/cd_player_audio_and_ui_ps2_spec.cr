require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/importers/image_importer"
require "../../src/citrine/importers/font_importer"

describe "PS2 10_cd_player True Stereo Streaming, Transport Controls, 1MB PSMCT32 Cover Art & CBF2 Unicode UI" do
  it "streams stereo optical .cas tracks, switches tracks, seeks via 28-bit FPU bank math, and renders 1MB cover art cleanly on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("cd_player_interactive_transport")
    tc.target("examples/advanced/01_optical_music_player/main.cr")
    tc.boot_screen = false

    # Schedule live DualShock 2 button presses across frames:
    # - Frame 15: DPAD Right -> switch Track 0 -> Track 1 via DISC.TOC dynamic slot 15
    # - Frame 35: R1         -> +10s jump via 28-bit Audio.seek_music (~10.3s * 32000 / 14336 = bank 23)
    # - Frame 50: Triangle   -> toggle Zen Cover Art Showcase
    # - Frame 65: DPAD Down  -> scroll tracklist focus
    tc.inject_input(15, Citrine::PadButton::Right, duration: 2)
    tc.inject_input(35, Citrine::PadButton::R1, duration: 2)
    tc.inject_input(50, Citrine::PadButton::Triangle, duration: 2)
    tc.inject_input(65, Citrine::PadButton::Down, duration: 2)

    bytes, _sm = tc.compile
    bytes.size.should be > 18

    res = tc.boot_pcsx2(timeout: 8.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults

    # Verify S.IRX primed True Stereo Track 0 into Left/Right ping-pong banks (0x15000+0x19000 & 0x17000+0x1B000)
    res.should_have_output(">>> Play track 15")
    res.should_have_output(">>> Stream bank 0 to 0x15000")
    res.should_have_output(">>> Stream bank 1 to 0x17000")

    # Verify R1 (+10s) seeked via exact 32 kHz Stereo FPU bank calculation
    res.should_have_output(">>> Seek bank 2")
  end

  it "verifies Audio.set_volume, 1MB 512x512 PSMCT32 cover.cbt GS VRAM upload, and CBF2 Japanese Unicode font rendering on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("cd_player_volume_and_cover_vram")
    tc.boot_screen = false
    tc.auto_test_harness = true

    rgba_1mb = Bytes.new(512 * 512 * 4, 200_u8)
    tex_32 = Citrine::Importers::TextureAsset.new(512, 512, Citrine::Importers::GSColorFormat::PSMCT32, rgba_1mb)
    tc.add_iso_file("hero32.cbt", tex_32.to_cbt)

    ttf_bytes = File.read("examples/advanced/01_optical_music_player/assets/fonts/BoutiqueBitmap9x9.ttf").to_slice
    uni_font = Citrine::Importers::FontImporter.import_unicode_ttf(
      ttf_bytes,
      point_size: 16,
      name: "boutique_cjk16",
      presets: [:ascii, :hiragana, :katakana, :cjk_symbols],
      corpus: "ネオ東京 夜韻 完全版「バンドBについて」",
      pixel_snap: true
    )
    tc.add_iso_file("uni.cbf", uni_font.to_cbf)

    tc.source(<<-'CRYSTAL')
      require "citrine"
      require "citrine/draw2d"
      require "citrine/audio"

      Citrine.init_window(640, 448, "CD Player 32-Bit & Unicode Verification")

      # 1. Verify Float32#round, #floor, #ceil on R5900 COP1
      Test.assert_equal(240, (0.9411765_f32 * 255.0_f32).round.to_i, "float_round_240")
      Test.assert_equal(-3, (-2.6_f32).round.to_i, "float_round_neg")
      Test.assert_equal(-3, (-2.2_f32).floor.to_i, "float_floor_neg")
      Test.assert_equal(3, (2.2_f32).ceil.to_i, "float_ceil_pos")

      # 2. Verify Citrine::Audio.set_volume & enum Bus case dispatch
      ret_v = Citrine::Audio.set_volume(240)
      eff_music = Citrine::Audio.effective_hw_volume(Citrine::Audio::Bus::Music, 1.0)
      eff_sym = Citrine::Audio.effective_hw_volume(:music, 1.0)
      Test.assert_equal(240, ret_v, "set_volume_returns_240")
      Test.assert_equal(240, eff_music, "effective_music_hw_vol_240")
      Test.assert_equal(240, eff_sym, "effective_sym_hw_vol_240")

      # 3. Verify 1.00 MB (512x512 PSMCT32 32-bit truecolor = 4,096 GS blocks) hero cover upload & unload
      cover_tex = Citrine.load_texture("hero32.cbt")
      cw = Citrine.texture_query(cover_tex, 1)
      ch = Citrine.texture_query(cover_tex, 2)
      cpsm = Citrine.texture_query(cover_tex, 5)
      cblks = Citrine.texture_query(cover_tex, 6)

      Test.assert(cover_tex > 0, "cover_tex_loaded")
      Test.assert_equal(512, cw, "cover_width_512")
      Test.assert_equal(512, ch, "cover_height_512")
      Test.assert_equal(0x00, cpsm, "cover_psm_psmct32")
      Test.assert_equal(4096, cblks, "cover_total_blocks_4096_1mb")

      # 4. Verify multi-script CBF2 Japanese Unicode font loads & measures UTF-8 CJK strings
      fnt = Font.load("uni.cbf", true)
      Test.assert(fnt.valid?, "unicode_cbf2_loaded")
      jp_w = fnt.measure("ネオ東京 • 夜韻", 16)
      Test.assert(jp_w > 64, "unicode_cjk_measured")

      Citrine.begin_drawing
      Citrine.clear_background(Color.new(12_u8, 12_u8, 16_u8, 255_u8))
      Citrine.draw_texture_pro(cover_tex, 0, 0, cw, ch, 26, 48, 232, 232, 0.0_f32, 0, 0, Color::White)
      fnt.draw("ネオ東京 • 夜韻", 280, 100, 16, Color::White)
      fnt.draw_marquee("完全版「バンドBについて」 — Spotify PS2 Player", 280, 130, 180, 2.5_f32, 16, Color::Green)
      Citrine.end_drawing
      Test.pass("cover32_and_unicode_rendered")

      Test.close
    CRYSTAL

    tc.compile
    res = tc.boot_pcsx2(timeout: 12.seconds)
    res.should_pass(
      "float_round_240",
      "float_round_neg",
      "float_floor_neg",
      "float_ceil_pos",
      "set_volume_returns_240",
      "effective_music_hw_vol_240",
      "effective_sym_hw_vol_240",
      "cover_tex_loaded",
      "cover_width_512",
      "cover_height_512",
      "cover_psm_psmct32",
      "cover_total_blocks_4096_1mb",
      "unicode_cbf2_loaded",
      "unicode_cjk_measured",
      "cover32_and_unicode_rendered"
    )
    res.should_not_have_memory_faults
  end
end
