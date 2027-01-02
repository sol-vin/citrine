# Mark a high-frequency transient struct as Tier-1 Scratch-only so accidental heap escape is rejected at compile-time.
annotation ScratchOnly
end

annotation NoHeapEscape
end

module TextAlign
  Left   = 0
  Center = 1
  Right  = 2
end

struct Pointer(T)
  # Frees memory block on PS2 EE managed heap (maps to `Citrine_PointerFree` on PS2).
  def free : Nil
    GC.free(self.as(Void*))
    nil
  end

  # Allocates memory block, yields to block, and automatically deallocates upon block exit (RAII)
  def self.open(size : Int, &block : Pointer(T) ->)
    ptr = Pointer(T).malloc(size)
    begin
      yield ptr
    ensure
      ptr.free
    end
  end
end

# Generates a typed zero-overhead hardware C-ABI descriptor wrapper around a 16-byte-aligned `Pointer(UInt32)`.
macro native_descriptor!(type_name, words = 8, &block)
  class {{type_name}}
    WORDS = {{words}}
    getter raw : Pointer(UInt32)
    @freed : Bool

    def initialize
      @raw = Pointer(UInt32).malloc({{words}}, 0_u32)
      @freed = false
    end

    def self.wrap(ptr : Pointer(UInt32)) : {{type_name}}
      inst = {{type_name}}.new
      inst.raw.free
      inst.set_external_raw!(ptr)
      inst
    end

    def set_external_raw!(ptr : Pointer(UInt32)) : Nil
      @raw = ptr
      @freed = true
      nil
    end

    def [](idx : Int32) : UInt32
      @raw[idx]
    end

    def []=(idx : Int32, val : UInt32 | Int32) : UInt32
      u = val.to_u32!
      @raw[idx] = u
      u
    end

    def address : UInt64
      @raw.address
    end

    def to_unsafe : Pointer(UInt32)
      @raw
    end

    def free : Nil
      return if @freed
      @freed = true
      @raw.free
      nil
    end

    {% stmts = block.body.is_a?(Expressions) ? block.body.expressions : [block.body] %}
    {% next_slot = 0 %}
    {% for stmt in stmts %}
      {% if stmt.is_a?(Call) && stmt.receiver.is_a?(Nop) && ["u32", "i32", "f32", "bool", "ptr", "flags"].includes?(stmt.name.stringify) %}
        {% fname = stmt.args[0].id %}
        {% slot_idx = next_slot %}
        {% if stmt.named_args %}
          {% for na in stmt.named_args %}
            {% if na.name.stringify == "slot" || na.name.stringify == "at" %}
              {% slot_idx = na.value %}
            {% end %}
          {% end %}
        {% end %}
        {% next_slot = slot_idx + 1 %}
        {% if stmt.name.stringify == "u32" %}
          def {{fname}} : UInt32
            @raw[{{slot_idx}}]
          end

          def {{fname}}=(val : UInt32 | Int32) : UInt32
            u = val.to_u32!
            @raw[{{slot_idx}}] = u
            u
          end
        {% elsif stmt.name.stringify == "i32" %}
          def {{fname}} : Int32
            @raw[{{slot_idx}}].to_i32!
          end

          def {{fname}}=(val : Int32 | UInt32) : Int32
            @raw[{{slot_idx}}] = val.to_u32!
            val.to_i32!
          end
        {% elsif stmt.name.stringify == "bool" %}
          def {{fname}} : Bool
            @raw[{{slot_idx}}] != 0_u32
          end

          def {{fname}}=(val : Bool) : Bool
            @raw[{{slot_idx}}] = val ? 1_u32 : 0_u32
            val
          end
        {% elsif stmt.name.stringify == "f32" %}
          def {{fname}} : Float32
            Pointer(Float32).new(@raw.address)[{{slot_idx}}]
          end

          def {{fname}}=(val : Float32) : Float32
            Pointer(Float32).new(@raw.address)[{{slot_idx}}] = val
            val
          end
        {% elsif stmt.name.stringify == "ptr" %}
          {% elem_t = stmt.args.size >= 2 ? stmt.args[1] : "UInt32".id %}
          def {{fname}} : Pointer({{elem_t}})
            Pointer({{elem_t}}).new(@raw[{{slot_idx}}].to_u64)
          end

          def {{fname}}=(p : Pointer({{elem_t}})) : Nil
            @raw[{{slot_idx}}] = (p.address & 0xFFFFFFFF_u32).to_u32
            nil
          end

          def {{fname}}_address : UInt32
            @raw[{{slot_idx}}]
          end
        {% elsif stmt.name.stringify == "flags" %}
          {% enum_t = stmt.args[1] %}
          def {{fname}} : {{enum_t}}
            {{enum_t}}.new(@raw[{{slot_idx}}])
          end

          def {{fname}}=(val : {{enum_t}}) : UInt32
            u = val.value.to_u32!
            @raw[{{slot_idx}}] = u
            u
          end

          def {{fname}}=(val : UInt32 | Int32) : UInt32
            u = val.to_u32!
            @raw[{{slot_idx}}] = u
            u
          end
        {% end %}
      {% else %}
        {{stmt}}
      {% end %}
    {% end %}
  end
end

# 2D mathematical vector with single-precision floating point coordinates.
struct Vector2
  # Horizontal coordinate.
  property x : Float32
  # Vertical coordinate.
  property y : Float32

  # Creates a 2D vector from single-precision floats.
  def initialize(@x : Float32, @y : Float32)
  end

  # Creates a 2D vector converting arbitrary numeric types to Float32.
  def initialize(x : Number, y : Number)
    @x = x.to_f32
    @y = y.to_f32
  end

  # Adds two 2D vectors component-wise.
  def +(other : Vector2) : Vector2
    Vector2.new(@x + other.x, @y + other.y)
  end

  # Subtracts two 2D vectors component-wise.
  def -(other : Vector2) : Vector2
    Vector2.new(@x - other.x, @y - other.y)
  end

  # Scales 2D vector by numeric scalar.
  def *(scalar : Number) : Vector2
    Vector2.new(@x * scalar.to_f32, @y * scalar.to_f32)
  end

  # Divides 2D vector by numeric scalar.
  def /(scalar : Number) : Vector2
    s = scalar.to_f32
    Vector2.new(@x / s, @y / s)
  end

  def self.zero : Vector2
    Vector2.new(0.0_f32, 0.0_f32)
  end

  def self.one : Vector2
    Vector2.new(1.0_f32, 1.0_f32)
  end

  def dot(other : Vector2) : Float32
    @x * other.x + @y * other.y
  end

  def length_squared : Float32
    @x * @x + @y * @y
  end

  def length : Float32
    ::Math.sqrt(@x * @x + @y * @y).to_f32
  end
end

# 2D Axis-Aligned Rectangle defined by position (x, y) and size (width, height).
struct Rect
  # Horizontal position of top-left corner.
  property x : Float32
  # Vertical position of top-left corner.
  property y : Float32
  # Width of rectangle.
  property width : Float32
  # Height of rectangle.
  property height : Float32

  # Creates a rectangle from Float32 values.
  def initialize(@x : Float32, @y : Float32, @width : Float32, @height : Float32)
  end

  # Creates a rectangle converting arbitrary numeric types to Float32.
  def initialize(x : Number, y : Number, width : Number, height : Number)
    @x = x.to_f32
    @y = y.to_f32
    @width = width.to_f32
    @height = height.to_f32
  end

  # Returns true if point (px, py) is contained within this rectangle.
  def contains?(px : Number, py : Number) : Bool
    fx = px.to_f32
    fy = py.to_f32
    fx >= @x && fx <= (@x + @width) && fy >= @y && fy <= (@y + @height)
  end

  # Returns true if this rectangle intersects with other rectangle.
  def intersects?(other : Rect) : Bool
    !(@x + @width < other.x || other.x + other.width < @x ||
      @y + @height < other.y || other.y + other.height < @y)
  end

  # Returns a new rectangle offset by (dx, dy).
  def offset(dx : Number, dy : Number) : Rect
    Rect.new(@x + dx.to_f32, @y + dy.to_f32, @width, @height)
  end
end

alias Rectangle = Rect

# 3D mathematical vector with single-precision floating point coordinates.
struct Vector3
  # X coordinate.
  property x : Float32
  # Y coordinate.
  property y : Float32
  # Z coordinate.
  property z : Float32

  # Creates a 3D vector from single-precision floats.
  def initialize(@x : Float32, @y : Float32, @z : Float32)
  end

  # Creates a 3D vector converting arbitrary numeric types to Float32.
  def initialize(x : Number, y : Number, z : Number)
    @x = x.to_f32
    @y = y.to_f32
    @z = z.to_f32
  end

  def self.zero : Vector3
    Vector3.new(0.0_f32, 0.0_f32, 0.0_f32)
  end

  def self.one : Vector3
    Vector3.new(1.0_f32, 1.0_f32, 1.0_f32)
  end

  def self.up : Vector3
    Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
  end

  def self.down : Vector3
    Vector3.new(0.0_f32, -1.0_f32, 0.0_f32)
  end

  def self.right : Vector3
    Vector3.new(1.0_f32, 0.0_f32, 0.0_f32)
  end

  def self.left : Vector3
    Vector3.new(-1.0_f32, 0.0_f32, 0.0_f32)
  end

  def self.forward : Vector3
    Vector3.new(0.0_f32, 0.0_f32, -1.0_f32)
  end

  def self.back : Vector3
    Vector3.new(0.0_f32, 0.0_f32, 1.0_f32)
  end

  def +(other : Vector3) : Vector3
    Vector3.new(@x + other.x, @y + other.y, @z + other.z)
  end

  def -(other : Vector3) : Vector3
    Vector3.new(@x - other.x, @y - other.y, @z - other.z)
  end

  def *(scalar : Number) : Vector3
    s = scalar.to_f32
    Vector3.new(@x * s, @y * s, @z * s)
  end

  def /(scalar : Number) : Vector3
    s = scalar.to_f32
    Vector3.new(@x / s, @y / s, @z / s)
  end

  def dot(other : Vector3) : Float32
    @x * other.x + @y * other.y + @z * other.z
  end

  def cross(other : Vector3) : Vector3
    Vector3.new(
      @y * other.z - @z * other.y,
      @z * other.x - @x * other.z,
      @x * other.y - @y * other.x
    )
  end

  def length_squared : Float32
    @x * @x + @y * @y + @z * @z
  end

  def length : Float32
    ::Math.sqrt(@x * @x + @y * @y + @z * @z).to_f32
  end
end

# 3D Camera descriptor for Graphics Synthesizer perspective rendering.
struct Camera3D
  # Eye position in 3D world space.
  property position : Vector3
  # Point the camera is focused on in 3D space.
  property target : Vector3
  # Up vector defining roll orientation (typically (0, 1, 0)).
  property up : Vector3
  # Field of view along Y axis in degrees.
  property fovy : Float32
  # Projection type: 0 for Perspective, 1 for Orthographic.
  property projection : Int32

  # Creates a 3D camera with target and optional orientation parameters.
  def initialize(@position : Vector3, @target : Vector3, @up : Vector3 = Vector3.new(0.0, 1.0, 0.0), @fovy : Float32 = 45.0_f32, @projection : Int32 = 0)
  end
end

# 32-bit RGBA color representation matching GS PSMCT32 pixel format.
struct Color
  # Red channel component (0-255).
  property r : UInt8
  # Green channel component (0-255).
  property g : UInt8
  # Blue channel component (0-255).
  property b : UInt8
  # Alpha opacity component (0 = transparent, 255 = fully opaque).
  property a : UInt8

  # Creates a color with 8-bit unsigned integer channels.
  def initialize(@r : UInt8, @g : UInt8, @b : UInt8, @a : UInt8 = 255_u8)
  end

  # Creates a color converting arbitrary integer types to UInt8.
  def initialize(r : Int, g : Int, b : Int, a : Int = 255)
    @r = r.to_u8
    @g = g.to_u8
    @b = b.to_u8
    @a = a.to_u8
  end

  # Creates a color from a 24-bit `0xRRGGBB` hex integer and optional alpha (`0..255`).
  def self.hex(rgb : UInt32 | Int32 | Int64, a : Int = 255) : Color
    u = rgb.to_u32!
    Color.new(((u >> 16) & 0xFF_u32).to_u8, ((u >> 8) & 0xFF_u32).to_u8, (u & 0xFF_u32).to_u8, a.clamp(0, 255).to_u8)
  end

  # Alias for `Color.hex(rgb, a)`.
  def self.from_hex(rgb : UInt32 | Int32 | Int64, a : Int = 255) : Color
    hex(rgb, a)
  end

  # Returns a copy of `color` with alpha multiplied by `alpha` (`0.0..1.0`).
  def self.fade(color : Color, alpha : Number) : Color
    color.fade(alpha)
  end

  # Returns a copy of this color with explicit 8-bit alpha (`0..255`).
  def with_alpha(new_a : Int) : Color
    Color.new(@r, @g, @b, new_a.clamp(0, 255).to_u8)
  end

  # Alias for `#with_alpha(new_a)`.
  def alpha(new_a : Int) : Color
    with_alpha(new_a)
  end

  # Returns a copy of this color with alpha scaled by `factor` (`0.0..1.0`).
  def fade(factor : Number) : Color
    f = factor.to_f32.clamp(0.0_f32, 1.0_f32)
    Color.new(@r, @g, @b, (@a.to_f32 * f + 0.5_f32).to_i32.clamp(0, 255).to_u8)
  end

  # Packs channels into GS `PSMCT32` `0xAABBGGRR` 32-bit unsigned integer format.
  def to_u32 : UInt32
    @r.to_u32 | (@g.to_u32 << 8) | (@b.to_u32 << 16) | (@a.to_u32 << 24)
  end

  # ===========================================================================
  # Predefined Color Palette (`Citrine::Color::WHITE` / `Color::White`)
  # ===========================================================================

  # Neutrals & Achromatics
  WHITE           = Color.new(255_u8, 255_u8, 255_u8, 255_u8)
  RAYWHITE        = Color.new(245_u8, 245_u8, 245_u8, 255_u8)
  RAY_WHITE       = RAYWHITE
  SNOW            = Color.new(255_u8, 250_u8, 250_u8, 255_u8)
  IVORY           = Color.new(255_u8, 255_u8, 240_u8, 255_u8)
  GHOST_WHITE     = Color.new(248_u8, 248_u8, 255_u8, 255_u8)
  GHOSTWHITE      = GHOST_WHITE
  WHITE_SMOKE     = Color.new(245_u8, 245_u8, 245_u8, 255_u8)
  WHITESMOKE      = WHITE_SMOKE
  GAINSBORO       = Color.new(220_u8, 220_u8, 220_u8, 255_u8)
  LIGHT_GRAY      = Color.new(200_u8, 200_u8, 200_u8, 255_u8)
  LIGHTGRAY       = LIGHT_GRAY
  LIGHT_GREY      = LIGHT_GRAY
  LIGHTGREY       = LIGHT_GRAY
  SILVER          = Color.new(192_u8, 192_u8, 192_u8, 255_u8)
  GRAY            = Color.new(128_u8, 128_u8, 128_u8, 255_u8)
  GREY            = GRAY
  SLATE_GRAY      = Color.new(112_u8, 128_u8, 144_u8, 255_u8)
  SLATEGRAY       = SLATE_GRAY
  SLATE_GREY      = SLATE_GRAY
  SLATEGREY       = SLATE_GRAY
  DIM_GRAY        = Color.new(105_u8, 105_u8, 105_u8, 255_u8)
  DIMGRAY         = DIM_GRAY
  DIM_GREY        = DIM_GRAY
  DIMGREY         = DIM_GRAY
  DARK_GRAY       = Color.new(80_u8, 80_u8, 80_u8, 255_u8)
  DARKGRAY        = DARK_GRAY
  DARK_GREY       = DARK_GRAY
  DARKGREY        = DARK_GRAY
  CHARCOAL        = Color.new(54_u8, 69_u8, 79_u8, 255_u8)
  DARK_SLATE_GRAY = Color.new(47_u8, 79_u8, 79_u8, 255_u8)
  DARKSLATEGRAY   = DARK_SLATE_GRAY
  DARK_SLATE_GREY = DARK_SLATE_GRAY
  DARKSLATEGREY   = DARK_SLATE_GRAY
  JET             = Color.new(34_u8, 34_u8, 34_u8, 255_u8)
  BLACK           = Color.new(0_u8, 0_u8, 0_u8, 255_u8)
  TRANSPARENT     = Color.new(0_u8, 0_u8, 0_u8, 0_u8)
  BLANK           = TRANSPARENT

  # Reds & Pinks
  RED         = Color.new(255_u8, 0_u8, 0_u8, 255_u8)
  LIGHT_RED   = Color.new(255_u8, 102_u8, 102_u8, 255_u8)
  LIGHTRED    = LIGHT_RED
  DARK_RED    = Color.new(139_u8, 0_u8, 0_u8, 255_u8)
  DARKRED     = DARK_RED
  MAROON      = Color.new(190_u8, 33_u8, 55_u8, 255_u8)
  CRIMSON     = Color.new(220_u8, 20_u8, 60_u8, 255_u8)
  FIREBRICK   = Color.new(178_u8, 34_u8, 34_u8, 255_u8)
  INDIAN_RED  = Color.new(205_u8, 92_u8, 92_u8, 255_u8)
  INDIANRED   = INDIAN_RED
  SCARLET     = Color.new(255_u8, 36_u8, 0_u8, 255_u8)
  RUBY        = Color.new(224_u8, 17_u8, 95_u8, 255_u8)
  TOMATO      = Color.new(255_u8, 99_u8, 71_u8, 255_u8)
  CORAL       = Color.new(255_u8, 127_u8, 80_u8, 255_u8)
  LIGHT_CORAL = Color.new(240_u8, 128_u8, 128_u8, 255_u8)
  LIGHTCORAL  = LIGHT_CORAL
  SALMON      = Color.new(250_u8, 128_u8, 114_u8, 255_u8)
  PINK        = Color.new(255_u8, 109_u8, 194_u8, 255_u8)
  LIGHT_PINK  = Color.new(255_u8, 182_u8, 193_u8, 255_u8)
  LIGHTPINK   = LIGHT_PINK
  HOT_PINK    = Color.new(255_u8, 105_u8, 180_u8, 255_u8)
  HOTPINK     = HOT_PINK
  DEEP_PINK   = Color.new(255_u8, 20_u8, 147_u8, 255_u8)
  DEEPPINK    = DEEP_PINK
  ROSE        = Color.new(255_u8, 0_u8, 127_u8, 255_u8)

  # Oranges, Yellows & Browns
  ORANGE       = Color.new(255_u8, 165_u8, 0_u8, 255_u8)
  DARK_ORANGE  = Color.new(255_u8, 140_u8, 0_u8, 255_u8)
  DARKORANGE   = DARK_ORANGE
  ORANGE_RED   = Color.new(255_u8, 69_u8, 0_u8, 255_u8)
  ORANGERED    = ORANGE_RED
  PEACH        = Color.new(255_u8, 218_u8, 185_u8, 255_u8)
  APRICOT      = Color.new(251_u8, 206_u8, 177_u8, 255_u8)
  AMBER        = Color.new(255_u8, 191_u8, 0_u8, 255_u8)
  CITRINE      = Color.new(228_u8, 208_u8, 10_u8, 255_u8)
  GOLD         = Color.new(255_u8, 203_u8, 0_u8, 255_u8)
  GOLDENROD    = Color.new(218_u8, 165_u8, 32_u8, 255_u8)
  YELLOW       = Color.new(255_u8, 255_u8, 0_u8, 255_u8)
  LIGHT_YELLOW = Color.new(255_u8, 255_u8, 224_u8, 255_u8)
  LIGHTYELLOW  = LIGHT_YELLOW
  LEMON        = Color.new(255_u8, 247_u8, 0_u8, 255_u8)
  CREAM        = Color.new(255_u8, 253_u8, 208_u8, 255_u8)
  KHAKI        = Color.new(240_u8, 230_u8, 140_u8, 255_u8)
  DARK_KHAKI   = Color.new(189_u8, 183_u8, 107_u8, 255_u8)
  DARKKHAKI    = DARK_KHAKI
  WHEAT        = Color.new(245_u8, 222_u8, 179_u8, 255_u8)
  BEIGE        = Color.new(211_u8, 176_u8, 131_u8, 255_u8)
  TAN          = Color.new(210_u8, 180_u8, 140_u8, 255_u8)
  PERU         = Color.new(205_u8, 133_u8, 63_u8, 255_u8)
  CHOCOLATE    = Color.new(210_u8, 105_u8, 30_u8, 255_u8)
  SIENNA       = Color.new(160_u8, 82_u8, 45_u8, 255_u8)
  SADDLE_BROWN = Color.new(139_u8, 69_u8, 19_u8, 255_u8)
  SADDLEBROWN  = SADDLE_BROWN
  BROWN        = Color.new(127_u8, 106_u8, 79_u8, 255_u8)
  DARK_BROWN   = Color.new(76_u8, 63_u8, 47_u8, 255_u8)
  DARKBROWN    = DARK_BROWN
  BRONZE       = Color.new(205_u8, 127_u8, 50_u8, 255_u8)
  COPPER       = Color.new(184_u8, 115_u8, 51_u8, 255_u8)

  # Greens
  GREEN            = Color.new(0_u8, 255_u8, 0_u8, 255_u8)
  LIME             = Color.new(0_u8, 158_u8, 47_u8, 255_u8)
  LIME_GREEN       = Color.new(50_u8, 205_u8, 50_u8, 255_u8)
  LIMEGREEN        = LIME_GREEN
  DARK_GREEN       = Color.new(0_u8, 117_u8, 44_u8, 255_u8)
  DARKGREEN        = DARK_GREEN
  LIGHT_GREEN      = Color.new(144_u8, 238_u8, 144_u8, 255_u8)
  LIGHTGREEN       = LIGHT_GREEN
  PALE_GREEN       = Color.new(152_u8, 251_u8, 152_u8, 255_u8)
  PALEGREEN        = PALE_GREEN
  SPRING_GREEN     = Color.new(0_u8, 255_u8, 127_u8, 255_u8)
  SPRINGGREEN      = SPRING_GREEN
  CHARTREUSE       = Color.new(127_u8, 255_u8, 0_u8, 255_u8)
  LAWN_GREEN       = Color.new(124_u8, 252_u8, 0_u8, 255_u8)
  LAWNGREEN        = LAWN_GREEN
  YELLOW_GREEN     = Color.new(154_u8, 205_u8, 50_u8, 255_u8)
  YELLOWGREEN      = YELLOW_GREEN
  FOREST_GREEN     = Color.new(34_u8, 139_u8, 34_u8, 255_u8)
  FORESTGREEN      = FOREST_GREEN
  SEA_GREEN        = Color.new(46_u8, 139_u8, 87_u8, 255_u8)
  SEAGREEN         = SEA_GREEN
  EMERALD          = Color.new(80_u8, 200_u8, 120_u8, 255_u8)
  JADE             = Color.new(0_u8, 168_u8, 107_u8, 255_u8)
  MINT             = Color.new(62_u8, 180_u8, 137_u8, 255_u8)
  OLIVE            = Color.new(128_u8, 128_u8, 0_u8, 255_u8)
  DARK_OLIVE_GREEN = Color.new(85_u8, 107_u8, 47_u8, 255_u8)
  DARKOLIVEGREEN   = DARK_OLIVE_GREEN

  # Cyans & Blues
  CYAN            = Color.new(0_u8, 255_u8, 255_u8, 255_u8)
  AQUA            = CYAN
  LIGHT_CYAN      = Color.new(224_u8, 255_u8, 255_u8, 255_u8)
  LIGHTCYAN       = LIGHT_CYAN
  DARK_CYAN       = Color.new(0_u8, 139_u8, 139_u8, 255_u8)
  DARKCYAN        = DARK_CYAN
  TEAL            = Color.new(0_u8, 128_u8, 128_u8, 255_u8)
  TURQUOISE       = Color.new(64_u8, 224_u8, 208_u8, 255_u8)
  AQUAMARINE      = Color.new(127_u8, 255_u8, 212_u8, 255_u8)
  SKY_BLUE        = Color.new(102_u8, 191_u8, 255_u8, 255_u8)
  SKYBLUE         = SKY_BLUE
  DEEP_SKY_BLUE   = Color.new(0_u8, 191_u8, 255_u8, 255_u8)
  DEEPSKYBLUE     = DEEP_SKY_BLUE
  LIGHT_BLUE      = Color.new(173_u8, 216_u8, 230_u8, 255_u8)
  LIGHTBLUE       = LIGHT_BLUE
  POWDER_BLUE     = Color.new(176_u8, 224_u8, 230_u8, 255_u8)
  POWDERBLUE      = POWDER_BLUE
  CADET_BLUE      = Color.new(95_u8, 158_u8, 160_u8, 255_u8)
  CADETBLUE       = CADET_BLUE
  STEEL_BLUE      = Color.new(70_u8, 130_u8, 180_u8, 255_u8)
  STEELBLUE       = STEEL_BLUE
  CORNFLOWER_BLUE = Color.new(100_u8, 149_u8, 237_u8, 255_u8)
  CORNFLOWERBLUE  = CORNFLOWER_BLUE
  DODGER_BLUE     = Color.new(30_u8, 144_u8, 255_u8, 255_u8)
  DODGERBLUE      = DODGER_BLUE
  ROYAL_BLUE      = Color.new(65_u8, 105_u8, 225_u8, 255_u8)
  ROYALBLUE       = ROYAL_BLUE
  COBALT          = Color.new(0_u8, 71_u8, 171_u8, 255_u8)
  AZURE           = Color.new(0_u8, 127_u8, 255_u8, 255_u8)
  BLUE            = Color.new(0_u8, 0_u8, 255_u8, 255_u8)
  MEDIUM_BLUE     = Color.new(0_u8, 0_u8, 205_u8, 255_u8)
  MEDIUMBLUE      = MEDIUM_BLUE
  DARK_BLUE       = Color.new(0_u8, 82_u8, 172_u8, 255_u8)
  DARKBLUE        = DARK_BLUE
  NAVY            = Color.new(0_u8, 0_u8, 128_u8, 255_u8)
  MIDNIGHT_BLUE   = Color.new(25_u8, 25_u8, 112_u8, 255_u8)
  MIDNIGHTBLUE    = MIDNIGHT_BLUE

  # Purples, Violets & Magentas
  MAGENTA        = Color.new(255_u8, 0_u8, 255_u8, 255_u8)
  FUCHSIA        = MAGENTA
  DARK_MAGENTA   = Color.new(139_u8, 0_u8, 139_u8, 255_u8)
  DARKMAGENTA    = DARK_MAGENTA
  PURPLE         = Color.new(128_u8, 0_u8, 128_u8, 255_u8)
  DARK_PURPLE    = Color.new(112_u8, 31_u8, 126_u8, 255_u8)
  DARKPURPLE     = DARK_PURPLE
  REBECCA_PURPLE = Color.new(102_u8, 51_u8, 153_u8, 255_u8)
  REBECCAPURPLE  = REBECCA_PURPLE
  INDIGO         = Color.new(75_u8, 0_u8, 130_u8, 255_u8)
  SLATE_BLUE     = Color.new(106_u8, 90_u8, 205_u8, 255_u8)
  SLATEBLUE      = SLATE_BLUE
  VIOLET         = Color.new(135_u8, 60_u8, 190_u8, 255_u8)
  BLUE_VIOLET    = Color.new(138_u8, 43_u8, 226_u8, 255_u8)
  BLUEVIOLET     = BLUE_VIOLET
  ORCHID         = Color.new(218_u8, 112_u8, 214_u8, 255_u8)
  PLUM           = Color.new(221_u8, 160_u8, 221_u8, 255_u8)
  THISTLE        = Color.new(216_u8, 191_u8, 216_u8, 255_u8)
  LAVENDER       = Color.new(230_u8, 230_u8, 250_u8, 255_u8)
  LILAC          = Color.new(200_u8, 162_u8, 200_u8, 255_u8)

  # PascalCase aliases
  White          = WHITE
  RayWhite       = RAYWHITE
  Snow           = SNOW
  Ivory          = IVORY
  GhostWhite     = GHOST_WHITE
  WhiteSmoke     = WHITE_SMOKE
  Gainsboro      = GAINSBORO
  LightGray      = LIGHT_GRAY
  LightGrey      = LIGHT_GRAY
  Silver         = SILVER
  Gray           = GRAY
  Grey           = GRAY
  SlateGray      = SLATE_GRAY
  SlateGrey      = SLATE_GRAY
  DimGray        = DIM_GRAY
  DimGrey        = DIM_GRAY
  DarkGray       = DARK_GRAY
  DarkGrey       = DARK_GRAY
  Charcoal       = CHARCOAL
  DarkSlateGray  = DARK_SLATE_GRAY
  DarkSlateGrey  = DARK_SLATE_GRAY
  Jet            = JET
  Black          = BLACK
  Transparent    = TRANSPARENT
  Blank          = BLANK
  Red            = RED
  LightRed       = LIGHT_RED
  DarkRed        = DARK_RED
  Maroon         = MAROON
  Crimson        = CRIMSON
  Firebrick      = FIREBRICK
  IndianRed      = INDIAN_RED
  Scarlet        = SCARLET
  Ruby           = RUBY
  Tomato         = TOMATO
  Coral          = CORAL
  LightCoral     = LIGHT_CORAL
  Salmon         = SALMON
  Pink           = PINK
  LightPink      = LIGHT_PINK
  HotPink        = HOT_PINK
  DeepPink       = DEEP_PINK
  Rose           = ROSE
  Orange         = ORANGE
  DarkOrange     = DARK_ORANGE
  OrangeRed      = ORANGE_RED
  Peach          = PEACH
  Apricot        = APRICOT
  Amber          = AMBER
  Citrine        = CITRINE
  Gold           = GOLD
  Goldenrod      = GOLDENROD
  Yellow         = YELLOW
  LightYellow    = LIGHT_YELLOW
  Lemon          = LEMON
  Cream          = CREAM
  Khaki          = KHAKI
  DarkKhaki      = DARK_KHAKI
  Wheat          = WHEAT
  Beige          = BEIGE
  Tan            = TAN
  Peru           = PERU
  Chocolate      = CHOCOLATE
  Sienna         = SIENNA
  SaddleBrown    = SADDLE_BROWN
  Brown          = BROWN
  DarkBrown      = DARK_BROWN
  Bronze         = BRONZE
  Copper         = COPPER
  Green          = GREEN
  Lime           = LIME
  LimeGreen      = LIME_GREEN
  DarkGreen      = DARK_GREEN
  LightGreen     = LIGHT_GREEN
  PaleGreen      = PALE_GREEN
  SpringGreen    = SPRING_GREEN
  Chartreuse     = CHARTREUSE
  LawnGreen      = LAWN_GREEN
  YellowGreen    = YELLOW_GREEN
  ForestGreen    = FOREST_GREEN
  SeaGreen       = SEA_GREEN
  Emerald        = EMERALD
  Jade           = JADE
  Mint           = MINT
  Olive          = OLIVE
  DarkOliveGreen = DARK_OLIVE_GREEN
  Cyan           = CYAN
  Aqua           = AQUA
  LightCyan      = LIGHT_CYAN
  DarkCyan       = DARK_CYAN
  Teal           = TEAL
  Turquoise      = TURQUOISE
  Aquamarine     = AQUAMARINE
  SkyBlue        = SKY_BLUE
  DeepSkyBlue    = DEEP_SKY_BLUE
  LightBlue      = LIGHT_BLUE
  PowderBlue     = POWDER_BLUE
  CadetBlue      = CADET_BLUE
  SteelBlue      = STEEL_BLUE
  CornflowerBlue = CORNFLOWER_BLUE
  DodgerBlue     = DODGER_BLUE
  RoyalBlue      = ROYAL_BLUE
  Cobalt         = COBALT
  Azure          = AZURE
  Blue           = BLUE
  MediumBlue     = MEDIUM_BLUE
  DarkBlue       = DARK_BLUE
  Navy           = NAVY
  MidnightBlue   = MIDNIGHT_BLUE
  Magenta        = MAGENTA
  Fuchsia        = FUCHSIA
  DarkMagenta    = DARK_MAGENTA
  Purple         = PURPLE
  DarkPurple     = DARK_PURPLE
  RebeccaPurple  = REBECCA_PURPLE
  Indigo         = INDIGO
  SlateBlue      = SLATE_BLUE
  Violet         = VIOLET
  BlueViolet     = BLUE_VIOLET
  Orchid         = ORCHID
  Plum           = PLUM
  Thistle        = THISTLE
  Lavender       = LAVENDER
  Lilac          = LILAC
end

# Physical DualShock 2 controller button enumeration on PlayStation 2.
enum Button : UInt8
  # DualShock Select button.
  Select = 0
  # Left analog stick click.
  L3 = 1
  # Right analog stick click.
  R3 = 2
  # DualShock Start button.
  Start = 3
  # D-Pad Up button.
  Up = 4
  # D-Pad Right button.
  Right = 5
  # D-Pad Down button.
  Down = 6
  # D-Pad Left button.
  Left = 7
  # Left lower trigger button (L2).
  L2 = 8
  # Right lower trigger button (R2).
  R2 = 9
  # Left upper shoulder button (L1).
  L1 = 10
  # Right upper shoulder button (R1).
  R1 = 11
  # Geometric Triangle button.
  Triangle = 12
  # Geometric Circle button.
  Circle = 13
  # Geometric Cross (X) button.
  Cross = 14
  # Geometric Square button.
  Square = 15

  SELECT   = Select
  START    = Start
  UP       = Up
  RIGHT    = Right
  DOWN     = Down
  LEFT     = Left
  TRIANGLE = Triangle
  CIRCLE   = Circle
  CROSS    = Cross
  SQUARE   = Square
end

require "../citrine/subsystems/controller"

alias Port = Citrine::Port
alias PadButton = Citrine::PadButton
alias Controller = Citrine::Controller
alias VirtualInput = Citrine::VirtualInput

# Color Look-Up Table (CLUT) palette handle for 8-bit (PSMT8) and 4-bit (PSMT4) indexed textures.
struct Palette
  # Hardware palette buffer handle ID in GS VRAM.
  getter handle : UInt32
  # Number of palette color entries (16 or 256).
  getter size : Int32

  # Creates a Palette wrapper with given GPU handle and color count.
  def initialize(@handle : UInt32, @size : Int32 = 256)
  end

  # Loads an indexed CLUT palette file from optical disc or host filesystem.
  def self.load(path : String) : Palette
    Palette.new(Citrine.load_palette(path), 256)
  end

  # Creates a 16-color or 256-color palette in GS VRAM from an array of Colors.
  def self.create(colors : Array(Color)) : Palette
    Palette.new(Citrine.create_palette(colors), colors.size)
  end

  # Swizzles a 256-color palette according to PS2 GS CSM1 hardware layout
  # (swaps entries 8..15 and 16..23 within every 32-entry block).
  def self.swizzle_psmt8(colors : Array(Color)) : Array(Color)
    return colors if colors.size != 256
    swizzled = Array(Color).new(256, Color::Black)
    256.times do |i|
      target_idx = (i & ~0x18) | ((i & 0x08) << 1) | ((i & 0x10) >> 1)
      swizzled[target_idx] = colors[i]
    end
    swizzled
  end
end

# Texture handle referencing image data loaded in Graphics Synthesizer VRAM.
struct Texture
  # Hardware texture allocation handle ID.
  getter handle : UInt32
  # Texture width in pixels.
  getter width : Int32
  # Texture height in pixels.
  getter height : Int32

  # Creates a Texture wrapper with given GPU handle and dimensions.
  def initialize(@handle : UInt32, @width : Int32, @height : Int32)
  end

  # Loads an image file (`.cbt`, `.png`, `.bmp`, `.jpg`, or `.jpeg`) into GS VRAM (`TBP 8960..16383`) and returns a `Texture`.
  def self.load(path : String) : Texture
    h = Citrine.load_texture(path)
    if h == 0_u32
      if path.ends_with?(".png") || path.ends_with?(".bmp") || path.ends_with?(".jpg")
        alt = path[0, path.bytesize - 4] + ".cbt"
        h = Citrine.load_texture(alt)
      elsif path.ends_with?(".jpeg")
        alt = path[0, path.bytesize - 5] + ".cbt"
        h = Citrine.load_texture(alt)
      end
    end
    w = h > 0_u32 ? Citrine.texture_query(h, 1) : 0
    ht = h > 0_u32 ? Citrine.texture_query(h, 2) : 0
    w = 64 if h > 0_u32 && w <= 0
    ht = 64 if h > 0_u32 && ht <= 0
    Texture.new(h, w, ht)
  end

  # Creates a 32-bit RGBA texture directly in GS VRAM from `width * height` PS2-alpha (`0x00..0x80`) packed words.
  def self.create_rgba32(width : Int32, height : Int32, pixels : Pointer(UInt32), bilinear : Bool = false) : Texture
    h = Citrine.upload_texture_raw(width, height, 0, pixels, Pointer(UInt32).null, bilinear ? 1 : 0)
    Texture.new(h, width, height)
  end

  # Creates an 8-bit indexed (`PSMT8`, `0x13`) texture + 256-entry CSM1-swizzled RGBA32 CLUT directly in GS VRAM.
  def self.create_psmt8(width : Int32, height : Int32, pixels : Pointer(UInt8), swizzled_clut : Pointer(UInt32), bilinear : Bool = false) : Texture
    h = Citrine.upload_texture_raw(width, height, 0x13, pixels.as(Pointer(UInt32)), swizzled_clut, bilinear ? 1 : 2)
    Texture.new(h, width, height)
  end

  # Streams updated pixel and/or CSM1-swizzled CLUT buffers into this texture's existing GS VRAM blocks via DMA2.
  def update_raw(pixels : Pointer(Void), swizzled_clut : Pointer(UInt32) = Pointer(UInt32).null) : Bool
    return false if @handle == 0_u32
    Citrine.update_texture_raw(@handle, pixels.as(Pointer(UInt32)), swizzled_clut) != 0
  end

  # Returns the number of free 256-byte GS VRAM blocks remaining in the texture pool (`0..7424`).
  def self.vram_free_blocks : Int32
    Citrine.texture_query(0_u32, 7)
  end

  def valid? : Bool
    @handle > 0_u32 && Citrine.texture_query(@handle, 0) != 0
  end

  def tbp0 : Int32
    Citrine.texture_query(@handle, 3)
  end

  def cbp : Int32
    Citrine.texture_query(@handle, 4)
  end

  def psm : Int32
    Citrine.texture_query(@handle, 5)
  end

  # Draws this texture in 2D mode with optional width/height, rotation, origin anchor, scale, source crop, tint, and palette.
  def draw(
    x : Number, y : Number,
    width : Number? = nil, height : Number? = nil,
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
    if pal = palette
      pal_id = pal.is_a?(Palette) ? pal.handle : pal
      Citrine.set_palette(pal_id)
    end

    sx = src ? src.x : 0.0_f32
    sy = src ? src.y : 0.0_f32
    sw = src ? src.width : @width.to_f32
    sh = src ? src.height : @height.to_f32

    base_w = width ? width.to_f32 : sw
    base_h = height ? height.to_f32 : sh
    sc_x = scale.to_f32
    sc_y = scale_y ? scale_y.to_f32 : sc_x
    fw = (dest ? dest.width : base_w) * sc_x
    fh = (dest ? dest.height : base_h) * sc_y
    dx = dest ? dest.x : x.to_f32
    dy = dest ? dest.y : y.to_f32

    ox = 0.0_f32
    oy = 0.0_f32
    if orig = origin
      if orig.is_a?(Vector2)
        ox = orig.x
        oy = orig.y
      elsif orig == :center
        ox = fw * 0.5_f32
        oy = fh * 0.5_f32
      elsif orig == :top_center
        ox = fw * 0.5_f32
      elsif orig == :top_right
        ox = fw
      elsif orig == :center_left
        oy = fh * 0.5_f32
      elsif orig == :center_right
        ox = fw
        oy = fh * 0.5_f32
      elsif orig == :bottom_left
        oy = fh
      elsif orig == :bottom_center
        ox = fw * 0.5_f32
        oy = fh
      elsif orig == :bottom_right
        ox = fw
        oy = fh
      end
    end

    rot = rotation.to_f32
    if !flip_x && !flip_y && rot == 0.0_f32 && fw == sw && fh == sh
      Citrine.draw_texture_rec(@handle, sx, sy, sw, sh, dx - ox, dy - oy, tint)
      return
    end

    flip_flags = 0_u8
    flip_flags |= 1_u8 if flip_x
    flip_flags |= 2_u8 if flip_y

    Citrine.draw_texture_pro(
      @handle,
      sx, sy, sw, sh,
      dx, dy, fw, fh,
      rot, ox, oy,
      tint, flip_flags
    )
  end

  # Returns a cropped sprite region from this texture.
  def crop(x : Number, y : Number, width : Number, height : Number) : Sprite
    Sprite.new(self, Rect.new(x, y, width, height))
  end

  # Wraps this texture as a uniform `cols x rows` 2D `SpriteSheet`.
  def sheet(cols : Int32, rows : Int32 = 1) : SpriteSheet
    SpriteSheet.new(self, cols, rows)
  end

  # Unloads texture from GS VRAM.
  def unload
    Citrine.unload_texture(@handle)
  end
end

# Uniform grid 2D sprite sheet (`cols x rows`) wrapping a GS VRAM `Texture`.
struct SpriteSheet
  getter texture : Texture
  getter cols : Int32
  getter rows : Int32
  getter cell_width : Int32
  getter cell_height : Int32
  getter frame_count : Int32

  def initialize(@texture : Texture, cols : Int32 = 1, rows : Int32 = 1)
    @cols = cols > 0 ? cols : 1
    @rows = rows > 0 ? rows : 1
    @cell_width = @texture.width > 0 ? (@texture.width // @cols) : 0
    @cell_height = @texture.height > 0 ? (@texture.height // @rows) : 0
    @frame_count = @cols * @rows
  end

  def self.load(path : String, cols : Int32 = 1, rows : Int32 = 1) : SpriteSheet
    SpriteSheet.new(Texture.load(path), cols, rows)
  end

  def valid? : Bool
    @texture.valid? && @cell_width > 0 && @cell_height > 0
  end

  def frame_rect(frame : Int32) : Rect
    f = frame < 0 ? 0 : (@frame_count > 0 ? (frame % @frame_count) : 0)
    Rect.new(
      ((f % @cols) * @cell_width).to_f32,
      ((f // @cols) * @cell_height).to_f32,
      @cell_width.to_f32,
      @cell_height.to_f32
    )
  end

  def draw(
    frame : Int32,
    x : Number, y : Number,
    width : Number? = nil,
    height : Number? = nil,
    tint : Color = Color::White,
    flip_x : Bool = false,
    flip_y : Bool = false,
  ) : Nil
    @texture.draw(
      x, y,
      width: width || @cell_width,
      height: height || @cell_height,
      tint: tint,
      flip_x: flip_x,
      flip_y: flip_y,
      src: frame_rect(frame)
    )
    nil
  end

  def draw_ellipsis(
    text : String,
    x : Int32,
    y : Int32,
    max_width : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
  ) : Nil
    _ = max_width
    Citrine.draw_text(text, x, y, size, color)
    nil
  end

  def draw_wrapped(
    text : String,
    x : Int32,
    y : Int32,
    max_width : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
    align : Int32 = 0,
    max_lines : Int32 = 0,
    extra_line_gap : Int32 = 0,
  ) : Int32
    _ = max_width
    _ = align
    _ = max_lines
    _ = extra_line_gap
    Citrine.draw_text(text, x, y, size, color)
    line_count(text)
  end

  def unload : Nil
    @texture.unload
    nil
  end
end

# Sub-region of a Texture with source UV rectangle and default dimensions.
struct Sprite
  # Underlying GPU texture resource.
  getter texture : Texture
  # Source rectangle (UV crop coordinates in pixels).
  getter src : Rect

  # Creates a Sprite from a texture and source sub-rectangle.
  def initialize(@texture : Texture, @src : Rect)
  end

  # Returns sprite width in pixels.
  def width : Float32
    @src.width
  end

  # Returns sprite height in pixels.
  def height : Float32
    @src.height
  end

  # Draws this sprite in 2D mode.
  def draw(
    x : Number, y : Number,
    width : Number? = nil, height : Number? = nil,
    rotation : Number = 0.0,
    origin : Symbol | Vector2? = nil,
    scale : Number = 1.0,
    scale_y : Number? = nil,
    tint : Color = Color::White,
    flip_x : Bool = false,
    flip_y : Bool = false,
    palette : Palette | UInt32? = nil,
  )
    @texture.draw(
      x, y,
      width: width || @src.width,
      height: height || @src.height,
      rotation: rotation,
      origin: origin,
      scale: scale,
      scale_y: scale_y,
      tint: tint,
      flip_x: flip_x,
      flip_y: flip_y,
      src: @src,
      palette: palette
    )
  end
end

# Runtime bitmap font (`CBF1` `.cbf`) uploaded to a GS `PSMT8` glyph atlas with CSM1 alpha ramp CLUT.
class Font
  getter path : String
  getter size : Int32
  getter line_height : Int32
  getter base : Int32
  getter atlas_width : Int32
  getter atlas_height : Int32
  getter glyph_count : Int32
  getter page_count : Int32
  getter tex_handle : UInt32
  getter? nearest : Bool

  def self.load(path : String, nearest : Bool = false) : Font
    Font.new(path, nearest: nearest)
  end

  def self.default : Font
    Font.new("", 16, 0, 0, 0, 0_u32, 20, 0, 13, true)
  end

  def initialize(
    @path : String,
    @size : Int32 = 16,
    @atlas_width : Int32 = 256,
    @atlas_height : Int32 = 256,
    @glyph_count : Int32 = 95,
    @tex_handle : UInt32 = 1_u32,
    @line_height : Int32 = 20,
    @page_count : Int32 = 1,
    @base : Int32 = 13,
    @nearest : Bool = false,
  )
  end

  def valid? : Bool
    @tex_handle > 0_u32 && @glyph_count > 0
  end

  def loaded? : Bool
    @tex_handle > 0_u32 && @glyph_count > 0
  end

  def page_texture_handle(page : Int32 = 0) : Int32
    _ = page
    @tex_handle.to_i32
  end

  def has_glyph?(code : Int32) : Bool
    code >= 32 && code < 127
  end

  def glyph_metric(code : Int32, field : Int32) : Int32
    _ = code
    case field
    when 0 then @tex_handle.to_i32
    when 3 then ::Math.max(1, @size // 2)
    when 4 then @size
    when 7 then ::Math.max(1, @size // 2)
    else        0
    end
  end

  def scaled_line_height(target_size : Int32 = @size) : Int32
    return target_size if @size <= 0
    ((@line_height.to_f32 * target_size.to_f32) / @size.to_f32 + 0.5_f32).to_i32
  end

  def measure_slice(text : String, start_i : Int32, end_i : Int32, target_size : Int32 = @size) : Int32
    len = end_i - start_i
    len <= 0 ? 0 : (len * target_size) // 2
  end

  def line_count(text : String) : Int32
    return 0 if text.empty?
    text.count('\n') + 1
  end

  def measure(text : String, target_size : Int32 = @size) : Int32
    (text.size * target_size) // 2
  end

  def draw(text : String, x : Number, y : Number, size : Number = @size, color : Color = Color::White) : Nil
    Citrine.draw_text(text, x.to_i32, y.to_i32, size.to_i32, color)
    nil
  end

  def draw_centered(
    text : String,
    cx : Int32,
    y : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
    shadow : Bool = false,
    extra_line_gap : Int32 = 0,
  ) : Nil
    _ = shadow
    draw_aligned(text, cx, y, size, color, 1, extra_line_gap)
  end

  def draw_right(
    text : String,
    rx : Int32,
    y : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
    extra_line_gap : Int32 = 0,
  ) : Nil
    draw_aligned(text, rx, y, size, color, 2, extra_line_gap)
  end

  def draw_aligned(
    text : String,
    x : Int32,
    y : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
    align : Int32 = 0,
    extra_line_gap : Int32 = 0,
  ) : Nil
    _ = align
    _ = extra_line_gap
    Citrine.draw_text(text, x, y, size, color)
    nil
  end

  def draw_clipped(
    text : String,
    x : Int32,
    y : Int32,
    max_width : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
  ) : Nil
    _ = max_width
    Citrine.draw_text(text, x, y, size, color)
    nil
  end

  def draw_marquee(
    text : String,
    x : Int32,
    y : Int32,
    max_width : Int32,
    time_sec : Float32,
    size : Int32 = @size,
    color : Color = Color::White,
    speed : Float32 = 30.0_f32,
  ) : Nil
    _ = max_width
    _ = time_sec
    _ = speed
    Citrine.draw_text(text, x, y, size, color)
    nil
  end

  def draw_rotated(
    text : String,
    cx : Int32,
    cy : Int32,
    angle_deg : Float32,
    size : Int32 = @size,
    color : Color = Color::White,
  ) : Nil
    Citrine.draw_text_rotated(text, cx, cy, size, angle_deg, 0.0_f32, 0.0_f32, color)
    nil
  end

  def draw_rainbow(
    text : String,
    x : Int32,
    y : Int32,
    size : Int32 = @size,
    time : Float32 = 0.0_f32,
    alpha : UInt8 = 255_u8,
    align : Int32 = 0,
    freq : Float32 = 0.08_f32,
    speed : Float32 = 0.85_f32,
  ) : Nil
    _ = time
    _ = align
    _ = freq
    _ = speed
    Citrine.draw_text(text, x, y, size, Color.new(255_u8, 220_u8, 80_u8, alpha))
    nil
  end

  def draw_ellipsis(
    text : String,
    x : Int32,
    y : Int32,
    max_width : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
  ) : Nil
    _ = max_width
    Citrine.draw_text(text, x, y, size, color)
    nil
  end

  def draw_wrapped(
    text : String,
    x : Int32,
    y : Int32,
    max_width : Int32,
    size : Int32 = @size,
    color : Color = Color::White,
    align : Int32 = 0,
    max_lines : Int32 = 0,
    extra_line_gap : Int32 = 0,
  ) : Int32
    _ = max_width
    _ = align
    _ = max_lines
    _ = extra_line_gap
    Citrine.draw_text(text, x, y, size, color)
    line_count(text)
  end

  def unload : Nil
    if @tex_handle > 0_u32
      Citrine.unload_texture(@tex_handle)
      @tex_handle = 0_u32
    end
    @glyph_count = 0
    nil
  end
end

# Prints diagnostic string `msg` to EE SIO / SIF console.
def debug_puts(msg : String)
  Citrine.debug_puts(msg)
end

# Logs formatted diagnostic string `msg` to developer console.
def debug_log(msg : String)
  Citrine.debug_log(msg)
end

# Standard Citrine hardware test assertion and lifecycle module.
module Test
  @@pass_count : Int32 = 0
  @@fail_count : Int32 = 0

  def self.init(name : String = "")
    @@pass_count = 0
    @@fail_count = 0
    if name != ""
      debug_puts "[CITRINE TEST] INIT: #{name}"
    else
      debug_puts "[CITRINE TEST] INIT"
    end
  end

  def self.pass(msg : String = "")
    @@pass_count += 1
    if msg != ""
      debug_puts "[CITRINE TEST] #{msg}: PASS"
    else
      debug_puts "[CITRINE TEST] PASS"
    end
  end

  def self.fail(msg : String = "")
    @@fail_count += 1
    if msg != ""
      debug_puts "[CITRINE TEST] #{msg}: FAIL"
    else
      debug_puts "[CITRINE TEST] FAIL"
    end
  end

  def self.assert(cond : Bool, msg : String = "")
    if cond
      Test.pass(msg)
    else
      Test.fail(msg)
    end
  end

  def self.assert_equal(expected, actual, msg : String = "")
    if expected == actual
      Test.pass(msg)
    else
      Test.fail(msg)
    end
  end

  def self.close
    if @@fail_count > 0
      debug_puts "[CITRINE TEST] CLOSE: FAILED"
    else
      debug_puts "[CITRINE TEST] CLOSE: PASSED"
    end
  end
end

# Streamed background music handle (`.cas` Citrine Audio Stream) decoded autonomously on SPU2 via `S.IRX`.
struct Music
  property path : String
  property looping : Bool

  def initialize(@path : String, @looping : Bool = true)
  end

  # Opens a `.cas` (or `.ogg` / `.mp3` / `.wav` / `.flac` auto-mapped to `.cas`) music stream handle.
  def self.load(path : String, loop : Bool = true) : Music
    eff = path
    if !::File.exists?(eff)
      if eff.ends_with?(".ogg") || eff.ends_with?(".mp3") || eff.ends_with?(".wav")
        eff = eff[0, eff.bytesize - 4] + ".cas"
      elsif eff.ends_with?(".flac") || eff.ends_with?(".opus")
        eff = eff[0, eff.bytesize - 5] + ".cas"
      end
    end
    Music.new(eff, loop)
  end

  def play : Bool
    Citrine.play_stream(@path)
  end

  def pause : Bool
    Citrine.pause_stream
  end

  def resume : Bool
    Citrine.resume_stream
  end

  def stop : Bool
    Citrine.stop_stream
  end

  def playing? : Bool
    Citrine.cdda_status != 0
  end

  def seek(time_sec : Number) : Bool
    Citrine.seek_stream(time_sec.to_f32)
  end

  def volume=(vol : Int32) : Int32
    Citrine.set_stream_volume(vol)
    vol
  end

  def unload : Nil
    Citrine.stop_stream
    nil
  end
end

# Core Citrine runtime module exposing display, rendering, input, audio, video,
# coroutine fibers, channels, and diagnostic facilities.
module Citrine
  {% unless @type.has_constant?("Color") %}
    alias Color = ::Color
  {% end %}
  {% unless @type.has_constant?("Vector2") %}
    alias Vector2 = ::Vector2
  {% end %}
  {% unless @type.has_constant?("Vector3") %}
    alias Vector3 = ::Vector3
  {% end %}
  {% unless @type.has_constant?("Camera3D") %}
    alias Camera3D = ::Camera3D
  {% end %}
  {% unless @type.has_constant?("Button") %}
    alias Button = ::Button
  {% end %}
  {% unless @type.has_constant?("Rect") %}
    alias Rect = ::Rect
  {% end %}
  {% unless @type.has_constant?("Rectangle") %}
    alias Rectangle = ::Rectangle
  {% end %}
  {% unless @type.has_constant?("Palette") %}
    alias Palette = ::Palette
  {% end %}
  {% unless @type.has_constant?("Texture") %}
    alias Texture = ::Texture
  {% end %}
  {% unless @type.has_constant?("Sprite") %}
    alias Sprite = ::Sprite
  {% end %}
  {% unless @type.has_constant?("SpriteSheet") %}
    alias SpriteSheet = ::SpriteSheet
  {% end %}
  {% unless @type.has_constant?("TextAlign") %}
    alias TextAlign = ::TextAlign
  {% end %}
  {% unless @type.has_constant?("Font") %}
    alias Font = ::Font
  {% end %}
  {% unless @type.has_constant?("Music") %}
    alias Music = ::Music
  {% end %}

  # =========================================================================

  # Display & Window Management
  # =========================================================================

  # Initializes the display context, video mode (NTSC/PAL), and backbuffer with dimensions `(width, height)`.
  def self.init_window(width : Int32, height : Int32, title : String)
  end

  # Shuts down display output and releases GS framebuffer allocations.
  def self.close_window
  end

  # Returns true if the display output context remains open and active.
  def self.window_open? : Bool
    true
  end

  # Returns false while the PlayStation 2 display loop remains active (`!Citrine.window_open?`).
  def self.window_should_close? : Bool
    !window_open?
  end

  # Returns the active GS framebuffer width in pixels (`640`).
  def self.get_screen_width : Int32
    640
  end

  # Alias for `Citrine.get_screen_width`.
  def self.screen_width : Int32
    640
  end

  # Returns the active GS framebuffer height in pixels (`448` NTSC/480p, `512` PAL).
  def self.get_screen_height : Int32
    get_video_mode == 2 ? 512 : 448
  end

  # Alias for `Citrine.get_screen_height`.
  def self.screen_height : Int32
    get_screen_height
  end

  # PlayStation 2 Graphics Synthesizer CRT / EDTV scanout modes (`640 x 448` resolution).
  {% unless @type.has_constant?("VideoMode") %}
    enum VideoMode : Int32
      EDTV_480P = 0 # Non-interlaced 480p Progressive Scan (`GsSetCrt(0, 0x50, 0)`, zero interlace combing)
      NTSC_480I = 1 # Standard 15 kHz NTSC 480i Interlaced (`GsSetCrt(1, 0x02, 0)`, 59.94 Hz)
      PAL_576I  = 2 # Standard 15 kHz PAL 576i Interlaced (`GsSetCrt(1, 0x03, 0)`, 50.00 Hz)
    end
  {% end %}

  # Switches PlayStation 2 GS output scan mode at V-Blank (`EDTV_480P = 0`, `NTSC_480I = 1`, `PAL_576I = 2`).
  def self.set_video_mode(mode : VideoMode | Int32) : Int32
    mode.is_a?(VideoMode) ? mode.value : mode
  end

  def self.video_mode=(mode : VideoMode | Int32) : Int32
    set_video_mode(mode)
  end

  # Returns the currently active GS video scan mode (`0 = EDTV_480P`, `1 = NTSC_480I`, `2 = PAL_576I`).
  def self.get_video_mode : Int32
    0
  end

  def self.video_mode : Int32
    get_video_mode
  end

  # Sets the target frames-per-second limiter (e.g. 60 for 1 V-Blank, 30 for 2 V-Blanks, 20 for 3 V-Blanks).
  def self.set_target_fps(fps : Int32)
  end

  # Returns current measured frame rate in frames per second.
  def self.get_fps : Int32
    60
  end

  # Returns elapsed time since previous frame step in seconds.
  def self.get_delta_time : Float32
    0.016667_f32
  end

  # Alias for `Citrine.get_delta_time` (Raylib `GetFrameTime` compatibility).
  def self.get_frame_time : Float32
    get_delta_time
  end

  # Alias for `Citrine.get_delta_time`.
  def self.delta_time : Float32
    get_delta_time
  end

  # Main game loop executing `block` repeatedly while the display window is open.
  # Optionally accepts a `context` symbol defining active subsystems.
  def self.main_loop(context : Symbol? = nil, &block)
    while window_open?
      yield
    end
  end

  # Breaks out of the active main_loop cleanly.
  def self.exit_loop
  end

  # Controls whether the mandatory Citrine boot splash screen is displayed.
  # Set to false to disable the 2-second splash screen and boot immediately.
  def self.boot_screen(enabled : Bool = true)
  end

  # Returns the raw 32-bit COP0 Count CPU cycle register (increments at 147.456 MHz / 294.912 MHz).
  def self.cpu_cycles : UInt32
    0_u32
  end

  # Harvests a non-zero 32-bit seed from the PS2 Mechacon Real-Time Clock (sceCdReadClock),
  # IOP 36.864 MHz GetSystemTime, EE COP0 Count, H-Blank Timer 1, GS_CSR, and SPRAM entropy pool.
  def self.rtc_seed(force_refresh : Int32 = 0) : UInt32
    Random::Secure.rand(UInt32) | 1_u32
  end

  # Registers a source file to be compiled into a dynamically loadable MIPS R5900 code overlay (`COV1`).
  def self.register_overlay(id : Int32, disc_path : String, source_cr : String) : Int32
    id
  end

  # Dynamically streams & mounts a `COV1` code overlay into `0x002C0000` (unloading any prior overlay first),
  # synchronizes R5900 D-Cache & I-Cache, and invokes `__ovl_init(state_or_seed)`. Returns 1 on success, 0 on error.
  def self.overlay_load(disc_path : String, state_or_seed = 0_u32) : Int32
    _ = disc_path
    _ = state_or_seed
    0
  end

  def self.overlay_shared_state : Int32
    0
  end

  def self.system_metric(op : Int32) : Int32
    _ = op
    0
  end

  def self.export_overlay(scene_class, state_class = nil) : Nil
    _ = scene_class
    _ = state_class
    nil
  end

  # Lifecycle builder yielded inside `overlay do ... end` dynamic `COV1` overlay modules.
  class OverlayDslBuilder
    def init(&block : UInt32 ->); end

    def init(&block : ->); end

    def enter(&block : UInt32 ->); end

    def enter(&block : ->); end

    def step(&block : Float32 ->); end

    def step(&block : ->); end

    def update(&block : Float32 ->); end

    def update(&block : ->); end

    def draw(&block : ->); end

    def render(&block : ->); end

    def shutdown(&block : ->); end

    def unload(&block : ->); end

    def exit(&block : ->); end
  end

  # Registration builder yielded inside `overlays do ... end` host disc manifests.
  class OverlaysDslBuilder
    def mount(source_cr : String, as disc_path : String? = nil, id : Int32? = nil) : Int32
      _ = source_cr
      _ = disc_path
      id || 1
    end

    def mount(source_cr : String, disc_path : String, id : Int32? = nil) : Int32
      _ = source_cr
      _ = disc_path
      id || 1
    end

    def overlay(source_cr : String, as disc_path : String? = nil, id : Int32? = nil) : Int32
      mount(source_cr, as: disc_path, id: id)
    end
  end

  # Declaratively defines a `COV1` dynamic code overlay (`init`, `step`, `draw`, `shutdown`) without magic `__ovl_*` hooks.
  def self.overlay(state_class = nil, &block : OverlayDslBuilder -> Nil) : Nil
    _ = state_class
    b = OverlayDslBuilder.new
    with b yield b
    nil
  end

  # Declaratively registers one or more `COV1` dynamic code overlays with automatic 1-based IDs.
  def self.overlays(start_id : Int32 = 1, &block : OverlaysDslBuilder -> Nil) : Nil
    _ = start_id
    b = OverlaysDslBuilder.new
    with b yield b
    nil
  end

  # Executes `block` inside a scoped Tier-2 temporary memory arena that automatically reclaims
  # non-escaping allocations and rewinds `heap_top` upon block exit.
  def self.arena(tag : Symbol | String = :arena, &block)
    _ = tag
    yield
  end

  # Backwards-compatible alias for `Citrine.arena(tag) { ... }`.
  def self.make_vm_context(tag : Symbol | String = :context, &block)
    _ = tag
    yield
  end

  # Backwards-compatible alias for `Citrine.arena(tag) { ... }`.
  def self.vm_context(tag : Symbol | String = :context, &block)
    _ = tag
    yield
  end

  # Invokes `__ovl_shutdown`, reaps overlay fibers, frees overlay GS VRAM textures, rewinds the overlay
  # Tier-2 VM Context Arena, and wipes/traps `.ovl_text`, `.ovl_rodata`, and `.ovl_bss` from PS2 RAM.
  def self.overlay_unload : Int32
    0
  end

  # Dispatches an operation to the currently mounted overlay (0=step, 1=draw, 2=active_id, 3=code_bytes, 4=rodata_bytes).
  def self.overlay_call(op : Int32) : Int32
    0
  end

  def self.overlay_step : Int32
    overlay_call(0)
  end

  def self.overlay_draw : Int32
    overlay_call(1)
  end

  def self.overlay_active_id : Int32
    overlay_call(2)
  end

  def self.overlay_loaded? : Bool
    overlay_call(2) != 0
  end

  def self.overlay_code_bytes : Int32
    overlay_call(3)
  end

  def self.overlay_rodata_bytes : Int32
    overlay_call(4)
  end

  # Performs an optical CDVD seek and times completion latency for entropy generation.
  def self.cdvd_seek_entropy(lba : UInt32 = 0_u32) : UInt32
    0_u32
  end

  # =========================================================================
  # 2D Rendering & Graphics DSL
  # =========================================================================

  # Scoped 2D rendering frame block. Prepares Graphics Synthesizer frame,
  # yields the Citrine::Draw2D context, and finalizes DMA GIF packet dispatch.
  def self.draw_2d(&block : Citrine::Draw2D.class -> Nil)
    Citrine.begin_drawing
    begin
      yield Citrine::Draw2D
    ensure
      Citrine.end_drawing
    end
  end

  # Alias for draw_2d block DSL.
  def self.draw(&block : Citrine::Draw2D.class -> Nil)
    draw_2d(&block)
  end

  # Scoped immediate-mode OpenGL block with automatic begin/end pair.
  def self.gl(mode : Citrine::GL::Mode = Citrine::GL::Mode::Triangles, &block)
    Citrine::GL.begin(mode)
    begin
      yield Citrine::GL
    ensure
      Citrine::GL.end
    end
  end

  # Prepares the Graphics Synthesizer packet buffer for frame draw calls.
  def self.begin_drawing
  end

  # Finalizes current frame rendering, dispatches DMA GIF packets, and swaps framebuffers.
  def self.end_drawing
  end

  # Clears the active backbuffer with specified solid `color`.
  def self.clear_background(color : Color)
  end

  # Hardware PlayStation 2 Graphics Synthesizer `ALPHA_1` (`((A - B) * C >> 7) + D`) blend modes.
  {% unless @type.has_constant?("BlendMode") %}
    enum BlendMode : UInt8
      Opaque      = 0 # ABE=0: Cs (solid opaque write)
      Alpha       = 1 # ((Cs - Cd) * As >> 7) + Cd (standard source-alpha transparency)
      Additive    = 2 # ((Cs -  0) * As >> 7) + Cd (source-alpha weighted additive light)
      Subtractive = 3 # (( 0 - Cs) * As >> 7) + Cd (CMY subtractive filter absorption)
      FixedMix    = 4 # ((Cs - Cd) * FIX >> 7) + Cd (hardware constant FIX X-ray mix)
      DestAlpha   = 5 # ((Cs - Cd) * Ad >> 7) + Cd (framebuffer destination-alpha mask)
      PureAdd     = 6 # ((Cs -  0) * 0x80 >> 7) + Cd (1.0x unattenuated pure additive)
      Difference  = 7 # ((Cd - Cs) * As >> 7) + Cs (solarized difference / interference)
    end
  {% end %}

  # Configures Graphics Synthesizer alpha blending mode (0=opaque, 1=alpha, 2=additive, 3=subtractive, 4=fixed, 5=dest_alpha, 6=pure_add, 7=difference).
  def self.set_blend_mode(mode : BlendMode | Int32)
  end

  # Toggles Z-buffer write mask (`ZBUF_1.ZMSK`: true = normal Z write, false = read-only Z test for translucent 3D geometry).
  def self.set_depth_mask(writable : Bool)
  end

  # Clears the 32-bit hardware Z-buffer (ZBUF_1 PSMZ32) and enables reversed-Z depth testing.
  def self.clear_depth_buffer
  end

  # Configures the active 3D projection sub-viewport and hardware GS `SCISSOR_1` pixel clip rectangle (`(x, y, width, height)`).
  def self.set_viewport(x : Number, y : Number, width : Number, height : Number) : Nil
    nil
  end

  # Resets the active 3D projection viewport and hardware GS `SCISSOR_1` clip region back to full screen (`640x448` / `640x512`).
  def self.reset_viewport : Nil
    nil
  end

  # Configures only the hardware GS `SCISSOR_1` pixel clip rectangle (`(x, y, width, height)`) without altering 3D camera projection centers.
  def self.set_scissor(x : Number, y : Number, width : Number, height : Number) : Nil
    nil
  end

  # Resets the hardware GS `SCISSOR_1` clip rectangle back to full screen.
  def self.reset_scissor : Nil
    nil
  end

  # Submits a batched Gouraud-shaded Z-buffered 3D triangle mesh via an 8-word SoA descriptor (`Batch3D`, `BatchDescriptor3D`, or `Pointer(UInt32)`).
  def self.draw_batch_3d(batch_desc) : Int32
    _ = batch_desc
    0
  end

  # Submits a perspective-correct STQ hardware-textured Z-buffered 3D triangle mesh (`TexBatch3D`, `TexBatchDescriptor3D`, or `Pointer(UInt32)`).
  def self.draw_tex_batch_3d(tex : Texture | UInt32 | Int32, batch_desc) : Int32
    _ = tex
    _ = batch_desc
    0
  end

  # Evaluates up to 64 custom colored Directional, Point, and Spot lights (+ Hemisphere ambient)
  # across a 3D submesh with per-submesh world-AABB light culling on the Emotion Engine R5900 FPU.
  def self.shade_mesh_lights(rig_desc_ptr : Pointer(UInt32), target_desc_ptr : Pointer(UInt32)) : Int32
    0
  end

  # Executes bare-metal Emotion Engine R5900 + COP1 FPU real-time raytracing into a 16B-aligned `PSMCT32` framebuffer.
  def self.raytrace_scene(desc_ptr : Pointer(UInt32)) : Int32
    0
  end

  # Draws a 2D rotated rectangle with custom pivot origin.
  def self.draw_rectangle_rotated(x : Number, y : Number, width : Number, height : Number, rotation : Number, ox : Number = 0.0, oy : Number = 0.0, color : Color = Color::White)
    Citrine::Draw2D.rect(x, y, width, height, rotation: rotation, origin: Vector2.new(ox, oy), fill: color)
  end

  # Draws a 2D rectangle with rounded corners.
  def self.draw_rounded_rectangle(x : Number, y : Number, width : Number, height : Number, radius : Number, color : Color = Color::White)
    Citrine::Draw2D.rect(x, y, width, height, radius: radius, fill: color)
  end

  # Renders rotated text at given angle around pivot origin.
  def self.draw_text_rotated(text : String, x : Number, y : Number, size : Int32, rotation : Number, ox : Number = 0.0, oy : Number = 0.0, color : Color = Color::White)
    Citrine::Draw2D.text(text, x, y, size: size, color: color, rotation: rotation, origin: Vector2.new(ox, oy))
  end

  # Draws a 2D solid filled rectangle with upper-left corner at `(x, y)` and size `(width, height)`.
  def self.draw_rectangle(x : Number, y : Number, width : Number, height : Number, color : Color)
  end

  # Draws a 2D wireframe rectangle outline with upper-left corner at `(x, y)` and size `(width, height)`.
  def self.draw_rectangle_lines(x : Number, y : Number, width : Number, height : Number, color : Color)
  end

  # Draws a 2D solid filled `Rect` with `color`.
  def self.draw_rectangle_rec(rec : Rect, color : Color)
    draw_rectangle(rec.x, rec.y, rec.width, rec.height, color)
  end

  # Draws a 2D filled circle centered at `(cx, cy)` with radius `radius`.
  def self.draw_circle(cx : Number, cy : Number, radius : Number, color : Color)
  end

  # Draws a 2D wireframe circle outline centered at `(cx, cy)` with radius `radius`.
  def self.draw_circle_lines(cx : Number, cy : Number, radius : Number, color : Color)
  end

  # Draws a 2D line segment between `(x1, y1)` and `(x2, y2)`.
  def self.draw_line(x1 : Number, y1 : Number, x2 : Number, y2 : Number, color : Color)
  end

  # Draws a 2D filled triangle connecting vertices `(x1, y1)`, `(x2, y2)`, and `(x3, y3)`.
  def self.draw_triangle(x1 : Number, y1 : Number, x2 : Number, y2 : Number, x3 : Number, y3 : Number, color : Color)
  end

  # Draws a 2D filled quadrilateral defined by 4 vertices, automatically decomposed into two triangles.
  def self.draw_quad(x1 : Number, y1 : Number, x2 : Number, y2 : Number, x3 : Number, y3 : Number, x4 : Number, y4 : Number, color : Color)
    # Granular decomposition: quad decomposes into two triangles
    draw_triangle(x1, y1, x2, y2, x3, y3, color)
    draw_triangle(x1, y1, x3, y3, x4, y4, color)
  end

  # Renders text string `text` at position `(x, y)` with size `font_size` and `color`.
  def self.draw_text(text : String, x : Number, y : Number, font_size : Int32, color : Color)
  end

  # Renders text using a `Font` loaded from `.cbf` (`CBF1` / `CBF2`) at `(x, y)` with `size` and `color`.
  def self.draw_text_ex(font : Font, text : String, x : Number, y : Number, size : Number = 16, color : Color = Color::WHITE) : Nil
    font.draw(text, x.to_i32, y.to_i32, size.to_i32, color)
  end

  # Renders text using a `Font` at `(x, y)` with Raylib-compatible `(font, text, x, y, font_size, spacing, color)` signature.
  def self.draw_text_ex(font : Font, text : String, x : Number, y : Number, size : Number, spacing : Number, color : Color = Color::WHITE) : Nil
    _ = spacing
    font.draw(text, x.to_i32, y.to_i32, size.to_i32, color)
  end

  # Renders current measured FPS counter (`"{fps} FPS"`) at `(x, y)`.
  def self.draw_fps(x : Number = 16, y : Number = 16, font_size : Int32 = 16, color : Color = Color::LIME) : Nil
    draw_text("#{get_fps} FPS", x, y, font_size, color)
  end

  # =========================================================================
  # 3D Graphics
  # =========================================================================

  # Begins 3D perspective rendering mode using the camera setup from `camera`.
  def self.begin_mode_3d(camera : Camera3D)
  end

  # Begins 3D perspective rendering mode with default camera.
  def self.begin_mode_3d
  end

  # Ends 3D rendering mode and restores 2D orthographic screen space coordinate projection.
  def self.end_mode_3d
  end

  # Renders a 3D solid cube at position `(x, y, z)` with dimensions `(width, height, length)`.
  def self.draw_cube(x : Number, y : Number, z : Number, width : Number, height : Number, length : Number, color : Color)
  end

  # Renders a 3D wireframe cube outline at position `(x, y, z)`.
  def self.draw_cube_wires(x : Number, y : Number, z : Number, width : Number, height : Number, length : Number, color : Color)
  end

  # Renders a 3D ground plane grid with `slices` lines spaced `spacing` units apart.
  def self.draw_grid(slices : Int32, spacing : Number)
  end

  # Renders a 3D mesh resource identified by `mesh_id` at `(x, y, z)`.
  def self.draw_mesh(mesh_id : UInt32, x : Number, y : Number, z : Number, tint : Color = Color::White)
  end

  # =========================================================================
  # Textures
  # =========================================================================

  # Loads an image file into GS VRAM and returns a numeric texture handle.
  def self.load_texture(path : String) : UInt32
    1_u32
  end

  # Draws full texture at position `(x, y)` with color `tint`.
  def self.draw_texture(texture : Texture | UInt32 | Int32, x : Number, y : Number, tint : Color = Color::White)
  end

  # Draws a cropped region `(src_x, src_y, src_w, src_h)` of `texture` to destination `(dest_x, dest_y)`.
  def self.draw_texture_rec(texture : Texture | UInt32 | Int32, src_x : Number, src_y : Number, src_w : Number, src_h : Number, dest_x : Number, dest_y : Number, tint : Color = Color::White)
  end

  # Draws a texture quad with destination rectangle, source UV rectangle, origin offset, rotation angle, tint, and flip flags.
  def self.draw_texture_pro(
    texture : Texture | UInt32 | Int32,
    sx : Number, sy : Number, sw : Number, sh : Number,
    dx : Number, dy : Number, dw : Number, dh : Number,
    rotation : Number, ox : Number, oy : Number,
    tint : Color = Color::White,
    flip_flags : UInt8 | Int32 = 0_u8,
  )
  end

  # Loads an indexed CLUT palette file from optical disc or host filesystem.
  def self.load_palette(path : String) : UInt32
    1_u32
  end

  # Creates a 16-color or 256-color palette in GS VRAM from an array of Colors.
  def self.create_palette(colors : Array(Color)) : UInt32
    1_u32
  end

  # Sets active GS CLUT buffer pointer to the specified palette handle.
  def self.set_palette(palette : Palette | UInt32)
  end

  # Unloads texture from GS VRAM.
  def self.unload_texture(texture : Texture | UInt32 | Int32)
  end

  # Uploads raw texels (and optional CSM1-swizzled CLUT) directly into GS VRAM (`DMA2 GIF IMAGE`).
  def self.upload_texture_raw(width : Int32, height : Int32, psm : Int32, pixels_ptr : Pointer(UInt8) | Pointer(UInt32), clut_ptr : Pointer(UInt8) | Pointer(UInt32) = Pointer(UInt8).null, bilinear : Int32 = 0) : UInt32
    1_u32
  end

  # Updates an existing GS VRAM texture slot in-place without reallocating VRAM blocks.
  def self.update_texture_raw(handle : UInt32 | Int32, pixels_ptr : Pointer(UInt8) | Pointer(UInt32), clut_ptr : Pointer(UInt8) | Pointer(UInt32) = Pointer(UInt8).null) : Int32
    1
  end

  # Queries GS texture slot metadata (0=valid, 1=width, 2=height, 3=tbp0, 4=cbp, 5=psm, 6=blocks, 7=free_pool_blocks).
  def self.texture_query(handle : UInt32 | Int32, field : Int32) : Int32
    field == 7 ? 7424 : 64
  end

  # Returns the pixel width of a GS VRAM texture (`Texture` or integer handle).
  def self.texture_width(tex : Texture | UInt32 | Int32) : Int32
    tex.is_a?(Texture) ? tex.width : texture_query(tex, 1)
  end

  # Returns the pixel height of a GS VRAM texture (`Texture` or integer handle).
  def self.texture_height(tex : Texture | UInt32 | Int32) : Int32
    tex.is_a?(Texture) ? tex.height : texture_query(tex, 2)
  end

  # Returns `true` if `tex` (`Texture` or integer handle) references a live GS VRAM texture slot.
  def self.texture_valid?(tex : Texture | UInt32 | Int32) : Bool
    h = tex.is_a?(Texture) ? tex.handle : tex
    h > 0 && texture_query(h, 0) != 0
  end

  # Returns the number of free 256-byte GS VRAM blocks remaining in the dynamic texture pool (`0..7424`).
  def self.vram_free_blocks : Int32
    texture_query(0_u32, 7)
  end

  # Returns the free GS VRAM capacity remaining in kilobytes (`vram_free_blocks >> 2`).
  def self.vram_free_kb : Int32
    texture_query(0_u32, 7) >> 2
  end

  # =========================================================================
  # DualShock 2 Controller Subsystem
  # =========================================================================

  # Returns true if the specified `button` is currently held down on the given controller `port`.
  #
  # Parameters:
  # - `port`: Controller port index (0 for Player 1 / Port 1, 1 for Player 2 / Port 2).
  # - `button`: DualShock 2 physical button (e.g. `Button::Cross`).
  #
  # Example:
  # ```
  # if Citrine.button_down?(0, Button::Right)
  #   player_x += 5
  # end
  # ```
  def self.button_down?(port : Int32 | Port, button : ::Button | Citrine::Button | PadButton | Int32) : Bool
    p = port.is_a?(Port) ? port.index : port
    Citrine::Hardware::VirtualPad.button_down?(p, button)
  end

  # Returns true if the specified `button` was pressed on the given controller `port`
  # during the current frame (rising edge transition from released to pressed).
  #
  # Parameters:
  # - `port`: Controller port index (0 for Player 1 / Port 1, 1 for Player 2 / Port 2).
  # - `button`: DualShock 2 physical button (e.g. `Button::Cross`).
  #
  # Example:
  # ```
  # if Citrine.button_pressed?(0, Button::Cross)
  #   jump
  # end
  # ```
  def self.button_pressed?(port : Int32 | Port, button : ::Button | Citrine::Button | PadButton | Int32) : Bool
    p = port.is_a?(Port) ? port.index : port
    Citrine::Hardware::VirtualPad.button_pressed?(p, button)
  end

  # Returns true if the specified `button` was released on the given controller `port`
  # during the current frame (falling edge transition from pressed to released).
  #
  # Parameters:
  # - `port`: Controller port index (0 for Player 1 / Port 1, 1 for Player 2 / Port 2).
  # - `button`: DualShock 2 physical button (e.g. `Button::Cross`).
  def self.button_released?(port : Int32 | Port, button : ::Button | Citrine::Button | PadButton | Int32) : Bool
    p = port.is_a?(Port) ? port.index : port
    Citrine::Hardware::VirtualPad.button_released?(p, button)
  end

  # Returns the analog stick axis value (-1.0 to 1.0) on the given controller `port`.
  #
  # Parameters:
  # - `port`: Controller port index (0 for Player 1, 1 for Player 2).
  # - `axis`: 0 = Left Stick X, 1 = Left Stick Y, 2 = Right Stick X, 3 = Right Stick Y.
  def self.get_analog(port : Int32 | Port, axis : Int32) : Float32
    p = port.is_a?(Port) ? port.index : port
    Citrine::Hardware::VirtualPad.get_analog(p, axis)
  end

  # Sets the vibration rumble motors for the specified controller `port`.
  #
  # Parameters:
  # - `port`: Controller port index (0 for Player 1, 1 for Player 2).
  # - `small_motor`: 0 (off) or 1 (on) for the high-frequency vibration motor.
  # - `large_motor`: 0 to 255 for the low-frequency weight motor speed.
  def self.set_rumble(port : Int32 | Port, small_motor : UInt8 | Int32, large_motor : UInt8 | Int32) : Nil
    p = port.is_a?(Port) ? port.index : port
    Citrine::Hardware::VirtualPad.set_rumble(p, small_motor.to_u8, large_motor.to_u8)
  end

  # Returns a high-level `Controller` handle bound to the specified player / controller port.
  #
  # Example:
  # ```
  # p1 = Citrine.player(0)
  # p2 = Citrine.player(1)
  #
  # if p1.button_pressed?(Button::Cross)
  #   p1.rumble(small: 1, large: 128)
  # end
  # ```
  def self.player(port : Int32 | Port) : Controller
    Controller.new(port)
  end

  # Alias for `Citrine.player(port)` returning a `Controller` handle for the given port.
  def self.pad(port : Int32 | Port) : Controller
    Controller.new(port)
  end

  # =========================================================================
  # Audio (SPU2)
  # =========================================================================

  # Loads an ADPCM audio sample into SPU2 sound memory and returns a sound handle ID.
  def self.load_sound(path : String) : UInt32
    1_u32
  end

  # Starts playback of audio sample `sound_id` (`Sound`, handle ID, or `.cas` path) on an available SPU2 hardware voice channel.
  def self.play_sound(sound_id : Citrine::Audio::Sound | UInt32 | Int32 | String)
  end

  # Stops playback of audio sample `sound_id`.
  def self.stop_sound(sound_id : Citrine::Audio::Sound | UInt32 | UInt16 | Int32)
  end

  # Sets the playback volume for an active sound effect.
  def self.set_sound_volume(sound_id : Citrine::Audio::Sound | UInt32 | UInt16 | Int32, vol : Int32)
  end

  # Sets the playback pitch multiplier for an active sound effect.
  def self.set_sound_pitch(sound_id : Citrine::Audio::Sound | UInt32 | UInt16 | Int32, pitch : Float32 | Float64 | Number)
  end

  # Unloads sound sample from SPU2 sound memory (`0x24000..0x1FFFFF`).
  def self.unload_sound(sound_id : Citrine::Audio::Sound | UInt32 | UInt16 | Int32)
  end

  # Returns the exact playback duration in seconds of a loaded SPU2 `.vag` sound effect handle.
  def self.sound_duration(sound_id : Citrine::Audio::Sound | UInt32 | UInt16 | Int32) : Float32
    _ = sound_id
    0.0_f32
  end

  # Opens a streamed `.cas` background music handle.
  def self.load_music_stream(path : String, loop : Bool = true) : Music
    Music.load(path, loop)
  end

  # Starts streaming `.cas` background music on SPU2 via `S.IRX`.
  def self.play_music_stream(music : Music | String) : Bool
    music.is_a?(Music) ? music.play : play_stream(music)
  end

  # Pauses the active `.cas` background music stream.
  def self.pause_music_stream(music : Music? = nil) : Bool
    _ = music
    pause_stream
  end

  # Resumes the paused `.cas` background music stream.
  def self.resume_music_stream(music : Music? = nil) : Bool
    _ = music
    resume_stream
  end

  # Stops the active `.cas` background music stream.
  def self.stop_music_stream(music : Music? = nil) : Bool
    _ = music
    stop_stream
  end

  # Unloads / stops the `.cas` background music stream.
  def self.unload_music_stream(music : Music? = nil) : Nil
    _ = music
    stop_stream
    nil
  end

  # No-op Raylib compatibility hook (`S.IRX` streams `.cas` autonomously on the PS2 IOP).
  def self.update_music_stream(music : Music? = nil) : Nil
    _ = music
    nil
  end

  # Freezes all active SPU2 polyphonic `.vag` sound effect voices (`Voices 2..21`) in-place without key-off.
  def self.pause_sounds : Bool
    true
  end

  # Unfreezes all paused SPU2 polyphonic `.vag` sound effect voices (`Voices 2..21`), optionally scaling volume (`256 == 1.0x`).
  def self.resume_sounds(vol_scale_256 : Int32 = 256) : Bool
    _ = vol_scale_256
    true
  end

  # Immediately halts and keys off all active or paused SPU2 polyphonic `.vag` sound effect voices (`Voices 2..21`).
  def self.stop_all_sounds : Bool
    true
  end

  # Queries the live SPU2 hardware `SD_VA_NAX` byte address for Core 0 `voice` (`0..23`).
  def self.voice_nax(voice : Int32) : Int32
    _ = voice
    0
  end

  # Uploads raw 16-byte-aligned ADPCM data from EE RAM to SPU2 Sound RAM (`spu_addr`).
  def self.spu_upload_raw(spu_addr : Int32, ee_ptr : Pointer(UInt8), byte_len : Int32) : Int32
    1
  end

  # Controls SPU2 hardware voices (0=stop, 1=play, 2=vol/pitch).
  def self.spu_voice_control(voice : Int32, op : Int32, spu_addr : Int32, loop_addr : Int32, pitch : Int32, vol : Int32) : Int32
    1
  end

  # Drives the continuous hardware SPU2 stereo ADPCM ring buffer (Voices 22+23 at 0x0C000/0x10000) & returns monotonic played_blocks.
  def self.spu_stereo_ring(op : Int32, arg0 : Int32, arg1 : Int32, left_ptr : Pointer(UInt8), right_ptr : Pointer(UInt8), out_state_ptr : Pointer(UInt8)) : Int32
    0
  end

  # Decodes a CVF2 SWAR 4x4 block-compressed video frame directly into a 16B-aligned PSMCT16 canvas buffer.
  def self.video_decode_cvf2(canvas_ptr : Pointer(UInt8), width : Int32, height : Int32, payload_ptr : Pointer(UInt8), payload_len : Int32) : Int32
    1
  end

  # Reads `count` 2,048-byte sectors starting at `sector_offset` from a VFS/DVD/Host file (safe past 2 GiB / 4 GiB).
  def self.read_file_sectors(path : String, sector_offset : Int32, count : Int32, dest_ptr : Pointer(UInt8)) : Int32
    count
  end

  # Starts streaming a `.cas` ADPCM track from `start_lba` across `num_banks` 32 KB banks at `pitch_reg`.
  def self.play_lba_stream(start_lba : Int32, num_banks : Int32, pitch_reg : Int32) : Int32
    1
  end

  # Returns free bytes remaining in the dynamic SPU2 SFX pool (`0x24000..0x1FFFFF`).
  def self.free_memory : Int32
    1_949_696
  end

  # Low-level VFS / optical sector helpers
  def self.vfs_control(op : Int32, path : String, arg : Int32) : Int32
    0
  end

  def self.cdvd_read_sectors(lba : Int32, count : Int32, dest_ptr : Pointer(UInt8)) : Int32
    count * 2048
  end

  def self.fs_size(path : String) : Int32
    0
  end

  def self.fs_read_chunk(path : String, offset : Int32, dest_ptr : Pointer(UInt8), count : Int32) : Int32
    0
  end

  # Plays a CD-DA optical audio track (e.g. track 2..99) streaming directly from the disc drive via SPU2.
  def self.play_cdda_track(track : Int32) : Bool
    Citrine::Audio.play_cdda_track(track)
  end

  # Stops CD-DA optical audio streaming.
  def self.stop_cdda : Bool
    Citrine::Audio.stop_cdda
  end

  # Returns 1 if a CD-DA track is currently playing.
  def self.cdda_status : Int32
    Citrine::Audio.cdda_status
  end

  # Sets the master optical CD-DA / SPU2 volume (0-255).
  def self.set_volume(vol : Int32) : Int32
    Citrine::Audio.set_volume(vol)
  end

  # Starts background streaming playback of a Citrine Audio Stream (.cas) file.
  def self.play_stream(path_or_track : String | Int32) : Bool
    true
  end

  # Pauses the active audio stream.
  def self.pause_stream : Bool
    true
  end

  # Resumes paused audio streaming.
  def self.resume_stream : Bool
    true
  end

  # Stops the active audio stream.
  def self.stop_stream : Bool
    true
  end

  # Seeks to an arbitrary position (in seconds) in the active audio stream.
  def self.seek_stream(time_sec : Float32 | Float64 | Int32) : Bool
    true
  end

  # Sets the streaming playback volume (0-255).
  def self.set_stream_volume(vol : Int32) : Bool
    true
  end

  # Returns current playback position in seconds for the active audio stream.
  def self.stream_playback_time : Float32
    0.0_f32
  end

  # Returns total duration in seconds for the active audio stream.
  def self.stream_duration : Float32
    0.0_f32
  end

  # =========================================================================
  # Video (IPU MPEG-2 / PSS)
  # =========================================================================

  # Loads an MPEG-2 / PSS video stream from disc and returns a video stream handle ID.
  def self.load_video(path : String) : UInt32
    1_u32
  end

  # Starts video playback via the hardware IPU DMA pipeline.
  def self.play_video(video_id : UInt32, loop : Bool = false) : Bool
    true
  end

  # Renders the most recently decoded IPU video frame as a textured rectangle on screen.
  def self.draw_video_frame(video_id : UInt32, x : Number, y : Number, width : Number, height : Number)
  end

  # Returns true if video stream playback has reached the end of stream.
  def self.video_finished?(video_id : UInt32) : Bool
    false
  end

  # Pauses video stream decoding and playback.
  def self.pause_video(video_id : UInt32)
  end

  # Stops video stream playback and resets decoder position.
  def self.stop_video(video_id : UInt32)
  end

  # =========================================================================
  # Coroutines & Concurrency
  # =========================================================================

  # Lightweight coroutine fiber abstraction executing cooperatively on the EE MIPS processor.
  class Fiber
    # Unique 32-bit fiber identification number.
    property id : UInt32
    # Execution liveness state of the fiber.
    property alive : Bool

    # Creates a Fiber instance with given ID.
    def initialize(@id : UInt32 = 0_u32)
      @alive = true
    end

    # Cooperatively relinquishes CPU execution to allow other fibers to run.
    def self.yield
      Citrine.yield
    end

    # Returns the Fiber ID of the currently executing fiber.
    def self.current_id : UInt32
      Citrine.fiber_id
    end

    # Returns true if the fiber identified by `id` is active and alive.
    def self.alive?(id : UInt32) : Bool
      Citrine.fiber_alive?(id)
    end

    # Returns true if this fiber instance is still alive.
    def alive? : Bool
      @alive && Citrine.fiber_alive?(@id)
    end

    # Resumes paused execution of this fiber.
    def resume
    end
  end

  @@fiber_counter : UInt32 = 1_u32
  @@fiber_ids = Hash(::Fiber, UInt32).new
  @@active_fiber_ids = Set(UInt32).new([0_u32])

  # Spawns a new concurrent cooperative fiber executing `block`.
  def self.spawn(&block : -> Nil) : Citrine::Fiber
    fid = @@fiber_counter
    @@fiber_counter &+= 1
    @@active_fiber_ids.add(fid)
    fib_obj = Citrine::Fiber.new(fid)
    ::spawn do
      cur = ::Fiber.current
      @@fiber_ids[cur] = fid
      begin
        block.call
      ensure
        fib_obj.alive = false
        @@active_fiber_ids.delete(fid)
        @@fiber_ids.delete(cur)
      end
    end
    fib_obj
  end

  # Relinquishes the current fiber's execution slice.
  def self.yield
    ::Fiber.yield
  end

  # Suspends execution for `seconds` duration.
  def self.sleep(seconds : Number)
    ::sleep(seconds.seconds)
  end

  # Returns the unique 32-bit ID of the calling fiber.
  def self.fiber_id : UInt32
    @@fiber_ids[::Fiber.current]? || 0_u32
  end

  # Returns true if the fiber identified by `id` is alive.
  def self.fiber_alive?(id : UInt32) : Bool
    @@active_fiber_ids.includes?(id)
  end

  # =========================================================================
  # Channel Native Primitives & Citrine::Channel Class
  # =========================================================================

  # Typed FIFO synchronization channel for message passing between fibers.
  class Channel(T)
    # Maximum number of elements the channel can buffer before senders yield.
    getter capacity : Int32
    # Internal native runtime channel handle ID.
    getter handle : UInt32
    @queue : Deque(T)
    @closed : Bool

    # Creates a channel with the given buffer `capacity`.
    def initialize(@capacity : Int32 = 32)
      @handle = Citrine.channel_new(@capacity)
      @queue = Deque(T).new(@capacity)
      @closed = false
    end

    # Sends `value` into the channel. If full, cooperatively yields until space is available.
    def send(value : T) : Bool
      return false if @closed
      yields = 0
      while full?
        Citrine.yield
        yields += 1
        return false if @closed || yields > 10_000
      end
      @queue.push(value)
      Citrine.channel_send(@handle, value)
      true
    end

    # Attempts to send `value` without blocking. Returns true if queued, false if full or closed.
    def try_send(value : T) : Bool
      return false if @closed || full?
      @queue.push(value)
      Citrine.channel_send(@handle, value)
      true
    end

    # Receives next item from the channel, cooperatively yielding until an item is ready.
    def receive : T?
      yields = 0
      while empty?
        return nil if @closed
        Citrine.yield
        yields += 1
        return nil if yields > 10_000
      end
      @queue.shift?
    end

    # Attempts to receive next item without blocking. Returns item or `nil` if empty.
    def try_receive : T?
      @queue.shift?
    end

    # Returns number of items currently buffered in the channel.
    def size : Int32
      @queue.size
    end

    # Alias for `size`.
    def count : Int32
      size
    end

    # Returns true if channel contains 0 buffered items.
    def empty? : Bool
      @queue.empty?
    end

    # Returns true if channel buffer is at capacity.
    def full? : Bool
      @queue.size >= @capacity
    end

    # Returns true if channel has been closed.
    def closed? : Bool
      @closed
    end

    # Closes channel, waking pending receivers.
    def close
      @closed = true
    end
  end

  # Native runtime hook creating a new channel buffer with `capacity`.
  def self.channel_new(capacity : Int32 = 32) : UInt32
    1_u32
  end

  # Native runtime hook sending value to channel `handle`.
  def self.channel_send(handle : UInt32, value) : Bool
    true
  end

  # Native runtime hook receiving value from channel `handle`.
  def self.channel_receive(handle : UInt32)
    nil
  end

  # Native runtime hook attempting non-blocking receive from channel `handle`.
  def self.channel_try_receive(handle : UInt32)
    nil
  end

  # Native runtime hook querying element count in channel `handle`.
  def self.channel_count(handle : UInt32) : Int32
    0
  end

  # Native runtime hook querying buffer capacity in channel `handle`.
  def self.channel_capacity(handle : UInt32) : Int32
    32
  end

  # High-level concurrency helpers for fan-out worker topologies and multicast broadcasts.
  module Concurrency
    # Dispatches incoming items from `input_channel` across `worker_count` background worker fibers.
    def self.fan_out(input_channel : Citrine::Channel(T), worker_count : Int32, &worker_block : T -> Nil) forall T
      worker_count.times do
        Citrine.spawn do
          while true
            if item = input_channel.receive
              worker_block.call(item)
            else
              Citrine.yield
            end
          end
        end
      end
    end

    # Multicasts `value` by sending to every channel in `channels`.
    def self.broadcast(channels : Array(Citrine::Channel(T)), value : T) forall T
      channels.each do |ch|
        ch.send(value)
      end
    end
  end

  # =========================================================================
  # Diagnostics & Safety
  # =========================================================================

  # Enables or disables the on-screen developer diagnostic overlay.
  def self.debug_overlay=(enabled : Bool)
  end

  # Logs informational message `msg`.
  def self.log(msg : String)
    puts msg
  end

  # Prints `msg` without newline.
  def self.print(msg : String)
    puts msg
  end

  # Prints `msg` followed by newline.
  def self.puts(msg : String)
    puts msg
  end

  # Prints `msg` directly to EE SIO UART console.
  def self.debug_puts(msg : String)
    puts msg
  end

  # Formats and emits diagnostic log message `msg`.
  def self.debug_log(msg : String)
    puts msg
  end

  # Executes inline MIPS R5900, COP0, or COP2 assembly instructions directly on the Emotion Engine silicon.
  # Returns integer value from $v0 (register 2) if evaluated in an expression context.
  def self.asm(*instructions) : Int32
    0
  end

  # Hardware CD-DA & SPU2 Audio Streaming Subsystem
  module Audio
    # Plays a CD-DA optical audio track (e.g. track 2..99) streaming directly from the disc drive via SPU2.
    def self.play_cdda_track(track : Int32) : Bool
      Citrine.puts("[CITRINE AUDIO] Playing CD-DA Audio Track #{track} via SPU2")
      true
    end

    # Stops CD-DA optical audio streaming.
    def self.stop_cdda : Bool
      Citrine.puts("[CITRINE AUDIO] Stopped CD-DA Audio Track")
      true
    end

    # Returns 1 if a CD-DA track is currently playing.
    def self.cdda_status : Int32
      1
    end

    # Sets the master CD-DA / SPU2 audio playback volume (0..255).
    def self.set_volume(vol : Int32) : Int32
      Citrine.puts("[CITRINE AUDIO] CD-DA Volume set to #{vol}")
      vol
    end
  end

  # Declarative Disc Asset Baking Stubs (processed at compile-time by MacroExpander)
  def self.bake(path : String, target : String? = nil) : String
    target || path
  end

  def self.bake_texture(path : String, target : String? = nil, width : Int32 = 128, height : Int32 = 128, clut : Int32 = 8) : String
    target || path
  end

  def self.bake_cd_track(path : String, track_number : Int32? = nil) : Int32
    track_number || 2
  end

  def self.bake_dvd_video(path : String, target : String? = nil) : String
    target || path
  end

  def self.bake_spu2_sound(path : String, target : String? = nil) : String
    target || path
  end

  def self.bake_pack(dir : String, target : String? = nil) : String
    target || "#{File.basename(dir.rstrip('/'))}.PAK".upcase
  end

  def self.bake_video(path : String, target : String? = nil, fps : Int32 = 15, width : Int32 = 320, height : Int32 = 224) : String
    target || File.basename(path).sub(/\.[^.]+$/, ".cvf")
  end

  def self.bake_font(path : String, target : String? = nil, size : Int32 = 16) : String
    target || File.basename(path).sub(/\.[^.]+$/, ".cbf")
  end

  class DiscZoneBuilder
    def contiguous!(enabled : Bool = true); end

    def contiguous(enabled : Bool = true); end

    def overlay(id : Int32, source : String, target : String? = nil); end

    def overlay(target : String); end

    def place(*paths : String); end

    def include_files(*paths : String); end

    def replicate(*paths : String); end

    def duplicate(*paths : String); end

    def side_by_side(*paths : String); end

    def stream(*paths : String); end
  end

  class DiscLayoutBuilder
    def media(kind : Symbol | String); end

    def contiguous_zones!(enabled : Bool = true); end

    def contiguous_zones(enabled : Bool = true); end

    def pack_by_default(enabled : Bool = true); end

    def default_pack(name : String); end

    def loose(*paths : String); end

    def side_by_side(*paths : String); end

    def replicate(path : String, across : Array(Symbol) | Array(String) = [] of Symbol); end

    def zone(name : Symbol | String, pack : String? = nil, contiguous : Bool = false, &block : DiscZoneBuilder -> Nil)
      b = DiscZoneBuilder.new
      with b yield b
    end

    def zone(name : Symbol | String, pack : String? = nil, contiguous : Bool = false); end

    def room(name : Symbol | String, pack : String? = nil, &block : DiscZoneBuilder -> Nil)
      b = DiscZoneBuilder.new
      with b yield b
    end

    def rooms(glob : String, assets_dir : String = "assets/rooms", pack_prefix : String = "R", ovl_dir : String = "ovl", start_id : Int32 = 1)
      _ = glob
      _ = assets_dir
      _ = pack_prefix
      _ = ovl_dir
      _ = start_id
    end
  end

  def self.disc_layout(&block : DiscLayoutBuilder -> Nil) : Nil
    b = DiscLayoutBuilder.new
    with b yield b
    nil
  end

  def self.zone_id(name : Symbol | String) : Int32
    s = name.to_s.downcase
    h = 0x811C9DC5_u32
    s.each_byte do |b|
      h ^= b.to_u32
      h &*= 0x01000193_u32
    end
    ((h & 0x7FFF_u32) | 1_u32).to_i32
  end

  def self.disc_files : Array(String)
    [] of String
  end

  # Embeds a plain `.txt` or custom data file onto the ISO-9660 disc image (either packed into `ASSETS.PAK` / `DISC.TOC`
  # or placed as a raw loose ISO-9660 file when `loose: true`) and returns its virtual disc path.
  def self.embed_file(path : String, target : String? = nil, *, as as_target : String? = nil, loose : Bool = false) : String
    _ = loose
    as_target || target || File.basename(path)
  end

  def self.run_tool(tool_path : String, *args)
    _ = tool_path
    _ = args
    nil
  end

  # Raises an unrecoverable engine panic with error description `msg`.
  def self.panic(msg : String)
    raise msg
  end
end

# Bakes an asset file into a PS2-optimized disc resource at compile time and returns its virtual disc path.
def bake(path : String, target : String? = nil, *, as as_target : String? = nil, loose : Bool = false) : String
  Citrine.embed_file(path, target, as: as_target, loose: loose)
end

# Embeds a `.txt` or custom data file onto the PlayStation 2 optical disc image at compile time and returns its virtual disc path.
#
# - Default (`loose: false`): packed into `ASSETS.PAK` / `DISC.TOC`, readable via `File.read(path)` or `Citrine::FS.read_text(path)`.
# - `loose: true`: written directly to the ISO-9660 filesystem (e.g. `cdrom0:/NOTES.TXT`), readable via `File.read("cdrom0:/NOTES.TXT")` or `File.read("NOTES.TXT")`.
def embed_file(path : String, target : String? = nil, *, as as_target : String? = nil, loose : Bool = false) : String
  Citrine.embed_file(path, target, as: as_target, loose: loose)
end

# Converts a source image (`.png`, `.jpg`, `.bmp`, `.webp`) into a hardware GS `CBT1` indexed CLUT texture at compile time.
def bake_texture(path : String, target : String? = nil, width : Int32 = 128, height : Int32 = 128, clut : Int32 = 8) : String
  Citrine.bake_texture(path, target, width, height, clut)
end

# Transcodes an audio file into a CD-DA / optical audio track at compile time and returns its 1-based track index.
def bake_cd_track(path : String, track_number : Int32? = nil) : Int32
  Citrine.bake_cd_track(path, track_number)
end

# Transcodes a video file into a PlayStation 2 DVD MPEG-2 / `CVF2` optical stream at compile time.
def bake_dvd_video(path : String, target : String? = nil) : String
  Citrine.bake_dvd_video(path, target)
end

# Converts a sound effect (`.wav`, `.ogg`, `.mp3`, `.flac`) into a hardware SPU2 ADPCM `.vag` sample at compile time.
def bake_spu2_sound(path : String, target : String? = nil) : String
  Citrine.bake_spu2_sound(path, target)
end

# Packs a directory of assets into a 2,048-byte sector-aligned `CPA1` `.PAK` archive at compile time.
def bake_pack(dir : String, target : String? = nil) : String
  Citrine.bake_pack(dir, target)
end

# Transcodes a source video clip into a hardware GS `CVF1`/`CVF2` FMV stream at compile time.
def bake_video(path : String, target : String? = nil, fps : Int32 = 15, width : Int32 = 320, height : Int32 = 224) : String
  Citrine.bake_video(path, target, fps, width, height)
end

# Bakes a TrueType/OpenType/BDF/BMFont typeface into a pan-Unicode GS `CBF2` bitmap font atlas at compile time.
def bake_font(path : String, target : String? = nil, size : Int32 = 16) : String
  Citrine.bake_font(path, target, size)
end

# Declaratively configures contiguous optical disc LBA zones, `.PAK` archives, and zero-seek replicated files.
#
# ```
# disc_layout do |disc|
#   disc.zone :zone_alpha, pack: "ALPHA.PAK"
# end
# ```
def disc_layout(&block : Citrine::DiscLayoutBuilder -> Nil) : Nil
  Citrine.disc_layout(&block)
end

# Resolves the numeric zone identifier for a named optical disc LBA zone declared via `disc_layout`.
def zone_id(name : Symbol | String) : Int32
  Citrine.zone_id(name)
end

# Transcodes an audio track into a zero-CPU stereo SPU2 ADPCM `.cas` optical music stream at compile time.
def bake_stream(path : String, target : String? = nil, bitrate : Int32 = 96_000) : String
  target || File.basename(path).sub(/\.[^.]+$/, ".cas")
end

# Returns the list of virtual file paths staged onto the optical disc image (`DISC.TOC`).
def disc_files : Array(String)
  Citrine.disc_files
end

# Registers a dynamic `COV1` code overlay `.cr` source file to be compiled to `disc_path` (`.OVL`) during ISO mastering.
def register_overlay(id : Int32, disc_path : String, source_cr : String) : Int32
  Citrine.register_overlay(id, disc_path, source_cr)
end

# Declaratively defines a dynamic `COV1` code overlay's lifecycle (`init`, `step`, `draw`, `shutdown`).
#
# ```
# overlay do
#   init { |seed| setup_world(seed) }
#   step { update_world }
#   draw { render_world }
#   shutdown { cleanup_world }
# end
# ```
def overlay(state_class = nil, &block : Citrine::OverlayDslBuilder -> Nil) : Nil
  Citrine.overlay(state_class, &block)
end

# Declaratively mounts one or more `COV1` dynamic code overlays onto the optical disc with automatic IDs.
#
# ```
# overlays do
#   mount "./rooms/intro.cr", as: "OVL/INTRO.OVL"
# end
# ```
def overlays(start_id : Int32 = 1, &block : Citrine::OverlaysDslBuilder -> Nil) : Nil
  Citrine.overlays(start_id, &block)
end

# Executes `block` inside a scoped Tier-2 temporary memory arena that reclaims non-escaping allocations on exit.
def arena(tag : Symbol | String = :arena, &block)
  Citrine.arena(tag, &block)
end

# Returns the pixel width of a GS VRAM texture (`Texture` or integer handle).
def texture_width(tex : Texture | UInt32 | Int32) : Int32
  Citrine.texture_width(tex)
end

# Returns the pixel height of a GS VRAM texture (`Texture` or integer handle).
def texture_height(tex : Texture | UInt32 | Int32) : Int32
  Citrine.texture_height(tex)
end

# Returns `true` if `tex` references a live GS VRAM texture slot.
def texture_valid?(tex : Texture | UInt32 | Int32) : Bool
  Citrine.texture_valid?(tex)
end

# Returns the number of free 256-byte GS VRAM blocks remaining in the dynamic texture pool (`0..7424`).
def vram_free_blocks : Int32
  Citrine.vram_free_blocks
end

# Returns the free GS VRAM capacity remaining in kilobytes.
def vram_free_kb : Int32
  Citrine.vram_free_kb
end

# Reads a 32-bit entropy seed from the PlayStation 2 CDVD real-time clock (RTC).
def rtc_seed : Int32
  Citrine.rtc_seed
end

# Returns `true` when the active GS display loop has requested shutdown (inverse of `Citrine.window_open?`).
def window_should_close? : Bool
  !Citrine.window_open?
end

# Returns the active Graphics Synthesizer horizontal framebuffer resolution in pixels (`640`).
def screen_width : Int32
  640
end

# Returns the active Graphics Synthesizer vertical framebuffer resolution in pixels (`448` NTSC / `512` PAL).
def screen_height : Int32
  448
end

# Draws the current Emotion Engine frame rate (`FPS`) counter on screen at `(x, y)`.
def draw_fps(x : Int32 = 16, y : Int32 = 16, size : Int32 = 16, color : Color = Citrine::Color::LIME) : Nil
  Citrine.draw_text("#{Citrine.get_fps} FPS", x, y, size, color)
end

# Draws UTF-8 `text` using a custom `Font` (`CBF2` atlas) at `(x, y)` with pixel height `size` and `color`.
def draw_text_ex(font : Font, text : String, x : Number, y : Number, size : Number = 16, color : Color = Citrine::Color::WHITE) : Nil
  font.draw(text, x.to_i32, y.to_i32, size.to_i32, color)
end

# Draws a filled 2D axis-aligned `Rect` (`rec`) in `color` on the Graphics Synthesizer.
def draw_rectangle_rec(rec : Rect, color : Color) : Nil
  Citrine.draw_rectangle(rec.x.to_i32, rec.y.to_i32, rec.width.to_i32, rec.height.to_i32, color)
end

# Draws a 24-segment wireframe 2D circle outline centered at `(cx, cy)` with `radius` and `color`.
def draw_circle_lines(cx : Number, cy : Number, radius : Number, color : Color) : Nil
  _ = cx
  _ = cy
  _ = radius
  _ = color
  nil
end

# Opens a streaming SPU2 optical music track (`.cas` / `.wav`) from `path` on disc.
def load_music_stream(path : String) : Music
  Music.load(path)
end

# Starts playback of a `Music` optical stream on the SPU2 hardware voice pair.
def play_music_stream(music : Music) : Nil
  music.play
end

# Pauses the active SPU2 optical music stream without resetting its disc sector cursor.
def pause_music_stream(music : Music? = nil) : Nil
  _ = music
  Citrine.pause_stream
end

# Resumes a paused SPU2 optical music stream from its current sector position.
def resume_music_stream(music : Music? = nil) : Nil
  _ = music
  Citrine.resume_stream
end

# Stops playback of the active SPU2 optical music stream.
def stop_music_stream(music : Music? = nil) : Nil
  _ = music
  Citrine.stop_cdda
end

# Advances streaming audio state (no-op on PS2 hardware where IOP `S.IRX` DMA-streams autonomously).
def update_music_stream(music : Music? = nil) : Nil
  _ = music
  nil
end

# Stops and releases an SPU2 `Music` stream handle.
def unload_music_stream(music : Music? = nil) : Nil
  _ = music
  Citrine.stop_cdda
end

struct Int
  def kbps : Int32
    self.to_i32 * 1000
  end
end

# Emits raw PlayStation 2 MIPS R5900 Emotion Engine assembly instructions inline into the compiled `.text` stream.
#
# ```
# asm("nop", "sync.l")
# ```
def asm(*instructions) : Int32
  0
end

require "./citrine/concurrency/select"
require "./citrine/concurrency/wait_group"
require "./citrine/concurrency/mutex"
require "./citrine/concurrency/semaphore"
require "./citrine/concurrency/once"
require "./citrine/concurrency/future"
require "./citrine/concurrency/worker_pool"
require "./citrine/concurrency/pipeline"
require "./citrine/concurrency/scope"
require "./citrine/concurrency/safety"
require "./citrine/hardware/iop"
require "./citrine/hardware/vu0"
require "./citrine/hardware/virtual_pad"
require "./citrine/hardware/gif"
require "./citrine/hardware/dma"
require "./citrine/hardware/eyetoy"
require "./citrine/audio"
require "./citrine/video"
require "./citrine/rng"

module Citrine
  alias WorkerPool = Citrine::Concurrency::WorkerPool
  alias ComputePool = Citrine::Concurrency::ComputePool
  alias Pipeline = Citrine::Concurrency::Pipeline
  alias Scope = Citrine::Concurrency::Scope
  alias VU0 = Citrine::Hardware::VU0

  module Concurrency
    alias WaitGroup = Citrine::WaitGroup
    alias Mutex = Citrine::Mutex
    alias Semaphore = Citrine::Semaphore
    alias Once = Citrine::Once
    alias Future = Citrine::Future
    alias Promise = Citrine::Promise
    alias SelectBuilder = Citrine::SelectBuilder

    # Module-level alias for `Citrine.select`.
    def self.select(&block : SelectBuilder -> Nil) : Bool
      Citrine.select(&block)
    end
  end
end

# Top-level context declaration block DSL:
#
# ```
# context(:game) do
#   require "citrine/draw3d"
#   require "./player"
# end
# ```
macro context(name, &block)
  {{block.body}}
end

# Top-level exit keyword breaking the active Citrine.main_loop
def exit(status : Int = 0)
  Citrine.exit_loop
  Process.exit(status)
end

# Top-level DSL keyword controlling whether the Citrine boot splash screen is displayed.
def boot_screen(enabled : Bool = true)
  Citrine.boot_screen(enabled)
end
