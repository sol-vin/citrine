# Direct UCAB GIF DMA Hardware Additive Particle Renderer & Telemetry HUD

require "citrine"
require "citrine/draw3d"
require "citrine/hardware/vu0"
require "../config"
require "../sim/nova_world"

module ParticleNova
  class NovaRenderer
    BG_COLOR   = Color.new(6_u8, 8_u8, 16_u8, 255_u8)
    HEADER_BG  = Color.new(16_u8, 20_u8, 36_u8, 255_u8)
    HUD_BG     = Color.new(12_u8, 16_u8, 28_u8, 255_u8)
    HUD_BORDER = Color.new(72_u8, 92_u8, 136_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(11.0_f32, 5.2_f32, 11.0_f32),
        target: Vector3.new(0.0_f32, 2.4_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )
    end

    def draw(world : NovaWorld)
      cam_r = 12.6_f32
      @cam.position.x = Math.sin(world.cam_angle) * cam_r
      @cam.position.y = world.cam_height
      @cam.position.z = Math.cos(world.cam_angle) * cam_r

      Citrine.clear_background(BG_COLOR)

      Citrine.begin_mode_3d(@cam)
      # Reference 3D floor grid beneath the glowing particle storm
      Citrine.draw_grid(12, 1.4_f32)

      # Flush all active 3D particles directly via UCAB GIF DMA with hardware additive blending!
      drawn = Citrine::Hardware::VU0.flush_particles_3d(world.part_desc, 34.0_f32, world.mode)
      world.set_drawn(drawn)

      Citrine.set_blend_mode(0)
      Citrine.end_mode_3d

      draw_hud(world)
    end

    private def draw_hud(world : NovaWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      Citrine.draw_text("CITRINE PS2 // VU0 3D PARTICLE NOVA (GS DMA)", 14, 7, 11, Color::White)

      # Top-right wall-clock & EE load card
      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      # Bottom-left particle telemetry card
      Citrine.draw_rectangle(10, 368, 256, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 252, 66, HUD_BG)
      m_lbl = if world.mode == 0
                "VOLCANIC FOUNTAIN"
              elsif world.mode == 1
                "TWIN ATTRACTORS"
              elsif world.mode == 2
                "CYBER VORTEX"
              else
                "SUPERNOVA SHOCK"
              end
      Citrine.draw_text("REGIME #{m_lbl}", 18, 376, 10, LBL_GOLD)
      Citrine.draw_text("PARTS #{world.active_count}  DRAWN #{world.last_drawn}", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end
  end
end
