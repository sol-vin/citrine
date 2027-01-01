# Citrine 3D Perspective Rendering Subsystem
# Modular engine abstraction - require "citrine/draw3d"

require "../citrine"
require "./math"

# 3D Axis-Aligned Bounding Box (AABB)
struct BoundingBox
  property min_x : Float32
  property min_y : Float32
  property min_z : Float32
  property max_x : Float32
  property max_y : Float32
  property max_z : Float32

  def initialize(
    @min_x : Float32 = Float32::MAX,
    @min_y : Float32 = Float32::MAX,
    @min_z : Float32 = Float32::MAX,
    @max_x : Float32 = -Float32::MAX,
    @max_y : Float32 = -Float32::MAX,
    @max_z : Float32 = -Float32::MAX,
  )
  end

  def initialize(min : Vector3, max : Vector3)
    @min_x = min.x
    @min_y = min.y
    @min_z = min.z
    @max_x = max.x
    @max_y = max.y
    @max_z = max.z
  end

  def min : Vector3
    Vector3.new(@min_x, @min_y, @min_z)
  end

  def max : Vector3
    Vector3.new(@max_x, @max_y, @max_z)
  end

  def update(x : Number, y : Number, z : Number)
    fx = x.to_f32
    fy = y.to_f32
    fz = z.to_f32
    @min_x = fx if fx < @min_x
    @min_y = fy if fy < @min_y
    @min_z = fz if fz < @min_z
    @max_x = fx if fx > @max_x
    @max_y = fy if fy > @max_y
    @max_z = fz if fz > @max_z
  end

  def update(v : Vector3)
    update(v.x, v.y, v.z)
  end

  def update(b : BoundingBox)
    update(b.min_x, b.min_y, b.min_z)
    update(b.max_x, b.max_y, b.max_z)
  end

  def center : Vector3
    Vector3.new((@min_x + @max_x) * 0.5_f32, (@min_y + @max_y) * 0.5_f32, (@min_z + @max_z) * 0.5_f32)
  end

  def size : Vector3
    Vector3.new(@max_x - @min_x, @max_y - @min_y, @max_z - @min_z)
  end
end

# Face culling mode for 3D triangles on Graphics Synthesizer
enum CullMode : UInt8
  None  = 0 # Render both front and back faces (glTF doubleSided)
  Back  = 1 # Cull back-facing triangles (standard default)
  Front = 2 # Cull front-facing triangles
end

# 3D surface alpha blending modes
enum BlendMode3D : UInt8
  Opaque   = 0 # No blending, direct Z-buffer depth write
  Alpha    = 1 # Standard alpha transparency (SRC_ALPHA, ONE_MINUS_SRC_ALPHA)
  Additive = 2 # Additive illumination blending (SRC_ALPHA, ONE)
end

# Hardware rasterization & GS pipeline flags for `Batch3D`, `TexBatch3D`, `BatchDescriptor3D`, and `TexBatchDescriptor3D`.
@[Flags]
enum BatchFlags : UInt32
  BackfaceCull  =  1_u32 # Cull back-facing triangles in screen space
  Wireframe     =  2_u32 # Render triangle edges as Gouraud lines (`Batch3D`)
  Bilinear      =  2_u32 # Enable hardware bilinear texture filtering (`TexBatch3D`)
  Gouraud       =  4_u32 # Enable GS `IIP=1` Gouraud vertex color interpolation
  AlphaBlend    =  8_u32 # Enable GS `ABE=1` source-alpha blending
  AlphaCutout   = 16_u32 # Enable GS `ATE=1, AREF=4` alpha cutout testing (`TexBatch3D`)
  AlphaTest     = 16_u32 # Alias for `AlphaCutout`
  ClampUV       = 32_u32 # Clamp STQ texture coordinates to `[0, 1]` (`CLAMP_1`, `TexBatch3D`)
  DepthReadOnly = 64_u32 # Read-only Z-buffer test (`ZMSK=1`, `TexBatch3D`)
end

# 4x4 Transformation Matrix Stack for ModelView & World transforms
struct Matrix4
  property m : StaticArray(Float32, 16)

  def initialize
    @m = StaticArray(Float32, 16).new(0.0_f32)
    @m[0] = 1.0_f32
    @m[5] = 1.0_f32
    @m[10] = 1.0_f32
    @m[15] = 1.0_f32
  end

  def initialize(@m : StaticArray(Float32, 16))
  end

  def self.identity : Matrix4
    Matrix4.new
  end

  def self.translation(x : Number, y : Number, z : Number) : Matrix4
    mat = Matrix4.new
    mat.m[12] = x.to_f32
    mat.m[13] = y.to_f32
    mat.m[14] = z.to_f32
    mat
  end

  def self.scaling(sx : Number, sy : Number, sz : Number) : Matrix4
    mat = Matrix4.new
    mat.m[0] = sx.to_f32
    mat.m[5] = sy.to_f32
    mat.m[10] = sz.to_f32
    mat
  end

  def self.rotation_y(angle_rad : Number) : Matrix4
    c = Math.cos(angle_rad.to_f32).to_f32
    s = Math.sin(angle_rad.to_f32).to_f32
    mat = Matrix4.new
    mat.m[0] = c
    mat.m[2] = -s
    mat.m[8] = s
    mat.m[10] = c
    mat
  end

  def self.rotation(axis : Vector3, angle_rad : Number) : Matrix4
    x = axis.x
    y = axis.y
    z = axis.z
    len = Math.sqrt(x*x + y*y + z*z).to_f32
    if len > 0.0_f32
      x /= len
      y /= len
      z /= len
    end

    c = Math.cos(angle_rad.to_f32).to_f32
    s = Math.sin(angle_rad.to_f32).to_f32
    t = 1.0_f32 - c

    mat = Matrix4.new
    mat.m[0] = x*x*t + c
    mat.m[1] = y*x*t + z*s
    mat.m[2] = x*z*t - y*s
    mat.m[3] = 0.0_f32

    mat.m[4] = x*y*t - z*s
    mat.m[5] = y*y*t + c
    mat.m[6] = y*z*t + x*s
    mat.m[7] = 0.0_f32

    mat.m[8] = x*z*t + y*s
    mat.m[9] = y*z*t - x*s
    mat.m[10] = z*z*t + c
    mat.m[11] = 0.0_f32

    mat.m[12] = 0.0_f32
    mat.m[13] = 0.0_f32
    mat.m[14] = 0.0_f32
    mat.m[15] = 1.0_f32
    mat
  end

  def transform(x : Float32, y : Float32, z : Float32) : Tuple(Float32, Float32, Float32)
    tx = @m[0]*x + @m[4]*y + @m[8]*z + @m[12]
    ty = @m[1]*x + @m[5]*y + @m[9]*z + @m[13]
    tz = @m[2]*x + @m[6]*y + @m[10]*z + @m[14]
    {tx, ty, tz}
  end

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

module Citrine
  # Material definition encapsulating diffuse texture, shading tint, ambient/specular coefficients,
  # culling flags, and blending properties on the PlayStation 2 Graphics Synthesizer.
  class Material
    property texture : Texture?
    property color : Color
    property ambient : Color
    property specular : Color
    property shininess : Float32
    property cull_mode : CullMode
    property blend_mode : BlendMode3D
    property wireframe : Bool
    property nearest_filter : Bool
    property clamp_uv : Int32
    property alpha_cutoff : Int32
    property unlit : Bool

    def initialize(
      @texture : Texture? = nil,
      @color : Color = Color::White,
      @ambient : Color = Color.new(32_u8, 32_u8, 32_u8, 255_u8),
      @specular : Color = Color::White,
      @shininess : Float32 = 0.0_f32,
      @cull_mode : CullMode = CullMode::Back,
      @blend_mode : BlendMode3D = BlendMode3D::Opaque,
      @wireframe : Bool = false,
      @nearest_filter : Bool = false,
      @clamp_uv : Int32 = 0,
      @alpha_cutoff : Int32 = 16,
      @unlit : Bool = false,
    )
    end

    def self.default : Material
      Material.new
    end

    def self.from_texture(tex : Texture, color : Color = Color::White) : Material
      Material.new(texture: tex, color: color)
    end

    def self.from_color(color : Color) : Material
      Material.new(color: color)
    end
  end

  # Represents 3D polygon geometry with interleaved 32-byte vertex attributes
  # (Position XYZ, Normal XYZ, UV) and 16-bit triangle indices for Emotion Engine DMA.
  class Mesh
    property name : String
    property vertices : Array(Float32)  # [x, y, z, ...]
    property normals : Array(Float32)   # [nx, ny, nz, ...]
    property texcoords : Array(Float32) # [u, v, ...]
    property colors : Array(UInt8)      # [r, g, b, a, ...]
    property indices : Array(UInt16)
    property bounds : BoundingBox
    property material_index : Int32

    def initialize(@name : String = "mesh", @material_index : Int32 = 0)
      @vertices = [] of Float32
      @normals = [] of Float32
      @texcoords = [] of Float32
      @colors = [] of UInt8
      @indices = [] of UInt16
      @bounds = BoundingBox.new
    end

    def vertex_count : Int32
      @vertices.size // 3
    end

    def triangle_count : Int32
      @indices.size // 3
    end

    def index_count : Int32
      @indices.size
    end

    def has_vertex_colors? : Bool
      !@colors.empty? && @colors.size >= vertex_count * 4
    end

    # Scales all vertex UV coordinates in place by `(u_scale, v_scale)` for seamless texture tiling.
    def scale_uvs!(u_scale : Float32, v_scale : Float32 = u_scale) : self
      n = @texcoords.size
      i = 0
      while i + 1 < n
        @texcoords[i] = @texcoords[i] * u_scale
        @texcoords[i + 1] = @texcoords[i + 1] * v_scale
        i += 2
      end
      self
    end

    # Translates all vertex positions in place by `(dx, dy, dz)` and updates `@bounds`.
    def translate!(dx : Float32, dy : Float32, dz : Float32) : self
      n = @vertices.size
      return self if n < 3
      min_x = 999999.0_f32
      min_y = 999999.0_f32
      min_z = 999999.0_f32
      max_x = -999999.0_f32
      max_y = -999999.0_f32
      max_z = -999999.0_f32
      i = 0
      while i + 2 < n
        vx = @vertices[i] + dx
        vy = @vertices[i + 1] + dy
        vz = @vertices[i + 2] + dz
        @vertices[i] = vx
        @vertices[i + 1] = vy
        @vertices[i + 2] = vz
        min_x = vx if vx < min_x
        min_y = vy if vy < min_y
        min_z = vz if vz < min_z
        max_x = vx if vx > max_x
        max_y = vy if vy > max_y
        max_z = vz if vz > max_z
        i += 3
      end
      @bounds = BoundingBox.new(
        Vector3.new(min_x, min_y, min_z),
        Vector3.new(max_x, max_y, max_z)
      )
      self
    end

    # Appends one outward-CCW textured quad face (4 vertices, 2 triangles) to `mesh`.
    def self.append_quad_face(
      mesh : Mesh,
      x0 : Float32, y0 : Float32, z0 : Float32,
      x1 : Float32, y1 : Float32, z1 : Float32,
      x2 : Float32, y2 : Float32, z2 : Float32,
      x3 : Float32, y3 : Float32, z3 : Float32,
      nx : Float32, ny : Float32, nz : Float32,
    ) : Nil
      base = mesh.vertex_count.to_u16

      mesh.vertices << x0 << y0 << z0
      mesh.normals << nx << ny << nz
      mesh.texcoords << 0.0_f32 << 1.0_f32
      mesh.bounds.update(x0, y0, z0)

      mesh.vertices << x1 << y1 << z1
      mesh.normals << nx << ny << nz
      mesh.texcoords << 1.0_f32 << 1.0_f32
      mesh.bounds.update(x1, y1, z1)

      mesh.vertices << x2 << y2 << z2
      mesh.normals << nx << ny << nz
      mesh.texcoords << 1.0_f32 << 0.0_f32
      mesh.bounds.update(x2, y2, z2)

      mesh.vertices << x3 << y3 << z3
      mesh.normals << nx << ny << nz
      mesh.texcoords << 0.0_f32 << 0.0_f32
      mesh.bounds.update(x3, y3, z3)

      mesh.indices << base << (base + 1_u16) << (base + 2_u16)
      mesh.indices << base << (base + 2_u16) << (base + 3_u16)
      nil
    end

    # Procedural Mesh Generator: Cube
    # Generates 24 vertices (4 per face) with outward CCW winding, distinct face normals, and UV coordinates (0..1).
    def self.gen_cube(width : Number, height : Number, length : Number) : Mesh
      mesh = Mesh.new("cube")
      w = width.to_f32 * 0.5_f32
      h = height.to_f32 * 0.5_f32
      l = length.to_f32 * 0.5_f32

      # Front (+Z)
      append_quad_face(mesh, -w, -h, l, w, -h, l, w, h, l, -w, h, l, 0.0_f32, 0.0_f32, 1.0_f32)
      # Back (-Z)
      append_quad_face(mesh, w, -h, -l, -w, -h, -l, -w, h, -l, w, h, -l, 0.0_f32, 0.0_f32, -1.0_f32)
      # Right (+X)
      append_quad_face(mesh, w, -h, l, w, -h, -l, w, h, -l, w, h, l, 1.0_f32, 0.0_f32, 0.0_f32)
      # Left (-X)
      append_quad_face(mesh, -w, -h, -l, -w, -h, l, -w, h, l, -w, h, -l, -1.0_f32, 0.0_f32, 0.0_f32)
      # Top (+Y)
      append_quad_face(mesh, -w, h, l, w, h, l, w, h, -l, -w, h, -l, 0.0_f32, 1.0_f32, 0.0_f32)
      # Bottom (-Y)
      append_quad_face(mesh, -w, -h, -l, w, -h, -l, w, -h, l, -w, -h, l, 0.0_f32, -1.0_f32, 0.0_f32)

      mesh
    end

    # Procedural Mesh Generator: Plane (XZ Ground, outward CCW facing +Y)
    def self.gen_plane(width : Number, length : Number, res_x : Int32 = 1, res_z : Int32 = 1) : Mesh
      mesh = Mesh.new("plane")
      w = width.to_f32
      l = length.to_f32
      rx = res_x < 1 ? 1 : res_x
      rz = res_z < 1 ? 1 : res_z

      (0..rz).each do |z|
        z_pos = (z.to_f32 / rz.to_f32 - 0.5_f32) * l
        v = z.to_f32 / rz.to_f32
        (0..rx).each do |x|
          x_pos = (x.to_f32 / rx.to_f32 - 0.5_f32) * w
          u = x.to_f32 / rx.to_f32
          mesh.vertices << x_pos << 0.0_f32 << z_pos
          mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
          mesh.texcoords << u << v
          mesh.bounds.update(x_pos, 0.0_f32, z_pos)
        end
      end

      (0...rz).each do |z|
        (0...rx).each do |x|
          row1 = (z * (rx + 1) + x).to_u16
          row2 = ((z + 1) * (rx + 1) + x).to_u16
          mesh.indices << row1 << row2 << (row1 + 1_u16)
          mesh.indices << (row1 + 1_u16) << row2 << (row2 + 1_u16)
        end
      end

      mesh
    end

    # Procedural Mesh Generator: UV Sphere (outward CCW)
    def self.gen_sphere(radius : Number, rings : Int32 = 16, slices : Int32 = 16) : Mesh
      mesh = Mesh.new("sphere")
      r = radius.to_f32
      rings_cnt = rings < 4 ? 4 : rings
      slices_cnt = slices < 4 ? 4 : slices

      (0..rings_cnt).each do |i|
        v = i.to_f32 / rings_cnt.to_f32
        phi = v * Math::PI.to_f32
        (0..slices_cnt).each do |j|
          u = j.to_f32 / slices_cnt.to_f32
          theta = u * Math::PI.to_f32 * 2.0_f32

          nx = Math.sin(phi) * Math.cos(theta)
          ny = Math.cos(phi)
          nz = Math.sin(phi) * Math.sin(theta)

          vx = nx * r
          vy = ny * r
          vz = nz * r

          mesh.vertices << vx << vy << vz
          mesh.normals << nx << ny << nz
          mesh.texcoords << u << v
          mesh.bounds.update(vx, vy, vz)
        end
      end

      (0...rings_cnt).each do |i|
        (0...slices_cnt).each do |j|
          first = (i * (slices_cnt + 1) + j).to_u16
          second = (first + slices_cnt + 1).to_u16
          mesh.indices << first << (first + 1_u16) << second
          mesh.indices << (first + 1_u16) << (second + 1_u16) << second
        end
      end

      mesh
    end

    # Procedural Mesh Generator: Cylinder (outward CCW walls + caps)
    def self.gen_cylinder(radius : Number, height : Number, slices : Int32 = 16) : Mesh
      mesh = Mesh.new("cylinder")
      r = radius.to_f32
      h = height.to_f32 * 0.5_f32
      sl = slices < 4 ? 4 : slices

      # Side vertices
      (0..sl).each do |i|
        u = i.to_f32 / sl.to_f32
        theta = u * Math::PI.to_f32 * 2.0_f32
        cos_t = Math.cos(theta)
        sin_t = Math.sin(theta)

        # Top vertex
        mesh.vertices << (r * cos_t) << h << (r * sin_t)
        mesh.normals << cos_t << 0.0_f32 << sin_t
        mesh.texcoords << u << 0.0_f32
        mesh.bounds.update(r * cos_t, h, r * sin_t)

        # Bottom vertex
        mesh.vertices << (r * cos_t) << -h << (r * sin_t)
        mesh.normals << cos_t << 0.0_f32 << sin_t
        mesh.texcoords << u << 1.0_f32
        mesh.bounds.update(r * cos_t, -h, r * sin_t)
      end

      # Side indices (outward CCW)
      sl.times do |i|
        idx = (i * 2).to_u16
        mesh.indices << idx << (idx + 2_u16) << (idx + 1_u16)
        mesh.indices << (idx + 2_u16) << (idx + 3_u16) << (idx + 1_u16)
      end

      # Top cap (+Y outward CCW)
      top_center = mesh.vertex_count.to_u16
      mesh.vertices << 0.0_f32 << h << 0.0_f32
      mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
      mesh.texcoords << 0.5_f32 << 0.5_f32

      sl.times do |i|
        idx = (i * 2).to_u16
        mesh.indices << top_center << (idx + 2_u16) << idx
      end

      # Bottom cap (-Y outward CCW)
      bot_center = mesh.vertex_count.to_u16
      mesh.vertices << 0.0_f32 << -h << 0.0_f32
      mesh.normals << 0.0_f32 << -1.0_f32 << 0.0_f32
      mesh.texcoords << 0.5_f32 << 0.5_f32

      sl.times do |i|
        idx = (i * 2 + 1).to_u16
        mesh.indices << bot_center << idx << (idx + 2_u16)
      end

      mesh
    end

    # Procedural Mesh Generator: Cone (outward CCW body + base cap)
    def self.gen_cone(radius : Number, height : Number, slices : Int32 = 16) : Mesh
      mesh = Mesh.new("cone")
      r = radius.to_f32
      h = height.to_f32
      sl = slices < 3 ? 3 : slices

      # Tip vertex
      tip_idx = 0_u16
      mesh.vertices << 0.0_f32 << h << 0.0_f32
      mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
      mesh.texcoords << 0.5_f32 << 0.0_f32
      mesh.bounds.update(0.0_f32, h, 0.0_f32)

      # Base circle vertices
      inv_nlen = 1.0_f32 / Math.sqrt(1.0_f32 + (r / h) * (r / h))
      ny_slope = (r / h) * inv_nlen
      (0..sl).each do |i|
        u = i.to_f32 / sl.to_f32
        theta = u * Math::PI.to_f32 * 2.0_f32
        cos_t = Math.cos(theta)
        sin_t = Math.sin(theta)

        vx = r * cos_t
        vz = r * sin_t
        mesh.vertices << vx << 0.0_f32 << vz
        mesh.normals << (cos_t * inv_nlen) << ny_slope << (sin_t * inv_nlen)
        mesh.texcoords << u << 1.0_f32
        mesh.bounds.update(vx, 0.0_f32, vz)
      end

      # Cone body triangles (outward CCW)
      sl.times do |i|
        b1 = (i + 1).to_u16
        b2 = (i + 2).to_u16
        mesh.indices << tip_idx << b2 << b1
      end

      # Bottom cap (-Y outward CCW)
      base_center = mesh.vertex_count.to_u16
      mesh.vertices << 0.0_f32 << 0.0_f32 << 0.0_f32
      mesh.normals << 0.0_f32 << -1.0_f32 << 0.0_f32
      mesh.texcoords << 0.5_f32 << 0.5_f32

      sl.times do |i|
        b1 = (i + 1).to_u16
        b2 = (i + 2).to_u16
        mesh.indices << base_center << b1 << b2
      end

      mesh
    end

    # Procedural Mesh Generator: Torus (outward CCW)
    def self.gen_torus(radius : Number, size : Number, rad_segments : Int32 = 16, sides : Int32 = 16) : Mesh
      mesh = Mesh.new("torus")
      r = radius.to_f32
      tube_r = size.to_f32
      segs = rad_segments < 4 ? 4 : rad_segments
      sd = sides < 4 ? 4 : sides

      (0..segs).each do |i|
        u = i.to_f32 / segs.to_f32
        u_ang = u * Math::PI.to_f32 * 2.0_f32
        cos_u = Math.cos(u_ang)
        sin_u = Math.sin(u_ang)

        (0..sd).each do |j|
          v = j.to_f32 / sd.to_f32
          v_ang = v * Math::PI.to_f32 * 2.0_f32
          cos_v = Math.cos(v_ang)
          sin_v = Math.sin(v_ang)

          vx = (r + tube_r * cos_v) * cos_u
          vy = tube_r * sin_v
          vz = (r + tube_r * cos_v) * sin_u

          nx = cos_v * cos_u
          ny = sin_v
          nz = cos_v * sin_u

          mesh.vertices << vx << vy << vz
          mesh.normals << nx << ny << nz
          mesh.texcoords << u << v
          mesh.bounds.update(vx, vy, vz)
        end
      end

      segs.times do |i|
        sd.times do |j|
          a = (i * (sd + 1) + j).to_u16
          b = ((i + 1) * (sd + 1) + j).to_u16
          c = ((i + 1) * (sd + 1) + (j + 1)).to_u16
          d = (i * (sd + 1) + (j + 1)).to_u16

          mesh.indices << a << d << b
          mesh.indices << b << d << c
        end
      end

      mesh
    end

    # Procedural Mesh Generator: Heightmap Terrain (outward CCW facing +Y with slope normals)
    def self.gen_heightmap(heights : Array(Float32), grid_w : Int32, grid_h : Int32, size : Vector3) : Mesh
      mesh = Mesh.new("heightmap")
      dx = size.x / (grid_w - 1).to_f32
      dz = size.z / (grid_h - 1).to_f32
      two_dx = dx * 2.0_f32
      two_dz = dz * 2.0_f32

      grid_h.times do |z|
        grid_w.times do |x|
          idx = z * grid_w + x
          h = (heights[idx]? || 0.0_f32) * size.y
          vx = x.to_f32 * dx - size.x * 0.5_f32
          vz = z.to_f32 * dz - size.z * 0.5_f32

          xl = x > 0 ? x - 1 : x
          xr = x + 1 < grid_w ? x + 1 : x
          zd = z > 0 ? z - 1 : z
          zu = z + 1 < grid_h ? z + 1 : z
          hl = (heights[z * grid_w + xl]? || 0.0_f32) * size.y
          hr = (heights[z * grid_w + xr]? || 0.0_f32) * size.y
          hd = (heights[zd * grid_w + x]? || 0.0_f32) * size.y
          hu = (heights[zu * grid_w + x]? || 0.0_f32) * size.y

          nx = (hl - hr) * two_dz
          ny = two_dx * two_dz
          nz = (hd - hu) * two_dx
          nlen = Math.sqrt(nx * nx + ny * ny + nz * nz)
          if nlen > 0.0001_f32
            inv_n = 1.0_f32 / nlen
            nx *= inv_n
            ny *= inv_n
            nz *= inv_n
          else
            nx = 0.0_f32
            ny = 1.0_f32
            nz = 0.0_f32
          end

          mesh.vertices << vx << h << vz
          mesh.normals << nx << ny << nz
          mesh.texcoords << (x.to_f32 / (grid_w - 1).to_f32) << (z.to_f32 / (grid_h - 1).to_f32)
          mesh.bounds.update(vx, h, vz)
        end
      end

      (grid_h - 1).times do |z|
        (grid_w - 1).times do |x|
          i0 = (z * grid_w + x).to_u16
          i1 = (z * grid_w + (x + 1)).to_u16
          i2 = ((z + 1) * grid_w + x).to_u16
          i3 = ((z + 1) * grid_w + (x + 1)).to_u16

          mesh.indices << i0 << i2 << i1
          mesh.indices << i1 << i2 << i3
        end
      end

      mesh
    end
  end

  # Composite 3D model containing multiple meshes, assigned materials, and transformation matrix.
  class Model
    property name : String
    property meshes : Array(Mesh)
    property materials : Array(Material)
    property mesh_materials : Array(Int32)
    property transform : Matrix4
    property bounds : BoundingBox
    property handle : UInt32

    def initialize(
      @name : String = "model",
      @meshes = [] of Mesh,
      @materials = [] of Material,
      @mesh_materials = [] of Int32,
      @handle : UInt32 = 0_u32,
    )
      @transform = Matrix4.identity
      @bounds = BoundingBox.new
      sync_mesh_materials!
      recalculate_bounds
    end

    # Synchronizes per-mesh `material_index` slots with `@mesh_materials` so multi-material procedural `Model`s bind each sub-mesh's `Material`.
    def sync_mesh_materials!
      mc = @meshes.size
      mmc = @mesh_materials.size
      i = 0
      while i < mc && i < mmc
        idx = @mesh_materials[i]
        @meshes[i].material_index = idx >= 0 ? idx : 0
        i += 1
      end
    end

    def recalculate_bounds
      @bounds = BoundingBox.new
      @meshes.each do |mesh|
        @bounds.update(mesh.bounds.min_x, mesh.bounds.min_y, mesh.bounds.min_z)
        @bounds.update(mesh.bounds.max_x, mesh.bounds.max_y, mesh.bounds.max_z)
      end
    end

    def self.load(path : String) : Model
      Citrine.load_model(path)
    end

    def draw(pos : Vector3, scale : Float32 = 1.0_f32, tint : Color = Color::White)
      Citrine.draw_model(self, pos, scale, tint)
    end

    def draw_ex(pos : Vector3, rotation_axis : Vector3, rotation_angle : Float32, scale : Vector3, tint : Color = Color::White)
      Citrine.draw_model_ex(self, pos, rotation_axis, rotation_angle, scale, tint)
    end

    def unload
      Citrine.unload_model(self)
    end
  end

  # High-level 3D perspective drawing DSL for PlayStation 2 Graphics Synthesizer
  module Draw3D
    # Executes a block in 3D perspective mode with given `camera`.
    # Automatically restores 2D orthographic projection on block exit.
    def self.mode(camera : Camera3D, &block : Citrine::Draw3D.class -> Nil)
      Citrine.begin_mode_3d(camera)
      begin
        yield self
      ensure
        Citrine.end_mode_3d
      end
    end

    # Executes a block in 3D mode with default camera.
    def self.mode(&block : Citrine::Draw3D.class -> Nil)
      Citrine.begin_mode_3d
      begin
        yield self
      ensure
        Citrine.end_mode_3d
      end
    end

    # Renders a 3D solid cube at position `pos` with dimensions `(w, h, l)` and `color`.
    def self.cube(pos : Vector3, w : Number, h : Number, l : Number, color : Color = Color::White)
      Citrine.draw_cube(pos.x, pos.y, pos.z, w, h, l, color)
    end

    # Renders a 3D solid cube at coordinates `(x, y, z)` with dimensions `(w, h, l)` and `color`.
    def self.cube(x : Number, y : Number, z : Number, w : Number, h : Number, l : Number, color : Color = Color::White)
      Citrine.draw_cube(x, y, z, w, h, l, color)
    end

    # Renders a 3D wireframe cube at position `pos` with dimensions `(w, h, l)` and `color`.
    def self.cube_wires(pos : Vector3, w : Number, h : Number, l : Number, color : Color = Color::White)
      Citrine.draw_cube_wires(pos.x, pos.y, pos.z, w, h, l, color)
    end

    # Renders a 3D wireframe cube at coordinates `(x, y, z)` with dimensions `(w, h, l)` and `color`.
    def self.cube_wires(x : Number, y : Number, z : Number, w : Number, h : Number, l : Number, color : Color = Color::White)
      Citrine.draw_cube_wires(x, y, z, w, h, l, color)
    end

    # Renders a 3D ground plane grid with `slices` lines spaced `spacing` units apart.
    def self.grid(slices : Int32 = 10, spacing : Number = 1.0)
      Citrine.draw_grid(slices, spacing)
    end

    # Renders a 3D mesh resource identified by `mesh_id` at `pos` with optional `tint`.
    def self.mesh(mesh_id : UInt32, pos : Vector3, tint : Color = Color::White)
      Citrine.draw_mesh(mesh_id, pos.x, pos.y, pos.z, tint)
    end

    # Renders a 3D mesh resource identified by `mesh_id` at `(x, y, z)` with optional `tint`.
    def self.mesh(mesh_id : UInt32, x : Number, y : Number, z : Number, tint : Color = Color::White)
      Citrine.draw_mesh(mesh_id, x, y, z, tint)
    end

    # Renders a `Model` instance at `pos` with uniform `scale` and optional `tint`.
    def self.model(m : Model, pos : Vector3, scale : Float32 = 1.0_f32, tint : Color = Color::White)
      Citrine.draw_model(m, pos, scale, tint)
    end

    # Renders a `Model` instance with full transform (rotation axis, angle, non-uniform scale, tint).
    def self.model_ex(m : Model, pos : Vector3, rotation_axis : Vector3, rotation_angle : Float32, scale : Vector3, tint : Color = Color::White)
      Citrine.draw_model_ex(m, pos, rotation_axis, rotation_angle, scale, tint)
    end

    # Renders a single 3D triangle defined by three vertices in world space.
    def self.triangle(v1 : Vector3, v2 : Vector3, v3 : Vector3, color : Color = Color::White)
      Citrine.draw_triangle_3d(v1, v2, v3, color)
    end

    # Renders a camera-facing textured billboard in 3D world space.
    def self.billboard(camera : Camera3D, texture : Texture, pos : Vector3, size : Float32, tint : Color = Color::White)
      Citrine.draw_billboard(camera, texture, pos, size, tint)
    end
  end

  # Scoped 3D rendering frame helper yielding `Citrine::Draw3D`.
  def self.draw_3d(camera : Camera3D? = nil, &block : Citrine::Draw3D.class -> Nil)
    if cam = camera
      Citrine.begin_mode_3d(cam)
    else
      Citrine.begin_mode_3d
    end
    begin
      yield Citrine::Draw3D
    ensure
      Citrine.end_mode_3d
    end
  end

  # =========================================================================
  # 3D Model & Mesh Engine Methods
  # =========================================================================

  @@shared_model_tex_paths = [] of String
  @@shared_model_tex_vals = [] of Texture
  @@shared_model_tex_refs = [] of Int32

  # Loads a 3D model (`CBM2` or `CBM1` `.cbm`) from optical disc, `.PAK`, HDD cache, or host filesystem,
  # automatically streaming multi-mesh geometry and uploading referenced `.cbt` material textures into GS VRAM.
  def self.load_model(path : String) : Model
    eff = path
    if !::File.exists?(eff)
      if eff.ends_with?(".glb") || eff.ends_with?(".obj") || eff.ends_with?(".fbx") || eff.ends_with?(".dae") || eff.ends_with?(".stl")
        eff = eff[0, eff.bytesize - 4] + ".cbm"
      elsif eff.ends_with?(".gltf")
        eff = eff[0, eff.bytesize - 5] + ".cbm"
      end
    end

    # Extract model basename & directory using pure byte scanning (100% native on PS2 EE)
    last_sep = -1
    si = 0
    slen = eff.bytesize
    while si < slen
      b = eff.byte_at(si)
      if b == 47 || b == 92
        last_sep = si
      end
      si += 1
    end
    model_name = last_sep >= 0 ? eff[last_sep + 1, slen - last_sep - 1] : eff
    model_dir = last_sep > 0 ? eff[0, last_sep] : ""

    return Model.new(name: model_name) unless ::File.exists?(eff)

    meshes = [] of Mesh
    materials = [] of Material
    mesh_mats = [] of Int32
    overall_bounds = BoundingBox.new

    ::File.open(eff) do |io|
      magic = io.read_string(4)
      if magic == "CBM2"
        _ver = io.read_u16
        mat_count = io.read_u16
        mesh_count = io.read_u16
        hdr_flags = io.read_u16
        overall_bounds = BoundingBox.new(
          Vector3.new(io.read_f32, io.read_f32, io.read_f32),
          Vector3.new(io.read_f32, io.read_f32, io.read_f32)
        )

        mat_tex_paths = Array(String).new(mat_count.to_i32)
        raw_str_buf = Bytes.new(33)
        mi = 0
        while mi < mat_count
          io.read_slice(raw_str_buf, 32)
          io.read_slice(raw_str_buf, 32)
          tlen = 0
          while tlen < 32 && raw_str_buf[tlen] != 0_u8
            tlen += 1
          end
          tex_rel = tlen > 0 ? String.new(raw_str_buf.to_unsafe, tlen) : ""
          mat_tex_paths << tex_rel

          r = io.read_u8
          g = io.read_u8
          b_ch = io.read_u8
          a = io.read_u8
          cull_raw = io.read_u8
          blend_raw = io.read_u8
          mat_flags = io.read_u8
          cutoff_raw = io.read_u8

          is_nearest = (mat_flags & 0x01_u8) != 0
          clamp_u = (mat_flags & 0x02_u8) != 0
          clamp_v = (mat_flags & 0x04_u8) != 0
          alpha_mask = (mat_flags & 0x08_u8) != 0
          is_unlit = (mat_flags & 0x10_u8) != 0
          clamp_code = (clamp_u && clamp_v) ? 1 : (clamp_u ? 2 : (clamp_v ? 3 : 0))
          eff_cutoff = cutoff_raw > 0_u8 ? cutoff_raw.to_i32 : (alpha_mask ? 128 : 16)

          cull_m = cull_raw == 0 ? CullMode::None : (cull_raw == 2 ? CullMode::Front : CullMode::Back)
          blend_m = blend_raw == 1 ? BlendMode3D::Alpha : (blend_raw == 2 ? BlendMode3D::Additive : BlendMode3D::Opaque)
          materials << Material.new(
            texture: nil,
            color: Color.new(r, g, b_ch, a),
            cull_mode: cull_m,
            blend_mode: blend_m,
            nearest_filter: is_nearest,
            clamp_uv: clamp_code,
            alpha_cutoff: eff_cutoff,
            unlit: is_unlit
          )
          mi += 1
        end
        GC.free(raw_str_buf.to_unsafe.as(Void*))

        msi = 0
        while msi < mesh_count
          mat_idx = io.read_u16
          mflags = io.read_u16
          v_cnt = io.read_i32
          i_cnt = io.read_i32
          m_bounds = BoundingBox.new(
            Vector3.new(io.read_f32, io.read_f32, io.read_f32),
            Vector3.new(io.read_f32, io.read_f32, io.read_f32)
          )

          m = Mesh.new("mesh_#{msi}", mat_idx)
          m.bounds = m_bounds

          if v_cnt > 0
            v_bytes = v_cnt * 32
            v_buf = Bytes.new(v_bytes)
            io.read_slice(v_buf, v_bytes)
            v_ptr = v_buf.to_unsafe.as(Pointer(Float32))
            m.vertices = Array(Float32).new(v_cnt * 3)
            m.normals = Array(Float32).new(v_cnt * 3)
            m.texcoords = Array(Float32).new(v_cnt * 2)
            vi = 0
            while vi < v_cnt
              vbase = vi << 3
              m.vertices << v_ptr[vbase] << v_ptr[vbase + 1] << v_ptr[vbase + 2]
              m.normals << v_ptr[vbase + 3] << v_ptr[vbase + 4] << v_ptr[vbase + 5]
              m.texcoords << v_ptr[vbase + 6] << v_ptr[vbase + 7]
              vi += 1
            end
            GC.free(v_buf.to_unsafe.as(Void*))
          end

          if i_cnt > 0
            i_bytes = i_cnt * 2
            i_buf = Bytes.new(i_bytes)
            io.read_slice(i_buf, i_bytes)
            i_ptr = i_buf.to_unsafe.as(Pointer(UInt16))
            m.indices = Array(UInt16).new(i_cnt)
            ii = 0
            while ii < i_cnt
              m.indices << i_ptr[ii]
              ii += 1
            end
            GC.free(i_buf.to_unsafe.as(Void*))
          end

          if (mflags & 1_u16) != 0 && v_cnt > 0
            c_bytes = v_cnt * 4
            c_buf = Bytes.new(c_bytes)
            io.read_slice(c_buf, c_bytes)
            m.colors = Array(UInt8).new(c_bytes)
            ci = 0
            while ci < c_bytes
              m.colors << c_buf[ci]
              ci += 1
            end
            GC.free(c_buf.to_unsafe.as(Void*))
          end

          meshes << m
          mesh_mats << mat_idx
          msi += 1
        end

        # Optional trailing full-path table ("CTEX") when header bit 0 is set
        if (hdr_flags & 1_u16) != 0
          ctex_hdr = io.read_string(4)
          if ctex_hdr == "CTEX"
            ti = 0
            while ti < mat_count
              plen = io.read_u16.to_i32
              if plen > 0
                mat_tex_paths[ti] = io.read_string(plen)
              end
              ti += 1
            end
          end
        end

        # Load & deduplicate referenced .cbt material textures across all materials in this Model
        loaded_paths = [] of String
        loaded_texs = [] of Texture
        mi = 0
        while mi < materials.size
          tex_rel = mat_tex_paths[mi]
          if tex_rel.bytesize > 0
            cand = model_dir != "" ? (model_dir + "/" + tex_rel) : tex_rel
            if !::File.exists?(cand)
              cand = tex_rel
            end
            if !::File.exists?(cand) && (cand.ends_with?(".png") || cand.ends_with?(".bmp") || cand.ends_with?(".jpg"))
              cand = cand[0, cand.bytesize - 4] + ".cbt"
            end

            existing_tex : Texture? = nil
            pi = 0
            while pi < loaded_paths.size
              if loaded_paths[pi] == cand
                existing_tex = loaded_texs[pi]
                break
              end
              pi += 1
            end

            if existing_tex
              materials[mi].texture = existing_tex
            else
              shared_idx = -1
              sci = 0
              while sci < @@shared_model_tex_paths.size
                if @@shared_model_tex_paths[sci] == cand && @@shared_model_tex_vals[sci].handle > 0
                  shared_idx = sci
                  break
                end
                sci += 1
              end

              if shared_idx >= 0
                stex = @@shared_model_tex_vals[shared_idx]
                @@shared_model_tex_refs[shared_idx] = @@shared_model_tex_refs[shared_idx] + 1
                loaded_paths << cand
                loaded_texs << stex
                materials[mi].texture = stex
              elsif ::File.exists?(cand)
                loaded_t = Texture.load(cand)
                if loaded_t.handle > 0
                  @@shared_model_tex_paths << cand
                  @@shared_model_tex_vals << loaded_t
                  @@shared_model_tex_refs << 1
                  loaded_paths << cand
                  loaded_texs << loaded_t
                  materials[mi].texture = loaded_t
                end
              end
            end
          end
          mi += 1
        end
      elsif magic == "CBM1"
        _ver = io.read_u16
        v_cnt = io.read_i32
        i_cnt = io.read_i32
        m_bounds = BoundingBox.new(
          Vector3.new(io.read_f32, io.read_f32, io.read_f32),
          Vector3.new(io.read_f32, io.read_f32, io.read_f32)
        )
        overall_bounds = m_bounds
        m = Mesh.new(model_name, 0)
        m.bounds = m_bounds

        if v_cnt > 0
          v_bytes = v_cnt * 32
          v_buf = Bytes.new(v_bytes)
          io.read_slice(v_buf, v_bytes)
          v_ptr = v_buf.to_unsafe.as(Pointer(Float32))
          m.vertices = Array(Float32).new(v_cnt * 3)
          m.normals = Array(Float32).new(v_cnt * 3)
          m.texcoords = Array(Float32).new(v_cnt * 2)
          vi = 0
          while vi < v_cnt
            vbase = vi << 3
            m.vertices << v_ptr[vbase] << v_ptr[vbase + 1] << v_ptr[vbase + 2]
            m.normals << v_ptr[vbase + 3] << v_ptr[vbase + 4] << v_ptr[vbase + 5]
            m.texcoords << v_ptr[vbase + 6] << v_ptr[vbase + 7]
            vi += 1
          end
          GC.free(v_buf.to_unsafe.as(Void*))
        end

        if i_cnt > 0
          i_bytes = i_cnt * 2
          i_buf = Bytes.new(i_bytes)
          io.read_slice(i_buf, i_bytes)
          i_ptr = i_buf.to_unsafe.as(Pointer(UInt16))
          m.indices = Array(UInt16).new(i_cnt)
          ii = 0
          while ii < i_cnt
            m.indices << i_ptr[ii]
            ii += 1
          end
          GC.free(i_buf.to_unsafe.as(Void*))
        end

        materials << Material.default
        meshes << m
        mesh_mats << 0
      end
    end

    mdl = Model.new(
      name: model_name,
      meshes: meshes,
      materials: materials,
      mesh_materials: mesh_mats,
      handle: meshes.size > 0 ? 1_u32 : 0_u32
    )
    mdl.bounds = overall_bounds if meshes.size > 0
    mdl
  end

  # Low-level handle loader dispatched to native VM
  def self.load_model_handle(path : String) : UInt32
    1_u32
  end

  # Frees GS VRAM textures and clears mesh geometry buffers associated with a model.
  def self.unload_model(model : Model) : Nil
    freed_handles = [] of UInt32
    mi = 0
    while mi < model.materials.size
      mat = model.materials[mi]
      if tex = mat.texture
        th = tex.handle
        if th > 0_u32
          already = false
          fi = 0
          while fi < freed_handles.size
            if freed_handles[fi] == th
              already = true
              break
            end
            fi += 1
          end
          if !already
            freed_handles << th
            shared_idx = -1
            sci = 0
            while sci < @@shared_model_tex_vals.size
              if @@shared_model_tex_vals[sci].handle == th
                shared_idx = sci
                break
              end
              sci += 1
            end
            if shared_idx >= 0
              rem_refs = @@shared_model_tex_refs[shared_idx] - 1
              if rem_refs <= 0
                tex.unload
                @@shared_model_tex_paths.delete_at(shared_idx)
                @@shared_model_tex_vals.delete_at(shared_idx)
                @@shared_model_tex_refs.delete_at(shared_idx)
              else
                @@shared_model_tex_refs[shared_idx] = rem_refs
              end
            else
              tex.unload
            end
          end
        end
        mat.texture = nil
      end
      mi += 1
    end
    model.meshes.clear
    model.materials.clear
    model.mesh_materials.clear
    model.handle = 0_u32
    nil
  end

  # Draws a 3D model at position `pos` with uniform `scale` and `tint`.
  def self.draw_model(model : Model, position : Vector3, scale : Float32 = 1.0_f32, tint : Color = Color::White)
    Citrine.draw_model_native(model.handle, position.x, position.y, position.z, scale, tint)
  end

  # Low-level VM native call for drawing models
  def self.draw_model_native(handle : UInt32, x : Float32, y : Float32, z : Float32, scale : Float32, tint : Color)
  end

  # Draws a 3D model with full transform parameters (position, rotation axis, angle, non-uniform scale, tint).
  def self.draw_model_ex(model : Model, position : Vector3, rotation_axis : Vector3, rotation_angle : Float32, scale : Vector3, tint : Color = Color::White)
    Citrine.draw_model_ex_native(
      model.handle,
      position.x, position.y, position.z,
      rotation_axis.x, rotation_axis.y, rotation_axis.z,
      rotation_angle,
      scale.x, scale.y, scale.z,
      tint
    )
  end

  # Low-level VM native call for DrawModelEx
  def self.draw_model_ex_native(
    handle : UInt32,
    x : Float32, y : Float32, z : Float32,
    rx : Float32, ry : Float32, rz : Float32,
    angle : Float32,
    sx : Float32, sy : Float32, sz : Float32,
    tint : Color,
  )
  end

  # Renders a single mesh with given material and matrix transform.
  def self.draw_mesh(mesh : Mesh, material : Material, transform : Matrix4)
    Citrine.draw_mesh_native(mesh, material, transform)
  end

  def self.draw_mesh_native(mesh : Mesh, material : Material, transform : Matrix4)
  end

  # Renders a single 3D triangle defined by three 3D vertices.
  def self.draw_triangle_3d(v1 : Vector3, v2 : Vector3, v3 : Vector3, color : Color = Color::White)
    Citrine.draw_triangle_3d_native(v1.x, v1.y, v1.z, v2.x, v2.y, v2.z, v3.x, v3.y, v3.z, color)
  end

  def self.draw_triangle_3d_native(x1 : Float32, y1 : Float32, z1 : Float32, x2 : Float32, y2 : Float32, z2 : Float32, x3 : Float32, y3 : Float32, z3 : Float32, color : Color)
  end

  # Renders a camera-facing textured billboard in 3D perspective space.
  def self.draw_billboard(camera : Camera3D, texture : Texture, position : Vector3, size : Float32, tint : Color = Color::White)
    Citrine.draw_billboard_native(texture.handle, camera.position.x, camera.position.y, camera.position.z, position.x, position.y, position.z, size, tint)
  end

  def self.draw_billboard_native(tex_id : UInt32, cx : Float32, cy : Float32, cz : Float32, px : Float32, py : Float32, pz : Float32, size : Float32, tint : Color)
  end

  # Returns the default system 3D material.
  def self.load_material_default : Material
    Material.default
  end

  # Macro placeholder for compile-time disc model baking
  def self.bake_model(path : String, target : String? = nil, texture_size : Int32 = 128, clut : Int32 = 8) : String
    target || File.basename(path).sub(/\.(glb|gltf|obj)$/i, ".cbm")
  end

  # Macro placeholder for compile-time disc mesh baking
  def self.bake_mesh(path : String, target : String? = nil) : String
    target || File.basename(path).sub(/\.(glb|gltf|obj)$/i, ".cbm")
  end

  {% unless @type.has_constant?("BatchFlags") %}
    alias BatchFlags = ::BatchFlags
  {% end %}

  # Typed 8-word (32-byte) 16B-aligned SoA hardware batch descriptor for `Citrine.draw_batch_3d`.
  native_descriptor! BatchDescriptor3D, words: 8 do
    i32 :vertex_count, slot: 0
    i32 :triangle_count, slot: 1
    ptr :vx, Float32, slot: 2
    ptr :vy, Float32, slot: 3
    ptr :vz, Float32, slot: 4
    ptr :vcol, UInt32, slot: 5
    ptr :vidx, Int32, slot: 6
    flags :flags, BatchFlags, slot: 7

    def bind(
      vx_ptr : Pointer(Float32),
      vy_ptr : Pointer(Float32),
      vz_ptr : Pointer(Float32),
      vcol_ptr : Pointer(UInt32),
      vidx_ptr : Pointer(Int32),
      batch_flags : BatchFlags = BatchFlags::Gouraud | BatchFlags::BackfaceCull,
    ) : self
      self.vx = vx_ptr
      self.vy = vy_ptr
      self.vz = vz_ptr
      self.vcol = vcol_ptr
      self.vidx = vidx_ptr
      self.flags = batch_flags
      self
    end

    def set_counts(verts : Int32, tris : Int32) : self
      self.vertex_count = verts
      self.triangle_count = tris
      self
    end

    def draw : Int32
      return 0 if self.triangle_count <= 0
      Citrine.draw_batch_3d(@raw)
    end
  end

  # Typed 10-word (40-byte) 16B-aligned STQ textured SoA hardware batch descriptor for `Citrine.draw_tex_batch_3d`.
  native_descriptor! TexBatchDescriptor3D, words: 10 do
    i32 :vertex_count, slot: 0
    i32 :triangle_count, slot: 1
    ptr :vx, Float32, slot: 2
    ptr :vy, Float32, slot: 3
    ptr :vz, Float32, slot: 4
    ptr :vu, Float32, slot: 5
    ptr :vv, Float32, slot: 6
    ptr :vcol, UInt32, slot: 7
    ptr :vidx, Int32, slot: 8
    flags :flags, BatchFlags, slot: 9

    def bind(
      vx_ptr : Pointer(Float32),
      vy_ptr : Pointer(Float32),
      vz_ptr : Pointer(Float32),
      vu_ptr : Pointer(Float32),
      vv_ptr : Pointer(Float32),
      vcol_ptr : Pointer(UInt32),
      vidx_ptr : Pointer(Int32),
      batch_flags : BatchFlags = BatchFlags::Gouraud | BatchFlags::BackfaceCull,
    ) : self
      self.vx = vx_ptr
      self.vy = vy_ptr
      self.vz = vz_ptr
      self.vu = vu_ptr
      self.vv = vv_ptr
      self.vcol = vcol_ptr
      self.vidx = vidx_ptr
      self.flags = batch_flags
      self
    end

    def set_counts(verts : Int32, tris : Int32) : self
      self.vertex_count = verts
      self.triangle_count = tris
      self
    end

    def draw(tex : Texture | UInt32 | Int32) : Int32
      return 0 if self.triangle_count <= 0
      Citrine.draw_tex_batch_3d(tex, @raw)
    end
  end

  # Pre-allocated Gouraud-shaded Z-buffered 3D SoA triangle mesh pool (`0 B/frame` steady-state heap churn).
  class Batch3D
    getter max_vertices : Int32
    getter max_triangles : Int32
    getter vx : Pointer(Float32)
    getter vy : Pointer(Float32)
    getter vz : Pointer(Float32)
    getter vcol : Pointer(UInt32)
    getter vidx : Pointer(Int32)
    getter descriptor : BatchDescriptor3D
    @owns_positions : Bool
    @owns_attribs : Bool
    @freed : Bool

    def initialize(
      @max_vertices : Int32,
      @max_triangles : Int32,
      flags : BatchFlags = BatchFlags::Gouraud | BatchFlags::BackfaceCull,
      default_color : UInt32 = 0x80FFFFFF_u32,
    )
      @vx = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vy = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vz = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vcol = Pointer(UInt32).malloc(@max_vertices, default_color)
      @vidx = Pointer(Int32).malloc(@max_triangles * 3, 0)
      @descriptor = BatchDescriptor3D.new
      @descriptor.bind(@vx, @vy, @vz, @vcol, @vidx, flags)
      @owns_positions = true
      @owns_attribs = true
      @freed = false
    end

    def vertex_count : Int32
      @descriptor.vertex_count
    end

    def vertex_count=(n : Int32) : Int32
      @descriptor.vertex_count = n
    end

    def triangle_count : Int32
      @descriptor.triangle_count
    end

    def triangle_count=(n : Int32) : Int32
      @descriptor.triangle_count = n
    end

    def set_counts(verts : Int32, tris : Int32) : self
      @descriptor.set_counts(verts, tris)
      self
    end

    def flags : BatchFlags
      @descriptor.flags
    end

    def flags=(f : BatchFlags) : UInt32
      @descriptor.flags = f
    end

    def flags=(f : UInt32 | Int32) : UInt32
      @descriptor.flags = f
    end

    def to_unsafe : Pointer(UInt32)
      @descriptor.to_unsafe
    end

    def draw : Int32
      @descriptor.draw
    end

    def free : Nil
      return if @freed
      @freed = true
      if @owns_positions
        @vx.free
        @vy.free
        @vz.free
      end
      if @owns_attribs
        @vcol.free
        @vidx.free
      end
      @descriptor.free
      nil
    end
  end

  # Pre-allocated perspective-correct STQ textured Z-buffered 3D SoA triangle mesh pool (`0 B/frame` steady-state heap churn).
  class TexBatch3D
    getter max_vertices : Int32
    getter max_triangles : Int32
    getter vx : Pointer(Float32)
    getter vy : Pointer(Float32)
    getter vz : Pointer(Float32)
    getter vu : Pointer(Float32)
    getter vv : Pointer(Float32)
    getter vcol : Pointer(UInt32)
    getter vidx : Pointer(Int32)
    getter descriptor : TexBatchDescriptor3D
    @freed : Bool

    def initialize(
      @max_vertices : Int32,
      @max_triangles : Int32,
      flags : BatchFlags = BatchFlags::Gouraud | BatchFlags::BackfaceCull,
      default_color : UInt32 = 0x80808080_u32,
    )
      @vx = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vy = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vz = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vu = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vv = Pointer(Float32).malloc(@max_vertices, 0.0_f32)
      @vcol = Pointer(UInt32).malloc(@max_vertices, default_color)
      @vidx = Pointer(Int32).malloc(@max_triangles * 3, 0)
      @descriptor = TexBatchDescriptor3D.new
      @descriptor.bind(@vx, @vy, @vz, @vu, @vv, @vcol, @vidx, flags)
      @freed = false
    end

    def vertex_count : Int32
      @descriptor.vertex_count
    end

    def vertex_count=(n : Int32) : Int32
      @descriptor.vertex_count = n
    end

    def triangle_count : Int32
      @descriptor.triangle_count
    end

    def triangle_count=(n : Int32) : Int32
      @descriptor.triangle_count = n
    end

    def set_counts(verts : Int32, tris : Int32) : self
      @descriptor.set_counts(verts, tris)
      self
    end

    def flags : BatchFlags
      @descriptor.flags
    end

    def flags=(f : BatchFlags) : UInt32
      @descriptor.flags = f
    end

    def flags=(f : UInt32 | Int32) : UInt32
      @descriptor.flags = f
    end

    def to_unsafe : Pointer(UInt32)
      @descriptor.to_unsafe
    end

    def draw(tex : Texture | UInt32 | Int32) : Int32
      @descriptor.draw(tex)
    end

    def free : Nil
      return if @freed
      @freed = true
      @vx.free
      @vy.free
      @vz.free
      @vu.free
      @vv.free
      @vcol.free
      @vidx.free
      @descriptor.free
      nil
    end
  end
end

# Top-level shortcut alias to `Citrine::Draw3D`.
Draw3D = Citrine::Draw3D
# Top-level shortcut alias to `Citrine::Material`.
Material = Citrine::Material
# Top-level shortcut alias to `Citrine::Mesh`.
Mesh = Citrine::Mesh
# Top-level shortcut alias to `Citrine::Model`.
Model = Citrine::Model
# Top-level shortcut alias to `Citrine::BatchDescriptor3D`.
BatchDescriptor3D = Citrine::BatchDescriptor3D
# Top-level shortcut alias to `Citrine::TexBatchDescriptor3D`.
TexBatchDescriptor3D = Citrine::TexBatchDescriptor3D
# Top-level shortcut alias to `Citrine::Batch3D`.
Batch3D = Citrine::Batch3D
# Top-level shortcut alias to `Citrine::TexBatch3D`.
TexBatch3D = Citrine::TexBatch3D

# Bakes a 3D model (`.glb`, `.gltf`, `.obj`, `.fbx`, `.dae`, `.stl`) and its embedded/companion textures into a `CBM2` binary mesh on disc at compile time.
def bake_model(path : String, target : String? = nil, texture_size : Int32 = 128, clut : Int32 = 8) : String
  Citrine.bake_model(path, target, texture_size, clut)
end

# Bakes raw 3D geometry into a PS2 `CBM2` mesh resource on disc at compile time.
def bake_mesh(path : String, target : String? = nil) : String
  Citrine.bake_mesh(path, target)
end

# Loads a compiled `CBM2` 3D `Model` from optical disc / `.PAK` VFS into Tier-2 RDRAM and uploads its textures to GS VRAM.
def load_model(path : String) : Model
  Citrine.load_model(path)
end

# Releases a loaded 3D `Model`'s RDRAM geometry buffers and associated GS VRAM texture slots.
def unload_model(model : Model)
  Citrine.unload_model(model)
end

# Renders a 3D `Model` at world `position` with uniform `scale` and vertex `tint` inside a `begin_mode_3d` pass.
def draw_model(model : Model, position : Vector3, scale : Float32 = 1.0_f32, tint : Color = Color::White)
  Citrine.draw_model(model, position, scale, tint)
end

# Renders a 3D `Model` with explicit `rotation_axis`, `rotation_angle` (radians), non-uniform `scale`, and `tint`.
def draw_model_ex(model : Model, position : Vector3, rotation_axis : Vector3, rotation_angle : Float32, scale : Vector3, tint : Color = Color::White)
  Citrine.draw_model_ex(model, position, rotation_axis, rotation_angle, scale, tint)
end

# Submits a single shaded 3D triangle `(v1, v2, v3)` in world space to the active 3D camera pipeline.
def draw_triangle_3d(v1 : Vector3, v2 : Vector3, v3 : Vector3, color : Color = Color::White)
  Citrine.draw_triangle_3d(v1, v2, v3, color)
end

# Renders a camera-facing 3D billboard quad textured with `texture` at world `position` and world `size`.
def draw_billboard(camera : Camera3D, texture : Texture, position : Vector3, size : Float32, tint : Color = Color::White)
  Citrine.draw_billboard(camera, texture, position, size, tint)
end
