# Citrine GL - Immediate Mode Graphics Pipeline
# Provides familiar glBegin/glEnd semantics with ModelView matrix transformation

require "../citrine"

module Citrine
  # OpenGL-compatible immediate mode rendering subsystem featuring matrix stacks,
  # vertex assembly, UV mapping, and automatic polygon triangulation for the PS2 GS.
  module GL
    # Primitive assembly rasterization modes.
    enum Mode : UInt8
      # Individual points (1 pixel each).
      Points = 0
      # Independent line segments (2 vertices per line).
      Lines = 1
      # Connected line strip.
      LineStrip = 2
      # Closed line loop.
      LineLoop = 3
      # Independent triangles (3 vertices per triangle).
      Triangles = 4
      # Connected triangle strip.
      TriangleStrip = 5
      # Connected triangle fan around the initial vertex.
      TriangleFan = 6
      # Quadrilaterals (4 vertices per quad, auto-decomposed into 2 triangles).
      Quads = 7
    end

    # Immediate-mode mode constants mirroring traditional OpenGL.
    POINTS         = Mode::Points
    LINES          = Mode::Lines
    LINE_STRIP     = Mode::LineStrip
    LINE_LOOP      = Mode::LineLoop
    TRIANGLES      = Mode::Triangles
    TRIANGLE_STRIP = Mode::TriangleStrip
    TRIANGLE_FAN   = Mode::TriangleFan
    QUADS          = Mode::Quads

    # Face culling modes for 3D polygon assembly.
    CULL_NONE  = 0
    CULL_BACK  = 1
    CULL_FRONT = 2

    # Hardware PS2 GS ALPHA_1 blend mode constants.
    BLEND_NONE       = 0
    BLEND_ALPHA      = 1
    BLEND_ADD        = 2
    BLEND_SUBTRACT   = 3
    BLEND_FIXED      = 4
    BLEND_DEST_ALPHA = 5
    BLEND_PURE_ADD   = 6
    BLEND_DIFFERENCE = 7

    # GS ALPHA_1 formula selector constants: ((A - B) * C >> 7) + D
    GS_CS        = 0
    GS_CD        = 1
    GS_ZERO      = 2
    GS_AS        = 0
    GS_AD        = 1
    GS_FIX       = 2
    GS_SRC_COLOR = 0
    GS_DST_COLOR = 1
    GS_SRC_ALPHA = 0
    GS_DST_ALPHA = 1

    @@current_mode : Mode = Mode::Triangles
    @@in_begin : Bool = false
    @@current_color : Color = Color::White
    @@current_u : Float32 = 0.0_f32
    @@current_v : Float32 = 0.0_f32

    # Represents a 3D vertex with position, texture coordinates, and color attributes.
    struct Vertex
      # World/transformed X coordinate.
      property x : Float32
      # World/transformed Y coordinate.
      property y : Float32
      # World/transformed Z coordinate (depth).
      property z : Float32
      # Normalized horizontal texture coordinate (U).
      property u : Float32
      # Normalized vertical texture coordinate (V).
      property v : Float32
      # RGBA vertex color.
      property color : Color

      # Creates a new vertex with coordinates, UVs, and color.
      def initialize(@x, @y, @z, @u, @v, @color)
      end
    end

    @@vertices = Array(Vertex).new(128)

    # 4x4 Transformation Matrix Stack for ModelView transforms.
    struct Matrix4
      # Column-major 16-element float array representing the 4x4 matrix.
      property m : StaticArray(Float32, 16)

      # Initializes an identity matrix.
      def initialize
        @m = StaticArray(Float32, 16).new(0.0_f32)
        @m[0] = 1.0_f32
        @m[5] = 1.0_f32
        @m[10] = 1.0_f32
        @m[15] = 1.0_f32
      end

      # Initializes a matrix from raw 16-element float array.
      def initialize(@m : StaticArray(Float32, 16))
      end

      # Returns the 4x4 identity matrix.
      def self.identity : Matrix4
        Matrix4.new
      end

      # Multiplies 3D vector `(x, y, z, 1.0)` by this matrix and returns transformed coordinates.
      def transform(x : Float32, y : Float32, z : Float32) : Tuple(Float32, Float32, Float32)
        tx = @m[0]*x + @m[4]*y + @m[8]*z + @m[12]
        ty = @m[1]*x + @m[5]*y + @m[9]*z + @m[13]
        tz = @m[2]*x + @m[6]*y + @m[10]*z + @m[14]
        {tx, ty, tz}
      end

      # Multiplies this matrix with `other` matrix (`self * other`).
      def *(other : Matrix4) : Matrix4
        res = StaticArray(Float32, 16).new(0.0_f32)
        4.times do |i|
          4.times do |j|
            sum = 0.0_f32
            4.times do |k|
              sum += @m[k * 4 + j] * other.m[i * 4 + k]
            end
            res[i * 4 + j] = sum
          end
        end
        Matrix4.new(res)
      end
    end

    @@matrix_stack = Array(Matrix4).new(16)
    @@current_matrix : Matrix4 = Matrix4.identity

    # Begins assembly of primitives for the specified `mode`.
    def self.begin(mode : Mode)
      @@current_mode = mode
      @@in_begin = true
      @@vertices.clear
    end

    # Overload for integer primitive mode enum values.
    def self.begin(mode_int : Int)
      self.begin(Mode.new(mode_int.to_u8))
    end

    # Sets current vertex color using `Color` struct.
    def self.color(color : Color)
      @@current_color = color
    end

    # Sets current vertex color using RGBA components (0-255).
    def self.color(r : Number, g : Number, b : Number, a : Number = 255)
      @@current_color = Color.new(r.to_u8, g.to_u8, b.to_u8, a.to_u8)
    end

    # Sets current vertex color from packed 32-bit integer (RGBA or 0xRRGGBBAA).
    def self.color(hex : UInt32)
      r = (hex & 0xFF).to_u8
      g = ((hex >> 8) & 0xFF).to_u8
      b = ((hex >> 16) & 0xFF).to_u8
      a = ((hex >> 24) & 0xFF).to_u8
      @@current_color = Color.new(r, g, b, a)
    end

    # Sets active texture coordinates `(u, v)` for subsequent vertices.
    def self.tex_coord(u : Number, v : Number)
      @@current_u = u.to_f32
      @@current_v = v.to_f32
    end

    # Submits a vertex with coordinates `(x, y, z)`. Applies current matrix transform.
    def self.vertex(x : Number, y : Number, z : Number = 0.0)
      tx, ty, tz = @@current_matrix.transform(x.to_f32, y.to_f32, z.to_f32)
      @@vertices << Vertex.new(tx, ty, tz, @@current_u, @@current_v, @@current_color)
    end

    # Completes primitive definition and dispatches draw calls to the Citrine GS pipeline.
    def self.end
      return unless @@in_begin
      @@in_begin = false

      case @@current_mode
      when Mode::Points
        @@vertices.each do |v|
          Citrine.draw_rectangle(v.x.to_i32, v.y.to_i32, 1, 1, v.color)
        end
      when Mode::Lines
        i = 0
        while i + 1 < @@vertices.size
          v1 = @@vertices[i]
          v2 = @@vertices[i + 1]
          Citrine.draw_line(v1.x.to_i32, v1.y.to_i32, v2.x.to_i32, v2.y.to_i32, v1.color)
          i += 2
        end
      when Mode::LineStrip
        (0...(@@vertices.size - 1)).each do |i|
          v1 = @@vertices[i]
          v2 = @@vertices[i + 1]
          Citrine.draw_line(v1.x.to_i32, v1.y.to_i32, v2.x.to_i32, v2.y.to_i32, v1.color)
        end
      when Mode::LineLoop
        if @@vertices.size > 1
          (0...(@@vertices.size - 1)).each do |i|
            v1 = @@vertices[i]
            v2 = @@vertices[i + 1]
            Citrine.draw_line(v1.x.to_i32, v1.y.to_i32, v2.x.to_i32, v2.y.to_i32, v1.color)
          end
          first = @@vertices.first
          last = @@vertices.last
          Citrine.draw_line(last.x.to_i32, last.y.to_i32, first.x.to_i32, first.y.to_i32, last.color)
        end
      when Mode::Triangles
        i = 0
        while i + 2 < @@vertices.size
          v1 = @@vertices[i]
          v2 = @@vertices[i + 1]
          v3 = @@vertices[i + 2]
          Citrine.draw_triangle(v1.x, v1.y, v2.x, v2.y, v3.x, v3.y, v1.color)
          i += 3
        end
      when Mode::TriangleStrip
        (0...(@@vertices.size - 2)).each do |i|
          if i % 2 == 0
            v1, v2, v3 = @@vertices[i], @@vertices[i + 1], @@vertices[i + 2]
          else
            v1, v2, v3 = @@vertices[i + 1], @@vertices[i], @@vertices[i + 2]
          end
          Citrine.draw_triangle(v1.x, v1.y, v2.x, v2.y, v3.x, v3.y, v1.color)
        end
      when Mode::TriangleFan
        first = @@vertices[0]?
        if first
          (1...(@@vertices.size - 1)).each do |i|
            v2 = @@vertices[i]
            v3 = @@vertices[i + 1]
            Citrine.draw_triangle(first.x, first.y, v2.x, v2.y, v3.x, v3.y, first.color)
          end
        end
      when Mode::Quads
        # Granular decomposition: Each quad (4 vertices) decomposes into TWO triangles!
        i = 0
        while i + 3 < @@vertices.size
          v1 = @@vertices[i]
          v2 = @@vertices[i + 1]
          v3 = @@vertices[i + 2]
          v4 = @@vertices[i + 3]
          # Triangle 1: (v1, v2, v3)
          Citrine.draw_triangle(v1.x, v1.y, v2.x, v2.y, v3.x, v3.y, v1.color)
          # Triangle 2: (v1, v3, v4)
          Citrine.draw_triangle(v1.x, v1.y, v3.x, v3.y, v4.x, v4.y, v1.color)
          i += 4
        end
      end
    end

    # Pushes the active transformation matrix onto the matrix stack.
    def self.push_matrix
      @@matrix_stack.push(@@current_matrix)
    end

    # Restores the top matrix from the matrix stack.
    def self.pop_matrix
      if @@matrix_stack.size > 0
        @@current_matrix = @@matrix_stack.pop
      end
    end

    # Resets the active transformation matrix to identity.
    def self.load_identity
      @@current_matrix = Matrix4.identity
    end

    # Multiplies the active matrix by a translation matrix `(x, y, z)`.
    def self.translate(x : Number, y : Number, z : Number = 0.0)
      trans = Matrix4.identity
      trans.m[12] = x.to_f32
      trans.m[13] = y.to_f32
      trans.m[14] = z.to_f32
      @@current_matrix = @@current_matrix * trans
    end

    # Multiplies the active matrix by a non-uniform scale matrix `(x, y, z)`.
    def self.scale(x : Number, y : Number, z : Number = 1.0)
      s = Matrix4.identity
      s.m[0] = x.to_f32
      s.m[5] = y.to_f32
      s.m[10] = z.to_f32
      @@current_matrix = @@current_matrix * s
    end

    # Multiplies the active matrix by an arbitrary axis-angle rotation matrix (in degrees).
    def self.rotate(angle_deg : Number, x : Number, y : Number, z : Number)
      rad = angle_deg.to_f32 * (Math::PI.to_f32 / 180.0_f32)
      c = Math.cos(rad)
      s = Math.sin(rad)
      len = Math.sqrt(x*x + y*y + z*z).to_f32
      return if len == 0.0_f32
      nx = x.to_f32 / len
      ny = y.to_f32 / len
      nz = z.to_f32 / len

      r = Matrix4.identity
      r.m[0] = nx*nx*(1 - c) + c
      r.m[1] = ny*nx*(1 - c) + nz*s
      r.m[2] = nz*nx*(1 - c) - ny*s

      r.m[4] = nx*ny*(1 - c) - nz*s
      r.m[5] = ny*ny*(1 - c) + c
      r.m[6] = nz*ny*(1 - c) + nx*s

      r.m[8] = nx*nz*(1 - c) + ny*s
      r.m[9] = ny*nz*(1 - c) - nx*s
      r.m[10] = nz*nz*(1 - c) + c

      @@current_matrix = @@current_matrix * r
    end

    # Scoped immediate-mode primitive blocks (guaranteed glBegin / glEnd pairing)
    def self.triangles(&block)
      self.begin(Mode::Triangles)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.quads(&block)
      self.begin(Mode::Quads)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.lines(&block)
      self.begin(Mode::Lines)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.line_strip(&block)
      self.begin(Mode::LineStrip)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.points(&block)
      self.begin(Mode::Points)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.triangle_strip(&block)
      self.begin(Mode::TriangleStrip)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.triangle_fan(&block)
      self.begin(Mode::TriangleFan)
      begin
        yield
      ensure
        self.end
      end
    end

    def self.line_loop(&block)
      self.begin(Mode::LineLoop)
      begin
        yield
      ensure
        self.end
      end
    end

    # Sets active PS2 GS blend preset (`0..7`) with optional hardware `FIX` factor (`0x00..0x80`).
    def self.blend_mode(mode : Citrine::BlendMode | Int32, fix : Int32 = 0x40) : Nil
      m = mode.is_a?(Citrine::BlendMode) ? mode.value.to_i32 : mode
      state_control(8, m, fix)
      nil
    end

    # Programs raw PS2 GS `ALPHA_1` register formula: `Cout = ((A - B) * C >> 7) + D` with `FIX` (`0x00..0x80`).
    def self.blend_func_gs(a : Int32, b : Int32, c : Int32, d : Int32, fix : Int32 = 0x80) : Nil
      abcd = (a & 3) | ((b & 3) << 2) | ((c & 3) << 4) | ((d & 3) << 6)
      state_control(0, abcd, fix)
      nil
    end

    # Controls 32-bit Z-buffer write mask (`ZBUF_1.ZMSK`: false = read-only depth test for 3D transparency).
    def self.depth_mask(writable : Bool) : Nil
      state_control(1, writable ? 1 : 0, 0)
      nil
    end

    # Enables or disables hardware Z-testing (`TEST_1.ZTST`: 2 = GEQUAL reversed-Z, 3 = GREATER, 1 = ALWAYS).
    def self.depth_test(enabled : Bool, ztst : Int32 = 2) : Nil
      state_control(2, enabled ? 1 : 0, ztst)
      nil
    end

    # Controls GS `COLCLAMP` (`true` = saturating 0..255 RGB clamp, `false` = 8-bit modulo color wrap-around).
    def self.color_clamp(enabled : Bool) : Nil
      state_control(3, enabled ? 1 : 0, 0)
      nil
    end

    # Binds a GS VRAM texture handle (or `0` to unbind) for perspective-correct `STQ` 3D GL primitives.
    def self.bind_texture(tex : Texture | UInt32 | Int32) : Nil
      h = tex.is_a?(Texture) ? tex.handle.to_i32 : tex.to_i32
      state_control(4, h, 0)
      nil
    end

    # Unbinds any active texture from the `Citrine::GL` pipeline.
    def self.unbind_texture : Nil
      state_control(4, 0, 0)
      nil
    end

    # Selects smooth per-vertex Gouraud color/alpha interpolation (`true`) vs flat shading (`false`).
    def self.shade_model(smooth : Bool) : Nil
      state_control(5, smooth ? 1 : 0, 0)
      nil
    end

    # Selects 3D triangle face culling (`CULL_NONE = 0`, `CULL_BACK = 1`, `CULL_FRONT = 2`).
    def self.cull_face(mode : Int32) : Nil
      state_control(6, mode, 0)
      nil
    end

    # Configures pixel size (`1..16`) for `GL::POINTS` primitives.
    def self.point_size(px : Int32) : Nil
      state_control(7, px, 0)
      nil
    end

    # Enables or disables hardware GS `TEST_1` alpha-cutout discarding (`alpha <= aref` updates neither color nor Z-buffer).
    def self.alpha_test(enabled : Bool, aref : Int32 = 16) : Nil
      state_control(9, enabled ? 1 : 0, aref)
      nil
    end

    # Selects bilinear texture filtering (`true`) vs crisp nearest-neighbor pixel-art sampling (`false`).
    def self.tex_filter(bilinear : Bool) : Nil
      state_control(10, bilinear ? 1 : 0, 0)
      nil
    end

    # Globally forces crisp nearest-neighbor (`TEX1_1 = 0x00`) texture sampling across all 2D sprites,
    # 3D models, billboards, particles, and bitmap fonts when `enabled` is `true`.
    def self.force_nearest_filter(enabled : Bool) : Nil
      state_control(14, enabled ? 1 : 0, 0)
      nil
    end

    # Selects texture coordinate UV clamping (`true` = clamp-to-edge, `false` = repeat tiling).
    def self.tex_wrap(clamp : Bool) : Nil
      state_control(11, clamp ? 1 : 0, 0)
      nil
    end

    # Configures hardware PS2 GS 3D distance fogging (`FOGCOL 0x3D`, `PRIM.FGE`, and per-vertex `FOG 0x0A`).
    def self.fog(enabled : Bool, color : Color = Color::Black, start_dist : Number = 2.0_f32, end_dist : Number = 20.0_f32) : Nil
      state_control(13, start_dist.to_f32.unsafe_as(Int32), end_dist.to_f32.unsafe_as(Int32))
      state_control(12, enabled ? 1 : 0, color.to_u32.to_i32!)
      nil
    end

    # Configures hardware PS2 GS 3D world-space Y height fogging (`FOGCOL 0x3D`, `PRIM.FGE`, and per-vertex `FOG 0x0A`).
    # Supports both upward/ceiling fog (`y_end > y_start`, 0% fog at/below `y_start` -> 100% fog at/above `y_end`)
    # and downward/ground fog (`y_end < y_start`, 0% fog at/above `y_start` -> 100% fog at/below `y_end`).
    def self.height_fog(enabled : Bool, color : Color = Color::White, y_start : Number = 4.0_f32, y_end : Number = 12.0_f32) : Nil
      state_control(16, y_start.to_f32.unsafe_as(Int32), y_end.to_f32.unsafe_as(Int32))
      state_control(12, enabled ? 1 : 0, color.to_u32.to_i32!)
      nil
    end

    # Configures hardware PS2 GS 3D planar camera-space Z depth fogging (`metric = zc` along the camera forward axis).
    def self.z_fog(enabled : Bool, color : Color = Color::Black, z_start : Number = 2.0_f32, z_end : Number = 20.0_f32) : Nil
      state_control(18, z_start.to_f32.unsafe_as(Int32), z_end.to_f32.unsafe_as(Int32))
      state_control(12, enabled ? 1 : 0, color.to_u32.to_i32!)
      nil
    end

    # Configures hardware PS2 GS 3D exponential (`Exp`, Beer-Lambert `exp(-d * density)`) atmospheric fogging.
    def self.exp_fog(enabled : Bool, color : Color = Color::Black, density : Number = 0.06_f32) : Nil
      state_control(19, density.to_f32.unsafe_as(Int32), 0)
      state_control(12, enabled ? 1 : 0, color.to_u32.to_i32!)
      nil
    end

    # Configures hardware PS2 GS 3D squared-exponential (`Exp2`, `exp(-(d * density)^2)`) dense blizzard/smoke fogging.
    def self.exp2_fog(enabled : Bool, color : Color = Color::Black, density : Number = 0.06_f32) : Nil
      state_control(19, density.to_f32.unsafe_as(Int32), 1)
      state_control(12, enabled ? 1 : 0, color.to_u32.to_i32!)
      nil
    end

    # Configures hardware PS2 GS 3D dual-layer fogging combining planar camera-Z horizon haze (`z_start..z_end`)
    # with world-space Y ground mist or cloud canopy (`y_start..y_end`).
    def self.layered_fog(
      enabled : Bool,
      color : Color,
      z_start : Number,
      z_end : Number,
      y_start : Number,
      y_end : Number,
    ) : Nil
      state_control(18, z_start.to_f32.unsafe_as(Int32), z_end.to_f32.unsafe_as(Int32))
      state_control(20, y_start.to_f32.unsafe_as(Int32), y_end.to_f32.unsafe_as(Int32))
      state_control(12, enabled ? 1 : 0, color.to_u32.to_i32!)
      nil
    end

    # Toggles active 3D hardware fog without changing the previously configured fog mode, color, or range.
    def self.fog_enabled(enabled : Bool) : Nil
      state_control(15, enabled ? 1 : 0, 0)
      nil
    end

    # Globally enables or disables 3D `Model` Gouraud studio directional lighting (`true` by default).
    # Pass `false` for unlit/baked-albedo 3D games so quad/triangle brightness stays completely independent of camera angle.
    def self.lighting(enabled : Bool) : Nil
      state_control(17, enabled ? 1 : 0, 0)
      nil
    end

    # Low-level `NativeId::GLStateControl` dispatcher.
    def self.state_control(op : Int32, arg0 : Int32 = 0, arg1 : Int32 = 0) : Int32
      0
    end

    # Scoped matrix transformation block (guaranteed push_matrix / pop_matrix pairing)
    def self.matrix(&block)
      push_matrix
      begin
        yield
      ensure
        pop_matrix
      end
    end
  end
end
