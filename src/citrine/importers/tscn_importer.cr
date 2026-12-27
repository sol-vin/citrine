require "base64"
require "./mesh_importer"
require "./collision_baker"

module Citrine
  module Importers
    # Generic text scene & resource parser for Godot 4 `.tscn` / `.tres` files.
    # Extracts external resource links, sub-resources, binary `ArrayMesh` surfaces (both Float32
    # and `ARRAY_FLAG_COMPRESS_ATTRIBUTES` UNORM16 + `uv_scale` formats), `MultiMesh` instance
    # transform buffers, `Curve3D` Bezier paths, `ConcavePolygonShape3D` triangle soups, and
    # hierarchical `Node3D` world transforms.
    module TscnImporter
      ARRAY_FORMAT_VERTEX            = 1_u64 << 0
      ARRAY_FORMAT_NORMAL            = 1_u64 << 1
      ARRAY_FORMAT_TANGENT           = 1_u64 << 2
      ARRAY_FORMAT_COLOR             = 1_u64 << 3
      ARRAY_FORMAT_TEX_UV            = 1_u64 << 4
      ARRAY_FORMAT_TEX_UV2           = 1_u64 << 5
      ARRAY_FORMAT_INDEX             = 1_u64 << 12
      ARRAY_FLAG_COMPRESS_ATTRIBUTES = 1_u64 << 29

      record ExtResource,
        id : String,
        type : String,
        path : String

      class SubResource
        property id : String
        property type : String
        property props : Hash(String, String)

        def initialize(@id : String, @type : String)
          @props = Hash(String, String).new
        end
      end

      class SceneNode
        property name : String
        property type : String
        property parent : String
        property instance_ext_id : String?
        property props : Hash(String, String)

        def initialize(@name : String, @type : String, @parent : String = "", @instance_ext_id : String? = nil)
          @props = Hash(String, String).new
        end

        def full_path : String
          if @parent.empty?
            ""
          elsif @parent == "."
            @name
          else
            "#{@parent}/#{@name}"
          end
        end
      end

      record Connection,
        signal_name : String,
        from_path : String,
        to_path : String,
        method_name : String

      class SceneDocument
        property ext_resources : Hash(String, ExtResource)
        property sub_resources : Hash(String, SubResource)
        property nodes : Array(SceneNode)
        property connections : Array(Connection)
        property resource_props : Hash(String, String) # For `.tres` [resource] section

        def initialize
          @ext_resources = Hash(String, ExtResource).new
          @sub_resources = Hash(String, SubResource).new
          @nodes = [] of SceneNode
          @connections = [] of Connection
          @resource_props = Hash(String, String).new
        end

        def find_node(path : String) : SceneNode?
          return @nodes.first? if path == "." || path.empty?
          if exact = @nodes.find { |n| n.full_path == path }
            return exact
          end
          if path.starts_with?("Room/")
            stripped = path[5..-1]
            if rel = @nodes.find { |n| n.full_path == stripped }
              return rel
            end
          end
          @nodes.find { |n| n.name == path }
        end

        # Computes column-major 4x4 world matrix for a node by walking up `parent` chain.
        def world_transform(node : SceneNode) : StaticArray(Float32, 16)
          chain = [node]
          cur = node
          depth = 0
          while !cur.parent.empty? && cur.parent != "." && depth < 16
            pnode = @nodes.find { |n| n.full_path == cur.parent }
            break unless pnode
            chain << pnode
            cur = pnode
            depth += 1
          end

          mat = TscnImporter.identity_mat4
          chain.reverse_each do |nd|
            local_m = TscnImporter.node_local_mat4(nd)
            mat = TscnImporter.mul_mat4(mat, local_m)
          end
          mat
        end
      end

      def self.parse_file(path : String) : SceneDocument
        parse(File.read(path))
      end

      def self.parse(content : String) : SceneDocument
        doc = SceneDocument.new
        current_target : Hash(String, String)? = nil

        lines = content.lines
        i = 0
        n = lines.size
        while i < n
          raw_line = lines[i]
          stripped = raw_line.strip
          if stripped.empty? || stripped.starts_with?(";")
            i += 1
            next
          end

          if stripped.starts_with?("[") && stripped.ends_with?("]")
            header = stripped[1...-1]
            attrs = parse_header_attrs(header)
            tag = header.split(/\s+/, 2).first

            case tag
            when "ext_resource"
              eid = attrs["id"]? || ""
              etype = attrs["type"]? || ""
              epath = attrs["path"]? || ""
              doc.ext_resources[eid] = ExtResource.new(eid, etype, epath) unless eid.empty?
              current_target = nil
            when "sub_resource"
              sid = attrs["id"]? || ""
              stype = attrs["type"]? || ""
              sr = SubResource.new(sid, stype)
              doc.sub_resources[sid] = sr unless sid.empty?
              current_target = sr.props
            when "node"
              nname = attrs["name"]? || "Node"
              ntype = attrs["type"]? || "Node"
              nparent = attrs["parent"]? || ""
              inst_id : String? = nil
              if inst_raw = attrs["instance"]?
                if md = inst_raw.match(/ExtResource\("([^"]+)"\)/)
                  inst_id = md[1]
                end
              end
              snode = SceneNode.new(nname, ntype, nparent, inst_id)
              doc.nodes << snode
              current_target = snode.props
            when "connection"
              doc.connections << Connection.new(
                attrs["signal"]? || "",
                attrs["from"]? || "",
                attrs["to"]? || "",
                attrs["method"]? || ""
              )
              current_target = nil
            when "resource"
              current_target = doc.resource_props
            else
              current_target = nil
            end
            i += 1
            next
          end

          if (target = current_target) && (eq_idx = raw_line.index('='))
            key = raw_line[0...eq_idx].strip
            val_buf = IO::Memory.new
            rhs = raw_line[(eq_idx + 1)..-1].strip
            val_buf << rhs

            # Accumulate multi-line strings, arrays, or dictionaries until delimiters balance
            while !balanced_value?(val_buf.to_s) && (i + 1) < n
              i += 1
              val_buf << "\n" << lines[i]
            end

            target[key] = val_buf.to_s
          end
          i += 1
        end

        doc
      end

      private def self.parse_header_attrs(header : String) : Hash(String, String)
        res = Hash(String, String).new
        header.scan(/([A-Za-z0-9_]+)=("([^"\\]|\\.)*"|[^\s\]]+)/) do |md|
          k = md[1]
          v = md[2]
          if v.starts_with?('"') && v.ends_with?('"') && v.size >= 2
            v = v[1...-1].gsub("\\\"", "\"")
          end
          res[k] = v
        end
        res
      end

      private def self.balanced_value?(s : String) : Bool
        in_str = false
        esc = false
        parens = 0
        brackets = 0
        braces = 0

        s.each_char do |ch|
          if esc
            esc = false
            next
          end
          if ch == '\\' && in_str
            esc = true
            next
          end
          if ch == '"'
            in_str = !in_str
            next
          end
          next if in_str

          case ch
          when '(' then parens += 1
          when ')' then parens -= 1
          when '[' then brackets += 1
          when ']' then brackets -= 1
          when '{' then braces += 1
          when '}' then braces -= 1
          end
        end

        !in_str && parens <= 0 && brackets <= 0 && braces <= 0
      end

      # -----------------------------------------------------------------------
      # Value & Transform Helpers
      # -----------------------------------------------------------------------

      def self.identity_mat4 : StaticArray(Float32, 16)
        StaticArray[
          1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32,
          0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32,
          0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32,
          0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
        ]
      end

      def self.mul_mat4(a : StaticArray(Float32, 16), b : StaticArray(Float32, 16)) : StaticArray(Float32, 16)
        res = StaticArray(Float32, 16).new(0.0_f32)
        4.times do |col|
          4.times do |row|
            sum = 0.0_f32
            4.times do |k|
              sum += a[k * 4 + row] * b[col * 4 + k]
            end
            res[col * 4 + row] = sum
          end
        end
        res
      end

      def self.parse_floats_inside(expr : String) : Array(Float32)
        open_p = expr.index('(')
        close_p = expr.rindex(')')
        body = (open_p && close_p && close_p > open_p) ? expr[(open_p + 1)...close_p] : expr
        body.split(',').compact_map(&.strip.to_f32?)
      end

      def self.parse_vec3(expr : String?, default : Tuple(Float32, Float32, Float32) = {0.0_f32, 0.0_f32, 0.0_f32}) : Tuple(Float32, Float32, Float32)
        return default unless expr
        vals = parse_floats_inside(expr)
        vals.size >= 3 ? {vals[0], vals[1], vals[2]} : default
      end

      def self.parse_vec2(expr : String?, default : Tuple(Float32, Float32) = {0.0_f32, 0.0_f32}) : Tuple(Float32, Float32)
        return default unless expr
        vals = parse_floats_inside(expr)
        vals.size >= 2 ? {vals[0], vals[1]} : default
      end

      def self.parse_color(expr : String?, default : StaticArray(UInt8, 4) = StaticArray[255_u8, 255_u8, 255_u8, 255_u8]) : StaticArray(UInt8, 4)
        return default unless expr
        vals = parse_floats_inside(expr)
        return default if vals.size < 3
        r = (vals[0] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
        g = (vals[1] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
        b = (vals[2] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
        a = vals.size >= 4 ? (vals[3] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8 : 255_u8
        StaticArray[r, g, b, a]
      end

      # Converts Godot 4 `.tscn` `Transform3D(xx, yx, zx, xy, yy, zy, xz, yz, zz, ox, oy, oz)`
      # (serialized row-major as 3 basis rows `rows[0..2]` followed by `origin`) into a column-major 4x4 matrix.
      def self.parse_transform3d(expr : String?) : StaticArray(Float32, 16)
        return identity_mat4 unless expr
        v = parse_floats_inside(expr)
        return identity_mat4 if v.size < 12
        StaticArray[
          v[0], v[3], v[6], 0.0_f32,
          v[1], v[4], v[7], 0.0_f32,
          v[2], v[5], v[8], 0.0_f32,
          v[9], v[10], v[11], 1.0_f32,
        ]
      end

      def self.node_local_mat4(node : SceneNode) : StaticArray(Float32, 16)
        if tf_str = node.props["transform"]?
          return parse_transform3d(tf_str)
        end
        px, py, pz = parse_vec3(node.props["position"]?, {0.0_f32, 0.0_f32, 0.0_f32})
        rx, ry, rz = parse_vec3(node.props["rotation"]?, {0.0_f32, 0.0_f32, 0.0_f32})
        sx, sy, sz = parse_vec3(node.props["scale"]?, {1.0_f32, 1.0_f32, 1.0_f32})

        cx = ::Math.cos(rx.to_f64).to_f32
        snx = ::Math.sin(rx.to_f64).to_f32
        cy = ::Math.cos(ry.to_f64).to_f32
        sny = ::Math.sin(ry.to_f64).to_f32
        cz = ::Math.cos(rz.to_f64).to_f32
        snz = ::Math.sin(rz.to_f64).to_f32

        # Column-major Godot YXZ Euler basis (R_y(ry) * R_x(rx) * R_z(rz) * Scale(sx, sy, sz))
        StaticArray[
          (cy * cz + sny * snx * snz) * sx, (cx * snz) * sx, (cy * snx * snz - cz * sny) * sx, 0.0_f32,
          (cz * sny * snx - cy * snz) * sy, (cx * cz) * sy, (sny * snz + cy * cz * snx) * sy, 0.0_f32,
          (cx * sny) * sz, (-snx) * sz, (cy * cx) * sz, 0.0_f32,
          px, py, pz, 1.0_f32,
        ]
      end

      # -----------------------------------------------------------------------
      # Godot 4 Binary ArrayMesh Surface Decoder
      # -----------------------------------------------------------------------

      record DecodedSurface,
        name : String,
        material_ref : String?,
        mesh : Mesh

      def self.decode_array_mesh(sub : SubResource, mesh_name : String = "array_mesh", prefer_lod : Bool = false) : Array(DecodedSurface)
        surfaces_raw = sub.props["_surfaces"]?
        return [] of DecodedSurface unless surfaces_raw

        out = [] of DecodedSurface
        split_surface_dicts(surfaces_raw).each_with_index do |sdict, s_idx|
          fmt_md = sdict.match(/"format":\s*(\d+)/)
          vc_md = sdict.match(/"vertex_count":\s*(\d+)/)
          vdata_md = sdict.match(/"vertex_data":\s*PackedByteArray\("([^"]*)"\)/)
          next unless fmt_md && vc_md && vdata_md

          format = fmt_md[1].to_u64
          v_cnt = vc_md[1].to_i
          next if v_cnt <= 0 || v_cnt > 65535

          prim = sdict.match(/"primitive":\s*(\d+)/).try(&.[1].to_i) || 3
          next unless prim == 3 # PRIMITIVE_TRIANGLES

          v_bytes = Base64.decode(vdata_md[1])
          attr_bytes = if attr_md = sdict.match(/"attribute_data":\s*PackedByteArray\("([^"]*)"\)/)
                         Base64.decode(attr_md[1])
                       else
                         Bytes.empty
                       end
          idx_cnt = sdict.match(/"index_count":\s*(\d+)/).try(&.[1].to_i) || 0
          idx_bytes = if idx_md = sdict.match(/"index_data":\s*PackedByteArray\("([^"]*)"\)/)
                        Base64.decode(idx_md[1])
                      else
                        Bytes.empty
                      end

          # Use Godot's built-in lowest-detail meshoptimizer LOD index buffer for dense (>250 vert) surfaces on PS2!
          if prefer_lod && v_cnt > 250
            if lods_md = sdict.match(/"lods":\s*\[(.*?)\]/m)
              last_b64 : String? = nil
              lods_md[1].scan(/PackedByteArray\("([^"]+)"\)/) { |m| last_b64 = m[1] }
              if lb = last_b64
                lod_raw = Base64.decode(lb)
                use_u32_lod = v_cnt > 65535
                elem_sz = use_u32_lod ? 4 : 2
                lod_icnt = lod_raw.size // elem_sz
                if lod_icnt >= 12 && (lod_icnt % 3) == 0 && lod_icnt < idx_cnt
                  idx_bytes = lod_raw
                  idx_cnt = lod_icnt
                end
              end
            end
          end

          aabb_vals = if aabb_md = sdict.match(/"aabb":\s*AABB\(([^)]+)\)/)
                        aabb_md[1].split(',').compact_map(&.strip.to_f32?)
                      else
                        [] of Float32
                      end
          ax = aabb_vals[0]? || 0.0_f32
          ay = aabb_vals[1]? || 0.0_f32
          az = aabb_vals[2]? || 0.0_f32
          aw = aabb_vals[3]? || 1.0_f32
          ah = aabb_vals[4]? || 1.0_f32
          ad = aabb_vals[5]? || 1.0_f32

          uv_sc_vals = if uvs_md = sdict.match(/"uv_scale":\s*Vector4\(([^)]+)\)/)
                         uvs_md[1].split(',').compact_map(&.strip.to_f32?)
                       else
                         [] of Float32
                       end
          uv_sx = uv_sc_vals[0]? || 0.0_f32
          uv_sy = uv_sc_vals[1]? || 0.0_f32

          sname = sdict.match(/"name":\s*"([^"]*)"/).try(&.[1]) || "#{mesh_name}_s#{s_idx}"
          mat_ref = sdict.match(/"material":\s*((?:ExtResource|SubResource)\("[^"]+"\))/).try(&.[1])

          compressed = (format & ARRAY_FLAG_COMPRESS_ATTRIBUTES) != 0_u64
          has_uv = (format & ARRAY_FORMAT_TEX_UV) != 0_u64
          has_color = (format & ARRAY_FORMAT_COLOR) != 0_u64

          mesh = Mesh.new(sname, s_idx)

          # 1. Decode vertex positions
          if compressed && v_bytes.size >= v_cnt * 8
            v_cnt.times do |vi|
              off = vi * 8
              ux = IO::ByteFormat::LittleEndian.decode(UInt16, v_bytes[off, 2]).to_f32 / 65535.0_f32
              uy = IO::ByteFormat::LittleEndian.decode(UInt16, v_bytes[off + 2, 2]).to_f32 / 65535.0_f32
              uz = IO::ByteFormat::LittleEndian.decode(UInt16, v_bytes[off + 4, 2]).to_f32 / 65535.0_f32
              px = ax + ux * aw
              py = ay + uy * ah
              pz = az + uz * ad
              mesh.vertices << px << py << pz
              mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
              mesh.bounds.update(px, py, pz)
            end
          elsif v_bytes.size >= v_cnt * 12
            v_cnt.times do |vi|
              off = vi * 12
              px = IO::ByteFormat::LittleEndian.decode(Float32, v_bytes[off, 4])
              py = IO::ByteFormat::LittleEndian.decode(Float32, v_bytes[off + 4, 4])
              pz = IO::ByteFormat::LittleEndian.decode(Float32, v_bytes[off + 8, 4])
              mesh.vertices << px << py << pz
              mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
              mesh.bounds.update(px, py, pz)
            end
          else
            next
          end

          # 2. Decode UVs from attribute_data
          if has_uv && !attr_bytes.empty?
            color_stride = has_color ? 4 : 0
            uv_compressed = compressed && (uv_sx != 0.0_f32 || uv_sy != 0.0_f32 || attr_bytes.size < v_cnt * (color_stride + 8))
            uv_stride = uv_compressed ? 4 : 8
            total_attr_stride = color_stride + uv_stride

            # Godot 4 stores combined attribute stride per vertex: [Color (4B optional), UV (4B or 8B), UV2...]
            actual_stride = attr_bytes.size // v_cnt
            eff_stride = actual_stride >= total_attr_stride ? actual_stride : total_attr_stride

            v_cnt.times do |vi|
              off = vi * eff_stride + color_stride
              if uv_compressed && off + 4 <= attr_bytes.size
                ru = IO::ByteFormat::LittleEndian.decode(UInt16, attr_bytes[off, 2]).to_f32 / 65535.0_f32
                rv = IO::ByteFormat::LittleEndian.decode(UInt16, attr_bytes[off + 2, 2]).to_f32 / 65535.0_f32
                u = uv_sx != 0.0_f32 ? ((ru - 0.5_f32) * uv_sx) : ru
                v = uv_sy != 0.0_f32 ? ((rv - 0.5_f32) * uv_sy) : rv
                mesh.texcoords << u << v
              elsif !uv_compressed && off + 8 <= attr_bytes.size
                u = IO::ByteFormat::LittleEndian.decode(Float32, attr_bytes[off, 4])
                v = IO::ByteFormat::LittleEndian.decode(Float32, attr_bytes[off + 4, 4])
                mesh.texcoords << u << v
              else
                mesh.texcoords << 0.0_f32 << 0.0_f32
              end
            end
          else
            v_cnt.times { mesh.texcoords << 0.0_f32 << 0.0_f32 }
          end

          # 3. Decode indices (note: Godot front-faces CW in view or CCW in RHS; preserve exact index winding)
          if idx_cnt > 0 && idx_bytes.size >= idx_cnt * 2
            use_u32 = idx_bytes.size >= idx_cnt * 4 && v_cnt > 65535
            idx_cnt.times do |ii|
              idx = if use_u32
                      IO::ByteFormat::LittleEndian.decode(UInt32, idx_bytes[ii * 4, 4]).clamp(0_u32, 65535_u32).to_u16
                    else
                      IO::ByteFormat::LittleEndian.decode(UInt16, idx_bytes[ii * 2, 2])
                    end
              mesh.indices << idx
            end
          else
            v_cnt.times { |vi| mesh.indices << vi.to_u16 }
          end

          out << DecodedSurface.new(sname, mat_ref, mesh) if mesh.indices.size >= 3
        end

        out
      end

      private def self.split_surface_dicts(raw : String) : Array(String)
        dicts = [] of String
        depth = 0
        in_str = false
        esc = false
        start_idx = -1

        raw.each_char_with_index do |ch, idx|
          if esc
            esc = false
            next
          end
          if ch == '\\' && in_str
            esc = true
            next
          end
          if ch == '"'
            in_str = !in_str
            next
          end
          next if in_str

          if ch == '{'
            start_idx = idx if depth == 0
            depth += 1
          elsif ch == '}'
            depth -= 1
            if depth == 0 && start_idx >= 0
              dicts << raw[start_idx..idx]
              start_idx = -1
            end
          end
        end
        dicts
      end

      # Decodes Godot `MultiMesh` `buffer = PackedFloat32Array(...)` into column-major 4x4 instance matrices.
      def self.decode_multimesh_transforms(sub : SubResource) : Array(StaticArray(Float32, 16))
        inst_cnt = sub.props["instance_count"]?.try(&.strip.to_i?) || 0
        buf_str = sub.props["buffer"]?
        return [] of StaticArray(Float32, 16) if inst_cnt <= 0 || buf_str.nil?

        use_colors = sub.props["use_colors"]?.try(&.strip) == "true"
        use_custom = sub.props["use_custom_data"]?.try(&.strip) == "true"
        stride = 12 + (use_colors ? 4 : 0) + (use_custom ? 4 : 0)

        floats = parse_floats_inside(buf_str)
        out = Array(StaticArray(Float32, 16)).new
        inst_cnt.times do |i|
          base = i * stride
          break if base + 12 > floats.size
          # Godot MultiMesh 3D transform buffer stores 3 rows of 4 floats:
          # [basis.x.x, basis.y.x, basis.z.x, origin.x,
          #  basis.x.y, basis.y.y, basis.z.y, origin.y,
          #  basis.x.z, basis.y.z, basis.z.z, origin.z]
          out << StaticArray[
            floats[base + 0], floats[base + 4], floats[base + 8], 0.0_f32,
            floats[base + 1], floats[base + 5], floats[base + 9], 0.0_f32,
            floats[base + 2], floats[base + 6], floats[base + 10], 0.0_f32,
            floats[base + 3], floats[base + 7], floats[base + 11], 1.0_f32,
          ]
        end
        out
      end

      # Samples a Godot 4 `Curve3D` (`points = PackedVector3Array(in_x, in_y, in_z, out_x, out_y, out_z, pos_x, pos_y, pos_z, ...)`)
      # into `sample_count` evenly-spaced 3D points.
      def self.sample_curve3d(sub : SubResource, sample_count : Int32 = 64) : Array(Tuple(Float32, Float32, Float32))
        data_str = sub.props["_data"]?
        return [] of Tuple(Float32, Float32, Float32) unless data_str
        pts_md = data_str.match(/"points":\s*PackedVector3Array\(([^)]*)\)/)
        return [] of Tuple(Float32, Float32, Float32) unless pts_md

        floats = pts_md[1].split(',').compact_map(&.strip.to_f32?)
        # Each control point in Godot 4 has 9 floats: in(0..2), out(3..5), pos(6..8)
        cp_count = floats.size // 9
        return [] of Tuple(Float32, Float32, Float32) if cp_count == 0
        if cp_count == 1
          return [{floats[6], floats[7], floats[8]}]
        end

        segs = cp_count - 1
        out = Array(Tuple(Float32, Float32, Float32)).new(sample_count)
        sample_count.times do |si|
          u_global = sample_count > 1 ? (si.to_f32 / (sample_count - 1).to_f32) * segs.to_f32 : 0.0_f32
          seg_i = u_global.floor.to_i.clamp(0, segs - 1)
          t = (u_global - seg_i.to_f32).clamp(0.0_f32, 1.0_f32)

          b0 = seg_i * 9
          b1 = (seg_i + 1) * 9
          p0x, p0y, p0z = floats[b0 + 6], floats[b0 + 7], floats[b0 + 8]
          c0x, c0y, c0z = p0x + floats[b0 + 3], p0y + floats[b0 + 4], p0z + floats[b0 + 5]
          p3x, p3y, p3z = floats[b1 + 6], floats[b1 + 7], floats[b1 + 8]
          c1x, c1y, c1z = p3x + floats[b1 + 0], p3y + floats[b1 + 1], p3z + floats[b1 + 2]

          omt = 1.0_f32 - t
          w0 = omt * omt * omt
          w1 = 3.0_f32 * omt * omt * t
          w2 = 3.0_f32 * omt * t * t
          w3 = t * t * t

          out << {
            w0 * p0x + w1 * c0x + w2 * c1x + w3 * p3x,
            w0 * p0y + w1 * c0y + w2 * c1y + w3 * p3y,
            w0 * p0z + w1 * c0z + w2 * c1z + w3 * p3z,
          }
        end
        out
      end
    end
  end
end
