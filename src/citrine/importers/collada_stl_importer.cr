require "uri"
require "./mesh_importer"

module Citrine
  module Importers
    # Pure-Crystal zero-dependency XML DOM node & parser for Collada 1.4 / 1.5 (`.dae`)
    # so Citrine requires zero `libxml2` C bindings across Desktop and WebAssembly (`wasm32`).
    class DaeXmlNode
      getter name : String
      getter attributes : Hash(String, String)
      getter children : Array(DaeXmlNode)
      property next_element : DaeXmlNode? = nil
      property direct_text : String = ""

      def initialize(@name : String, @attributes = Hash(String, String).new)
        @children = [] of DaeXmlNode
      end

      def []?(attr : String) : String?
        @attributes[attr]?
      end

      def first_element_child : DaeXmlNode?
        @children.first?
      end

      def add_child(child : DaeXmlNode) : Nil
        if prev = @children.last?
          prev.next_element = child
        end
        @children << child
      end

      def content : String
        return @direct_text if @children.empty?
        String.build do |io|
          append_content(io)
        end
      end

      protected def append_content(io : IO) : Nil
        io << @direct_text unless @direct_text.empty?
        @children.each(&.append_content(io))
      end
    end

    module DaeXmlParser
      def self.parse(xml : String) : DaeXmlNode
        doc = DaeXmlNode.new("#document")
        stack = [doc]
        text_bufs = [IO::Memory.new]
        n = xml.bytesize
        i = 0

        # Skip UTF-8 BOM if present
        if n >= 3 && xml.byte_at(0) == 0xEF_u8 && xml.byte_at(1) == 0xBB_u8 && xml.byte_at(2) == 0xBF_u8
          i = 3
        end

        while i < n
          lt = xml.byte_index('<'.ord.to_u8, i)
          unless lt
            if i < n
              decode_entities_into(text_bufs.last, xml.byte_slice(i, n - i))
            end
            break
          end

          if lt > i
            decode_entities_into(text_bufs.last, xml.byte_slice(i, lt - i))
          end

          i = lt + 1
          break if i >= n
          b0 = xml.byte_at(i)

          if b0 == '!'.ord.to_u8
            # Comment <!-- ... -->, CDATA <![CDATA[ ... ]]>, or DOCTYPE <!DOCTYPE ...>
            if i + 3 <= n && xml.byte_slice(i, 3) == "!--"
              end_c = find_bytes(xml, "-->", i + 3)
              i = end_c ? (end_c + 3) : n
            elsif i + 8 <= n && xml.byte_slice(i, 8) == "![CDATA["
              end_cd = find_bytes(xml, "]]>", i + 8)
              if end_cd
                text_bufs.last << xml.byte_slice(i + 8, end_cd - (i + 8))
                i = end_cd + 3
              else
                text_bufs.last << xml.byte_slice(i + 8, n - (i + 8))
                i = n
              end
            else
              # Skip <!DOCTYPE ...> (including optional internal `[...]` subset)
              depth = 1
              i += 1
              while i < n && depth > 0
                ch = xml.byte_at(i)
                if ch == '<'.ord.to_u8
                  depth += 1
                elsif ch == '>'.ord.to_u8
                  depth -= 1
                end
                i += 1
              end
            end
          elsif b0 == '?'.ord.to_u8
            # Processing instruction <?xml ... ?>
            end_pi = find_bytes(xml, "?>", i + 1)
            i = end_pi ? (end_pi + 2) : n
          elsif b0 == '/'.ord.to_u8
            # Closing tag </tag>
            gt = xml.byte_index('>'.ord.to_u8, i + 1) || n
            raw_close = strip_local_name(xml.byte_slice(i + 1, gt - (i + 1)).strip)
            i = gt < n ? (gt + 1) : n

            while stack.size > 1
              closed = stack.pop
              tbuf = text_bufs.pop
              closed.direct_text = tbuf.to_s
              break if closed.name == raw_close
            end
          else
            # Opening or self-closing tag <tag attr="val" ...>
            tag_end, self_closing, local_name, attrs = parse_open_tag(xml, i, n)
            i = tag_end
            unless local_name.empty?
              elem = DaeXmlNode.new(local_name, attrs)
              stack.last.add_child(elem)
              unless self_closing
                stack << elem
                text_bufs << IO::Memory.new
              end
            end
          end
        end

        while stack.size > 1
          closed = stack.pop
          tbuf = text_bufs.pop
          closed.direct_text = tbuf.to_s
        end
        doc.direct_text = text_bufs.first.to_s
        doc
      end

      private def self.find_bytes(haystack : String, needle : String, offset : Int32) : Int32?
        haystack.byte_index(needle, offset)
      end

      private def self.strip_local_name(qname : String) : String
        if colon = qname.rindex(':')
          qname[(colon + 1)..]
        else
          qname
        end
      end

      private def self.parse_open_tag(xml : String, start_idx : Int32, n : Int32) : Tuple(Int32, Bool, String, Hash(String, String))
        i = start_idx
        while i < n && xml.byte_at(i) <= 32_u8
          i += 1
        end
        name_start = i
        while i < n
          b = xml.byte_at(i)
          break if b <= 32_u8 || b == '/'.ord.to_u8 || b == '>'.ord.to_u8
          i += 1
        end
        local_name = strip_local_name(xml.byte_slice(name_start, i - name_start))
        attrs = Hash(String, String).new
        self_closing = false

        while i < n
          while i < n && xml.byte_at(i) <= 32_u8
            i += 1
          end
          break if i >= n
          b = xml.byte_at(i)
          if b == '>'.ord.to_u8
            i += 1
            break
          elsif b == '/'.ord.to_u8
            self_closing = true
            i += 1
            if i < n && xml.byte_at(i) == '>'.ord.to_u8
              i += 1
              break
            end
            next
          end

          # Attribute name
          a_start = i
          while i < n
            ab = xml.byte_at(i)
            break if ab <= 32_u8 || ab == '='.ord.to_u8 || ab == '/'.ord.to_u8 || ab == '>'.ord.to_u8
            i += 1
          end
          attr_name = strip_local_name(xml.byte_slice(a_start, i - a_start))
          while i < n && xml.byte_at(i) <= 32_u8
            i += 1
          end
          if i < n && xml.byte_at(i) == '='.ord.to_u8
            i += 1
            while i < n && xml.byte_at(i) <= 32_u8
              i += 1
            end
            if i < n && (xml.byte_at(i) == '"'.ord.to_u8 || xml.byte_at(i) == '\''.ord.to_u8)
              q = xml.byte_at(i)
              i += 1
              v_start = i
              q_end = xml.byte_index(q, i) || n
              raw_val = xml.byte_slice(v_start, q_end - v_start)
              attrs[attr_name] = decode_entities(raw_val) unless attr_name.empty?
              i = q_end < n ? (q_end + 1) : n
            else
              v_start = i
              while i < n
                vb = xml.byte_at(i)
                break if vb <= 32_u8 || vb == '/'.ord.to_u8 || vb == '>'.ord.to_u8
                i += 1
              end
              attrs[attr_name] = decode_entities(xml.byte_slice(v_start, i - v_start)) unless attr_name.empty?
            end
          end
        end

        {i, self_closing, local_name, attrs}
      end

      private def self.decode_entities(s : String) : String
        return s unless s.includes?('&')
        io = IO::Memory.new(s.bytesize)
        decode_entities_into(io, s)
        io.to_s
      end

      private def self.decode_entities_into(io : IO, s : String) : Nil
        unless s.includes?('&')
          io << s
          return
        end
        n = s.bytesize
        i = 0
        while i < n
          amp = s.byte_index('&'.ord.to_u8, i)
          unless amp
            io << s.byte_slice(i, n - i)
            break
          end
          io << s.byte_slice(i, amp - i) if amp > i
          semi = s.byte_index(';'.ord.to_u8, amp + 1)
          if semi && semi - amp <= 12
            ent = s.byte_slice(amp + 1, semi - (amp + 1))
            case ent
            when "amp"  then io << '&'
            when "lt"   then io << '<'
            when "gt"   then io << '>'
            when "quot" then io << '"'
            when "apos" then io << '\''
            else
              if ent.starts_with?("#x") || ent.starts_with?("#X")
                if cp = ent[2..].to_i?(16)
                  io << cp.chr if cp > 0 && cp <= 0x10FFFF
                else
                  io << '&' << ent << ';'
                end
              elsif ent.starts_with?('#')
                if cp = ent[1..].to_i?
                  io << cp.chr if cp > 0 && cp <= 0x10FFFF
                else
                  io << '&' << ent << ';'
                end
              else
                io << '&' << ent << ';'
              end
            end
            i = semi + 1
          else
            io << '&'
            i = amp + 1
          end
        end
      end
    end

    # Pure-Crystal Collada 1.4 / 1.5 (`.dae`) 3D Scene & Material Importer.
    module ColladaImporter
      private record DaeEffect,
        diffuse : StaticArray(UInt8, 4),
        emissive : StaticArray(UInt8, 3),
        image_id : String,
        nearest : Bool,
        clamp_u : Bool,
        clamp_v : Bool,
        double_sided : Bool,
        blend_mode : UInt8,
        unlit : Bool

      private record DaePrimTemplate,
        name : String,
        mat_symbol : String,
        mesh : Mesh

      def self.import(xml_content : String, name : String = "dae_model") : Model
        doc = DaeXmlParser.parse(xml_content)
        model = Model.new(name)
        root = doc.first_element_child
        return model unless root

        # 1. Parse <asset> up_axis & unit meter scale
        up_axis = "Y_UP"
        unit_scale = 1.0_f32
        each_child_elem(root, "asset") do |asset_el|
          each_child_elem(asset_el, "up_axis") do |ua|
            up_axis = ua.content.strip.upcase
          end
          each_child_elem(asset_el, "unit") do |un|
            if m = un["meter"]?.try(&.to_f32?)
              unit_scale = m if m > 0.00001_f32 && m < 10000.0_f32
            end
          end
        end

        root_basis = case up_axis
                     when "Z_UP"
                       # Right-handed Z-up -> Y-up: x' = x, y' = z, z' = -y
                       StaticArray[
                         unit_scale, 0.0_f32, 0.0_f32, 0.0_f32,
                         0.0_f32, 0.0_f32, -unit_scale, 0.0_f32,
                         0.0_f32, unit_scale, 0.0_f32, 0.0_f32,
                         0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
                       ]
                     when "X_UP"
                       StaticArray[
                         0.0_f32, unit_scale, 0.0_f32, 0.0_f32,
                         -unit_scale, 0.0_f32, 0.0_f32, 0.0_f32,
                         0.0_f32, 0.0_f32, unit_scale, 0.0_f32,
                         0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
                       ]
                     else
                       StaticArray[
                         unit_scale, 0.0_f32, 0.0_f32, 0.0_f32,
                         0.0_f32, unit_scale, 0.0_f32, 0.0_f32,
                         0.0_f32, 0.0_f32, unit_scale, 0.0_f32,
                         0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
                       ]
                     end

        # 2. <library_images>: image_id -> texture relative path
        images = Hash(String, String).new
        each_child_elem(root, "library_images") do |lib_img|
          each_child_elem(lib_img, "image") do |img_el|
            iid = img_el["id"]? || img_el["name"]? || next
            init_path = ""
            each_child_elem(img_el, "init_from") do |inf|
              raw_p = inf.content.strip
              if raw_p.empty?
                each_child_elem(inf, "ref") { |rf| raw_p = rf.content.strip }
              end
              init_path = clean_dae_path(raw_p)
            end
            images[iid] = init_path unless init_path.empty?
          end
        end

        # 3. <library_effects>: effect_id -> DaeEffect
        effects = Hash(String, DaeEffect).new
        each_child_elem(root, "library_effects") do |lib_eff|
          each_child_elem(lib_eff, "effect") do |eff_el|
            eid = eff_el["id"]? || next
            effects[eid] = parse_effect(eff_el, images)
          end
        end

        # 4. <library_materials>: mat_id -> index in model.materials
        mat_id_to_idx = Hash(String, Int32).new
        each_child_elem(root, "library_materials") do |lib_mat|
          each_child_elem(lib_mat, "material") do |mat_el|
            mid = mat_el["id"]? || "mat_#{model.materials.size}"
            mname = mat_el["name"]? || mid
            eff_ref = ""
            each_child_elem(mat_el, "instance_effect") do |ie|
              eff_ref = (ie["url"]? || "").lstrip('#')
            end
            mat = build_material_from_effect(mname, effects[eff_ref]?, images)
            mat_id_to_idx[mid] = model.materials.size
            if mname != mid
              mat_id_to_idx[mname] ||= (model.materials.size - 1 + 1)
            end
            model.materials << mat
          end
        end

        if model.materials.empty?
          model.materials << Material.new("default")
        end

        # 5. <library_geometries>: geom_id -> Array(DaePrimTemplate)
        geometries = Hash(String, Array(DaePrimTemplate)).new
        each_child_elem(root, "library_geometries") do |lib_geo|
          each_child_elem(lib_geo, "geometry") do |geo_el|
            gid = geo_el["id"]? || "geom_#{geometries.size}"
            gname = geo_el["name"]? || gid
            prims = [] of DaePrimTemplate
            each_child_elem(geo_el, "mesh") do |mesh_el|
              prims.concat(parse_geometry_mesh(mesh_el, gname))
            end
            geometries[gid] = prims unless prims.empty?
          end
        end

        # 6. <library_nodes> (reusable named node definitions)
        lib_nodes = Hash(String, DaeXmlNode).new
        each_child_elem(root, "library_nodes") do |ln|
          each_child_elem(ln, "node") do |nd|
            if nid = nd["id"]?
              lib_nodes[nid] = nd
            end
          end
        end

        # 7. Traverse <library_visual_scenes> hierarchical nodes
        instantiated_any = false
        visited_nodes = Set(String).new
        each_child_elem(root, "library_visual_scenes") do |lvs|
          each_child_elem(lvs, "visual_scene") do |vs|
            each_child_elem(vs, "node") do |nd|
              if traverse_dae_node(nd, root_basis, geometries, mat_id_to_idx, lib_nodes, model, visited_nodes, 0)
                instantiated_any = true
              end
            end
          end
        end

        # Fallback if DAE lacks <library_visual_scenes>: emit all geometries with root_basis
        unless instantiated_any
          geometries.each_value do |prims|
            prims.each do |pt|
              mat_idx = resolve_dae_material(pt.mat_symbol, nil, mat_id_to_idx, model)
              emit_transformed_template(pt.mesh, pt.name, mat_idx, root_basis, model)
            end
          end
        end

        model.recalculate_bounds
        model
      end

      private def self.each_child_elem(parent : DaeXmlNode, local_name : String, &block : DaeXmlNode -> Nil)
        child = parent.first_element_child
        while child
          yield child if child.name == local_name
          child = child.next_element
        end
      end

      private def self.clean_dae_path(raw : String) : String
        p = URI.decode(raw.strip)
        if p.starts_with?("file:///")
          p = p[8..]
          # Handle Unix root vs Windows drive letter `C:/...`
          p = "/#{p}" unless p.size >= 2 && p[1] == ':'
        elsif p.starts_with?("file://")
          p = p[7..]
        end
        p.gsub('\\', '/').lstrip("./")
      end

      private def self.parse_floats(text : String) : Array(Float32)
        out = [] of Float32
        i = 0
        n = text.bytesize
        while i < n
          while i < n && text.byte_at(i) <= 32_u8
            i += 1
          end
          break if i >= n
          j = i
          while j < n && text.byte_at(j) > 32_u8
            j += 1
          end
          tok = text.byte_slice(i, j - i)
          if v = tok.to_f32?
            out << v
          end
          i = j
        end
        out
      end

      private def self.parse_ints(text : String) : Array(Int32)
        out = [] of Int32
        i = 0
        n = text.bytesize
        while i < n
          while i < n && text.byte_at(i) <= 32_u8
            i += 1
          end
          break if i >= n
          j = i
          while j < n && text.byte_at(j) > 32_u8
            j += 1
          end
          tok = text.byte_slice(i, j - i)
          if v = tok.to_i32?
            out << v
          end
          i = j
        end
        out
      end

      private def self.parse_effect(eff_el : DaeXmlNode, images : Hash(String, String)) : DaeEffect
        diffuse = StaticArray[255_u8, 255_u8, 255_u8, 255_u8]
        emissive = StaticArray[0_u8, 0_u8, 0_u8]
        image_id = ""
        nearest = false
        clamp_u = false
        clamp_v = false
        double_sided = false
        blend_mode = 0_u8
        unlit = false

        surfaces = Hash(String, String).new # sid -> image_id
        samplers = Hash(String, Tuple(String, Bool, Bool, Bool)).new

        each_child_elem(eff_el, "profile_COMMON") do |prof|
          each_child_elem(prof, "newparam") do |np|
            sid = np["sid"]? || ""
            each_child_elem(np, "surface") do |surf|
              each_child_elem(surf, "init_from") do |inf|
                surfaces[sid] = inf.content.strip
              end
            end
            each_child_elem(np, "sampler2D") do |samp|
              src_sid = ""
              s_near = false
              s_cu = false
              s_cv = false
              each_child_elem(samp, "source") { |s| src_sid = s.content.strip }
              each_child_elem(samp, "minfilter") { |mf| s_near = true if mf.content.upcase.includes?("NEAREST") }
              each_child_elem(samp, "magfilter") { |mf| s_near = true if mf.content.upcase.includes?("NEAREST") }
              each_child_elem(samp, "wrap_s") { |ws| s_cu = true if ws.content.upcase.includes?("CLAMP") || ws.content.upcase.includes?("NONE") }
              each_child_elem(samp, "wrap_t") { |wt| s_cv = true if wt.content.upcase.includes?("CLAMP") || wt.content.upcase.includes?("NONE") }
              samplers[sid] = {src_sid, s_near, s_cu, s_cv}
            end
          end

          each_child_elem(prof, "technique") do |tech|
            ["phong", "blinn", "lambert", "constant"].each do |shader_tag|
              each_child_elem(tech, shader_tag) do |sh|
                unlit = true if shader_tag == "constant"
                each_child_elem(sh, "emission") do |em_el|
                  each_child_elem(em_el, "color") do |cel|
                    vals = parse_floats(cel.content)
                    if vals.size >= 3
                      emissive = StaticArray[
                        (vals[0] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                        (vals[1] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                        (vals[2] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                      ]
                    end
                  end
                end

                # Constant shaders sometimes store base color/texture under <emission> or <diffuse>
                ["diffuse", "emission"].each do |slot_tag|
                  next if slot_tag == "emission" && shader_tag != "constant"
                  each_child_elem(sh, slot_tag) do |dif|
                    each_child_elem(dif, "color") do |cel|
                      vals = parse_floats(cel.content)
                      if vals.size >= 3
                        a = vals.size >= 4 ? vals[3] : 1.0_f32
                        diffuse = StaticArray[
                          (vals[0] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                          (vals[1] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                          (vals[2] * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                          (a * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8,
                        ]
                        blend_mode = 1_u8 if diffuse[3] < 250_u8
                      end
                    end
                    each_child_elem(dif, "texture") do |tex_el|
                      tref = tex_el["texture"]? || ""
                      if samp_info = samplers[tref]?
                        surf_sid, nearest, clamp_u, clamp_v = samp_info
                        image_id = surfaces[surf_sid]? || surf_sid
                      elsif surf_img = surfaces[tref]?
                        image_id = surf_img
                      else
                        image_id = tref
                      end
                    end
                  end
                end

                each_child_elem(sh, "transparency") do |tr_el|
                  each_child_elem(tr_el, "float") do |fl|
                    if tv = fl.content.strip.to_f32?
                      # Collada A_ONE: 1.0 = opaque; RGB_ZERO: 0.0 = opaque (only treat clearly translucent values)
                      if tv > 0.02_f32 && tv < 0.98_f32
                        diffuse = StaticArray[diffuse[0], diffuse[1], diffuse[2], (tv * 255.0_f32).round.clamp(1.0_f32, 254.0_f32).to_u8]
                        blend_mode = 1_u8
                      end
                    end
                  end
                end
              end
            end

            each_child_elem(tech, "extra") do |ex|
              if ex.content.includes?("double_sided") && ex.content.includes?("1")
                double_sided = true
              end
            end
          end

          each_child_elem(prof, "extra") do |ex|
            each_child_elem(ex, "technique") do |et|
              each_child_elem(et, "double_sided") do |ds|
                double_sided = true if ds.content.strip == "1" || ds.content.strip.downcase == "true"
              end
            end
          end
        end

        DaeEffect.new(diffuse, emissive, image_id, nearest, clamp_u, clamp_v, double_sided, blend_mode, unlit)
      end

      private def self.build_material_from_effect(name : String, eff : DaeEffect?, images : Hash(String, String)) : Material
        mat = Material.new(name)
        return mat unless eff
        mat.diffuse_color = eff.diffuse
        mat.emissive_color = eff.emissive
        mat.nearest_filter = eff.nearest
        mat.clamp_u = eff.clamp_u
        mat.clamp_v = eff.clamp_v
        mat.cull_mode = eff.double_sided ? 0_u8 : 1_u8
        mat.blend_mode = eff.blend_mode
        mat.unlit = eff.unlit
        if !eff.image_id.empty?
          mat.texture_path = images[eff.image_id]? || ""
        end
        mat
      end

      private def self.parse_geometry_mesh(mesh_el : DaeXmlNode, geo_name : String) : Array(DaePrimTemplate)
        sources = Hash(String, Tuple(Array(Float32), Int32)).new # src_id -> {floats, stride}
        each_child_elem(mesh_el, "source") do |src_el|
          sid = src_el["id"]? || next
          arr = [] of Float32
          each_child_elem(src_el, "float_array") do |fa|
            arr = parse_floats(fa.content)
          end
          stride = 3
          each_child_elem(src_el, "technique_common") do |tc|
            each_child_elem(tc, "accessor") do |acc|
              if st = acc["stride"]?.try(&.to_i?)
                stride = st if st >= 1
              end
            end
          end
          sources[sid] = {arr, stride}
        end

        # <vertices> maps vertex_id -> {semantic -> source_id}
        vert_maps = Hash(String, Hash(String, String)).new
        each_child_elem(mesh_el, "vertices") do |vel|
          vid = vel["id"]? || next
          vmap = Hash(String, String).new
          each_child_elem(vel, "input") do |inp|
            sem = inp["semantic"]? || ""
            src = (inp["source"]? || "").lstrip('#')
            vmap[sem] = src unless sem.empty? || src.empty?
          end
          vert_maps[vid] = vmap
        end

        out = [] of DaePrimTemplate
        prim_idx = 0
        ["triangles", "polylist", "polygons"].each do |ptag|
          each_child_elem(mesh_el, ptag) do |pel|
            mat_sym = pel["material"]? || ""
            pos_src = ""
            pos_off = 0
            nrm_src = ""
            nrm_off = -1
            uv_src = ""
            uv_off = -1
            col_src = ""
            col_off = -1
            max_off = 0

            each_child_elem(pel, "input") do |inp|
              sem = inp["semantic"]? || ""
              src = (inp["source"]? || "").lstrip('#')
              off = inp["offset"]?.try(&.to_i?) || 0
              set_num = inp["set"]?.try(&.to_i?) || 0
              max_off = off if off > max_off

              case sem
              when "VERTEX"
                if vm = vert_maps[src]?
                  if ps = vm["POSITION"]?
                    pos_src = ps
                    pos_off = off
                  end
                  if (ns = vm["NORMAL"]?) && nrm_src.empty?
                    nrm_src = ns
                    nrm_off = off
                  end
                  if (us = vm["TEXCOORD"]?) && uv_src.empty?
                    uv_src = us
                    uv_off = off
                  end
                  if (cs = vm["COLOR"]?) && col_src.empty?
                    col_src = cs
                    col_off = off
                  end
                end
              when "POSITION"
                pos_src = src
                pos_off = off
              when "NORMAL"
                nrm_src = src
                nrm_off = off
              when "TEXCOORD"
                if uv_src.empty? || set_num == 0
                  uv_src = src
                  uv_off = off
                end
              when "COLOR"
                if col_src.empty? || set_num == 0
                  col_src = src
                  col_off = off
                end
              end
            end

            pos_tuple = sources[pos_src]?
            next unless pos_tuple
            pos_arr, pos_stride = pos_tuple
            nrm_arr, nrm_stride = sources[nrm_src]? || {[] of Float32, 3}
            uv_arr, uv_stride = sources[uv_src]? || {[] of Float32, 2}
            col_arr, col_stride = sources[col_src]? || {[] of Float32, 3}
            idx_stride = max_off + 1

            # Build polygon index tuples
            poly_vert_counts = [] of Int32
            p_indices = [] of Int32

            case ptag
            when "triangles"
              each_child_elem(pel, "p") { |p_el| p_indices.concat(parse_ints(p_el.content)) }
              tri_cnt = p_indices.size // (idx_stride * 3)
              tri_cnt.times { poly_vert_counts << 3 }
            when "polylist"
              each_child_elem(pel, "vcount") { |vc_el| poly_vert_counts = parse_ints(vc_el.content) }
              each_child_elem(pel, "p") { |p_el| p_indices = parse_ints(p_el.content) }
            when "polygons"
              each_child_elem(pel, "p") do |p_el|
                pts = parse_ints(p_el.content)
                vc = pts.size // idx_stride
                if vc >= 3
                  poly_vert_counts << vc
                  p_indices.concat(pts[0, vc * idx_stride])
                end
              end
            end

            next if poly_vert_counts.empty? || p_indices.empty?

            cur_mesh = Mesh.new("#{geo_name}_#{prim_idx}")
            dedup = Hash(StaticArray(Int32, 4), UInt16).new
            cursor = 0
            has_normals = !nrm_arr.empty? && nrm_off >= 0
            has_colors = !col_arr.empty? && col_off >= 0

            flush_chunk = -> {
              if cur_mesh.indices.size >= 3
                MeshImporter.compute_flat_normals!(cur_mesh) unless has_normals
                out << DaePrimTemplate.new(cur_mesh.name, mat_sym, cur_mesh)
                prim_idx += 1
              end
              cur_mesh = Mesh.new("#{geo_name}_#{prim_idx}")
              dedup.clear
            }

            poly_vert_counts.each do |vc|
              break if cursor + vc * idx_stride > p_indices.size
              if vc >= 3
                (1...(vc - 1)).each do |fi|
                  if cur_mesh.vertex_count + 3 > 65000
                    flush_chunk.call
                  end

                  tri_slots = StaticArray[0, fi, fi + 1]
                  3.times do |k|
                    v_base = cursor + tri_slots[k] * idx_stride
                    pi = p_indices[v_base + pos_off]? || 0
                    ni = has_normals ? (p_indices[v_base + nrm_off]? || 0) : -1
                    ui = (!uv_arr.empty? && uv_off >= 0) ? (p_indices[v_base + uv_off]? || 0) : -1
                    ci = has_colors ? (p_indices[v_base + col_off]? || 0) : -1

                    key = StaticArray[pi, ni, ui, ci]
                    if !has_normals
                      # Keep unshared vertices when computing flat geometric normals
                      vi = append_dae_vertex!(cur_mesh, pi, ni, ui, ci, pos_arr, pos_stride, nrm_arr, nrm_stride, uv_arr, uv_stride, col_arr, col_stride, has_colors)
                      cur_mesh.indices << vi
                    elsif existing = dedup[key]?
                      cur_mesh.indices << existing
                    else
                      vi = append_dae_vertex!(cur_mesh, pi, ni, ui, ci, pos_arr, pos_stride, nrm_arr, nrm_stride, uv_arr, uv_stride, col_arr, col_stride, has_colors)
                      dedup[key] = vi
                      cur_mesh.indices << vi
                    end
                  end
                end
              end
              cursor += vc * idx_stride
            end

            flush_chunk.call
          end
        end
        out
      end

      private def self.append_dae_vertex!(
        mesh : Mesh,
        pi : Int32,
        ni : Int32,
        ui : Int32,
        ci : Int32,
        pos_arr : Array(Float32),
        pos_stride : Int32,
        nrm_arr : Array(Float32),
        nrm_stride : Int32,
        uv_arr : Array(Float32),
        uv_stride : Int32,
        col_arr : Array(Float32),
        col_stride : Int32,
        has_colors : Bool,
      ) : UInt16
        vi = mesh.vertex_count.to_u16
        px = pos_arr[pi * pos_stride]? || 0.0_f32
        py = pos_arr[pi * pos_stride + 1]? || 0.0_f32
        pz = pos_arr[pi * pos_stride + 2]? || 0.0_f32
        mesh.vertices << px << py << pz
        mesh.bounds.update(px, py, pz)

        if ni >= 0 && !nrm_arr.empty?
          nx = nrm_arr[ni * nrm_stride]? || 0.0_f32
          ny = nrm_arr[ni * nrm_stride + 1]? || 1.0_f32
          nz = nrm_arr[ni * nrm_stride + 2]? || 0.0_f32
          mesh.normals << nx << ny << nz
        else
          mesh.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
        end

        if ui >= 0 && !uv_arr.empty?
          tu = uv_arr[ui * uv_stride]? || 0.0_f32
          tv = uv_arr[ui * uv_stride + 1]? || 0.0_f32
          # Collada UV origin is bottom-left; flip V to PS2 GS top-left
          mesh.texcoords << tu << (1.0_f32 - tv)
        else
          mesh.texcoords << 0.0_f32 << 0.0_f32
        end

        if has_colors && ci >= 0 && !col_arr.empty?
          cr = ((col_arr[ci * col_stride]? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          cg = ((col_arr[ci * col_stride + 1]? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          cb = ((col_arr[ci * col_stride + 2]? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          ca = col_stride >= 4 ? ((col_arr[ci * col_stride + 3]? || 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8 : 255_u8
          mesh.colors << cr << cg << cb << ca
        end
        vi
      end

      private def self.traverse_dae_node(
        node_el : DaeXmlNode,
        parent_mat : StaticArray(Float32, 16),
        geometries : Hash(String, Array(DaePrimTemplate)),
        mat_id_to_idx : Hash(String, Int32),
        lib_nodes : Hash(String, DaeXmlNode),
        model : Model,
        visited : Set(String),
        depth : Int32,
      ) : Bool
        return false if depth > 64
        local_mat = MeshImporter.mat4_identity

        # Collada applies node transform elements in document order
        child = node_el.first_element_child
        while child
          case child.name
          when "matrix"
            vals = parse_floats(child.content)
            if vals.size >= 16
              # Collada <matrix> is row-major; convert to column-major
              m = StaticArray[
                vals[0], vals[4], vals[8], vals[12],
                vals[1], vals[5], vals[9], vals[13],
                vals[2], vals[6], vals[10], vals[14],
                vals[3], vals[7], vals[11], vals[15],
              ]
              local_mat = MeshImporter.mat4_mul(local_mat, m)
            end
          when "translate"
            vals = parse_floats(child.content)
            if vals.size >= 3
              t = StaticArray[
                1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32,
                0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32,
                0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32,
                vals[0], vals[1], vals[2], 1.0_f32,
              ]
              local_mat = MeshImporter.mat4_mul(local_mat, t)
            end
          when "scale"
            vals = parse_floats(child.content)
            if vals.size >= 3
              s = StaticArray[
                vals[0], 0.0_f32, 0.0_f32, 0.0_f32,
                0.0_f32, vals[1], 0.0_f32, 0.0_f32,
                0.0_f32, 0.0_f32, vals[2], 0.0_f32,
                0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
              ]
              local_mat = MeshImporter.mat4_mul(local_mat, s)
            end
          when "rotate"
            vals = parse_floats(child.content)
            if vals.size >= 4
              ax, ay, az, deg = vals[0], vals[1], vals[2], vals[3]
              len = ::Math.sqrt((ax * ax + ay * ay + az * az).to_f64).to_f32
              if len > 0.0001_f32
                ax /= len
                ay /= len
                az /= len
                rad = deg * (::Math::PI.to_f32 / 180.0_f32)
                c = ::Math.cos(rad.to_f64).to_f32
                s = ::Math.sin(rad.to_f64).to_f32
                omc = 1.0_f32 - c
                r = StaticArray[
                  c + ax * ax * omc, ay * ax * omc + az * s, az * ax * omc - ay * s, 0.0_f32,
                  ax * ay * omc - az * s, c + ay * ay * omc, az * ay * omc + ax * s, 0.0_f32,
                  ax * az * omc + ay * s, ay * az * omc - ax * s, c + az * az * omc, 0.0_f32,
                  0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32,
                ]
                local_mat = MeshImporter.mat4_mul(local_mat, r)
              end
            end
          end
          child = child.next_element
        end

        world_mat = MeshImporter.mat4_mul(parent_mat, local_mat)
        emitted = false

        each_child_elem(node_el, "instance_geometry") do |ig|
          gid = (ig["url"]? || "").lstrip('#')
          prims = geometries[gid]? || next

          sym_binds = Hash(String, String).new
          each_child_elem(ig, "bind_material") do |bm|
            each_child_elem(bm, "technique_common") do |tc|
              each_child_elem(tc, "instance_material") do |im|
                sym = im["symbol"]? || ""
                tgt = (im["target"]? || "").lstrip('#')
                sym_binds[sym] = tgt unless sym.empty? || tgt.empty?
              end
            end
          end

          nname = node_el["name"]? || node_el["id"]? || gid
          prims.each do |pt|
            mat_idx = resolve_dae_material(pt.mat_symbol, sym_binds, mat_id_to_idx, model)
            emit_transformed_template(pt.mesh, "#{nname}_#{pt.name}", mat_idx, world_mat, model)
            emitted = true
          end
        end

        each_child_elem(node_el, "instance_node") do |in_el|
          ref_id = (in_el["url"]? || "").lstrip('#')
          if !ref_id.empty? && !visited.includes?(ref_id) && (target_nd = lib_nodes[ref_id]?)
            visited << ref_id
            emitted = true if traverse_dae_node(target_nd, world_mat, geometries, mat_id_to_idx, lib_nodes, model, visited, depth + 1)
            visited.delete(ref_id)
          end
        end

        each_child_elem(node_el, "node") do |child_nd|
          emitted = true if traverse_dae_node(child_nd, world_mat, geometries, mat_id_to_idx, lib_nodes, model, visited, depth + 1)
        end

        emitted
      end

      private def self.resolve_dae_material(
        mat_symbol : String,
        sym_binds : Hash(String, String)?,
        mat_id_to_idx : Hash(String, Int32),
        model : Model,
      ) : Int32
        if !mat_symbol.empty?
          if binds = sym_binds
            if tgt = binds[mat_symbol]?
              if idx = mat_id_to_idx[tgt]?
                return idx
              end
            end
          end
          if idx = mat_id_to_idx[mat_symbol]?
            return idx
          end
        end
        0
      end

      private def self.emit_transformed_template(
        tmpl : Mesh,
        mesh_name : String,
        mat_idx : Int32,
        world_mat : StaticArray(Float32, 16),
        model : Model,
      ) : Nil
        dst = Mesh.new(mesh_name, mat_idx)
        MeshImporter.transform_and_append!(dst, tmpl, world_mat)
        return if dst.indices.empty?
        model.meshes << dst
      end
    end

    # Pure-Crystal Binary & ASCII STL (`.stl`) 3D Mesh Importer.
    module StlImporter
      def self.import(bytes : Bytes, name : String = "stl_model", z_up_to_y_up : Bool = true) : Model
        model = Model.new(name)
        mat = Material.new("stl_surface", "", StaticArray[224_u8, 228_u8, 236_u8, 255_u8])
        model.materials << mat
        return model if bytes.size < 16

        if binary_stl?(bytes)
          parse_binary_stl(bytes, name, z_up_to_y_up, model)
        else
          parse_ascii_stl(String.new(bytes), name, z_up_to_y_up, model)
        end

        model.recalculate_bounds
        model
      end

      private def self.binary_stl?(bytes : Bytes) : Bool
        return false if bytes.size < 84
        tri_count = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[80, 4]).to_u64
        expected = 84_u64 + tri_count * 50_u64
        return true if tri_count > 0 && expected == bytes.size.to_u64

        # Skip optional UTF-8 BOM + leading whitespace before checking for ASCII "solid" keyword
        off = 0
        if bytes.size >= 3 && bytes[0] == 0xEF_u8 && bytes[1] == 0xBB_u8 && bytes[2] == 0xBF_u8
          off = 3
        end
        while off < bytes.size && (bytes[off] == 32_u8 || bytes[off] == 9_u8 || bytes[off] == 10_u8 || bytes[off] == 13_u8)
          off += 1
        end
        starts_solid = (off + 5 <= bytes.size) && (bytes[off, 5] == "solid".to_slice)
        return true if bytes.size > 100 && !starts_solid

        sample_end = ::Math.min(bytes.size, 512)
        (84...sample_end).any? { |i| b = bytes[i]; b == 0_u8 || (b < 9_u8) }
      end

      private def self.parse_binary_stl(bytes : Bytes, name : String, z_up_to_y_up : Bool, model : Model) : Nil
        return if bytes.size < 84
        tri_count = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[80, 4]).to_i
        max_tris = (bytes.size - 84) // 50
        tri_count = ::Math.min(tri_count, max_tris)
        return if tri_count <= 0

        chunk_idx = 0
        cur_mesh = Mesh.new(name, 0)
        weld_map = Hash(StaticArray(Int32, 6), UInt16).new

        tri_count.times do |ti|
          if cur_mesh.vertex_count + 3 > 65000
            model.meshes << cur_mesh unless cur_mesh.indices.empty?
            chunk_idx += 1
            cur_mesh = Mesh.new("#{name}_#{chunk_idx}", 0)
            weld_map.clear
          end

          off = 84 + ti * 50
          fnx = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off, 4])
          fny = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 4, 4])
          fnz = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 8, 4])

          v0x = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 12, 4])
          v0y = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 16, 4])
          v0z = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 20, 4])

          v1x = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 24, 4])
          v1y = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 28, 4])
          v1z = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 32, 4])

          v2x = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 36, 4])
          v2y = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 40, 4])
          v2z = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 44, 4])

          append_stl_triangle!(cur_mesh, weld_map, v0x, v0y, v0z, v1x, v1y, v1z, v2x, v2y, v2z, fnx, fny, fnz, z_up_to_y_up)
        end

        model.meshes << cur_mesh unless cur_mesh.indices.empty?
      end

      private def self.parse_ascii_stl(content : String, name : String, z_up_to_y_up : Bool, model : Model) : Nil
        chunk_idx = 0
        cur_mesh = Mesh.new(name, 0)
        weld_map = Hash(StaticArray(Int32, 6), UInt16).new

        fnx = 0.0_f32
        fny = 0.0_f32
        fnz = 0.0_f32
        verts = StaticArray[0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
        v_collected = 0

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty?
          if line.starts_with?("facet")
            parts = line.split(/\s+/)
            if parts.size >= 5 && parts[1] == "normal"
              fnx = parts[2].to_f32? || 0.0_f32
              fny = parts[3].to_f32? || 0.0_f32
              fnz = parts[4].to_f32? || 0.0_f32
            else
              fnx = fny = fnz = 0.0_f32
            end
            v_collected = 0
          elsif line.starts_with?("vertex")
            parts = line.split(/\s+/)
            if parts.size >= 4 && v_collected < 3
              verts[v_collected * 3] = parts[1].to_f32? || 0.0_f32
              verts[v_collected * 3 + 1] = parts[2].to_f32? || 0.0_f32
              verts[v_collected * 3 + 2] = parts[3].to_f32? || 0.0_f32
              v_collected += 1
              if v_collected == 3
                if cur_mesh.vertex_count + 3 > 65000
                  model.meshes << cur_mesh unless cur_mesh.indices.empty?
                  chunk_idx += 1
                  cur_mesh = Mesh.new("#{name}_#{chunk_idx}", 0)
                  weld_map.clear
                end
                append_stl_triangle!(
                  cur_mesh, weld_map,
                  verts[0], verts[1], verts[2],
                  verts[3], verts[4], verts[5],
                  verts[6], verts[7], verts[8],
                  fnx, fny, fnz, z_up_to_y_up
                )
              end
            end
          end
        end

        model.meshes << cur_mesh unless cur_mesh.indices.empty?
      end

      private def self.append_stl_triangle!(
        mesh : Mesh,
        weld_map : Hash(StaticArray(Int32, 6), UInt16),
        x0 : Float32, y0 : Float32, z0 : Float32,
        x1 : Float32, y1 : Float32, z1 : Float32,
        x2 : Float32, y2 : Float32, z2 : Float32,
        nx : Float32, ny : Float32, nz : Float32,
        z_up_to_y_up : Bool,
      ) : Nil
        return unless x0.finite? && y0.finite? && z0.finite? && x1.finite? && y1.finite? && z1.finite? && x2.finite? && y2.finite? && z2.finite?
        return if x0.abs > 1.0e5_f32 || y0.abs > 1.0e5_f32 || z0.abs > 1.0e5_f32 ||
                  x1.abs > 1.0e5_f32 || y1.abs > 1.0e5_f32 || z1.abs > 1.0e5_f32 ||
                  x2.abs > 1.0e5_f32 || y2.abs > 1.0e5_f32 || z2.abs > 1.0e5_f32

        if z_up_to_y_up
          x0, y0, z0 = x0, z0, -y0
          x1, y1, z1 = x1, z1, -y1
          x2, y2, z2 = x2, z2, -y2
          nx, ny, nz = nx, nz, -ny
        end

        nlen_sq = nx * nx + ny * ny + nz * nz
        if !nlen_sq.finite? || nlen_sq < 0.0001_f32
          e1x = x1 - x0
          e1y = y1 - y0
          e1z = z1 - z0
          e2x = x2 - x0
          e2y = y2 - y0
          e2z = z2 - z0
          nx = e1y * e2z - e1z * e2y
          ny = e1z * e2x - e1x * e2z
          nz = e1x * e2y - e1y * e2x
          nlen_sq = nx * nx + ny * ny + nz * nz
        end

        if nlen_sq > 1.0e-12_f32
          inv_l = 1.0_f32 / ::Math.sqrt(nlen_sq.to_f64).to_f32
          nx *= inv_l
          ny *= inv_l
          nz *= inv_l
        else
          nx = 0.0_f32
          ny = 1.0_f32
          nz = 0.0_f32
        end

        qnx = (nx * 1024.0_f32).round.to_i
        qny = (ny * 1024.0_f32).round.to_i
        qnz = (nz * 1024.0_f32).round.to_i

        pts = StaticArray[{x0, y0, z0}, {x1, y1, z1}, {x2, y2, z2}]
        3.times do |k|
          px, py, pz = pts[k]
          key = StaticArray[
            (px * 10000.0_f32).round.to_i,
            (py * 10000.0_f32).round.to_i,
            (pz * 10000.0_f32).round.to_i,
            qnx, qny, qnz,
          ]
          if existing = weld_map[key]?
            mesh.indices << existing
          else
            vi = mesh.vertex_count.to_u16
            mesh.vertices << px << py << pz
            mesh.normals << nx << ny << nz
            mesh.texcoords << (px * 0.5_f32 + 0.5_f32) << (pz * 0.5_f32 + 0.5_f32)
            mesh.bounds.update(px, py, pz)
            weld_map[key] = vi
            mesh.indices << vi
          end
        end
      end
    end
  end
end
