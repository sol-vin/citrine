require "json"
require "base64"
require "uri"

module Citrine
  module Importers
    struct BoundingBox
      property min_x : Float32
      property min_y : Float32
      property min_z : Float32
      property max_x : Float32
      property max_y : Float32
      property max_z : Float32

      def initialize(
        @min_x = Float32::MAX, @min_y = Float32::MAX, @min_z = Float32::MAX,
        @max_x = -Float32::MAX, @max_y = -Float32::MAX, @max_z = -Float32::MAX,
      )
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

      def update(b : BoundingBox)
        update(b.min_x, b.min_y, b.min_z)
        update(b.max_x, b.max_y, b.max_z)
      end
    end

    struct MeshVertex
      STRIDE = 32 # 16-byte aligned for Emotion Engine DMA
    end

    # Material definition for imported 3D models
    class Material
      MAT_FLAG_NEAREST    = 0x01_u8
      MAT_FLAG_CLAMP_U    = 0x02_u8
      MAT_FLAG_CLAMP_V    = 0x04_u8
      MAT_FLAG_ALPHA_MASK = 0x08_u8
      MAT_FLAG_UNLIT      = 0x10_u8
      MAT_FLAG_LONG_TEX   = 0x20_u8

      property name : String
      property texture_path : String
      property diffuse_color : StaticArray(UInt8, 4)
      property cull_mode : UInt8  # 0: None, 1: Back, 2: Front
      property blend_mode : UInt8 # 0: Opaque, 1: Alpha, 2: Additive
      property embedded_image_bytes : Bytes?
      property embedded_image_mime : String?
      property nearest_filter : Bool
      property clamp_u : Bool
      property clamp_v : Bool
      property mirror_u : Bool
      property mirror_v : Bool
      property alpha_mask : Bool
      property alpha_cutoff : UInt8
      property unlit : Bool
      property emissive_color : StaticArray(UInt8, 3)
      property uv_set : Int32
      property uv_offset : Tuple(Float32, Float32)
      property uv_scale : Tuple(Float32, Float32)
      property uv_rotation : Float32

      def initialize(
        @name : String = "material",
        @texture_path : String = "",
        @diffuse_color : StaticArray(UInt8, 4) = StaticArray[255_u8, 255_u8, 255_u8, 255_u8],
        @cull_mode : UInt8 = 1_u8,
        @blend_mode : UInt8 = 0_u8,
        @embedded_image_bytes : Bytes? = nil,
        @embedded_image_mime : String? = nil,
        @nearest_filter : Bool = false,
        @clamp_u : Bool = false,
        @clamp_v : Bool = false,
        @mirror_u : Bool = false,
        @mirror_v : Bool = false,
        @alpha_mask : Bool = false,
        @alpha_cutoff : UInt8 = 16_u8,
        @unlit : Bool = false,
        @emissive_color : StaticArray(UInt8, 3) = StaticArray[0_u8, 0_u8, 0_u8],
        @uv_set : Int32 = 0,
        @uv_offset : Tuple(Float32, Float32) = {0.0_f32, 0.0_f32},
        @uv_scale : Tuple(Float32, Float32) = {1.0_f32, 1.0_f32},
        @uv_rotation : Float32 = 0.0_f32,
      )
      end

      def pack_cbm2_flags(long_tex : Bool = false) : UInt8
        fl = 0_u8
        fl |= MAT_FLAG_NEAREST if @nearest_filter
        fl |= MAT_FLAG_CLAMP_U if @clamp_u
        fl |= MAT_FLAG_CLAMP_V if @clamp_v
        fl |= MAT_FLAG_ALPHA_MASK if @alpha_mask
        fl |= MAT_FLAG_UNLIT if @unlit
        fl |= MAT_FLAG_LONG_TEX if long_tex
        fl
      end

      def unpack_cbm2_flags!(fl : UInt8, cutoff : UInt8) : Nil
        @nearest_filter = (fl & MAT_FLAG_NEAREST) != 0
        @clamp_u = (fl & MAT_FLAG_CLAMP_U) != 0
        @clamp_v = (fl & MAT_FLAG_CLAMP_V) != 0
        @alpha_mask = (fl & MAT_FLAG_ALPHA_MASK) != 0
        @unlit = (fl & MAT_FLAG_UNLIT) != 0
        @alpha_cutoff = cutoff > 0_u8 ? cutoff : (@alpha_mask ? 128_u8 : 16_u8)
      end
    end

    # Mesh geometry containing vertex streams and index buffer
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

      def to_cbm : Bytes
        MeshImporter.export_cbm(self)
      end

      def to_cbm2(material : Material? = nil) : Bytes
        MeshImporter.export_cbm2(self, material)
      end
    end

    # Composite 3D model containing multiple meshes and materials
    class Model
      property name : String
      property meshes : Array(Mesh)
      property materials : Array(Material)
      property bounds : BoundingBox

      def initialize(@name : String = "model")
        @meshes = [] of Mesh
        @materials = [] of Material
        @bounds = BoundingBox.new
      end

      def recalculate_bounds
        @bounds = BoundingBox.new
        @meshes.each do |mesh|
          @bounds.update(mesh.bounds)
        end
      end

      def to_cbm : Bytes
        MeshImporter.export_cbm2(self)
      end
    end

    class MeshImporter
      HDR_FLAG_LONG_TEX_TABLE = 0x0001_u16
      MESH_FLAG_HAS_COLORS    = 0x0001_u16

      def self.mat4_identity : StaticArray(Float32, 16)
        StaticArray[
          1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32,
          0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32,
          0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32,
          0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
        ]
      end

      def self.mat4_mul(a : StaticArray(Float32, 16), b : StaticArray(Float32, 16)) : StaticArray(Float32, 16)
        res = StaticArray(Float32, 16).new(0.0_f32)
        4.times do |col|
          4.times do |row|
            res[col * 4 + row] =
              a[0 * 4 + row] * b[col * 4 + 0] +
                a[1 * 4 + row] * b[col * 4 + 1] +
                a[2 * 4 + row] * b[col * 4 + 2] +
                a[3 * 4 + row] * b[col * 4 + 3]
          end
        end
        res
      end

      def self.compute_flat_normals!(mesh : Mesh) : Mesh
        vc = mesh.vertex_count
        mesh.normals = Array(Float32).new(vc * 3, 0.0_f32)
        tri_cnt = mesh.indices.size // 3
        tri_cnt.times do |ti|
          i0 = mesh.indices[ti * 3].to_i
          i1 = mesh.indices[ti * 3 + 1].to_i
          i2 = mesh.indices[ti * 3 + 2].to_i
          next if i0 >= vc || i1 >= vc || i2 >= vc

          x0, y0, z0 = mesh.vertices[i0 * 3], mesh.vertices[i0 * 3 + 1], mesh.vertices[i0 * 3 + 2]
          x1, y1, z1 = mesh.vertices[i1 * 3], mesh.vertices[i1 * 3 + 1], mesh.vertices[i1 * 3 + 2]
          x2, y2, z2 = mesh.vertices[i2 * 3], mesh.vertices[i2 * 3 + 1], mesh.vertices[i2 * 3 + 2]

          e1x, e1y, e1z = x1 - x0, y1 - y0, z1 - z0
          e2x, e2y, e2z = x2 - x0, y2 - y0, z2 - z0
          nx = e1y * e2z - e1z * e2y
          ny = e1z * e2x - e1x * e2z
          nz = e1x * e2y - e1y * e2x

          StaticArray[i0, i1, i2].each do |vi|
            mesh.normals[vi * 3] += nx
            mesh.normals[vi * 3 + 1] += ny
            mesh.normals[vi * 3 + 2] += nz
          end
        end

        vc.times do |vi|
          nx = mesh.normals[vi * 3]
          ny = mesh.normals[vi * 3 + 1]
          nz = mesh.normals[vi * 3 + 2]
          len = ::Math.sqrt((nx * nx + ny * ny + nz * nz).to_f64).to_f32
          if len > 1.0e-6_f32
            mesh.normals[vi * 3] = nx / len
            mesh.normals[vi * 3 + 1] = ny / len
            mesh.normals[vi * 3 + 2] = nz / len
          else
            mesh.normals[vi * 3] = 0.0_f32
            mesh.normals[vi * 3 + 1] = 1.0_f32
            mesh.normals[vi * 3 + 2] = 0.0_f32
          end
        end
        mesh
      end

      private def self.resolve_obj_index(raw_tok : String, elem_count : Int32) : Int32
        val = raw_tok.to_i? || 0
        return -1 if val == 0
        val > 0 ? (val - 1) : (elem_count + val)
      end

      # Parses Wavefront .obj files (`flip_v: true` converts bottom-left Wavefront `vt.y` to top-left `1.0 - vt.y`).
      def self.import_obj(content : String, name : String = "obj_mesh", flip_v : Bool = false) : Mesh
        mesh = Mesh.new(name)
        raw_positions = [] of Float32
        raw_normals = [] of Float32
        raw_uvs = [] of Float32

        content.each_line do |line|
          line = line.strip
          next if line.empty? || line.starts_with?("#")

          parts = line.split(/\s+/)
          case parts[0]
          when "v"
            if parts.size >= 4
              x = parts[1].to_f32? || 0.0_f32
              y = parts[2].to_f32? || 0.0_f32
              z = parts[3].to_f32? || 0.0_f32
              raw_positions << x << y << z
            end
          when "vn"
            if parts.size >= 4
              raw_normals << (parts[1].to_f32? || 0.0_f32) << (parts[2].to_f32? || 1.0_f32) << (parts[3].to_f32? || 0.0_f32)
            end
          when "vt"
            if parts.size >= 3
              raw_uvs << (parts[1].to_f32? || 0.0_f32) << (parts[2].to_f32? || 0.0_f32)
            end
          when "f"
            face_verts = parts[1..]
            next if face_verts.size < 3
            pos_cnt = raw_positions.size // 3
            uv_cnt = raw_uvs.size // 2
            nrm_cnt = raw_normals.size // 3

            (1...(face_verts.size - 1)).each do |i|
              break if mesh.vertex_count + 3 > 65500
              tri_slots = StaticArray[0, i, i + 1]
              tri_pos = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
              tri_nrm = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
              tri_uv = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
              has_all_vn = true

              3.times do |k|
                indices = face_verts[tri_slots[k]].split("/")
                p_idx = resolve_obj_index(indices[0], pos_cnt)
                px = p_idx >= 0 ? (raw_positions[p_idx * 3]? || 0.0_f32) : 0.0_f32
                py = p_idx >= 0 ? (raw_positions[p_idx * 3 + 1]? || 0.0_f32) : 0.0_f32
                pz = p_idx >= 0 ? (raw_positions[p_idx * 3 + 2]? || 0.0_f32) : 0.0_f32
                tri_pos[k * 3] = px
                tri_pos[k * 3 + 1] = py
                tri_pos[k * 3 + 2] = pz

                if indices.size > 1 && !indices[1].empty?
                  u_idx = resolve_obj_index(indices[1], uv_cnt)
                  ru = u_idx >= 0 ? (raw_uvs[u_idx * 2]? || 0.0_f32) : 0.0_f32
                  rv = u_idx >= 0 ? (raw_uvs[u_idx * 2 + 1]? || 0.0_f32) : 0.0_f32
                  tri_uv[k * 2] = ru
                  tri_uv[k * 2 + 1] = flip_v ? (1.0_f32 - rv) : rv
                end

                if indices.size > 2 && !indices[2].empty?
                  n_idx = resolve_obj_index(indices[2], nrm_cnt)
                  if n_idx >= 0 && n_idx < nrm_cnt
                    tri_nrm[k * 3] = raw_normals[n_idx * 3]
                    tri_nrm[k * 3 + 1] = raw_normals[n_idx * 3 + 1]
                    tri_nrm[k * 3 + 2] = raw_normals[n_idx * 3 + 2]
                  else
                    has_all_vn = false
                  end
                else
                  has_all_vn = false
                end
              end

              unless has_all_vn
                e1x = tri_pos[3] - tri_pos[0]
                e1y = tri_pos[4] - tri_pos[1]
                e1z = tri_pos[5] - tri_pos[2]
                e2x = tri_pos[6] - tri_pos[0]
                e2y = tri_pos[7] - tri_pos[1]
                e2z = tri_pos[8] - tri_pos[2]
                fnx = e1y * e2z - e1z * e2y
                fny = e1z * e2x - e1x * e2z
                fnz = e1x * e2y - e1y * e2x
                fl = ::Math.sqrt((fnx * fnx + fny * fny + fnz * fnz).to_f64).to_f32
                if fl > 1.0e-6_f32
                  fnx /= fl
                  fny /= fl
                  fnz /= fl
                else
                  fnx, fny, fnz = 0.0_f32, 1.0_f32, 0.0_f32
                end
                3.times do |k|
                  tri_nrm[k * 3] = fnx
                  tri_nrm[k * 3 + 1] = fny
                  tri_nrm[k * 3 + 2] = fnz
                end
              end

              3.times do |k|
                px, py, pz = tri_pos[k * 3], tri_pos[k * 3 + 1], tri_pos[k * 3 + 2]
                mesh.vertices << px << py << pz
                mesh.bounds.update(px, py, pz)
                mesh.texcoords << tri_uv[k * 2] << tri_uv[k * 2 + 1]
                mesh.normals << tri_nrm[k * 3] << tri_nrm[k * 3 + 1] << tri_nrm[k * 3 + 2]
                mesh.indices << mesh.indices.size.to_u16
              end
            end
          end
        end

        mesh
      end

      # Parses a Wavefront `.mtl` material library into `name -> Material`.
      def self.parse_mtl(mtl_content : String) : Hash(String, Material)
        mats = Hash(String, Material).new
        cur : Material? = nil

        mtl_content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?("#")
          parts = line.split(/\s+/)
          cmd = parts[0].downcase

          case cmd
          when "newmtl"
            mname = line[6..].strip
            mname = "material_#{mats.size}" if mname.empty?
            m = Material.new(mname)
            mats[mname] = m
            cur = m
          when "kd"
            if (m = cur) && parts.size >= 4
              r = ((parts[1].to_f32? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
              g = ((parts[2].to_f32? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
              b = ((parts[3].to_f32? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
              m.diffuse_color = StaticArray[r, g, b, m.diffuse_color[3]]
            end
          when "ke"
            if (m = cur) && parts.size >= 4
              er = ((parts[1].to_f32? || 0.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
              eg = ((parts[2].to_f32? || 0.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
              eb = ((parts[3].to_f32? || 0.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
              m.emissive_color = StaticArray[er, eg, eb]
            end
          when "d"
            if (m = cur) && parts.size >= 2
              d_val = (parts.last.to_f32? || 1.0_f32).clamp(0.0_f32, 1.0_f32)
              a = (d_val * 255.0_f32).round.to_u8
              m.diffuse_color = StaticArray[m.diffuse_color[0], m.diffuse_color[1], m.diffuse_color[2], a]
              m.blend_mode = 1_u8 if a < 250_u8
            end
          when "tr"
            if (m = cur) && parts.size >= 2
              tr_val = (parts.last.to_f32? || 0.0_f32).clamp(0.0_f32, 1.0_f32)
              if tr_val > 0.02_f32
                a = ((1.0_f32 - tr_val) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
                m.diffuse_color = StaticArray[m.diffuse_color[0], m.diffuse_color[1], m.diffuse_color[2], a]
                m.blend_mode = 1_u8 if a < 250_u8
              end
            end
          when "illum"
            if (m = cur) && parts.size >= 2
              # illum 0 is constant unlit color/texture in Wavefront MTL
              m.unlit = true if parts[1] == "0"
            end
          when "map_kd", "map_ka"
            if m = cur
              next if cmd == "map_ka" && !m.texture_path.empty?
              parse_mtl_map_options!(m, parts[1..], line)
            end
          when "map_d"
            if m = cur
              m.alpha_mask = true
              m.alpha_cutoff = 128_u8
            end
          end
        end

        mats
      end

      private def self.parse_mtl_map_options!(mat : Material, tokens : Array(String), full_line : String) : Nil
        i = 0
        tex_tokens = [] of String
        while i < tokens.size
          tok = tokens[i]
          case tok
          when "-s"
            sx = tokens[i + 1]?.try(&.to_f32?) || 1.0_f32
            sy = tokens[i + 2]?.try(&.to_f32?) || 1.0_f32
            mat.uv_scale = {sx, sy}
            # Skip optional 3rd W float if numeric and more tokens remain for filename
            step = (tokens[i + 3]?.try(&.to_f32?) && i + 4 < tokens.size) ? 4 : 3
            i += step
          when "-o"
            ox = tokens[i + 1]?.try(&.to_f32?) || 0.0_f32
            oy = tokens[i + 2]?.try(&.to_f32?) || 0.0_f32
            mat.uv_offset = {ox, oy}
            step = (tokens[i + 3]?.try(&.to_f32?) && i + 4 < tokens.size) ? 4 : 3
            i += step
          when "-clamp"
            on = tokens[i + 1]?.try(&.downcase) == "on"
            mat.clamp_u = on
            mat.clamp_v = on
            i += 2
          when "-bm", "-boost", "-texres", "-imfchan", "-blendu", "-blendv", "-cc"
            i += 2
          when "-mm"
            i += 3
          else
            tex_tokens = tokens[i..]
            break
          end
        end

        tex_path = tex_tokens.join(" ").strip.gsub('\\', '/')
        tex_path = tex_path[1...-1] if tex_path.size >= 2 && tex_path.starts_with?('"') && tex_path.ends_with?('"')
        mat.texture_path = tex_path unless tex_path.empty?
      end

      # Parses Wavefront `.obj` (+ optional `.mtl` via `base_dir` or `mtl_content`) into a multi-material `Model`.
      def self.import_obj_model(
        content : String,
        name : String = "obj_model",
        base_dir : String? = nil,
        mtl_content : String? = nil,
        flip_v : Bool = true,
      ) : Model
        model = Model.new(name)
        mtl_lookup = Hash(String, Material).new
        if mc = mtl_content
          mtl_lookup.merge!(parse_mtl(mc))
        end

        raw_positions = [] of Float32
        raw_normals = [] of Float32
        raw_uvs = [] of Float32
        raw_vcolors = [] of UInt8
        has_any_vcolor = false

        mat_name_to_idx = Hash(String, Int32).new
        active_mat_idx = -1
        mat_meshes = Hash(Int32, Mesh).new

        ensure_mat = ->(mname : String) : Int32 {
          if existing = mat_name_to_idx[mname]?
            existing
          else
            mat = mtl_lookup[mname]?.try do |src|
              Material.new(
                name: src.name,
                texture_path: src.texture_path,
                diffuse_color: src.diffuse_color,
                cull_mode: src.cull_mode,
                blend_mode: src.blend_mode,
                nearest_filter: src.nearest_filter,
                clamp_u: src.clamp_u,
                clamp_v: src.clamp_v,
                alpha_mask: src.alpha_mask,
                alpha_cutoff: src.alpha_cutoff,
                unlit: src.unlit,
                emissive_color: src.emissive_color,
                uv_offset: src.uv_offset,
                uv_scale: src.uv_scale
              )
            end || Material.new(mname)
            idx = model.materials.size
            model.materials << mat
            mat_name_to_idx[mname] = idx
            idx
          end
        }

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?("#")
          parts = line.split(/\s+/)

          case parts[0]
          when "mtllib"
            if bdir = base_dir
              mtl_rel = line[6..].strip.gsub('\\', '/')
              mtl_rel = mtl_rel[1...-1] if mtl_rel.size >= 2 && mtl_rel.starts_with?('"') && mtl_rel.ends_with?('"')
              cand = File.expand_path(mtl_rel, bdir)
              cand = File.join(bdir, File.basename(mtl_rel)) unless File.file?(cand)
              if File.file?(cand)
                mtl_lookup.merge!(parse_mtl(File.read(cand)))
              end
            end
          when "usemtl"
            mname = line.size > 6 ? line[6..].strip : "default"
            mname = "default" if mname.empty?
            active_mat_idx = ensure_mat.call(mname)
          when "v"
            if parts.size >= 4
              raw_positions << (parts[1].to_f32? || 0.0_f32) << (parts[2].to_f32? || 0.0_f32) << (parts[3].to_f32? || 0.0_f32)
              if parts.size >= 7 && (cr = parts[4].to_f32?) && (cg = parts[5].to_f32?) && (cb = parts[6].to_f32?)
                has_any_vcolor = true
                scale_c = (cr > 1.0_f32 || cg > 1.0_f32 || cb > 1.0_f32) ? 1.0_f32 : 255.0_f32
                raw_vcolors << (cr * scale_c).round.clamp(0.0_f32, 255.0_f32).to_u8
                raw_vcolors << (cg * scale_c).round.clamp(0.0_f32, 255.0_f32).to_u8
                raw_vcolors << (cb * scale_c).round.clamp(0.0_f32, 255.0_f32).to_u8
              else
                raw_vcolors << 255_u8 << 255_u8 << 255_u8
              end
            end
          when "vn"
            if parts.size >= 4
              raw_normals << (parts[1].to_f32? || 0.0_f32) << (parts[2].to_f32? || 1.0_f32) << (parts[3].to_f32? || 0.0_f32)
            end
          when "vt"
            if parts.size >= 3
              raw_uvs << (parts[1].to_f32? || 0.0_f32) << (parts[2].to_f32? || 0.0_f32)
            end
          when "f"
            face_verts = parts[1..]
            next if face_verts.size < 3
            if active_mat_idx < 0
              active_mat_idx = ensure_mat.call("default")
            end

            target_mesh = mat_meshes[active_mat_idx]? || begin
              m = Mesh.new("#{name}_#{model.materials[active_mat_idx].name}", active_mat_idx)
              mat_meshes[active_mat_idx] = m
              model.meshes << m
              m
            end

            pos_cnt = raw_positions.size // 3
            uv_cnt = raw_uvs.size // 2
            nrm_cnt = raw_normals.size // 3

            (1...(face_verts.size - 1)).each do |fi|
              if target_mesh.vertex_count + 3 > 65000
                split_m = Mesh.new("#{name}_#{model.materials[active_mat_idx].name}_#{model.meshes.size}", active_mat_idx)
                mat_meshes[active_mat_idx] = split_m
                model.meshes << split_m
                target_mesh = split_m
              end

              tri_slots = StaticArray[0, fi, fi + 1]
              tri_pos = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
              tri_nrm = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
              tri_uv = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
              tri_pidx = StaticArray[0, 0, 0]
              has_all_vn = true

              3.times do |k|
                indices = face_verts[tri_slots[k]].split("/")
                p_idx = resolve_obj_index(indices[0], pos_cnt)
                tri_pidx[k] = p_idx
                tri_pos[k * 3] = p_idx >= 0 ? (raw_positions[p_idx * 3]? || 0.0_f32) : 0.0_f32
                tri_pos[k * 3 + 1] = p_idx >= 0 ? (raw_positions[p_idx * 3 + 1]? || 0.0_f32) : 0.0_f32
                tri_pos[k * 3 + 2] = p_idx >= 0 ? (raw_positions[p_idx * 3 + 2]? || 0.0_f32) : 0.0_f32

                if indices.size > 1 && !indices[1].empty?
                  u_idx = resolve_obj_index(indices[1], uv_cnt)
                  ru = u_idx >= 0 ? (raw_uvs[u_idx * 2]? || 0.0_f32) : 0.0_f32
                  rv = u_idx >= 0 ? (raw_uvs[u_idx * 2 + 1]? || 0.0_f32) : 0.0_f32
                  tri_uv[k * 2] = ru
                  tri_uv[k * 2 + 1] = flip_v ? (1.0_f32 - rv) : rv
                end

                if indices.size > 2 && !indices[2].empty?
                  n_idx = resolve_obj_index(indices[2], nrm_cnt)
                  if n_idx >= 0 && n_idx < nrm_cnt
                    tri_nrm[k * 3] = raw_normals[n_idx * 3]
                    tri_nrm[k * 3 + 1] = raw_normals[n_idx * 3 + 1]
                    tri_nrm[k * 3 + 2] = raw_normals[n_idx * 3 + 2]
                  else
                    has_all_vn = false
                  end
                else
                  has_all_vn = false
                end
              end

              unless has_all_vn
                e1x = tri_pos[3] - tri_pos[0]
                e1y = tri_pos[4] - tri_pos[1]
                e1z = tri_pos[5] - tri_pos[2]
                e2x = tri_pos[6] - tri_pos[0]
                e2y = tri_pos[7] - tri_pos[1]
                e2z = tri_pos[8] - tri_pos[2]
                fnx = e1y * e2z - e1z * e2y
                fny = e1z * e2x - e1x * e2z
                fnz = e1x * e2y - e1y * e2x
                fl = ::Math.sqrt((fnx * fnx + fny * fny + fnz * fnz).to_f64).to_f32
                if fl > 1.0e-6_f32
                  fnx /= fl
                  fny /= fl
                  fnz /= fl
                else
                  fnx, fny, fnz = 0.0_f32, 1.0_f32, 0.0_f32
                end
                3.times do |k|
                  tri_nrm[k * 3] = fnx
                  tri_nrm[k * 3 + 1] = fny
                  tri_nrm[k * 3 + 2] = fnz
                end
              end

              3.times do |k|
                px, py, pz = tri_pos[k * 3], tri_pos[k * 3 + 1], tri_pos[k * 3 + 2]
                target_mesh.vertices << px << py << pz
                target_mesh.bounds.update(px, py, pz)
                target_mesh.texcoords << tri_uv[k * 2] << tri_uv[k * 2 + 1]
                target_mesh.normals << tri_nrm[k * 3] << tri_nrm[k * 3 + 1] << tri_nrm[k * 3 + 2]
                if has_any_vcolor
                  pi = tri_pidx[k]
                  if pi >= 0 && pi * 3 + 2 < raw_vcolors.size
                    target_mesh.colors << raw_vcolors[pi * 3] << raw_vcolors[pi * 3 + 1] << raw_vcolors[pi * 3 + 2] << 255_u8
                  else
                    target_mesh.colors << 255_u8 << 255_u8 << 255_u8 << 255_u8
                  end
                end
                target_mesh.indices << target_mesh.indices.size.to_u16
              end
            end
          end
        end

        if model.materials.empty?
          model.materials << Material.new("default")
        end
        if model.meshes.empty?
          model.meshes << Mesh.new(name, 0)
        end

        # Apply any .mtl map_Kd -s / -o UV transforms to sub-meshes
        model.meshes.each do |m|
          if mat = model.materials[m.material_index]?
            sx, sy = mat.uv_scale
            ox, oy = mat.uv_offset
            if sx != 1.0_f32 || sy != 1.0_f32 || ox != 0.0_f32 || oy != 0.0_f32
              apply_uv_affine!(m, sx, sy, ox, oy, 0.0_f32, rebase_repeat: !(mat.clamp_u || mat.clamp_v))
            end
          end
        end

        model.recalculate_bounds
        model
      end

      # Parses glTF JSON and returns the primary Mesh (preserves backward compatibility)
      def self.import_gltf(content : String, name : String = "gltf_mesh", base_dir : String? = nil) : Mesh
        model = import_gltf_model(content, nil, name, base_dir: base_dir)
        return model.meshes.first if !model.meshes.empty?
        fallback_name = (JSON.parse(content)["meshes"]?.try(&.as_a?).try(&.first?).try(&.["name"]?).try(&.as_s?) rescue nil) || name
        Mesh.new(fallback_name)
      end

      # Parses Binary GLB (.glb) container into a full Model (multi-mesh, materials, embedded textures)
      def self.import_glb(bytes : Bytes, name : String = "glb_mesh", base_dir : String? = nil) : Model
        io = IO::Memory.new(bytes)
        magic = io.read_string(4)
        raise "Invalid GLB header: #{magic}" unless magic == "glTF"

        version = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        length = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _ = version
        _ = length

        # Chunk 0: JSON Chunk
        json_len = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        json_type = io.read_string(4)
        raise "Expected JSON chunk in GLB, got #{json_type}" unless json_type == "JSON"

        json_bytes = Bytes.new(json_len)
        io.read_fully(json_bytes)
        json_str = String.new(json_bytes)

        # Check whether chunk was 4-byte padded or not
        json_padding = (4 - (json_len % 4)) % 4
        if json_padding > 0 && io.pos + json_padding + 8 <= bytes.size
          type_with_pad = String.new(bytes[io.pos + json_padding + 4, 3]) rescue ""
          type_without_pad = String.new(bytes[io.pos + 4, 3]) rescue ""
          if type_with_pad == "BIN" || type_with_pad == "JSO"
            io.skip(json_padding)
          elsif type_without_pad != "BIN" && type_without_pad != "JSO"
            io.skip(json_padding)
          end
        end

        # Chunk 1: Binary Buffer Chunk (optional)
        bin_data : Bytes? = nil
        if io.pos + 8 <= bytes.size
          bin_len = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          bin_type = io.read_string(4)
          if bin_type.starts_with?("BIN")
            rem_len = (bytes.size - io.pos).to_i64
            actual_len = (bin_len.to_i64 < rem_len ? bin_len.to_i64 : rem_len).to_i32
            bin_data = Bytes.new(actual_len)
            io.read_fully(bin_data)
          end
        end

        import_gltf_model(json_str, bin_data, name, base_dir: base_dir)
      end

      # Parses glTF 2.0 JSON format and binary/external buffers into a complete scene-transformed `Model`.
      def self.import_gltf_model(
        content : String,
        bin_data : Bytes? = nil,
        name : String = "gltf_model",
        base_dir : String? = nil,
      ) : Model
        json = JSON.parse(content)
        model = Model.new(name)

        # 1. Resolve Buffers (GLB BIN\0, data: base64 URIs, and external relative `.bin` files)
        buffers = [] of Bytes
        if json_buffers = json["buffers"]?.try(&.as_a?)
          json_buffers.each_with_index do |buf_node, idx|
            if uri = buf_node["uri"]?.try(&.as_s?)
              if uri.starts_with?("data:") && uri.includes?(";base64,")
                b64 = uri.split(",", 2)[1]
                buffers << (Base64.decode(b64) rescue Bytes.empty)
              elsif bdir = base_dir
                decoded_rel = URI.decode(uri).gsub('\\', '/')
                ext_path = File.expand_path(decoded_rel, bdir)
                ext_path = File.join(bdir, File.basename(decoded_rel)) unless File.file?(ext_path)
                if File.file?(ext_path)
                  buffers << File.read(ext_path).to_slice
                elsif idx == 0 && bin_data
                  buffers << bin_data
                else
                  buffers << Bytes.empty
                end
              elsif idx == 0 && bin_data
                buffers << bin_data
              else
                buffers << Bytes.empty
              end
            elsif idx == 0 && bin_data
              buffers << bin_data
            else
              buffers << (bin_data || Bytes.empty)
            end
          end
        elsif bin_data
          buffers << bin_data
        end

        buffer_views = json["bufferViews"]?.try(&.as_a?) || [] of JSON::Any
        accessors = json["accessors"]?.try(&.as_a?) || [] of JSON::Any
        samplers = json["samplers"]?.try(&.as_a?) || [] of JSON::Any
        textures = json["textures"]?.try(&.as_a?) || [] of JSON::Any
        images = json["images"]?.try(&.as_a?) || [] of JSON::Any

        # 2. Extract Materials (PBR Metallic-Roughness, Specular-Glossiness, Samplers, AlphaMode, Unlit, Texture Transform)
        if json_materials = json["materials"]?.try(&.as_a?)
          json_materials.each_with_index do |mat_node, mat_idx|
            mat_name = mat_node["name"]?.try(&.as_s?) || "mat_#{mat_idx}"
            mat = Material.new(mat_name)

            primary_tex_info : JSON::Any? = nil

            if pbr = mat_node["pbrMetallicRoughness"]?
              if base_color = pbr["baseColorFactor"]?.try(&.as_a?)
                if base_color.size >= 4
                  r = (base_color[0].as_f * 255.0).round.clamp(0.0, 255.0).to_u8
                  g = (base_color[1].as_f * 255.0).round.clamp(0.0, 255.0).to_u8
                  b = (base_color[2].as_f * 255.0).round.clamp(0.0, 255.0).to_u8
                  a = (base_color[3].as_f * 255.0).round.clamp(0.0, 255.0).to_u8
                  mat.diffuse_color = StaticArray[r, g, b, a]
                end
              end
              primary_tex_info = pbr["baseColorTexture"]?
            end

            # Check extensions (KHR_materials_unlit, KHR_materials_pbrSpecularGlossiness)
            if exts = mat_node["extensions"]?
              if exts["KHR_materials_unlit"]?
                mat.unlit = true
              end
              if sg = exts["KHR_materials_pbrSpecularGlossiness"]?
                if primary_tex_info.nil?
                  primary_tex_info = sg["diffuseTexture"]?
                end
                if (df = sg["diffuseFactor"]?.try(&.as_a?)) && df.size >= 4 && mat_node["pbrMetallicRoughness"]?.nil?
                  mat.diffuse_color = StaticArray[
                    (df[0].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                    (df[1].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                    (df[2].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                    (df[3].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                  ]
                end
              end
            end

            if em_fac = mat_node["emissiveFactor"]?.try(&.as_a?)
              if em_fac.size >= 3
                mat.emissive_color = StaticArray[
                  (em_fac[0].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                  (em_fac[1].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                  (em_fac[2].as_f * 255.0).round.clamp(0.0, 255.0).to_u8,
                ]
              end
            end

            # Fallback to emissiveTexture for purely emissive unlit/neon signage when baseColorTexture is absent
            if primary_tex_info.nil? && (em_tex = mat_node["emissiveTexture"]?)
              primary_tex_info = em_tex
            end

            if tex_info = primary_tex_info
              if uv_idx = tex_info["texCoord"]?.try(&.as_i?)
                mat.uv_set = uv_idx
              end
              if xform = tex_info["extensions"]?.try(&.[]?("KHR_texture_transform"))
                if off_a = xform["offset"]?.try(&.as_a?)
                  if off_a.size >= 2
                    mat.uv_offset = {off_a[0].as_f.to_f32, off_a[1].as_f.to_f32}
                  end
                end
                if scl_a = xform["scale"]?.try(&.as_a?)
                  if scl_a.size >= 2
                    mat.uv_scale = {scl_a[0].as_f.to_f32, scl_a[1].as_f.to_f32}
                  end
                end
                if rot_f = xform["rotation"]?.try(&.as_f?)
                  mat.uv_rotation = rot_f.to_f32
                end
                if xform_tc = xform["texCoord"]?.try(&.as_i?)
                  mat.uv_set = xform_tc
                end
              end

              if (tex_idx = tex_info["index"]?.try(&.as_i?)) && (tex = textures[tex_idx]?)
                if (samp_idx = tex["sampler"]?.try(&.as_i?)) && (samp = samplers[samp_idx]?)
                  mag_f = samp["magFilter"]?.try(&.as_i?) || 9729
                  min_f = samp["minFilter"]?.try(&.as_i?) || 9729
                  wrap_s = samp["wrapS"]?.try(&.as_i?) || 10497
                  wrap_t = samp["wrapT"]?.try(&.as_i?) || 10497
                  if mag_f == 9728 || min_f == 9728 || min_f == 9984 || min_f == 9986
                    mat.nearest_filter = true
                  end
                  mat.clamp_u = (wrap_s == 33071)
                  mat.clamp_v = (wrap_t == 33071)
                  mat.mirror_u = (wrap_s == 33648)
                  mat.mirror_v = (wrap_t == 33648)
                end

                img_idx = tex["source"]?.try(&.as_i?) ||
                          tex["extensions"]?.try(&.[]?("KHR_texture_basisu")).try(&.[]?("source")).try(&.as_i?)
                if img_idx && (img = images[img_idx]?)
                  if bv_idx = img["bufferView"]?.try(&.as_i?)
                    if bv = buffer_views[bv_idx]?
                      b_idx = bv["buffer"]?.try(&.as_i?) || 0
                      offset = bv["byteOffset"]?.try(&.as_i64?) || 0_i64
                      len = bv["byteLength"].as_i64
                      if (target_buf = buffers[b_idx]?) && offset >= 0 && offset + len <= target_buf.size
                        mat.embedded_image_bytes = target_buf[offset, len].dup
                        mat.embedded_image_mime = img["mimeType"]?.try(&.as_s?) || "image/png"
                      end
                    end
                  elsif uri = img["uri"]?.try(&.as_s?)
                    if uri.starts_with?("data:image/") && uri.includes?(",")
                      parts = uri.split(",", 2)
                      mat.embedded_image_bytes = Base64.decode(parts[1]) rescue nil
                      mat.embedded_image_mime = parts[0].sub("data:", "").sub(";base64", "")
                    else
                      mat.texture_path = URI.decode(uri).gsub('\\', '/')
                    end
                  end
                end
              end
            end

            # Alpha mode: OPAQUE (default), MASK (+ alphaCutoff), BLEND
            alpha_mode = (mat_node["alphaMode"]?.try(&.as_s?) || "OPAQUE").upcase
            case alpha_mode
            when "MASK"
              cutoff_f = mat_node["alphaCutoff"]?.try(&.as_f?) || 0.5
              mat.alpha_mask = true
              mat.alpha_cutoff = (cutoff_f * 255.0).round.clamp(1.0, 254.0).to_u8
              mat.blend_mode = 0_u8
            when "BLEND"
              mat.blend_mode = 1_u8
            else
              mat.blend_mode = 0_u8
            end

            # Culling flag: glTF doubleSided true means CullMode::None (0)
            mat.cull_mode = mat_node["doubleSided"]?.try(&.as_bool?) ? 0_u8 : 1_u8

            model.materials << mat
          end
        end

        if model.materials.empty?
          model.materials << Material.new("default")
        end

        # 3. Decode Mesh Templates (1..N split 16-bit sub-meshes per glTF mesh entry)
        mesh_templates = Array(Array(Mesh)).new
        if json_meshes = json["meshes"]?.try(&.as_a?)
          json_meshes.each_with_index do |mesh_node, m_idx|
            mesh_name = mesh_node["name"]?.try(&.as_s?) || "mesh_#{m_idx}"
            default_weights = mesh_node["weights"]?.try(&.as_a?).try { |wa| wa.map { |w| w.as_f.to_f32 } }
            prim_list = [] of Mesh

            if primitives = mesh_node["primitives"]?.try(&.as_a?)
              primitives.each_with_index do |prim, prim_idx|
                mode = prim["mode"]?.try(&.as_i?) || 4
                # Only surface triangle modes 4 (TRIANGLES), 5 (TRIANGLE_STRIP), 6 (TRIANGLE_FAN)
                next unless mode == 4 || mode == 5 || mode == 6

                sub_name = primitives.size == 1 ? mesh_name : "#{mesh_name}_#{prim_idx}"
                mat_idx = (prim["material"]?.try(&.as_i?) || 0).clamp(0, model.materials.size - 1)
                mat = model.materials[mat_idx]
                attrs = prim["attributes"]?
                next unless attrs

                pos_acc_idx = attrs["POSITION"]?.try(&.as_i?)
                next unless pos_acc_idx
                positions = decode_accessor_floats(accessors, buffer_views, buffers, pos_acc_idx)
                v_total = positions.size // 3
                next if v_total <= 0

                has_normals = false
                normals = if norm_acc_idx = attrs["NORMAL"]?.try(&.as_i?)
                            n_arr = decode_accessor_floats(accessors, buffer_views, buffers, norm_acc_idx)
                            has_normals = n_arr.size >= v_total * 3
                            n_arr
                          else
                            [] of Float32
                          end

                # Apply default morph targets if present
                if (targets = prim["targets"]?.try(&.as_a?)) && (weights = default_weights)
                  targets.each_with_index do |tgt, ti|
                    w = weights[ti]? || 0.0_f32
                    next if w.abs < 1.0e-5_f32
                    if mp_idx = tgt["POSITION"]?.try(&.as_i?)
                      dp = decode_accessor_floats(accessors, buffer_views, buffers, mp_idx)
                      lim = ::Math.min(positions.size, dp.size)
                      lim.times { |k| positions[k] += dp[k] * w }
                    end
                    if has_normals && (mn_idx = tgt["NORMAL"]?.try(&.as_i?))
                      dn = decode_accessor_floats(accessors, buffer_views, buffers, mn_idx)
                      lim = ::Math.min(normals.size, dn.size)
                      lim.times { |k| normals[k] += dn[k] * w }
                    end
                  end
                end

                uv_attr_name = "TEXCOORD_#{mat.uv_set}"
                uv_acc_idx = attrs[uv_attr_name]?.try(&.as_i?) || attrs["TEXCOORD_0"]?.try(&.as_i?)
                texcoords = uv_acc_idx ? decode_accessor_floats(accessors, buffer_views, buffers, uv_acc_idx) : Array(Float32).new(v_total * 2, 0.0_f32)
                if texcoords.size < v_total * 2
                  (v_total * 2 - texcoords.size).times { texcoords << 0.0_f32 }
                end

                colors_u8 = [] of UInt8
                if col_acc_idx = attrs["COLOR_0"]?.try(&.as_i?)
                  if col_acc = accessors[col_acc_idx]?
                    col_type = col_acc["type"]?.try(&.as_s?) || "VEC4"
                    col_comp = col_type == "VEC3" ? 3 : 4
                    col_f = decode_accessor_floats(accessors, buffer_views, buffers, col_acc_idx)
                    if col_f.size >= v_total * col_comp
                      colors_u8 = Array(UInt8).new(v_total * 4)
                      v_total.times do |vi|
                        cr = (col_f[vi * col_comp] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
                        cg = (col_f[vi * col_comp + 1] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
                        cb = (col_f[vi * col_comp + 2] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
                        ca = col_comp == 4 ? (col_f[vi * col_comp + 3] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8 : 255_u8
                        colors_u8 << cr << cg << cb << ca
                      end
                    end
                  end
                end

                raw_idx32 = if idx_acc_idx = prim["indices"]?.try(&.as_i?)
                              decode_accessor_indices_u32(accessors, buffer_views, buffers, idx_acc_idx)
                            else
                              Array(UInt32).new(v_total) { |i| i.to_u32 }
                            end

                tri_idx32 = triangulate_primitive_indices(raw_idx32, mode, v_total.to_u32)
                next if tri_idx32.size < 3

                chunks = build_split_16bit_meshes(
                  sub_name, mat_idx,
                  positions, normals, has_normals, texcoords, colors_u8,
                  tri_idx32
                )

                chunks.each do |chunk|
                  sx, sy = mat.uv_scale
                  ox, oy = mat.uv_offset
                  rot = mat.uv_rotation
                  if sx != 1.0_f32 || sy != 1.0_f32 || ox != 0.0_f32 || oy != 0.0_f32 || rot.abs > 1.0e-6_f32
                    apply_uv_affine!(chunk, sx, sy, ox, oy, rot, rebase_repeat: !(mat.clamp_u || mat.clamp_v))
                  end
                  if mat.mirror_u || mat.mirror_v
                    fold_mirrored_uvs!(chunk, mat.mirror_u, mat.mirror_v)
                  end
                  prim_list << chunk
                end
              end
            end
            mesh_templates << prim_list
          end
        end

        # 4. Traverse glTF Scene Graph (`scene` / `scenes` -> `nodes` -> `children`), or emit templates directly
        json_nodes = json["nodes"]?.try(&.as_a?)
        instantiated = false
        if nodes = json_nodes
          root_indices = [] of Int32
          if (scenes = json["scenes"]?.try(&.as_a?)) && !scenes.empty?
            s_idx = (json["scene"]?.try(&.as_i?) || 0).clamp(0, scenes.size - 1)
            if snodes = scenes[s_idx]["nodes"]?.try(&.as_a?)
              snodes.each { |n| if ni = n.as_i?
                root_indices << ni
              end }
            end
          end

          if root_indices.empty? && !nodes.empty?
            referenced_children = Set(Int32).new
            nodes.each do |nd|
              nd["children"]?.try(&.as_a?).try(&.each { |c| if ci = c.as_i?
                referenced_children << ci
              end })
            end
            nodes.size.times { |ni| root_indices << ni unless referenced_children.includes?(ni) }
          end

          visited = Set(Int32).new
          ident = mat4_identity
          root_indices.each do |ri|
            if traverse_gltf_node(ri, ident, nodes, mesh_templates, model, visited, 0)
              instantiated = true
            end
          end
        end

        unless instantiated
          mesh_templates.each do |plist|
            plist.each do |tmpl|
              append_dedup_world_mesh!(model, tmpl)
            end
          end
        end

        model.recalculate_bounds
        model
      end

      private def self.traverse_gltf_node(
        node_idx : Int32,
        parent_mat : StaticArray(Float32, 16),
        nodes : Array(JSON::Any),
        mesh_templates : Array(Array(Mesh)),
        model : Model,
        visited : Set(Int32),
        depth : Int32,
      ) : Bool
        return false if depth > 64 || node_idx < 0 || node_idx >= nodes.size || visited.includes?(node_idx)
        visited << node_idx
        nd = nodes[node_idx]
        local_mat = parse_gltf_node_matrix(nd)
        world_mat = mat4_mul(parent_mat, local_mat)
        emitted = false

        if (m_idx = nd["mesh"]?.try(&.as_i?)) && m_idx >= 0 && m_idx < mesh_templates.size
          node_name = nd["name"]?.try(&.as_s?)
          mesh_templates[m_idx].each do |tmpl|
            inst_name = node_name ? "#{node_name}_#{tmpl.name}" : tmpl.name
            inst = transform_mesh_copy(tmpl, inst_name, world_mat)
            append_dedup_world_mesh!(model, inst)
            emitted = true
          end
        end

        if children = nd["children"]?.try(&.as_a?)
          children.each do |ch|
            if ci = ch.as_i?
              emitted = true if traverse_gltf_node(ci, world_mat, nodes, mesh_templates, model, visited, depth + 1)
            end
          end
        end

        visited.delete(node_idx)
        emitted
      end

      private def self.parse_gltf_node_matrix(nd : JSON::Any) : StaticArray(Float32, 16)
        if (m_arr = nd["matrix"]?.try(&.as_a?)) && m_arr.size >= 16
          mat_out = StaticArray(Float32, 16).new(0.0_f32)
          16.times { |i| mat_out[i] = m_arr[i].as_f.to_f32 }
          return mat_out
        end

        tx = 0.0_f32
        ty = 0.0_f32
        tz = 0.0_f32
        if (t_arr = nd["translation"]?.try(&.as_a?)) && t_arr.size >= 3
          tx = t_arr[0].as_f.to_f32
          ty = t_arr[1].as_f.to_f32
          tz = t_arr[2].as_f.to_f32
        end

        qx = 0.0_f32
        qy = 0.0_f32
        qz = 0.0_f32
        qw = 1.0_f32
        if (r_arr = nd["rotation"]?.try(&.as_a?)) && r_arr.size >= 4
          qx = r_arr[0].as_f.to_f32
          qy = r_arr[1].as_f.to_f32
          qz = r_arr[2].as_f.to_f32
          qw = r_arr[3].as_f.to_f32
          qlen = ::Math.sqrt((qx * qx + qy * qy + qz * qz + qw * qw).to_f64).to_f32
          if qlen > 1.0e-6_f32
            qx /= qlen
            qy /= qlen
            qz /= qlen
            qw /= qlen
          end
        end

        sx = 1.0_f32
        sy = 1.0_f32
        sz = 1.0_f32
        if (s_arr = nd["scale"]?.try(&.as_a?)) && s_arr.size >= 3
          sx = s_arr[0].as_f.to_f32
          sy = s_arr[1].as_f.to_f32
          sz = s_arr[2].as_f.to_f32
        end

        xx = qx * qx
        yy = qy * qy
        zz = qz * qz
        xy = qx * qy
        xz = qx * qz
        yz = qy * qz
        wx = qw * qx
        wy = qw * qy
        wz = qw * qz

        StaticArray[
          (1.0_f32 - 2.0_f32 * (yy + zz)) * sx,
          (2.0_f32 * (xy + wz)) * sx,
          (2.0_f32 * (xz - wy)) * sx,
          0.0_f32,
          (2.0_f32 * (xy - wz)) * sy,
          (1.0_f32 - 2.0_f32 * (xx + zz)) * sy,
          (2.0_f32 * (yz + wx)) * sy,
          0.0_f32,
          (2.0_f32 * (xz + wy)) * sz,
          (2.0_f32 * (yz - wx)) * sz,
          (1.0_f32 - 2.0_f32 * (xx + yy)) * sz,
          0.0_f32,
          tx, ty, tz, 1.0_f32,
        ]
      end

      private def self.transform_mesh_copy(src : Mesh, new_name : String, mat : StaticArray(Float32, 16)) : Mesh
        dst = Mesh.new(new_name, src.material_index)
        transform_and_append!(dst, src, mat)
        dst
      end

      private def self.append_dedup_world_mesh!(model : Model, cand : Mesh) : Nil
        return if cand.indices.empty?
        # Skip exact duplicate coplanar world-space primitives (e.g. broken multi-node obj2gltf exports)
        is_dup = model.meshes.any? do |em|
          em.material_index == cand.material_index &&
            em.vertices.size == cand.vertices.size &&
            em.indices.size == cand.indices.size &&
            em.vertices == cand.vertices &&
            em.indices == cand.indices
        end
        model.meshes << cand unless is_dup
      end

      private def self.triangulate_primitive_indices(raw : Array(UInt32), mode : Int32, v_limit : UInt32) : Array(UInt32)
        out = [] of UInt32
        case mode
        when 4 # TRIANGLES
          tri_cnt = raw.size // 3
          tri_cnt.times do |ti|
            i0 = raw[ti * 3]
            i1 = raw[ti * 3 + 1]
            i2 = raw[ti * 3 + 2]
            next if i0 >= v_limit || i1 >= v_limit || i2 >= v_limit
            out << i0 << i1 << i2
          end
        when 5 # TRIANGLE_STRIP
          if raw.size >= 3
            (0..(raw.size - 3)).each do |i|
              a = raw[i]
              b = raw[i + 1]
              c = raw[i + 2]
              next if a == b || b == c || a == c
              next if a >= v_limit || b >= v_limit || c >= v_limit
              if (i & 1) == 0
                out << a << b << c
              else
                out << b << a << c
              end
            end
          end
        when 6 # TRIANGLE_FAN
          if raw.size >= 3
            i0 = raw[0]
            if i0 < v_limit
              (1..(raw.size - 2)).each do |i|
                i1 = raw[i]
                i2 = raw[i + 1]
                next if i0 == i1 || i1 == i2 || i0 == i2
                next if i1 >= v_limit || i2 >= v_limit
                out << i0 << i1 << i2
              end
            end
          end
        end
        out
      end

      private def self.build_split_16bit_meshes(
        base_name : String,
        mat_idx : Int32,
        positions : Array(Float32),
        normals : Array(Float32),
        has_normals : Bool,
        texcoords : Array(Float32),
        colors : Array(UInt8),
        tri_idx32 : Array(UInt32),
      ) : Array(Mesh)
        v_total = positions.size // 3
        has_colors = colors.size >= v_total * 4

        # Fast path when entire primitive fits directly inside 16-bit index space
        max_idx = tri_idx32.max? || 0_u32
        if v_total <= 65500 && max_idx < 65500_u32
          m = Mesh.new(base_name, mat_idx)
          m.vertices = positions.dup
          m.texcoords = texcoords[0, v_total * 2].dup
          m.colors = colors[0, v_total * 4].dup if has_colors
          m.indices = tri_idx32.map(&.to_u16)
          v_total.times { |vi| m.bounds.update(m.vertices[vi * 3], m.vertices[vi * 3 + 1], m.vertices[vi * 3 + 2]) }
          if has_normals
            m.normals = normals[0, v_total * 3].dup
          else
            compute_flat_normals!(m)
          end
          return [m]
        end

        # Compact & split >65k-vertex primitives into 16-bit sub-meshes
        chunks = [] of Mesh
        cur = Mesh.new(base_name, mat_idx)
        remap = Hash(UInt32, UInt16).new
        tri_cnt = tri_idx32.size // 3

        tri_cnt.times do |ti|
          if cur.vertex_count + 3 > 65000
            compute_flat_normals!(cur) unless has_normals
            chunks << cur unless cur.indices.empty?
            cur = Mesh.new("#{base_name}_p#{chunks.size}", mat_idx)
            remap.clear
          end

          3.times do |k|
            src_vi = tri_idx32[ti * 3 + k]
            local_vi = remap[src_vi]? || begin
              nv = cur.vertex_count.to_u16
              si = src_vi.to_i
              px = positions[si * 3]
              py = positions[si * 3 + 1]
              pz = positions[si * 3 + 2]
              cur.vertices << px << py << pz
              cur.bounds.update(px, py, pz)
              if has_normals
                cur.normals << normals[si * 3] << normals[si * 3 + 1] << normals[si * 3 + 2]
              end
              cur.texcoords << texcoords[si * 2] << texcoords[si * 2 + 1]
              if has_colors
                cur.colors << colors[si * 4] << colors[si * 4 + 1] << colors[si * 4 + 2] << colors[si * 4 + 3]
              end
              remap[src_vi] = nv
              nv
            end
            cur.indices << local_vi
          end
        end

        if !cur.indices.empty?
          compute_flat_normals!(cur) unless has_normals
          chunks << cur
        end
        chunks
      end

      # Applies glTF `KHR_texture_transform` / `.mtl` 2D affine UV transform (`scale`, `rotation`, `offset`).
      def self.apply_uv_affine!(
        mesh : Mesh,
        scale_x : Float32,
        scale_y : Float32,
        offset_x : Float32 = 0.0_f32,
        offset_y : Float32 = 0.0_f32,
        rotation_rad : Float32 = 0.0_f32,
        rebase_repeat : Bool = true,
      ) : Mesh
        vc = mesh.vertex_count
        return mesh if vc <= 0 || mesh.texcoords.size < vc * 2

        cos_r = ::Math.cos(rotation_rad.to_f64).to_f32
        sin_r = ::Math.sin(rotation_rad.to_f64).to_f32
        min_u = Float32::MAX
        min_v = Float32::MAX

        vc.times do |i|
          su = mesh.texcoords[i * 2] * scale_x
          sv = mesh.texcoords[i * 2 + 1] * scale_y
          u = offset_x + cos_r * su + sin_r * sv
          v = offset_y - sin_r * su + cos_r * sv
          mesh.texcoords[i * 2] = u
          mesh.texcoords[i * 2 + 1] = v
          min_u = u if u < min_u
          min_v = v if v < min_v
        end

        if rebase_repeat && min_u.finite? && min_v.finite?
          shift_u = -min_u.floor
          shift_v = -min_v.floor
          if shift_u != 0.0_f32 || shift_v != 0.0_f32
            vc.times do |i|
              mesh.texcoords[i * 2] += shift_u
              mesh.texcoords[i * 2 + 1] += shift_v
            end
          end
        end
        mesh
      end

      private def self.fold_mirrored_uvs!(mesh : Mesh, mirror_u : Bool, mirror_v : Bool) : Nil
        vc = mesh.vertex_count
        vc.times do |i|
          if mirror_u
            u = mesh.texcoords[i * 2]
            t = u - (u * 0.5_f32).floor * 2.0_f32
            mesh.texcoords[i * 2] = t > 1.0_f32 ? (2.0_f32 - t) : t
          end
          if mirror_v
            v = mesh.texcoords[i * 2 + 1]
            t = v - (v * 0.5_f32).floor * 2.0_f32
            mesh.texcoords[i * 2 + 1] = t > 1.0_f32 ? (2.0_f32 - t) : t
          end
        end
      end

      private def self.accessor_component_count(type_str : String) : Int32
        case type_str
        when "SCALAR" then 1
        when "VEC2"   then 2
        when "VEC3"   then 3
        when "VEC4"   then 4
        when "MAT2"   then 4
        when "MAT3"   then 9
        when "MAT4"   then 16
        else               1
        end
      end

      private def self.component_byte_size(comp_type : Int32) : Int32
        case comp_type
        when 5120, 5121 then 1
        when 5122, 5123 then 2
        else                 4
        end
      end

      private def self.decode_component_float(buf : Bytes, pos : Int64, comp_type : Int32, normalized : Bool) : Float32
        return 0.0_f32 if pos < 0
        p = pos.to_i
        case comp_type
        when 5120 # BYTE
          return 0.0_f32 if p + 1 > buf.size
          v = buf[p].to_i8!
          normalized ? ::Math.max(-1.0_f32, v.to_f32 / 127.0_f32) : v.to_f32
        when 5121 # UNSIGNED_BYTE
          return 0.0_f32 if p + 1 > buf.size
          v = buf[p]
          normalized ? (v.to_f32 / 255.0_f32) : v.to_f32
        when 5122 # SHORT
          return 0.0_f32 if p + 2 > buf.size
          v = IO::ByteFormat::LittleEndian.decode(Int16, buf[p, 2])
          normalized ? ::Math.max(-1.0_f32, v.to_f32 / 32767.0_f32) : v.to_f32
        when 5123 # UNSIGNED_SHORT
          return 0.0_f32 if p + 2 > buf.size
          v = IO::ByteFormat::LittleEndian.decode(UInt16, buf[p, 2])
          normalized ? (v.to_f32 / 65535.0_f32) : v.to_f32
        when 5125 # UNSIGNED_INT
          return 0.0_f32 if p + 4 > buf.size
          IO::ByteFormat::LittleEndian.decode(UInt32, buf[p, 4]).to_f32
        when 5126 # FLOAT
          return 0.0_f32 if p + 4 > buf.size
          IO::ByteFormat::LittleEndian.decode(Float32, buf[p, 4])
        else
          0.0_f32
        end
      end

      # Decodes glTF accessor float array supporting all component types, `normalized`, missing `bufferView`, and `sparse`.
      private def self.decode_accessor_floats(
        accessors : Array(JSON::Any),
        buffer_views : Array(JSON::Any),
        buffers : Array(Bytes),
        accessor_idx : Int32,
      ) : Array(Float32)
        acc = accessors[accessor_idx]?
        return [] of Float32 unless acc

        count = acc["count"]?.try(&.as_i?) || 0
        type_str = acc["type"]?.try(&.as_s?) || "SCALAR"
        comp_type = acc["componentType"]?.try(&.as_i?) || 5126
        normalized = acc["normalized"]?.try(&.as_bool?) || false
        components = accessor_component_count(type_str)
        comp_bytes = component_byte_size(comp_type)
        res = Array(Float32).new(count * components, 0.0_f32)

        if (bv_idx = acc["bufferView"]?.try(&.as_i?)) && (bv = buffer_views[bv_idx]?)
          b_idx = bv["buffer"]?.try(&.as_i?) || 0
          if buf = buffers[b_idx]?
            bv_offset = bv["byteOffset"]?.try(&.as_i64?) || 0_i64
            acc_offset = acc["byteOffset"]?.try(&.as_i64?) || 0_i64
            total_offset = bv_offset + acc_offset
            # Note: KHR_mesh_quantization packs 4-byte aligned rows in some exporters only via byteStride
            stride = (bv["byteStride"]?.try(&.as_i?) || (components * comp_bytes)).to_i64

            count.times do |elem_idx|
              elem_offset = total_offset + elem_idx.to_i64 * stride
              components.times do |c_idx|
                res[elem_idx * components + c_idx] = decode_component_float(
                  buf, elem_offset + (c_idx * comp_bytes).to_i64, comp_type, normalized
                )
              end
            end
          end
        end

        # Apply glTF sparse accessor overrides if present
        if sparse = acc["sparse"]?
          s_count = sparse["count"]?.try(&.as_i?) || 0
          idx_node = sparse["indices"]?
          val_node = sparse["values"]?
          if s_count > 0 && idx_node && val_node
            ibv_idx = idx_node["bufferView"]?.try(&.as_i?)
            vbv_idx = val_node["bufferView"]?.try(&.as_i?)
            icomp = idx_node["componentType"]?.try(&.as_i?) || 5123
            if ibv_idx && vbv_idx && (ibv = buffer_views[ibv_idx]?) && (vbv = buffer_views[vbv_idx]?)
              ibuf = buffers[ibv["buffer"]?.try(&.as_i?) || 0]?
              vbuf = buffers[vbv["buffer"]?.try(&.as_i?) || 0]?
              if ibuf && vbuf
                ioff = (ibv["byteOffset"]?.try(&.as_i64?) || 0_i64) + (idx_node["byteOffset"]?.try(&.as_i64?) || 0_i64)
                voff = (vbv["byteOffset"]?.try(&.as_i64?) || 0_i64) + (val_node["byteOffset"]?.try(&.as_i64?) || 0_i64)
                isz = component_byte_size(icomp).to_i64
                vstride = (vbv["byteStride"]?.try(&.as_i?) || (components * comp_bytes)).to_i64

                s_count.times do |si|
                  target_elem = decode_component_float(ibuf, ioff + si.to_i64 * isz, icomp, false).to_i
                  next if target_elem < 0 || target_elem >= count
                  velem_off = voff + si.to_i64 * vstride
                  components.times do |c_idx|
                    res[target_elem * components + c_idx] = decode_component_float(
                      vbuf, velem_off + (c_idx * comp_bytes).to_i64, comp_type, normalized
                    )
                  end
                end
              end
            end
          end
        end

        res
      end

      private def self.decode_accessor_indices_u32(
        accessors : Array(JSON::Any),
        buffer_views : Array(JSON::Any),
        buffers : Array(Bytes),
        accessor_idx : Int32,
      ) : Array(UInt32)
        acc = accessors[accessor_idx]?
        return [] of UInt32 unless acc
        bv_idx = acc["bufferView"]?.try(&.as_i?)
        return [] of UInt32 unless bv_idx && (bv = buffer_views[bv_idx]?)
        b_idx = bv["buffer"]?.try(&.as_i?) || 0
        buf = buffers[b_idx]?
        return [] of UInt32 unless buf

        bv_offset = bv["byteOffset"]?.try(&.as_i64?) || 0_i64
        acc_offset = acc["byteOffset"]?.try(&.as_i64?) || 0_i64
        total_offset = bv_offset + acc_offset
        count = acc["count"]?.try(&.as_i?) || 0
        comp_type = acc["componentType"]?.try(&.as_i?) || 5123
        elem_sz = component_byte_size(comp_type)
        stride = (bv["byteStride"]?.try(&.as_i?) || elem_sz).to_i64

        out = Array(UInt32).new(count)
        count.times do |i|
          p = (total_offset + i.to_i64 * stride).to_i
          val = case comp_type
                when 5121
                  p + 1 <= buf.size ? buf[p].to_u32 : 0_u32
                when 5123
                  p + 2 <= buf.size ? IO::ByteFormat::LittleEndian.decode(UInt16, buf[p, 2]).to_u32 : 0_u32
                when 5125
                  p + 4 <= buf.size ? IO::ByteFormat::LittleEndian.decode(UInt32, buf[p, 4]) : 0_u32
                else
                  0_u32
                end
          out << val
        end
        out
      end

      # Exports mesh to PS2 Citrine Binary Mesh (.cbm) v1 format (backward compatibility)
      def self.export_cbm(mesh : Mesh) : Bytes
        io = IO::Memory.new

        # Header: Magic "CBM1"
        io.write("CBM1".to_slice)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian) # Version 1
        io.write_bytes(mesh.vertex_count.to_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(mesh.indices.size.to_u32, IO::ByteFormat::LittleEndian)

        # Bounding Box
        io.write_bytes(mesh.bounds.min_x, IO::ByteFormat::LittleEndian)
        io.write_bytes(mesh.bounds.min_y, IO::ByteFormat::LittleEndian)
        io.write_bytes(mesh.bounds.min_z, IO::ByteFormat::LittleEndian)
        io.write_bytes(mesh.bounds.max_x, IO::ByteFormat::LittleEndian)
        io.write_bytes(mesh.bounds.max_y, IO::ByteFormat::LittleEndian)
        io.write_bytes(mesh.bounds.max_z, IO::ByteFormat::LittleEndian)

        # Interleaved Vertices: [posX, posY, posZ, normX, normY, normZ, u, v]
        mesh.vertex_count.times do |i|
          vx = mesh.vertices[i * 3]? || 0.0_f32
          vy = mesh.vertices[i * 3 + 1]? || 0.0_f32
          vz = mesh.vertices[i * 3 + 2]? || 0.0_f32
          nx = mesh.normals[i * 3]? || 0.0_f32
          ny = mesh.normals[i * 3 + 1]? || 1.0_f32
          nz = mesh.normals[i * 3 + 2]? || 0.0_f32
          u = mesh.texcoords[i * 2]? || 0.0_f32
          v = mesh.texcoords[i * 2 + 1]? || 0.0_f32

          io.write_bytes(vx, IO::ByteFormat::LittleEndian)
          io.write_bytes(vy, IO::ByteFormat::LittleEndian)
          io.write_bytes(vz, IO::ByteFormat::LittleEndian)
          io.write_bytes(nx, IO::ByteFormat::LittleEndian)
          io.write_bytes(ny, IO::ByteFormat::LittleEndian)
          io.write_bytes(nz, IO::ByteFormat::LittleEndian)
          io.write_bytes(u, IO::ByteFormat::LittleEndian)
          io.write_bytes(v, IO::ByteFormat::LittleEndian)
        end

        # Index buffer
        mesh.indices.each do |idx|
          io.write_bytes(idx, IO::ByteFormat::LittleEndian)
        end

        io.to_slice
      end

      # Exports a single Mesh and Material to CBM2 format
      def self.export_cbm2(mesh : Mesh, material : Material? = nil) : Bytes
        model = Model.new(mesh.name)
        model.meshes << mesh
        model.materials << (material || Material.new("default"))
        model.recalculate_bounds
        export_cbm2(model)
      end

      # Exports complete Model to PS2 Citrine Binary Model (.cbm) v2 format
      # Preserves materials, sampler/alpha/unlit flags, vertex colors, and long texture paths backward-compatibly.
      def self.export_cbm2(model : Model) : Bytes
        io = IO::Memory.new
        has_long_tex = model.materials.any? { |m| m.texture_path.bytesize > 31 }
        hdr_flags = has_long_tex ? HDR_FLAG_LONG_TEX_TABLE : 0_u16

        # 1. Header: Magic "CBM2" (36 bytes)
        io.write("CBM2".to_slice)
        io.write_bytes(2_u16, IO::ByteFormat::LittleEndian) # Version 2
        io.write_bytes(model.materials.size.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.meshes.size.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(hdr_flags, IO::ByteFormat::LittleEndian)

        # Overall Model Bounding Box
        io.write_bytes(model.bounds.min_x, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.bounds.min_y, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.bounds.min_z, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.bounds.max_x, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.bounds.max_y, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.bounds.max_z, IO::ByteFormat::LittleEndian)

        # 2. Material Table (72 bytes per material)
        model.materials.each do |mat|
          # Name (32 bytes fixed)
          name_bytes = Bytes.new(32, 0_u8)
          nlen = ::Math.min(31, mat.name.bytesize)
          mat.name.to_slice[0, nlen].copy_to(name_bytes.to_unsafe, nlen) if nlen > 0
          io.write(name_bytes)

          # Texture path on disc (32 bytes fixed; writes basename fallback if > 31 bytes and appends full path in EOF table)
          tex_bytes = Bytes.new(32, 0_u8)
          is_long = mat.texture_path.bytesize > 31
          short_tex = is_long ? File.basename(mat.texture_path) : mat.texture_path
          tlen = ::Math.min(31, short_tex.bytesize)
          short_tex.to_slice[0, tlen].copy_to(tex_bytes.to_unsafe, tlen) if tlen > 0
          io.write(tex_bytes)

          # Diffuse RGBA tint (4 bytes)
          io.write_byte(mat.diffuse_color[0])
          io.write_byte(mat.diffuse_color[1])
          io.write_byte(mat.diffuse_color[2])
          io.write_byte(mat.diffuse_color[3])

          # Cull mode (1 byte), Blend mode (1 byte), Mat Flags (1 byte @ +70), Alpha Cutoff (1 byte @ +71)
          io.write_byte(mat.cull_mode)
          io.write_byte(mat.blend_mode)
          mflags = mat.pack_cbm2_flags(long_tex: is_long)
          io.write_byte(mflags)
          io.write_byte(mflags == 0_u8 && !mat.alpha_mask ? 0_u8 : mat.alpha_cutoff)
        end

        # 3. Meshes
        model.meshes.each do |mesh|
          vc = mesh.vertex_count
          has_colors = vc > 0 && mesh.colors.size >= vc * 4
          m_flags = has_colors ? MESH_FLAG_HAS_COLORS : 0_u16

          io.write_bytes(mesh.material_index.to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(m_flags, IO::ByteFormat::LittleEndian)
          io.write_bytes(vc.to_u32, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.indices.size.to_u32, IO::ByteFormat::LittleEndian)

          # Mesh Bounding Box (24 bytes)
          io.write_bytes(mesh.bounds.min_x, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.min_y, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.min_z, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.max_x, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.max_y, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.max_z, IO::ByteFormat::LittleEndian)

          # Interleaved Vertices (32 bytes each: pos xyz, norm xyz, uv)
          vc.times do |i|
            vx = mesh.vertices[i * 3]? || 0.0_f32
            vy = mesh.vertices[i * 3 + 1]? || 0.0_f32
            vz = mesh.vertices[i * 3 + 2]? || 0.0_f32
            nx = mesh.normals[i * 3]? || 0.0_f32
            ny = mesh.normals[i * 3 + 1]? || 1.0_f32
            nz = mesh.normals[i * 3 + 2]? || 0.0_f32
            u = mesh.texcoords[i * 2]? || 0.0_f32
            v = mesh.texcoords[i * 2 + 1]? || 0.0_f32

            io.write_bytes(vx, IO::ByteFormat::LittleEndian)
            io.write_bytes(vy, IO::ByteFormat::LittleEndian)
            io.write_bytes(vz, IO::ByteFormat::LittleEndian)
            io.write_bytes(nx, IO::ByteFormat::LittleEndian)
            io.write_bytes(ny, IO::ByteFormat::LittleEndian)
            io.write_bytes(nz, IO::ByteFormat::LittleEndian)
            io.write_bytes(u, IO::ByteFormat::LittleEndian)
            io.write_bytes(v, IO::ByteFormat::LittleEndian)
          end

          # Indices
          mesh.indices.each do |idx|
            io.write_bytes(idx, IO::ByteFormat::LittleEndian)
          end

          # Optional per-vertex RGBA8888 colors (`vc * 4` bytes) when `MESH_FLAG_HAS_COLORS` is set
          if has_colors
            io.write(mesh.colors.to_unsafe.to_slice(vc * 4))
          end
        end

        # 4. Optional trailing full-texture-path table when `HDR_FLAG_LONG_TEX_TABLE` is set
        if has_long_tex
          io.write("CTEX".to_slice)
          model.materials.each do |mat|
            p_slice = mat.texture_path.to_slice
            plen = ::Math.min(65535, p_slice.size)
            io.write_bytes(plen.to_u16, IO::ByteFormat::LittleEndian)
            io.write(p_slice[0, plen]) if plen > 0
          end
        end

        io.to_slice
      end

      # Reads a `.cbm` (`CBM2` or legacy `CBM1`) binary back into an `Importers::Model` (for probing & verification).
      def self.import_cbm(bytes : Bytes, name : String = "cbm_model") : Model
        model = Model.new(name)
        return model if bytes.size < 36
        magic = String.new(bytes[0, 4])

        if magic == "CBM1" && bytes.size >= 38
          vc = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[6, 4]).to_i
          ic = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[10, 4]).to_i
          m = Mesh.new(name, 0)
          m.bounds = BoundingBox.new(
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[14, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[18, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[22, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[26, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[30, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[34, 4])
          )
          off = 38
          vc.times do
            break if off + 32 > bytes.size
            m.vertices << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off, 4])
            m.vertices << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 4, 4])
            m.vertices << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 8, 4])
            m.normals << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 12, 4])
            m.normals << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 16, 4])
            m.normals << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 20, 4])
            m.texcoords << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 24, 4])
            m.texcoords << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 28, 4])
            off += 32
          end
          ic.times do
            break if off + 2 > bytes.size
            m.indices << IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off, 2])
            off += 2
          end
          model.materials << Material.new("default")
          model.meshes << m
          model.bounds = m.bounds
          return model
        end

        return model unless magic == "CBM2"
        mat_cnt = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2]).to_i
        mesh_cnt = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[8, 2]).to_i
        hdr_flags = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[10, 2])
        model.bounds = BoundingBox.new(
          IO::ByteFormat::LittleEndian.decode(Float32, bytes[12, 4]),
          IO::ByteFormat::LittleEndian.decode(Float32, bytes[16, 4]),
          IO::ByteFormat::LittleEndian.decode(Float32, bytes[20, 4]),
          IO::ByteFormat::LittleEndian.decode(Float32, bytes[24, 4]),
          IO::ByteFormat::LittleEndian.decode(Float32, bytes[28, 4]),
          IO::ByteFormat::LittleEndian.decode(Float32, bytes[32, 4])
        )

        off = 36
        mat_cnt.times do |mi|
          break if off + 72 > bytes.size
          n_end = 0
          while n_end < 32 && bytes[off + n_end] != 0_u8
            n_end += 1
          end
          t_end = 0
          while t_end < 32 && bytes[off + 32 + t_end] != 0_u8
            t_end += 1
          end
          mname = n_end > 0 ? String.new(bytes[off, n_end]) : "mat_#{mi}"
          tpath = t_end > 0 ? String.new(bytes[off + 32, t_end]) : ""
          mat = Material.new(
            name: mname,
            texture_path: tpath,
            diffuse_color: StaticArray[bytes[off + 64], bytes[off + 65], bytes[off + 66], bytes[off + 67]],
            cull_mode: bytes[off + 68],
            blend_mode: bytes[off + 69]
          )
          mat.unpack_cbm2_flags!(bytes[off + 70], bytes[off + 71])
          model.materials << mat
          off += 72
        end

        mesh_cnt.times do |mi|
          break if off + 36 > bytes.size
          mat_idx = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off, 2]).to_i
          m_flags = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 2, 2])
          vc = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[off + 4, 4]).to_i
          ic = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[off + 8, 4]).to_i
          m = Mesh.new("#{name}_#{mi}", mat_idx)
          m.bounds = BoundingBox.new(
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 12, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 16, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 20, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 24, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 28, 4]),
            IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 32, 4])
          )
          off += 36

          vc.times do
            break if off + 32 > bytes.size
            m.vertices << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off, 4])
            m.vertices << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 4, 4])
            m.vertices << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 8, 4])
            m.normals << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 12, 4])
            m.normals << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 16, 4])
            m.normals << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 20, 4])
            m.texcoords << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 24, 4])
            m.texcoords << IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 28, 4])
            off += 32
          end
          ic.times do
            break if off + 2 > bytes.size
            m.indices << IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off, 2])
            off += 2
          end
          if (m_flags & MESH_FLAG_HAS_COLORS) != 0 && off + vc * 4 <= bytes.size
            m.colors = Array(UInt8).new(vc * 4)
            (vc * 4).times { |ci| m.colors << bytes[off + ci] }
            off += vc * 4
          end
          model.meshes << m
        end

        if (hdr_flags & HDR_FLAG_LONG_TEX_TABLE) != 0 && off + 4 <= bytes.size && String.new(bytes[off, 4]) == "CTEX"
          off += 4
          model.materials.each do |mat|
            break if off + 2 > bytes.size
            plen = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off, 2]).to_i
            off += 2
            break if off + plen > bytes.size
            mat.texture_path = plen > 0 ? String.new(bytes[off, plen]) : ""
            off += plen
          end
        end

        model
      end

      # Subdivides triangles with any edge longer than `max_edge` recursively (up to `max_passes`),
      # eliminating large-polygon clipping/precision issues on PS2 GS close-up room walls and floors.
      def self.subdivide_large_triangles!(mesh : Mesh, max_edge : Float32 = 4.5_f32, max_passes : Int32 = 4) : Mesh
        return mesh if max_edge <= 0.1_f32 || mesh.indices.size < 3
        max_edge_sq = max_edge * max_edge

        max_passes.times do
          changed = false
          new_indices = Array(UInt16).new(mesh.indices.size)
          tri_cnt = mesh.indices.size // 3

          tri_cnt.times do |ti|
            i0 = mesh.indices[ti * 3].to_i
            i1 = mesh.indices[ti * 3 + 1].to_i
            i2 = mesh.indices[ti * 3 + 2].to_i

            d01 = edge_len_sq(mesh, i0, i1)
            d12 = edge_len_sq(mesh, i1, i2)
            d20 = edge_len_sq(mesh, i2, i0)
            longest = ::Math.max(d01, ::Math.max(d12, d20))

            if longest > max_edge_sq && mesh.vertex_count + 1 < 65530
              changed = true
              if d01 >= d12 && d01 >= d20
                mid = append_midpoint_vertex!(mesh, i0, i1)
                new_indices << i0.to_u16 << mid << i2.to_u16
                new_indices << mid << i1.to_u16 << i2.to_u16
              elsif d12 >= d01 && d12 >= d20
                mid = append_midpoint_vertex!(mesh, i1, i2)
                new_indices << i0.to_u16 << i1.to_u16 << mid
                new_indices << i0.to_u16 << mid << i2.to_u16
              else
                mid = append_midpoint_vertex!(mesh, i2, i0)
                new_indices << i0.to_u16 << i1.to_u16 << mid
                new_indices << mid << i1.to_u16 << i2.to_u16
              end
            else
              new_indices << i0.to_u16 << i1.to_u16 << i2.to_u16
            end
          end

          mesh.indices = new_indices
          break unless changed
        end
        mesh
      end

      def self.subdivide_model!(model : Model, max_edge : Float32 = 4.5_f32, max_passes : Int32 = 4) : Model
        model.meshes.each { |m| subdivide_large_triangles!(m, max_edge, max_passes) }
        model.recalculate_bounds
        model
      end

      # Replaces a dense micro-mesh (such as a tiny sub-centimeter knob, bolt, or handle) with a clean
      # 12-triangle axis-aligned box matching `src.bounds`, `src.material_index`, and average UV coordinates.
      def self.replace_with_bounds_box(src : Mesh) : Mesh
        b = src.bounds
        return src if b.max_x < b.min_x
        sx = ::Math.max(0.0005_f32, b.max_x - b.min_x)
        sy = ::Math.max(0.0005_f32, b.max_y - b.min_y)
        sz = ::Math.max(0.0005_f32, b.max_z - b.min_z)
        cx = (b.min_x + b.max_x) * 0.5_f32
        cy = (b.min_y + b.max_y) * 0.5_f32
        cz = (b.min_z + b.max_z) * 0.5_f32

        avg_u = 0.5_f32
        avg_v = 0.5_f32
        uv_cnt = src.texcoords.size // 2
        if uv_cnt > 0
          su = 0.0_f64
          sv = 0.0_f64
          uv_cnt.times do |i|
            su += src.texcoords[i * 2].to_f64
            sv += src.texcoords[i * 2 + 1].to_f64
          end
          avg_u = (su / uv_cnt.to_f64).to_f32
          avg_v = (sv / uv_cnt.to_f64).to_f32
        end

        box = create_box(sx, sy, sz, src.material_index, inward: false, subdiv: 1)
        box.name = src.name
        box.bounds = BoundingBox.new
        v_cnt = box.vertex_count
        v_cnt.times do |vi|
          px = box.vertices[vi * 3] + cx
          py = box.vertices[vi * 3 + 1] + cy
          pz = box.vertices[vi * 3 + 2] + cz
          box.vertices[vi * 3] = px
          box.vertices[vi * 3 + 1] = py
          box.vertices[vi * 3 + 2] = pz
          box.texcoords[vi * 2] = avg_u + (box.texcoords[vi * 2] - 0.5_f32) * 0.1_f32
          box.texcoords[vi * 2 + 1] = avg_v + (box.texcoords[vi * 2 + 1] - 0.5_f32) * 0.1_f32
          box.bounds.update(px, py, pz)
        end
        box
      end

      # Fast, UV-island & normal-octant preserving 3D vertex-clustering mesh simplifier.
      # Merges micro-bevel vertices that fall into the same `(gx, gy, gz, normal_octant, uv_bucket)` cell
      # across `grid_divisions` per longest bounding-box axis and strips collapsed degenerate triangles.
      def self.simplify_vertex_grid!(mesh : Mesh, grid_divisions : Int32 = 16) : Mesh
        t_cnt = mesh.triangle_count
        v_cnt = mesh.vertex_count
        return mesh if t_cnt <= 16 || v_cnt <= 12

        b = mesh.bounds
        return mesh if b.max_x < b.min_x
        span_x = b.max_x - b.min_x
        span_y = b.max_y - b.min_y
        span_z = b.max_z - b.min_z
        max_span = ::Math.max(span_x, ::Math.max(span_y, span_z))
        return mesh if max_span <= 0.00001_f32

        divs = grid_divisions.clamp(4, 128)
        cell = max_span / divs.to_f32
        inv_cell = 1.0_f32 / cell

        cluster_map = Hash(UInt64, Int32).new
        remap = Array(Int32).new(v_cnt, 0)
        acc_pos = [] of StaticArray(Float64, 3)
        acc_nrm = [] of StaticArray(Float64, 3)
        acc_uv = [] of StaticArray(Float64, 2)
        acc_cnt = [] of Int32

        v_cnt.times do |vi|
          vx = mesh.vertices[vi * 3]
          vy = mesh.vertices[vi * 3 + 1]
          vz = mesh.vertices[vi * 3 + 2]
          nx = mesh.normals[vi * 3]? || 0.0_f32
          ny = mesh.normals[vi * 3 + 1]? || 1.0_f32
          nz = mesh.normals[vi * 3 + 2]? || 0.0_f32
          tu = mesh.texcoords[vi * 2]? || 0.0_f32
          tv = mesh.texcoords[vi * 2 + 1]? || 0.0_f32

          qx = ((vx - b.min_x) * inv_cell).round.to_i.clamp(0, 511).to_u64
          qy = ((vy - b.min_y) * inv_cell).round.to_i.clamp(0, 511).to_u64
          qz = ((vz - b.min_z) * inv_cell).round.to_i.clamp(0, 511).to_u64
          # Preserve hard shading creases by bucketing normal octant + dominant axis (24 buckets)
          ax = nx.abs >= ny.abs && nx.abs >= nz.abs ? 0_u64 : (ny.abs >= nz.abs ? 1_u64 : 2_u64)
          noct = ((nx >= 0.0_f32 ? 1_u64 : 0_u64) |
                  (ny >= 0.0_f32 ? 2_u64 : 0_u64) |
                  (nz >= 0.0_f32 ? 4_u64 : 0_u64) |
                  (ax << 3))
          qu = ((tu * 8.0_f32).round.to_i & 0x7F).to_u64
          qv = ((tv * 8.0_f32).round.to_i & 0x7F).to_u64

          key = qx | (qy << 9) | (qz << 18) | (noct << 27) | (qu << 33) | (qv << 40)
          cid = cluster_map[key]?
          if cid.nil?
            cid = acc_cnt.size
            break if cid >= 65_000
            cluster_map[key] = cid
            acc_pos << StaticArray[vx.to_f64, vy.to_f64, vz.to_f64]
            acc_nrm << StaticArray[nx.to_f64, ny.to_f64, nz.to_f64]
            acc_uv << StaticArray[tu.to_f64, tv.to_f64]
            acc_cnt << 1
          else
            p = acc_pos[cid]
            acc_pos[cid] = StaticArray[p[0] + vx.to_f64, p[1] + vy.to_f64, p[2] + vz.to_f64]
            n = acc_nrm[cid]
            acc_nrm[cid] = StaticArray[n[0] + nx.to_f64, n[1] + ny.to_f64, n[2] + nz.to_f64]
            uv = acc_uv[cid]
            acc_uv[cid] = StaticArray[uv[0] + tu.to_f64, uv[1] + tv.to_f64]
            acc_cnt[cid] += 1
          end
          remap[vi] = cid
        end

        return mesh if acc_cnt.size >= v_cnt || acc_cnt.empty?

        new_idx = [] of UInt16
        t_cnt.times do |ti|
          i0 = remap[mesh.indices[ti * 3].to_i]
          i1 = remap[mesh.indices[ti * 3 + 1].to_i]
          i2 = remap[mesh.indices[ti * 3 + 2].to_i]
          next if i0 == i1 || i1 == i2 || i0 == i2
          new_idx << i0.to_u16 << i1.to_u16 << i2.to_u16
        end
        return mesh if new_idx.empty?

        new_v = Array(Float32).new(acc_cnt.size * 3)
        new_n = Array(Float32).new(acc_cnt.size * 3)
        new_uv = Array(Float32).new(acc_cnt.size * 2)
        new_b = BoundingBox.new

        acc_cnt.size.times do |ci|
          inv_n = 1.0_f64 / acc_cnt[ci].to_f64
          px = (acc_pos[ci][0] * inv_n).to_f32
          py = (acc_pos[ci][1] * inv_n).to_f32
          pz = (acc_pos[ci][2] * inv_n).to_f32
          nx = (acc_nrm[ci][0] * inv_n).to_f32
          ny = (acc_nrm[ci][1] * inv_n).to_f32
          nz = (acc_nrm[ci][2] * inv_n).to_f32
          nlen = ::Math.sqrt((nx * nx + ny * ny + nz * nz).to_f64).to_f32
          if nlen > 0.0001_f32
            nx /= nlen
            ny /= nlen
            nz /= nlen
          end
          new_v << px << py << pz
          new_n << nx << ny << nz
          new_uv << (acc_uv[ci][0] * inv_n).to_f32 << (acc_uv[ci][1] * inv_n).to_f32
          new_b.update(px, py, pz)
        end

        mesh.vertices = new_v
        mesh.normals = new_n
        mesh.texcoords = new_uv
        mesh.colors.clear
        mesh.indices = new_idx
        mesh.bounds = new_b
        mesh
      end

      # Builds a subdivided XY quad centered at the origin facing +Z (`size_x` x `size_y`).
      def self.create_subdivided_quad(
        size_x : Float32,
        size_y : Float32,
        subdiv_x : Int32 = 4,
        subdiv_y : Int32 = 4,
        mat_idx : Int32 = 0,
        uv_scale_x : Float32 = 1.0_f32,
        uv_scale_y : Float32 = 1.0_f32,
      ) : Mesh
        sx = ::Math.max(1, subdiv_x)
        sy = ::Math.max(1, subdiv_y)
        mesh = Mesh.new("quad", mat_idx)
        hx = size_x * 0.5_f32
        hy = size_y * 0.5_f32

        (0..sy).each do |iy|
          fy = iy.to_f32 / sy.to_f32
          py = hy - fy * size_y
          (0..sx).each do |ix|
            fx = ix.to_f32 / sx.to_f32
            px = -hx + fx * size_x
            mesh.vertices << px << py << 0.0_f32
            mesh.normals << 0.0_f32 << 0.0_f32 << 1.0_f32
            mesh.texcoords << (fx * uv_scale_x) << (fy * uv_scale_y)
            mesh.bounds.update(px, py, 0.0_f32)
          end
        end

        cols = sx + 1
        sy.times do |iy|
          sx.times do |ix|
            tl = (iy * cols + ix).to_u16
            tr = (tl + 1_u16)
            bl = ((iy + 1) * cols + ix).to_u16
            br = (bl + 1_u16)
            mesh.indices << tl << bl << tr
            mesh.indices << tr << bl << br
          end
        end
        mesh
      end

      # Builds a subdivided 3D box centered at the origin (`sx` x `sy` x `sz`).
      def self.create_box(
        sx : Float32,
        sy : Float32,
        sz : Float32,
        mat_idx : Int32 = 0,
        inward : Bool = false,
        subdiv : Int32 = 1,
      ) : Mesh
        mesh = Mesh.new("box", mat_idx)
        hx = sx * 0.5_f32
        hy = sy * 0.5_f32
        hz = sz * 0.5_f32

        faces = [
          # +Z, -Z, +X, -X, +Y, -Y: {origin, right_vec, down_vec, normal}
          { {-hx, hy, hz}, {sx, 0.0_f32, 0.0_f32}, {0.0_f32, -sy, 0.0_f32}, {0.0_f32, 0.0_f32, 1.0_f32} },
          { {hx, hy, -hz}, {-sx, 0.0_f32, 0.0_f32}, {0.0_f32, -sy, 0.0_f32}, {0.0_f32, 0.0_f32, -1.0_f32} },
          { {hx, hy, hz}, {0.0_f32, 0.0_f32, -sz}, {0.0_f32, -sy, 0.0_f32}, {1.0_f32, 0.0_f32, 0.0_f32} },
          { {-hx, hy, -hz}, {0.0_f32, 0.0_f32, sz}, {0.0_f32, -sy, 0.0_f32}, {-1.0_f32, 0.0_f32, 0.0_f32} },
          { {-hx, hy, -hz}, {sx, 0.0_f32, 0.0_f32}, {0.0_f32, 0.0_f32, sz}, {0.0_f32, 1.0_f32, 0.0_f32} },
          { {-hx, -hy, hz}, {sx, 0.0_f32, 0.0_f32}, {0.0_f32, 0.0_f32, -sz}, {0.0_f32, -1.0_f32, 0.0_f32} },
        ]

        sd = ::Math.max(1, subdiv)
        cols = sd + 1
        in_pop = inward ? ::Math.min(0.005_f32, ::Math.min(sx, ::Math.min(sy, sz)) * 0.0015_f32) : 0.0_f32
        faces.each do |(org, rvec, dvec, nrm)|
          base_v = mesh.vertex_count.to_u16
          (0..sd).each do |iy|
            fy = iy.to_f32 / sd.to_f32
            (0..sd).each do |ix|
              fx = ix.to_f32 / sd.to_f32
              px = org[0] + rvec[0] * fx + dvec[0] * fy - nrm[0] * in_pop
              py = org[1] + rvec[1] * fx + dvec[1] * fy - nrm[1] * in_pop
              pz = org[2] + rvec[2] * fx + dvec[2] * fy - nrm[2] * in_pop
              mesh.vertices << px << py << pz
              ns = inward ? -1.0_f32 : 1.0_f32
              mesh.normals << (nrm[0] * ns) << (nrm[1] * ns) << (nrm[2] * ns)
              mesh.texcoords << fx << fy
              mesh.bounds.update(px, py, pz)
            end
          end

          sd.times do |iy|
            sd.times do |ix|
              tl = base_v + (iy * cols + ix).to_u16
              tr = tl + 1_u16
              bl = base_v + ((iy + 1) * cols + ix).to_u16
              br = bl + 1_u16
              if inward
                mesh.indices << tl << tr << bl
                mesh.indices << tr << br << bl
              else
                mesh.indices << tl << bl << tr
                mesh.indices << tr << bl << br
              end
            end
          end
        end
        mesh
      end

      # Builds a UV sphere (also usable inverted as an equirectangular panorama sky-dome!).
      def self.create_uv_sphere(
        radius : Float32,
        rings : Int32 = 12,
        sectors : Int32 = 20,
        mat_idx : Int32 = 0,
        inward : Bool = false,
      ) : Mesh
        mesh = Mesh.new("sphere", mat_idx)
        rn = ::Math.max(4, rings)
        sc = ::Math.max(6, sectors)

        (0..rn).each do |ir|
          v = ir.to_f32 / rn.to_f32
          phi = v * ::Math::PI.to_f32
          sin_p = ::Math.sin(phi.to_f64).to_f32
          cos_p = ::Math.cos(phi.to_f64).to_f32

          (0..sc).each do |is|
            u = is.to_f32 / sc.to_f32
            theta = u * 2.0_f32 * ::Math::PI.to_f32
            nx = sin_p * ::Math.cos(theta.to_f64).to_f32
            ny = cos_p
            nz = sin_p * ::Math.sin(theta.to_f64).to_f32
            px = nx * radius
            py = ny * radius
            pz = nz * radius

            ns = inward ? -1.0_f32 : 1.0_f32
            mesh.vertices << px << py << pz
            mesh.normals << (nx * ns) << (ny * ns) << (nz * ns)
            mesh.texcoords << u << v
            mesh.bounds.update(px, py, pz)
          end
        end

        cols = sc + 1
        rn.times do |ir|
          sc.times do |is|
            tl = (ir * cols + is).to_u16
            tr = tl + 1_u16
            bl = ((ir + 1) * cols + is).to_u16
            br = bl + 1_u16
            if inward
              mesh.indices << tl << tr << bl
              mesh.indices << tr << br << bl
            else
              mesh.indices << tl << bl << tr
              mesh.indices << tr << bl << br
            end
          end
        end
        mesh
      end

      # Applies a 2D material UV scale + offset (`u' = u * sx + ox`, `v' = v * sy + oy`)
      # and normalizes whole-mesh integer wrap offsets so mirrored scales like `(-1, 1)` stay in `[0..1]`.
      def self.apply_uv_transform!(
        mesh : Mesh,
        scale_x : Float32,
        scale_y : Float32,
        offset_x : Float32 = 0.0_f32,
        offset_y : Float32 = 0.0_f32,
      ) : Mesh
        vc = mesh.vertex_count
        return mesh if vc <= 0 || mesh.texcoords.size < vc * 2

        min_u = Float32::MAX
        min_v = Float32::MAX
        vc.times do |i|
          u = mesh.texcoords[i * 2] * scale_x + offset_x
          v = mesh.texcoords[i * 2 + 1] * scale_y + offset_y
          mesh.texcoords[i * 2] = u
          mesh.texcoords[i * 2 + 1] = v
          min_u = u if u < min_u
          min_v = v if v < min_v
        end

        shift_u = -min_u.floor
        shift_v = -min_v.floor
        if shift_u != 0.0_f32 || shift_v != 0.0_f32
          vc.times do |i|
            mesh.texcoords[i * 2] += shift_u
            mesh.texcoords[i * 2 + 1] += shift_v
          end
        end
        mesh
      end

      # Projects world-space (or local-space) triplanar UVs onto `mesh` matching Godot 4's
      # `StandardMaterial3D` `uv1_triplanar` / `uv1_world_triplanar` shader, re-basing each
      # triangle's integer UV cell into `[0..span]` for full PS2 GS STQ precision across large floors.
      def self.apply_triplanar_uvs!(
        mesh : Mesh,
        world_mat : StaticArray(Float32, 16),
        world_space : Bool = true,
        scale : Tuple(Float32, Float32, Float32) = {1.0_f32, 1.0_f32, 1.0_f32},
        offset : Tuple(Float32, Float32, Float32) = {0.0_f32, 0.0_f32, 0.0_f32},
      ) : Mesh
        tri_cnt = mesh.indices.size // 3
        return mesh if tri_cnt <= 0

        out_v = Array(Float32).new(tri_cnt * 9)
        out_n = Array(Float32).new(tri_cnt * 9)
        out_uv = Array(Float32).new(tri_cnt * 6)
        out_idx = Array(UInt16).new(tri_cnt * 3)
        sx, sy, sz = scale
        ox, oy, oz = offset

        tri_cnt.times do |ti|
          break if (out_v.size // 3) + 3 > 65000
          i0 = mesh.indices[ti * 3].to_i
          i1 = mesh.indices[ti * 3 + 1].to_i
          i2 = mesh.indices[ti * 3 + 2].to_i
          idxs = StaticArray[i0, i1, i2]

          # Determine dominant normal axis for this triangle
          anx = 0.0_f32
          any_v = 0.0_f32
          anz = 0.0_f32
          3.times do |k|
            vi = idxs[k]
            nx = mesh.normals[vi * 3]? || 0.0_f32
            ny = mesh.normals[vi * 3 + 1]? || 1.0_f32
            nz = mesh.normals[vi * 3 + 2]? || 0.0_f32
            if world_space
              wnx = world_mat[0] * nx + world_mat[4] * ny + world_mat[8] * nz
              wny = world_mat[1] * nx + world_mat[5] * ny + world_mat[9] * nz
              wnz = world_mat[2] * nx + world_mat[6] * ny + world_mat[10] * nz
              anx += wnx.abs
              any_v += wny.abs
              anz += wnz.abs
            else
              anx += nx.abs
              any_v += ny.abs
              anz += nz.abs
            end
          end

          axis = if any_v >= anx && any_v >= anz
                   1 # Y-dominant (floor / ceiling): sample XZ
                 elsif anz >= anx
                   2 # Z-dominant: sample XY
                 else
                   0 # X-dominant: sample (-Z, Y)
                 end

          us = StaticArray[0.0_f32, 0.0_f32, 0.0_f32]
          vs = StaticArray[0.0_f32, 0.0_f32, 0.0_f32]
          3.times do |k|
            vi = idxs[k]
            vx = mesh.vertices[vi * 3]
            vy = mesh.vertices[vi * 3 + 1]
            vz = mesh.vertices[vi * 3 + 2]
            px, py, pz = if world_space
                           {
                             world_mat[0] * vx + world_mat[4] * vy + world_mat[8] * vz + world_mat[12],
                             world_mat[1] * vx + world_mat[5] * vy + world_mat[9] * vz + world_mat[13],
                             world_mat[2] * vx + world_mat[6] * vy + world_mat[10] * vz + world_mat[14],
                           }
                         else
                           {vx, vy, vz}
                         end
            tpx = px * sx + ox
            tpy = -(py * sy + oy)
            tpz = pz * sz + oz

            case axis
            when 1
              us[k] = tpx
              vs[k] = tpz
            when 2
              us[k] = tpx
              vs[k] = tpy
            else
              us[k] = -tpz
              vs[k] = tpy
            end
          end

          min_u = ::Math.min(us[0], ::Math.min(us[1], us[2])).floor
          min_v = ::Math.min(vs[0], ::Math.min(vs[1], vs[2])).floor

          3.times do |k|
            vi = idxs[k]
            new_vi = (out_v.size // 3).to_u16
            out_v << mesh.vertices[vi * 3] << mesh.vertices[vi * 3 + 1] << mesh.vertices[vi * 3 + 2]
            out_n << (mesh.normals[vi * 3]? || 0.0_f32) << (mesh.normals[vi * 3 + 1]? || 1.0_f32) << (mesh.normals[vi * 3 + 2]? || 0.0_f32)
            out_uv << (us[k] - min_u) << (vs[k] - min_v)
            out_idx << new_vi
          end
        end

        mesh.vertices = out_v
        mesh.normals = out_n
        mesh.texcoords = out_uv
        mesh.indices = out_idx
        mesh
      end

      # Builds 6 subdivided inward-facing cubemap skybox meshes (`0:-X, 1:+X, 2:+Z, 3:-Z, 4:+Y, 5:-Y`)
      # with half-texel seam-inset UVs matching `TextureConditioner.bake_equirectangular_cubemap_cbts`.
      def self.create_skybox_cubemap_meshes(
        half_extent : Float32,
        face_mat_indices : StaticArray(Int32, 6),
        subdiv : Int32 = 6,
        face_tex_dim : Int32 = 256,
      ) : Array(Mesh)
        sd = ::Math.max(2, subdiv)
        cols = sd + 1
        eps = 0.5_f32 / ::Math.max(16, face_tex_dim).to_f32
        uv_span = 1.0_f32 - 2.0_f32 * eps
        h = half_extent

        out = Array(Mesh).new(6)
        6.times do |face|
          m = Mesh.new("sky_face_#{face}", face_mat_indices[face])
          (0..sd).each do |iy|
            fy = iy.to_f32 / sd.to_f32
            t = 1.0_f32 - 2.0_f32 * fy
            v = eps + fy * uv_span
            (0..sd).each do |ix|
              fx = ix.to_f32 / sd.to_f32
              s = 2.0_f32 * fx - 1.0_f32
              u = eps + fx * uv_span

              dx, dy, dz, nx, ny, nz = case face
                                       when 0 then {-0.995_f32, t * 1.005_f32, -s * 1.005_f32, 1.0_f32, 0.0_f32, 0.0_f32}  # Front (-X, popped slightly inward with YZ overlap)
                                       when 1 then {0.995_f32, t * 1.005_f32, s * 1.005_f32, -1.0_f32, 0.0_f32, 0.0_f32}   # Back  (+X)
                                       when 2 then {-s * 1.005_f32, t * 1.005_f32, 0.995_f32, 0.0_f32, 0.0_f32, -1.0_f32}  # Left  (+Z)
                                       when 3 then {s * 1.005_f32, t * 1.005_f32, -0.995_f32, 0.0_f32, 0.0_f32, 1.0_f32}   # Right (-Z)
                                       when 4 then {t * 1.012_f32, 0.990_f32, -s * 1.012_f32, 0.0_f32, -1.0_f32, 0.0_f32}  # Top   (+Y, tucked slightly lower with XZ overlap so roof seams never show)
                                       else        {-t * 1.012_f32, -0.990_f32, -s * 1.012_f32, 0.0_f32, 1.0_f32, 0.0_f32} # Bottom(-Y)
                                       end

              px = dx * h
              py = dy * h
              pz = dz * h
              m.vertices << px << py << pz
              m.normals << nx << ny << nz
              m.texcoords << u << v
              m.bounds.update(px, py, pz)
            end
          end

          sd.times do |iy|
            sd.times do |ix|
              tl = (iy * cols + ix).to_u16
              tr = tl + 1_u16
              bl = ((iy + 1) * cols + ix).to_u16
              br = bl + 1_u16
              m.indices << tl << bl << tr
              m.indices << tr << bl << br
            end
          end
          out << m
        end
        out
      end

      # Transforms `src` by column-major 4x4 `mat` and appends into `dst` (returns false if 16-bit vertex budget exceeded).
      def self.transform_and_append!(
        dst : Mesh,
        src : Mesh,
        mat : StaticArray(Float32, 16),
      ) : Bool
        v_cnt = src.vertex_count
        return true if v_cnt == 0
        return false if dst.vertex_count + v_cnt > 65000

        # Compute cofactor matrix (adjugate = transpose of cofactors) for exact inverse-transpose normal transform
        c00 = mat[5] * mat[10] - mat[9] * mat[6]
        c01 = -(mat[1] * mat[10] - mat[9] * mat[2])
        c02 = mat[1] * mat[6] - mat[5] * mat[2]
        c10 = -(mat[4] * mat[10] - mat[8] * mat[6])
        c11 = mat[0] * mat[10] - mat[8] * mat[2]
        c12 = -(mat[0] * mat[6] - mat[4] * mat[2])
        c20 = mat[4] * mat[9] - mat[8] * mat[5]
        c21 = -(mat[0] * mat[9] - mat[8] * mat[1])
        c22 = mat[0] * mat[5] - mat[4] * mat[1]

        det = mat[0] * c00 + mat[4] * c01 + mat[8] * c02
        flip_winding = det < 0.0_f32
        use_cofactor = det.abs > 1.0e-8_f32
        src_has_colors = src.colors.size >= v_cnt * 4
        dst_had_colors = dst.colors.size >= dst.vertex_count * 4 && dst.vertex_count > 0
        if src_has_colors && !dst_had_colors && dst.vertex_count > 0
          (dst.vertex_count * 4 - dst.colors.size).times { dst.colors << 255_u8 }
        end

        base_v = dst.vertex_count.to_u16
        v_cnt.times do |i|
          vx = src.vertices[i * 3]
          vy = src.vertices[i * 3 + 1]
          vz = src.vertices[i * 3 + 2]
          wx = mat[0] * vx + mat[4] * vy + mat[8] * vz + mat[12]
          wy = mat[1] * vx + mat[5] * vy + mat[9] * vz + mat[13]
          wz = mat[2] * vx + mat[6] * vy + mat[10] * vz + mat[14]

          nx = src.normals[i * 3]? || 0.0_f32
          ny = src.normals[i * 3 + 1]? || 1.0_f32
          nz = src.normals[i * 3 + 2]? || 0.0_f32
          wnx, wny, wnz = if use_cofactor
                            s_sign = det < 0.0_f32 ? -1.0_f32 : 1.0_f32
                            {
                              (c00 * nx + c10 * ny + c20 * nz) * s_sign,
                              (c01 * nx + c11 * ny + c21 * nz) * s_sign,
                              (c02 * nx + c12 * ny + c22 * nz) * s_sign,
                            }
                          else
                            {
                              mat[0] * nx + mat[4] * ny + mat[8] * nz,
                              mat[1] * nx + mat[5] * ny + mat[9] * nz,
                              mat[2] * nx + mat[6] * ny + mat[10] * nz,
                            }
                          end
          nlen = ::Math.sqrt((wnx * wnx + wny * wny + wnz * wnz).to_f64).to_f32
          if nlen > 0.0001_f32
            wnx /= nlen
            wny /= nlen
            wnz /= nlen
          end

          u = src.texcoords[i * 2]? || 0.0_f32
          v = src.texcoords[i * 2 + 1]? || 0.0_f32

          dst.vertices << wx << wy << wz
          dst.normals << wnx << wny << wnz
          dst.texcoords << u << v
          if src_has_colors
            dst.colors << src.colors[i * 4] << src.colors[i * 4 + 1] << src.colors[i * 4 + 2] << src.colors[i * 4 + 3]
          elsif dst_had_colors
            dst.colors << 255_u8 << 255_u8 << 255_u8 << 255_u8
          end
          dst.bounds.update(wx, wy, wz)
        end

        tri_cnt = src.indices.size // 3
        tri_cnt.times do |ti|
          i0 = base_v + src.indices[ti * 3]
          i1 = base_v + src.indices[ti * 3 + 1]
          i2 = base_v + src.indices[ti * 3 + 2]
          if flip_winding
            dst.indices << i0 << i2 << i1
          else
            dst.indices << i0 << i1 << i2
          end
        end
        true
      end

      private def self.edge_len_sq(mesh : Mesh, a : Int32, b : Int32) : Float32
        dx = mesh.vertices[a * 3] - mesh.vertices[b * 3]
        dy = mesh.vertices[a * 3 + 1] - mesh.vertices[b * 3 + 1]
        dz = mesh.vertices[a * 3 + 2] - mesh.vertices[b * 3 + 2]
        dx * dx + dy * dy + dz * dz
      end

      private def self.append_midpoint_vertex!(mesh : Mesh, a : Int32, b : Int32) : UInt16
        mx = (mesh.vertices[a * 3] + mesh.vertices[b * 3]) * 0.5_f32
        my = (mesh.vertices[a * 3 + 1] + mesh.vertices[b * 3 + 1]) * 0.5_f32
        mz = (mesh.vertices[a * 3 + 2] + mesh.vertices[b * 3 + 2]) * 0.5_f32

        nx = ((mesh.normals[a * 3]? || 0.0_f32) + (mesh.normals[b * 3]? || 0.0_f32)) * 0.5_f32
        ny = ((mesh.normals[a * 3 + 1]? || 1.0_f32) + (mesh.normals[b * 3 + 1]? || 1.0_f32)) * 0.5_f32
        nz = ((mesh.normals[a * 3 + 2]? || 0.0_f32) + (mesh.normals[b * 3 + 2]? || 0.0_f32)) * 0.5_f32

        mu = ((mesh.texcoords[a * 2]? || 0.0_f32) + (mesh.texcoords[b * 2]? || 0.0_f32)) * 0.5_f32
        mv = ((mesh.texcoords[a * 2 + 1]? || 0.0_f32) + (mesh.texcoords[b * 2 + 1]? || 0.0_f32)) * 0.5_f32

        idx = mesh.vertex_count.to_u16
        has_colors = mesh.colors.size >= mesh.vertex_count * 4 && mesh.vertex_count > 0
        mesh.vertices << mx << my << mz
        mesh.normals << nx << ny << nz
        mesh.texcoords << mu << mv
        if has_colors
          4.times do |c|
            mesh.colors << ((mesh.colors[a * 4 + c].to_i + mesh.colors[b * 4 + c].to_i) >> 1).to_u8
          end
        end
        mesh.bounds.update(mx, my, mz)
        idx
      end
    end
  end
end
