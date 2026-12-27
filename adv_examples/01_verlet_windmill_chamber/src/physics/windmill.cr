# Spinning 4-Blade Windmill Rotor with Kinematic Tangential Velocity Transfer

require "../config"

module WindmillSim
  class WindmillRotor
    getter cx : Float32
    getter cy : Float32
    getter blade_len : Float32
    getter blade_half_thick : Float32
    getter hub_radius : Float32
    getter angle : Float32
    getter omega : Float32
    getter tip_x : Pointer(Float32)
    getter tip_y : Pointer(Float32)

    @phase_tick : Int32
    @freed : Bool

    def initialize(
      @cx : Float32 = Config::CHAMBER_CX,
      @cy : Float32 = Config::CHAMBER_CY,
      @blade_len : Float32 = Config::BLADE_LENGTH,
      @blade_half_thick : Float32 = Config::BLADE_HALF_THICK,
      @hub_radius : Float32 = Config::HUB_RADIUS,
    )
      @angle = 0.38_f32
      @omega = Config::OMEGA_BASE
      @phase_tick = 0
      @freed = false
      @tip_x = Pointer(Float32).malloc(Config::BLADE_COUNT, 0.0_f32)
      @tip_y = Pointer(Float32).malloc(Config::BLADE_COUNT, 0.0_f32)
      update_blade_tips
    end

    # Updates angular speed slightly with a smooth sine wave once per frame so balls never deadlock.
    def update_frame_speed
      @phase_tick += 1
      mod = Math.sin(@phase_tick.to_f32 * Config::OMEGA_MOD_PERIOD)
      @omega = Config::OMEGA_BASE + mod * Config::OMEGA_MOD_AMP
    end

    # Advances rotor angle by one physics substep and caches all 4 blade tips (1 cos + 1 sin total!).
    def advance_substep(inv_substeps : Float32) : Float32
      dtheta = @omega * inv_substeps
      @angle += dtheta
      if @angle > 6.2831853_f32
        @angle -= 6.2831853_f32
      end
      update_blade_tips
      dtheta
    end

    # Computes all 4 orthogonal blade tips using 1 cos and 1 sin (90-deg rotations are exact swaps!).
    def update_blade_tips
      c = Math.cos(@angle)
      s = Math.sin(@angle)
      lx = c * @blade_len
      ly = s * @blade_len

      # Blade 0: (c, s)
      @tip_x[0] = @cx + lx
      @tip_y[0] = @cy + ly
      # Blade 1: (-s, c)
      @tip_x[1] = @cx - ly
      @tip_y[1] = @cy + lx
      # Blade 2: (-c, -s)
      @tip_x[2] = @cx - lx
      @tip_y[2] = @cy - ly
      # Blade 3: (s, -c)
      @tip_x[3] = @cx + ly
      @tip_y[3] = @cy - lx
    end

    # Batched substep resolution for all active balls against the spinning hub + 4 blades.
    # Hoists all SoA pointers & geometry scalars outside the loop to eliminate per-ball
    # Crystal frame transitions and repeated `Citrine_ObjectGetField` calls.
    def resolve_all(pool : Citrine::Physics::VerletPool, omega_substep : Float32)
      cap = pool.capacity
      px = pool.x
      py = pool.y
      pox = pool.old_x
      poy = pool.old_y
      pr = pool.radius
      pa = pool.active

      cx = @cx
      cy = @cy
      blen = @blade_len
      bht = @blade_half_thick
      hub_r = @hub_radius
      tx_ptr = @tip_x
      ty_ptr = @tip_y
      bounce = Config::BLADE_BOUNCE
      grip = Config::BLADE_GRIP
      inv_ab_len_sq = 1.0_f32 / (blen * blen)
      inv_ab_len = 1.0_f32 / blen
      reach_base = blen + bht + 2.0_f32

      # Cache all 4 blade tips into locals once per substep (zero pointer fetches in inner loop)
      abx0 = tx_ptr[0] - cx
      aby0 = ty_ptr[0] - cy
      abx1 = tx_ptr[1] - cx
      aby1 = ty_ptr[1] - cy
      abx2 = tx_ptr[2] - cx
      aby2 = ty_ptr[2] - cy
      abx3 = tx_ptr[3] - cx
      aby3 = ty_ptr[3] - cy

      i = 0
      while i < cap
        if pa[i] != 0
          bx = px[i]
          by = py[i]
          rad = pr[i]

          # Fast radial reject: ball outside windmill reach cannot touch hub or blades
          dx = bx - cx
          dy = by - cy
          reach = reach_base + rad
          dist_sq = dx * dx + dy * dy
          if dist_sq <= reach * reach
            # 1. Solid central hub circle obstacle
            hub_min = rad + hub_r
            if dist_sq < hub_min * hub_min
              if dist_sq > 0.0001_f32
                dist = Math.sqrt(dist_sq)
                inv_d = 1.0_f32 / dist
                nx = dx * inv_d
                ny = dy * inv_d
              else
                nx = 0.0_f32
                ny = -1.0_f32
              end

              vx = bx - pox[i]
              vy = by - poy[i]
              bx = cx + nx * hub_min
              by = cy + ny * hub_min
              vn = vx * nx + vy * ny
              if vn < 0.0_f32
                imp = (1.0_f32 + bounce) * vn
                vx -= imp * nx
                vy -= imp * ny
              end
              px[i] = bx
              py[i] = by
              pox[i] = bx - vx
              poy[i] = by - vy
              dx = bx - cx
              dy = by - cy
            end

            # 2. 4 orthogonal rotating capsule blades with kinematic tangential velocity transfer
            cap_min = rad + bht
            cap_min_sq = cap_min * cap_min
            k = 0
            while k < 4
              if k == 0
                abx = abx0
                aby = aby0
              elsif k == 1
                abx = abx1
                aby = aby1
              elsif k == 2
                abx = abx2
                aby = aby2
              else
                abx = abx3
                aby = aby3
              end

              t = (dx * abx + dy * aby) * inv_ab_len_sq
              t = 0.0_f32 if t < 0.0_f32
              t = 1.0_f32 if t > 1.0_f32

              rx = abx * t
              ry = aby * t
              cdx = dx - rx
              cdy = dy - ry
              cd_sq = cdx * cdx + cdy * cdy

              if cd_sq < cap_min_sq
                if cd_sq > 0.0001_f32
                  cdist = Math.sqrt(cd_sq)
                  inv_cd = 1.0_f32 / cdist
                  nx = cdx * inv_cd
                  ny = cdy * inv_cd
                else
                  nx = -aby * inv_ab_len
                  ny = abx * inv_ab_len
                end

                vx = bx - pox[i]
                vy = by - poy[i]
                bx = cx + rx + nx * cap_min
                by = cy + ry + ny * cap_min

                bvx = -ry * omega_substep
                bvy = rx * omega_substep
                rvx = vx - bvx
                rvy = vy - bvy
                rv_n = rvx * nx + rvy * ny

                if rv_n < 0.0_f32
                  imp = (1.0_f32 + bounce) * rv_n
                  rvx -= imp * nx
                  rvy -= imp * ny

                  tx_n = -ny
                  ty_n = nx
                  rv_t = rvx * tx_n + rvy * ty_n
                  rvx -= rv_t * grip * tx_n
                  rvy -= rv_t * grip * ty_n
                end

                px[i] = bx
                py[i] = by
                pox[i] = bx - (rvx + bvx)
                poy[i] = by - (rvy + bvy)
                dx = bx - cx
                dy = by - cy
              end
              k += 1
            end
          end
        end
        i += 1
      end
    end

    # Resolves collisions between active ball `i` and the spinning hub + 4 capsule blades.
    def resolve_ball(pool : Citrine::Physics::VerletPool, i : Int32, omega_substep : Float32)
      # Fast radial AABB/circle reject: ball outside blade reach cannot touch the windmill
      dx = pool.x[i] - @cx
      dy = pool.y[i] - @cy
      reach = @blade_len + @blade_half_thick + pool.radius[i] + 2.0_f32
      return if (dx * dx + dy * dy) > (reach * reach)

      # Solid central hub collision
      Citrine::Physics::VerletCollision.resolve_circle_obstacle(
        pool, i, @cx, @cy, @hub_radius, Config::BLADE_BOUNCE
      )

      # 4 orthogonal capsule blades with kinematic tangential velocity transfer
      k = 0
      while k < Config::BLADE_COUNT
        Citrine::Physics::VerletCollision.resolve_kinematic_capsule(
          pool,
          i,
          @cx, @cy,
          @tip_x[k], @tip_y[k],
          @blade_half_thick,
          @cx, @cy,
          omega_substep,
          Config::BLADE_BOUNCE,
          Config::BLADE_GRIP
        )
        k += 1
      end
    end

    def angle_degrees : Int32
      (@angle * 57.29578_f32).to_i32 % 360
    end

    def free
      return if @freed
      @freed = true
      @tip_x.free
      @tip_y.free
    end
  end
end
