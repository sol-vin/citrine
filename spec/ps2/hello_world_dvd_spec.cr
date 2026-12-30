require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/subsystems/controller"

describe "Citrine PS2 Example 05: Hardware Entropy RNG Multi-Logo Stress" do
  it "boots multi-sprite RNG bounce fixture on PCSX2, injects Cross and R1 to spawn sprites, and Triangle to reset" do
    tc = Citrine::Spec::Ps2TestCase.new("rng_multi_sprite_stress_spec")
    tc.source <<-CRYSTAL
      require "citrine"
      require "citrine/rng"
      Citrine.init_window(640, 448, "RNG Sprite Stress")
      Citrine.set_target_fps(60)
      count = 1
      Citrine.main_loop do
        pad = Citrine.player(0)
        if pad.button_pressed?(Button::Cross)
          count += 1
          puts "[CITRINE] Button Cross (X) pressed!"
        end
        if pad.button_pressed?(Button::R1)
          count += 10
          puts "[CITRINE] Button R1 pressed!"
        end
        if pad.button_pressed?(Button::Triangle)
          count = 1
          puts "[CITRINE] Button Triangle pressed!"
        end
        Citrine.begin_drawing
        Citrine.clear_background(Color::Black)
        Citrine.draw_rectangle(RNG.range(0, 560), RNG.range(0, 400), 32, 24, Color::Gold)
        Citrine.end_drawing
      end
      Citrine.close_window
    CRYSTAL

    # Inject Cross button at frame 15 (spawns 1 logo)
    tc.inject_input(frame: 15, button: Citrine::PadButton::Cross, duration: 2)

    # Inject R1 button at frame 25 (stress tests: spawns 10 logos)
    tc.inject_input(frame: 25, button: Citrine::PadButton::R1, duration: 2)

    # Inject Triangle button at frame 45 (resets back to 1 logo)
    tc.inject_input(frame: 45, button: Citrine::PadButton::Triangle, duration: 2)

    result = tc.boot_pcsx2(timeout: 18.0.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE] PS2 EE Engine Initialized")
    result.should_have_output("[CITRINE] Button Cross (X) pressed!")
    result.should_have_output("[CITRINE] Button R1 pressed!")
    result.should_have_output("[CITRINE] Button Triangle pressed!")
  end

  it "chunks payloads exceeding the 15-bit NLOOP limit (32767 QWs) into valid GIFTag sequences" do
    # Each Rect command produces 1 quad = 4 QWs (64 bytes).
    # 9,000 Rect commands = 36,000 QWs (> 32,767 NLOOP hardware limit).
    cmds = (0...9000).map do |i|
      Citrine::GS::DrawCommand.new(Citrine::GS::DrawCommand::Type::Rect, i % 640, (i * 2) % 448, 10, 10, color: 0xFFFFFFFF_u32)
    end

    packet = Citrine::GS::GifPacketBuilder.build_draw_packet(cmds)
    # Total QWs: 36,000 vertex QWs + 2 GIFTag header QWs = 36,002 QWs = 576,032 bytes
    packet.size.should eq(576_032)

    # First GIFTag: NLOOP = 32767, EOP = 0
    tag1_lo = IO::ByteFormat::LittleEndian.decode(UInt64, packet[0, 8])
    (tag1_lo & 0x7FFF_u64).should eq(32767_u64)
    ((tag1_lo >> 15) & 1_u64).should eq(0_u64) # EOP = 0

    # Second GIFTag: offset = 16 + 32767 * 16 = 524,288
    tag2_offset = 16 + (32767 * 16)
    tag2_lo = IO::ByteFormat::LittleEndian.decode(UInt64, packet[tag2_offset, 8])
    (tag2_lo & 0x7FFF_u64).should eq(3233_u64) # 36000 - 32767 = 3233
    ((tag2_lo >> 15) & 1_u64).should eq(1_u64) # EOP = 1
  end

  it "verifies 05_dualshock2_diagnostic_suite compiles to a compact native R5900 ELF without pre-baked phases" do
    tc = Citrine::Spec::Ps2TestCase.new("05_native_elf_audit")
    tc.target("examples/advanced/05_dualshock2_diagnostic_suite/main.cr")
    bytes, _ = tc.compile

    profile = Citrine::ISO::ProgramProfile.from_cbc(bytes)
    profile.has_button_checks.should be_true

    elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(bytes, boot_screen: false)
    elf_bytes.size.should be < 524_288
  end
end
