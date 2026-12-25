require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 10_cd_player Audio Streaming, Transport Controls & High-Res Cover Art UI" do
  it "streams optical .cas tracks, switches tracks, seeks via Float32 seconds, and renders 512x512 cover art cleanly on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("cd_player_interactive_transport")
    tc.target("examples/10_cd_player/main.cr")
    tc.boot_screen = false

    # Schedule live DualShock 2 button presses across frames:
    # - Frame 15: DPAD Right -> switch Track 0 -> Track 1 (S.IRX prints ">>> Play track 1")
    # - Frame 35: R1         -> +10s jump via Audio.seek_music(elapsed_sec) (S.IRX prints ">>> Seek bank 8")
    # - Frame 50: Triangle   -> toggle High-Res Album Art Showcase View (232x232 scaled DrawTexturePro)
    # - Frame 65: DPAD Down  -> decrease master volume via Audio.set_volume
    tc.inject_input(15, Citrine::PadButton::Right, duration: 2)
    tc.inject_input(35, Citrine::PadButton::R1, duration: 2)
    tc.inject_input(50, Citrine::PadButton::Triangle, duration: 2)
    tc.inject_input(65, Citrine::PadButton::Down, duration: 2)

    bytes, _sm = tc.compile
    bytes.size.should be > 18

    res = tc.boot_pcsx2(timeout: 5.5.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults

    # Verify S.IRX primed Track 0 into SPU2 ping-pong banks 0x15000 & 0x19000
    res.should_have_output(">>> Play track 0")
    res.should_have_output(">>> Stream bank 0 to 0x15000")
    res.should_have_output(">>> Stream bank 1 to 0x19000")

    # Verify DPAD Right switched optical stream to Track 1
    res.should_have_output(">>> Play track 1")

    # Verify R1 (+10s) seeked via Float32 seconds to bank 8 (~10,000 ms / 1,195 ms = 8)
    res.should_have_output(">>> Seek bank 8")
  end

  it "verifies Audio.set_volume, enum case dispatch, Float32#round, and 512x512 cover.cbt GS VRAM descriptor on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("cd_player_volume_and_cover_vram")
    tc.boot_screen = false
    tc.auto_test_harness = true
    tc.add_iso_file("cover.cbt", File.read("examples/10_cd_player/cover.cbt").to_slice)
    tc.add_iso_file("track01.cas", File.read("examples/10_cd_player/track01.cas").to_slice)

    tc.source(<<-'CRYSTAL')
      require "citrine"
      require "citrine/draw2d"
      require "citrine/audio"

      Citrine.init_window(640, 448, "CD Player Verification")

      # 1. Verify Float32#round, #floor, #ceil, #trunc on R5900 COP1
      Test.assert_equal(240, (0.9411765_f32 * 255.0_f32).round.to_i, "float_round_240")
      Test.assert_equal(-3, (-2.6_f32).round.to_i, "float_round_neg")
      Test.assert_equal(-3, (-2.2_f32).floor.to_i, "float_floor_neg")
      Test.assert_equal(3, (2.2_f32).ceil.to_i, "float_ceil_pos")

      # 2. Verify Citrine::Audio.set_volume & enum Bus case dispatch (no zero-mute regression!)
      ret_v = Citrine::Audio.set_volume(240)
      eff_music = Citrine::Audio.effective_hw_volume(Citrine::Audio::Bus::Music, 1.0)
      eff_sym = Citrine::Audio.effective_hw_volume(:music, 1.0)
      Test.assert_equal(240, ret_v, "set_volume_returns_240")
      Test.assert_equal(240, eff_music, "effective_music_hw_vol_240")
      Test.assert_equal(240, eff_sym, "effective_sym_hw_vol_240")

      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::Music, 0.5_f32)
      eff_half = Citrine::Audio.effective_hw_volume(Citrine::Audio::Bus::Music, 1.0)
      Test.assert_equal(120, eff_half, "effective_music_half_120")
      Citrine::Audio.set_bus_volume(Citrine::Audio::Bus::Music, 1.0_f32)

      # 3. Verify 512x512 High-Res PSMT8 CLUT8 cover.cbt upload & scaled UI rendering
      cover_tex = Citrine.load_texture("cover.cbt")
      cw = Citrine.texture_query(cover_tex, 1)
      ch = Citrine.texture_query(cover_tex, 2)
      cpsm = Citrine.texture_query(cover_tex, 5)
      ctbp = Citrine.texture_query(cover_tex, 3)
      ccbp = Citrine.texture_query(cover_tex, 4)
      cblks = Citrine.texture_query(cover_tex, 6)

      Test.assert(cover_tex > 0, "cover_tex_loaded")
      Test.assert_equal(512, cw, "cover_width_512")
      Test.assert_equal(512, ch, "cover_height_512")
      Test.assert_equal(0x13, cpsm, "cover_psm_psmt8")
      Test.assert_equal(ctbp + 1024, ccbp, "cover_clut_offset_1024_blks")
      Test.assert_equal(1028, cblks, "cover_total_blocks_1028")

      # Render both Standard Player Card (138x138) and Showcase Sleeve (232x232) via GS DMA2
      Citrine.begin_drawing
      Citrine.clear_background(Color.new(12_u8, 14_u8, 22_u8, 255_u8))
      Citrine.draw_rectangle(32, 48, 146, 146, Color::DarkGray)
      Citrine.draw_rectangle(34, 50, 142, 142, Color::Black)
      Citrine.draw_texture_pro(cover_tex, 0, 0, cw, ch, 36, 52, 138, 138, 0.0_f32, 0, 0, Color::White)
      Citrine.draw_texture_pro(cover_tex, 0, 0, cw, ch, 36, 58, 232, 232, 0.0_f32, 0, 0, Color::White)
      Citrine.end_drawing
      Test.pass("cover_ui_cards_rendered")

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
      "effective_music_half_120",
      "cover_tex_loaded",
      "cover_width_512",
      "cover_height_512",
      "cover_psm_psmt8",
      "cover_clut_offset_1024_blks",
      "cover_total_blocks_1028",
      "cover_ui_cards_rendered"
    )
    res.should_not_have_memory_faults
  end
end
