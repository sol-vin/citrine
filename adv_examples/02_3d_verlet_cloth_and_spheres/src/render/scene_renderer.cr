# Hardware Z-Buffered Gouraud-Shaded 3D Renderer & Telemetry HUD for Cloth + Spheres
# Submits the entire 196-node cloth (338 Gouraud tris) and 17 shaded spheres (544 Gouraud tris)
# via 2 zero-allocation `Citrine.draw_batch_3d` calls directly into UCAB GIF DMA!

require "citrine"
require "citrine/draw3d"
require "../config"
require "../sim/cloth_world"

module Cloth3DSim
  class SceneRenderer
    BG_COLOR   = Color.new(10_u8, 14_u8, 24_u8, 255_u8)
    HEADER_BG  = Color.new(18_u8, 26_u8, 44_u8, 255_u8)
    HUD_BG     = Color.new(14_u8, 20_u8, 34_u8, 255_u8)
    HUD_BORDER = Color.new(66_u8, 96_u8, 138_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    # Low-poly UV sphere template: 5 rings x 8 slices -> 26 verts, 48 tris per sphere
    SPHERE_RINGS  = 5
    SPHERE_SLICES = 8
    VERTS_PER_SPH = 2 + (SPHERE_RINGS - 2) * SPHERE_SLICES                     # 26
    TRIS_PER_SPH  = SPHERE_SLICES * 2 + (SPHERE_RINGS - 3) * SPHERE_SLICES * 2 # 48
    MAX_SPHERES   = Config::SPHERE_COUNT + 1                                   # 16 falling + 1 central metallic pedestal

    @cloth_col : Pointer(UInt32)
    @cloth_idx : Pointer(Int32)
    @cloth_tri_count : Int32
    @cloth_batch : Pointer(UInt32)

    # Unit sphere template normals/positions
    @tpl_x : Pointer(Float32)
    @tpl_y : Pointer(Float32)
    @tpl_z : Pointer(Float32)
    @tpl_idx : Pointer(Int32)

    # Combined dynamic sphere batch buffer
    @sph_vx : Pointer(Float32)
    @sph_vy : Pointer(Float32)
    @sph_vz : Pointer(Float32)
    @sph_col : Pointer(UInt32)
    @sph_idx : Pointer(Int32)
    @sph_batch : Pointer(UInt32)

    @cam : Camera3D
    @freed : Bool

    def initialize(world : ClothWorld)
      @freed = false
      @cam = Camera3D.new(
        position: Vector3.new(9.5_f32, 4.4_f32, 9.5_f32),
        target: Vector3.new(0.0_f32, 0.2_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )

      # 1. Cloth batch buffers (references world.cx/cy/cz directly -> zero copy!)
      w = Config::CLOTH_W
      h = Config::CLOTH_H
      @cloth_tri_count = (w - 1) * (h - 1) * 2
      @cloth_col = Pointer(UInt32).malloc(Config::CLOTH_NODES, 0x80FFFFFF_u32)
      @cloth_idx = Pointer(Int32).malloc(@cloth_tri_count * 3, 0)
      k = 0
      r = 0
      while r < h - 1
        c = 0
        while c < w - 1
          i0 = r * w + c
          i1 = i0 + 1
          i2 = i0 + w
          i3 = i2 + 1
          @cloth_idx[k] = i0; @cloth_idx[k + 1] = i2; @cloth_idx[k + 2] = i1; k += 3
          @cloth_idx[k] = i1; @cloth_idx[k + 1] = i2; @cloth_idx[k + 2] = i3; k += 3
          c += 1
        end
        r += 1
      end

      @cloth_batch = Pointer(UInt32).malloc(8, 0_u32)
      @cloth_batch[0] = Config::CLOTH_NODES.to_u32
      @cloth_batch[1] = @cloth_tri_count.to_u32
      @cloth_batch[2] = (world.cx.address & 0xFFFFFFFF_u32).to_u32
      @cloth_batch[3] = (world.cy.address & 0xFFFFFFFF_u32).to_u32
      @cloth_batch[4] = (world.cz.address & 0xFFFFFFFF_u32).to_u32
      @cloth_batch[5] = (@cloth_col.address & 0xFFFFFFFF_u32).to_u32
      @cloth_batch[6] = (@cloth_idx.address & 0xFFFFFFFF_u32).to_u32
      @cloth_batch[7] = 4_u32 # double-sided Gouraud (IIP=1, cull=0 so underside of cloth renders!)

      # 2. Precompute unit sphere template & allocate dynamic sphere batch
      @tpl_x = Pointer(Float32).malloc(VERTS_PER_SPH, 0.0_f32)
      @tpl_y = Pointer(Float32).malloc(VERTS_PER_SPH, 0.0_f32)
      @tpl_z = Pointer(Float32).malloc(VERTS_PER_SPH, 0.0_f32)
      @tpl_idx = Pointer(Int32).malloc(TRIS_PER_SPH * 3, 0)
      build_unit_sphere

      max_v = MAX_SPHERES * VERTS_PER_SPH
      max_t = MAX_SPHERES * TRIS_PER_SPH
      @sph_vx = Pointer(Float32).malloc(max_v, 0.0_f32)
      @sph_vy = Pointer(Float32).malloc(max_v, 0.0_f32)
      @sph_vz = Pointer(Float32).malloc(max_v, 0.0_f32)
      @sph_col = Pointer(UInt32).malloc(max_v, 0x80FFFFFF_u32)
      @sph_idx = Pointer(Int32).malloc(max_t * 3, 0)
      @sph_batch = Pointer(UInt32).malloc(8, 0_u32)
      @sph_batch[2] = (@sph_vx.address & 0xFFFFFFFF_u32).to_u32
      @sph_batch[3] = (@sph_vy.address & 0xFFFFFFFF_u32).to_u32
      @sph_batch[4] = (@sph_vz.address & 0xFFFFFFFF_u32).to_u32
      @sph_batch[5] = (@sph_col.address & 0xFFFFFFFF_u32).to_u32
      @sph_batch[6] = (@sph_idx.address & 0xFFFFFFFF_u32).to_u32
      @sph_batch[7] = 5_u32 # Gouraud (4) + Backface Cull (1)
    end

    private def build_unit_sphere
      pi = 3.14159265_f32
      # Top pole (0), bottom pole (1), intermediate rings (2..25)
      @tpl_x[0] = 0.0_f32; @tpl_y[0] = 1.0_f32; @tpl_z[0] = 0.0_f32
      @tpl_x[1] = 0.0_f32; @tpl_y[1] = -1.0_f32; @tpl_z[1] = 0.0_f32

      v = 2
      ri = 1
      while ri < SPHERE_RINGS - 1
        phi = pi * ri.to_f32 / (SPHERE_RINGS - 1).to_f32
        sp = Math.sin(phi)
        cp = Math.cos(phi)
        si = 0
        while si < SPHERE_SLICES
          theta = 2.0_f32 * pi * si.to_f32 / SPHERE_SLICES.to_f32
          @tpl_x[v] = sp * Math.cos(theta)
          @tpl_y[v] = cp
          @tpl_z[v] = sp * Math.sin(theta)
          v += 1
          si += 1
        end
        ri += 1
      end

      ti = 0
      # Top cap (CCW looking from outside)
      si = 0
      while si < SPHERE_SLICES
        n_si = (si + 1) % SPHERE_SLICES
        @tpl_idx[ti] = 0; @tpl_idx[ti + 1] = 2 + n_si; @tpl_idx[ti + 2] = 2 + si; ti += 3
        si += 1
      end
      # Middle bands
      ri = 0
      while ri < SPHERE_RINGS - 3
        b0 = 2 + ri * SPHERE_SLICES
        b1 = b0 + SPHERE_SLICES
        si = 0
        while si < SPHERE_SLICES
          n_si = (si + 1) % SPHERE_SLICES
          @tpl_idx[ti] = b0 + si; @tpl_idx[ti + 1] = b0 + n_si; @tpl_idx[ti + 2] = b1 + si; ti += 3
          @tpl_idx[ti] = b0 + n_si; @tpl_idx[ti + 1] = b1 + n_si; @tpl_idx[ti + 2] = b1 + si; ti += 3
          si += 1
        end
        ri += 1
      end
      # Bottom cap
      bot_ring = 2 + (SPHERE_RINGS - 3) * SPHERE_SLICES
      si = 0
      while si < SPHERE_SLICES
        n_si = (si + 1) % SPHERE_SLICES
        @tpl_idx[ti] = 1; @tpl_idx[ti + 1] = bot_ring + si; @tpl_idx[ti + 2] = bot_ring + n_si; ti += 3
        si += 1
      end
    end

    # Computes smooth per-vertex Gouraud directional lighting across the 14x14 cloth surface
    private def shade_cloth(world : ClothWorld)
      w = Config::CLOTH_W
      h = Config::CLOTH_H
      px = world.cx; py = world.cy; pz = world.cz
      pcol = @cloth_col
      # Normalized key light direction (0.55, 0.72, 0.42)
      lx = 0.55_f32; ly = 0.72_f32; lz = 0.42_f32

      r = 0
      while r < h
        r_up = r > 0 ? r - 1 : 0
        r_dn = r < h - 1 ? r + 1 : h - 1
        c = 0
        while c < w
          c_lt = c > 0 ? c - 1 : 0
          c_rt = c < w - 1 ? c + 1 : w - 1
          idx = r * w + c

          i_lt = r * w + c_lt; i_rt = r * w + c_rt
          i_up = r_up * w + c; i_dn = r_dn * w + c

          tx = px[i_rt] - px[i_lt]; ty = py[i_rt] - py[i_lt]; tz = pz[i_rt] - pz[i_lt]
          bx = px[i_dn] - px[i_up]; by = py[i_dn] - py[i_up]; bz = pz[i_dn] - pz[i_up]

          # Cross product normal (b x t -> +Y upward)
          nx = by * tz - bz * ty
          ny = bz * tx - bx * tz
          nz = bx * ty - by * tx
          n2 = nx * nx + ny * ny + nz * nz
          if n2 > 0.00001_f32
            inv_n = 1.0_f32 / Math.sqrt(n2)
            ndotl = (nx * lx + ny * ly + nz * lz) * inv_n
          else
            ndotl = 0.7_f32
          end

          # Two-sided silk shading: brighten both faces smoothly
          lit = ndotl.abs * 0.78_f32 + 0.26_f32
          lit = 1.0_f32 if lit > 1.0_f32

          # Subtle woven checkerboard fabric color (cyan-blue + royal indigo + gold border trim)
          is_edge = (r == 0 || r == h - 1 || c == 0 || c == w - 1)
          if is_edge
            br = 245.0_f32; bg = 195.0_f32; bb = 65.0_f32
          elsif ((r // 2 + c // 2) & 1) == 0
            br = 58.0_f32; bg = 198.0_f32; bb = 250.0_f32
          else
            br = 96.0_f32; bg = 116.0_f32; bb = 242.0_f32
          end

          cr = (br * lit).to_i32
          cg = (bg * lit).to_i32
          cb = (bb * lit).to_i32
          cr = 255 if cr > 255; cg = 255 if cg > 255; cb = 255 if cb > 255
          pcol[idx] = (0x80_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
          c += 1
        end
        r += 1
      end
    end

    private def append_sphere(
      v_off : Int32,
      t_off : Int32,
      cx : Float32,
      cy : Float32,
      cz : Float32,
      rad : Float32,
      base_r : Float32,
      base_g : Float32,
      base_b : Float32,
    )
      tx = @tpl_x; ty = @tpl_y; tz = @tpl_z
      vx = @sph_vx; vy = @sph_vy; vz = @sph_vz; vc = @sph_col
      lx = 0.55_f32; ly = 0.72_f32; lz = 0.42_f32

      vi = 0
      while vi < VERTS_PER_SPH
        nx = tx[vi]; ny = ty[vi]; nz = tz[vi]
        dst = v_off + vi
        vx[dst] = cx + nx * rad
        vy[dst] = cy + ny * rad
        vz[dst] = cz + nz * rad

        ndotl = nx * lx + ny * ly + nz * lz
        lit = ndotl > 0.0_f32 ? (0.24_f32 + ndotl * 0.76_f32) : (0.24_f32 + ndotl * 0.12_f32)
        lit = 0.14_f32 if lit < 0.14_f32
        # Soft specular highlight on bright top face
        spec = ndotl > 0.72_f32 ? ((ndotl - 0.72_f32) * 260.0_f32) : 0.0_f32
        cr = (base_r * lit + spec).to_i32
        cg = (base_g * lit + spec).to_i32
        cb = (base_b * lit + spec).to_i32
        cr = 255 if cr > 255; cg = 255 if cg > 255; cb = 255 if cb > 255
        vc[dst] = (0x80_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
        vi += 1
      end

      tidx = @tpl_idx; sidx = @sph_idx
      ti = 0
      total_i = TRIS_PER_SPH * 3
      base_ti = t_off * 3
      while ti < total_i
        sidx[base_ti + ti] = tidx[ti] + v_off
        ti += 1
      end
    end

    def draw(world : ClothWorld)
      # Update orbiting 3D camera (framed generously around cloth + pedestal)
      cam_r = 9.6_f32
      @cam.position.x = Math.sin(world.cam_angle) * cam_r
      @cam.position.y = world.cam_height
      @cam.position.z = Math.cos(world.cam_angle) * cam_r

      Citrine.clear_background(BG_COLOR)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)

      # 1. Stage floor grid (y = -3.65 via draw_grid at y=0, plus shaded cloth & spheres)
      # Shade & submit 3D cloth mesh (338 Gouraud Z-buffered triangles!)
      shade_cloth(world)
      Citrine.draw_batch_3d(@cloth_batch)

      # 2. Pack central golden pedestal sphere + all active falling 3D spheres into 1 batch
      v_off = 0
      t_off = 0
      append_sphere(v_off, t_off, 0.0_f32, Config::PEDESTAL_Y, 0.0_f32, Config::PEDESTAL_R, 235.0_f32, 178.0_f32, 52.0_f32)
      v_off += VERTS_PER_SPH
      t_off += TRIS_PER_SPH

      sc = Config::SPHERE_COUNT
      sa = world.s_active; sx = world.sx; sy = world.sy; sz = world.sz; sr = world.sr; scol = world.s_col
      i = 0
      while i < sc
        if sa[i] != 0
          cid = scol[i]
          if cid == 0
            br = 245.0_f32; bg = 88.0_f32; bb = 115.0_f32
          elsif cid == 1
            br = 80.0_f32; bg = 235.0_f32; bb = 165.0_f32
          elsif cid == 2
            br = 250.0_f32; bg = 160.0_f32; bb = 55.0_f32
          elsif cid == 3
            br = 190.0_f32; bg = 115.0_f32; bb = 255.0_f32
          elsif cid == 4
            br = 72.0_f32; bg = 200.0_f32; bb = 255.0_f32
          else
            br = 250.0_f32; bg = 225.0_f32; bb = 90.0_f32
          end
          append_sphere(v_off, t_off, sx[i], sy[i], sz[i], sr[i], br, bg, bb)
          v_off += VERTS_PER_SPH
          t_off += TRIS_PER_SPH
        end
        i += 1
      end

      @sph_batch[0] = v_off.to_u32
      @sph_batch[1] = t_off.to_u32
      Citrine.draw_batch_3d(@sph_batch)

      Citrine.end_mode_3d

      # 2D Zero-Churn Telemetry HUD Overlay
      draw_hud(world)
    end

    private def draw_hud(world : ClothWorld)
      clk = world.clock
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      Citrine.draw_text("CITRINE PS2 // 3D VERLET CLOTH & SPHERES (VU0)", 14, 7, 11, Color::White)

      # Top-right real-time hardware wall clock & EE load card
      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)
      hh = clk.hours; mm = clk.minutes; ss = clk.seconds
      h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)
      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      # Bottom-left telemetry card
      Citrine.draw_rectangle(10, 368, 250, 70, HUD_BORDER)
      Citrine.draw_rectangle(12, 370, 246, 66, HUD_BG)
      mode_lbl = world.pin_mode == 0 ? "HAMMOCK" : (world.pin_mode == 1 ? "BRIDGE" : "CURTAIN")
      Citrine.draw_text("CLOTH #{Config::CLOTH_NODES}N #{world.cons_count}C  MODE #{mode_lbl}", 18, 376, 10, Color::White)
      Citrine.draw_text("SPH #{world.active_spheres}/#{Config::SPHERE_COUNT} SPN #{world.total_spawned} DEL #{world.total_despawned}", 18, 394, 10, Color::Green)
      c_col = world.canaries_ok ? Color::Cyan : Color::Red
      c_lbl = world.canaries_ok ? "5/5 OK" : "FAULT"
      Citrine.draw_text("F #{world.frame_count} HEAP #{world.last_live_bytes // 1024}KB CANARY #{c_lbl}", 18, 412, 10, c_col)
    end

    def free
      return if @freed
      @freed = true
      @cloth_col.free; @cloth_idx.free; @cloth_batch.free
      @tpl_x.free; @tpl_y.free; @tpl_z.free; @tpl_idx.free
      @sph_vx.free; @sph_vy.free; @sph_vz.free; @sph_col.free; @sph_idx.free; @sph_batch.free
    end
  end
end
