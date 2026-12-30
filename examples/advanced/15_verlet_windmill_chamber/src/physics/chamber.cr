# Analytical Circular Chamber with Dual Diagonal 45-Degree Normal Tubes
# Uses 2 dot products + 1 hardware sqrt.s per ball (zero atan2 calls!).

require "../config"

module WindmillSim
  class ChamberGeometry
    getter cx : Float32
    getter cy : Float32
    getter radius : Float32
    getter tube_half_w : Float32
    getter r_chord : Float32
    getter inlet_len : Float32
    getter outlet_len : Float32

    # Precomputed 4 static corner lip pins where the two 45-deg chutes join the circle rim
    getter pin_x : Pointer(Float32)
    getter pin_y : Pointer(Float32)

    # Precomputed tube corner vertices for zero-trig rendering (4 pts inlet, 4 pts outlet)
    getter inlet_vx : Pointer(Float32)
    getter inlet_vy : Pointer(Float32)
    getter outlet_vx : Pointer(Float32)
    getter outlet_vy : Pointer(Float32)

    @freed : Bool

    def initialize(
      @cx : Float32 = Config::CHAMBER_CX,
      @cy : Float32 = Config::CHAMBER_CY,
      @radius : Float32 = Config::CHAMBER_RADIUS,
      @tube_half_w : Float32 = Config::TUBE_HALF_WIDTH,
      @inlet_len : Float32 = Config::INLET_LENGTH,
      @outlet_len : Float32 = Config::OUTLET_LENGTH,
    )
      @r_chord = Math.sqrt(@radius * @radius - @tube_half_w * @tube_half_w)
      @freed = false

      @pin_x = Pointer(Float32).malloc(4, 0.0_f32)
      @pin_y = Pointer(Float32).malloc(4, 0.0_f32)
      @inlet_vx = Pointer(Float32).malloc(4, 0.0_f32)
      @inlet_vy = Pointer(Float32).malloc(4, 0.0_f32)
      @outlet_vx = Pointer(Float32).malloc(4, 0.0_f32)
      @outlet_vy = Pointer(Float32).malloc(4, 0.0_f32)

      precompute_geometry
    end

    private def precompute_geometry
      s2 = Config::INV_SQRT2
      rc = @r_chord
      hw = @tube_half_w
      in_end = @radius + @inlet_len
      out_end = @radius + @outlet_len

      # Inlet normal n_in = (-s2, -s2), tangent t_in = (+s2, -s2)
      # Point(u_in, v) = (cx - u_in*s2 + v*s2, cy - u_in*s2 - v*s2)
      @inlet_vx[0] = @cx - rc * s2 - hw * s2
      @inlet_vy[0] = @cy - rc * s2 + hw * s2
      @inlet_vx[1] = @cx - in_end * s2 - hw * s2
      @inlet_vy[1] = @cy - in_end * s2 + hw * s2
      @inlet_vx[2] = @cx - in_end * s2 + hw * s2
      @inlet_vy[2] = @cy - in_end * s2 - hw * s2
      @inlet_vx[3] = @cx - rc * s2 + hw * s2
      @inlet_vy[3] = @cy - rc * s2 - hw * s2

      # Outlet normal n_out = (+s2, +s2), same perpendicular axis v -> (+s2, -s2)
      # Point(u_out, v) = (cx + u_out*s2 + v*s2, cy + u_out*s2 - v*s2)
      @outlet_vx[0] = @cx + rc * s2 - hw * s2
      @outlet_vy[0] = @cy + rc * s2 + hw * s2
      @outlet_vx[1] = @cx + out_end * s2 - hw * s2
      @outlet_vy[1] = @cy + out_end * s2 + hw * s2
      @outlet_vx[2] = @cx + out_end * s2 + hw * s2
      @outlet_vy[2] = @cy + out_end * s2 - hw * s2
      @outlet_vx[3] = @cx + rc * s2 + hw * s2
      @outlet_vy[3] = @cy + rc * s2 - hw * s2

      # 4 junction pins at the rim openings
      @pin_x[0] = @inlet_vx[0]
      @pin_y[0] = @inlet_vy[0]
      @pin_x[1] = @inlet_vx[3]
      @pin_y[1] = @inlet_vy[3]
      @pin_x[2] = @outlet_vx[0]
      @pin_y[2] = @outlet_vy[0]
      @pin_x[3] = @outlet_vx[3]
      @pin_y[3] = @outlet_vy[3]
    end

    # Signed coordinate along the outlet normal (+45 deg SE). Positive toward outlet, negative toward inlet.
    def outlet_coord(bx : Float32, by : Float32) : Float32
      ((bx - @cx) + (by - @cy)) * Config::INV_SQRT2
    end

    # Batched substep resolution for all active balls against circular chamber, 45-deg chutes,
    # and 4 junction corner pins. Hoists all SoA pointers & geometry scalars outside the loop.
    def resolve_all(pool : Citrine::Physics::VerletPool)
      cap = pool.capacity
      px = pool.x
      py = pool.y
      pox = pool.old_x
      poy = pool.old_y
      pr = pool.radius
      pa = pool.active

      cx = @cx
      cy = @cy
      rad = @radius
      hw = @tube_half_w
      rc = @r_chord
      in_end = rad + @inlet_len
      s2 = Config::INV_SQRT2
      bounce = Config::WALL_BOUNCE
      pin_r = Config::CORNER_PIN_R
      pin_zone_sq = (rad - 26.0_f32) * (rad - 26.0_f32)

      # Cache 4 corner pin coords into locals once per substep
      p0x = @pin_x[0]
      p0y = @pin_y[0]
      p1x = @pin_x[1]
      p1y = @pin_y[1]
      p2x = @pin_x[2]
      p2y = @pin_y[2]
      p3x = @pin_x[3]
      p3y = @pin_y[3]

      i = 0
      while i < cap
        if pa[i] != 0
          bx = px[i]
          by = py[i]
          r = pr[i]

          dx = bx - cx
          dy = by - cy
          u_in = -(dx + dy) * s2
          v = (dx - dy) * s2
          u_out = -u_in

          max_v = hw - r
          in_thresh = rc - r

          if u_in > in_thresh && v.abs < hw
            # Case 1: NW Inlet Chute Corridor
            clamped = false
            new_u = u_in
            new_v = v

            vx = bx - pox[i]
            vy = by - poy[i]
            vu = -(vx + vy) * s2
            vv = (vx - vy) * s2

            if new_v > max_v
              new_v = max_v
              vv = -vv * bounce if vv > 0.0_f32
              clamped = true
            elsif new_v < -max_v
              new_v = -max_v
              vv = -vv * bounce if vv < 0.0_f32
              clamped = true
            end

            max_in_u = in_end - r
            if new_u > max_in_u
              new_u = max_in_u
              vu = -vu * bounce if vu > 0.0_f32
              clamped = true
            end

            if clamped
              bx = cx - new_u * s2 + new_v * s2
              by = cy - new_u * s2 - new_v * s2
              nvx = -vu * s2 + vv * s2
              nvy = -vu * s2 - vv * s2
              px[i] = bx
              py[i] = by
              pox[i] = bx - nvx
              poy[i] = by - nvy
            end

            if u_in < rc + r + 5.0_f32
              pmin = r + pin_r
              pmin_sq = pmin * pmin
              # Pin 0 & Pin 1 (inlet lips)
              p = 0
              while p < 2
                ox = p == 0 ? p0x : p1x
                oy = p == 0 ? p0y : p1y
                pdx = bx - ox
                pdy = by - oy
                pd_sq = pdx * pdx + pdy * pdy
                if pd_sq < pmin_sq
                  if pd_sq > 0.0001_f32
                    pdist = Math.sqrt(pd_sq)
                    inv_pd = 1.0_f32 / pdist
                    pnx = pdx * inv_pd
                    pny = pdy * inv_pd
                  else
                    pnx = 0.0_f32
                    pny = -1.0_f32
                  end
                  pvx = bx - pox[i]
                  pvy = by - poy[i]
                  bx = ox + pnx * pmin
                  by = oy + pny * pmin
                  pvn = pvx * pnx + pvy * pny
                  if pvn < 0.0_f32
                    pimp = (1.0_f32 + bounce) * pvn
                    pvx -= pimp * pnx
                    pvy -= pimp * pny
                  end
                  px[i] = bx
                  py[i] = by
                  pox[i] = bx - pvx
                  poy[i] = by - pvy
                end
                p += 1
              end
            end
          elsif u_out > in_thresh && v.abs < hw
            # Case 2: SE Outlet Chute Corridor
            clamped = false
            new_v = v

            vx = bx - pox[i]
            vy = by - poy[i]
            vu = (vx + vy) * s2
            vv = (vx - vy) * s2

            if new_v > max_v
              new_v = max_v
              vv = -vv * bounce if vv > 0.0_f32
              clamped = true
            elsif new_v < -max_v
              new_v = -max_v
              vv = -vv * bounce if vv < 0.0_f32
              clamped = true
            end

            if clamped
              bx = cx + u_out * s2 + new_v * s2
              by = cy + u_out * s2 - new_v * s2
              nvx = vu * s2 + vv * s2
              nvy = vu * s2 - vv * s2
              px[i] = bx
              py[i] = by
              pox[i] = bx - nvx
              poy[i] = by - nvy
            end

            if u_out < rc + r + 5.0_f32
              pmin = r + pin_r
              pmin_sq = pmin * pmin
              # Pin 2 & Pin 3 (outlet lips)
              p = 0
              while p < 2
                ox = p == 0 ? p2x : p3x
                oy = p == 0 ? p2y : p3y
                pdx = bx - ox
                pdy = by - oy
                pd_sq = pdx * pdx + pdy * pdy
                if pd_sq < pmin_sq
                  if pd_sq > 0.0001_f32
                    pdist = Math.sqrt(pd_sq)
                    inv_pd = 1.0_f32 / pdist
                    pnx = pdx * inv_pd
                    pny = pdy * inv_pd
                  else
                    pnx = 0.0_f32
                    pny = -1.0_f32
                  end
                  pvx = bx - pox[i]
                  pvy = by - poy[i]
                  bx = ox + pnx * pmin
                  by = oy + pny * pmin
                  pvn = pvx * pnx + pvy * pny
                  if pvn < 0.0_f32
                    pimp = (1.0_f32 + bounce) * pvn
                    pvx -= pimp * pnx
                    pvy -= pimp * pny
                  end
                  px[i] = bx
                  py[i] = by
                  pox[i] = bx - pvx
                  poy[i] = by - pvy
                end
                p += 1
              end
            end
          else
            # Case 3: Inside Central Circular Chamber
            dist_sq = dx * dx + dy * dy
            if dist_sq > pin_zone_sq
              pmin = r + pin_r
              pmin_sq = pmin * pmin
              p = 0
              while p < 4
                if p == 0
                  ox = p0x
                  oy = p0y
                elsif p == 1
                  ox = p1x
                  oy = p1y
                elsif p == 2
                  ox = p2x
                  oy = p2y
                else
                  ox = p3x
                  oy = p3y
                end
                pdx = bx - ox
                pdy = by - oy
                pd_sq = pdx * pdx + pdy * pdy
                if pd_sq < pmin_sq
                  if pd_sq > 0.0001_f32
                    pdist = Math.sqrt(pd_sq)
                    inv_pd = 1.0_f32 / pdist
                    pnx = pdx * inv_pd
                    pny = pdy * inv_pd
                  else
                    pnx = 0.0_f32
                    pny = -1.0_f32
                  end
                  pvx = bx - pox[i]
                  pvy = by - poy[i]
                  bx = ox + pnx * pmin
                  by = oy + pny * pmin
                  pvn = pvx * pnx + pvy * pny
                  if pvn < 0.0_f32
                    pimp = (1.0_f32 + bounce) * pvn
                    pvx -= pimp * pnx
                    pvy -= pimp * pny
                  end
                  px[i] = bx
                  py[i] = by
                  pox[i] = bx - pvx
                  poy[i] = by - pvy
                  dx = bx - cx
                  dy = by - cy
                  dist_sq = dx * dx + dy * dy
                end
                p += 1
              end
            end

            max_r = rad - r
            if dist_sq > max_r * max_r
              dist = Math.sqrt(dist_sq)
              if dist > 0.0001_f32
                inv_d = 1.0_f32 / dist
                nx = dx * inv_d
                ny = dy * inv_d

                vx = bx - pox[i]
                vy = by - poy[i]

                new_x = cx + nx * max_r
                new_y = cy + ny * max_r
                px[i] = new_x
                py[i] = new_y

                vn = vx * nx + vy * ny
                if vn > 0.0_f32
                  imp = (1.0_f32 + bounce) * vn
                  vx -= imp * nx
                  vy -= imp * ny
                end
                pox[i] = new_x - vx
                poy[i] = new_y - vy
              end
            end
          end
        end
        i += 1
      end
    end

    # Resolves body `i` against the circular chamber wall, inlet/outlet 45-deg tube walls, and 4 corner pins.
    def resolve_ball(pool : Citrine::Physics::VerletPool, i : Int32)
      bx = pool.x[i]
      by = pool.y[i]
      r = pool.radius[i]
      s2 = Config::INV_SQRT2
      bounce = Config::WALL_BOUNCE

      dx = bx - @cx
      dy = by - @cy

      # Project onto NW inlet outward normal and shared perpendicular axis
      u_in = -(dx + dy) * s2
      v = (dx - dy) * s2
      u_out = -u_in

      hw = @tube_half_w
      max_v = hw - r
      in_thresh = @r_chord - r

      # Case 1: Inside NW Inlet Chute Corridor
      if u_in > in_thresh && v.abs < hw
        clamped = false
        new_u = u_in
        new_v = v

        vx = bx - pool.old_x[i]
        vy = by - pool.old_y[i]
        vu = -(vx + vy) * s2
        vv = (vx - vy) * s2

        if new_v > max_v
          new_v = max_v
          vv = -vv * bounce if vv > 0.0_f32
          clamped = true
        elsif new_v < -max_v
          new_v = -max_v
          vv = -vv * bounce if vv < 0.0_f32
          clamped = true
        end

        max_in_u = @radius + @inlet_len - r
        if new_u > max_in_u
          new_u = max_in_u
          vu = -vu * bounce if vu > 0.0_f32
          clamped = true
        end

        if clamped
          nx = @cx - new_u * s2 + new_v * s2
          ny = @cy - new_u * s2 - new_v * s2
          nvx = -vu * s2 + vv * s2
          nvy = -vu * s2 - vv * s2
          pool.x[i] = nx
          pool.y[i] = ny
          pool.old_x[i] = nx - nvx
          pool.old_y[i] = ny - nvy
        end

        if u_in < @r_chord + r + 5.0_f32
          Citrine::Physics::VerletCollision.resolve_circle_obstacle(pool, i, @pin_x[0], @pin_y[0], Config::CORNER_PIN_R, bounce)
          Citrine::Physics::VerletCollision.resolve_circle_obstacle(pool, i, @pin_x[1], @pin_y[1], Config::CORNER_PIN_R, bounce)
        end
        return
      end

      # Case 2: Inside SE Outlet Chute Corridor (open exit leading offscreen)
      if u_out > in_thresh && v.abs < hw
        clamped = false
        new_v = v

        vx = bx - pool.old_x[i]
        vy = by - pool.old_y[i]
        vu = (vx + vy) * s2
        vv = (vx - vy) * s2

        if new_v > max_v
          new_v = max_v
          vv = -vv * bounce if vv > 0.0_f32
          clamped = true
        elsif new_v < -max_v
          new_v = -max_v
          vv = -vv * bounce if vv < 0.0_f32
          clamped = true
        end

        if clamped
          nx = @cx + u_out * s2 + new_v * s2
          ny = @cy + u_out * s2 - new_v * s2
          nvx = vu * s2 + vv * s2
          nvy = vu * s2 - vv * s2
          pool.x[i] = nx
          pool.y[i] = ny
          pool.old_x[i] = nx - nvx
          pool.old_y[i] = ny - nvy
        end

        if u_out < @r_chord + r + 5.0_f32
          Citrine::Physics::VerletCollision.resolve_circle_obstacle(pool, i, @pin_x[2], @pin_y[2], Config::CORNER_PIN_R, bounce)
          Citrine::Physics::VerletCollision.resolve_circle_obstacle(pool, i, @pin_x[3], @pin_y[3], Config::CORNER_PIN_R, bounce)
        end
        return
      end

      # Case 3: Inside Central Circular Chamber
      dist_sq = dx * dx + dy * dy
      pin_zone = @radius - 26.0_f32
      if dist_sq > pin_zone * pin_zone
        # Smooth corner lip pins near opening edges
        p = 0
        while p < 4
          Citrine::Physics::VerletCollision.resolve_circle_obstacle(pool, i, @pin_x[p], @pin_y[p], Config::CORNER_PIN_R, bounce)
          p += 1
        end
        bx = pool.x[i]
        by = pool.y[i]
        dx = bx - @cx
        dy = by - @cy
        dist_sq = dx * dx + dy * dy
      end

      max_r = @radius - r
      if dist_sq > max_r * max_r
        dist = Math.sqrt(dist_sq)
        if dist > 0.0001_f32
          inv_d = 1.0_f32 / dist
          nx = dx * inv_d
          ny = dy * inv_d

          vx = bx - pool.old_x[i]
          vy = by - pool.old_y[i]

          new_x = @cx + nx * max_r
          new_y = @cy + ny * max_r
          pool.x[i] = new_x
          pool.y[i] = new_y

          vn = vx * nx + vy * ny
          if vn > 0.0_f32
            imp = (1.0_f32 + bounce) * vn
            vx -= imp * nx
            vy -= imp * ny
          end
          pool.old_x[i] = new_x - vx
          pool.old_y[i] = new_y - vy
        end
      end
    end

    def free
      return if @freed
      @freed = true
      @pin_x.free
      @pin_y.free
      @inlet_vx.free
      @inlet_vy.free
      @outlet_vx.free
      @outlet_vy.free
    end
  end
end
