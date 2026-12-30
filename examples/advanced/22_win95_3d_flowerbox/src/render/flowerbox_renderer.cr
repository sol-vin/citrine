# Hardware Z-Buffered Gouraud Specular 3D Renderer for Classic Windows 95 "3D FlowerBox"

require "citrine"
require "citrine/draw3d"
require "../config"
require "../sim/flowerbox_world"

module FlowerBoxSim
  class FlowerBoxRenderer
    BG_COLOR   = Color.new(5_u8, 6_u8, 12_u8, 255_u8)
    HEADER_BG  = Color.new(14_u8, 18_u8, 32_u8, 255_u8)
    HUD_BG     = Color.new(10_u8, 14_u8, 24_u8, 224_u8)
    HUD_BORDER = Color.new(72_u8, 102_u8, 156_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 0.0_f32, -5.8_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 44.0_f32,
        projection: 0
      )
    end

    def draw(world : FlowerBoxWorld)
      # Classic Win95 FlowerBox gently bobs & drifts across the viewport!
      t = world.frame_count.to_f32 * 0.015_f32
      @cam.position.x = Math.sin(t * 0.8_f32) * 0.85_f32
      @cam.position.y = Math.cos(t * 0.63_f32) * 0.55_f32
      @cam.position.z = -5.85_f32 + Math.sin(t * 0.45_f32) * 0.45_f32

      Citrine.clear_background(BG_COLOR)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)
      Citrine.draw_batch_3d(world.mesh_desc)
      Citrine.end_mode_3d

      draw_hud(world) if world.show_hud
    end

    private def draw_hud(world : FlowerBoxWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      Citrine.draw_text("CITRINE PS2 // CLASSIC WIN95 OPENGL 3D FLOWERBOX (PSMZ32 GOURAUD)", 14, 7, 11, Color::White)

      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      Citrine.draw_rectangle(10, 368, 284, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 280, 66, HUD_BG)
      sh_lbl = if world.shape_mode == 0
                 "CLASSIC FLOWERBOX"
               elsif world.shape_mode == 1
                 "OCTA-SPIKE URCHIN"
               elsif world.shape_mode == 2
                 "TWISTED LOTUS"
               else
                 "DIAMOND PETALS"
               end
      pal_lbl = world.palette_mode == 0 ? "RGBCMY" : (world.palette_mode == 1 ? "CHROME" : "CITRINE")
      Citrine.draw_text("#{sh_lbl}  [#{pal_lbl}]", 18, 376, 10, LBL_GOLD)
      Citrine.draw_text("VERTS #{Config::TOTAL_VERTS}  TRIS #{Config::TOTAL_TRIS}  [SQ] WIRE", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end
  end
end
