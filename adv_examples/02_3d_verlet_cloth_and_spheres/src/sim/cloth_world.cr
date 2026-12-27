# 3D Verlet Soft-Body Cloth + Colliding 3D Gravity Spheres Simulation World
# - Cloth integration runs 4-wide on COP2/VU0 Macro Mode (`VU0.verlet_3d_integrate`)
# - Structural & shear stick constraints relax natively (`VU0.verlet_3d_solve_constraints`)
# - Two-way sphere-cloth & sphere-pedestal collisions with zero steady-state heap allocations

require "citrine"
require "citrine/rng"
require "citrine/hardware/vu0"
require "../config"
require "./clock"

module Cloth3DSim
  class ClothWorld
    # Cloth SoA Tier-3 atomic buffers (196 nodes, 16B aligned)
    getter cx : Pointer(Float32)
    getter cy : Pointer(Float32)
    getter cz : Pointer(Float32)
    getter old_x : Pointer(Float32)
    getter old_y : Pointer(Float32)
    getter old_z : Pointer(Float32)
    getter ax : Pointer(Float32)
    getter ay : Pointer(Float32)
    getter az : Pointer(Float32)
    getter pinned : Pointer(Int32)
    getter cloth_desc : Pointer(UInt32)

    # Constraint SoA buffers
    getter cons_a : Pointer(Int32)
    getter cons_b : Pointer(Int32)
    getter cons_rest : Pointer(Float32)
    getter cons_desc : Pointer(UInt32)
    getter cons_count : Int32

    # Falling 3D spheres SoA buffers
    getter sx : Pointer(Float32)
    getter sy : Pointer(Float32)
    getter sz : Pointer(Float32)
    getter svx : Pointer(Float32)
    getter svy : Pointer(Float32)
    getter svz : Pointer(Float32)
    getter sr : Pointer(Float32)
    getter s_active : Pointer(Int32)
    getter s_col : Pointer(Int32)

    getter clock : SimClock
    getter frame_count : Int32
    getter pin_mode : Int32
    getter total_spawned : Int32
    getter total_despawned : Int32
    getter active_spheres : Int32
    getter cumulative_disp : Int32
    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32
    getter cam_angle : Float32
    getter cam_height : Float32

    @rng : Citrine::RNG::PRNG
    @spawn_cd : Int32
    @wind_phase : Float32
    @gust_boost : Float32
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      eff_seed = seed == 0_u32 ? (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles) : seed
      eff_seed = 0xC10743D1_u32 if eff_seed == 0_u32
      n = Config::CLOTH_NODES
      @cx = Pointer(Float32).malloc(n, 0.0_f32)
      @cy = Pointer(Float32).malloc(n, 0.0_f32)
      @cz = Pointer(Float32).malloc(n, 0.0_f32)
      @old_x = Pointer(Float32).malloc(n, 0.0_f32)
      @old_y = Pointer(Float32).malloc(n, 0.0_f32)
      @old_z = Pointer(Float32).malloc(n, 0.0_f32)
      @ax = Pointer(Float32).malloc(n, 0.0_f32)
      @ay = Pointer(Float32).malloc(n, 0.0_f32)
      @az = Pointer(Float32).malloc(n, 0.0_f32)
      @pinned = Pointer(Int32).malloc(n, 0)

      @cloth_desc = Pointer(UInt32).malloc(12, 0_u32)
      @cloth_desc[0] = n.to_u32
      @cloth_desc[1] = (@cx.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[2] = (@cy.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[3] = (@cz.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[4] = (@old_x.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[5] = (@old_y.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[6] = (@old_z.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[7] = (@ax.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[8] = (@ay.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[9] = (@az.address & 0xFFFFFFFF_u32).to_u32
      @cloth_desc[10] = (@pinned.address & 0xFFFFFFFF_u32).to_u32

      # Max structural + shear constraints for 14x14: 2*14*13 + 2*13*13 = 364 + 338 = 702
      max_cons = 720
      @cons_a = Pointer(Int32).malloc(max_cons, 0)
      @cons_b = Pointer(Int32).malloc(max_cons, 0)
      @cons_rest = Pointer(Float32).malloc(max_cons, 0.0_f32)
      @cons_count = 0
      @cons_desc = Pointer(UInt32).malloc(4, 0_u32)

      sc = Config::SPHERE_COUNT
      @sx = Pointer(Float32).malloc(sc, 0.0_f32)
      @sy = Pointer(Float32).malloc(sc, 0.0_f32)
      @sz = Pointer(Float32).malloc(sc, 0.0_f32)
      @svx = Pointer(Float32).malloc(sc, 0.0_f32)
      @svy = Pointer(Float32).malloc(sc, 0.0_f32)
      @svz = Pointer(Float32).malloc(sc, 0.0_f32)
      @sr = Pointer(Float32).malloc(sc, 0.5_f32)
      @s_active = Pointer(Int32).malloc(sc, 0)
      @s_col = Pointer(Int32).malloc(sc, 0)

      @clock = SimClock.new
      @frame_count = 0
      @pin_mode = 0
      @total_spawned = 0
      @total_despawned = 0
      @active_spheres = 0
      @cumulative_disp = 0
      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @cam_angle = 0.55_f32
      @cam_height = 4.4_f32

      @rng = Citrine::RNG::PRNG.new(eff_seed)
      @spawn_cd = 10
      @wind_phase = 0.0_f32
      @gust_boost = 0.0_f32
      @channel = Citrine::Channel(Int32).new(4)
      @freed = false

      build_cloth_mesh
      apply_pin_mode(0)
      seed_initial_spheres
      sample_hardware_memory
      start_telemetry_fiber
    end

    private def build_cloth_mesh
      w = Config::CLOTH_W
      h = Config::CLOTH_H
      sp = Config::CLOTH_SPACING
      half_w = (w - 1).to_f32 * sp * 0.5_f32
      half_h = (h - 1).to_f32 * sp * 0.5_f32

      r = 0
      while r < h
        c = 0
        while c < w
          idx = r * w + c
          px = c.to_f32 * sp - half_w
          pz = r.to_f32 * sp - half_h
          py = Config::CLOTH_Y_TOP
          @cx[idx] = px
          @cy[idx] = py
          @cz[idx] = pz
          @old_x[idx] = px
          @old_y[idx] = py
          @old_z[idx] = pz
          c += 1
        end
        r += 1
      end

      # Build structural (horizontal + vertical) and shear (diagonal) constraints
      diag_sp = sp * 1.41421356_f32
      k = 0
      r = 0
      while r < h
        c = 0
        while c < w
          idx = r * w + c
          if c + 1 < w
            @cons_a[k] = idx; @cons_b[k] = idx + 1; @cons_rest[k] = sp; k += 1
          end
          if r + 1 < h
            @cons_a[k] = idx; @cons_b[k] = idx + w; @cons_rest[k] = sp; k += 1
          end
          if c + 1 < w && r + 1 < h
            @cons_a[k] = idx; @cons_b[k] = idx + w + 1; @cons_rest[k] = diag_sp; k += 1
            @cons_a[k] = idx + 1; @cons_b[k] = idx + w; @cons_rest[k] = diag_sp; k += 1
          end
          c += 1
        end
        r += 1
      end

      @cons_count = k
      @cons_desc[0] = k.to_u32
      @cons_desc[1] = (@cons_a.address & 0xFFFFFFFF_u32).to_u32
      @cons_desc[2] = (@cons_b.address & 0xFFFFFFFF_u32).to_u32
      @cons_desc[3] = (@cons_rest.address & 0xFFFFFFFF_u32).to_u32
    end

    def apply_pin_mode(mode : Int32)
      @pin_mode = mode % 3
      w = Config::CLOTH_W
      h = Config::CLOTH_H
      n = Config::CLOTH_NODES
      sp = Config::CLOTH_SPACING
      half_w = (w - 1).to_f32 * sp * 0.5_f32
      half_h = (h - 1).to_f32 * sp * 0.5_f32

      i = 0
      while i < n
        @pinned[i] = 0
        i += 1
      end

      if @pin_mode == 0
        # 4-corner trampoline hammock (with double-wide corner anchor for rich sag)
        @pinned[0] = 1
        @pinned[1] = 1
        @pinned[w - 2] = 1
        @pinned[w - 1] = 1
        @pinned[(h - 1) * w] = 1
        @pinned[(h - 1) * w + 1] = 1
        @pinned[h * w - 2] = 1
        @pinned[h * w - 1] = 1
      elsif @pin_mode == 1
        # Two opposite edge clamps (billowing wind bridge)
        r = 0
        while r < h
          if r == 0 || r == h - 1 || r == h // 2
            @pinned[r * w] = 1
            @pinned[r * w + (w - 1)] = 1
          end
          r += 1
        end
      else
        # Hanging banner curtain pinned along top edge (c = 0..w-1 at r = 0)
        c = 0
        while c < w
          @pinned[c] = 1 if (c % 2 == 0) || c == w - 1
          c += 1
        end
      end

      # Snap newly pinned nodes cleanly to anchor coordinates so transitions never explode
      r = 0
      while r < h
        c = 0
        while c < w
          idx = r * w + c
          if @pinned[idx] != 0
            px = c.to_f32 * sp - half_w
            pz = r.to_f32 * sp - half_h
            py = @pin_mode == 2 ? (Config::CLOTH_Y_TOP + 1.1_f32) : Config::CLOTH_Y_TOP
            @cx[idx] = px; @old_x[idx] = px
            @cy[idx] = py; @old_y[idx] = py
            @cz[idx] = pz; @old_z[idx] = pz
          end
          c += 1
        end
        r += 1
      end
    end

    private def seed_initial_spheres
      i = 0
      while i < 6
        spawn_sphere(true)
        i += 1
      end
    end

    def spawn_sphere(spread_y : Bool = false)
      sc = Config::SPHERE_COUNT
      sa = @s_active
      slot = -1
      i = 0
      while i < sc
        if sa[i] == 0
          slot = i
          break
        end
        i += 1
      end
      return if slot < 0

      @sx[slot] = (@rng.next_float - 0.5_f32) * 4.8_f32
      @sz[slot] = (@rng.next_float - 0.5_f32) * 4.8_f32
      @sy[slot] = spread_y ? (3.5_f32 + @rng.next_float * 3.0_f32) : Config::SPHERE_SPAWN_Y
      @svx[slot] = (@rng.next_float - 0.5_f32) * 1.1_f32
      @svy[slot] = -0.6_f32
      @svz[slot] = (@rng.next_float - 0.5_f32) * 1.1_f32
      @sr[slot] = Config::SPHERE_RADIUS_MIN + @rng.next_float * (Config::SPHERE_RADIUS_MAX - Config::SPHERE_RADIUS_MIN)
      @s_col[slot] = @total_spawned % 6
      sa[slot] = 1
      @total_spawned += 1
      @active_spheres += 1
    end

    def trigger_gust
      @gust_boost = 18.0_f32
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1

      # Autonomous smooth camera orbit + DualShock 2 manual control
      pad = Citrine.player(0)
      lx = pad.analog_x
      ly = pad.analog_y
      if lx.abs > 0.15_f32
        @cam_angle += lx * 0.04_f32
      else
        @cam_angle += 0.0085_f32
      end
      if ly.abs > 0.15_f32
        @cam_height -= ly * 0.12_f32
        @cam_height = 1.4_f32 if @cam_height < 1.4_f32
        @cam_height = 8.5_f32 if @cam_height > 8.5_f32
      end

      if pad.button_pressed?(Button::Cross)
        spawn_sphere(false)
        spawn_sphere(false)
      end
      if pad.button_pressed?(Button::Triangle)
        trigger_gust
      end
      if pad.button_pressed?(Button::Circle)
        apply_pin_mode(@pin_mode + 1)
      end

      # Periodic autonomous pin-mode showcase cycling
      if @frame_count > 0 && (@frame_count % Config::PIN_CYCLE_FRAMES == 0)
        apply_pin_mode(@pin_mode + 1)
      end

      # Periodic sphere spawning
      @spawn_cd -= 1
      if @spawn_cd <= 0
        spawn_sphere(false)
        @spawn_cd = Config::SPHERE_SPAWN_EVERY
      end

      # Dynamic 3D wind wave force field across cloth nodes
      @wind_phase += 0.065_f32
      @gust_boost *= 0.94_f32
      base_wx = Math.sin(@wind_phase) * 5.2_f32 + @gust_boost
      base_wz = Math.cos(@wind_phase * 0.73_f32) * 3.8_f32

      n = Config::CLOTH_NODES
      px = @cx; py = @cy; pz = @cz
      pax = @ax; pay = @ay; paz = @az
      ppin = @pinned
      i = 0
      while i < n
        if ppin[i] == 0
          # Spatial ripple modulation so cloth waves naturally
          w_mod = 0.65_f32 + 0.35_f32 * Math.sin(@wind_phase + px[i] * 0.9_f32 + pz[i] * 0.7_f32)
          pax[i] = base_wx * w_mod
          pay[i] = Math.sin(@wind_phase * 1.3_f32 + px[i]) * 1.4_f32
          paz[i] = base_wz * w_mod
        end
        i += 1
      end

      # 1. COP2/VU0 Macro Mode 4-wide 3D Verlet integration on cloth
      dt = Config::DT_STEP
      dt_sq = dt * dt
      if Citrine::Hardware::VU0.verlet_3d_integrate(@cloth_desc, dt_sq, 0.0_f32, Config::GRAVITY_Y, 0.0_f32, Config::CLOTH_DAMPING) == 0
        # Host fallback
        ox = @old_x; oy = @old_y; oz = @old_z
        k = 0
        while k < n
          if ppin[k] == 0
            vx = (px[k] - ox[k]) * Config::CLOTH_DAMPING
            vy = (py[k] - oy[k]) * Config::CLOTH_DAMPING
            vz = (pz[k] - oz[k]) * Config::CLOTH_DAMPING
            ox[k] = px[k]; oy[k] = py[k]; oz[k] = pz[k]
            px[k] = px[k] + vx + pax[k] * dt_sq
            py[k] = py[k] + vy + (pay[k] + Config::GRAVITY_Y) * dt_sq
            pz[k] = pz[k] + vz + paz[k] * dt_sq
            pax[k] = 0.0_f32; pay[k] = 0.0_f32; paz[k] = 0.0_f32
          end
          k += 1
        end
      end

      # 2. Native R5900/COP1 3D distance constraint relaxation (4 iterations)
      if Citrine::Hardware::VU0.verlet_3d_solve_constraints(@cloth_desc, @cons_desc, Config::CONSTRAINT_ITERS) == 0
        # Host fallback
        ca = @cons_a; cb = @cons_b; cr = @cons_rest
        it = 0
        while it < Config::CONSTRAINT_ITERS
          ci = 0
          while ci < @cons_count
            ia = ca[ci]; ib = cb[ci]
            pa = ppin[ia]; pb = ppin[ib]
            if pa == 0 || pb == 0
              dx = px[ib] - px[ia]; dy = py[ib] - py[ia]; dz = pz[ib] - pz[ia]
              d2 = dx * dx + dy * dy + dz * dz
              if d2 > 0.0001_f32
                d = Math.sqrt(d2)
                ratio = (d - cr[ci]) / d
                if pa == 0 && pb == 0
                  h = ratio * 0.5_f32
                  px[ia] = px[ia] + dx * h; py[ia] = py[ia] + dy * h; pz[ia] = pz[ia] + dz * h
                  px[ib] = px[ib] - dx * h; py[ib] = py[ib] - dy * h; pz[ib] = pz[ib] - dz * h
                elsif pa != 0
                  px[ib] = px[ib] - dx * ratio; py[ib] = py[ib] - dy * ratio; pz[ib] = pz[ib] - dz * ratio
                else
                  px[ia] = px[ia] + dx * ratio; py[ia] = py[ia] + dy * ratio; pz[ia] = pz[ia] + dz * ratio
                end
              end
            end
            ci += 1
          end
          it += 1
        end
      end

      # 3. Cloth collision against central metallic pedestal sphere + floor clamp
      ped_y = Config::PEDESTAL_Y
      ped_r = Config::PEDESTAL_R + 0.08_f32
      ped_r2 = ped_r * ped_r
      i = 0
      while i < n
        if ppin[i] == 0
          dx = px[i]
          dy = py[i] - ped_y
          dz = pz[i]
          d2 = dx * dx + dy * dy + dz * dz
          if d2 < ped_r2 && d2 > 0.0001_f32
            inv_d = ped_r / Math.sqrt(d2)
            px[i] = dx * inv_d
            py[i] = ped_y + dy * inv_d
            pz[i] = dz * inv_d
          end
          if py[i] < -3.65_f32
            py[i] = -3.65_f32
          end
        end
        i += 1
      end

      # 4. Update falling 3D spheres & two-way sphere <-> cloth + sphere <-> pedestal collisions
      step_spheres(dt)

      # 5. Track motion & wake telemetry fiber on heartbeat cadence
      center_idx = (Config::CLOTH_H // 2) * Config::CLOTH_W + (Config::CLOTH_W // 2)
      disp_f = (px[center_idx] - @old_x[center_idx]).abs + (py[center_idx] - @old_y[center_idx]).abs + (pz[center_idx] - @old_z[center_idx]).abs
      @cumulative_disp += (disp_f * 100.0_f32).to_i32 + @active_spheres

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
        Citrine.yield
      end
    end

    private def step_spheres(dt : Float32)
      sc = Config::SPHERE_COUNT
      sx = @sx; sy = @sy; sz = @sz
      svx = @svx; svy = @svy; svz = @svz
      sr = @sr; sa = @s_active
      px = @cx; py = @cy; pz = @cz; ppin = @pinned
      n = Config::CLOTH_NODES
      ped_y = Config::PEDESTAL_Y
      ped_r = Config::PEDESTAL_R

      i = 0
      while i < sc
        if sa[i] != 0
          svy[i] = svy[i] + Config::GRAVITY_Y * dt
          svx[i] = svx[i] * 0.996_f32
          svz[i] = svz[i] * 0.996_f32
          bx = sx[i] + svx[i] * dt
          by = sy[i] + svy[i] * dt
          bz = sz[i] + svz[i] * dt
          rad = sr[i]

          # Pedestal sphere collision
          pdx = bx; pdy = by - ped_y; pdz = bz
          pmin = ped_r + rad
          pd2 = pdx * pdx + pdy * pdy + pdz * pdz
          if pd2 < pmin * pmin && pd2 > 0.0001_f32
            pd = Math.sqrt(pd2)
            inv_pd = 1.0_f32 / pd
            nx = pdx * inv_pd; ny = pdy * inv_pd; nz = pdz * inv_pd
            bx = nx * pmin; by = ped_y + ny * pmin; bz = nz * pmin
            vn = svx[i] * nx + svy[i] * ny + svz[i] * nz
            if vn < 0.0_f32
              imp = 1.65_f32 * vn
              svx[i] = svx[i] - imp * nx
              svy[i] = svy[i] - imp * ny
              svz[i] = svz[i] - imp * nz
            end
          end

          # Two-way sphere <-> cloth node interaction (bounding-box quick reject)
          if by < 4.2_f32 && by > -3.5_f32 && bx.abs < 4.8_f32 && bz.abs < 4.8_f32
            c_rad = rad + 0.14_f32
            c_rad2 = c_rad * c_rad
            ci = 0
            while ci < n
              dx = px[ci] - bx
              dy = py[ci] - by
              dz = pz[ci] - bz
              d2 = dx * dx + dy * dy + dz * dz
              if d2 < c_rad2 && d2 > 0.0001_f32
                d = Math.sqrt(d2)
                pen = c_rad - d
                inv_d = 1.0_f32 / d
                nx = dx * inv_d; ny = dy * inv_d; nz = dz * inv_d
                # Push cloth node outward & cushion sphere upward/outward
                if ppin[ci] == 0
                  px[ci] = px[ci] + nx * pen * 0.72_f32
                  py[ci] = py[ci] + ny * pen * 0.72_f32
                  pz[ci] = pz[ci] + nz * pen * 0.72_f32
                end
                bx -= nx * pen * 0.28_f32
                by -= ny * pen * 0.28_f32
                bz -= nz * pen * 0.28_f32
                vn = svx[i] * nx + svy[i] * ny + svz[i] * nz
                if vn > 0.0_f32
                  svx[i] = svx[i] - nx * vn * 0.55_f32
                  svy[i] = svy[i] - ny * vn * 0.55_f32
                  svz[i] = svz[i] - nz * vn * 0.55_f32
                end
              end
              ci += 1
            end
          end

          # Despawn when fallen below stage
          if by < Config::SPHERE_DESPAWN_Y || bx.abs > 11.0_f32 || bz.abs > 11.0_f32
            sa[i] = 0
            @active_spheres -= 1
            @total_despawned += 1
          else
            sx[i] = bx; sy[i] = by; sz[i] = bz
          end
        end
        i += 1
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
            Citrine.make_vm_context(:cloth_telemetry) do
              msg = "[SOAK] FRAME=#{tick} NODES=#{Config::CLOTH_NODES} SPHERES=#{@active_spheres}/#{Config::SPHERE_COUNT} SPAWN=#{@total_spawned} DEL=#{@total_despawned} DISP=#{@cumulative_disp} PIN=#{@pin_mode} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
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
      @cx.free; @cy.free; @cz.free
      @old_x.free; @old_y.free; @old_z.free
      @ax.free; @ay.free; @az.free; @pinned.free; @cloth_desc.free
      @cons_a.free; @cons_b.free; @cons_rest.free; @cons_desc.free
      @sx.free; @sy.free; @sz.free; @svx.free; @svy.free; @svz.free
      @sr.free; @s_active.free; @s_col.free
    end
  end
end
