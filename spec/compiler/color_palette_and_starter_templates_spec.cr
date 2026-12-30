require "../spec_helper"
require "../../src/citrine/cli/new_command"

private def compile_ps2_elf_bytes(source : String, filename : String = "test_starter.cr") : Tuple(Citrine::BytecodeCompiler, Bytes, Bytes)
  parser = Citrine::DslParser.new(filename)
  prog = parser.parse(source)
  compiler = Citrine::BytecodeCompiler.new(filename)
  cbc = compiler.compile(prog)
  elf = Citrine::ElfBuilder.build_default_runner_elf(cbc)
  {compiler, cbc, elf}
end

describe "Citrine::Color Palette, Namespace Parity & Starter Templates" do
  it "compiles ALL_CAPS, SCREAMING_SNAKE_CASE, and PascalCase Citrine::Color & Color palette constants with exact RGBA packing" do
    source = <<-CRYSTAL
      require "citrine"

      c_white     = Citrine::Color::WHITE
      c_ray1      = Citrine::Color::RAYWHITE
      c_ray2      = Citrine::Color::RAY_WHITE
      c_ray3      = Color::RayWhite
      c_gold      = Citrine::Color::GOLD
      c_citrine   = Citrine::Color::CITRINE
      c_sky1      = Citrine::Color::SKY_BLUE
      c_sky2      = Citrine::Color::SKYBLUE
      c_sky3      = Color::SkyBlue
      c_lgray1    = Citrine::Color::LIGHT_GRAY
      c_lgray2    = Citrine::Color::LIGHTGRAY
      c_lgrey     = Citrine::Color::LIGHT_GREY
      c_crimson   = Citrine::Color::CRIMSON
      c_emerald   = Citrine::Color::EMERALD
      c_indigo    = Citrine::Color::INDIGO
      c_coral     = Citrine::Color::CORAL
      c_teal      = Citrine::Color::TEAL
      c_blank     = Citrine::Color::BLANK
      c_trans     = Citrine::Color::TRANSPARENT
      c_hex       = Citrine::Color.hex(0x123456, 200)
      c_faded     = c_gold.fade(0.5_f32)
      c_alpha     = c_white.with_alpha(128)

      Citrine.clear_background(c_white)
      Citrine.draw_circle(100, 100, 16, c_faded)
      Citrine.draw_circle(140, 100, 16, c_alpha)
      Citrine.draw_circle(180, 100, 16, c_hex)
    CRYSTAL

    compiler, cbc, elf = compile_ps2_elf_bytes(source, "palette_spec.cr")
    cbc.size.should be > 32
    elf[0, 4].should eq(Bytes[0x7F, 0x45, 0x4C, 0x46])

    packed_colors = compiler.constants.select { |c| c.type == Citrine::ConstType::Color }.map(&.uint_val)
    packed_colors.should contain(0xFFFFFFFF_u32) # WHITE (255, 255, 255, 255)
    packed_colors.should contain(0xFFF5F5F5_u32) # RAYWHITE (245, 245, 245, 255)
    packed_colors.should contain(0xFF00CBFF_u32) # GOLD (255, 203, 0, 255 -> 0xAABBGGRR)
    packed_colors.should contain(0xFF0AD0E4_u32) # CITRINE (228, 208, 10, 255)
    packed_colors.should contain(0xFFFFBF66_u32) # SKY_BLUE (102, 191, 255, 255)
    packed_colors.should contain(0xFFC8C8C8_u32) # LIGHT_GRAY (200, 200, 200, 255)
    packed_colors.should contain(0xFF3C14DC_u32) # CRIMSON (220, 20, 60, 255)
    packed_colors.should contain(0xFF78C850_u32) # EMERALD (80, 200, 120, 255)
    packed_colors.should contain(0x00000000_u32) # BLANK / TRANSPARENT
    packed_colors.should contain(0xC8563412_u32) # Color.hex(0x123456, 200) -> R=0x12, G=0x34, B=0x56, A=200 (0xC8)
  end

  it "compiles the user's starter template cleanly to CBC2 and PS2 ELF" do
    source = <<-CRYSTAL
      # My Game
      # DualShock 2 / Keyboard starter template running at 60 FPS on PlayStation 2.
      require "citrine"

      Citrine.init_window(640, 448, "My Game")
      Citrine.set_target_fps(60)

      frame = 0
      while Citrine.window_open?
        frame += 1
        Citrine.begin_drawing
        Citrine.clear_background(Citrine::Color.new(18_u8, 20_u8, 30_u8, 255_u8))
        Citrine.draw_text("My Game // PlayStation 2", 40, 48, 20, Citrine::Color.new(0_u8, 0_u8, 0_u8, 255_u8))
        Citrine.draw_circle(320 + (Math.cos(frame * 0.05) * 140).to_i, 240, 24, Citrine::Color.new(180_u8, 120_u8, 130_u8, 255_u8))
        Citrine.end_drawing
      end

      Citrine.close_window
    CRYSTAL

    _, cbc, elf = compile_ps2_elf_bytes(source, "user_template.cr")
    cbc.size.should be > 64
    elf.size.should be > 4096
  end

  it "compiles the Web Studio New Blank Project template cleanly to CBC2 and PS2 ELF" do
    source = <<-CRYSTAL
      # My PlayStation 2 Game
      # DualShock 2 / Keyboard starter template running at 60 FPS on PlayStation 2.
      require "citrine"

      Citrine.init_window(640, 448, "My PlayStation 2 Game")
      Citrine.set_target_fps(60)

      px = 320
      py = 240
      frame = 0

      while Citrine.window_open?
        frame += 1
        px -= 4 if Citrine.button_down?(0, Citrine::Button::LEFT)
        px += 4 if Citrine.button_down?(0, Citrine::Button::RIGHT)
        py -= 4 if Citrine.button_down?(0, Citrine::Button::UP)
        py += 4 if Citrine.button_down?(0, Citrine::Button::DOWN)
        px = px.clamp(24, 616)
        py = py.clamp(24, 424)

        Citrine.begin_drawing
        Citrine.clear_background(Citrine::Color.new(18_u8, 20_u8, 30_u8, 255_u8))
        Citrine.draw_text("My PlayStation 2 Game // PlayStation 2", 40, 40, 20, Citrine::Color::WHITE)
        Citrine.draw_text("D-Pad: Move  |  60 FPS GS Hardware Rasterizer", 40, 68, 12, Citrine::Color::LIGHT_GRAY)
        Citrine.draw_circle(px + (Math.cos(frame * 0.05) * 48).to_i, py, 24, Citrine::Color::GOLD)
        Citrine.end_drawing
      end

      Citrine.close_window
    CRYSTAL

    _, cbc, elf = compile_ps2_elf_bytes(source, "web_blank_template.cr")
    cbc.size.should be > 64
    elf.size.should be > 4096
  end

  it "compiles the CLI `citrine new` starter template cleanly to CBC2 and PS2 ELF" do
    tmp_root = File.join(Dir.tempdir, "citrine_new_spec_#{Random::Secure.hex(6)}")
    proj_dir = File.join(tmp_root, "demo_game")
    Dir.mkdir_p(tmp_root)
    begin
      Dir.cd(tmp_root) do
        Citrine::CLI::NewCommand.run(["demo_game"])
      end
      main_path = File.join(proj_dir, "src", "main.cr")
      File.exists?(main_path).should be_true
      _, cbc, elf = compile_ps2_elf_bytes(File.read(main_path), main_path)
      cbc.size.should be > 64
      elf.size.should be > 4096
    ensure
      FileUtils.rm_rf(tmp_root)
    end
  end

  it "compiles every Web Studio Assets Workbench snippet and Raylib helper with just `require \"citrine\"`" do
    source = <<-CRYSTAL
      require "citrine"

      Citrine.init_window(Citrine.get_screen_width, Citrine.get_screen_height, "Asset Snippets")
      Citrine.set_target_fps(60)

      tex = Citrine::Texture.load("hero.cbt")
      model = Citrine::Model.load("windmill.cbm")
      font = Citrine::Font.load("ui.cbf", true)
      sfx = Citrine::Sound.load("coin.vag")
      music = Citrine::Music.load("theme.cas")
      video = Citrine::Video.load("intro.cvf")

      Citrine.play_sound(sfx)
      Citrine.play_music_stream(music)
      video.play

      v_pos = Citrine::Vector2.new(64, 64) + Citrine::Vector2.one * 8.0_f32
      rec = Citrine::Rectangle.new(v_pos.x, v_pos.y, 48.0_f32, 32.0_f32)
      cam = Citrine::Camera3D.new(
        Citrine::Vector3.new(0.0_f32, 3.0_f32, 6.0_f32),
        Citrine::Vector3.zero
      )

      until Citrine.window_should_close?
        dt = Citrine.get_frame_time
        Citrine.update_music_stream(music)
        video.update(dt)

        Citrine.begin_drawing
        Citrine.clear_background(Citrine::Color::MIDNIGHT_BLUE)
        Citrine.begin_mode_3d(cam)
        Citrine.draw_model(model, Citrine::Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Citrine::Color::WHITE)
        Citrine.end_mode_3d

        Citrine.draw_texture(tex, 64, 64, Citrine::Color::WHITE)
        Citrine.draw_rectangle_rec(rec, Citrine::Color::CORAL)
        Citrine.draw_circle_lines(320, 224, 40, Citrine::Color::AQUAMARINE)
        Citrine.draw_text_ex(font, "Hello PlayStation 2!", 32, 32, font.size, 0, Citrine::Color::RAYWHITE)
        Citrine.draw_fps(16, 16)
        video.draw(420, 280, 160, 96)
        Citrine.end_drawing
        break
      end

      Citrine.stop_sound(sfx)
      Citrine.unload_sound(sfx)
      Citrine.stop_music_stream(music)
      Citrine.unload_texture(tex)
      Citrine.close_window
    CRYSTAL

    _, cbc, elf = compile_ps2_elf_bytes(source, "workbench_snippets.cr")
    cbc.size.should be > 128
    elf.size.should be > 8192
  end
end
