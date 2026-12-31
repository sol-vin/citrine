# Citrine 2D Graphics DSL & Affine Transformation Pipeline
# Modular engine abstraction - require "citrine/draw2d"

require "../citrine"

module Citrine
  # Advanced 2D Immediate-Mode Graphics DSL featuring an affine transformation matrix stack,
  # arbitrary-pivot rotated primitives, rotated text, rounded rectangles, stroke/fill styling,
  # and zero-allocation frame batching.
  module Draw2D
    # 2D Affine Transformation Matrix (3x2 row-major representation):
    # [ a   c   tx ]
    # [ b   d   ty ]
    # [ 0   0    1 ]
    struct Transform2D
      property a : Float32
      property b : Float32
      property c : Float32
      property d : Float32
      property tx : Float32
      property ty : Float32

      def initialize(
        @a : Float32 = 1.0_f32,
        @b : Float32 = 0.0_f32,
        @c : Float32 = 0.0_f32,
        @d : Float32 = 1.0_f32,
        @tx : Float32 = 0.0_f32,
        @ty : Float32 = 0.0_f32,
      )
      end

      # Returns identity affine transform.
      def self.identity : Transform2D
        Transform2D.new(1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32)
      end

      # Creates a pure translation transform.
      def self.translation(x : Number, y : Number) : Transform2D
        Transform2D.new(1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, x.to_f32, y.to_f32)
      end

      # Creates a scale transform with optional origin pivot.
      def self.scaling(sx : Number, sy : Number, ox : Number = 0.0, oy : Number = 0.0) : Transform2D
        fsx = sx.to_f32
        fsy = sy.to_f32
        fox = ox.to_f32
        foy = oy.to_f32
        tx = fox - fox * fsx
        ty = foy - foy * fsy
        Transform2D.new(fsx, 0.0_f32, 0.0_f32, fsy, tx, ty)
      end

      # Creates a rotation transform (in degrees) around an arbitrary origin pivot (ox, oy).
      def self.rotation(deg : Number, ox : Number = 0.0, oy : Number = 0.0) : Transform2D
        rad = deg.to_f32 * (Math::PI.to_f32 / 180.0_f32)
        c = Math.cos(rad).to_f32
        s = Math.sin(rad).to_f32
        fox = ox.to_f32
        foy = oy.to_f32
        # T(ox, oy) * R(rad) * T(-ox, -oy)
        tx = fox - fox * c + foy * s
        ty = foy - fox * s - foy * c
        Transform2D.new(c, s, -s, c, tx, ty)
      end

      # Multiplies two affine matrices (`self * other`).
      def *(other : Transform2D) : Transform2D
        Transform2D.new(
          @a * other.a + @c * other.b,
          @b * other.a + @d * other.b,
          @a * other.c + @c * other.d,
          @b * other.c + @d * other.d,
          @a * other.tx + @c * other.ty + @tx,
          @b * other.tx + @d * other.ty + @ty
        )
      end

      # Transforms a point's X coordinate by this affine matrix with zero heap allocations.
      def transform_x(x : Number, y : Number) : Float32
        fx = x.to_f32
        fy = y.to_f32
        @a * fx + @c * fy + @tx
      end

      # Transforms a point's Y coordinate by this affine matrix with zero heap allocations.
      def transform_y(x : Number, y : Number) : Float32
        fx = x.to_f32
        fy = y.to_f32
        @b * fx + @d * fy + @ty
      end

      # Transforms a point (x, y) by this affine matrix.
      def transform_point(x : Number, y : Number) : Tuple(Float32, Float32)
        {transform_x(x, y), transform_y(x, y)}
      end
    end

    # Active styling configuration for Draw2D primitives.
    struct Style
      property fill_enabled : Bool
      property fill_color : Color
      property stroke_enabled : Bool
      property stroke_color : Color
      property stroke_weight : Float32

      def initialize(
        @fill_enabled : Bool = true,
        @fill_color : Color = Color::White,
        @stroke_enabled : Bool = false,
        @stroke_color : Color = Color::Black,
        @stroke_weight : Float32 = 1.0_f32,
      )
      end
    end

    @@fill_enabled : Bool = true
    @@fill_color : Color = Color::White
    @@stroke_enabled : Bool = false
    @@stroke_color : Color = Color::Black
    @@stroke_weight : Float32 = 1.0_f32
    @@style_bool_stack = Array(Bool).new(64)
    @@style_color_stack = Array(Color).new(64)
    @@style_weight_stack = Array(Float32).new(32)

    @@mat_a : Float32 = 1.0_f32
    @@mat_b : Float32 = 0.0_f32
    @@mat_c : Float32 = 0.0_f32
    @@mat_d : Float32 = 1.0_f32
    @@mat_tx : Float32 = 0.0_f32
    @@mat_ty : Float32 = 0.0_f32
    @@mat_stack = Array(Float32).new(192)

    private def self.xf_x(x : Number, y : Number) : Float32
      @@mat_a * x.to_f32 + @@mat_c * y.to_f32 + @@mat_tx
    end

    private def self.xf_y(x : Number, y : Number) : Float32
      @@mat_b * x.to_f32 + @@mat_d * y.to_f32 + @@mat_ty
    end

    # =========================================================================
    # Styling DSL
    # =========================================================================

    # Sets active solid fill color.
    def self.fill(color : Color)
      @@fill_enabled = true
      @@fill_color = color
    end

    # Disables filling interior of subsequent primitives.
    def self.no_fill
      @@fill_enabled = false
    end

    # Sets active outline stroke color and optional line weight.
    def self.stroke(color : Color, weight : Number? = nil)
      @@stroke_enabled = true
      @@stroke_color = color
      @@stroke_weight = weight.to_f32 if weight
    end

    # Disables outline drawing for subsequent primitives.
    def self.no_stroke
      @@stroke_enabled = false
    end

    # Sets active outline stroke line thickness in pixels.
    def self.stroke_weight(weight : Number)
      @@stroke_weight = weight.to_f32
    end

    # Executes a block with temporary styling, automatically restoring previous style on exit.
    def self.with_style(
      fill : Color? = nil,
      stroke : Color? = nil,
      weight : Number? = nil,
      no_fill : Bool = false,
      no_stroke : Bool = false,
      &block
    )
      @@style_bool_stack.push(@@fill_enabled)
      @@style_bool_stack.push(@@stroke_enabled)
      @@style_color_stack.push(@@fill_color)
      @@style_color_stack.push(@@stroke_color)
      @@style_weight_stack.push(@@stroke_weight)
      if no_fill
        @@fill_enabled = false
      elsif fill
        @@fill_enabled = true
        @@fill_color = fill
      end

      if no_stroke
        @@stroke_enabled = false
      elsif stroke
        @@stroke_enabled = true
        @@stroke_color = stroke
      end

      @@stroke_weight = weight.to_f32 if weight

      begin
        yield
      ensure
        if @@style_weight_stack.size > 0
          @@stroke_weight = @@style_weight_stack.pop
          @@stroke_color = @@style_color_stack.pop
          @@fill_color = @@style_color_stack.pop
          @@stroke_enabled = @@style_bool_stack.pop
          @@fill_enabled = @@style_bool_stack.pop
        end
      end
    end

    # =========================================================================
    # Affine Transformation Matrix Stack
    # =========================================================================

    # Pushes active affine transformation matrix onto the stack with 0 heap allocations.
    def self.push_matrix
      @@mat_stack.push(@@mat_a)
      @@mat_stack.push(@@mat_b)
      @@mat_stack.push(@@mat_c)
      @@mat_stack.push(@@mat_d)
      @@mat_stack.push(@@mat_tx)
      @@mat_stack.push(@@mat_ty)
    end

    # Restores previous transformation matrix from the stack with 0 heap allocations.
    def self.pop_matrix
      if @@mat_stack.size >= 6
        @@mat_ty = @@mat_stack.pop
        @@mat_tx = @@mat_stack.pop
        @@mat_d = @@mat_stack.pop
        @@mat_c = @@mat_stack.pop
        @@mat_b = @@mat_stack.pop
        @@mat_a = @@mat_stack.pop
      end
    end

    # Resets the transformation matrix to identity.
    def self.load_identity
      @@mat_a = 1.0_f32
      @@mat_b = 0.0_f32
      @@mat_c = 0.0_f32
      @@mat_d = 1.0_f32
      @@mat_tx = 0.0_f32
      @@mat_ty = 0.0_f32
    end

    # Applies a 2D translation offset in-place with 0 heap allocations.
    def self.translate(x : Number, y : Number)
      fx = x.to_f32
      fy = y.to_f32
      @@mat_tx = @@mat_a * fx + @@mat_c * fy + @@mat_tx
      @@mat_ty = @@mat_b * fx + @@mat_d * fy + @@mat_ty
    end

    # Applies a 2D rotation (in degrees) around an optional pivot origin (ox, oy) in-place with 0 heap allocations.
    def self.rotate(deg : Number, ox : Number = 0.0, oy : Number = 0.0)
      rad = deg.to_f32 * (Math::PI.to_f32 / 180.0_f32)
      c = Math.cos(rad).to_f32
      s = Math.sin(rad).to_f32
      fox = ox.to_f32
      foy = oy.to_f32
      rtx = fox - fox * c + foy * s
      rty = foy - fox * s - foy * c

      na = @@mat_a * c + @@mat_c * s
      nb = @@mat_b * c + @@mat_d * s
      nc = -@@mat_a * s + @@mat_c * c
      nd = -@@mat_b * s + @@mat_d * c
      ntx = @@mat_a * rtx + @@mat_c * rty + @@mat_tx
      nty = @@mat_b * rtx + @@mat_d * rty + @@mat_ty

      @@mat_a = na
      @@mat_b = nb
      @@mat_c = nc
      @@mat_d = nd
      @@mat_tx = ntx
      @@mat_ty = nty
    end

    # Applies a 2D scale factor with optional origin pivot in-place with 0 heap allocations.
    def self.scale(sx : Number, sy : Number, ox : Number = 0.0, oy : Number = 0.0)
      fsx = sx.to_f32
      fsy = sy.to_f32
      fox = ox.to_f32
      foy = oy.to_f32
      stx = fox - fox * fsx
      sty = foy - foy * fsy

      ntx = @@mat_a * stx + @@mat_c * sty + @@mat_tx
      nty = @@mat_b * stx + @@mat_d * sty + @@mat_ty
      @@mat_a = @@mat_a * fsx
      @@mat_b = @@mat_b * fsx
      @@mat_c = @@mat_c * fsy
      @@mat_d = @@mat_d * fsy
      @@mat_tx = ntx
      @@mat_ty = nty
    end

    # Executes a block within a scoped transformation, guaranteed to restore the matrix on exit.
    def self.transform(
      x : Number = 0.0,
      y : Number = 0.0,
      rotation : Number = 0.0,
      scale : Number = 1.0,
      scale_y : Number? = nil,
      origin : Vector2? = nil,
      &block
    )
      push_matrix
      ox = origin ? origin.x : 0.0_f32
      oy = origin ? origin.y : 0.0_f32
      translate(x, y) if x != 0.0 || y != 0.0
      rotate(rotation, ox, oy) if rotation != 0.0
      sy = scale_y || scale
      self.scale(scale, sy, ox, oy) if scale != 1.0 || sy != 1.0
      begin
        yield
      ensure
        pop_matrix
      end
    end

    # Convenience scoped rotation block.
    def self.rotated(deg : Number, origin : Vector2? = nil, &block)
      push_matrix
      ox = origin ? origin.x : 0.0_f32
      oy = origin ? origin.y : 0.0_f32
      rotate(deg, ox, oy)
      begin
        yield
      ensure
        pop_matrix
      end
    end

    # =========================================================================
    # Primitives DSL
    # =========================================================================

    # Clears screen buffer with solid background color.
    def self.clear(color : Color)
      Citrine.clear_background(color)
    end

    # Alias for clear(color) matching Processing conventions.
    def self.background(color : Color)
      clear(color)
    end

    # Draws a 2D line segment between (x1, y1) and (x2, y2).
    def self.line(
      x1 : Number, y1 : Number,
      x2 : Number, y2 : Number,
      color : Color? = nil,
      weight : Number? = nil,
    )
      tx1 = xf_x(x1, y1)
      ty1 = xf_y(x1, y1)
      tx2 = xf_x(x2, y2)
      ty2 = xf_y(x2, y2)
      col = color || (@@stroke_enabled ? @@stroke_color : @@fill_color)
      Citrine.draw_line(tx1.to_i32, ty1.to_i32, tx2.to_i32, ty2.to_i32, col)
    end

    # Draws a triangle between vertices (x1, y1), (x2, y2), (x3, y3).
    def self.triangle(
      x1 : Number, y1 : Number,
      x2 : Number, y2 : Number,
      x3 : Number, y3 : Number,
      fill : Color? = nil,
      stroke : Color? = nil,
      weight : Number? = nil,
    )
      tx1 = xf_x(x1, y1)
      ty1 = xf_y(x1, y1)
      tx2 = xf_x(x2, y2)
      ty2 = xf_y(x2, y2)
      tx3 = xf_x(x3, y3)
      ty3 = xf_y(x3, y3)

      f_col = fill || (@@fill_enabled ? @@fill_color : nil)
      if f_col
        Citrine.draw_triangle(tx1, ty1, tx2, ty2, tx3, ty3, f_col)
      end

      s_col = stroke || (@@stroke_enabled ? @@stroke_color : nil)
      if s_col
        Citrine.draw_line(tx1.to_i32, ty1.to_i32, tx2.to_i32, ty2.to_i32, s_col)
        Citrine.draw_line(tx2.to_i32, ty2.to_i32, tx3.to_i32, ty3.to_i32, s_col)
        Citrine.draw_line(tx3.to_i32, ty3.to_i32, tx1.to_i32, ty1.to_i32, s_col)
      end
    end

    # Draws a quadrilateral defined by four vertices (x1, y1) through (x4, y4).
    def self.quad(
      x1 : Number, y1 : Number,
      x2 : Number, y2 : Number,
      x3 : Number, y3 : Number,
      x4 : Number, y4 : Number,
      fill : Color? = nil,
      stroke : Color? = nil,
    )
      tx1 = xf_x(x1, y1)
      ty1 = xf_y(x1, y1)
      tx2 = xf_x(x2, y2)
      ty2 = xf_y(x2, y2)
      tx3 = xf_x(x3, y3)
      ty3 = xf_y(x3, y3)
      tx4 = xf_x(x4, y4)
      ty4 = xf_y(x4, y4)

      f_col = fill || (@@fill_enabled ? @@fill_color : nil)
      if f_col
        Citrine.draw_triangle(tx1, ty1, tx2, ty2, tx3, ty3, f_col)
        Citrine.draw_triangle(tx1, ty1, tx3, ty3, tx4, ty4, f_col)
      end

      s_col = stroke || (@@stroke_enabled ? @@stroke_color : nil)
      if s_col
        Citrine.draw_line(tx1.to_i32, ty1.to_i32, tx2.to_i32, ty2.to_i32, s_col)
        Citrine.draw_line(tx2.to_i32, ty2.to_i32, tx3.to_i32, ty3.to_i32, s_col)
        Citrine.draw_line(tx3.to_i32, ty3.to_i32, tx4.to_i32, ty4.to_i32, s_col)
        Citrine.draw_line(tx4.to_i32, ty4.to_i32, tx1.to_i32, ty1.to_i32, s_col)
      end
    end

    # Draws a rectangle with support for arbitrary rotation, custom pivot origin,
    # rounded corners, and fill/stroke styling.
    def self.rect(
      x : Number, y : Number,
      w : Number, h : Number,
      rotation : Number = 0.0,
      origin : Vector2? = nil,
      radius : Number = 0.0,
      fill : Color? = nil,
      stroke : Color? = nil,
      weight : Number? = nil,
    )
      fx = x.to_f32
      fy = y.to_f32
      fw = w.to_f32
      fh = h.to_f32
      frad = radius.to_f32

      f_col = fill || (@@fill_enabled ? @@fill_color : nil)
      s_col = stroke || (@@stroke_enabled ? @@stroke_color : nil)
      sw = (weight || @@stroke_weight).to_f32

      if rotation != 0.0 || origin
        # Calculate local transform with rotation around origin (zero heap tuple allocations)
        ox = origin ? origin.x : 0.0_f32
        oy = origin ? origin.y : 0.0_f32
        cur_m = Transform2D.new(@@mat_a, @@mat_b, @@mat_c, @@mat_d, @@mat_tx, @@mat_ty)
        combined = cur_m * Transform2D.rotation(rotation, ox, oy)
        p0x = combined.transform_x(fx, fy)
        p0y = combined.transform_y(fx, fy)
        p1x = combined.transform_x(fx + fw, fy)
        p1y = combined.transform_y(fx + fw, fy)
        p2x = combined.transform_x(fx + fw, fy + fh)
        p2y = combined.transform_y(fx + fw, fy + fh)
        p3x = combined.transform_x(fx, fy + fh)
        p3y = combined.transform_y(fx, fy + fh)

        if f_col
          Citrine.draw_triangle(p0x, p0y, p1x, p1y, p2x, p2y, f_col)
          Citrine.draw_triangle(p0x, p0y, p2x, p2y, p3x, p3y, f_col)
        end

        if s_col
          Citrine.draw_line(p0x.to_i32, p0y.to_i32, p1x.to_i32, p1y.to_i32, s_col)
          Citrine.draw_line(p1x.to_i32, p1y.to_i32, p2x.to_i32, p2y.to_i32, s_col)
          Citrine.draw_line(p2x.to_i32, p2y.to_i32, p3x.to_i32, p3y.to_i32, s_col)
          Citrine.draw_line(p3x.to_i32, p3y.to_i32, p0x.to_i32, p0y.to_i32, s_col)
        end
        return
      end

      # No local rotation: check for rounded rectangle
      if frad > 0.0_f32
        draw_rounded_rect(fx, fy, fw, fh, frad, f_col, s_col, sw)
        return
      end

      # Axis-aligned with matrix stack transform (zero heap tuple allocations)
      p0x = xf_x(fx, fy)
      p0y = xf_y(fx, fy)
      p1x = xf_x(fx + fw, fy)
      p1y = xf_y(fx + fw, fy)
      p2x = xf_x(fx + fw, fy + fh)
      p2y = xf_y(fx + fw, fy + fh)
      p3x = xf_x(fx, fy + fh)
      p3y = xf_y(fx, fy + fh)

      if f_col
        Citrine.draw_triangle(p0x, p0y, p1x, p1y, p2x, p2y, f_col)
        Citrine.draw_triangle(p0x, p0y, p2x, p2y, p3x, p3y, f_col)
      end

      if s_col
        Citrine.draw_line(p0x.to_i32, p0y.to_i32, p1x.to_i32, p1y.to_i32, s_col)
        Citrine.draw_line(p1x.to_i32, p1y.to_i32, p2x.to_i32, p2y.to_i32, s_col)
        Citrine.draw_line(p2x.to_i32, p2y.to_i32, p3x.to_i32, p3y.to_i32, s_col)
        Citrine.draw_line(p3x.to_i32, p3y.to_i32, p0x.to_i32, p0y.to_i32, s_col)
      end
    end

    private def self.draw_rounded_rect(
      x : Float32, y : Float32,
      w : Float32, h : Float32,
      r : Float32,
      f_col : Color?, s_col : Color?, sw : Float32,
    )
      max_r = Math.min(w, h) * 0.5_f32
      r = Math.min(r, max_r)

      # Decompose rounded rectangle into central cross quads + 4 corner fan discs
      if f_col
        # Center horizontal body
        quad(x, y + r, x + w, y + r, x + w, y + h - r, x, y + h - r, fill: f_col)
        # Top tab
        quad(x + r, y, x + w - r, y, x + w - r, y + r, x + r, y + r, fill: f_col)
        # Bottom tab
        quad(x + r, y + h - r, x + w - r, y + h - r, x + w - r, y + h, x + r, y + h, fill: f_col)
        # 4 Corner discs
        draw_corner_fan(x + r, y + r, r, 180.0_f32, 270.0_f32, f_col)
        draw_corner_fan(x + w - r, y + r, r, 270.0_f32, 360.0_f32, f_col)
        draw_corner_fan(x + w - r, y + h - r, r, 0.0_f32, 90.0_f32, f_col)
        draw_corner_fan(x + r, y + h - r, r, 90.0_f32, 180.0_f32, f_col)
      end

      if s_col
        # 4 straight border lines
        line(x + r, y, x + w - r, y, color: s_col, weight: sw)
        line(x + w, y + r, x + w, y + h - r, color: s_col, weight: sw)
        line(x + w - r, y + h, x + r, y + h, color: s_col, weight: sw)
        line(x, y + h - r, x, y + r, color: s_col, weight: sw)
      end
    end

    private def self.draw_corner_fan(cx : Float32, cy : Float32, r : Float32, start_deg : Float32, end_deg : Float32, col : Color)
      steps = 4
      step_deg = (end_deg - start_deg) / steps.to_f32
      rad0 = start_deg * (Math::PI.to_f32 / 180.0_f32)
      prev_x = cx + Math.cos(rad0) * r
      prev_y = cy + Math.sin(rad0) * r

      steps.times do |i|
        cur_deg = start_deg + (i + 1) * step_deg
        rad = cur_deg * (Math::PI.to_f32 / 180.0_f32)
        cur_x = cx + Math.cos(rad) * r
        cur_y = cy + Math.sin(rad) * r
        triangle(cx, cy, prev_x, prev_y, cur_x, cur_y, fill: col)
        prev_x = cur_x
        prev_y = cur_y
      end
    end

    # Draws a circle centered at (cx, cy) with radius r.
    def self.circle(
      cx : Number, cy : Number,
      r : Number,
      fill : Color? = nil,
      stroke : Color? = nil,
    )
      ellipse(cx, cy, r.to_f32 * 2.0_f32, r.to_f32 * 2.0_f32, fill: fill, stroke: stroke)
    end

    # Draws an ellipse centered at (cx, cy) with width w and height h.
    def self.ellipse(
      cx : Number, cy : Number,
      w : Number, h : Number,
      fill : Color? = nil,
      stroke : Color? = nil,
    )
      rx = w.to_f32 * 0.5_f32
      ry = h.to_f32 * 0.5_f32
      tcx = xf_x(cx, cy)
      tcy = xf_y(cx, cy)
      f_col = fill || (@@fill_enabled ? @@fill_color : nil)
      if f_col
        # Dispatched to native circle rasterizer with rotation-invariant Euclidean basis scale
        sx = Math.sqrt(@@mat_a * @@mat_a + @@mat_b * @@mat_b).to_f32
        sy = Math.sqrt(@@mat_c * @@mat_c + @@mat_d * @@mat_d).to_f32
        avg_r = (rx * sx + ry * sy) * 0.5_f32
        Citrine.draw_circle(tcx.to_i32, tcy.to_i32, avg_r, f_col)
      end
    end

    # Draws a regular star shape centered at (cx, cy) with given points, inner radius, and outer radius.
    # Streams transformed triangle fan wedges and stroke segments directly to GS with 0 heap allocations!
    def self.star(
      cx : Number, cy : Number,
      points : Int32 = 5,
      inner_r : Number = 10.0,
      outer_r : Number = 25.0,
      fill : Color? = nil,
      stroke : Color? = nil,
    )
      return if points < 2
      fcx = cx.to_f32
      fcy = cy.to_f32
      rin = inner_r.to_f32
      rout = outer_r.to_f32
      total_verts = points * 2
      step = (Math::PI.to_f32 * 2.0_f32) / total_verts.to_f32
      half_pi = Math::PI.to_f32 * 0.5_f32

      f_col = fill || (@@fill_enabled ? @@fill_color : nil)
      s_col = stroke || (@@stroke_enabled ? @@stroke_color : nil)
      return unless f_col || s_col

      tcx = xf_x(fcx, fcy)
      tcy = xf_y(fcx, fcy)

      ang0 = -half_pi
      px0 = fcx + Math.cos(ang0).to_f32 * rout
      py0 = fcy + Math.sin(ang0).to_f32 * rout
      first_tx = xf_x(px0, py0)
      first_ty = xf_y(px0, py0)
      prev_tx = first_tx
      prev_ty = first_ty

      i = 1
      while i <= total_verts
        if i == total_verts
          cur_tx = first_tx
          cur_ty = first_ty
        else
          r = (i & 1) == 0 ? rout : rin
          angle = i.to_f32 * step - half_pi
          px = fcx + Math.cos(angle).to_f32 * r
          py = fcy + Math.sin(angle).to_f32 * r
          cur_tx = xf_x(px, py)
          cur_ty = xf_y(px, py)
        end

        if f_col
          Citrine.draw_triangle(tcx, tcy, prev_tx, prev_ty, cur_tx, cur_ty, f_col)
        end
        if s_col
          Citrine.draw_line(prev_tx.to_i32, prev_ty.to_i32, cur_tx.to_i32, cur_ty.to_i32, s_col)
        end

        prev_tx = cur_tx
        prev_ty = cur_ty
        i += 1
      end
    end

    # Draws arbitrary polygon defined by an array of Vector2 vertices with 0 heap allocations.
    def self.polygon(
      points : Array(Vector2),
      fill : Color? = nil,
      stroke : Color? = nil,
    )
      n = points.size
      return if n < 3

      f_col = fill || (@@fill_enabled ? @@fill_color : nil)
      if f_col
        p0 = points[0]
        tx0 = xf_x(p0.x, p0.y)
        ty0 = xf_y(p0.x, p0.y)
        p_prev = points[1]
        prev_x = xf_x(p_prev.x, p_prev.y)
        prev_y = xf_y(p_prev.x, p_prev.y)
        i = 2
        while i < n
          pi = points[i]
          cur_x = xf_x(pi.x, pi.y)
          cur_y = xf_y(pi.x, pi.y)
          Citrine.draw_triangle(tx0, ty0, prev_x, prev_y, cur_x, cur_y, f_col)
          prev_x = cur_x
          prev_y = cur_y
          i += 1
        end
      end

      s_col = stroke || (@@stroke_enabled ? @@stroke_color : nil)
      if s_col
        i = 0
        while i < n
          next_i = (i + 1) % n
          pa = points[i]
          pb = points[next_i]
          ax = xf_x(pa.x, pa.y).to_i32
          ay = xf_y(pa.x, pa.y).to_i32
          bx = xf_x(pb.x, pb.y).to_i32
          by = xf_y(pb.x, pb.y).to_i32
          Citrine.draw_line(ax, ay, bx, by, s_col)
          i += 1
        end
      end
    end

    # =========================================================================
    # Rotated & Formatted Text DSL
    # =========================================================================

    # Renders text string with optional rotation angle (in degrees), pivot origin,
    # font size, color, and horizontal alignment (:left, :center, :right).
    def self.text(
      string : String,
      x : Number, y : Number,
      size : Int32 = 16,
      color : Color = Color::White,
      rotation : Number = 0.0,
      origin : Vector2? = nil,
      align : Symbol = :left,
    )
      fx = x.to_f32
      fy = y.to_f32

      # Approximate font metrics for alignment (standard 8x16 bitmap glyph ratio: 0.55 * size)
      char_w = size.to_f32 * 0.55_f32
      str_w = string.size.to_f32 * char_w

      adj_x = case align
              when :center then fx - (str_w * 0.5_f32)
              when :right  then fx - str_w
              else              fx
              end

      if rotation == 0.0 && !origin && @@mat_b == 0.0_f32 && @@mat_c == 0.0_f32
        # Simple axis-aligned text
        tx = xf_x(adj_x, fy)
        ty = xf_y(adj_x, fy)
        Citrine.draw_text(string, tx.to_i32, ty.to_i32, size, color)
        return
      end

      # Rotated text rendering via affine transformed glyph quads
      rot_adv = size.to_f32 * 0.86_f32
      rot_str_w = string.bytesize.to_f32 * rot_adv
      rot_adj_x = case align
                  when :center then fx - (rot_str_w * 0.5_f32)
                  when :right  then fx - rot_str_w
                  else              fx
                  end
      ox = origin ? origin.x : 0.0_f32
      oy = origin ? origin.y : 0.0_f32
      rot_mat = Transform2D.rotation(rotation, ox, oy)
      cur_m = Transform2D.new(@@mat_a, @@mat_b, @@mat_c, @@mat_d, @@mat_tx, @@mat_ty)
      combined = cur_m * Transform2D.translation(rot_adj_x, fy) * rot_mat

      # Render each ASCII glyph along the affine-rotated baseline
      ci = 0
      slen = string.bytesize
      while ci < slen
        if string.byte_at(ci) != 32_u8
          gx = ci.to_f32 * rot_adv
          px = combined.transform_x(gx, 0.0_f32)
          py = combined.transform_y(gx, 0.0_f32)
          Citrine.draw_text(string[ci, 1], (px - size.to_f32 * 0.35_f32).to_i32, (py - size.to_f32 * 0.45_f32).to_i32, size, color)
        end
        ci += 1
      end
    end

    # Convenience card container with background fill, border stroke, and optional rounded corners.
    def self.card(
      x : Number, y : Number,
      w : Number, h : Number,
      radius : Number = 4.0,
      fill : Color = Color.new(25_u8, 30_u8, 42_u8, 240_u8),
      stroke : Color = Color.new(65_u8, 75_u8, 95_u8, 255_u8),
      &block
    )
      rect(x, y, w, h, radius: radius, fill: fill, stroke: stroke, weight: 1.5_f32)
      transform(x: x, y: y) do
        yield
      end
    end

    # =========================================================================
    # 2D Texture Drawing & Palette Swapping DSL
    # =========================================================================

    @@current_palette : UInt32? = nil
    @@palette_stack = Array(UInt32?).new(8)

    # Sets active GS CLUT buffer pointer to the specified palette handle.
    def self.set_palette(palette : Palette | UInt32?)
      handle = palette.is_a?(Palette) ? palette.handle : palette
      @@current_palette = handle
      Citrine.set_palette(handle) if handle
    end

    # Executes a block with a scoped palette, restoring the previous palette on exit.
    def self.with_palette(palette : Palette | UInt32?, &block)
      @@palette_stack.push(@@current_palette)
      set_palette(palette)
      begin
        yield
      ensure
        prev = @@palette_stack.size > 0 ? @@palette_stack.pop : nil
        set_palette(prev)
      end
    end

    def self.resolve_origin_x(origin : Symbol | Vector2?, width : Float32) : Float32
      case origin
      when :center, :top_center, :center_top, :bottom_center, :center_bottom
        width * 0.5_f32
      when :center_right, :right_center, :top_right, :right_top, :bottom_right, :right_bottom
        width
      when Vector2
        origin.x
      else
        0.0_f32
      end
    end

    def self.resolve_origin_y(origin : Symbol | Vector2?, height : Float32) : Float32
      case origin
      when :center, :center_left, :left_center, :center_right, :right_center
        height * 0.5_f32
      when :bottom_center, :center_bottom, :bottom_left, :left_bottom, :bottom_right, :right_bottom
        height
      when Vector2
        origin.y
      else
        0.0_f32
      end
    end

    # Resolves origin preset symbol or Vector2 into pixel offset (ox, oy).
    def self.resolve_origin(origin : Symbol | Vector2?, width : Float32, height : Float32) : Tuple(Float32, Float32)
      {resolve_origin_x(origin, width), resolve_origin_y(origin, height)}
    end

    # Draws a texture in 2D mode with support for custom width/height, arbitrary rotation,
    # origin anchor presets (:center, :bottom_center, etc.), scaling, color tinting,
    # horizontal/vertical mirroring (flip_x, flip_y), source UV cropping, and palette swapping.
    def self.draw_texture(
      texture : Texture | UInt32,
      x : Number = 0, y : Number = 0,
      width : Number? = nil,
      height : Number? = nil,
      rotation : Number = 0.0,
      origin : Symbol | Vector2? = nil,
      scale : Number = 1.0,
      scale_y : Number? = nil,
      tint : Color = Color::White,
      flip_x : Bool = false,
      flip_y : Bool = false,
      src : Rect? = nil,
      dest : Rect? = nil,
      palette : Palette | UInt32? = nil,
    )
      # Apply temporary palette if specified
      if palette
        with_palette(palette) do
          draw_texture(
            texture, x, y, width: width, height: height,
            rotation: rotation, origin: origin, scale: scale, scale_y: scale_y,
            tint: tint, flip_x: flip_x, flip_y: flip_y, src: src, dest: dest, palette: nil
          )
        end
        return
      end

      tex_w = texture.is_a?(Texture) ? texture.width.to_f32 : 64.0_f32
      tex_h = texture.is_a?(Texture) ? texture.height.to_f32 : 64.0_f32
      tex_handle = texture.is_a?(Texture) ? texture.handle : texture.to_u32

      # Determine source rectangle
      sx = src ? src.x : 0.0_f32
      sy = src ? src.y : 0.0_f32
      sw = src ? src.width : tex_w
      sh = src ? src.height : tex_h

      # Determine destination dimensions
      base_w = width ? width.to_f32 : sw
      base_h = height ? height.to_f32 : sh
      fw = (dest ? dest.width : base_w) * scale.to_f32
      fh = (dest ? dest.height : base_h) * (scale_y ? scale_y.to_f32 : scale.to_f32)
      dx = dest ? dest.x : x.to_f32
      dy = dest ? dest.y : y.to_f32

      # Resolve origin pivot (zero heap tuple allocations)
      ox = resolve_origin_x(origin, fw)
      oy = resolve_origin_y(origin, fh)

      rot = rotation.to_f32

      # Hardware Fast-Path Check:
      # If no rotation, no skew in matrix stack, no flip, and no scaling:
      # Emit as axis-aligned GS_PRIM_SPRITE via draw_texture_rec!
      if rot == 0.0_f32 && @@mat_b == 0.0_f32 && @@mat_c == 0.0_f32 && !flip_x && !flip_y && fw == sw && fh == sh && @@mat_a == 1.0_f32 && @@mat_d == 1.0_f32
        tx = xf_x(dx - ox, dy - oy)
        ty = xf_y(dx - ox, dy - oy)
        Citrine.draw_texture_rec(tex_handle, sx, sy, sw, sh, tx, ty, tint)
        return
      end

      # General Affine Path:
      # Bit 0: flip_x, Bit 1: flip_y
      flip_flags = 0_u8
      flip_flags |= 1_u8 if flip_x
      flip_flags |= 2_u8 if flip_y

      # If matrix stack has transform, combine destination with matrix stack
      if @@mat_a != 1.0_f32 || @@mat_d != 1.0_f32 ||
         @@mat_tx != 0.0_f32 || @@mat_ty != 0.0_f32 ||
         @@mat_b != 0.0_f32 || @@mat_c != 0.0_f32
        tx = xf_x(dx, dy)
        ty = xf_y(dx, dy)
        Citrine.draw_texture_pro(
          tex_handle,
          sx, sy, sw, sh,
          tx, ty, fw * @@mat_a.abs, fh * @@mat_d.abs,
          rot, ox, oy,
          tint, flip_flags
        )
      else
        Citrine.draw_texture_pro(
          tex_handle,
          sx, sy, sw, sh,
          dx, dy, fw, fh,
          rot, ox, oy,
          tint, flip_flags
        )
      end
    end

    # Convenience alias for draw_texture matching Draw2D DSL naming conventions.
    def self.texture(
      texture : Texture | UInt32,
      x : Number = 0, y : Number = 0,
      width : Number? = nil,
      height : Number? = nil,
      rotation : Number = 0.0,
      origin : Symbol | Vector2? = nil,
      scale : Number = 1.0,
      scale_y : Number? = nil,
      tint : Color = Color::White,
      flip_x : Bool = false,
      flip_y : Bool = false,
      src : Rect? = nil,
      dest : Rect? = nil,
      palette : Palette | UInt32? = nil,
    )
      draw_texture(
        texture, x, y, width: width, height: height,
        rotation: rotation, origin: origin, scale: scale, scale_y: scale_y,
        tint: tint, flip_x: flip_x, flip_y: flip_y, src: src, dest: dest, palette: palette
      )
    end

    # Renders bitmap font text using a `Font` loaded from `.cbf` (`CBF1`) with affine translation support.
    def self.font_text(
      font : Font,
      text : String,
      x : Number, y : Number,
      size : Number? = nil,
      color : Color? = nil,
    ) : Nil
      tx = xf_x(x, y)
      ty = xf_y(x, y)
      col = color || @@fill_color
      eff_sz = size ? size.to_i32 : font.size
      font.draw(text, tx.to_i32, ty.to_i32, eff_sz, col)
    end
  end
end
