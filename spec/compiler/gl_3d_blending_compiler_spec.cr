require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"

describe "3D Citrine::GL & PS2 GS Hardware Blending Compiler & ELF Pipeline" do
  it "lowers all 8 3D GL topologies, 4x4 matrix stack ops, STQ texture coords, and GS ALPHA_1 / ZMSK / COLCLAMP state controls" do
    src = <<-CRYSTAL
      require "citrine"
      require "citrine/draw3d"
      require "citrine/gl"

      cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 3.0_f32, 6.0_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )

      buf = Pointer(UInt32).malloc(16, 0x80FFFFFF_u32)
      tex = Citrine.upload_texture_raw(4, 4, 0, buf, Pointer(UInt32).null, 0)
      buf.free

      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(cam)
      GL.load_identity
      GL.shade_model(true)
      GL.color_clamp(false)
      GL.depth_test(true, 2)
      GL.depth_mask(false)
      GL.cull_face(GL::CULL_FRONT)
      GL.cull_face(GL::CULL_BACK)
      GL.cull_face(GL::CULL_NONE)
      GL.point_size(4)

      GL.blend_mode(BlendMode::Opaque)
      GL.blend_mode(BlendMode::Alpha)
      GL.blend_mode(BlendMode::Additive)
      GL.blend_mode(BlendMode::Subtractive)
      GL.blend_mode(BlendMode::FixedMix, 0x48)
      GL.blend_mode(BlendMode::DestAlpha)
      GL.blend_mode(BlendMode::PureAdd, 0x60)
      GL.blend_mode(BlendMode::Difference)
      GL.blend_func_gs(GL::GS_SRC_COLOR, GL::GS_DST_COLOR, GL::GS_FIX, GL::GS_DST_COLOR, 0x50)
      GL.fog(true, Color::White, 3.0_f32, 30.0_f32)
      GL.height_fog(true, Color.new(255_u8, 249_u8, 228_u8, 255_u8), 5.5_f32, 12.3_f32)
      GL.height_fog(true, Color::Black, -2.0_f32, -10.0_f32)
      GL.fog_enabled(false)
      GL.fog_enabled(true)
      GL.height_fog(false)

      GL.matrix do
        GL.translate(0.5_f32, -0.25_f32, 1.0_f32)
        GL.rotate(35.0_f32, 0.0_f32, 1.0_f32, 0.25_f32)
        GL.scale(1.0_f32, -1.0_f32, 1.0_f32)

        GL.points do
          GL.color(255, 128, 64, 220)
          GL.vertex(0.0_f32, 1.0_f32, 0.0_f32)
        end

        GL.lines do
          GL.color3f(1.0_f32, 0.2_f32, 0.4_f32)
          GL.vertex(-1.0_f32, 0.0_f32, 0.0_f32)
          GL.vertex(1.0_f32, 0.0_f32, 0.0_f32)
        end

        GL.line_strip do
          GL.color4f(0.2_f32, 0.8_f32, 1.0_f32, 0.75_f32)
          GL.vertex(-1.0_f32, 0.0_f32, -1.0_f32)
          GL.vertex(0.0_f32, 1.0_f32, 0.0_f32)
          GL.vertex(1.0_f32, 0.0_f32, 1.0_f32)
        end

        GL.line_loop do
          GL.color(Color::Cyan)
          GL.vertex(-1.0_f32, 0.0_f32, -1.0_f32)
          GL.vertex(1.0_f32, 0.0_f32, -1.0_f32)
          GL.vertex(1.0_f32, 0.0_f32, 1.0_f32)
        end

        GL.triangles do
          GL.color(255, 0, 128, 180)
          GL.vertex(0.0_f32, 1.0_f32, 0.0_f32)
          GL.vertex(-1.0_f32, -1.0_f32, 0.0_f32)
          GL.vertex(1.0_f32, -1.0_f32, 0.0_f32)
        end

        GL.triangle_strip do
          GL.vertex(-1.0_f32, 1.0_f32, 0.0_f32)
          GL.vertex(-1.0_f32, -1.0_f32, 0.0_f32)
          GL.vertex(1.0_f32, 1.0_f32, 0.0_f32)
          GL.vertex(1.0_f32, -1.0_f32, 0.0_f32)
        end

        GL.triangle_fan do
          GL.vertex(0.0_f32, 0.0_f32, 0.0_f32)
          GL.vertex(1.0_f32, 0.0_f32, 0.0_f32)
          GL.vertex(0.5_f32, 0.86_f32, 0.0_f32)
          GL.vertex(-0.5_f32, 0.86_f32, 0.0_f32)
        end

        GL.bind_texture(tex)
        GL.quads do
          GL.color(255, 255, 255, 196)
          GL.tex_coord(0.0_f32, 0.0_f32); GL.vertex(-1.0_f32, 0.0_f32, -1.0_f32)
          GL.tex_coord(1.0_f32, 0.0_f32); GL.vertex(1.0_f32, 0.0_f32, -1.0_f32)
          GL.tex_coord(1.0_f32, 1.0_f32); GL.vertex(1.0_f32, 0.0_f32, 1.0_f32)
          GL.tex_coord(0.0_f32, 1.0_f32); GL.vertex(-1.0_f32, 0.0_f32, 1.0_f32)
        end
        GL.unbind_texture
      end

      GL.color_clamp(true)
      GL.depth_mask(true)
      Citrine.end_mode_3d
      Citrine.end_drawing
      Citrine.unload_texture(tex)
    CRYSTAL

    prog = Citrine::DslParser.new("gl_3d_test.cr").parse(src)
    bc = Citrine::BytecodeCompiler.new("gl_3d_test.cr")
    cbc = bc.compile(prog)
    bc.diagnostics.should be_empty
    cbc.size.should be > 256

    elf = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)
    elf.size.should be > 32768
    labels = Citrine::ElfBuilder.last_host_labels
    labels.has_key?("Citrine_GLStateControl").should be_true
    labels.has_key?("Citrine_GLRotate").should be_true
    labels.has_key?("Citrine_GLTexCoord").should be_true
  end
end
