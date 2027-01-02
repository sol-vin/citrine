require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"
require "../stdlib_prelude"

module Citrine
  # AST transformer substituting generic type parameters (`T -> Int32`, `A -> String`)
  # across field declarations, method restrictions, return types, casts, and nested generics.
  class GenericSubstituter < Crystal::Transformer
    def initialize(@type_map : Hash(String, Crystal::ASTNode), @compiler : BytecodeCompiler)
    end

    def transform(node : Crystal::Path)
      if node.names.size == 1 && (sub = @type_map[node.names[0]]?)
        return sub.clone
      elsif node.names.size >= 2 && (sub = @type_map[node.names[0]]?) && sub.is_a?(Crystal::Path)
        return Crystal::Path.new(sub.names + node.names[1..-1], node.global?)
      end
      node
    end

    def transform(node : Crystal::Metaclass)
      Crystal::Metaclass.new(node.name.transform(self))
    end

    def transform(node : Crystal::Generic)
      new_type_vars = [] of Crystal::ASTNode
      node.type_vars.each do |tv|
        if tv.is_a?(Crystal::Splat)
          inner_sp = tv.exp.transform(self)
          if inner_sp.is_a?(Crystal::Generic) && inner_sp.name.to_s.gsub(/^::/, "") == "Tuple"
            new_type_vars.concat(inner_sp.type_vars)
          elsif inner_sp.is_a?(Crystal::Path) && inner_sp.names == ["Tuple"]
            # empty variadic tuple `*T` -> 0 elements
          else
            new_type_vars << inner_sp
          end
        else
          new_type_vars << tv.transform(self).as(Crystal::ASTNode)
        end
      end
      g = Crystal::Generic.new(node.name, new_type_vars)
      base_name = node.name.to_s.gsub(/^::/, "")
      if @compiler.generic_template_exists?(base_name)
        concrete = @compiler.ensure_generic_instantiated(base_name, new_type_vars.map(&.to_s))
        return Crystal::Path.new([concrete])
      elsif @compiler.generic_module_exists?(base_name)
        concrete_mod = @compiler.ensure_generic_module_instantiated(base_name, new_type_vars.map(&.to_s))
        return Crystal::Path.new([concrete_mod])
      end
      g
    end

    def transform(node : Crystal::Call)
      new_obj = node.obj.try { |o| o.transform(self).as(Crystal::ASTNode) }
      new_args = node.args.map { |a| a.transform(self).as(Crystal::ASTNode) }
      new_block = node.block.try { |b| b.transform(self).as(Crystal::Block) }
      new_barg = node.block_arg.try { |ba| ba.transform(self).as(Crystal::ASTNode) }
      new_named = node.named_args.try(&.map do |na|
        Crystal::NamedArgument.new(na.name, na.value.transform(self).as(Crystal::ASTNode))
      end)
      res = Crystal::Call.new(new_obj, node.name, new_args, block: new_block, block_arg: new_barg, named_args: new_named, global: node.global?)
      res.has_parentheses = node.has_parentheses?
      res
    end
  end

  class BytecodeCompiler
    def generic_template_exists?(name : String) : Bool
      prog = @program
      return false unless prog
      clean = name.gsub(/^::/, "")
      prog.generic_structs.has_key?(clean) || prog.generic_structs.has_key?(clean.split("::").last)
    end

    def generic_module_exists?(name : String) : Bool
      prog = @program
      return false unless prog
      clean = name.gsub(/^::/, "")
      prog.generic_modules.has_key?(clean) || prog.generic_modules.has_key?(clean.split("::").last)
    end

    def parse_generic_type_arg_node(concrete_str : String) : Crystal::ASTNode
      s = concrete_str.strip
      if s.matches?(/\A-?(?:0x[0-9a-fA-F_]+|0b[01_]+|0o[0-7_]+|\d[\d_]*)\z/)
        return Crystal::NumberLiteral.new(s.gsub("_", ""))
      elsif s.starts_with?(":") && !s.starts_with?("::")
        return Crystal::SymbolLiteral.new(s[1..-1])
      elsif s == "true" || s == "false"
        return Crystal::BoolLiteral.new(s == "true")
      end
      begin
        Crystal::Parser.parse("x : #{s}").as(Crystal::TypeDeclaration).declared_type
      rescue
        Crystal::Path.new([s])
      end
    end

    private def build_generic_type_map(
      tvs : Array(String),
      splat_idx : Int32?,
      norm_args : Array(String),
    ) : Hash(String, Crystal::ASTNode)
      type_map = Hash(String, Crystal::ASTNode).new
      if si = splat_idx
        post_count = tvs.size - si - 1
        post_count = 0 if post_count < 0
        si.times do |i|
          type_map[tvs[i]] = parse_generic_type_arg_node(norm_args[i]? || "Int32")
        end
        splat_end = norm_args.size - post_count
        splat_end = si if splat_end < si
        mid_strs = splat_end <= norm_args.size ? norm_args[si...splat_end] : [] of String
        mid_nodes = mid_strs.map { |ms| parse_generic_type_arg_node(ms) }
        tuple_node : Crystal::ASTNode = mid_nodes.empty? ? Crystal::Path.new(["Tuple"]) : Crystal::Generic.new(Crystal::Path.new(["Tuple"]), mid_nodes)
        type_map[tvs[si]] = tuple_node
        post_count.times do |k|
          tv_i = si + 1 + k
          arg_i = splat_end + k
          type_map[tvs[tv_i]] = parse_generic_type_arg_node(norm_args[arg_i]? || "Int32")
        end
      else
        tvs.each_with_index do |tv, idx|
          concrete_str = norm_args[idx]? || "Int32"
          type_map[tv] = parse_generic_type_arg_node(concrete_str)
        end
      end
      type_map
    end

    def mangle_generic_name(base_name : String, type_args : Array(String)) : String
      clean_base = base_name.gsub(/^::/, "").gsub("::", "_")
      if type_args.empty?
        return "#{clean_base}__Empty"
      end
      clean_args = type_args.map do |ta|
        normalize_type_name(ta).gsub(/[^a-zA-Z0-9_]/, "_")
      end
      "#{clean_base}__#{clean_args.join("__")}"
    end

    def ensure_generic_instantiated(base_name : String, raw_type_args : Array(String)) : String
      prog = @program
      clean_base = base_name.gsub(/^::/, "")
      return clean_base unless prog
      tmpl = prog.generic_structs[clean_base]? || prog.generic_structs[clean_base.split("::").last]?
      return clean_base unless tmpl

      norm_args = raw_type_args.map { |ta| ta.strip.matches?(/\A-?\d[\d_]*\z/) ? ta.strip.gsub("_", "") : normalize_type_name(ta) }
      mangled = mangle_generic_name(clean_base, norm_args)
      if prog.structs.has_key?(mangled)
        if @classes.size > 0 && !@classes.has_key?(mangled) && !prog.structs[mangled].body.is_a?(Crystal::Nop)
          ensure_class_extracted(mangled, prog)
        end
        return mangled
      end

      prog.structs[mangled] = Crystal::ClassDef.new(Crystal::Path.new([mangled]), Crystal::Nop.new, nil, nil, tmpl.abstract?, tmpl.struct?)

      type_map = build_generic_type_map(tmpl.type_vars || [] of String, tmpl.splat_index, norm_args)

      subst = GenericSubstituter.new(type_map, self)
      new_body = tmpl.body.clone.transform(subst)
      new_sc = tmpl.superclass.try { |sc| sc.clone.transform(subst).as(Crystal::ASTNode) }
      specialized = Crystal::ClassDef.new(
        Crystal::Path.new([mangled]),
        new_body,
        new_sc,
        nil,
        tmpl.abstract?,
        tmpl.struct?
      )
      prog.structs[mangled] = specialized

      scan_and_instantiate_generics(new_sc)
      scan_and_instantiate_generics(new_body)
      if @classes.size > 0 && !@classes.has_key?(mangled)
        ensure_class_extracted(mangled, prog)
        compile_newly_extracted_class_methods!(mangled) if @compiling_functions
      end
      mangled
    end

    def ensure_generic_module_instantiated(base_name : String, raw_type_args : Array(String)) : String
      prog = @program
      clean_base = base_name.gsub(/^::/, "")
      return clean_base unless prog
      tmpl = prog.generic_modules[clean_base]? || prog.generic_modules[clean_base.split("::").last]?
      return clean_base unless tmpl

      norm_args = raw_type_args.map { |ta| ta.strip.matches?(/\A-?\d[\d_]*\z/) ? ta.strip.gsub("_", "") : normalize_type_name(ta) }
      mangled = mangle_generic_name(clean_base, norm_args)
      return mangled if prog.modules.has_key?(mangled)

      prog.modules[mangled] = Crystal::ModuleDef.new(Crystal::Path.new([mangled]), Crystal::Nop.new)
      type_map = build_generic_type_map(tmpl.type_vars || [] of String, tmpl.splat_index, norm_args)
      subst = GenericSubstituter.new(type_map, self)
      new_body = tmpl.body.clone.transform(subst)
      spec_mod = Crystal::ModuleDef.new(Crystal::Path.new([mangled]), new_body)
      prog.modules[mangled] = spec_mod

      scan_and_instantiate_generics(new_body)
      if !@modules.has_key?(mangled)
        mod_info = ModuleInfo.new((@modules.size + 500).to_u32, mangled)
        extract_module_members(spec_mod, mangled, mod_info)
        @modules[mangled] = mod_info
      end
      mangled
    end

    private def compile_newly_extracted_class_methods!(cls_name : String) : Nil
      return unless cls_info = @classes[cls_name]?
      pending_defs = [] of Tuple(String, Crystal::Def)
      @program_defs.each do |k, d|
        next unless k.starts_with?("#{cls_name}#") || k.starts_with?("#{cls_name}.") || k.starts_with?("#{cls_name}::")
        unless @function_indices.has_key?(k)
          cid = canonical_def_identity(k, d)
          if existing_idx = @canonical_def_indices[cid]?
            @function_indices[k] = existing_idx
            next
          end
          raw_args = d.args.map(&.name)
          argc = if k.includes?("#") && (raw_args.empty? || raw_args.first != "self")
                   (raw_args.size + 1).to_u8
                 else
                   raw_args.size.to_u8
                 end
          idx = register_compiled_function(CompiledFunction.new(k, argc))
          @canonical_def_indices[cid] = idx
          pending_defs << {k, d}
        end
      end
      # Inherit superclass methods onto late-instantiated generic classes
      anc_name = cls_info.superclass_name
      seen_anc = Set(String).new
      while anc_name && !seen_anc.includes?(anc_name)
        seen_anc << anc_name
        if sc_info = @classes[anc_name]?
          sc_info.methods.each do |m_name, m_def|
            unless cls_info.methods.has_key?(m_name)
              cls_info.methods[m_name] = m_def
              fn_name = "#{cls_name}##{m_name}"
              conv_args = m_def.args.reject { |a| a.name == "self" }
              register_overloaded_def(fn_name, conv_args, m_def)
              @program_defs.each do |k, d|
                if k == fn_name || k.starts_with?("#{fn_name}$")
                  unless @function_indices.has_key?(k)
                    argc = (d.args.first?.try(&.name) == "self" ? d.args.size : d.args.size + 1).to_u8
                    register_compiled_function(CompiledFunction.new(k, argc))
                    pending_defs << {k, d}
                  end
                end
              end
            end
          end
          sc_info.method_return_types.each { |m_name, r_t| cls_info.method_return_types[m_name] ||= r_t }
          anc_name = sc_info.superclass_name
        else
          break
        end
      end
      resolve_class_delegates!(cls_info)
      pending_defs.each do |(k, d)|
        compile_function(d, k)
      end
    end

    # Unifies an AST type pattern (e.g. `T`, `Array(T)`, `T.class`, `Tuple(A, B)`) against a concrete inferred type string
    private def unify_type_pattern(
      pattern : Crystal::ASTNode?,
      concrete_type : String?,
      call_arg_ast : Crystal::ASTNode?,
      target_vars : Set(String),
      bindings : Hash(String, String),
    ) : Nil
      return unless pattern
      case pattern
      when Crystal::Metaclass
        inner = pattern.name.to_s.strip
        if target_vars.includes?(inner) && call_arg_ast
          if call_arg_ast.is_a?(Crystal::Path) || call_arg_ast.is_a?(Crystal::Generic)
            bindings[inner] ||= normalize_type_name(call_arg_ast.to_s)
          end
        end
      when Crystal::Path
        pname = pattern.names.join("::")
        if target_vars.includes?(pname) && concrete_type && concrete_type != "Nil"
          bindings[pname] ||= concrete_type
        end
      when Crystal::Generic
        return unless concrete_type
        if paren = concrete_type.index('(')
          if concrete_type.ends_with?(")")
            c_args = split_top_level_type_args(concrete_type[(paren + 1)...-1])
            pattern.type_vars.each_with_index do |ptv, i|
              unify_type_pattern(ptv, c_args[i]?, nil, target_vars, bindings)
            end
          end
        elsif concrete_type.includes?("__")
          parts = concrete_type.split("__")
          c_args = parts[1..-1]
          pattern.type_vars.each_with_index do |ptv, i|
            unify_type_pattern(ptv, c_args[i]?, nil, target_vars, bindings)
          end
        end
      end
    end

    def infer_generic_ctor_type_args(
      tmpl : Crystal::ClassDef,
      call_args : Array(Crystal::ASTNode),
      named_args : Array(Crystal::NamedArgument)? = nil,
    ) : Array(String)
      tvs = tmpl.type_vars || [] of String
      return [] of String if tvs.empty?

      if si = tmpl.splat_index
        # For variadic `*T`, check if `initialize` takes `*elems : *T` or positional args after prefix
        body_nodes = tmpl.body.is_a?(Crystal::Expressions) ? tmpl.body.as(Crystal::Expressions).expressions : [tmpl.body]
        init_def = body_nodes.find { |n| n.is_a?(Crystal::Def) && n.as(Crystal::Def).name == "initialize" }.as?(Crystal::Def)
        if init_def && init_def.args.size == si + 1 && init_def.splat_index == si
          out_v = [] of String
          call_args.each { |ca| out_v << (infer_expr_type(ca) || "Int32") }
          return out_v
        end
      end

      tv_set = tvs.to_set
      bindings = Hash(String, String).new
      body_nodes = tmpl.body.is_a?(Crystal::Expressions) ? tmpl.body.as(Crystal::Expressions).expressions : [tmpl.body]

      # Collect field type restrictions (`property value : T`, `@first : K`)
      field_patterns = Hash(String, Crystal::ASTNode).new
      body_nodes.each do |bn|
        raw_bn = bn.is_a?(Crystal::VisibilityModifier) ? bn.as(Crystal::VisibilityModifier).exp : bn
        if raw_bn.is_a?(Crystal::TypeDeclaration)
          field_patterns[raw_bn.var.to_s.gsub(/^@/, "")] = raw_bn.declared_type
        elsif raw_bn.is_a?(Crystal::Call) && ["property", "getter", "setter", "property?", "getter?", "property!", "getter!"].includes?(raw_bn.name)
          raw_bn.args.each do |pa|
            if pa.is_a?(Crystal::TypeDeclaration)
              field_patterns[pa.var.to_s.gsub(/^@/, "")] = pa.declared_type
            end
          end
        end
      end

      init_defs = body_nodes.select(Crystal::Def).select { |d| d.name == "initialize" }
      init_def = init_defs.find { |d| call_args.size <= d.args.size } || init_defs.first?
      if idef = init_def
        call_args.each_with_index do |carg, idx|
          break unless param = idef.args[idx]?
          clean_p = param.name.gsub(/^@/, "")
          pat = param.restriction || field_patterns[clean_p]?
          unify_type_pattern(pat, infer_expr_type(carg), carg, tv_set, bindings)
        end
        named_args.try(&.each do |na|
          if param = idef.args.find { |a| a.name.gsub(/^@/, "") == na.name || a.external_name.gsub(/^@/, "") == na.name }
            clean_p = param.name.gsub(/^@/, "")
            pat = param.restriction || field_patterns[clean_p]?
            unify_type_pattern(pat, infer_expr_type(na.value), na.value, tv_set, bindings)
          end
        end)
      end

      tvs.map_with_index do |tv, idx|
        bindings[tv]? || infer_expr_type(call_args[idx]?) || "Int32"
      end
    end

    def specialize_forall_method_if_needed(
      base_fn_key : String,
      def_node : Crystal::Def?,
      call_node : Crystal::Call,
    ) : String?
      return nil unless def_node
      fvars = def_node.free_vars
      return nil unless fvars && !fvars.empty?

      fv_set = fvars.to_set
      bindings = Hash(String, String).new
      raw_params = def_node.args.reject { |a| a.name == "self" }
      call_node.args.each_with_index do |carg, idx|
        next unless param = raw_params[idx]?
        unify_type_pattern(param.restriction, infer_expr_type(carg), carg, fv_set, bindings)
      end
      call_node.named_args.try(&.each do |na|
        if param = raw_params.find { |a| a.name.gsub(/^@/, "") == na.name || a.external_name.gsub(/^@/, "") == na.name }
          unify_type_pattern(param.restriction, infer_expr_type(na.value), na.value, fv_set, bindings)
        end
      end)

      concrete_fargs = fvars.map { |fv| bindings[fv]? || "Int32" }
      spec_base = mangle_generic_name("#{base_fn_key.split('$').first}__forall", concrete_fargs)
      if existing_spec = @program_defs[spec_base]?
        if @compiling_functions && !@function_indices.has_key?(spec_base)
          raw_a0 = existing_spec.args.map(&.name)
          argc0 = if spec_base.includes?("#") && (raw_a0.empty? || raw_a0.first != "self")
                    (raw_a0.size + 1).to_u8
                  else
                    raw_a0.size.to_u8
                  end
          register_compiled_function(CompiledFunction.new(spec_base, argc0))
          compile_function(existing_spec, spec_base)
        end
        return spec_base
      end

      type_map = build_generic_type_map(fvars, nil, concrete_fargs)
      subst = GenericSubstituter.new(type_map, self)

      new_args = def_node.args.map do |a|
        if a.name == "self"
          a
        else
          new_res = a.restriction.try do |r|
            if r.is_a?(Crystal::Metaclass)
              nil # metaclass `Int32` argument passes type ID integer at runtime
            else
              r.clone.transform(subst).as(Crystal::ASTNode)
            end
          end
          new_dv = a.default_value.try { |dv| dv.clone.transform(subst).as(Crystal::ASTNode) }
          Crystal::Arg.new(a.name, default_value: new_dv, restriction: new_res, external_name: a.external_name)
        end
      end
      new_ret = def_node.return_type.try { |rt| rt.clone.transform(subst).as(Crystal::ASTNode) }
      new_body = def_node.body.clone.transform(subst)
      scan_and_instantiate_generics(new_ret)
      scan_and_instantiate_generics(new_body)

      spec_def = Crystal::Def.new(spec_base, new_args, new_body, return_type: new_ret, block_arg: def_node.block_arg, splat_index: def_node.splat_index, double_splat: def_node.double_splat)
      @program_defs[spec_base] = spec_def
      if hash_idx = spec_base.index('#')
        owner_cls = spec_base[0...hash_idx]
        m_only = spec_base[(hash_idx + 1)..-1]
        if ci = @classes[owner_cls]?
          ci.methods[m_only] = spec_def
          if nrt = new_ret
            ci.method_return_types[m_only] = normalize_type_name(nrt.to_s)
          end
        end
      end

      if @compiling_functions && !@function_indices.has_key?(spec_base)
        raw_a = spec_def.args.map(&.name)
        argc = if spec_base.includes?("#") && (raw_a.empty? || raw_a.first != "self")
                 (raw_a.size + 1).to_u8
               else
                 raw_a.size.to_u8
               end
        register_compiled_function(CompiledFunction.new(spec_base, argc))
        compile_function(spec_def, spec_base)
      end
      spec_base
    end

    def find_and_specialize_forall_callee(base_name : String, call_node : Crystal::Call) : String?
      cand_def = @program_defs[base_name]?
      if cand_def.nil?
        prefix = "#{base_name}$"
        @program_defs.each do |k, d|
          if k.starts_with?(prefix) && (fvs = d.free_vars) && !fvs.empty?
            cand_def = d
            break
          end
        end
      end
      if cand_def && (fvs = cand_def.free_vars) && !fvs.empty?
        return specialize_forall_method_if_needed(base_name, cand_def, call_node)
      end
      nil
    end

    # Lazily registers memoized stdlib templates only when referenced by the program.
    private def ensure_builtin_exception_class(program : ParsedProgram)
      unless program.generic_structs.has_key?("Set")
        program.generic_structs["Set"] = StdlibPrelude.set_def
      end
      unless program.generic_structs.has_key?("Deque")
        program.generic_structs["Deque"] = StdlibPrelude.deque_def
      end

      uses_bit_array = StdlibPrelude.program_mentions?(program, "BitArray")
      if uses_bit_array && !program.structs.has_key?("BitArray")
        program.structs["BitArray"] = StdlibPrelude.bit_array_def
      end

      if (StdlibPrelude.program_mentions?(program, "Vector3") || StdlibPrelude.program_mentions?(program, "Camera3D")) && !program.structs.has_key?("Vector3")
        program.structs["Vector3"] = StdlibPrelude.vector3_def
        program.structs["Citrine::Vector3"] ||= program.structs["Vector3"]
      end

      if StdlibPrelude.program_mentions?(program, "Camera3D") && !program.structs.has_key?("Camera3D")
        program.structs["Camera3D"] = StdlibPrelude.camera3d_def
        program.structs["Citrine::Camera3D"] ||= program.structs["Camera3D"]
      end

      uses_sprite_sheet = StdlibPrelude.program_mentions?(program, "SpriteSheet") ||
                          StdlibPrelude.program_mentions?(program, ".sheet(")

      uses_rect = (StdlibPrelude.program_mentions?(program, "Rect") && !(!StdlibPrelude.program_mentions?(program, "Citrine::Rect") && !StdlibPrelude.program_mentions?(program, "Rect.") && !StdlibPrelude.program_mentions?(program, ": Rect") && program.structs.has_key?("Rectangle"))) ||
                  (StdlibPrelude.program_mentions?(program, "Rectangle") && !program.structs.has_key?("Rectangle")) ||
                  StdlibPrelude.program_mentions?(program, "Citrine::Rectangle") ||
                  StdlibPrelude.program_mentions?(program, "draw_rectangle_rec") ||
                  uses_sprite_sheet
      if uses_rect && !program.structs.has_key?("Rect")
        program.structs["Rect"] = StdlibPrelude.rect_def
        program.structs["Rectangle"] = program.structs["Rect"] unless program.structs.has_key?("Rectangle")
        program.structs["Citrine::Rect"] ||= program.structs["Rect"]
        program.structs["Citrine::Rectangle"] ||= program.structs["Rect"]
      end

      if StdlibPrelude.program_mentions?(program, "Random") && !program.structs.has_key?("Random")
        program.structs["Random"] = StdlibPrelude.random_def
        program.structs["Citrine::Random"] ||= program.structs["Random"]
      end

      uses_video_stream = StdlibPrelude.program_mentions?(program, "VideoStream") ||
                          StdlibPrelude.program_mentions?(program, "Citrine::Video") ||
                          (StdlibPrelude.program_mentions?(program, "Video.") && !program.structs.has_key?("Video"))
      if uses_video_stream && !program.structs.has_key?("VideoStream")
        program.structs["VideoStream"] = StdlibPrelude.video_stream_def
        program.structs["Citrine::VideoStream"] ||= program.structs["VideoStream"]
        program.structs["Video"] = program.structs["VideoStream"] unless program.structs.has_key?("Video")
        program.structs["Citrine::Video"] ||= program.structs["VideoStream"]
      end

      uses_music = StdlibPrelude.program_mentions?(program, "Citrine::Music") ||
                   (StdlibPrelude.program_mentions?(program, "Music") && !program.structs.has_key?("Music")) ||
                   StdlibPrelude.program_mentions?(program, "load_music_stream") ||
                   StdlibPrelude.program_mentions?(program, "play_music_stream")
      if uses_music && !program.structs.has_key?("Music")
        program.structs["Music"] = StdlibPrelude.music_def
        program.structs["Citrine::Music"] ||= program.structs["Music"]
      end

      uses_font = StdlibPrelude.program_mentions?(program, "Font")
      if uses_font && !program.structs.has_key?("Font")
        program.structs["Font"] = StdlibPrelude.font_def
        program.structs["Citrine::Font"] ||= program.structs["Font"]
      end

      uses_texture = uses_video_stream || uses_sprite_sheet || StdlibPrelude.program_mentions?(program, "Texture")
      if uses_texture && !program.structs.has_key?("Texture")
        program.structs["Texture"] = StdlibPrelude.texture_def
        program.structs["Citrine::Texture"] ||= program.structs["Texture"]
      end

      if uses_sprite_sheet && !program.structs.has_key?("SpriteSheet")
        program.structs["SpriteSheet"] = StdlibPrelude.sprite_sheet_def
        program.structs["Citrine::SpriteSheet"] ||= program.structs["SpriteSheet"]
      end

      if StdlibPrelude.program_mentions?(program, "Sound") && !program.structs.has_key?("Sound")
        program.structs["Sound"] = StdlibPrelude.sound_def
        program.structs["Citrine::Sound"] ||= program.structs["Sound"]
      end

      uses_file_stream = uses_font ||
                         uses_music ||
                         StdlibPrelude.program_mentions?(program, "FileStream") ||
                         StdlibPrelude.program_mentions?(program, "File::Stream") ||
                         StdlibPrelude.program_mentions?(program, ".open(") ||
                         StdlibPrelude.program_mentions?(program, "File.open")
      if uses_file_stream && !program.structs.has_key?("FileStream")
        program.structs["FileStream"] = StdlibPrelude.file_stream_def
      end

      uses_exceptions = uses_bit_array ||
                        uses_file_stream ||
                        StdlibPrelude.program_mentions?(program, "Exception") ||
                        StdlibPrelude.program_mentions?(program, "DivisionByZeroError") ||
                        StdlibPrelude.program_mentions?(program, "File") ||
                        StdlibPrelude.program_mentions?(program, "raise") ||
                        StdlibPrelude.program_mentions?(program, "rescue") ||
                        StdlibPrelude.program_mentions?(program, "ensure") ||
                        StdlibPrelude.program_mentions?(program, "Set") ||
                        StdlibPrelude.program_mentions?(program, "Deque")

      if uses_exceptions
        program.structs["Exception"] ||= StdlibPrelude.exception_def
        program.structs["DivisionByZeroError"] ||= StdlibPrelude.division_by_zero_def
      end
    end

    private def instantiate_program_generics(program : ParsedProgram)
      return if program.generic_structs.empty? && program.generic_modules.empty? && program.type_aliases.empty?
      program.type_aliases.each_value { |av| scan_and_instantiate_generics(av) }
      program.top_level_nodes.each { |n| scan_and_instantiate_generics(n) }
      program.defs.each_value { |d| scan_and_instantiate_generics(d) }
      program.structs.values.to_a.each { |c| scan_and_instantiate_generics(c) }
      program.modules.values.to_a.each { |m| scan_and_instantiate_generics(m) }
    end

    private def scan_and_instantiate_generics(node : Crystal::ASTNode?)
      return unless node
      case node
      when Crystal::Include, Crystal::Extend
        scan_and_instantiate_generics(node.name)
      when Crystal::Generic
        node.type_vars.each { |tv| scan_and_instantiate_generics(tv) }
        base = node.name.to_s.gsub(/^::/, "")
        if generic_template_exists?(base)
          ensure_generic_instantiated(base, node.type_vars.map(&.to_s))
          if (base == "Deque" || base == "Set") && (prog = @program) && !prog.structs.has_key?("Exception")
            prog.structs["Exception"] = StdlibPrelude.exception_def
          end
        elsif generic_module_exists?(base)
          ensure_generic_module_instantiated(base, node.type_vars.map(&.to_s))
        end
      when Crystal::Expressions
        node.expressions.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::ClassDef
        scan_and_instantiate_generics(node.superclass)
        scan_and_instantiate_generics(node.body)
      when Crystal::ModuleDef
        scan_and_instantiate_generics(node.body)
      when Crystal::Def
        node.args.each { |a| scan_and_instantiate_generics(a.restriction); scan_and_instantiate_generics(a.default_value) }
        scan_and_instantiate_generics(node.return_type)
        scan_and_instantiate_generics(node.body)
      when Crystal::TypeDeclaration
        scan_and_instantiate_generics(node.declared_type)
        scan_and_instantiate_generics(node.value)
      when Crystal::UninitializedVar
        scan_and_instantiate_generics(node.declared_type)
      when Crystal::Assign
        scan_and_instantiate_generics(node.target)
        scan_and_instantiate_generics(node.value)
      when Crystal::OpAssign
        scan_and_instantiate_generics(node.target)
        scan_and_instantiate_generics(node.value)
      when Crystal::MultiAssign
        node.targets.each { |t| scan_and_instantiate_generics(t) }
        node.values.each { |v| scan_and_instantiate_generics(v) }
      when Crystal::If
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.then)
        scan_and_instantiate_generics(node.else)
      when Crystal::Unless
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.then)
        scan_and_instantiate_generics(node.else)
      when Crystal::While
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.body)
      when Crystal::Until
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.body)
      when Crystal::Case
        scan_and_instantiate_generics(node.cond)
        node.whens.each do |w|
          w.conds.each { |c| scan_and_instantiate_generics(c) }
          scan_and_instantiate_generics(w.body)
        end
        scan_and_instantiate_generics(node.else)
      when Crystal::ExceptionHandler
        scan_and_instantiate_generics(node.body)
        node.rescues.try(&.each do |r|
          r.types.try(&.each { |rt| scan_and_instantiate_generics(rt) })
          scan_and_instantiate_generics(r.body)
        end)
        scan_and_instantiate_generics(node.else)
        scan_and_instantiate_generics(node.ensure)
      when Crystal::IsA
        scan_and_instantiate_generics(node.obj)
        scan_and_instantiate_generics(node.const)
      when Crystal::Cast, Crystal::NilableCast
        scan_and_instantiate_generics(node.obj)
        scan_and_instantiate_generics(node.to)
      when Crystal::ArrayLiteral
        if nm = node.name
          if nm.is_a?(Crystal::Generic)
            scan_and_instantiate_generics(nm)
          elsif generic_template_exists?(nm.to_s)
            elem_t = node.of ? normalize_type_name(node.of.to_s) : (infer_expr_type(node.elements.first?) || "Int32")
            ensure_generic_instantiated(nm.to_s, [elem_t])
          end
        end
        scan_and_instantiate_generics(node.of)
        node.elements.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::Select
        node.whens.each do |w|
          w.conds.each { |c| scan_and_instantiate_generics(c) }
          scan_and_instantiate_generics(w.body)
        end
        scan_and_instantiate_generics(node.else)
      when Crystal::OffsetOf
        scan_and_instantiate_generics(node.offsetof_type)
      when Crystal::TypeOf
        node.expressions.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::DoubleSplat, Crystal::SizeOf, Crystal::InstanceSizeOf, Crystal::AlignOf, Crystal::InstanceAlignOf
        scan_and_instantiate_generics(node.exp)
      when Crystal::HashLiteral
        if of_e = node.of
          scan_and_instantiate_generics(of_e.key)
          scan_and_instantiate_generics(of_e.value)
        end
        node.entries.each { |en| scan_and_instantiate_generics(en.key); scan_and_instantiate_generics(en.value) }
      when Crystal::TupleLiteral
        node.elements.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::NamedTupleLiteral
        node.entries.each { |en| scan_and_instantiate_generics(en.value) }
      when Crystal::ProcLiteral
        scan_and_instantiate_generics(node.def)
      when Crystal::Return, Crystal::Break, Crystal::Next, Crystal::Splat
        scan_and_instantiate_generics(node.exp)
      when Crystal::BinaryOp
        scan_and_instantiate_generics(node.left)
        scan_and_instantiate_generics(node.right)
      when Crystal::Call
        scan_and_instantiate_generics(node.obj)
        node.args.each { |a| scan_and_instantiate_generics(a) }
        node.named_args.try(&.each { |na| scan_and_instantiate_generics(na.value) })
        scan_and_instantiate_generics(node.block_arg)
        if blk = node.block
          scan_and_instantiate_generics(blk.body)
        end
      end
    end
  end
end
