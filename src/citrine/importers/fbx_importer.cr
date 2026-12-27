require "compress/zlib"
require "./mesh_importer"

module Citrine
  module Importers
    # Generic Autodesk FBX 7.x (Binary 7000..7700+ and ASCII) 3D model importer.
    # Supports zlib-compressed geometry arrays, arbitrary n-gon fan triangulation,
    # Direct & IndexToDirect UV/normal/material layers, node Lcl transforms, and CBM2 export.
    module FbxImporter
      BINARY_MAGIC = "Kaydara FBX Binary  \0"

      alias PropVal = Int64 | Float64 | String | Bytes | Array(Float64) | Array(Int64)

      class FbxNode
        property name : String
        property props : Array(PropVal)
        property children : Array(FbxNode)

        def initialize(@name : String)
          @props = [] of PropVal
          @children = [] of FbxNode
        end

        def child(cname : String) : FbxNode?
          @children.find { |c| c.name == cname }
        end

        def children_named(cname : String) : Array(FbxNode)
          @children.select { |c| c.name == cname }
        end

        def prop_i64(idx : Int32 = 0) : Int64?
          p = @props[idx]?
          p.is_a?(Int64) ? p : nil
        end

        def prop_str(idx : Int32 = 0) : String?
          p = @props[idx]?
          return nil unless p.is_a?(String)
          # Strip FBX binary "Name\0\1Class" object suffix if present
          nul = p.index('\0')
          nul ? p[0...nul] : p
        end

        def prop_f64_array(idx : Int32 = 0) : Array(Float64)?
          p = @props[idx]?
          p.is_a?(Array(Float64)) ? p : nil
        end

        def prop_i64_array(idx : Int32 = 0) : Array(Int64)?
          p = @props[idx]?
          p.is_a?(Array(Int64)) ? p : nil
        end
      end

      def self.binary_fbx?(bytes : Bytes) : Bool
        bytes.size >= 27 && bytes[0, 21] == BINARY_MAGIC.to_slice
      end

      def self.import(bytes : Bytes, model_name : String = "fbx_model") : Model
        if binary_fbx?(bytes)
          root = parse_binary_tree(bytes)
          extract_model(root, model_name)
        else
          import_ascii(String.new(bytes), model_name)
        end
      end

      def self.parse_binary_tree(bytes : Bytes) : FbxNode
        raise "Invalid FBX binary header" unless binary_fbx?(bytes)
        io = IO::Memory.new(bytes)
        io.pos = 23
        version = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        is_64 = version >= 7500_u32
        sentinel_len = is_64 ? 25 : 13

        root = FbxNode.new("Root")
        while io.pos + sentinel_len <= bytes.size
          node = read_binary_node(io, bytes.size, is_64)
          break unless node
          root.children << node
        end
        root
      end

      private def self.read_binary_node(io : IO::Memory, limit : Int32, is_64 : Bool) : FbxNode?
        end_offset, num_props, prop_list_len = if is_64
                                                 {
                                                   io.read_bytes(UInt64, IO::ByteFormat::LittleEndian),
                                                   io.read_bytes(UInt64, IO::ByteFormat::LittleEndian),
                                                   io.read_bytes(UInt64, IO::ByteFormat::LittleEndian),
                                                 }
                                               else
                                                 {
                                                   io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_u64,
                                                   io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_u64,
                                                   io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_u64,
                                                 }
                                               end
        name_len = io.read_byte || 0_u8
        return nil if end_offset == 0_u64 && num_props == 0_u64 && prop_list_len == 0_u64 && name_len == 0_u8
        return nil if end_offset.to_i > limit || io.pos + name_len.to_i > limit

        name = name_len > 0 ? io.read_string(name_len.to_i) : ""
        node = FbxNode.new(name)

        props_end = io.pos + prop_list_len.to_i
        num_props.times do
          break if io.pos >= props_end
          node.props << read_binary_prop(io)
        end
        io.pos = props_end if io.pos < props_end

        sentinel_len = is_64 ? 25 : 13
        while io.pos + sentinel_len <= end_offset.to_i
          child = read_binary_node(io, end_offset.to_i, is_64)
          break unless child
          node.children << child
        end

        io.pos = end_offset.to_i
        node
      end

      private def self.read_binary_prop(io : IO::Memory) : PropVal
        tcode = (io.read_byte || 0_u8).chr
        case tcode
        when 'Y'
          io.read_bytes(Int16, IO::ByteFormat::LittleEndian).to_i64
        when 'C', 'B'
          (io.read_byte || 0_u8).to_i64
        when 'I'
          io.read_bytes(Int32, IO::ByteFormat::LittleEndian).to_i64
        when 'L'
          io.read_bytes(Int64, IO::ByteFormat::LittleEndian)
        when 'F'
          io.read_bytes(Float32, IO::ByteFormat::LittleEndian).to_f64
        when 'D'
          io.read_bytes(Float64, IO::ByteFormat::LittleEndian)
        when 'S'
          slen = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
          slen > 0 ? io.read_string(slen) : ""
        when 'R'
          blen = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
          buf = Bytes.new(blen)
          io.read_fully(buf) if blen > 0
          buf
        when 'f', 'd', 'i', 'l', 'b', 'c'
          arr_len = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
          encoding = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          comp_len = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
          comp_buf = Bytes.new(comp_len)
          io.read_fully(comp_buf) if comp_len > 0

          raw = if encoding == 1_u32
                  out_mem = IO::Memory.new
                  Compress::Zlib::Reader.open(IO::Memory.new(comp_buf)) do |zr|
                    IO.copy(zr, out_mem)
                  end
                  out_mem.to_slice
                else
                  comp_buf
                end

          raw_io = IO::Memory.new(raw)
          case tcode
          when 'f'
            arr = Array(Float64).new(arr_len)
            arr_len.times { arr << raw_io.read_bytes(Float32, IO::ByteFormat::LittleEndian).to_f64 }
            arr
          when 'd'
            arr = Array(Float64).new(arr_len)
            arr_len.times { arr << raw_io.read_bytes(Float64, IO::ByteFormat::LittleEndian) }
            arr
          when 'i'
            arr = Array(Int64).new(arr_len)
            arr_len.times { arr << raw_io.read_bytes(Int32, IO::ByteFormat::LittleEndian).to_i64 }
            arr
          when 'l'
            arr = Array(Int64).new(arr_len)
            arr_len.times { arr << raw_io.read_bytes(Int64, IO::ByteFormat::LittleEndian) }
            arr
          else
            arr = Array(Int64).new(arr_len)
            arr_len.times { arr << (raw_io.read_byte || 0_u8).to_i64 }
            arr
          end
        else
          0_i64
        end
      end

      private record TransformInfo,
        tx : Float32, ty : Float32, tz : Float32,
        rx_deg : Float32, ry_deg : Float32, rz_deg : Float32,
        sx : Float32, sy : Float32, sz : Float32

      private def self.extract_model(root : FbxNode, model_name : String) : Model
        out_model = Model.new(model_name)
        fbx_unit_scale = 1.0_f32

        if gs = root.child("GlobalSettings")
          if p70 = gs.child("Properties70")
            p70.children_named("P").each do |pnode|
              if pnode.prop_str(0) == "UnitScaleFactor"
                if sf = pnode.props[4]?
                  val = sf.is_a?(Float64) ? sf.to_f32 : (sf.is_a?(Int64) ? sf.to_f32 : 100.0_f32)
                  # Standard FBX UnitScaleFactor=1.0 means cm (0.01m); 100.0 means meters (1.0m)
                  fbx_unit_scale = (val * 0.01_f32) if val > 0.0_f32
                end
              end
            end
          end
        end

        objects = root.child("Objects")
        return out_model unless objects

        geometries = Hash(Int64, FbxNode).new
        model_nodes = Hash(Int64, FbxNode).new
        mat_nodes = Hash(Int64, FbxNode).new
        tex_paths = Hash(Int64, String).new

        objects.children.each do |obj|
          oid = obj.prop_i64(0) || 0_i64
          case obj.name
          when "Geometry"
            geometries[oid] = obj
          when "Model"
            model_nodes[oid] = obj
          when "Material"
            mat_nodes[oid] = obj
          when "Texture", "Video"
            rel = obj.child("RelativeFilename").try(&.prop_str(0)) || obj.child("FileName").try(&.prop_str(0)) || ""
            tex_paths[oid] = rel.gsub('\\', '/') unless rel.empty?
          end
        end

        # Parse connections: child_id -> Array(parent_id)
        child_to_parents = Hash(Int64, Array(Int64)).new
        parent_to_children = Hash(Int64, Array(Int64)).new
        if conns = root.child("Connections")
          conns.children_named("C").each do |cnode|
            cid = cnode.prop_i64(1)
            pid = cnode.prop_i64(2)
            if cid && pid
              (child_to_parents[cid] ||= [] of Int64) << pid
              (parent_to_children[pid] ||= [] of Int64) << cid
            end
          end
        end

        # Build Citrine materials from FBX Material nodes
        mat_id_to_index = Hash(Int64, Int32).new
        mat_nodes.each do |mid, mnode|
          m_name = mnode.prop_str(1) || "mat_#{mid}"
          r = 255_u8
          g = 255_u8
          b = 255_u8
          a = 255_u8

          if p70 = (mnode.child("Properties70") || mnode.child("Properties60"))
            p70.children_named("P").each do |pn|
              pname = pn.prop_str(0) || ""
              if pname == "DiffuseColor" && pn.props.size >= 7
                rf = pn.props[4].as?(Float64) || 1.0
                gf = pn.props[5].as?(Float64) || 1.0
                bf = pn.props[6].as?(Float64) || 1.0
                r = (rf * 255.0).round.clamp(0.0, 255.0).to_u8
                g = (gf * 255.0).round.clamp(0.0, 255.0).to_u8
                b = (bf * 255.0).round.clamp(0.0, 255.0).to_u8
              elsif pname == "Opacity" && pn.props.size >= 5
                af = pn.props[4].as?(Float64) || 1.0
                a = (af * 255.0).round.clamp(0.0, 255.0).to_u8
              end
            end
          end

          t_path = ""
          if kids = parent_to_children[mid]?
            kids.each do |kid|
              if tp = tex_paths[kid]?
                t_path = tp
                break
              end
              if subkids = parent_to_children[kid]?
                subkids.each do |sk|
                  if tp2 = tex_paths[sk]?
                    t_path = tp2
                    break
                  end
                end
              end
              break unless t_path.empty?
            end
          end

          mat_id_to_index[mid] = out_model.materials.size
          out_model.materials << Material.new(
            name: m_name,
            texture_path: t_path,
            diffuse_color: StaticArray[r, g, b, a],
            blend_mode: a < 250_u8 ? 1_u8 : 0_u8
          )
        end

        if out_model.materials.empty?
          out_model.materials << Material.new("default")
        end

        # Helper to compute world 4x4 matrix of an FBX Model node walking up parent Model chain
        world_matrix_for_model = ->(start_mid : Int64) : StaticArray(Float32, 16) {
          chain = [] of Int64
          cur : Int64? = start_mid
          depth = 0
          while cur && cur != 0_i64 && depth < 16
            if model_nodes.has_key?(cur)
              chain << cur
              parents = child_to_parents[cur]?
              cur = parents.try(&.find { |p| p == 0_i64 || model_nodes.has_key?(p) })
              cur = nil if cur == 0_i64
            else
              break
            end
            depth += 1
          end

          mat = identity_mat4
          chain.reverse_each do |mid|
            tf = parse_lcl_transform(model_nodes[mid])
            local_m = compose_trs_mat4(tf)
            mat = mul_mat4(mat, local_m)
          end
          # Apply FBX file unit scale to root translation & geometry scale
          scale_m = StaticArray[
            fbx_unit_scale, 0.0_f32, 0.0_f32, 0.0_f32,
            0.0_f32, fbx_unit_scale, 0.0_f32, 0.0_f32,
            0.0_f32, 0.0_f32, fbx_unit_scale, 0.0_f32,
            0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
          ]
          mul_mat4(scale_m, mat)
        }

        # Decode each Geometry node and instantiate per attached Model node
        geometries.each do |gid, gnode|
          verts = gnode.child("Vertices").try(&.prop_f64_array(0))
          poly_idx = gnode.child("PolygonVertexIndex").try(&.prop_i64_array(0))
          next unless verts && poly_idx && verts.size >= 9 && poly_idx.size >= 3

          # Extract optional UV & Normal & Material layers
          uv_layer = gnode.child("LayerElementUV")
          uv_arr = uv_layer.try(&.child("UV")).try(&.prop_f64_array(0))
          uv_idx_arr = uv_layer.try(&.child("UVIndex")).try(&.prop_i64_array(0))
          uv_map_type = uv_layer.try(&.child("MappingInformationType")).try(&.prop_str(0)) || "ByPolygonVertex"
          uv_ref_type = uv_layer.try(&.child("ReferenceInformationType")).try(&.prop_str(0)) || "Direct"

          norm_layer = gnode.child("LayerElementNormal")
          norm_arr = norm_layer.try(&.child("Normals")).try(&.prop_f64_array(0))
          norm_idx_arr = norm_layer.try(&.child("NormalsIndex")).try(&.prop_i64_array(0))
          norm_map_type = norm_layer.try(&.child("MappingInformationType")).try(&.prop_str(0)) || "ByPolygonVertex"
          norm_ref_type = norm_layer.try(&.child("ReferenceInformationType")).try(&.prop_str(0)) || "Direct"

          mat_layer = gnode.child("LayerElementMaterial")
          poly_mats = mat_layer.try(&.child("Materials")).try(&.prop_i64_array(0))
          mat_map_type = mat_layer.try(&.child("MappingInformationType")).try(&.prop_str(0)) || "AllSame"

          attached_models = (child_to_parents[gid]? || [] of Int64).select { |pid| model_nodes.has_key?(pid) }
          instances = attached_models.empty? ? [0_i64] : attached_models

          instances.each do |inst_mid|
            world_m = inst_mid != 0_i64 ? world_matrix_for_model.call(inst_mid) : StaticArray[
              fbx_unit_scale, 0.0_f32, 0.0_f32, 0.0_f32,
              0.0_f32, fbx_unit_scale, 0.0_f32, 0.0_f32,
              0.0_f32, 0.0_f32, fbx_unit_scale, 0.0_f32,
              0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
            ]

            # Resolve ordered list of global material indices attached to this Model node
            local_to_global_mat = [] of Int32
            if inst_mid != 0_i64
              if kids = parent_to_children[inst_mid]?
                kids.each do |kid|
                  if gmat = mat_id_to_index[kid]?
                    local_to_global_mat << gmat
                  end
                end
              end
            end
            local_to_global_mat << 0 if local_to_global_mat.empty?

            submeshes = Hash(Int32, Mesh).new
            poly_verts = [] of Tuple(Int32, Int32) # {control_point_idx, poly_vert_cursor}
            poly_counter = 0

            poly_idx.each_with_index do |raw_vi, pv_cursor|
              is_end = raw_vi < 0
              cp_idx = (is_end ? (~raw_vi) : raw_vi).to_i
              poly_verts << {cp_idx, pv_cursor}

              if is_end
                if poly_verts.size >= 3
                  local_m_slot = if poly_mats && mat_map_type == "ByPolygon" && poly_counter < poly_mats.size
                                   poly_mats[poly_counter].to_i
                                 elsif poly_mats && !poly_mats.empty?
                                   poly_mats[0].to_i
                                 else
                                   0
                                 end
                  global_m_idx = local_to_global_mat[local_m_slot.clamp(0, local_to_global_mat.size - 1)]
                  mesh = submeshes[global_m_idx] ||= Mesh.new("#{gnode.prop_str(1) || "geom"}_m#{global_m_idx}", global_m_idx)

                  (1...(poly_verts.size - 1)).each do |fan_i|
                    # Restart submesh if approaching 16-bit index limit
                    if mesh.vertex_count + 3 > 65000
                      out_model.meshes << mesh
                      mesh = Mesh.new("#{mesh.name}_split", global_m_idx)
                      submeshes[global_m_idx] = mesh
                    end

                    {0, fan_i, fan_i + 1}.each do |corner|
                      v_cp, v_pvc = poly_verts[corner]
                      px = (verts[v_cp * 3]? || 0.0).to_f32
                      py = (verts[v_cp * 3 + 1]? || 0.0).to_f32
                      pz = (verts[v_cp * 3 + 2]? || 0.0).to_f32
                      wx, wy, wz = transform_point(world_m, px, py, pz)

                      nx, ny, nz = sample_vec3_layer(norm_arr, norm_idx_arr, norm_map_type, norm_ref_type, v_cp, v_pvc, 0.0_f32, 1.0_f32, 0.0_f32)
                      wnx, wny, wnz = transform_dir(world_m, nx, ny, nz)

                      u, v = sample_uv_layer(uv_arr, uv_idx_arr, uv_map_type, uv_ref_type, v_cp, v_pvc)

                      new_idx = mesh.vertex_count.to_u16
                      mesh.vertices << wx << wy << wz
                      mesh.normals << wnx << wny << wnz
                      mesh.texcoords << u << (1.0_f32 - v)
                      mesh.indices << new_idx
                      mesh.bounds.update(wx, wy, wz)
                    end
                  end
                end
                poly_verts.clear
                poly_counter += 1
              end
            end

            submeshes.each_value do |sm|
              out_model.meshes << sm if sm.vertex_count > 0 && sm.indices.size >= 3
            end
          end
        end

        out_model.recalculate_bounds
        out_model
      end

      private def self.sample_uv_layer(
        uv_arr : Array(Float64)?,
        uv_idx : Array(Int64)?,
        map_type : String,
        ref_type : String,
        cp_idx : Int32,
        pv_cursor : Int32,
      ) : Tuple(Float32, Float32)
        return {0.0_f32, 0.0_f32} unless uv_arr && uv_arr.size >= 2
        lookup = map_type == "ByVertice" || map_type == "ByControlPoint" ? cp_idx : pv_cursor
        elem = if ref_type == "IndexToDirect" && uv_idx && lookup < uv_idx.size
                 uv_idx[lookup].to_i
               else
                 lookup
               end
        return {0.0_f32, 0.0_f32} if elem < 0 || elem * 2 + 1 >= uv_arr.size
        {uv_arr[elem * 2].to_f32, uv_arr[elem * 2 + 1].to_f32}
      end

      private def self.sample_vec3_layer(
        arr : Array(Float64)?,
        idx_arr : Array(Int64)?,
        map_type : String,
        ref_type : String,
        cp_idx : Int32,
        pv_cursor : Int32,
        def_x : Float32,
        def_y : Float32,
        def_z : Float32,
      ) : Tuple(Float32, Float32, Float32)
        return {def_x, def_y, def_z} unless arr && arr.size >= 3
        lookup = map_type == "ByVertice" || map_type == "ByControlPoint" ? cp_idx : pv_cursor
        elem = if ref_type == "IndexToDirect" && idx_arr && lookup < idx_arr.size
                 idx_arr[lookup].to_i
               else
                 lookup
               end
        return {def_x, def_y, def_z} if elem < 0 || elem * 3 + 2 >= arr.size
        {arr[elem * 3].to_f32, arr[elem * 3 + 1].to_f32, arr[elem * 3 + 2].to_f32}
      end

      private def self.parse_lcl_transform(mnode : FbxNode) : TransformInfo
        tx = ty = tz = 0.0_f32
        rx = ry = rz = 0.0_f32
        sx = sy = sz = 1.0_f32

        if p70 = (mnode.child("Properties70") || mnode.child("Properties60"))
          p70.children_named("P").each do |pn|
            next if pn.props.size < 7
            pname = pn.prop_str(0) || ""
            x = (pn.props[4].as?(Float64) || pn.props[4].as?(Int64).try(&.to_f64) || 0.0).to_f32
            y = (pn.props[5].as?(Float64) || pn.props[5].as?(Int64).try(&.to_f64) || 0.0).to_f32
            z = (pn.props[6].as?(Float64) || pn.props[6].as?(Int64).try(&.to_f64) || 0.0).to_f32
            case pname
            when "Lcl Translation"
              tx, ty, tz = x, y, z
            when "Lcl Rotation"
              rx, ry, rz = x, y, z
            when "Lcl Scaling"
              sx, sy, sz = x, y, z
            end
          end
        end
        TransformInfo.new(tx, ty, tz, rx, ry, rz, sx, sy, sz)
      end

      private def self.identity_mat4 : StaticArray(Float32, 16)
        StaticArray[
          1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32,
          0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32,
          0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32,
          0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
        ]
      end

      private def self.compose_trs_mat4(tf : TransformInfo) : StaticArray(Float32, 16)
        deg2rad = (::Math::PI / 180.0).to_f32
        cx = ::Math.cos(tf.rx_deg * deg2rad).to_f32
        sx = ::Math.sin(tf.rx_deg * deg2rad).to_f32
        cy = ::Math.cos(tf.ry_deg * deg2rad).to_f32
        sy = ::Math.sin(tf.ry_deg * deg2rad).to_f32
        cz = ::Math.cos(tf.rz_deg * deg2rad).to_f32
        sz = ::Math.sin(tf.rz_deg * deg2rad).to_f32

        # FBX Euler XYZ: R = Rz * Ry * Rx (column-major storage matching Matrix4)
        r00 = cy * cz
        r01 = cy * sz
        r02 = -sy
        r10 = sx * sy * cz - cx * sz
        r11 = sx * sy * sz + cx * cz
        r12 = sx * cy
        r20 = cx * sy * cz + sx * sz
        r21 = cx * sy * sz - sx * cz
        r22 = cx * cy

        StaticArray[
          r00 * tf.sx, r01 * tf.sx, r02 * tf.sx, 0.0_f32,
          r10 * tf.sy, r11 * tf.sy, r12 * tf.sy, 0.0_f32,
          r20 * tf.sz, r21 * tf.sz, r22 * tf.sz, 0.0_f32,
          tf.tx, tf.ty, tf.tz, 1.0_f32,
        ]
      end

      private def self.mul_mat4(a : StaticArray(Float32, 16), b : StaticArray(Float32, 16)) : StaticArray(Float32, 16)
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

      private def self.transform_point(m : StaticArray(Float32, 16), x : Float32, y : Float32, z : Float32) : Tuple(Float32, Float32, Float32)
        {
          m[0] * x + m[4] * y + m[8] * z + m[12],
          m[1] * x + m[5] * y + m[9] * z + m[13],
          m[2] * x + m[6] * y + m[10] * z + m[14],
        }
      end

      private def self.transform_dir(m : StaticArray(Float32, 16), x : Float32, y : Float32, z : Float32) : Tuple(Float32, Float32, Float32)
        nx = m[0] * x + m[4] * y + m[8] * z
        ny = m[1] * x + m[5] * y + m[9] * z
        nz = m[2] * x + m[6] * y + m[10] * z
        len = ::Math.sqrt(nx * nx + ny * ny + nz * nz).to_f32
        len > 0.0001_f32 ? {nx / len, ny / len, nz / len} : {0.0_f32, 1.0_f32, 0.0_f32}
      end

      # Lightweight ASCII FBX fallback parser for text-exported `.fbx` files.
      def self.import_ascii(text : String, model_name : String = "fbx_ascii") : Model
        model = Model.new(model_name)
        model.materials << Material.new("default")
        mesh = Mesh.new(model_name, 0)

        verts_md = text.match(/Vertices:\s*\*?\d*\s*\{\s*a:\s*([0-9eE\.\+\-,\s]+)\}/m)
        idx_md = text.match(/PolygonVertexIndex:\s*\*?\d*\s*\{\s*a:\s*([0-9\-,\s]+)\}/m)
        return model unless verts_md && idx_md

        verts = verts_md[1].split(',').compact_map(&.strip.to_f32?)
        p_idx = idx_md[1].split(',').compact_map(&.strip.to_i?)

        uv_md = text.match(/UV:\s*\*?\d*\s*\{\s*a:\s*([0-9eE\.\+\-,\s]+)\}/m)
        uv_idx_md = text.match(/UVIndex:\s*\*?\d*\s*\{\s*a:\s*([0-9\-,\s]+)\}/m)
        uvs = uv_md ? uv_md[1].split(',').compact_map(&.strip.to_f32?) : [] of Float32
        uv_indices = uv_idx_md ? uv_idx_md[1].split(',').compact_map(&.strip.to_i?) : [] of Int32

        poly = [] of Tuple(Int32, Int32)
        p_idx.each_with_index do |raw_v, cursor|
          fin = raw_v < 0
          cp = fin ? (~raw_v) : raw_v
          poly << {cp, cursor}
          if fin
            if poly.size >= 3
              (1...(poly.size - 1)).each do |fi|
                {0, fi, fi + 1}.each do |ci|
                  v_cp, v_cur = poly[ci]
                  px = verts[v_cp * 3]? || 0.0_f32
                  py = verts[v_cp * 3 + 1]? || 0.0_f32
                  pz = verts[v_cp * 3 + 2]? || 0.0_f32
                  u_i = !uv_indices.empty? ? (uv_indices[v_cur]? || 0) : v_cur
                  u = uvs[u_i * 2]? || 0.0_f32
                  v = 1.0_f32 - (uvs[u_i * 2 + 1]? || 0.0_f32)
                  idx = mesh.vertex_count.to_u16
                  mesh.vertices << px << py << pz
                  mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
                  mesh.texcoords << u << v
                  mesh.indices << idx
                  mesh.bounds.update(px, py, pz)
                end
              end
            end
            poly.clear
          end
        end

        if mesh.vertex_count > 0
          model.meshes << mesh
          model.recalculate_bounds
        end
        model
      end
    end
  end
end
