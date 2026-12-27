# Hardware Z-Buffered STQ & Additive GS Renderer for PS2 3D Starfield Odyssey

require "citrine"
require "citrine/draw3d"
require "../config"
require "../sim/starfield_textures"
require "../sim/starfield_world"

module StarfieldSim
  class StarfieldRenderer
    BG_COLOR   = Color.new(4_u8, 5_u8, 12_u8, 255_u8)
    HEADER_BG  = Color.new(12_u8, 16_u8, 30_u8, 255_u8)
    HUD_BG     = Color.new(8_u8, 12_u8, 24_u8, 224_u8)
    HUD_BORDER = Color.new(64_u8, 108_u8, 168_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 35.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 48.0_f32,
        projection: 0
      )
    end

    def draw(world : StarfieldWorld, textures : StarfieldTextures)
      @cam.position.x = world.cam_x
      @cam.position.y = world.cam_y
      @cam.position.z = world.cam_z
      @cam.target.x = world.cam_tx
      @cam.target.y = world.cam_ty
      @cam.target.z = 36.0_f32
      @cam.up.x = Math.sin(world.cam_roll)
      @cam.up.y = Math.cos(world.cam_roll)
      @cam.up.z = 0.0_f32
      @cam.fovy = world.cam_fov

      Citrine.clear_background(BG_COLOR)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)

      # 1. Opaque Z-writing 3D celestial bodies FIRST so PSMZ32 depth buffer occludes background stars & nebulae!
      Citrine.set_blend_mode(0)
      s = 0
      while s < Config::MAX_PLANETS
        if world.planet_active?(s)
          world.build_planet_mesh(s)
          Citrine.draw_tex_batch_3d(textures.planet_tex(world.planet_kind(s)), world.pl_desc)
        end
        s += 1
      end

      if world.active_moon_tris > 0
        Citrine.draw_batch_3d(world.moon_desc)
      end
      Citrine.draw_batch_3d(world.ast_desc)

      # 2. Translucent alpha-blended Saturnian 3D Ring Systems (depth-tested against planets & moons!)
      Citrine.set_blend_mode(1)
      s = 0
      while s < Config::MAX_PLANETS
        if world.planet_active?(s) && world.planet_has_ring?(s)
          world.build_ring_mesh(s)
          Citrine.draw_tex_batch_3d(textures.tex_rings, world.ring_desc)
        end
        s += 1
      end

      # 3. Additive GS glow pass: Volumetric 3D Nebulae, 1,024 Warp-Streak Stars, & Blazing Comet Ion Tails!
      Citrine.set_blend_mode(2)
      Citrine.draw_tex_batch_3d(textures.tex_nebula, world.neb_desc)
      Citrine.draw_batch_3d(world.star_desc)
      Citrine.draw_tex_batch_3d(textures.tex_nebula, world.tail_desc)

      Citrine.set_blend_mode(0)
      Citrine.end_mode_3d

      draw_hud(world) if world.show_hud
    end

    private def draw_hud(world : StarfieldWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      Citrine.draw_text("CITRINE PS2 // 3D STARFIELD ODYSSEY (STQ PLANETS + RINGS + WARP)", 14, 7, 11, Color::White)

      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      Citrine.draw_rectangle(10, 368, 286, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 282, 66, HUD_BG)
      ph_lbl = if world.phase == 0
                 "DEEP SPACE CRUISE"
               elsif world.phase == 1
                 "ASTEROID BELT SLALOM"
               elsif world.phase == 2
                 "SATURNIAN RING SKIM"
               else
                 "HYPERWARP OVERDRIVE"
               end
      warp_tenths = (world.warp_speed * 10.0_f32).to_i32
      Citrine.draw_text("#{ph_lbl}  WARP #{warp_tenths // 10}.#{warp_tenths % 10}c", 18, 376, 10, LBL_GOLD)
      Citrine.draw_text("STARS #{Config::NUM_STARS}  AST #{Config::NUM_ASTEROIDS}  FLYBYS #{world.planets_passed}", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end
  end
end
