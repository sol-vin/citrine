# Zero-allocation PS2 GS renderer for the Circular Chamber, 45-deg Inlet/Outlet Tubes,
# Spinning 4-Blade Windmill, and Verlet Ball Pool.
# Precomputes both circular wall arc polylines at startup so rendering uses 0 trig/frame and 0 B/frame heap.

require "citrine"
require "../config"
require "../sim/world"

module WindmillSim
  class ChamberRenderer
    ARC_SEGMENTS = 36

    # Pre-allocated color constants (0 heap allocations in main_loop)
    BG_COLOR    = Color.new(14_u8, 18_u8, 28_u8, 255_u8)
    HEADER_BG   = Color.new(20_u8, 28_u8, 44_u8, 255_u8)
    CHAMBER_BG  = Color.new(22_u8, 30_u8, 48_u8, 255_u8)
    WALL_COLOR  = Color.new(120_u8, 210_u8, 255_u8, 255_u8)
    INLET_FILL  = Color.new(24_u8, 56_u8, 44_u8, 255_u8)
    INLET_WALL  = Color.new(80_u8, 235_u8, 160_u8, 255_u8)
    OUTLET_FILL = Color.new(60_u8, 26_u8, 30_u8, 255_u8)
    OUTLET_WALL = Color.new(245_u8, 110_u8, 100_u8, 255_u8)
    PIN_COLOR   = Color.new(255_u8, 220_u8, 100_u8, 255_u8)
    BLADE_COLOR = Color.new(241_u8, 196_u8, 15_u8, 255_u8)
    BLADE_CORE  = Color.new(255_u8, 240_u8, 180_u8, 255_u8)
    HUB_COLOR   = Color.new(230_u8, 126_u8, 34_u8, 255_u8)
    BALL_COL_0  = Color.new(52_u8, 211_u8, 255_u8, 255_u8)
    BALL_COL_1  = Color.new(255_u8, 107_u8, 157_u8, 255_u8)
    BALL_COL_2  = Color.new(110_u8, 231_u8, 183_u8, 255_u8)
    BALL_COL_3  = Color.new(192_u8, 132_u8, 252_u8, 255_u8)
    BALL_COL_4  = Color.new(251_u8, 191_u8, 36_u8, 255_u8)
    BALL_COL_5  = Color.new(96_u8, 165_u8, 250_u8, 255_u8)

    @arc1_x : Pointer(Int32)
    @arc1_y : Pointer(Int32)
    @arc2_x : Pointer(Int32)
    @arc2_y : Pointer(Int32)
    @freed : Bool

    def initialize(chamber : ChamberGeometry)
      pts = ARC_SEGMENTS + 1
      @arc1_x = Pointer(Int32).malloc(pts, 0)
      @arc1_y = Pointer(Int32).malloc(pts, 0)
      @arc2_x = Pointer(Int32).malloc(pts, 0)
      @arc2_y = Pointer(Int32).malloc(pts, 0)
      @freed = false

      precompute_arcs(chamber)
    end

    private def precompute_arcs(chamber : ChamberGeometry)
      # Opening half-angle = atan2(tube_half_w, r_chord)
      half_ang = Math.atan2(chamber.tube_half_w, chamber.r_chord)
      pi_val = 3.14159265_f32
      deg45 = pi_val * 0.25_f32
      deg225 = pi_val * 1.25_f32
      deg405 = pi_val * 2.25_f32

      a1_start = deg45 + half_ang
      a1_span = (deg225 - half_ang) - a1_start
      a2_start = deg225 + half_ang
      a2_span = (deg405 - half_ang) - a2_start

      r = chamber.radius
      cx = chamber.cx
      cy = chamber.cy

      i = 0
      while i <= ARC_SEGMENTS
        t = i.to_f32 / ARC_SEGMENTS.to_f32
        ang1 = a1_start + a1_span * t
        @arc1_x[i] = (cx + Math.cos(ang1) * r).to_i32
        @arc1_y[i] = (cy + Math.sin(ang1) * r).to_i32

        ang2 = a2_start + a2_span * t
        @arc2_x[i] = (cx + Math.cos(ang2) * r).to_i32
        @arc2_y[i] = (cy + Math.sin(ang2) * r).to_i32
        i += 1
      end
    end

    private def ball_color(idx : Int32) : Color
      case idx
      when 0 then BALL_COL_0
      when 1 then BALL_COL_1
      when 2 then BALL_COL_2
      when 3 then BALL_COL_3
      when 4 then BALL_COL_4
      else        BALL_COL_5
      end
    end

    def draw(world : World)
      chamber = world.chamber
      windmill = world.windmill
      pool = world.pool

      # 1. Background & top banner
      Citrine.clear_background(BG_COLOR)
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 28, HEADER_BG)
      Citrine.draw_text("CITRINE PS2 // VERLET WINDMILL CHAMBER SOAK TEST", 14, 7, 13, Color::White)

      # 2. Shaded 45-deg NW Inlet & SE Outlet chutes
      Citrine.draw_quad(
        chamber.inlet_vx[0].to_i32, chamber.inlet_vy[0].to_i32,
        chamber.inlet_vx[1].to_i32, chamber.inlet_vy[1].to_i32,
        chamber.inlet_vx[2].to_i32, chamber.inlet_vy[2].to_i32,
        chamber.inlet_vx[3].to_i32, chamber.inlet_vy[3].to_i32,
        INLET_FILL
      )
      Citrine.draw_quad(
        chamber.outlet_vx[0].to_i32, chamber.outlet_vy[0].to_i32,
        chamber.outlet_vx[1].to_i32, chamber.outlet_vy[1].to_i32,
        chamber.outlet_vx[2].to_i32, chamber.outlet_vy[2].to_i32,
        chamber.outlet_vx[3].to_i32, chamber.outlet_vy[3].to_i32,
        OUTLET_FILL
      )

      # 4. Circular chamber arc walls (precomputed, 0 trig/frame)
      s = 0
      while s < ARC_SEGMENTS
        Citrine.draw_line(@arc1_x[s], @arc1_y[s], @arc1_x[s + 1], @arc1_y[s + 1], WALL_COLOR)
        Citrine.draw_line(@arc2_x[s], @arc2_y[s], @arc2_x[s + 1], @arc2_y[s + 1], WALL_COLOR)
        s += 1
      end

      # 5. Tube wall outlines & inlet backstop cap
      Citrine.draw_line(chamber.inlet_vx[0].to_i32, chamber.inlet_vy[0].to_i32, chamber.inlet_vx[1].to_i32, chamber.inlet_vy[1].to_i32, INLET_WALL)
      Citrine.draw_line(chamber.inlet_vx[3].to_i32, chamber.inlet_vy[3].to_i32, chamber.inlet_vx[2].to_i32, chamber.inlet_vy[2].to_i32, INLET_WALL)
      Citrine.draw_line(chamber.inlet_vx[1].to_i32, chamber.inlet_vy[1].to_i32, chamber.inlet_vx[2].to_i32, chamber.inlet_vy[2].to_i32, INLET_WALL)

      Citrine.draw_line(chamber.outlet_vx[0].to_i32, chamber.outlet_vy[0].to_i32, chamber.outlet_vx[1].to_i32, chamber.outlet_vy[1].to_i32, OUTLET_WALL)
      Citrine.draw_line(chamber.outlet_vx[3].to_i32, chamber.outlet_vy[3].to_i32, chamber.outlet_vx[2].to_i32, chamber.outlet_vy[2].to_i32, OUTLET_WALL)

      # 6. Corner lip pins
      p = 0
      while p < 4
        Citrine.draw_circle(chamber.pin_x[p].to_i32, chamber.pin_y[p].to_i32, 3, PIN_COLOR)
        p += 1
      end

      # 7. Spinning 4-blade windmill (filled thick paddles + rounded tips + central hub)
      cx = windmill.cx
      cy = windmill.cy
      inv_len = 1.0_f32 / windmill.blade_len
      ht = windmill.blade_half_thick

      k = 0
      while k < Config::BLADE_COUNT
        tx = windmill.tip_x[k]
        ty = windmill.tip_y[k]
        # Unit perpendicular for blade quad half-width
        nx = -(ty - cy) * inv_len * ht
        ny = (tx - cx) * inv_len * ht

        Citrine.draw_quad(
          (cx + nx).to_i32, (cy + ny).to_i32,
          (tx + nx).to_i32, (ty + ny).to_i32,
          (tx - nx).to_i32, (ty - ny).to_i32,
          (cx - nx).to_i32, (cy - ny).to_i32,
          BLADE_COLOR
        )
        Citrine.draw_circle(tx.to_i32, ty.to_i32, ht.to_i32, BLADE_COLOR)
        Citrine.draw_line(cx.to_i32, cy.to_i32, tx.to_i32, ty.to_i32, BLADE_CORE)
        k += 1
      end
      Citrine.draw_circle(cx.to_i32, cy.to_i32, windmill.hub_radius.to_i32, HUB_COLOR)
      Citrine.draw_circle(cx.to_i32, cy.to_i32, 5, Color::White)

      # 8. Active Verlet balls (hoisted SoA pointers -> 0 getter calls/ball)
      cap = pool.capacity
      pa = pool.active
      px = pool.x
      py = pool.y
      pr = pool.radius
      pc = pool.color_idx
      bi = 0
      while bi < cap
        if pa[bi] != 0
          bx = px[bi].to_i32
          by = py[bi].to_i32
          br = pr[bi].to_i32
          if bx > -16 && bx < 656 && by > -16 && by < 464
            Citrine.draw_circle(bx, by, br, ball_color(pc[bi]))
          end
        end
        bi += 1
      end
    end

    def free
      return if @freed
      @freed = true
      @arc1_x.free
      @arc1_y.free
      @arc2_x.free
      @arc2_y.free
    end
  end
end
