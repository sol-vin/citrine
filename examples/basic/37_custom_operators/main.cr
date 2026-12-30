# ==============================================================================
# Basic 37 — Custom Operators
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Operators
# ==============================================================================
# Operators such as `+`, `==`, and `[]` are regular methods in Crystal and can
# be defined directly on user types for expressive domain math.

AXIS_X_INDEX =  0
AXIS_Y_INDEX =  1
ORIGIN_X     = 40
ORIGIN_Y     = 60
DELTA_X      = 15
DELTA_Y      = -5

# === FEATURE: Defining `def +`, `def ==`, and `def []` Operator Methods ===
class GridOffset
  getter x : Int32
  getter y : Int32

  def initialize(@x : Int32, @y : Int32)
  end

  def +(other : GridOffset) : GridOffset
    GridOffset.new(@x + other.x, @y + other.y)
  end

  def ==(other : GridOffset) : Bool
    @x == other.x && @y == other.y
  end

  def [](axis : Int32) : Int32
    axis == AXIS_X_INDEX ? @x : @y
  end
end

start_pos = GridOffset.new(ORIGIN_X, ORIGIN_Y)
step_vec = GridOffset.new(DELTA_X, DELTA_Y)
moved_pos = start_pos + step_vec
expected = GridOffset.new(ORIGIN_X + DELTA_X, ORIGIN_Y + DELTA_Y)

puts "[37_custom_operators] start + step => [#{moved_pos[AXIS_X_INDEX]}, #{moved_pos[AXIS_Y_INDEX]}]"
puts "[37_custom_operators] moved == expected: #{moved_pos == expected}"
