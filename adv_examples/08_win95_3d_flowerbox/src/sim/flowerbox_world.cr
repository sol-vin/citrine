# Classic Windows 95 / NT OpenGL "3D FlowerBox" Morphing Harmonic Simulation
# Subdivides a 3D cube into 486 vertices & 768 Gouraud Z-buffered triangles,
# continuously morphing between Cube -> Sphere -> Blooming 8-Corner FlowerBox ->
# 6-Petal Starburst & Twisted Lotus, recomputing analytical tangent-cross normals
# and Blinn-Phong metallic specular shading every frame with 0 heap allocations!

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"

module FlowerBoxSim
  class FlowerBoxWorld
    getter mesh_vx : Pointer(Float32)
    getter mesh_vy : Pointer(Float32)
    getter mesh_vz : Pointer(Float32)
    getter mesh_col : Pointer(UInt32)
    getter mesh_idx : Pointer(Int32)
    getter mesh_desc : Pointer(UInt32)

    getter clock : SimClock
    getter frame_count : Int32
    getter initial_seed : UInt32
    getter shape_mode : Int32   # 0: Classic FlowerBox, 1: Octa-Spikes, 2: Lotus Twist, 3: Diamond Bloom
    getter palette_mode : Int32 # 0: Win95 RGBCMY, 1: Iridescent Chrome, 2: Citrine Gold & Ruby
    getter morph_val : Float32
    getter wireframe : Bool
    getter show_hud : Bool

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    # Base cube coordinates, unit sphere directions, & cube radial excess `(r_cube - 1.0)`
    @base_cx : Pointer(Float32)
    @base_cy : Pointer(Float32)
    @base_cz : Pointer(Float32)
    @unit_ux : Pointer(Float32)
    @unit_uy : Pointer(Float32)
    @unit_uz : Pointer(Float32)
    @cube_r : Pointer(Float32)

    # Local pre-rotation deformed positions for exact finite-difference surface normals
    @loc_x : Pointer(Float32)
    @loc_y : Pointer(Float32)
    @loc_z : Pointer(Float32)

    @rot_x : Float32
    @rot_y : Float32
    @rot_z : Float32
    @vel_rx : Float32
    @vel_ry : Float32
    @vel_rz : Float32
    @morph_phase : Float32
    @shape_timer : Int32

    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      hw_seed = seed != 0_u32 ? seed : (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles)
      hw_seed = 0xF10E2B08_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      tv = Config::TOTAL_VERTS
      @mesh_vx = Pointer(Float32).malloc(tv, 0.0_f32)
      @mesh_vy = Pointer(Float32).malloc(tv, 0.0_f32)
      @mesh_vz = Pointer(Float32).malloc(tv, 0.0_f32)
      @mesh_col = Pointer(UInt32).malloc(tv, 0x80FFFFFF_u32)
      @mesh_idx = Pointer(Int32).malloc(Config::TOTAL_TRIS * 3, 0)
      @mesh_desc = Pointer(UInt32).malloc(8, 0_u32)

      @base_cx = Pointer(Float32).malloc(tv, 0.0_f32)
      @base_cy = Pointer(Float32).malloc(tv, 0.0_f32)
      @base_cz = Pointer(Float32).malloc(tv, 0.0_f32)
      @unit_ux = Pointer(Float32).malloc(tv, 0.0_f32)
      @unit_uy = Pointer(Float32).malloc(tv, 0.0_f32)
      @unit_uz = Pointer(Float32).malloc(tv, 1.0_f32)
      @cube_r = Pointer(Float32).malloc(tv, 1.0_f32)

      @loc_x = Pointer(Float32).malloc(tv, 0.0_f32)
      @loc_y = Pointer(Float32).malloc(tv, 0.0_f32)
      @loc_z = Pointer(Float32).malloc(tv, 0.0_f32)

      @clock = SimClock.new
      @frame_count = 0
      @shape_mode = @rng.next_int(0, 3)
      @palette_mode = @rng.next_int(0, 2)
      @morph_phase = @rng.next_f32 * 6.28318_f32
      @morph_val = 0.0_f32
      @rot_x = @rng.next_f32 * 6.28318_f32
      @rot_y = @rng.next_f32 * 6.28318_f32
      @rot_z = @rng.next_f32 * 6.28318_f32
      @vel_rx = 0.017_f32 + @rng.next_f32 * 0.010_f32
      @vel_ry = 0.023_f32 + @rng.next_f32 * 0.011_f32
      @vel_rz = 0.013_f32 + @rng.next_f32 * 0.008_f32
      @shape_timer = 0
      @wireframe = false
      @show_hud = true

      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(8)
      @freed = false

      init_subdivided_cube
      deform_and_shade_mesh
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def init_subdivided_cube
      stride = Config::FACE_STRIDE
      div_f = Config::GRID_DIV.to_f32
      ti = 0

      f = 0
      while f < Config::NUM_FACES
        f_base = f * Config::VERTS_PER_FACE
        iv = 0
        while iv <= Config::GRID_DIV
          v = (iv.to_f32 / div_f) * 2.0_f32 - 1.0_f32
          iu = 0
          while iu <= Config::GRID_DIV
            u = (iu.to_f32 / div_f) * 2.0_f32 - 1.0_f32

            # Parameterize each face so dP/du x dP/dv ALWAYS points strictly outward!
            cx = 0.0_f32; cy = 0.0_f32; cz = 0.0_f32
            if f == 0
              cx = u; cy = v; cz = 1.0_f32
            elsif f == 1
              cx = -u; cy = v; cz = -1.0_f32
            elsif f == 2
              cx = 1.0_f32; cy = v; cz = -u
            elsif f == 3
              cx = -1.0_f32; cy = v; cz = u
            elsif f == 4
              cx = u; cy = 1.0_f32; cz = -v
            else
              cx = u; cy = -1.0_f32; cz = v
            end

            idx = f_base + iv * stride + iu
            @base_cx[idx] = cx
            @base_cy[idx] = cy
            @base_cz[idx] = cz
            rc = Math.sqrt(cx * cx + cy * cy + cz * cz)
            @cube_r[idx] = rc
            inv_r = 1.0_f32 / rc
            @unit_ux[idx] = cx * inv_r
            @unit_uy[idx] = cy * inv_r
            @unit_uz[idx] = cz * inv_r
            iu += 1
          end
          iv += 1
        end

        iv = 0
        while iv < Config::GRID_DIV
          iu = 0
          while iu < Config::GRID_DIV
            a = f_base + iv * stride + iu
            b = a + 1
            c = a + stride
            d = c + 1
            @mesh_idx[ti] = a; @mesh_idx[ti + 1] = b; @mesh_idx[ti + 2] = d
            @mesh_idx[ti + 3] = a; @mesh_idx[ti + 4] = d; @mesh_idx[ti + 5] = c
            ti += 6
            iu += 1
          end
          iv += 1
        end
        f += 1
      end

      @mesh_desc[0] = Config::TOTAL_VERTS.to_u32
      @mesh_desc[1] = Config::TOTAL_TRIS.to_u32
      @mesh_desc[2] = @mesh_vx.address.to_u32
      @mesh_desc[3] = @mesh_vy.address.to_u32
      @mesh_desc[4] = @mesh_vz.address.to_u32
      @mesh_desc[5] = @mesh_col.address.to_u32
      @mesh_desc[6] = @mesh_idx.address.to_u32
      @mesh_desc[7] = 4_u32 # Gouraud Z-buffered
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      @shape_timer += 1

      if Citrine.button_pressed?(0, Button::Select)
        @show_hud = !@show_hud
      end
      if Citrine.button_pressed?(0, Button::Triangle)
        @shape_mode = (@shape_mode + 1) & 3
        @shape_timer = 0
      end
      if Citrine.button_pressed?(0, Button::Circle)
        @palette_mode = (@palette_mode + 1) % 3
      end
      if Citrine.button_pressed?(0, Button::Square)
        @wireframe = !@wireframe
        @mesh_desc[7] = @wireframe ? 6_u32 : 4_u32
      end

      if @shape_timer >= Config::SHAPE_CYCLE_FRAMES
        @shape_timer = 0
        @shape_mode = (@shape_mode + 1) & 3
      end

      lx = Citrine.get_analog(0, 0)
      ly = Citrine.get_analog(0, 1)
      lx = 0.0_f32 if lx.abs < 0.12_f32
      ly = 0.0_f32 if ly.abs < 0.12_f32

      spd_mult = Citrine.button_down?(0, Button::Cross) ? 2.4_f32 : 1.0_f32
      @morph_phase += 0.028_f32 * spd_mult
      @rot_x += @vel_rx + ly * 0.045_f32
      @rot_y += @vel_ry + lx * 0.045_f32
      @rot_z += @vel_rz

      deform_and_shade_mesh

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
        Citrine.yield
      end
    end

    private def pack_col(r : Int32, g : Int32, b : Int32) : UInt32
      cr = r < 0 ? 0 : (r > 255 ? 255 : r)
      cg = g < 0 ? 0 : (g > 255 ? 255 : g)
      cb = b < 0 ? 0 : (b > 255 ? 255 : b)
      0x80000000_u32 | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
    end

    private def deform_and_shade_mesh
      # Classic Windows 95 FlowerBox morph formula:
      # `m` sweeps smoothly across [-1.15 .. +2.15]:
      #   m = 0.0  -> crisp 3D Cube (`R = r_cube`)
      #   m = 1.0  -> smooth 3D Sphere (`R = 1.36`)
      #   m = 2.15 -> blooming 6-Face Petal Flower (corners pinch in, 6 face domes bloom out!)
      #   m = -1.1 -> inverted 8-Corner Starburst Flower (8 corners shoot out into glowing petals!)
      s1 = Math.sin(@morph_phase)
      @morph_val = 0.52_f32 + s1 * 1.62_f32
      m = @morph_val
      twist = @shape_mode == 2 ? (Math.sin(@morph_phase * 0.7_f32) * 0.85_f32) : 0.0_f32

      # Pass 1: Compute deformed local 3D surface positions
      i = 0
      while i < Config::TOTAL_VERTS
        ux = @unit_ux[i]
        uy = @unit_uy[i]
        uz = @unit_uz[i]
        rc = @cube_r[i] # 1.0 at face centers, 1.414 at edges, 1.732 at cube corners

        # Base Win95 FlowerBox radial interpolation between r_cube and constant sphere radius
        rad = rc * (1.0_f32 - m) + 1.34_f32 * m

        if @shape_mode == 1
          # Octa-Harmonic Sea-Urchin Starburst lobes (`ux^2 * uy^2 * uz^2` & `ux^4 + uy^4 + uz^4`)
          u2 = ux * ux; v2 = uy * uy; w2 = uz * uz
          lobe = (u2 * u2 + v2 * v2 + w2 * w2) - 0.55_f32
          rad += lobe * s1 * 0.82_f32
        elsif @shape_mode == 2
          # Lotus Petal Bloom + Torsion Twist around Y axis!
          lobe = (ux * ux - uz * uz) * (1.0_f32 - uy * uy)
          rad += lobe * s1 * 0.72_f32
        elsif @shape_mode == 3
          # 12-Edge Crystalline Diamond Petals
          u2 = ux * ux; v2 = uy * uy; w2 = uz * uz
          edge_lobe = (u2 * v2 + v2 * w2 + w2 * u2) * 3.2_f32 - 0.48_f32
          rad += edge_lobe * s1 * 0.85_f32
        end

        rad = 0.24_f32 if rad < 0.24_f32
        lx = ux * rad
        ly = uy * rad
        lz = uz * rad

        if twist.abs > 0.001_f32
          ang = ly * twist
          ca = Math.cos(ang); sa = Math.sin(ang)
          tx = lx * ca - lz * sa
          tz = lx * sa + lz * ca
          lx = tx; lz = tz
        end

        @loc_x[i] = lx
        @loc_y[i] = ly
        @loc_z[i] = lz
        i += 1
      end

      # Precompute 3-axis rotation matrix R = Rz * Ry * Rx
      cx = Math.cos(@rot_x); sx = Math.sin(@rot_x)
      cy = Math.cos(@rot_y); sy = Math.sin(@rot_y)
      cz = Math.cos(@rot_z); sz = Math.sin(@rot_z)

      r00 = cz * cy
      r01 = cz * sy * sx - sz * cx
      r02 = cz * sy * cx + sz * sx
      r10 = sz * cy
      r11 = sz * sy * sx + cz * cx
      r12 = sz * sy * cx - cz * sx
      r20 = -sy
      r21 = cy * sx
      r22 = cy * cx

      # Key light L = normalize(-0.52, +0.64, -0.56), Halfway vector H for camera at (0, 0, -6.2) looking +Z
      # Camera looks along +Z from z = -6.2 -> view vector V to camera is (0, 0, -1),
      # so H = normalize(L + (0, 0, -1)) = normalize(-0.52, 0.64, -1.56) -> (-0.294, 0.362, -0.885)
      key_x = -0.52_f32; key_y = 0.64_f32; key_z = -0.56_f32
      hx = -0.294_f32; hy = 0.362_f32; hz = -0.885_f32

      stride = Config::FACE_STRIDE
      max_g = Config::GRID_DIV

      # Pass 2: Finite-difference analytical normals dP/du x dP/dv, world rotation, & Blinn-Phong Gouraud shading
      f = 0
      while f < Config::NUM_FACES
        f_base = f * Config::VERTS_PER_FACE
        # Classic Win95 OpenGL 6-face RGBCMY base colors
        br = 220; bg = 220; bb = 230
        if @palette_mode == 0
          if f == 0
            br = 238; bg = 54; bb = 62 # Crimson Red
          elsif f == 1
            br = 48; bg = 212; bb = 92 # Emerald Green
          elsif f == 2
            br = 56; bg = 122; bb = 248 # Cobalt Blue
          elsif f == 3
            br = 248; bg = 204; bb = 44 # Golden Yellow
          elsif f == 4
            br = 46; bg = 222; bb = 236 # Electric Cyan
          else
            br = 228; bg = 64; bb = 216 # Vivid Magenta
          end
        end

        iv = 0
        while iv <= max_g
          iv0 = iv > 0 ? iv - 1 : 0
          iv1 = iv < max_g ? iv + 1 : max_g
          iu = 0
          while iu <= max_g
            iu0 = iu > 0 ? iu - 1 : 0
            iu1 = iu < max_g ? iu + 1 : max_g

            idx = f_base + iv * stride + iu
            i_u0 = f_base + iv * stride + iu0
            i_u1 = f_base + iv * stride + iu1
            i_v0 = f_base + iv0 * stride + iu
            i_v1 = f_base + iv1 * stride + iu

            # Surface tangents T_u and T_v
            tux = @loc_x[i_u1] - @loc_x[i_u0]
            tuy = @loc_y[i_u1] - @loc_y[i_u0]
            tuz = @loc_z[i_u1] - @loc_z[i_u0]

            tvx = @loc_x[i_v1] - @loc_x[i_v0]
            tvy = @loc_y[i_v1] - @loc_y[i_v0]
            tvz = @loc_z[i_v1] - @loc_z[i_v0]

            # Outward local normal N_loc = normalize(T_u x T_v)
            nlx = tuy * tvz - tuz * tvy
            nly = tuz * tvx - tux * tvz
            nlz = tux * tvy - tuy * tvx
            nlen2 = nlx * nlx + nly * nly + nlz * nlz
            if nlen2 > 0.000001_f32
              inv_n = 1.0_f32 / Math.sqrt(nlen2)
              nlx *= inv_n; nly *= inv_n; nlz *= inv_n
            else
              nlx = @unit_ux[idx]; nly = @unit_uy[idx]; nlz = @unit_uz[idx]
            end

            # Rotate position & normal into 3D world space
            px = @loc_x[idx]; py = @loc_y[idx]; pz = @loc_z[idx]
            @mesh_vx[idx] = r00 * px + r01 * py + r02 * pz
            @mesh_vy[idx] = r10 * px + r11 * py + r12 * pz
            @mesh_vz[idx] = r20 * px + r21 * py + r22 * pz

            wnx = r00 * nlx + r01 * nly + r02 * nlz
            wny = r10 * nlx + r11 * nly + r12 * nlz
            wnz = r20 * nlx + r21 * nly + r22 * nlz

            # Flip double-sided normal toward viewer when petal folds invert (`m < -0.4` or `m > 1.8`)
            if wnz > 0.25_f32 && (m > 1.75_f32 || m < -0.45_f32)
              wnx = -wnx; wny = -wny; wnz = -wnz
            end

            diff = wnx * key_x + wny * key_y + wnz * key_z
            diff = 0.0_f32 if diff < 0.0_f32
            # Warm sky/rim fill light from (+0.55, -0.45, +0.40)
            fill = wnx * 0.55_f32 - wny * 0.45_f32 + wnz * 0.40_f32
            fill = 0.0_f32 if fill < 0.0_f32

            ndoth = wnx * hx + wny * hy + wnz * hz
            spec = 0.0_f32
            if ndoth > 0.0_f32
              s2 = ndoth * ndoth
              s4 = s2 * s2
              s8 = s4 * s4
              spec = s8 * s8 # (N . H)^16 glossy OpenGL highlight!
            end

            if @palette_mode == 1
              # Iridescent Chrome environment reflection mapped from world normal!
              cr_base = (142.0_f32 + wnx * 86.0_f32 + wny * 28.0_f32).to_i32
              cg_base = (168.0_f32 + wny * 74.0_f32 - wnz * 22.0_f32).to_i32
              cb_base = (214.0_f32 - wnx * 44.0_f32 - wnz * 36.0_f32).to_i32
            elsif @palette_mode == 2
              # Citrine Gold & Ruby Jewel finish
              jewel = (@cube_r[idx] - 1.0_f32) * 1.35_f32
              cr_base = (242.0_f32 - jewel * 38.0_f32).to_i32
              cg_base = (182.0_f32 - jewel * 118.0_f32).to_i32
              cb_base = (44.0_f32 + jewel * 72.0_f32).to_i32
            else
              cr_base = br; cg_base = bg; cb_base = bb
            end

            lit = 0.22_f32 + diff * 0.78_f32 + fill * 0.22_f32
            sp_i = (spec * 185.0_f32).to_i32
            out_r = (cr_base.to_f32 * lit).to_i32 + sp_i
            out_g = (cg_base.to_f32 * lit).to_i32 + sp_i
            out_b = (cb_base.to_f32 * lit).to_i32 + sp_i
            @mesh_col[idx] = pack_col(out_r, out_g, out_b)

            iu += 1
          end
          iv += 1
        end
        f += 1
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
            Citrine.make_vm_context(:flowerbox_telemetry) do
              msg = "[SOAK] FRAME=#{tick} VERTS=#{Config::TOTAL_VERTS} TRIS=#{Config::TOTAL_TRIS} SHAPE=#{@shape_mode} PAL=#{@palette_mode} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @mesh_vx.free; @mesh_vy.free; @mesh_vz.free; @mesh_col.free; @mesh_idx.free; @mesh_desc.free
      @base_cx.free; @base_cy.free; @base_cz.free
      @unit_ux.free; @unit_uy.free; @unit_uz.free; @cube_r.free
      @loc_x.free; @loc_y.free; @loc_z.free
    end
  end
end
