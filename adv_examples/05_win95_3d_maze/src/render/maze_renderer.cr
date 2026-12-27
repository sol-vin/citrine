# Hardware Perspective-Correct STQ Z-Buffered 3D Maze Renderer & Mini-Map HUD

require "citrine"
require "citrine/draw3d"
require "../config"
require "../sim/maze_textures"
require "../sim/maze_world"

module Maze3DSim
  class MazeRenderer
    BG_COLOR   = Color.new(12_u8, 12_u8, 18_u8, 255_u8)
    HEADER_BG  = Color.new(16_u8, 22_u8, 38_u8, 255_u8)
    HUD_BG     = Color.new(10_u8, 14_u8, 26_u8, 230_u8)
    HUD_BORDER = Color.new(68_u8, 94_u8, 138_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)
    MAP_WALL   = Color.new(212_u8, 92_u8, 76_u8, 255_u8)
    MAP_TRAIL  = Color.new(42_u8, 118_u8, 86_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(1.2_f32, Config::EYE_HEIGHT, 1.2_f32),
        target: Vector3.new(2.2_f32, Config::EYE_HEIGHT, 1.2_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )
    end

    def draw(world : MazeWorld, textures : MazeTextures)
      fx = Math.sin(world.cam_yaw)
      fz = -Math.cos(world.cam_yaw)
      rx = Math.cos(world.cam_yaw)
      rz = Math.sin(world.cam_yaw)

      # Smoothly rotate Camera3D#up around view forward axis by `cam_roll` (0 -> pi flips maze upside down!)
      sr = Math.sin(world.cam_roll)
      cr = Math.cos(world.cam_roll)
      @cam.position.x = world.cam_x
      @cam.position.y = world.cam_y
      @cam.position.z = world.cam_z
      @cam.target.x = world.cam_x + fx * 2.0_f32
      @cam.target.y = world.cam_y
      @cam.target.z = world.cam_z + fz * 2.0_f32
      @cam.up.x = rx * sr
      @cam.up.y = cr
      @cam.up.z = rz * sr

      Citrine.clear_background(BG_COLOR)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)

      # 1. Perspective-correct STQ wood floor & mineral ceiling
      Citrine.draw_tex_batch_3d(textures.tex_wood, world.floor_desc)
      Citrine.draw_tex_batch_3d(textures.tex_ceiling, world.ceil_desc)

      # 2. Perspective-correct STQ red-brick walls & framed fractal panels
      Citrine.draw_tex_batch_3d(textures.tex_brick, world.wall_desc)
      if world.panel_tri_count > 0
        Citrine.draw_tex_batch_3d(textures.tex_panel, world.panel_desc)
      end

      # 3. Floating spinning Gouraud OpenGL polyhedra (trigger 180-deg roll flips!)
      Citrine.draw_batch_3d(world.poly_desc)

      # 4. Alpha-cutout 3D depth-tested billboards: Start Sign, Yellow Smiley Exit, & Scurrying Maze Rat!
      world.prepare_billboard(
        world.cell_world_x(world.start_gx), 0.95_f32, world.cell_world_z(world.start_gz),
        0.52_f32, 0.52_f32
      )
      Citrine.draw_tex_batch_3d(textures.tex_start, world.bb_desc)

      bob = Math.sin(world.frame_count.to_f32 * 0.08_f32) * 0.08_f32
      world.prepare_billboard(
        world.cell_world_x(world.goal_gx), 0.98_f32 + bob, world.cell_world_z(world.goal_gz),
        0.58_f32, 0.58_f32
      )
      Citrine.draw_tex_batch_3d(textures.tex_smiley, world.bb_desc)

      world.prepare_billboard(world.rat_x, 0.34_f32, world.rat_z, 0.42_f32, 0.34_f32)
      Citrine.draw_tex_batch_3d(textures.tex_rat, world.bb_desc)

      Citrine.end_mode_3d

      draw_minimap(world) if world.show_minimap && world.show_hud
      draw_hud(world) if world.show_hud
    end

    private def draw_minimap(world : MazeWorld)
      cell_px = 9
      mw = Config::MAZE_W * cell_px
      mh = Config::MAZE_H * cell_px
      ox = 514
      oy = 324

      Citrine.draw_rectangle(ox - 6, oy - 6, mw + 12, mh + 12, HUD_BORDER)
      Citrine.draw_rectangle(ox - 4, oy - 4, mw + 8, mh + 8, HUD_BG)

      gz = 0
      while gz < Config::MAZE_H
        py = oy + gz * cell_px
        gx = 0
        while gx < Config::MAZE_W
          px = ox + gx * cell_px
          idx = gz * Config::MAZE_W + gx
          if world.visited_trail[idx] != 0
            Citrine.draw_rectangle(px + 1, py + 1, cell_px - 1, cell_px - 1, MAP_TRAIL)
          end
          m = world.cells[idx]
          Citrine.draw_line(px, py, px + cell_px, py, MAP_WALL) if (m & MazeWorld::WALL_N) != 0
          Citrine.draw_line(px + cell_px, py, px + cell_px, py + cell_px, MAP_WALL) if (m & MazeWorld::WALL_E) != 0
          Citrine.draw_line(px, py + cell_px, px + cell_px, py + cell_px, MAP_WALL) if (m & MazeWorld::WALL_S) != 0
          Citrine.draw_line(px, py, px, py + cell_px, MAP_WALL) if (m & MazeWorld::WALL_W) != 0
          gx += 1
        end
        gz += 1
      end

      # Smiley goal dot (gold) & active camera marker (cyan)
      Citrine.draw_rectangle(ox + world.goal_gx * cell_px + 2, oy + world.goal_gz * cell_px + 2, 5, 5, LBL_GOLD)
      Citrine.draw_rectangle(ox + world.cur_gx * cell_px + 2, oy + world.cur_gz * cell_px + 2, 5, 5, Color::Cyan)
    end

    private def draw_hud(world : MazeWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      flip_tag = world.upside_down ? " [INVERTED 180]" : ""
      Citrine.draw_text("CITRINE PS2 // CLASSIC 3D MAZE (STQ + PSMZ32)#{flip_tag}", 14, 7, 11, Color::White)

      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      Citrine.draw_rectangle(10, 368, 272, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 268, 66, HUD_BG)
      Citrine.draw_text("SOLVED #{world.mazes_solved}  STEPS #{world.steps_walked}  FLIPS #{world.flips_triggered}", 18, 376, 10, Color::White)
      Citrine.draw_text("WALL TRIS #{world.wall_tri_count}  FLOOR #{world.floor_tri_count * 2}", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end
  end
end
