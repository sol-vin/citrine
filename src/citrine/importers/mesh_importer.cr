require "json"
require "base64"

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
      property name : String
      property texture_path : String
      property diffuse_color : StaticArray(UInt8, 4)
      property cull_mode : UInt8  # 0: None, 1: Back, 2: Front
      property blend_mode : UInt8 # 0: Opaque, 1: Alpha, 2: Additive
      property embedded_image_bytes : Bytes?
      property embedded_image_mime : String?

      def initialize(
        @name : String = "material",
        @texture_path : String = "",
        @diffuse_color : StaticArray(UInt8, 4) = StaticArray[255_u8, 255_u8, 255_u8, 255_u8],
        @cull_mode : UInt8 = 1_u8,
        @blend_mode : UInt8 = 0_u8,
        @embedded_image_bytes : Bytes? = nil,
        @embedded_image_mime : String? = nil,
      )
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
              x = parts[1].to_f32
              y = parts[2].to_f32
              z = parts[3].to_f32
              raw_positions << x << y << z
              mesh.bounds.update(x, y, z)
            end
          when "vn"
            if parts.size >= 4
              raw_normals << parts[1].to_f32 << parts[2].to_f32 << parts[3].to_f32
            end
          when "vt"
            if parts.size >= 3
              raw_uvs << parts[1].to_f32 << parts[2].to_f32
            end
          when "f"
            # Parse face vertices e.g. f 1/1/1 2/2/2 3/3/3
            face_verts = parts[1..]
            # Triangulate polygon fans
            (1...(face_verts.size - 1)).each do |i|
              [0, i, i + 1].each do |idx|
                v_str = face_verts[idx]
                indices = v_str.split("/")
                pos_idx = indices[0].to_i - 1

                # Append position
                px = raw_positions[pos_idx * 3]? || 0.0_f32
                py = raw_positions[pos_idx * 3 + 1]? || 0.0_f32
                pz = raw_positions[pos_idx * 3 + 2]? || 0.0_f32
                mesh.vertices << px << py << pz

                # Append UV
                if indices.size > 1 && !indices[1].empty?
                  uv_idx = indices[1].to_i - 1
                  ru = raw_uvs[uv_idx * 2]? || 0.0_f32
                  rv = raw_uvs[uv_idx * 2 + 1]? || 0.0_f32
                  mesh.texcoords << ru << (flip_v ? (1.0_f32 - rv) : rv)
                else
                  mesh.texcoords << 0.0_f32 << 0.0_f32
                end

                # Append normal
                if indices.size > 2 && !indices[2].empty?
                  norm_idx = indices[2].to_i - 1
                  mesh.normals << (raw_normals[norm_idx * 3]? || 0.0_f32) << (raw_normals[norm_idx * 3 + 1]? || 1.0_f32) << (raw_normals[norm_idx * 3 + 2]? || 0.0_f32)
                else
                  mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
                end

                mesh.indices << (mesh.indices.size.to_u16)
              end
            end
          end
        end

        mesh
      end

      # Parses Wavefront .obj file into a Model wrapper
      def self.import_obj_model(content : String, name : String = "obj_model") : Model
        mesh = import_obj(content, name)
        model = Model.new(name)
        model.meshes << mesh
        model.materials << Material.new("default")
        model.recalculate_bounds
        model
      end

      # Parses glTF JSON and returns the primary Mesh (preserves backward compatibility)
      def self.import_gltf(content : String, name : String = "gltf_mesh") : Mesh
        model = import_gltf_model(content, nil, name)
        model.meshes.first? || Mesh.new(name)
      end

      # Parses Binary GLB (.glb) container into a full Model (multi-mesh, materials, embedded textures)
      def self.import_glb(bytes : Bytes, name : String = "glb_mesh") : Model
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
          # If skipping padding matches a chunk header type, skip it; otherwise don't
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

        import_gltf_model(json_str, bin_data, name)
      end

      # Parses glTF 2.0 JSON format and binary buffer into a complete Model structure
      def self.import_gltf_model(content : String, bin_data : Bytes? = nil, name : String = "gltf_model") : Model
        json = JSON.parse(content)
        model = Model.new(name)

        # 1. Resolve Buffers
        buffers = [] of Bytes
        if json_buffers = json["buffers"]?.try(&.as_a?)
          json_buffers.each_with_index do |buf_node, idx|
            if idx == 0 && bin_data
              buffers << bin_data
            elsif uri = buf_node["uri"]?.try(&.as_s?)
              if uri.starts_with?("data:application/octet-stream;base64,") || uri.starts_with?("data:application/gltf-buffer;base64,")
                b64 = uri.split(",", 2)[1]
                buffers << Base64.decode(b64)
              else
                buffers << Bytes.empty
              end
            else
              buffers << (bin_data || Bytes.empty)
            end
          end
        elsif bin_data
          buffers << bin_data
        end

        buffer_views = json["bufferViews"]?.try(&.as_a?) || [] of JSON::Any
        accessors = json["accessors"]?.try(&.as_a?) || [] of JSON::Any

        # 2. Extract Materials
        if json_materials = json["materials"]?.try(&.as_a?)
          json_materials.each_with_index do |mat_node, mat_idx|
            mat_name = mat_node["name"]?.try(&.as_s?) || "mat_#{mat_idx}"
            mat = Material.new(mat_name)

            if pbr = mat_node["pbrMetallicRoughness"]?
              if base_color = pbr["baseColorFactor"]?.try(&.as_a?)
                r = (base_color[0].as_f * 255.0).clamp(0.0, 255.0).to_u8
                g = (base_color[1].as_f * 255.0).clamp(0.0, 255.0).to_u8
                b = (base_color[2].as_f * 255.0).clamp(0.0, 255.0).to_u8
                a = (base_color[3].as_f * 255.0).clamp(0.0, 255.0).to_u8
                mat.diffuse_color = StaticArray[r, g, b, a]
              end

              # Texture reference
              if tex_info = pbr["baseColorTexture"]?
                tex_idx = tex_info["index"].as_i
                if textures = json["textures"]?.try(&.as_a?)
                  if tex = textures[tex_idx]?
                    img_idx = tex["source"].as_i
                    if images = json["images"]?.try(&.as_a?)
                      if img = images[img_idx]?
                        if bv_idx = img["bufferView"]?.try(&.as_i?)
                          if bv = buffer_views[bv_idx]?
                            b_idx = bv["buffer"]?.try(&.as_i?) || 0
                            offset = bv["byteOffset"]?.try(&.as_i64?) || 0_i64
                            len = bv["byteLength"].as_i64
                            if target_buf = buffers[b_idx]?
                              if offset + len <= target_buf.size
                                mat.embedded_image_bytes = target_buf[offset, len].dup
                                mat.embedded_image_mime = img["mimeType"]?.try(&.as_s?) || "image/png"
                              end
                            end
                          end
                        elsif uri = img["uri"]?.try(&.as_s?)
                          if uri.starts_with?("data:image/")
                            parts = uri.split(",", 2)
                            mat.embedded_image_bytes = Base64.decode(parts[1])
                            mat.embedded_image_mime = parts[0].sub("data:", "").sub(";base64", "")
                          else
                            mat.texture_path = uri
                          end
                        end
                      end
                    end
                  end
                end
              end
            end

            # Culling flag: glTF doubleSided true means CullMode::None (0)
            if mat_node["doubleSided"]?.try(&.as_bool?)
              mat.cull_mode = 0_u8
            else
              mat.cull_mode = 1_u8
            end

            model.materials << mat
          end
        end

        # Ensure at least one default material
        if model.materials.empty?
          model.materials << Material.new("default")
        end

        # 3. Extract Meshes & Primitives
        if json_meshes = json["meshes"]?.try(&.as_a?)
          json_meshes.each do |mesh_node|
            mesh_name = mesh_node["name"]?.try(&.as_s?) || "mesh"
            if primitives = mesh_node["primitives"]?.try(&.as_a?)
              primitives.each_with_index do |prim, prim_idx|
                sub_name = primitives.size == 1 ? mesh_name : "#{mesh_name}_#{prim_idx}"
                sub_mesh = Mesh.new(sub_name)
                mat_idx = prim["material"]?.try(&.as_i?) || 0
                sub_mesh.material_index = mat_idx

                attrs = prim["attributes"]?

                # Read POSITION attribute
                if pos_acc_idx = attrs.try(&.[]?("POSITION")).try(&.as_i?)
                  read_accessor_floats(accessors, buffer_views, buffers, pos_acc_idx) do |v, count|
                    sub_mesh.vertices.concat(v)
                    # Compute bounds
                    i = 0
                    while i + 2 < v.size
                      sub_mesh.bounds.update(v[i], v[i + 1], v[i + 2])
                      i += 3
                    end
                  end
                end

                # Read NORMAL attribute
                if norm_acc_idx = attrs.try(&.[]?("NORMAL")).try(&.as_i?)
                  read_accessor_floats(accessors, buffer_views, buffers, norm_acc_idx) do |norms, _|
                    sub_mesh.normals.concat(norms)
                  end
                else
                  # Fill default normals if missing
                  sub_mesh.vertex_count.times do
                    sub_mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
                  end
                end

                # Read TEXCOORD_0 attribute
                if uv_acc_idx = attrs.try(&.[]?("TEXCOORD_0")).try(&.as_i?)
                  read_accessor_floats(accessors, buffer_views, buffers, uv_acc_idx) do |uvs, _|
                    sub_mesh.texcoords.concat(uvs)
                  end
                else
                  # Fill default zero UVs
                  sub_mesh.vertex_count.times do
                    sub_mesh.texcoords << 0.0_f32 << 0.0_f32
                  end
                end

                # Read Indices
                if idx_acc_idx = prim["indices"]?.try(&.as_i?)
                  read_accessor_indices(accessors, buffer_views, buffers, idx_acc_idx) do |indices|
                    sub_mesh.indices.concat(indices)
                  end
                else
                  # Generate sequential indices if unindexed
                  sub_mesh.vertex_count.times do |i|
                    sub_mesh.indices << i.to_u16
                  end
                end

                # Skip exact duplicate coplanar primitives (e.g. multi-node `obj2gltf` exports) to prevent GS Z-fighting
                is_dup = model.meshes.any? do |em|
                  em.material_index == sub_mesh.material_index &&
                    em.vertices.size == sub_mesh.vertices.size &&
                    em.indices.size == sub_mesh.indices.size &&
                    em.vertices == sub_mesh.vertices &&
                    em.indices == sub_mesh.indices
                end
                model.meshes << sub_mesh unless is_dup
              end
            end
          end
        end

        model.recalculate_bounds
        model
      end

      # Decodes glTF accessor float array (VEC2, VEC3, VEC4, SCALAR)
      private def self.read_accessor_floats(
        accessors : Array(JSON::Any),
        buffer_views : Array(JSON::Any),
        buffers : Array(Bytes),
        accessor_idx : Int32,
        &block : Array(Float32), Int32 -> Nil
      )
        return unless acc = accessors[accessor_idx]?
        bv_idx = acc["bufferView"]?.try(&.as_i?)
        return unless bv_idx && (bv = buffer_views[bv_idx]?)

        b_idx = bv["buffer"]?.try(&.as_i?) || 0
        return unless buf = buffers[b_idx]?

        bv_offset = bv["byteOffset"]?.try(&.as_i64?) || 0_i64
        acc_offset = acc["byteOffset"]?.try(&.as_i64?) || 0_i64
        total_offset = bv_offset + acc_offset
        count = acc["count"].as_i
        type_str = acc["type"].as_s
        comp_type = acc["componentType"].as_i

        components = case type_str
                     when "SCALAR" then 1
                     when "VEC2"   then 2
                     when "VEC3"   then 3
                     when "VEC4"   then 4
                     else               1
                     end

        stride = bv["byteStride"]?.try(&.as_i?) || (components * sizeof(Float32))
        res = Array(Float32).new(count * components)

        count.times do |elem_idx|
          elem_offset = total_offset + elem_idx * stride
          components.times do |c_idx|
            byte_pos = elem_offset + c_idx * sizeof(Float32)
            if byte_pos + 4 <= buf.size
              val = IO::ByteFormat::LittleEndian.decode(Float32, buf[byte_pos, 4])
              res << val
            else
              res << 0.0_f32
            end
          end
        end

        yield res, count
      end

      # Decodes glTF accessor index buffer (UNSIGNED_BYTE, UNSIGNED_SHORT, UNSIGNED_INT)
      private def self.read_accessor_indices(
        accessors : Array(JSON::Any),
        buffer_views : Array(JSON::Any),
        buffers : Array(Bytes),
        accessor_idx : Int32,
        &block : Array(UInt16) -> Nil
      )
        return unless acc = accessors[accessor_idx]?
        bv_idx = acc["bufferView"]?.try(&.as_i?)
        return unless bv_idx && (bv = buffer_views[bv_idx]?)

        b_idx = bv["buffer"]?.try(&.as_i?) || 0
        return unless buf = buffers[b_idx]?

        bv_offset = bv["byteOffset"]?.try(&.as_i64?) || 0_i64
        acc_offset = acc["byteOffset"]?.try(&.as_i64?) || 0_i64
        total_offset = bv_offset + acc_offset
        count = acc["count"].as_i
        comp_type = acc["componentType"].as_i

        indices = Array(UInt16).new(count)
        io = IO::Memory.new(buf)

        case comp_type
        when 5121 # UNSIGNED_BYTE
          io.pos = total_offset
          count.times do
            if io.pos < buf.size
              indices << io.read_byte.not_nil!.to_u16
            else
              indices << 0_u16
            end
          end
        when 5123 # UNSIGNED_SHORT
          io.pos = total_offset
          count.times do
            if io.pos + 2 <= buf.size
              indices << io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
            else
              indices << 0_u16
            end
          end
        when 5125 # UNSIGNED_INT
          io.pos = total_offset
          count.times do
            if io.pos + 4 <= buf.size
              u32_val = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
              indices << u32_val.to_u16 # Clamped to 16-bit
            else
              indices << 0_u16
            end
          end
        end

        yield indices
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
      # Preserves materials, multiple mesh chunks, texture names, and 16-byte alignment
      def self.export_cbm2(model : Model) : Bytes
        io = IO::Memory.new

        # 1. Header: Magic "CBM2" (36 bytes)
        io.write("CBM2".to_slice)
        io.write_bytes(2_u16, IO::ByteFormat::LittleEndian) # Version 2
        io.write_bytes(model.materials.size.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(model.meshes.size.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(0_u16, IO::ByteFormat::LittleEndian) # Flags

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
          mat.name.to_slice[0, ::Math.min(31, mat.name.bytesize)].copy_to(name_bytes.to_unsafe, ::Math.min(31, mat.name.bytesize))
          io.write(name_bytes)

          # Texture path on disc (32 bytes fixed)
          tex_bytes = Bytes.new(32, 0_u8)
          mat.texture_path.to_slice[0, ::Math.min(31, mat.texture_path.bytesize)].copy_to(tex_bytes.to_unsafe, ::Math.min(31, mat.texture_path.bytesize))
          io.write(tex_bytes)

          # Diffuse RGBA tint (4 bytes)
          io.write_byte(mat.diffuse_color[0])
          io.write_byte(mat.diffuse_color[1])
          io.write_byte(mat.diffuse_color[2])
          io.write_byte(mat.diffuse_color[3])

          # Cull mode (1 byte), Blend mode (1 byte), Reserved (2 bytes)
          io.write_byte(mat.cull_mode)
          io.write_byte(mat.blend_mode)
          io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
        end

        # 3. Meshes
        model.meshes.each do |mesh|
          io.write_bytes(mesh.material_index.to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(0_u16, IO::ByteFormat::LittleEndian) # Flags
          io.write_bytes(mesh.vertex_count.to_u32, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.indices.size.to_u32, IO::ByteFormat::LittleEndian)

          # Mesh Bounding Box (24 bytes)
          io.write_bytes(mesh.bounds.min_x, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.min_y, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.min_z, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.max_x, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.max_y, IO::ByteFormat::LittleEndian)
          io.write_bytes(mesh.bounds.max_z, IO::ByteFormat::LittleEndian)

          # Interleaved Vertices (32 bytes each: pos xyz, norm xyz, uv)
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

          # Indices
          mesh.indices.each do |idx|
            io.write_bytes(idx, IO::ByteFormat::LittleEndian)
          end
        end

        io.to_slice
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

        # Check negative determinant (mirrored scale flips triangle winding)
        det = mat[0] * (mat[5] * mat[10] - mat[6] * mat[9]) -
              mat[4] * (mat[1] * mat[10] - mat[2] * mat[9]) +
              mat[8] * (mat[1] * mat[6] - mat[2] * mat[5])
        flip_winding = det < 0.0_f32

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
          wnx = mat[0] * nx + mat[4] * ny + mat[8] * nz
          wny = mat[1] * nx + mat[5] * ny + mat[9] * nz
          wnz = mat[2] * nx + mat[6] * ny + mat[10] * nz
          nlen = ::Math.sqrt(wnx * wnx + wny * wny + wnz * wnz).to_f32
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
        mesh.vertices << mx << my << mz
        mesh.normals << nx << ny << nz
        mesh.texcoords << mu << mv
        mesh.bounds.update(mx, my, mz)
        idx
      end
    end
  end
end
