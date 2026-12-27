# Classic Windows 95 "3D Maze" Procedural Maze Builder, Wall-Follower Solver,
# Roaming Maze Rat, & 180-Degree Upside-Down Polyhedron Camera Roll Flipper!
# Zero runtime heap allocations in main_loop (all mesh & grid buffers pre-allocated in Tier 3).

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"

module Maze3DSim
  class MazeWorld
    # Wall bitmask flags per cell: 1=North(-Z), 2=East(+X), 4=South(+Z), 8=West(-X)
    WALL_N = 1
    WALL_E = 2
    WALL_S = 4
    WALL_W = 8

    # Solver states
    STATE_INTRO = 0
    STATE_WALK  = 1
    STATE_TURN  = 2
    STATE_OUTRO = 3

    # Pre-allocated STQ textured 3D batch descriptors & SoA buffers:
    # 1) Brick corridor walls
    getter wall_vx : Pointer(Float32)
    getter wall_vy : Pointer(Float32)
    getter wall_vz : Pointer(Float32)
    getter wall_vu : Pointer(Float32)
    getter wall_vv : Pointer(Float32)
    getter wall_col : Pointer(UInt32)
    getter wall_idx : Pointer(Int32)
    getter wall_desc : Pointer(UInt32)
    getter wall_vert_count : Int32
    getter wall_tri_count : Int32

    # 2) Framed OpenGL/Citrine picture panels mounted on select corridor walls
    getter panel_vx : Pointer(Float32)
    getter panel_vy : Pointer(Float32)
    getter panel_vz : Pointer(Float32)
    getter panel_vu : Pointer(Float32)
    getter panel_vv : Pointer(Float32)
    getter panel_col : Pointer(UInt32)
    getter panel_idx : Pointer(Int32)
    getter panel_desc : Pointer(UInt32)
    getter panel_vert_count : Int32
    getter panel_tri_count : Int32

    # 3) Wood plank floor & stone ceiling meshes
    getter floor_vx : Pointer(Float32)
    getter floor_vy : Pointer(Float32)
    getter floor_vz : Pointer(Float32)
    getter floor_vu : Pointer(Float32)
    getter floor_vv : Pointer(Float32)
    getter floor_col : Pointer(UInt32)
    getter floor_idx : Pointer(Int32)
    getter floor_desc : Pointer(UInt32)

    getter ceil_vx : Pointer(Float32)
    getter ceil_vy : Pointer(Float32)
    getter ceil_vz : Pointer(Float32)
    getter ceil_vu : Pointer(Float32)
    getter ceil_vv : Pointer(Float32)
    getter ceil_col : Pointer(UInt32)
    getter ceil_idx : Pointer(Int32)
    getter ceil_desc : Pointer(UInt32)
    getter floor_vert_count : Int32
    getter floor_tri_count : Int32

    # 4) Dynamic floating Gouraud polyhedra (2 spinning octahedra that flip camera 180 deg!)
    getter poly_vx : Pointer(Float32)
    getter poly_vy : Pointer(Float32)
    getter poly_vz : Pointer(Float32)
    getter poly_col : Pointer(UInt32)
    getter poly_idx : Pointer(Int32)
    getter poly_desc : Pointer(UInt32)

    # 5) Dynamic single-quad 3D billboard scratch (4 verts, 2 tris) reused for Start, Smiley & Rat!
    getter bb_vx : Pointer(Float32)
    getter bb_vy : Pointer(Float32)
    getter bb_vz : Pointer(Float32)
    getter bb_vu : Pointer(Float32)
    getter bb_vv : Pointer(Float32)
    getter bb_col : Pointer(UInt32)
    getter bb_idx : Pointer(Int32)
    getter bb_desc : Pointer(UInt32)

    # Maze cell data & solver state
    getter cells : Pointer(Int32)
    getter visited_trail : Pointer(Int32)
    getter clock : SimClock
    getter frame_count : Int32
    getter mazes_solved : Int32
    getter steps_walked : Int32
    getter flips_triggered : Int32
    getter show_hud : Bool
    getter show_minimap : Bool
    getter upside_down : Bool
    getter initial_seed : UInt32

    # Interpolated 3D camera pose (world space + roll angle!)
    getter cam_x : Float32
    getter cam_y : Float32
    getter cam_z : Float32
    getter cam_yaw : Float32
    getter cam_roll : Float32
    getter wall_rise : Float32

    # Start, Smiley Goal, Rat, and Polyhedra positions
    getter start_gx : Int32
    getter start_gz : Int32
    getter goal_gx : Int32
    getter goal_gz : Int32
    getter cur_gx : Int32
    getter cur_gz : Int32
    getter cur_dir : Int32 # 0=North(-Z), 1=East(+X), 2=South(+Z), 3=West(-X)
    getter rat_x : Float32
    getter rat_z : Float32

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    @dfs_stack : Pointer(Int32)
    @dfs_vis : Pointer(Int32)
    @cand_dirs : Pointer(Int32)
    @poly_gx : Pointer(Int32)
    @poly_gz : Pointer(Int32)
    @poly_used : Pointer(Int32)

    @rat_gx : Int32
    @rat_gz : Int32
    @rat_next_gx : Int32
    @rat_next_gz : Int32
    @rat_dir : Int32
    @rat_t : Float32

    @state : Int32
    @state_timer : Int32
    @next_gx : Int32
    @next_gz : Int32
    @from_yaw : Float32
    @to_yaw : Float32
    @roll_from : Float32
    @roll_to : Float32
    @roll_timer : Int32
    @poly_spin : Float32
    @left_hand_rule : Bool

    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      @wall_vx = Pointer(Float32).malloc(Config::MAX_WALL_VERTS, 0.0_f32)
      @wall_vy = Pointer(Float32).malloc(Config::MAX_WALL_VERTS, 0.0_f32)
      @wall_vz = Pointer(Float32).malloc(Config::MAX_WALL_VERTS, 0.0_f32)
      @wall_vu = Pointer(Float32).malloc(Config::MAX_WALL_VERTS, 0.0_f32)
      @wall_vv = Pointer(Float32).malloc(Config::MAX_WALL_VERTS, 0.0_f32)
      @wall_col = Pointer(UInt32).malloc(Config::MAX_WALL_VERTS, 0x80808080_u32)
      @wall_idx = Pointer(Int32).malloc(Config::MAX_WALL_TRIS * 3, 0)
      @wall_desc = alloc_tex_desc(@wall_vx, @wall_vy, @wall_vz, @wall_vu, @wall_vv, @wall_col, @wall_idx, 5_u32)

      @panel_vx = Pointer(Float32).malloc(Config::MAX_PANEL_VERTS, 0.0_f32)
      @panel_vy = Pointer(Float32).malloc(Config::MAX_PANEL_VERTS, 0.0_f32)
      @panel_vz = Pointer(Float32).malloc(Config::MAX_PANEL_VERTS, 0.0_f32)
      @panel_vu = Pointer(Float32).malloc(Config::MAX_PANEL_VERTS, 0.0_f32)
      @panel_vv = Pointer(Float32).malloc(Config::MAX_PANEL_VERTS, 0.0_f32)
      @panel_col = Pointer(UInt32).malloc(Config::MAX_PANEL_VERTS, 0x80808080_u32)
      @panel_idx = Pointer(Int32).malloc(Config::MAX_PANEL_TRIS * 3, 0)
      @panel_desc = alloc_tex_desc(@panel_vx, @panel_vy, @panel_vz, @panel_vu, @panel_vv, @panel_col, @panel_idx, 37_u32)

      @floor_vx = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @floor_vy = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @floor_vz = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @floor_vu = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @floor_vv = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @floor_col = Pointer(UInt32).malloc(Config::MAX_FLOOR_VERTS, 0x80808080_u32)
      @floor_idx = Pointer(Int32).malloc(Config::MAX_FLOOR_TRIS * 3, 0)
      @floor_desc = alloc_tex_desc(@floor_vx, @floor_vy, @floor_vz, @floor_vu, @floor_vv, @floor_col, @floor_idx, 4_u32)

      @ceil_vx = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @ceil_vy = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @ceil_vz = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @ceil_vu = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @ceil_vv = Pointer(Float32).malloc(Config::MAX_FLOOR_VERTS, 0.0_f32)
      @ceil_col = Pointer(UInt32).malloc(Config::MAX_FLOOR_VERTS, 0x80808080_u32)
      @ceil_idx = Pointer(Int32).malloc(Config::MAX_FLOOR_TRIS * 3, 0)
      @ceil_desc = alloc_tex_desc(@ceil_vx, @ceil_vy, @ceil_vz, @ceil_vu, @ceil_vv, @ceil_col, @ceil_idx, 4_u32)

      @poly_vx = Pointer(Float32).malloc(Config::POLY_VERTS, 0.0_f32)
      @poly_vy = Pointer(Float32).malloc(Config::POLY_VERTS, 0.0_f32)
      @poly_vz = Pointer(Float32).malloc(Config::POLY_VERTS, 0.0_f32)
      @poly_col = Pointer(UInt32).malloc(Config::POLY_VERTS, 0x80FFFFFF_u32)
      @poly_idx = Pointer(Int32).malloc(Config::POLY_TRIS * 3, 0)
      @poly_desc = Pointer(UInt32).malloc(8, 0_u32)
      @poly_desc[0] = Config::POLY_VERTS.to_u32
      @poly_desc[1] = Config::POLY_TRIS.to_u32
      @poly_desc[2] = (@poly_vx.address & 0xFFFFFFFF_u32).to_u32
      @poly_desc[3] = (@poly_vy.address & 0xFFFFFFFF_u32).to_u32
      @poly_desc[4] = (@poly_vz.address & 0xFFFFFFFF_u32).to_u32
      @poly_desc[5] = (@poly_col.address & 0xFFFFFFFF_u32).to_u32
      @poly_desc[6] = (@poly_idx.address & 0xFFFFFFFF_u32).to_u32
      @poly_desc[7] = 4_u32 # Gouraud two-sided so upside-down rolls render cleanly

      @bb_vx = Pointer(Float32).malloc(4, 0.0_f32)
      @bb_vy = Pointer(Float32).malloc(4, 0.0_f32)
      @bb_vz = Pointer(Float32).malloc(4, 0.0_f32)
      @bb_vu = Pointer(Float32).malloc(4, 0.0_f32)
      @bb_vv = Pointer(Float32).malloc(4, 0.0_f32)
      @bb_col = Pointer(UInt32).malloc(4, 0x80808080_u32)
      @bb_idx = Pointer(Int32).malloc(6, 0)
      @bb_idx[0] = 0; @bb_idx[1] = 1; @bb_idx[2] = 2
      @bb_idx[3] = 0; @bb_idx[4] = 2; @bb_idx[5] = 3
      @bb_vu[0] = 0.0_f32; @bb_vv[0] = 0.0_f32
      @bb_vu[1] = 1.0_f32; @bb_vv[1] = 0.0_f32
      @bb_vu[2] = 1.0_f32; @bb_vv[2] = 1.0_f32
      @bb_vu[3] = 0.0_f32; @bb_vv[3] = 1.0_f32
      # Flags = 4 (Gouraud) | 16 (Alpha-Cutout ATE=1) | 32 (UV Clamp) = 52
      @bb_desc = alloc_tex_desc(@bb_vx, @bb_vy, @bb_vz, @bb_vu, @bb_vv, @bb_col, @bb_idx, 52_u32)
      @bb_desc[0] = 4_u32
      @bb_desc[1] = 2_u32

      @cells = Pointer(Int32).malloc(Config::MAZE_CELLS, 15)
      @visited_trail = Pointer(Int32).malloc(Config::MAZE_CELLS, 0)
      @dfs_stack = Pointer(Int32).malloc(Config::MAZE_CELLS, 0)
      @dfs_vis = Pointer(Int32).malloc(Config::MAZE_CELLS, 0)
      @cand_dirs = Pointer(Int32).malloc(4, 0)
      @poly_gx = Pointer(Int32).malloc(Config::NUM_POLYHEDRA, 0)
      @poly_gz = Pointer(Int32).malloc(Config::NUM_POLYHEDRA, 0)
      @poly_used = Pointer(Int32).malloc(Config::NUM_POLYHEDRA, 0)

      eff_seed = seed == 0_u32 ? (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(1) ^ Citrine.cpu_cycles) : seed
      eff_seed = 0x55AA3D95_u32 if eff_seed == 0_u32
      @initial_seed = eff_seed
      @rng = Citrine::RNG::PRNG.new(eff_seed)

      @wall_vert_count = 0; @wall_tri_count = 0
      @panel_vert_count = 0; @panel_tri_count = 0
      @floor_vert_count = 0; @floor_tri_count = 0

      @clock = SimClock.new
      @frame_count = 0
      @mazes_solved = 0
      @steps_walked = 0
      @flips_triggered = 0
      @show_hud = true
      @show_minimap = true
      @upside_down = false

      @cam_x = 0.0_f32; @cam_y = Config::EYE_HEIGHT; @cam_z = 0.0_f32
      @cam_yaw = 0.0_f32; @cam_roll = 0.0_f32; @wall_rise = 0.0_f32
      @start_gx = 0; @start_gz = 0
      @goal_gx = Config::MAZE_W - 1; @goal_gz = Config::MAZE_H - 1
      @cur_gx = 0; @cur_gz = 0; @cur_dir = 1
      @next_gx = 0; @next_gz = 0
      @from_yaw = 0.0_f32; @to_yaw = 0.0_f32
      @roll_from = 0.0_f32; @roll_to = 0.0_f32; @roll_timer = 0
      @poly_spin = 0.0_f32
      @left_hand_rule = false

      @rat_gx = 5; @rat_gz = 5; @rat_next_gx = 5; @rat_next_gz = 5
      @rat_dir = 0; @rat_t = 1.0_f32
      @rat_x = 0.0_f32; @rat_z = 0.0_f32

      @state = STATE_INTRO
      @state_timer = 0
      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      init_polyhedra_indices
      generate_new_maze(reharvest_hw: false)
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def alloc_tex_desc(
      vx : Pointer(Float32), vy : Pointer(Float32), vz : Pointer(Float32),
      vu : Pointer(Float32), vv : Pointer(Float32), col : Pointer(UInt32),
      idx : Pointer(Int32), flags : UInt32,
    ) : Pointer(UInt32)
      d = Pointer(UInt32).malloc(10, 0_u32)
      d[2] = (vx.address & 0xFFFFFFFF_u32).to_u32
      d[3] = (vy.address & 0xFFFFFFFF_u32).to_u32
      d[4] = (vz.address & 0xFFFFFFFF_u32).to_u32
      d[5] = (vu.address & 0xFFFFFFFF_u32).to_u32
      d[6] = (vv.address & 0xFFFFFFFF_u32).to_u32
      d[7] = (col.address & 0xFFFFFFFF_u32).to_u32
      d[8] = (idx.address & 0xFFFFFFFF_u32).to_u32
      d[9] = flags
      d
    end

    private def init_polyhedra_indices
      # Each octahedron has 6 vertices (0:+Y, 1:-Y, 2:+X, 3:+Z, 4:-X, 5:-Z) and 8 triangles
      p = 0
      while p < Config::NUM_POLYHEDRA
        bv = p * 6
        bi = p * 24
        # Top 4 faces
        @poly_idx[bi + 0] = bv + 0; @poly_idx[bi + 1] = bv + 2; @poly_idx[bi + 2] = bv + 3
        @poly_idx[bi + 3] = bv + 0; @poly_idx[bi + 4] = bv + 3; @poly_idx[bi + 5] = bv + 4
        @poly_idx[bi + 6] = bv + 0; @poly_idx[bi + 7] = bv + 4; @poly_idx[bi + 8] = bv + 5
        @poly_idx[bi + 9] = bv + 0; @poly_idx[bi + 10] = bv + 5; @poly_idx[bi + 11] = bv + 2
        # Bottom 4 faces
        @poly_idx[bi + 12] = bv + 1; @poly_idx[bi + 13] = bv + 3; @poly_idx[bi + 14] = bv + 2
        @poly_idx[bi + 15] = bv + 1; @poly_idx[bi + 16] = bv + 4; @poly_idx[bi + 17] = bv + 3
        @poly_idx[bi + 18] = bv + 1; @poly_idx[bi + 19] = bv + 5; @poly_idx[bi + 20] = bv + 4
        @poly_idx[bi + 21] = bv + 1; @poly_idx[bi + 22] = bv + 2; @poly_idx[bi + 23] = bv + 5
        p += 1
      end
    end

    def cell_world_x(gx : Int32) : Float32
      (gx.to_f32 + 0.5_f32) * Config::CELL_SIZE
    end

    def cell_world_z(gz : Int32) : Float32
      (gz.to_f32 + 0.5_f32) * Config::CELL_SIZE
    end

    private def dir_dx(d : Int32) : Int32
      d == 1 ? 1 : (d == 3 ? -1 : 0)
    end

    private def dir_dz(d : Int32) : Int32
      d == 2 ? 1 : (d == 0 ? -1 : 0)
    end

    private def dir_wall_bit(d : Int32) : Int32
      1 << d
    end

    private def dir_yaw(d : Int32) : Float32
      pi = 3.14159265_f32
      # fwd = (sin(yaw), 0, -cos(yaw)) -> 0=North(-Z):0, 1=East(+X):+pi/2, 2=South(+Z):pi, 3=West(-X):-pi/2
      if d == 0
        0.0_f32
      elsif d == 1
        pi * 0.5_f32
      elsif d == 2
        pi
      else
        -pi * 0.5_f32
      end
    end

    def generate_new_maze(reharvest_hw : Bool = true)
      if reharvest_hw
        @rng.seed(@rng.next_u32 ^ Citrine.cpu_cycles ^ Citrine.rtc_seed(0) ^ (@frame_count.to_u32 &* 0x85EBCA6B_u32))
      end

      w = Config::MAZE_W
      h = Config::MAZE_H
      tot = Config::MAZE_CELLS
      i = 0
      while i < tot
        @cells[i] = 15 # all 4 walls present initially (spanning tree guarantees wall-follower reaches EVERY cell!)
        @dfs_vis[i] = 0
        @visited_trail[i] = 0
        i += 1
      end

      # Iterative Randomized DFS Maze Carve (perfect spanning tree => wall-follower solver is 100% guaranteed to find smiley!)
      @start_gx = (@rng.next_u32 % 3_u32).to_i32
      @start_gz = (@rng.next_u32 % 3_u32).to_i32
      start_idx = @start_gz * w + @start_gx
      @dfs_vis[start_idx] = 1
      @dfs_stack[0] = start_idx
      sp = 1

      while sp > 0
        curr = @dfs_stack[sp - 1]
        cx = curr % w
        cz = curr // w
        ncnt = 0
        d = 0
        while d < 4
          nx = cx + dir_dx(d)
          nz = cz + dir_dz(d)
          if nx >= 0 && nx < w && nz >= 0 && nz < h
            if @dfs_vis[nz * w + nx] == 0
              @cand_dirs[ncnt] = d
              ncnt += 1
            end
          end
          d += 1
        end

        if ncnt > 0
          pick = @cand_dirs[(@rng.next_u32 % ncnt.to_u32).to_i32]
          nx = cx + dir_dx(pick)
          nz = cz + dir_dz(pick)
          nidx = nz * w + nx
          opp = (pick + 2) & 3
          @cells[curr] = @cells[curr] & ~dir_wall_bit(pick)
          @cells[nidx] = @cells[nidx] & ~dir_wall_bit(opp)
          @dfs_vis[nidx] = 1
          @dfs_stack[sp] = nidx
          sp += 1
        else
          sp -= 1
        end
      end

      # Place Smiley Exit Goal in opposite quadrant
      @goal_gx = (w - 1) - (@rng.next_u32 % 3_u32).to_i32
      @goal_gz = (h - 1) - (@rng.next_u32 % 3_u32).to_i32

      # Place 2 Floating Spinning OpenGL Polyhedra on distinct interior cells
      p = 0
      while p < Config::NUM_POLYHEDRA
        px = 2 + (@rng.next_u32 % (w - 4).to_u32).to_i32
        pz = 2 + (@rng.next_u32 % (h - 4).to_u32).to_i32
        if (px == @start_gx && pz == @start_gz) || (px == @goal_gx && pz == @goal_gz)
          px = (px + 1) % (w - 2) + 1
        end
        @poly_gx[p] = px
        @poly_gz[p] = pz
        @poly_used[p] = 0
        p += 1
      end

      # Place Roaming Maze Rat in middle of maze
      @rat_gx = w // 2
      @rat_gz = h // 2
      @rat_next_gx = @rat_gx
      @rat_next_gz = @rat_gz
      @rat_dir = (@rng.next_u32 % 4_u32).to_i32
      @rat_t = 1.0_f32
      @rat_x = cell_world_x(@rat_gx)
      @rat_z = cell_world_z(@rat_gz)

      # Orient camera down an open exit corridor from start cell
      @cur_gx = @start_gx
      @cur_gz = @start_gz
      @next_gx = @cur_gx
      @next_gz = @cur_gz
      @visited_trail[@cur_gz * w + @cur_gx] = 1
      @left_hand_rule = (@rng.next_u32 & 1_u32) == 1_u32

      c_mask = @cells[@cur_gz * w + @cur_gx]
      @cur_dir = 1
      d = 0
      while d < 4
        if (c_mask & dir_wall_bit(d)) == 0
          @cur_dir = d
          break
        end
        d += 1
      end

      @cam_x = cell_world_x(@cur_gx)
      @cam_z = cell_world_z(@cur_gz)
      @cam_y = Config::EYE_HEIGHT
      @cam_yaw = dir_yaw(@cur_dir)
      @from_yaw = @cam_yaw
      @to_yaw = @cam_yaw
      @upside_down = false
      @cam_roll = 0.0_f32
      @roll_from = 0.0_f32
      @roll_to = 0.0_f32
      @roll_timer = 0
      @wall_rise = 0.05_f32
      @state = STATE_INTRO
      @state_timer = 0

      rebuild_maze_meshes(1.0_f32)
    end

    # Builds all static corridor walls, art panels, floor tiles, and ceiling tiles into SoA buffers
    private def rebuild_maze_meshes(height_scale : Float32)
      @wall_vert_count = 0
      @wall_tri_count = 0
      @panel_vert_count = 0
      @panel_tri_count = 0
      @floor_vert_count = 0
      @floor_tri_count = 0

      w = Config::MAZE_W
      h = Config::MAZE_H
      cs = Config::CELL_SIZE
      wh = Config::WALL_HEIGHT * height_scale

      # Directional corridor shading (N/S walls slightly brighter than E/W walls for crisp depth contrast!)
      col_ns_top = 0x8088888C_u32
      col_ns_bot = 0x8068686C_u32
      col_ew_top = 0x806E7278_u32
      col_ew_bot = 0x8052565C_u32
      col_floor = 0x807C7C7C_u32
      col_ceil = 0x80707276_u32
      col_panel = 0x80888888_u32

      panel_counter = 0

      gz = 0
      while gz < h
        z0 = gz.to_f32 * cs
        z1 = z0 + cs
        gx = 0
        while gx < w
          x0 = gx.to_f32 * cs
          x1 = x0 + cs
          mask = @cells[gz * w + gx]

          # Floor & Ceiling quad for cell (gx, gz)
          append_floor_ceil_cell(x0, z0, x1, z1, Config::WALL_HEIGHT, col_floor, col_ceil)

          # Interior faces facing INTO cell (gx, gz):
          # North wall (at z = z0, facing +Z into cell)
          if (mask & WALL_N) != 0
            append_wall_quad(x1, 0.0_f32, z0, x0, wh, z0, col_ns_bot, col_ns_top)
            panel_counter += 1
            if (panel_counter % 11 == 5)
              mx = (x0 + x1) * 0.5_f32
              append_panel_quad(mx + 0.55_f32, 0.42_f32, z0 + 0.03_f32, mx - 0.55_f32, 1.48_f32, z0 + 0.03_f32, col_panel)
            end
          end
          # South wall (at z = z1, facing -Z into cell)
          if (mask & WALL_S) != 0
            append_wall_quad(x0, 0.0_f32, z1, x1, wh, z1, col_ns_bot, col_ns_top)
          end
          # West wall (at x = x0, facing +X into cell)
          if (mask & WALL_W) != 0
            append_wall_quad(x0, 0.0_f32, z0, x0, wh, z1, col_ew_bot, col_ew_top)
            panel_counter += 1
            if (panel_counter % 13 == 6)
              mz = (z0 + z1) * 0.5_f32
              append_panel_quad(x0 + 0.03_f32, 0.42_f32, mz - 0.55_f32, x0 + 0.03_f32, 1.48_f32, mz + 0.55_f32, col_panel)
            end
          end
          # East wall (at x = x1, facing -X into cell)
          if (mask & WALL_E) != 0
            append_wall_quad(x1, 0.0_f32, z1, x1, wh, z0, col_ew_bot, col_ew_top)
          end

          gx += 1
        end
        gz += 1
      end

      @wall_desc[0] = @wall_vert_count.to_u32
      @wall_desc[1] = @wall_tri_count.to_u32
      @panel_desc[0] = @panel_vert_count.to_u32
      @panel_desc[1] = @panel_tri_count.to_u32
      @floor_desc[0] = @floor_vert_count.to_u32
      @floor_desc[1] = @floor_tri_count.to_u32
      @ceil_desc[0] = @floor_vert_count.to_u32
      @ceil_desc[1] = @floor_tri_count.to_u32
    end

    # Updates only wall & panel top Y vertices during the 32-frame intro wall-rise animation
    private def update_wall_rise_heights(scale : Float32)
      wh = Config::WALL_HEIGHT * scale
      v = 0
      while v + 3 < @wall_vert_count
        @wall_vy[v + 2] = wh
        @wall_vy[v + 3] = wh
        v += 4
      end
      p = 0
      while p + 3 < @panel_vert_count
        @panel_vy[p + 0] = 0.42_f32 * scale
        @panel_vy[p + 1] = 0.42_f32 * scale
        @panel_vy[p + 2] = 1.48_f32 * scale
        @panel_vy[p + 3] = 1.48_f32 * scale
        p += 4
      end
    end

    # Appends a vertical quad (v0=bot-left, v1=bot-right, v2=top-right, v3=top-left when viewed from inside cell)
    private def append_wall_quad(
      xa : Float32, y_bot : Float32, za : Float32,
      xb : Float32, y_top : Float32, zb : Float32,
      c_bot : UInt32, c_top : UInt32,
    )
      return if @wall_vert_count + 4 > Config::MAX_WALL_VERTS || @wall_tri_count + 2 > Config::MAX_WALL_TRIS
      bv = @wall_vert_count
      bi = @wall_tri_count * 3

      @wall_vx[bv + 0] = xa; @wall_vy[bv + 0] = y_bot; @wall_vz[bv + 0] = za; @wall_vu[bv + 0] = 0.0_f32; @wall_vv[bv + 0] = 1.5_f32; @wall_col[bv + 0] = c_bot
      @wall_vx[bv + 1] = xb; @wall_vy[bv + 1] = y_bot; @wall_vz[bv + 1] = zb; @wall_vu[bv + 1] = 2.0_f32; @wall_vv[bv + 1] = 1.5_f32; @wall_col[bv + 1] = c_bot
      @wall_vx[bv + 2] = xb; @wall_vy[bv + 2] = y_top; @wall_vz[bv + 2] = zb; @wall_vu[bv + 2] = 2.0_f32; @wall_vv[bv + 2] = 0.0_f32; @wall_col[bv + 2] = c_top
      @wall_vx[bv + 3] = xa; @wall_vy[bv + 3] = y_top; @wall_vz[bv + 3] = za; @wall_vu[bv + 3] = 0.0_f32; @wall_vv[bv + 3] = 0.0_f32; @wall_col[bv + 3] = c_top

      # CCW front winding when viewed from inside the corridor cell!
      @wall_idx[bi + 0] = bv + 0; @wall_idx[bi + 1] = bv + 2; @wall_idx[bi + 2] = bv + 1
      @wall_idx[bi + 3] = bv + 0; @wall_idx[bi + 4] = bv + 3; @wall_idx[bi + 5] = bv + 2

      @wall_vert_count += 4
      @wall_tri_count += 2
    end

    private def append_panel_quad(
      xa : Float32, y_bot : Float32, za : Float32,
      xb : Float32, y_top : Float32, zb : Float32,
      col : UInt32,
    )
      return if @panel_vert_count + 4 > Config::MAX_PANEL_VERTS || @panel_tri_count + 2 > Config::MAX_PANEL_TRIS
      bv = @panel_vert_count
      bi = @panel_tri_count * 3

      @panel_vx[bv + 0] = xa; @panel_vy[bv + 0] = y_bot; @panel_vz[bv + 0] = za; @panel_vu[bv + 0] = 0.0_f32; @panel_vv[bv + 0] = 1.0_f32; @panel_col[bv + 0] = col
      @panel_vx[bv + 1] = xb; @panel_vy[bv + 1] = y_bot; @panel_vz[bv + 1] = zb; @panel_vu[bv + 1] = 1.0_f32; @panel_vv[bv + 1] = 1.0_f32; @panel_col[bv + 1] = col
      @panel_vx[bv + 2] = xb; @panel_vy[bv + 2] = y_top; @panel_vz[bv + 2] = zb; @panel_vu[bv + 2] = 1.0_f32; @panel_vv[bv + 2] = 0.0_f32; @panel_col[bv + 2] = col
      @panel_vx[bv + 3] = xa; @panel_vy[bv + 3] = y_top; @panel_vz[bv + 3] = za; @panel_vu[bv + 3] = 0.0_f32; @panel_vv[bv + 3] = 0.0_f32; @panel_col[bv + 3] = col

      @panel_idx[bi + 0] = bv + 0; @panel_idx[bi + 1] = bv + 2; @panel_idx[bi + 2] = bv + 1
      @panel_idx[bi + 3] = bv + 0; @panel_idx[bi + 4] = bv + 3; @panel_idx[bi + 5] = bv + 2

      @panel_vert_count += 4
      @panel_tri_count += 2
    end

    private def append_floor_ceil_cell(x0 : Float32, z0 : Float32, x1 : Float32, z1 : Float32, ceil_y : Float32, c_fl : UInt32, c_ce : UInt32)
      return if @floor_vert_count + 4 > Config::MAX_FLOOR_VERTS || @floor_tri_count + 2 > Config::MAX_FLOOR_TRIS
      bv = @floor_vert_count
      bi = @floor_tri_count * 3

      @floor_vx[bv + 0] = x0; @floor_vy[bv + 0] = 0.0_f32; @floor_vz[bv + 0] = z0; @floor_vu[bv + 0] = 0.0_f32; @floor_vv[bv + 0] = 0.0_f32; @floor_col[bv + 0] = c_fl
      @floor_vx[bv + 1] = x1; @floor_vy[bv + 1] = 0.0_f32; @floor_vz[bv + 1] = z0; @floor_vu[bv + 1] = 1.5_f32; @floor_vv[bv + 1] = 0.0_f32; @floor_col[bv + 1] = c_fl
      @floor_vx[bv + 2] = x1; @floor_vy[bv + 2] = 0.0_f32; @floor_vz[bv + 2] = z1; @floor_vu[bv + 2] = 1.5_f32; @floor_vv[bv + 2] = 1.5_f32; @floor_col[bv + 2] = c_fl
      @floor_vx[bv + 3] = x0; @floor_vy[bv + 3] = 0.0_f32; @floor_vz[bv + 3] = z1; @floor_vu[bv + 3] = 0.0_f32; @floor_vv[bv + 3] = 1.5_f32; @floor_col[bv + 3] = c_fl

      @ceil_vx[bv + 0] = x0; @ceil_vy[bv + 0] = ceil_y; @ceil_vz[bv + 0] = z0; @ceil_vu[bv + 0] = 0.0_f32; @ceil_vv[bv + 0] = 0.0_f32; @ceil_col[bv + 0] = c_ce
      @ceil_vx[bv + 1] = x1; @ceil_vy[bv + 1] = ceil_y; @ceil_vz[bv + 1] = z0; @ceil_vu[bv + 1] = 2.0_f32; @ceil_vv[bv + 1] = 0.0_f32; @ceil_col[bv + 1] = c_ce
      @ceil_vx[bv + 2] = x1; @ceil_vy[bv + 2] = ceil_y; @ceil_vz[bv + 2] = z1; @ceil_vu[bv + 2] = 2.0_f32; @ceil_vv[bv + 2] = 2.0_f32; @ceil_col[bv + 2] = c_ce
      @ceil_vx[bv + 3] = x0; @ceil_vy[bv + 3] = ceil_y; @ceil_vz[bv + 3] = z1; @ceil_vu[bv + 3] = 0.0_f32; @ceil_vv[bv + 3] = 2.0_f32; @ceil_col[bv + 3] = c_ce

      @floor_idx[bi + 0] = bv + 0; @floor_idx[bi + 1] = bv + 1; @floor_idx[bi + 2] = bv + 2
      @floor_idx[bi + 3] = bv + 0; @floor_idx[bi + 4] = bv + 2; @floor_idx[bi + 5] = bv + 3

      @ceil_idx[bi + 0] = bv + 0; @ceil_idx[bi + 1] = bv + 2; @ceil_idx[bi + 2] = bv + 1
      @ceil_idx[bi + 3] = bv + 0; @ceil_idx[bi + 4] = bv + 3; @ceil_idx[bi + 5] = bv + 2

      @floor_vert_count += 4
      @floor_tri_count += 2
    end

    private def trigger_camera_flip!
      return if @roll_timer > 0
      pi = 3.14159265_f32
      @upside_down = !@upside_down
      @roll_from = @cam_roll
      @roll_to = @upside_down ? pi : 0.0_f32
      @roll_timer = Config::FLIP_FRAMES
      @flips_triggered += 1
    end

    # Decides next autonomous wall-follower action from (@cur_gx, @cur_gz, @cur_dir)
    private def advance_solver_decision
      if @cur_gx == @goal_gx && @cur_gz == @goal_gz
        @mazes_solved += 1
        @state = STATE_OUTRO
        @state_timer = 0
        return
      end

      # Check if we just stepped onto an unused spinning OpenGL polyhedron -> 180-deg upside-down flip!
      p = 0
      while p < Config::NUM_POLYHEDRA
        if @poly_used[p] == 0 && @poly_gx[p] == @cur_gx && @poly_gz[p] == @cur_gz
          @poly_used[p] = 1
          trigger_camera_flip!
        end
        p += 1
      end

      mask = @cells[@cur_gz * Config::MAZE_W + @cur_gx]
      # Right-hand rule order: Right (+1), Straight (0), Left (+3), Back (+2)
      # (When upside-down or left-hand rule, invert right/left!)
      use_left = @left_hand_rule != @upside_down
      d0 = use_left ? ((@cur_dir + 3) & 3) : ((@cur_dir + 1) & 3)
      d1 = @cur_dir
      d2 = use_left ? ((@cur_dir + 1) & 3) : ((@cur_dir + 3) & 3)
      d3 = (@cur_dir + 2) & 3

      chosen = d3
      if (mask & dir_wall_bit(d0)) == 0
        chosen = d0
      elsif (mask & dir_wall_bit(d1)) == 0
        chosen = d1
      elsif (mask & dir_wall_bit(d2)) == 0
        chosen = d2
      end

      if chosen != @cur_dir
        pi = 3.14159265_f32
        diff = ((chosen - @cur_dir) & 3)
        delta_yaw = diff == 1 ? (pi * 0.5_f32) : (diff == 3 ? (-pi * 0.5_f32) : pi)
        @from_yaw = @cam_yaw
        @to_yaw = @cam_yaw + delta_yaw
        @cur_dir = chosen
        @state = STATE_TURN
        @state_timer = 0
      else
        start_walk_forward
      end
    end

    private def start_walk_forward
      @next_gx = @cur_gx + dir_dx(@cur_dir)
      @next_gz = @cur_gz + dir_dz(@cur_dir)
      @state = STATE_WALK
      @state_timer = 0
    end

    private def step_rat
      @rat_t += 0.045_f32
      if @rat_t >= 1.0_f32
        @rat_gx = @rat_next_gx
        @rat_gz = @rat_next_gz
        @rat_t = 0.0_f32
        mask = @cells[@rat_gz * Config::MAZE_W + @rat_gx]
        ncnt = 0
        opp = (@rat_dir + 2) & 3
        d = 0
        while d < 4
          if (mask & dir_wall_bit(d)) == 0 && d != opp
            @cand_dirs[ncnt] = d
            ncnt += 1
          end
          d += 1
        end
        if ncnt > 0
          @rat_dir = @cand_dirs[(@rng.next_u32 % ncnt.to_u32).to_i32]
        elsif (mask & dir_wall_bit(opp)) == 0
          @rat_dir = opp
        end
        if (mask & dir_wall_bit(@rat_dir)) == 0
          @rat_next_gx = @rat_gx + dir_dx(@rat_dir)
          @rat_next_gz = @rat_gz + dir_dz(@rat_dir)
        else
          @rat_next_gx = @rat_gx
          @rat_next_gz = @rat_gz
        end
      end
      @rat_x = cell_world_x(@rat_gx) + (cell_world_x(@rat_next_gx) - cell_world_x(@rat_gx)) * @rat_t
      @rat_z = cell_world_z(@rat_gz) + (cell_world_z(@rat_next_gz) - cell_world_z(@rat_gz)) * @rat_t
    end

    private def update_polyhedra_geometry
      @poly_spin += 0.048_f32
      c = Math.cos(@poly_spin)
      s = Math.sin(@poly_spin)
      bob = Math.sin(@poly_spin * 1.4_f32) * 0.10_f32
      r = 0.42_f32

      p = 0
      while p < Config::NUM_POLYHEDRA
        bv = p * 6
        cx = cell_world_x(@poly_gx[p])
        cz = cell_world_z(@poly_gz[p])
        cy = @poly_used[p] != 0 ? -5.0_f32 : (Config::EYE_HEIGHT + bob)

        @poly_vx[bv + 0] = cx; @poly_vy[bv + 0] = cy + r * 1.15_f32; @poly_vz[bv + 0] = cz
        @poly_vx[bv + 1] = cx; @poly_vy[bv + 1] = cy - r * 1.15_f32; @poly_vz[bv + 1] = cz
        @poly_vx[bv + 2] = cx + c * r; @poly_vy[bv + 2] = cy; @poly_vz[bv + 2] = cz + s * r
        @poly_vx[bv + 3] = cx - s * r; @poly_vy[bv + 3] = cy; @poly_vz[bv + 3] = cz + c * r
        @poly_vx[bv + 4] = cx - c * r; @poly_vy[bv + 4] = cy; @poly_vz[bv + 4] = cz - s * r
        @poly_vx[bv + 5] = cx + s * r; @poly_vy[bv + 5] = cy; @poly_vz[bv + 5] = cz - c * r

        if p == 0
          @poly_col[bv + 0] = 0x80FFEE55_u32
          @poly_col[bv + 1] = 0x80AA22EE_u32
          @poly_col[bv + 2] = 0x8044EE88_u32
          @poly_col[bv + 3] = 0x8033AAFF_u32
          @poly_col[bv + 4] = 0x80FF5588_u32
          @poly_col[bv + 5] = 0x8055FFFF_u32
        else
          @poly_col[bv + 0] = 0x8055AAFF_u32
          @poly_col[bv + 1] = 0x8022EEAA_u32
          @poly_col[bv + 2] = 0x80EE66FF_u32
          @poly_col[bv + 3] = 0x8044FFCC_u32
          @poly_col[bv + 4] = 0x8022CCFF_u32
          @poly_col[bv + 5] = 0x80FF8844_u32
        end
        p += 1
      end
    end

    # Populates the 4-vertex camera-facing 3D billboard quad at `(wx, wy, wz)` of half-size `(hw, hh)`
    def prepare_billboard(wx : Float32, wy : Float32, wz : Float32, hw : Float32, hh : Float32)
      rx = Math.cos(@cam_yaw) * hw
      rz = Math.sin(@cam_yaw) * hw
      # Respect upside-down roll so billboards stay upright relative to world floor!
      @bb_vx[0] = wx - rx; @bb_vy[0] = wy + hh; @bb_vz[0] = wz - rz
      @bb_vx[1] = wx + rx; @bb_vy[1] = wy + hh; @bb_vz[1] = wz + rz
      @bb_vx[2] = wx + rx; @bb_vy[2] = wy - hh; @bb_vz[2] = wz + rz
      @bb_vx[3] = wx - rx; @bb_vy[3] = wy - hh; @bb_vz[3] = wz - rz
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1

      pad = Citrine.player(0)
      if pad.button_pressed?(Button::Cross)
        trigger_camera_flip!
      end
      if pad.button_pressed?(Button::Circle)
        generate_new_maze(reharvest_hw: true)
      end
      if pad.button_pressed?(Button::Triangle)
        @show_minimap = !@show_minimap
      end
      if pad.button_pressed?(Button::Select)
        @show_hud = !@show_hud
      end

      # Smooth 180-deg camera roll animation
      if @roll_timer > 0
        @roll_timer -= 1
        t = 1.0_f32 - (@roll_timer.to_f32 / Config::FLIP_FRAMES.to_f32)
        smooth = t * t * (3.0_f32 - 2.0_f32 * t)
        @cam_roll = @roll_from + (@roll_to - @roll_from) * smooth
      end

      if @state == STATE_INTRO
        @state_timer += 1
        t = @state_timer.to_f32 / Config::INTRO_FRAMES.to_f32
        t = 1.0_f32 if t > 1.0_f32
        @wall_rise = t
        update_wall_rise_heights(t)
        if @state_timer >= Config::INTRO_FRAMES
          advance_solver_decision
        end
      elsif @state == STATE_TURN
        @state_timer += 1
        t = @state_timer.to_f32 / Config::TURN_FRAMES.to_f32
        t = 1.0_f32 if t > 1.0_f32
        smooth = t * t * (3.0_f32 - 2.0_f32 * t)
        @cam_yaw = @from_yaw + (@to_yaw - @from_yaw) * smooth
        if @state_timer >= Config::TURN_FRAMES
          @cam_yaw = dir_yaw(@cur_dir)
          start_walk_forward
        end
      elsif @state == STATE_WALK
        @state_timer += 1
        t = @state_timer.to_f32 / Config::WALK_FRAMES.to_f32
        t = 1.0_f32 if t > 1.0_f32
        x0 = cell_world_x(@cur_gx); z0 = cell_world_z(@cur_gz)
        x1 = cell_world_x(@next_gx); z1 = cell_world_z(@next_gz)
        @cam_x = x0 + (x1 - x0) * t
        @cam_z = z0 + (z1 - z0) * t
        @cam_y = Config::EYE_HEIGHT + Math.sin(t * 3.14159265_f32) * 0.035_f32
        if @state_timer >= Config::WALK_FRAMES
          @cur_gx = @next_gx
          @cur_gz = @next_gz
          @visited_trail[@cur_gz * Config::MAZE_W + @cur_gx] = 1
          @steps_walked += 1
          advance_solver_decision
        end
      else # STATE_OUTRO
        @state_timer += 1
        @cam_yaw += 0.13_f32
        t = 1.0_f32 - (@state_timer.to_f32 / Config::OUTRO_FRAMES.to_f32)
        t = 0.05_f32 if t < 0.05_f32
        update_wall_rise_heights(t)
        if @state_timer >= Config::OUTRO_FRAMES
          generate_new_maze(reharvest_hw: true)
        end
      end

      step_rat
      update_polyhedra_geometry

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
        Citrine.yield
      end
    end

    def sample_hardware_memory
      c0 = Pointer(UInt32).new(0x70000000_u32)[0]
      c1 = Pointer(UInt32).new(0x70003000_u32)[0]
      c2 = Pointer(UInt32).new(0x70003FFC_u32)[0]
      c3 = Pointer(UInt32).new(0x0047FFF0_u32)[0]
      c4 = Pointer(UInt32).new(0x01F00000_u32)[0]
      @canaries_ok = (c0 == 0xDEADBEEF_u32) && (c1 == 0xCAFEBABE_u32) && (c2 == 0xDEADC0DE_u32) &&
                     (c3 == 0xC1725C2A_u32) && (c4 == 0xBEEFCAFE_u32)
      heap_top = Pointer(UInt32).new(0x7000008C_u32)[0]
      free_b = Pointer(UInt32).new(0x700000B4_u32)[0]
      mapped = heap_top >= 0x00A00000_u32 ? (heap_top - 0x00A00000_u32) : 0_u32
      @last_live_bytes = mapped > free_b ? (mapped - free_b).to_i32 : 0
      @last_gc_cycles = Pointer(UInt32).new(0x700000B8_u32)[0].to_i32
      @last_explicit_allocs = Pointer(UInt32).new(0x700000BC_u32)[0].to_i32
    end

    private def start_telemetry_fiber
      Citrine.spawn do
        while true
          if tick = @channel.try_receive
            sample_hardware_memory
            c_str = @canaries_ok ? "OK" : "FAIL"
            hh = @clock.hours; mm = @clock.minutes; ss = @clock.seconds
            h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
            Citrine.make_vm_context(:maze_telemetry) do
              msg = "[SOAK] FRAME=#{tick} STEPS=#{@steps_walked} SOLVED=#{@mazes_solved} FLIPS=#{@flips_triggered} WALL_TRIS=#{@wall_tri_count} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
              debug_puts msg
            end
          else
            Citrine.yield
          end
        end
      end
    end

    def free
      return if @freed
      @freed = true
      @wall_vx.free; @wall_vy.free; @wall_vz.free; @wall_vu.free; @wall_vv.free; @wall_col.free; @wall_idx.free; @wall_desc.free
      @panel_vx.free; @panel_vy.free; @panel_vz.free; @panel_vu.free; @panel_vv.free; @panel_col.free; @panel_idx.free; @panel_desc.free
      @floor_vx.free; @floor_vy.free; @floor_vz.free; @floor_vu.free; @floor_vv.free; @floor_col.free; @floor_idx.free; @floor_desc.free
      @ceil_vx.free; @ceil_vy.free; @ceil_vz.free; @ceil_vu.free; @ceil_vv.free; @ceil_col.free; @ceil_idx.free; @ceil_desc.free
      @poly_vx.free; @poly_vy.free; @poly_vz.free; @poly_col.free; @poly_idx.free; @poly_desc.free
      @bb_vx.free; @bb_vy.free; @bb_vz.free; @bb_vu.free; @bb_vv.free; @bb_col.free; @bb_idx.free; @bb_desc.free
      @cells.free; @visited_trail.free; @dfs_stack.free; @dfs_vis.free; @cand_dirs.free
      @poly_gx.free; @poly_gz.free; @poly_used.free
    end
  end
end
