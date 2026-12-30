# Classic Windows 95 "3D Pipes" Autonomous Lattice Builder & Incremental Gouraud Mesh Pool
# Appends metallic Gouraud-shaded cylinder segments, ball-joint elbows, & same-color decorative
# flange valve joints into a single pre-allocated Tier-3 atomic mesh buffer (0 B/frame heap churn).
#
# Invariant: Every pipe segment, start cap, 90-deg ball joint, decorative flange valve, and dead-end
# cap belonging to a connected pipe strictly shares that pipe's exact color `cid`.

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"

module Pipes3DSim
  class PipesWorld
    # Pre-allocated Gouraud 3D batch mesh buffers
    getter vx : Pointer(Float32)
    getter vy : Pointer(Float32)
    getter vz : Pointer(Float32)
    getter vcol : Pointer(UInt32)
    getter vidx : Pointer(Int32)
    getter batch_desc : Pointer(UInt32)

    getter vert_count : Int32
    getter tri_count : Int32
    getter total_segments : Int32
    getter total_joints : Int32
    getter total_resets : Int32
    getter style_mode : Int32 # 0 = Classic Metallic, 1 = Neon Wireframe, 2 = High-Specular Chrome
    getter show_hud : Bool
    getter frame_count : Int32
    getter clock : SimClock
    getter cam_angle : Float32
    getter cam_height : Float32
    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32
    getter initial_seed : UInt32
    getter active_target_pipes : Int32

    # 3D occupancy grid (0=empty, >0 = 1 + cid of occupying pipe) & active pipe heads
    @occ : Pointer(Int32)
    @head_x : Pointer(Int32)
    @head_y : Pointer(Int32)
    @head_z : Pointer(Int32)
    @head_dir : Pointer(Int32) # 0:+X, 1:-X, 2:+Y, 3:-Y, 4:+Z, 5:-Z
    @head_col : Pointer(Int32)
    @head_alive : Pointer(Int32)
    @head_steps : Pointer(Int32)
    @color_perm : Pointer(Int32)
    @open_dirs : Pointer(Int32)

    # Precomputed trig table for 8-sided pipe rings & ball joint template
    @ring_cos : Pointer(Float32)
    @ring_sin : Pointer(Float32)
    @jnt_x : Pointer(Float32)
    @jnt_y : Pointer(Float32)
    @jnt_z : Pointer(Float32)
    @jnt_idx : Pointer(Int32)

    @rng : Citrine::RNG::PRNG
    @grow_cd : Int32
    @reset_timer : Int32
    @next_color_slot : Int32
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    JNT_VERTS = 18 # 2 poles + 2 rings x 8
    JNT_TRIS  = 32 # 8 top + 16 mid + 8 bot
    SEG_VERTS = Config::PIPE_SIDES * 2
    SEG_TRIS  = Config::PIPE_SIDES * 2

    def initialize(seed : UInt32 = 0_u32)
      @vx = Pointer(Float32).malloc(Config::MAX_VERTS, 0.0_f32)
      @vy = Pointer(Float32).malloc(Config::MAX_VERTS, 0.0_f32)
      @vz = Pointer(Float32).malloc(Config::MAX_VERTS, 0.0_f32)
      @vcol = Pointer(UInt32).malloc(Config::MAX_VERTS, 0x80FFFFFF_u32)
      @vidx = Pointer(Int32).malloc(Config::MAX_TRIS * 3, 0)

      @batch_desc = Pointer(UInt32).malloc(8, 0_u32)
      @batch_desc[2] = (@vx.address & 0xFFFFFFFF_u32).to_u32
      @batch_desc[3] = (@vy.address & 0xFFFFFFFF_u32).to_u32
      @batch_desc[4] = (@vz.address & 0xFFFFFFFF_u32).to_u32
      @batch_desc[5] = (@vcol.address & 0xFFFFFFFF_u32).to_u32
      @batch_desc[6] = (@vidx.address & 0xFFFFFFFF_u32).to_u32
      @batch_desc[7] = 5_u32 # Gouraud (4) + Backface Cull (1)

      @occ = Pointer(Int32).malloc(Config::GRID_TOTAL, 0)
      @head_x = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @head_y = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @head_z = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @head_dir = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @head_col = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @head_alive = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @head_steps = Pointer(Int32).malloc(Config::MAX_PIPES, 0)
      @color_perm = Pointer(Int32).malloc(Config::NUM_COLORS, 0)
      @open_dirs = Pointer(Int32).malloc(6, 0)

      c = 0
      while c < Config::NUM_COLORS
        @color_perm[c] = c
        c += 1
      end

      @ring_cos = Pointer(Float32).malloc(Config::PIPE_SIDES, 0.0_f32)
      @ring_sin = Pointer(Float32).malloc(Config::PIPE_SIDES, 0.0_f32)
      @jnt_x = Pointer(Float32).malloc(JNT_VERTS, 0.0_f32)
      @jnt_y = Pointer(Float32).malloc(JNT_VERTS, 0.0_f32)
      @jnt_z = Pointer(Float32).malloc(JNT_VERTS, 0.0_f32)
      @jnt_idx = Pointer(Int32).malloc(JNT_TRIS * 3, 0)

      eff_seed = seed
      if eff_seed == 0_u32
        eff_seed = Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(1) ^ Citrine.cpu_cycles
        eff_seed = 0x748FEA9B_u32 if eff_seed == 0_u32
      end
      @initial_seed = eff_seed

      @vert_count = 0
      @tri_count = 0
      @total_segments = 0
      @total_joints = 0
      @total_resets = 0
      @style_mode = 0
      @show_hud = true
      @frame_count = 0
      @clock = SimClock.new
      @cam_angle = 0.65_f32
      @cam_height = 4.2_f32
      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @active_target_pipes = 3

      @rng = Citrine::RNG::PRNG.new(eff_seed)
      @grow_cd = 0
      @reset_timer = 0
      @next_color_slot = 0
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      precompute_templates
      reset_lattice(reharvest_hw: false)
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def precompute_templates
      pi = 3.14159265_f32
      s = Config::PIPE_SIDES
      k = 0
      while k < s
        a = 2.0_f32 * pi * k.to_f32 / s.to_f32
        @ring_cos[k] = Math.cos(a)
        @ring_sin[k] = Math.sin(a)
        k += 1
      end

      # 18-vertex faceted ball-joint sphere (top pole 0, bot pole 1, upper ring 2..9, lower ring 10..17)
      @jnt_x[0] = 0.0_f32; @jnt_y[0] = 1.0_f32; @jnt_z[0] = 0.0_f32
      @jnt_x[1] = 0.0_f32; @jnt_y[1] = -1.0_f32; @jnt_z[1] = 0.0_f32
      sp_hi = Math.sin(pi * 0.333333_f32)
      cp_hi = Math.cos(pi * 0.333333_f32)
      k = 0
      while k < s
        c = @ring_cos[k]; sn = @ring_sin[k]
        @jnt_x[2 + k] = sp_hi * c; @jnt_y[2 + k] = cp_hi; @jnt_z[2 + k] = sp_hi * sn
        @jnt_x[10 + k] = sp_hi * c; @jnt_y[10 + k] = -cp_hi; @jnt_z[10 + k] = sp_hi * sn
        k += 1
      end

      ti = 0
      k = 0
      while k < s
        nk = (k + 1) % s
        # Top cap (CCW outward)
        @jnt_idx[ti] = 0; @jnt_idx[ti + 1] = 2 + nk; @jnt_idx[ti + 2] = 2 + k; ti += 3
        # Equatorial belt
        @jnt_idx[ti] = 2 + k; @jnt_idx[ti + 1] = 2 + nk; @jnt_idx[ti + 2] = 10 + k; ti += 3
        @jnt_idx[ti] = 2 + nk; @jnt_idx[ti + 1] = 10 + nk; @jnt_idx[ti + 2] = 10 + k; ti += 3
        # Bottom cap
        @jnt_idx[ti] = 1; @jnt_idx[ti + 1] = 10 + k; @jnt_idx[ti + 2] = 10 + nk; ti += 3
        k += 1
      end
    end

    private def cell_index(gx : Int32, gy : Int32, gz : Int32) : Int32
      (gy * Config::GRID_Z + gz) * Config::GRID_X + gx
    end

    private def in_bounds?(gx : Int32, gy : Int32, gz : Int32) : Bool
      gx >= 0 && gx < Config::GRID_X && gy >= 0 && gy < Config::GRID_Y && gz >= 0 && gz < Config::GRID_Z
    end

    private def cell_world_x(gx : Int32) : Float32
      (gx.to_f32 - (Config::GRID_X - 1).to_f32 * 0.5_f32) * Config::CELL_SPACING
    end

    private def cell_world_y(gy : Int32) : Float32
      (gy.to_f32 - (Config::GRID_Y - 1).to_f32 * 0.5_f32) * Config::CELL_SPACING
    end

    private def cell_world_z(gz : Int32) : Float32
      (gz.to_f32 - (Config::GRID_Z - 1).to_f32 * 0.5_f32) * Config::CELL_SPACING
    end

    private def dir_dx(d : Int32) : Int32
      d == 0 ? 1 : (d == 1 ? -1 : 0)
    end

    private def dir_dy(d : Int32) : Int32
      d == 2 ? 1 : (d == 3 ? -1 : 0)
    end

    private def dir_dz(d : Int32) : Int32
      d == 4 ? 1 : (d == 5 ? -1 : 0)
    end

    # Shades a vertex strictly using the pipe's own material `cid` (0..7) — zero cross-pipe color overrides!
    private def shade_metallic(nx : Float32, ny : Float32, nz : Float32, cid : Int32) : UInt32
      ndotl = nx * 0.52_f32 + ny * 0.72_f32 + nz * 0.46_f32
      fill = -(nx * 0.45_f32 + nz * 0.55_f32)
      if @style_mode == 2
        # High-specular Jewel / Chrome finish (still strictly preserving the pipe's own hue `cid`!)
        lit = 0.16_f32 + (ndotl > 0.0_f32 ? ndotl * 0.88_f32 : 0.0_f32) + (fill > 0.0_f32 ? fill * 0.28_f32 : 0.0_f32)
        spec = ndotl > 0.58_f32 ? ((ndotl - 0.58_f32) * 410.0_f32) : 0.0_f32
      else
        lit = 0.22_f32 + (ndotl > 0.0_f32 ? ndotl * 0.72_f32 : 0.0_f32) + (fill > 0.0_f32 ? fill * 0.20_f32 : 0.0_f32)
        spec = ndotl > 0.68_f32 ? ((ndotl - 0.68_f32) * 340.0_f32) : 0.0_f32
      end

      if cid == 0
        br = 232.0_f32; bg = 52.0_f32; bb = 64.0_f32 # Ruby Red
      elsif cid == 1
        br = 44.0_f32; bg = 152.0_f32; bb = 250.0_f32 # Cobalt Blue
      elsif cid == 2
        br = 50.0_f32; bg = 220.0_f32; bb = 108.0_f32 # Emerald Green
      elsif cid == 3
        br = 248.0_f32; bg = 196.0_f32; bb = 44.0_f32 # Classic Brass Gold
      elsif cid == 4
        br = 186.0_f32; bg = 84.0_f32; bb = 248.0_f32 # Royal Amethyst
      elsif cid == 5
        br = 42.0_f32; bg = 224.0_f32; bb = 228.0_f32 # Electric Teal
      elsif cid == 6
        br = 224.0_f32; bg = 228.0_f32; bb = 238.0_f32 # Brushed Platinum Silver
      else
        br = 244.0_f32; bg = 124.0_f32; bb = 44.0_f32 # Burnished Copper
      end

      cr = (br * lit + spec).to_i32
      cg = (bg * lit + spec).to_i32
      cb = (bb * lit + spec).to_i32
      cr = 255 if cr > 255; cg = 255 if cg > 255; cb = 255 if cb > 255
      (0x80_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
    end

    private def append_joint(gx : Int32, gy : Int32, gz : Int32, cid : Int32, rad : Float32)
      return if @vert_count + JNT_VERTS > Config::MAX_VERTS || @tri_count + JNT_TRIS > Config::MAX_TRIS
      cx = cell_world_x(gx)
      cy = cell_world_y(gy)
      cz = cell_world_z(gz)
      base_v = @vert_count
      base_ti = @tri_count * 3

      k = 0
      while k < JNT_VERTS
        nx = @jnt_x[k]; ny = @jnt_y[k]; nz = @jnt_z[k]
        dst = base_v + k
        @vx[dst] = cx + nx * rad
        @vy[dst] = cy + ny * rad
        @vz[dst] = cz + nz * rad
        @vcol[dst] = shade_metallic(nx, ny, nz, cid)
        k += 1
      end

      ti = 0
      tot = JNT_TRIS * 3
      while ti < tot
        @vidx[base_ti + ti] = @jnt_idx[ti] + base_v
        ti += 1
      end

      @vert_count += JNT_VERTS
      @tri_count += JNT_TRIS
      @total_joints += 1
    end

    # Decorative double-collar flange/valve joint in the EXACT SAME color `cid` as its connected pipe!
    private def append_flange_valve(gx : Int32, gy : Int32, gz : Int32, d : Int32, cid : Int32)
      append_joint(gx, gy, gz, cid, Config::VALVE_RADIUS)
      # Add a crisp perpendicular collar band along outgoing direction `d` in the exact same `cid`
      return if @vert_count + SEG_VERTS > Config::MAX_VERTS || @tri_count + SEG_TRIS > Config::MAX_TRIS
      cx = cell_world_x(gx); cy = cell_world_y(gy); cz = cell_world_z(gz)
      dx = dir_dx(d).to_f32; dy = dir_dy(d).to_f32; dz = dir_dz(d).to_f32
      append_collar_band(
        cx + dx * 0.22_f32, cy + dy * 0.22_f32, cz + dz * 0.22_f32,
        cx + dx * 0.36_f32, cy + dy * 0.36_f32, cz + dz * 0.36_f32,
        d, Config::VALVE_RADIUS * 0.88_f32, cid
      )
    end

    private def append_collar_band(
      x0 : Float32, y0 : Float32, z0 : Float32,
      x1 : Float32, y1 : Float32, z1 : Float32,
      d : Int32, rad : Float32, cid : Int32,
    )
      s = Config::PIPE_SIDES
      return if @vert_count + s * 2 > Config::MAX_VERTS || @tri_count + s * 2 > Config::MAX_TRIS

      ux = 0.0_f32; uy = 0.0_f32; uz = 0.0_f32
      vx = 0.0_f32; vy = 0.0_f32; vz = 0.0_f32
      if d == 0
        uy = 1.0_f32; vz = 1.0_f32
      elsif d == 1
        uy = 1.0_f32; vz = -1.0_f32
      elsif d == 2
        ux = 1.0_f32; vz = -1.0_f32
      elsif d == 3
        ux = 1.0_f32; vz = 1.0_f32
      elsif d == 4
        ux = 1.0_f32; vy = 1.0_f32
      else
        ux = -1.0_f32; vy = 1.0_f32
      end

      base_v = @vert_count
      base_ti = @tri_count * 3
      k = 0
      while k < s
        c = @ring_cos[k]; sn = @ring_sin[k]
        nx = ux * c + vx * sn
        ny = uy * c + vy * sn
        nz = uz * c + vz * sn
        col = shade_metallic(nx, ny, nz, cid)
        v0 = base_v + k
        v1 = base_v + s + k
        @vx[v0] = x0 + nx * rad; @vy[v0] = y0 + ny * rad; @vz[v0] = z0 + nz * rad; @vcol[v0] = col
        @vx[v1] = x1 + nx * rad; @vy[v1] = y1 + ny * rad; @vz[v1] = z1 + nz * rad; @vcol[v1] = col
        k += 1
      end

      ti = base_ti
      k = 0
      while k < s
        nk = (k + 1) % s
        a0 = base_v + k; a1 = base_v + nk
        b0 = base_v + s + k; b1 = base_v + s + nk
        @vidx[ti] = a0; @vidx[ti + 1] = a1; @vidx[ti + 2] = b1; ti += 3
        @vidx[ti] = a0; @vidx[ti + 1] = b1; @vidx[ti + 2] = b0; ti += 3
        k += 1
      end

      @vert_count += s * 2
      @tri_count += s * 2
    end

    private def append_segment(gx0 : Int32, gy0 : Int32, gz0 : Int32, d : Int32, cid : Int32)
      x0 = cell_world_x(gx0); y0 = cell_world_y(gy0); z0 = cell_world_z(gz0)
      x1 = cell_world_x(gx0 + dir_dx(d)); y1 = cell_world_y(gy0 + dir_dy(d)); z1 = cell_world_z(gz0 + dir_dz(d))
      append_collar_band(x0, y0, z0, x1, y1, z1, d, Config::PIPE_RADIUS, cid)
      @total_segments += 1
    end

    private def shuffle_palette!
      i = Config::NUM_COLORS - 1
      while i > 0
        j = (@rng.next_u32 % (i + 1).to_u32).to_i32
        tmp = @color_perm[i]
        @color_perm[i] = @color_perm[j]
        @color_perm[j] = tmp
        i -= 1
      end
      @next_color_slot = 0
    end

    private def next_pipe_color : Int32
      if @next_color_slot >= Config::NUM_COLORS
        shuffle_palette!
      end
      cid = @color_perm[@next_color_slot]
      @next_color_slot += 1
      cid
    end

    private def gather_open_neighbors(gx : Int32, gy : Int32, gz : Int32) : Int32
      cnt = 0
      d = 0
      while d < 6
        nx = gx + dir_dx(d)
        ny = gy + dir_dy(d)
        nz = gz + dir_dz(d)
        if in_bounds?(nx, ny, nz) && @occ[cell_index(nx, ny, nz)] == 0
          @open_dirs[cnt] = d
          cnt += 1
        end
        d += 1
      end
      cnt
    end

    def reset_lattice(reharvest_hw : Bool = true)
      if reharvest_hw
        @rng.seed(@rng.next_u32 ^ Citrine.cpu_cycles ^ Citrine.rtc_seed(0) ^ (@frame_count.to_u32 &* 0x9E3779B9_u32))
      end

      i = 0
      while i < Config::GRID_TOTAL
        @occ[i] = 0
        i += 1
      end
      h = 0
      while h < Config::MAX_PIPES
        @head_alive[h] = 0
        @head_steps[h] = 0
        h += 1
      end
      @vert_count = 0
      @tri_count = 0
      @reset_timer = 0
      @total_resets += 1

      shuffle_palette!

      # Vary concurrent pipe heads (2..4) & fresh viewing angle on resets
      @active_target_pipes = 2 + (@rng.next_u32 % 3_u32).to_i32
      if @total_resets > 1
        @cam_angle = @rng.next_float * 6.2831853_f32
        @cam_height = 2.0_f32 + @rng.next_float * 4.5_f32
      end

      s = 0
      while s < @active_target_pipes
        spawn_pipe_head(s)
        s += 1
      end
    end

    private def spawn_pipe_head(slot : Int32) : Bool
      # Guarantee room for start cap + at least 1 segment + end cap before spawning a new pipe
      return false if @vert_count + JNT_VERTS * 2 + SEG_VERTS > Config::MAX_VERTS
      return false if @tri_count + JNT_TRIS * 2 + SEG_TRIS > Config::MAX_TRIS

      tries = 0
      while tries < 32
        gx = 1 + (@rng.next_u32 % (Config::GRID_X - 2).to_u32).to_i32
        gy = 1 + (@rng.next_u32 % (Config::GRID_Y - 2).to_u32).to_i32
        gz = 1 + (@rng.next_u32 % (Config::GRID_Z - 2).to_u32).to_i32
        ci = cell_index(gx, gy, gz)
        if @occ[ci] == 0
          open_cnt = gather_open_neighbors(gx, gy, gz)
          if open_cnt > 0
            cid = next_pipe_color
            init_d = @open_dirs[(@rng.next_u32 % open_cnt.to_u32).to_i32]
            @occ[ci] = cid + 1
            @head_x[slot] = gx
            @head_y[slot] = gy
            @head_z[slot] = gz
            @head_dir[slot] = init_d
            @head_col[slot] = cid
            @head_alive[slot] = 1
            @head_steps[slot] = 0
            append_joint(gx, gy, gz, cid, Config::JOINT_RADIUS)
            return true
          end
        end
        tries += 1
      end
      false
    end

    private def step_pipe_head(slot : Int32)
      return if @head_alive[slot] == 0
      gx = @head_x[slot]; gy = @head_y[slot]; gz = @head_z[slot]
      cur_d = @head_dir[slot]
      cid = @head_col[slot]
      steps = @head_steps[slot]

      # Ensure atomic mesh headroom for potential valve/elbow + segment + future end cap
      if @vert_count + JNT_VERTS * 2 + SEG_VERTS * 2 > Config::MAX_VERTS ||
         @tri_count + JNT_TRIS * 2 + SEG_TRIS * 2 > Config::MAX_TRIS
        if steps > 0
          append_joint(gx, gy, gz, cid, Config::JOINT_RADIUS)
        end
        @head_alive[slot] = 0
        return
      end

      # Step 0 always tries to exit straight along `cur_d` from the start cap; later steps have 70% straight, 30% turn
      want_turn = steps > 0 && ((@rng.next_u32 % 100_u32) < 30_u32)
      chosen_d = -1

      if !want_turn
        nx = gx + dir_dx(cur_d); ny = gy + dir_dy(cur_d); nz = gz + dir_dz(cur_d)
        if in_bounds?(nx, ny, nz) && @occ[cell_index(nx, ny, nz)] == 0
          chosen_d = cur_d
        end
      end

      if chosen_d < 0
        # Prefer 90-degree turns perpendicular to cur_d (exclude 180-deg reverse which is already occupied)
        open_cnt = gather_open_neighbors(gx, gy, gz)
        if open_cnt > 0
          chosen_d = @open_dirs[(@rng.next_u32 % open_cnt.to_u32).to_i32]
        end
      end

      if chosen_d < 0
        # Dead end: cap with ball joint in the pipe's exact color `cid` (unless still at cell 0 which already has start cap)
        if steps > 0
          append_joint(gx, gy, gz, cid, Config::JOINT_RADIUS)
        end
        @head_alive[slot] = 0
        if @vert_count < Config::RESET_VERTS && @tri_count < Config::RESET_TRIS
          spawn_pipe_head(slot)
        end
        return
      end

      # Emit elbow ball joint (or rare same-color flange valve) ONLY when turning after at least 1 segment!
      if steps > 0 && chosen_d != cur_d
        if (@total_joints % 15 == 14)
          append_flange_valve(gx, gy, gz, chosen_d, cid)
        else
          append_joint(gx, gy, gz, cid, Config::JOINT_RADIUS)
        end
      end

      append_segment(gx, gy, gz, chosen_d, cid)
      nx = gx + dir_dx(chosen_d); ny = gy + dir_dy(chosen_d); nz = gz + dir_dz(chosen_d)
      @occ[cell_index(nx, ny, nz)] = cid + 1
      @head_x[slot] = nx; @head_y[slot] = ny; @head_z[slot] = nz
      @head_dir[slot] = chosen_d
      @head_steps[slot] = steps + 1
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1

      pad = Citrine.player(0)
      lx = pad.analog_x
      ly = pad.analog_y
      if lx.abs > 0.15_f32
        @cam_angle += lx * 0.045_f32
      else
        @cam_angle += 0.0095_f32
      end
      if ly.abs > 0.15_f32
        @cam_height -= ly * 0.14_f32
        @cam_height = -6.0_f32 if @cam_height < -6.0_f32
        @cam_height = 9.0_f32 if @cam_height > 9.0_f32
      end

      if pad.button_pressed?(Button::Cross)
        s = 0
        while s < Config::MAX_PIPES
          if @head_alive[s] == 0
            spawn_pipe_head(s)
            break
          end
          s += 1
        end
      end
      if pad.button_pressed?(Button::Triangle)
        @style_mode = (@style_mode + 1) % 3
        @batch_desc[7] = @style_mode == 1 ? 3_u32 : 5_u32 # Wireframe+Cull vs Gouraud+Cull
      end
      if pad.button_pressed?(Button::Circle)
        reset_lattice(reharvest_hw: true)
      end
      if pad.button_pressed?(Button::Select)
        @show_hud = !@show_hud
      end

      any_alive = false
      s = 0
      while s < Config::MAX_PIPES
        any_alive = true if @head_alive[s] != 0
        s += 1
      end

      # Grow pipes incrementally or pause & reset when sculpture is lush & full (or all heads boxed in)
      if !any_alive || @vert_count >= Config::RESET_VERTS || @tri_count >= Config::RESET_TRIS
        @reset_timer += 1
        if @reset_timer >= Config::RESET_PAUSE
          reset_lattice(reharvest_hw: true)
        end
      else
        @grow_cd -= 1
        if @grow_cd <= 0
          @grow_cd = Config::GROW_INTERVAL
          s = 0
          while s < @active_target_pipes
            step_pipe_head(s)
            s += 1
          end
        end
      end

      @batch_desc[0] = @vert_count.to_u32
      @batch_desc[1] = @tri_count.to_u32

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
            Citrine.make_vm_context(:pipes_telemetry) do
              msg = "[SOAK] FRAME=#{tick} VERTS=#{@vert_count} TRIS=#{@tri_count} SEGS=#{@total_segments} JNTS=#{@total_joints} RESETS=#{@total_resets} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @vx.free; @vy.free; @vz.free; @vcol.free; @vidx.free; @batch_desc.free
      @occ.free; @head_x.free; @head_y.free; @head_z.free; @head_dir.free
      @head_col.free; @head_alive.free; @head_steps.free
      @color_perm.free; @open_dirs.free
      @ring_cos.free; @ring_sin.free; @jnt_x.free; @jnt_y.free; @jnt_z.free; @jnt_idx.free
    end
  end
end
