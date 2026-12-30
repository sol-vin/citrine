require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/importers/font_importer"

describe "PS2 24_font_explorer Multi-Format Vector, Bitmap & Pan-Unicode Disc Explorer" do
  it "packs JSON, OTF-CFF, WOFF, TTF, FNT, BDF, PNG-grid, and CJK Unicode fonts onto disc, streams fonts on demand, and cycles all 4 inspector views cleanly on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("font_explorer_interactive_showcase")
    tc.target("examples/advanced/04_pan_unicode_font_explorer/main.cr")
    tc.boot_screen = false

    # Exercise DualShock 2 controls across formats and all 4 inspector tabs:
    # - Frame 16: R1       -> switch Monogram JSON -> Avenue Pixel OTF-CFF
    # - Frame 30: R1       -> switch OTF-CFF       -> Abstractus WOFF 1.0
    # - Frame 44: Square   -> switch Specimen      -> Unicode & Scripts Wall
    # - Frame 58: Cross    -> jump to next multilingual/CJK/bitmap font
    # - Frame 72: Square   -> switch Unicode Wall  -> Interactive Charmap & 8x Loupe
    # - Frame 84: Right    -> move Charmap glyph cursor
    # - Frame 96: Square   -> switch Charmap       -> Live PSMT8 GS VRAM Atlas View
    # - Frame 108: Circle  -> toggle Nearest 1:1 vs Bilinear AA sampler (reload .cbf)
    # - Frame 120: Triangle-> open Scrollable Disc Font Catalog drawer
    tc.inject_input(16, Citrine::PadButton::R1, duration: 2)
    tc.inject_input(30, Citrine::PadButton::R1, duration: 2)
    tc.inject_input(44, Citrine::PadButton::Square, duration: 2)
    tc.inject_input(58, Citrine::PadButton::Cross, duration: 2)
    tc.inject_input(72, Citrine::PadButton::Square, duration: 2)
    tc.inject_input(84, Citrine::PadButton::Right, duration: 2)
    tc.inject_input(96, Citrine::PadButton::Square, duration: 2)
    tc.inject_input(108, Citrine::PadButton::Circle, duration: 2)
    tc.inject_input(120, Citrine::PadButton::Triangle, duration: 2)

    bytes, _sm = tc.compile
    bytes.size.should be > 32

    res = tc.boot_pcsx2(timeout: 12.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults
  end

  it "verifies Font#page_texture_handle, Font#has_glyph?, Font#glyph_metric, and 100% GS VRAM reclamation across multi-format .cbf streaming on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("font_introspection_and_vram_reclaim_ps2")
    tc.boot_screen = false
    tc.auto_test_harness = true

    json_fnt = Citrine::Importers::FontImporter.import_font_file(
      "examples/advanced/04_pan_unicode_font_explorer/fonts_src/monogram-bitfontmaker.json",
      unicode: true,
      presets: [:ascii, :latin_ext, :cyrillic, :symbols]
    )
    otf_fnt = Citrine::Importers::FontImporter.import_font_file(
      "examples/advanced/04_pan_unicode_font_explorer/fonts_src/AvenuePixel-Regular.otf",
      unicode: true,
      presets: [:ascii, :latin_ext]
    )
    tc.add_iso_file("fonts/mono_json.cbf", json_fnt.to_cbf)
    tc.add_iso_file("fonts/avenue_cff.cbf", otf_fnt.to_cbf)

    tc.source(<<-'CRYSTAL')
      require "citrine"

      Citrine.init_window(640, 448, "Font Introspection Spec")
      vram_start = Citrine.texture_query(0, 7)

      f_json = Font.load("fonts/mono_json.cbf", true)
      Test.assert(f_json.valid?, "json_font_loaded")
      Test.assert(f_json.page_texture_handle(0) > 0, "json_page0_handle_valid")
      Test.assert(f_json.has_glyph?(65), "json_has_ascii_A")
      Test.assert(f_json.has_glyph?(1044), "json_has_cyrillic_D")
      Test.assert(!f_json.has_glyph?(0x9999), "json_missing_unmapped_kanji")
      Test.assert(f_json.glyph_metric(65, 3) > 0, "json_A_width_positive")
      Test.assert(f_json.glyph_metric(65, 7) > 0, "json_A_xadvance_positive")

      f_json.unload
      Test.assert_equal(vram_start, Citrine.texture_query(0, 7), "json_vram_100pct_reclaimed")

      f_cff = Font.load("fonts/avenue_cff.cbf", false)
      Test.assert(f_cff.valid?, "cff_otf_font_loaded")
      Test.assert(f_cff.has_glyph?(79), "cff_otf_has_O")
      Test.assert(f_cff.glyph_metric(79, 3) > 0, "cff_otf_O_width_positive")

      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      f_cff.draw("Avenue Pixel PostScript CFF on PS2 GS!", 24, 32, f_cff.size, Color::White)
      Citrine.draw_texture_pro(f_cff.page_texture_handle(0), 0, 0, 128, 128, 24, 64, 128, 128, 0.0_f32, 0.0_f32, 0.0_f32, Color::White, 0)
      Citrine.end_drawing

      f_cff.unload
      Test.assert_equal(vram_start, Citrine.texture_query(0, 7), "cff_otf_vram_100pct_reclaimed")
      Test.close
    CRYSTAL

    tc.compile
    res = tc.boot_pcsx2(timeout: 12.seconds)
    res.should_pass(
      "json_font_loaded",
      "json_page0_handle_valid",
      "json_has_ascii_A",
      "json_has_cyrillic_D",
      "json_missing_unmapped_kanji",
      "json_A_width_positive",
      "json_A_xadvance_positive",
      "json_vram_100pct_reclaimed",
      "cff_otf_font_loaded",
      "cff_otf_has_O",
      "cff_otf_O_width_positive",
      "cff_otf_vram_100pct_reclaimed"
    )
    res.should_not_have_memory_faults
  end
end
