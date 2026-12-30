# Hardware 32-bit Z-Buffered Gouraud Renderer & Screensaver HUD for 3D Pipes

require "citrine"
require "citrine/draw3d"
require "../config"
require "../sim/pipes_world"

module Pipes3DSim
  class PipesRenderer
    BG_COLOR   = Color.new(4_u8, 6_u8, 12_u8, 255_u8)
    HEADER_BG  = Color.new(14_u8, 20_u8, 36_u8, 255_u8)
    HUD_BG     = Color.new(10_u8, 14_u8, 26_u8, 255_u8)
    HUD_BORDER = Color.new(64_u8, 88_u8, 128_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(13.5_f32, 4.2_f32, 13.5_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )
    end

    def draw(world : PipesWorld)
      cam_r = 13.8_f32
      @cam.position.x = Math.sin(world.cam_angle) * cam_r
      @cam.position.y = world.cam_height + Math.sin(world.cam_angle * 0.6_f32) * 2.2_f32
      @cam.position.z = Math.cos(world.cam_angle) * cam_r

      Citrine.clear_background(BG_COLOR)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)
      if world.tri_count > 0
        Citrine.draw_batch_3d(world.batch_desc)
      end
      Citrine.end_mode_3d

      draw_hud(world) if world.show_hud
    end

    private def draw_hud(world : PipesWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      Citrine.draw_text("CITRINE PS2 // CLASSIC 3D PIPES (PSMZ32 ZBUF)", 14, 7, 11, Color::White)

      # Top-right wall-clock & EE load card
      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      # Bottom-left screensaver telemetry card
      Citrine.draw_rectangle(10, 368, 256, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 252, 66, HUD_BG)
      st_lbl = world.style_mode == 0 ? "METALLIC" : (world.style_mode == 1 ? "WIREFRAME" : "CHROME")
      Citrine.draw_text("TRIS #{world.tri_count}  VERTS #{world.vert_count}  #{st_lbl}", 18, 376, 10, Color::White)
      Citrine.draw_text("SEGS #{world.total_segments} JNTS #{world.total_joints} RST #{world.total_resets}", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end
  end
end
