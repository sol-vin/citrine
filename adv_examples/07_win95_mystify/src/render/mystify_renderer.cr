# GS Hardware Additive Phosphor Wireframe & 3D Depth-Ribbon Renderer for "Mystify Your Mind"

require "citrine"
require "citrine/draw3d"
require "../config"
require "../sim/mystify_world"

module MystifySim
  class MystifyRenderer
    BG_COLOR   = Color.new(3_u8, 4_u8, 10_u8, 255_u8)
    HEADER_BG  = Color.new(12_u8, 16_u8, 30_u8, 255_u8)
    HUD_BG     = Color.new(8_u8, 12_u8, 22_u8, 224_u8)
    HUD_BORDER = Color.new(86_u8, 72_u8, 152_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 18.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 46.0_f32,
        projection: 0
      )
    end

    def draw(world : MystifyWorld)
      Citrine.clear_background(BG_COLOR)

      if world.mode_3d
        draw_3d_ribbons(world)
      else
        draw_2d_mystify(world)
      end

      draw_hud(world) if world.show_hud
    end

    private def draw_2d_mystify(world : MystifyWorld)
      depth = world.trail_depth
      vc = world.vert_count
      polys = world.active_polys

      # GS hardware additive glow so crossing phosphor polygon trails bloom warmly!
      Citrine.set_blend_mode(2)

      # Draw oldest tail first up to blazing newest head (`age = 0`)
      age = depth - 1
      while age >= 0
        fade = 1.0_f32 - (age.to_f32 / Config::TRAIL_DEPTH.to_f32)
        glow = fade * fade
        sat = age == 0 ? 0.42_f32 : 0.90_f32
        val = 0.14_f32 + glow * 0.86_f32
        alpha = (38.0_f32 + glow * 217.0_f32).to_i32

        p = 0
        while p < polys
          col = MystifyWorld.hsv_color(world.trail_hue(p, age), sat, val, alpha)
          v = 0
          while v < vc
            vn = (v + 1) % vc
            x0 = world.trail_x(p, age, v).to_i32
            y0 = world.trail_y(p, age, v).to_i32
            x1 = world.trail_x(p, age, vn).to_i32
            y1 = world.trail_y(p, age, vn).to_i32
            Citrine.draw_line(x0, y0, x1, y1, col)
            # Crisp double-bright leading edge on newest frame (`age == 0`)
            if age == 0
              Citrine.draw_line(x0 + 1, y0, x1 + 1, y1, col)
            end
            v += 1
          end
          p += 1
        end
        age -= 1
      end

      Citrine.set_blend_mode(0)
    end

    private def draw_3d_ribbons(world : MystifyWorld)
      t = world.frame_count.to_f32 * 0.018_f32
      @cam.position.x = Math.sin(t) * 1.45_f32
      @cam.position.y = Math.cos(t * 0.78_f32) * 0.95_f32
      @cam.position.z = 0.0_f32
      @cam.up.x = Math.sin(t * 0.5_f32) * 0.18_f32
      @cam.up.y = 1.0_f32

      Citrine.clear_depth_buffer
      Citrine.begin_mode_3d(@cam)
      Citrine.set_blend_mode(2)
      if world.rib_tri_count > 0
        Citrine.draw_batch_3d(world.rib_desc)
      end
      Citrine.set_blend_mode(0)
      Citrine.end_mode_3d
    end

    private def draw_hud(world : MystifyWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      m_tag = world.mode_3d ? "3D NEON RIBBON TUNNEL" : "CLASSIC 2D PHOSPHOR LOOPS"
      Citrine.draw_text("CITRINE PS2 // WIN95 MYSTIFY YOUR MIND (#{m_tag})", 14, 7, 11, Color::White)

      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      Citrine.draw_rectangle(10, 368, 274, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 270, 66, HUD_BG)
      Citrine.draw_text("POLYS #{world.active_polys}  VERTS #{world.vert_count}  TRAIL #{world.trail_depth}", 18, 376, 10, LBL_GOLD)
      Citrine.draw_text("BOUNCES #{world.bounces_total}  [TRI] 2D/3D  [O] VERTS", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end
  end
end
