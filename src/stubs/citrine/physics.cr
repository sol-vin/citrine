# Citrine Physics 2D & Fixed-Point Subsystem
# Modular engine abstraction - require "citrine/physics"

# Q16.16 fixed-point numeric type for deterministic physics simulations,
# large-world coordinates, and hardware integer math on PlayStation 2 R5900.
struct FixedPoint
  ONE  = 0x0001_0000
  HALF = 0x0000_8000

  # Raw 32-bit signed Q16.16 integer representation (16 integer bits, 16 fractional bits).
  property raw : Int32

  # Creates a `FixedPoint` instance from a raw Q16.16 integer value.
  def initialize(@raw : Int32 = 0)
  end

  # Creates a `FixedPoint` directly from a raw signed 32-bit Q16.16 integer.
  def self.from_raw(raw : Int32) : FixedPoint
    FixedPoint.new(raw)
  end

  # Converts a 32-bit floating point number to Q16.16 fixed-point.
  def self.from_float(f : Float32) : FixedPoint
    FixedPoint.new((f * 65536.0_f32).to_i32)
  end

  # Converts a 32-bit signed integer to Q16.16 fixed-point.
  def self.from_int(i : Int32) : FixedPoint
    FixedPoint.new(i << 16)
  end

  # Hardware-exact signed Q16.16 multiplication `((a * b) >> 16)`.
  # Lowered directly to inline R5900 `mult` `HI:LO` instructions on PS2.
  def self.mul16(a : Int32, b : Int32) : Int32
    ((a.to_i64 * b.to_i64) >> 16).to_i32
  end

  # Hardware-exact signed Q16.16 division `((a << 16) / b)` with zero-divisor saturation.
  # Lowered to `Citrine_FixedDiv16` 64-by-32 GPR restoring divider on PS2.
  def self.div16(a : Int32, b : Int32) : Int32
    if b == 0
      return a < 0 ? (-2147483647 - 1) : 2147483647
    end
    q = (a.to_i64 << 16).tdiv(b.to_i64)
    if q > 2147483647_i64
      2147483647
    elsif q < -2147483648_i64
      -2147483647 - 1
    else
      q.to_i32
    end
  end

  # Converts this fixed-point value back to Float32.
  def to_float : Float32
    @raw.to_f32 / 65536.0_f32
  end

  # Alias for `#to_float`.
  def to_f32 : Float32
    @raw.to_f32 / 65536.0_f32
  end

  # Arithmetic right-shift (`>> 16`) returning floor integer portion.
  def to_int : Int32
    @raw >> 16
  end

  # Unary negation.
  def - : FixedPoint
    FixedPoint.new(0 - @raw)
  end

  # Absolute value.
  def abs : FixedPoint
    FixedPoint.new(@raw < 0 ? (0 - @raw) : @raw)
  end

  # Fixed-point addition.
  def +(other : FixedPoint) : FixedPoint
    FixedPoint.new(@raw + other.raw)
  end

  # Fixed-point subtraction.
  def -(other : FixedPoint) : FixedPoint
    FixedPoint.new(@raw - other.raw)
  end

  # Hardware-exact Q16.16 multiplication via R5900 `mult` `HI:LO` accumulator.
  def *(other : FixedPoint) : FixedPoint
    FixedPoint.new(FixedPoint.mul16(@raw, other.raw))
  end

  # Hardware-exact Q16.16 division via 64-by-32 R5900 `Citrine_FixedDiv16`.
  def /(other : FixedPoint) : FixedPoint
    FixedPoint.new(FixedPoint.div16(@raw, other.raw))
  end

  def ==(other : FixedPoint) : Bool
    @raw == other.raw
  end

  def !=(other : FixedPoint) : Bool
    @raw != other.raw
  end

  def <(other : FixedPoint) : Bool
    @raw < other.raw
  end

  def <=(other : FixedPoint) : Bool
    @raw <= other.raw
  end

  def >(other : FixedPoint) : Bool
    @raw > other.raw
  end

  def >=(other : FixedPoint) : Bool
    @raw >= other.raw
  end
end

# 2D Axis-Aligned Bounding Box (AABB) for broadphase collision detection.
struct AABB
  # Upper-left X coordinate.
  property x : Float32
  # Upper-left Y coordinate.
  property y : Float32
  # Box width.
  property w : Float32
  # Box height.
  property h : Float32

  # Creates an AABB bounding box.
  def initialize(@x : Float32, @y : Float32, @w : Float32, @h : Float32)
  end

  # Returns true if this bounding box overlaps with `other` AABB.
  def overlaps?(other : AABB) : Bool
    @x < (other.x + other.w) && (@x + @w) > other.x &&
      @y < (other.y + other.h) && (@y + @h) > other.y
  end

  # Returns true if point `(px, py)` lies inside the bounding box.
  def contains?(px : Float32, py : Float32) : Bool
    px >= @x && px <= (@x + @w) && py >= @y && py <= (@y + @h)
  end
end

# 2D Circle collider defined by center and radius.
struct CircleCollider
  # Center X coordinate.
  property x : Float32
  # Center Y coordinate.
  property y : Float32
  # Circle radius.
  property radius : Float32

  # Creates a circle collider.
  def initialize(@x : Float32, @y : Float32, @radius : Float32)
  end

  # Returns true if this circle intersects with `other` circle collider.
  def overlaps?(other : CircleCollider) : Bool
    dx = @x - other.x
    dy = @y - other.y
    r_sum = @radius + other.radius
    (dx * dx + dy * dy) <= (r_sum * r_sum)
  end

  # Returns true if this circle intersects with axis-aligned bounding `box`.
  def overlaps_aabb?(box : AABB) : Bool
    nearest_x = Citrine::Physics2D.clamp(@x, box.x, box.x + box.w)
    nearest_y = Citrine::Physics2D.clamp(@y, box.y, box.y + box.h)
    dx = @x - nearest_x
    dy = @y - nearest_y
    (dx * dx + dy * dy) <= (@radius * @radius)
  end
end

module Citrine
  # 2D physics math helpers, intersection tests, and Verlet integration primitives.
  module Physics2D
    # Clamps `val` within `[min_val, max_val]`.
    def self.clamp(val : Float32, min_val : Float32, max_val : Float32) : Float32
      if val < min_val
        min_val
      elsif val > max_val
        max_val
      else
        val
      end
    end

    # Checks intersection between two 2D rectangles.
    def self.check_collision_recs(x1 : Float32, y1 : Float32, w1 : Float32, h1 : Float32,
                                  x2 : Float32, y2 : Float32, w2 : Float32, h2 : Float32) : Bool
      x1 < (x2 + w2) && (x1 + w1) > x2 && y1 < (y2 + h2) && (y1 + h1) > y2
    end

    # Checks intersection between two circles.
    def self.check_collision_circles(x1 : Float32, y1 : Float32, r1 : Float32,
                                     x2 : Float32, y2 : Float32, r2 : Float32) : Bool
      dx = x1 - x2
      dy = y1 - y2
      r_sum = r1 + r2
      (dx * dx + dy * dy) <= (r_sum * r_sum)
    end

    # Checks intersection between circle and rectangle.
    def self.check_collision_circle_rec(cx : Float32, cy : Float32, radius : Float32,
                                        rx : Float32, ry : Float32, rw : Float32, rh : Float32) : Bool
      nearest_x = clamp(cx, rx, rx + rw)
      nearest_y = clamp(cy, ry, ry + rh)
      dx = cx - nearest_x
      dy = cy - nearest_y
      (dx * dx + dy * dy) <= (radius * radius)
    end
  end

  # Verlet-integrated point particle for cloth, rope, and soft-body simulations.
  struct VerletParticle
    # Current X position.
    property x : Float32
    # Current Y position.
    property y : Float32
    # Previous X position used for velocity deduction.
    property old_x : Float32
    # Previous Y position used for velocity deduction.
    property old_y : Float32
    # Accumulated acceleration along X-axis.
    property ax : Float32
    # Accumulated acceleration along Y-axis.
    property ay : Float32

    # Creates a Verlet particle at `(x, y)` with zero initial velocity.
    def initialize(@x : Float32, @y : Float32)
      @old_x = @x
      @old_y = @y
      @ax = 0.0_f32
      @ay = 0.0_f32
    end

    # Advances particle simulation by `dt` seconds under gravitational force `gravity`.
    def update(dt : Float32, gravity : Float32, damping : Float32 = 0.98_f32)
      vx = (@x - @old_x) * damping
      vy = (@y - @old_y) * damping

      @old_x = @x
      @old_y = @y

      dt_sq = dt * dt
      @x += vx + @ax * dt_sq
      @y += vy + (@ay + gravity) * dt_sq

      @ax = 0.0_f32
      @ay = 0.0_f32
    end

    # Returns implicit horizontal Verlet velocity (`x - old_x`).
    def vx : Float32
      @x - @old_x
    end

    # Returns implicit vertical Verlet velocity (`y - old_y`).
    def vy : Float32
      @y - @old_y
    end

    # Sets implicit velocity by adjusting `(old_x, old_y)` relative to current position.
    def set_velocity(nvx : Float32, nvy : Float32)
      @old_x = @x - nvx
      @old_y = @y - nvy
    end

    # Accumulates acceleration `(fx, fy)` for the next Verlet integration step.
    def add_force(fx : Float32, fy : Float32)
      @ax += fx
      @ay += fy
    end

    # Constrains particle within bounding rectangle and handles elastic collision restitution.
    def constrain(min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32, bounce : Float32 = 0.7_f32)
      if @x < min_x
        vx = (@x - @old_x) * bounce
        @x = min_x
        @old_x = @x + vx
      elsif @x > max_x
        vx = (@x - @old_x) * bounce
        @x = max_x
        @old_x = @x + vx
      end

      if @y < min_y
        vy = (@y - @old_y) * bounce
        @y = min_y
        @old_y = @y + vy
      elsif @y > max_y
        vy = (@y - @old_y) * bounce
        @y = max_y
        @old_y = @y + vy
      end
    end
  end
end
