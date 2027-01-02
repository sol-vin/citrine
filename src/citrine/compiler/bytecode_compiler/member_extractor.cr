require "compiler/crystal/syntax"
require "./types"

module Citrine
  class PreviousDefRewriter < Crystal::Transformer
    def initialize(
      @prev_call_name : String,
      @default_arg_names : Array(String),
      @is_instance : Bool,
      @receiver_path : Crystal::Path? = nil,
    )
    end

    def transform(node : Crystal::Call)
      if node.obj.nil? && node.name == "previous_def"
        eff_args = if node.args.empty? && !node.has_parentheses?
                     @default_arg_names.map { |an| Crystal::Var.new(an).as(Crystal::ASTNode) }
                   else
                     node.args.map { |a| a.transform(self).as(Crystal::ASTNode) }
                   end
        recv : Crystal::ASTNode? = if @is_instance
          Crystal::Self.new
        elsif rp = @receiver_path
          rp.clone
        else
          nil
        end
        return Crystal::Call.new(recv, @prev_call_name, eff_args, block: node.block, block_arg: node.block_arg, named_args: node.named_args)
      end
      super
    end
  end

  class BytecodeCompiler
    private def def_mentions_previous_def?(node : Crystal::ASTNode?) : Bool
      return false unless node
      case node
      when Crystal::Call
        return true if node.obj.nil? && node.name == "previous_def"
        def_mentions_previous_def?(node.obj) ||
          node.args.any? { |a| def_mentions_previous_def?(a) } ||
          node.named_args.try(&.any? { |na| def_mentions_previous_def?(na.value) }) == true ||
          node.block.try { |b| def_mentions_previous_def?(b.body) } == true
      when Crystal::Expressions
        node.expressions.any? { |e| def_mentions_previous_def?(e) }
      when Crystal::If
        def_mentions_previous_def?(node.cond) || def_mentions_previous_def?(node.then) || def_mentions_previous_def?(node.else)
      when Crystal::Unless
        def_mentions_previous_def?(node.cond) || def_mentions_previous_def?(node.then) || def_mentions_previous_def?(node.else)
      when Crystal::While
        def_mentions_previous_def?(node.cond) || def_mentions_previous_def?(node.body)
      when Crystal::Until
        def_mentions_previous_def?(node.cond) || def_mentions_previous_def?(node.body)
      when Crystal::Assign
        def_mentions_previous_def?(node.value)
      when Crystal::OpAssign
        def_mentions_previous_def?(node.target) || def_mentions_previous_def?(node.value)
      when Crystal::BinaryOp
        def_mentions_previous_def?(node.left) || def_mentions_previous_def?(node.right)
      when Crystal::Return, Crystal::Break, Crystal::Next, Crystal::Not
        def_mentions_previous_def?(node.exp)
      when Crystal::StringInterpolation
        node.expressions.any? { |e| def_mentions_previous_def?(e) }
      when Crystal::ExceptionHandler
        def_mentions_previous_def?(node.body) ||
          node.rescues.try(&.any? { |r| def_mentions_previous_def?(r.body) }) == true ||
          def_mentions_previous_def?(node.else) ||
          def_mentions_previous_def?(node.ensure)
      when Crystal::ArrayLiteral, Crystal::TupleLiteral
        node.elements.any? { |e| def_mentions_previous_def?(e) }
      else
        false
      end
    end

    private def archive_and_rewrite_previous_def(
      fn_key : String,
      new_def : Crystal::Def,
      existing_def : Crystal::Def?,
      is_instance : Bool,
      cls_info : ClassInfo? = nil,
      mod_info : ModuleInfo? = nil,
      owner_path_str : String? = nil,
    ) : Crystal::Def
      return new_def unless existing_def && def_mentions_previous_def?(new_def.body)
      @prev_def_counter += 1
      short_m = new_def.name.split('#').last.split('.').last.split("::").last
      prev_short = "__prev_#{short_m}_#{@prev_def_counter}"

      if is_instance && cls_info
        prev_fn_key = "#{cls_info.name}##{prev_short}"
        archived = Crystal::Def.new(
          prev_fn_key,
          existing_def.args,
          existing_def.body,
          return_type: existing_def.return_type,
          block_arg: existing_def.block_arg,
          free_vars: existing_def.free_vars,
          splat_index: existing_def.splat_index,
          double_splat: existing_def.double_splat
        )
        cls_info.methods[prev_short] = archived
        if ert = existing_def.return_type
          cls_info.method_return_types[prev_short] = normalize_type_name(ert.to_s)
        end
        register_overloaded_def(prev_fn_key, archived.args.reject { |a| a.name == "self" }, archived)
        forward_names = new_def.args.reject { |a| a.name == "self" }.map(&.name)
        rewritten_body = new_def.body.clone.transform(PreviousDefRewriter.new(prev_short, forward_names, true, nil))
      else
        prefix_owner = owner_path_str || (fn_key.includes?(".") ? fn_key.split(".").first : (fn_key.includes?("::") ? fn_key.split("::")[0...-1].join("::") : nil))
        prev_fn_key = prefix_owner ? "#{prefix_owner}.#{prev_short}" : prev_short
        archived = Crystal::Def.new(
          prev_fn_key,
          existing_def.args,
          existing_def.body,
          return_type: existing_def.return_type,
          block_arg: existing_def.block_arg,
          free_vars: existing_def.free_vars,
          splat_index: existing_def.splat_index,
          double_splat: existing_def.double_splat
        )
        register_overloaded_def(prev_fn_key, archived.args, archived)
        if p_own = prefix_owner
          register_overloaded_def("#{p_own}::#{prev_short}", archived.args, archived)
          mod_info.try { |mi| mi.methods[prev_short] = archived }
        end
        rpath = prefix_owner ? Crystal::Path.new(prefix_owner.split("::")) : nil
        forward_names = new_def.args.reject { |a| a.name == "self" }.map(&.name)
        rewritten_body = new_def.body.clone.transform(PreviousDefRewriter.new(prev_short, forward_names, false, rpath))
      end

      Crystal::Def.new(
        new_def.name,
        new_def.args,
        rewritten_body,
        receiver: new_def.receiver,
        block_arg: new_def.block_arg,
        return_type: new_def.return_type,
        free_vars: new_def.free_vars,
        splat_index: new_def.splat_index,
        double_splat: new_def.double_splat
      )
    end

    private def resolve_included_module_name(mod_ast : Crystal::ASTNode) : String
      if mod_ast.is_a?(Crystal::Generic)
        base = mod_ast.name.to_s.gsub(/^::/, "")
        if generic_module_exists?(base)
          return ensure_generic_module_instantiated(base, mod_ast.type_vars.map(&.to_s))
        end
      end
      raw = mod_ast.to_s.gsub(/^::/, "")
      if (prog = @program) && (aliased = prog.type_aliases[raw]?)
        if aliased.is_a?(Crystal::Generic)
          base = aliased.name.to_s.gsub(/^::/, "")
          if generic_module_exists?(base)
            return ensure_generic_module_instantiated(base, aliased.type_vars.map(&.to_s))
          end
        end
        return aliased.to_s.gsub(/^::/, "")
      end
      raw
    end

    private def resolve_superclass_name(sc : Crystal::ASTNode) : String
      if sc.is_a?(Crystal::Generic)
        base = sc.name.to_s.gsub(/^::/, "")
        if generic_template_exists?(base)
          return ensure_generic_instantiated(base, sc.type_vars.map(&.to_s))
        end
      end
      sc_name = sc.to_s
      sc_name = sc_name[2..-1] if sc_name.starts_with?("::")
      if (prog = @program) && (aliased = prog.type_aliases[sc_name]?)
        if aliased.is_a?(Crystal::Generic)
          base = aliased.name.to_s.gsub(/^::/, "")
          if generic_template_exists?(base)
            return ensure_generic_instantiated(base, aliased.type_vars.map(&.to_s))
          end
        end
        return normalize_type_name(aliased.to_s)
      end
      sc_name
    end

    private def ensure_class_extracted(cls_name : String, program : ParsedProgram)
      return if @classes.has_key?(cls_name)
      cls_node = program.structs[cls_name]?
      return unless cls_node

      if sc = cls_node.superclass
        sc_name = resolve_superclass_name(sc)
        ensure_class_extracted(sc_name, program)
      end

      cls_info = ClassInfo.new((@classes.size + 1).to_u32, cls_name)
      @classes[cls_name] = cls_info
      if sc = cls_node.superclass
        sc_name = resolve_superclass_name(sc)
        if sc_info = @classes[sc_name]?
          cls_info.superclass_id = sc_info.class_id
          cls_info.superclass_name = sc_name
          sc_info.fields.each do |fname, fidx|
            cls_info.fields[fname] = fidx
          end
          sc_info.field_types.each do |fname, ftype|
            cls_info.field_types[fname] = ftype
          end
          sc_info.field_defaults.each do |fname, fdef|
            cls_info.field_defaults[fname] = fdef
          end
        end
      end

      extract_class_members(cls_node, cls_info)
      if program.scratch_only_structs.includes?(cls_name) || program.scratch_only_structs.includes?(cls_name.split("::").last)
        cls_info.scratch_only = true
      end
    end

    private def register_class_or_module_prop_def(
      scope_name : String,
      mname : String,
      args : Array(Crystal::Arg),
      dnode : Crystal::Def,
      cls_info : ClassInfo?,
      mod_info : ModuleInfo?,
    )
      if ci = cls_info
        ci.class_methods[mname] = dnode
      end
      if mi = mod_info
        mi.methods[mname] = dnode
      end
      register_overloaded_def("#{scope_name}.#{mname}", args, dnode)
      register_overloaded_def("#{scope_name}::#{mname}", args, dnode)
    end

    private def extract_class_property_macro(
      child : Crystal::Call,
      scope_name : String,
      cls_info : ClassInfo? = nil,
      mod_info : ModuleInfo? = nil,
    )
      kind = child.name
      short_scope = scope_name.split("::").last
      child.args.each do |prop_arg|
        prop_name : String
        type_ast : Crystal::ASTNode? = nil
        type_s : String? = nil
        def_val : Crystal::ASTNode? = nil

        case prop_arg
        when Crystal::TypeDeclaration
          prop_name = prop_arg.var.to_s.gsub(/^@@?/, "")
          type_ast = prop_arg.declared_type
          type_s = normalize_type_name(prop_arg.declared_type.to_s)
          def_val = prop_arg.value
        when Crystal::Assign
          prop_name = prop_arg.target.to_s.gsub(/^@@?/, "")
          def_val = prop_arg.value
          type_s = infer_expr_type(def_val)
        when Crystal::SymbolLiteral
          prop_name = prop_arg.value
        else
          prop_name = prop_arg.to_s.gsub(/^@@?/, "")
        end

        cvar_name = "@@#{prop_name}"
        if ci_top = cls_info
          ci_top.class_fields[prop_name] = ci_top.class_fields.size
        end
        prop_key = "#{short_scope}::#{cvar_name}"
        @class_prop_offsets[prop_key] ||= @class_prop_offsets.size

        if kind == "class_getter?" || kind == "class_property?"
          eff_t = type_s || "Bool"
          @class_var_types[prop_key] = eff_t
          @class_var_types["#{scope_name}::#{cvar_name}"] = eff_t
          q_mname = "#{prop_name}?"
          q_def = Crystal::Def.new("#{scope_name}.#{q_mname}", [] of Crystal::Arg, Crystal::ClassVar.new(cvar_name), return_type: Crystal::Path.new(["Bool"]))
          register_class_or_module_prop_def(scope_name, q_mname, [] of Crystal::Arg, q_def, cls_info, mod_info)
        elsif kind == "class_getter!" || kind == "class_property!"
          non_nil_t = type_s ? type_s.rstrip('?') : nil
          if non_nil_t
            @class_var_types[prop_key] = "#{non_nil_t}?"
            @class_var_types["#{scope_name}::#{cvar_name}"] = "#{non_nil_t}?"
          end
          q_mname = "#{prop_name}?"
          q_def = Crystal::Def.new("#{scope_name}.#{q_mname}", [] of Crystal::Arg, Crystal::ClassVar.new(cvar_name), return_type: type_ast)
          register_class_or_module_prop_def(scope_name, q_mname, [] of Crystal::Arg, q_def, cls_info, mod_info)

          g_body = Crystal::Call.new(Crystal::ClassVar.new(cvar_name), "not_nil!")
          g_def = Crystal::Def.new("#{scope_name}.#{prop_name}", [] of Crystal::Arg, g_body)
          register_class_or_module_prop_def(scope_name, prop_name, [] of Crystal::Arg, g_def, cls_info, mod_info)
        else
          if type_s
            @class_var_types[prop_key] = type_s
            @class_var_types["#{scope_name}::#{cvar_name}"] = type_s
          end
          if kind == "class_property" || kind == "class_getter"
            g_def = Crystal::Def.new("#{scope_name}.#{prop_name}", [] of Crystal::Arg, Crystal::ClassVar.new(cvar_name), return_type: type_ast)
            register_class_or_module_prop_def(scope_name, prop_name, [] of Crystal::Arg, g_def, cls_info, mod_info)
          end
        end

        if ["class_property", "class_setter", "class_property?", "class_property!"].includes?(kind)
          s_mname = "#{prop_name}="
          s_args = [Crystal::Arg.new("val", restriction: type_ast)]
          s_body = Crystal::Assign.new(Crystal::ClassVar.new(cvar_name), Crystal::Var.new("val"))
          s_def = Crystal::Def.new("#{scope_name}.#{s_mname}", s_args, s_body, return_type: type_ast)
          register_class_or_module_prop_def(scope_name, s_mname, s_args, s_def, cls_info, mod_info)
        end
      end
    end

    private def extract_class_members(cls_node : Crystal::ClassDef, cls_info : ClassInfo)
      old_ns = @current_namespace
      @current_namespace = cls_info.name.includes?("::") ? cls_info.name.split("::")[0...-1].join("::") : cls_info.name
      cls_info.is_abstract = cls_node.abstract?
      cls_info.is_struct = cls_node.struct?
      if sc = cls_node.superclass
        cls_info.superclass_name = resolve_superclass_name(sc)
      end

      body = cls_node.body
      nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
      nodes.each do |raw_child|
        child = raw_child
        while child.is_a?(Crystal::VisibilityModifier)
          child = child.exp
        end

        case child
        when Crystal::Macro
          if child.name == "method_missing"
            cls_info.method_missing_macro = child
          end
        when Crystal::Include
          mod_name = resolve_included_module_name(child.name)
          if mod_info = @modules[mod_name]?
            cls_info.included_module_ids << mod_info.module_id
            cls_info.included_module_ids.concat(mod_info.included_module_ids)
            cls_info.included_module_ids.uniq!
            cls_info.method_missing_macro ||= mod_info.method_missing_macro
            mod_info.methods.each do |m_name, m_def|
              cls_info.methods[m_name] = m_def
              fn_name = "#{cls_info.name}##{m_name}"
              args = [Crystal::Arg.new("self")] + m_def.args.reject { |a| a.name == "self" }
              new_def = Crystal::Def.new(fn_name, args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg, free_vars: m_def.free_vars, splat_index: m_def.splat_index, double_splat: m_def.double_splat)
              register_overloaded_def(fn_name, args.reject { |a| a.name == "self" }, new_def)
            end
          end
        when Crystal::Extend
          mod_name = resolve_included_module_name(child.name)
          if mod_info = @modules[mod_name]?
            mod_info.methods.each do |m_name, m_def|
              cls_info.class_methods[m_name] = m_def
              fn_name = "#{cls_info.name}.#{m_name}"
              new_def = Crystal::Def.new(fn_name, m_def.args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg, free_vars: m_def.free_vars, splat_index: m_def.splat_index, double_splat: m_def.double_splat)
              register_overloaded_def(fn_name, m_def.args, new_def)
              register_overloaded_def("#{cls_info.name}::#{m_name}", m_def.args, new_def)
            end
          end
        when Crystal::Def
          if ret = child.return_type
            ret_s = normalize_type_name(ret.to_s)
            if cls_info.name.includes?("::") && !ret_s.includes?("::") && cls_info.name.ends_with?("::#{ret_s}")
              ret_s = cls_info.name
            end
            cls_info.method_return_types[child.name] = ret_s unless child.receiver
          end
          extra_tail_args = [] of Crystal::Arg
          if (ds_arg = child.double_splat) && !ds_arg.name.empty? && !child.args.any? { |a| a.name == ds_arg.name }
            extra_tail_args << Crystal::Arg.new(ds_arg.name, default_value: Crystal::NamedTupleLiteral.new([] of Crystal::NamedTupleLiteral::Entry))
          end
          if (barg = child.block_arg) && !barg.name.empty?
            extra_tail_args << Crystal::Arg.new(barg.name, restriction: barg.restriction)
          end
          if child.abstract?
            cls_info.abstract_methods << child.name
          elsif child.receiver
            fn_name = "#{cls_info.name}.#{child.name}"
            raw_cls_def = Crystal::Def.new(fn_name, child.args + extra_tail_args, child.body, return_type: child.return_type, block_arg: child.block_arg, free_vars: child.free_vars, splat_index: child.splat_index, double_splat: child.double_splat)
            new_def = archive_and_rewrite_previous_def(fn_name, raw_cls_def, cls_info.class_methods[child.name]?, is_instance: false, owner_path_str: cls_info.name)
            cls_info.class_methods[child.name] = new_def
            register_overloaded_def(fn_name, new_def.args, new_def)
            register_overloaded_def("#{cls_info.name}::#{child.name}", new_def.args, new_def)
          else
            init_assigns = [] of Crystal::ASTNode
            has_at_args = child.args.any? { |a| a.name.starts_with?("@") }
            child.args.each do |arg|
              clean_name = arg.name.gsub(/^@/, "")
              ivar_name = "@#{clean_name}"
              if (res = arg.restriction) && !res.is_a?(Crystal::Metaclass)
                res_s = normalize_type_name(res.to_s)
                if !(child.free_vars.try(&.includes?(res_s)) == true)
                  cls_info.field_types[clean_name] = res_s
                end
              end
              if arg.name.starts_with?("@") || (!has_at_args && child.name == "initialize" && cls_info.fields.has_key?(clean_name))
                cls_info.field_index(ivar_name)
                init_assigns << Crystal::Assign.new(Crystal::InstanceVar.new(ivar_name), Crystal::Var.new(clean_name))
              end
            end
            fn_name = "#{cls_info.name}##{child.name}"
            converted_args = child.args.map do |arg|
              Crystal::Arg.new(arg.name.gsub(/^@/, ""), default_value: arg.default_value, restriction: arg.restriction, external_name: arg.external_name.gsub(/^@/, ""))
            end + extra_tail_args
            args = [Crystal::Arg.new("self")] + converted_args
            full_body = if init_assigns.empty?
                          child.body
                        elsif child.body.nil? || child.body.is_a?(Crystal::Nop)
                          Crystal::Expressions.new(init_assigns)
                        else
                          existing_nodes = child.body.is_a?(Crystal::Expressions) ? child.body.as(Crystal::Expressions).expressions : [child.body]
                          Crystal::Expressions.new(init_assigns + existing_nodes)
                        end
            eff_splat = child.splat_index.try { |si| si + 1 }
            raw_inst_def = Crystal::Def.new(fn_name, args, full_body, return_type: child.return_type, block_arg: child.block_arg, free_vars: child.free_vars, splat_index: eff_splat, double_splat: child.double_splat)
            new_def = archive_and_rewrite_previous_def(fn_name, raw_inst_def, cls_info.methods[child.name]?, is_instance: true, cls_info: cls_info)
            cls_info.methods[child.name] = new_def
            register_overloaded_def(fn_name, converted_args, new_def)
            prescan_method_ivar_types(new_def.body, cls_info)
          end
        when Crystal::Call
          if child.name == "delegate" && !child.args.empty?
            to_target : Crystal::ASTNode? = nil
            child.named_args.try(&.each do |na|
              to_target = na.value if na.name == "to"
            end)
            if tgt = to_target
              child.args.each do |da|
                dname = case da
                        when Crystal::SymbolLiteral then da.value
                        when Crystal::StringLiteral then da.value
                        else                             da.to_s
                        end
                cls_info.delegates << {dname, tgt}
              end
            end
          elsif (child.name == "include" || child.name == "extend") && child.args.size > 0
            mod_name = resolve_included_module_name(child.args[0])
            if mod_info = @modules[mod_name]?
              if child.name == "include"
                cls_info.included_module_ids << mod_info.module_id
                cls_info.included_module_ids.concat(mod_info.included_module_ids)
                cls_info.included_module_ids.uniq!
                cls_info.method_missing_macro ||= mod_info.method_missing_macro
                mod_info.methods.each do |m_name, m_def|
                  cls_info.methods[m_name] = m_def
                  fn_name = "#{cls_info.name}##{m_name}"
                  args = [Crystal::Arg.new("self")] + m_def.args.reject { |a| a.name == "self" }
                  new_def = Crystal::Def.new(fn_name, args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg, free_vars: m_def.free_vars, splat_index: m_def.splat_index, double_splat: m_def.double_splat)
                  register_overloaded_def(fn_name, args.reject { |a| a.name == "self" }, new_def)
                end
              else
                mod_info.methods.each do |m_name, m_def|
                  cls_info.class_methods[m_name] = m_def
                  fn_name = "#{cls_info.name}.#{m_name}"
                  new_def = Crystal::Def.new(fn_name, m_def.args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg, free_vars: m_def.free_vars, splat_index: m_def.splat_index, double_splat: m_def.double_splat)
                  register_overloaded_def(fn_name, m_def.args, new_def)
                  register_overloaded_def("#{cls_info.name}::#{m_name}", m_def.args, new_def)
                end
              end
            end
          elsif ["property", "getter", "setter", "property?", "getter?", "property!", "getter!"].includes?(child.name) && child.args.size > 0
            kind = child.name
            child.args.each do |prop_arg|
              prop_name : String
              type_s : String? = nil
              def_val : Crystal::ASTNode? = nil

              case prop_arg
              when Crystal::TypeDeclaration
                prop_name = prop_arg.var.to_s.gsub(/^@/, "")
                type_s = normalize_type_name(prop_arg.declared_type.to_s)
                def_val = prop_arg.value
              when Crystal::Assign
                prop_name = prop_arg.target.to_s.gsub(/^@/, "")
                def_val = prop_arg.value
                type_s = infer_expr_type(def_val)
              when Crystal::SymbolLiteral
                prop_name = prop_arg.value
              else
                prop_name = prop_arg.to_s.gsub(/^@/, "")
              end

              cls_info.field_index(prop_name)
              if def_val
                cls_info.field_defaults[prop_name] = def_val
              end

              if kind == "getter?" || kind == "property?"
                t_eff = type_s || "Bool"
                cls_info.field_types[prop_name] = t_eff
                q_mname = "#{prop_name}?"
                cls_info.method_return_types[q_mname] = "Bool"
                getter_name = "#{cls_info.name}##{q_mname}"
                getter_def = Crystal::Def.new(getter_name, [Crystal::Arg.new("self")], Crystal::InstanceVar.new("@#{prop_name}"))
                @program_defs[getter_name] = getter_def
                cls_info.methods[q_mname] = getter_def
              elsif kind == "getter!" || kind == "property!"
                non_nil_t = type_s ? type_s.rstrip('?') : nil
                if non_nil_t
                  cls_info.field_types[prop_name] = "#{non_nil_t}?"
                  cls_info.method_return_types[prop_name] = non_nil_t
                  cls_info.method_return_types["#{prop_name}?"] = "#{non_nil_t}?"
                end
                # Synthesize #name? (nilable) and #name (raises on nil!)
                q_name = "#{cls_info.name}##{prop_name}?"
                q_def = Crystal::Def.new(q_name, [Crystal::Arg.new("self")], Crystal::InstanceVar.new("@#{prop_name}"))
                @program_defs[q_name] = q_def
                cls_info.methods["#{prop_name}?"] = q_def

                bang_check = Crystal::If.new(
                  Crystal::Call.new(Crystal::InstanceVar.new("@#{prop_name}"), "nil?"),
                  Crystal::Call.new(nil, "raise", [Crystal::StringLiteral.new("Nil assertion failed for #{cls_info.name}##{prop_name}")] of Crystal::ASTNode),
                  Crystal::InstanceVar.new("@#{prop_name}")
                )
                g_name = "#{cls_info.name}##{prop_name}"
                g_def = Crystal::Def.new(g_name, [Crystal::Arg.new("self")], bang_check)
                @program_defs[g_name] = g_def
                cls_info.methods[prop_name] = g_def
              else
                if type_s
                  cls_info.field_types[prop_name] = type_s
                  cls_info.method_return_types[prop_name] = type_s
                end
                if kind == "property" || kind == "getter"
                  getter_name = "#{cls_info.name}##{prop_name}"
                  getter_def = Crystal::Def.new(getter_name, [Crystal::Arg.new("self")], Crystal::InstanceVar.new("@#{prop_name}"))
                  register_overloaded_def(getter_name, [] of Crystal::Arg, getter_def)
                  cls_info.methods[prop_name] = getter_def
                end
              end

              if ["property", "setter", "property?", "property!"].includes?(kind)
                setter_name = "#{cls_info.name}##{prop_name}="
                assign = Crystal::Assign.new(Crystal::InstanceVar.new("@#{prop_name}"), Crystal::Var.new("val"))
                setter_def = Crystal::Def.new(setter_name, [Crystal::Arg.new("self"), Crystal::Arg.new("val")], assign)
                @program_defs[setter_name] = setter_def
                cls_info.methods["#{prop_name}="] = setter_def
              end
            end
          elsif ["class_property", "class_getter", "class_setter", "class_property?", "class_getter?", "class_property!", "class_getter!"].includes?(child.name) && child.args.size > 0
            extract_class_property_macro(child, cls_info.name, cls_info: cls_info)
          end
        when Crystal::TypeDeclaration
          if child.var.is_a?(Crystal::InstanceVar)
            clean_iv = child.var.to_s.gsub(/^@/, "")
            cls_info.field_index(clean_iv)
            cls_info.field_types[clean_iv] = normalize_type_name(child.declared_type.to_s)
            if dv = child.value
              cls_info.field_defaults[clean_iv] = dv
            end
          elsif child.var.is_a?(Crystal::ClassVar)
            cv_s = child.var.to_s
            cv_t = normalize_type_name(child.declared_type.to_s)
            @class_var_types["#{cls_info.name.split("::").last}::#{cv_s}"] = cv_t
            @class_var_types["#{cls_info.name}::#{cv_s}"] = cv_t
          end
        when Crystal::Assign
          if child.target.is_a?(Crystal::InstanceVar)
            clean_iv = child.target.to_s.gsub(/^@/, "")
            cls_info.field_index(clean_iv)
            cls_info.field_defaults[clean_iv] = child.value
            if inf_t = infer_expr_type(child.value)
              cls_info.field_types[clean_iv] ||= inf_t
            end
          elsif child.target.is_a?(Crystal::ClassVar)
            cv_s = child.target.to_s
            if (inf_cv = infer_expr_type(child.value)) && inf_cv != "Nil"
              @class_var_types["#{cls_info.name.split("::").last}::#{cv_s}"] ||= inf_cv
              @class_var_types["#{cls_info.name}::#{cv_s}"] ||= inf_cv
            end
          end
        end
      end
    ensure
      @current_namespace = old_ns
    end

    private def extract_module_members(mod_node : Crystal::ModuleDef, mod_name : String, mod_info : ModuleInfo? = nil)
      old_ns = @current_namespace
      @current_namespace = mod_name
      body = mod_node.body
      nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
      nodes.each do |raw_child|
        child = raw_child
        while child.is_a?(Crystal::VisibilityModifier)
          child = child.exp
        end
        if child.is_a?(Crystal::Macro)
          if child.name == "method_missing"
            mod_info.try(&.method_missing_macro=(child))
          end
        elsif child.is_a?(Crystal::Include)
          inc_name = resolve_included_module_name(child.name)
          if inc_mod = @modules[inc_name]?
            if mod_info
              mod_info.included_module_ids << inc_mod.module_id
              mod_info.included_module_ids.concat(inc_mod.included_module_ids)
              mod_info.included_module_ids.uniq!
              mod_info.method_missing_macro ||= inc_mod.method_missing_macro
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
        elsif child.is_a?(Crystal::Extend)
          inc_name = resolve_included_module_name(child.name)
          if inc_mod = @modules[inc_name]?
            if mod_info
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
        elsif child.is_a?(Crystal::Def)
          extra_bargs = [] of Crystal::Arg
          if (ds_arg = child.double_splat) && !ds_arg.name.empty? && !child.args.any? { |a| a.name == ds_arg.name }
            extra_bargs << Crystal::Arg.new(ds_arg.name, default_value: Crystal::NamedTupleLiteral.new([] of Crystal::NamedTupleLiteral::Entry))
          end
          if (barg = child.block_arg) && !barg.name.empty?
            extra_bargs << Crystal::Arg.new(barg.name, restriction: barg.restriction)
          end
          raw_mdef = extra_bargs.empty? ? child : Crystal::Def.new(child.name, child.args + extra_bargs, child.body, return_type: child.return_type, block_arg: child.block_arg, free_vars: child.free_vars, splat_index: child.splat_index, double_splat: child.double_splat)
          fn_name = "#{mod_name}.#{child.name}"
          eff_def = archive_and_rewrite_previous_def(fn_name, raw_mdef, mod_info.try(&.methods[child.name]?) || @program_defs[fn_name]?, is_instance: false, mod_info: mod_info, owner_path_str: mod_name)
          register_overloaded_def(fn_name, eff_def.args, eff_def)
          register_overloaded_def("#{mod_name}::#{child.name}", eff_def.args, eff_def)
          mod_info.try { |m| m.methods[child.name] = eff_def }
        elsif child.is_a?(Crystal::TypeDeclaration) && child.var.is_a?(Crystal::ClassVar)
          cv_s = child.var.to_s
          cv_t = normalize_type_name(child.declared_type.to_s)
          @class_var_types["#{mod_name.split("::").last}::#{cv_s}"] = cv_t
          @class_var_types["#{mod_name}::#{cv_s}"] = cv_t
        elsif child.is_a?(Crystal::Assign)
          if child.target.is_a?(Crystal::ClassVar)
            cv_s = child.target.to_s
            if (inf_cv = infer_expr_type(child.value)) && inf_cv != "Nil"
              @class_var_types["#{mod_name.split("::").last}::#{cv_s}"] ||= inf_cv
              @class_var_types["#{mod_name}::#{cv_s}"] ||= inf_cv
            end
          else
            c_name = child.target.to_s
            @program_constants["#{mod_name}::#{c_name}"] = child.value
            @program_constants[c_name] = child.value
          end
        elsif child.is_a?(Crystal::Call) && ["class_property", "class_getter", "class_setter", "class_property?", "class_getter?", "class_property!", "class_getter!"].includes?(child.name) && child.args.size > 0
          extract_class_property_macro(child, mod_name, mod_info: mod_info)
        elsif child.is_a?(Crystal::Call) && (child.name == "include" || child.name == "extend") && child.args.size > 0
          inc_name = resolve_included_module_name(child.args[0])
          if inc_mod = @modules[inc_name]?
            if mod_info
              if child.name == "include"
                mod_info.included_module_ids << inc_mod.module_id
                mod_info.included_module_ids.concat(inc_mod.included_module_ids)
                mod_info.included_module_ids.uniq!
                mod_info.method_missing_macro ||= inc_mod.method_missing_macro
              end
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
        end
      end
    ensure
      @current_namespace = old_ns
    end

    # Pre-populates instance variable indices and inferred types (`@h = {} of String => String`)
    # during Pass 1 so `macro method_missing` expansions in `__main__` see accurate `@ivar` types
    # before `initialize` / instance methods are compiled in Pass 4.
    private def prescan_method_ivar_types(node : Crystal::ASTNode?, cls_info : ClassInfo) : Nil
      return unless node
      case node
      when Crystal::Expressions
        node.expressions.each { |e| prescan_method_ivar_types(e, cls_info) }
      when Crystal::Assign
        if (iv = node.target).is_a?(Crystal::InstanceVar)
          clean_iv = iv.name.gsub(/^@/, "")
          cls_info.field_index(clean_iv)
          if (inf_t = infer_expr_type(node.value)) && inf_t != "Nil"
            cls_info.field_types[clean_iv] ||= inf_t
          end
        end
        prescan_method_ivar_types(node.value, cls_info)
      when Crystal::TypeDeclaration
        if (iv = node.var).is_a?(Crystal::InstanceVar)
          clean_iv = iv.name.gsub(/^@/, "")
          cls_info.field_index(clean_iv)
          cls_info.field_types[clean_iv] ||= normalize_type_name(node.declared_type.to_s)
        end
      when Crystal::If
        prescan_method_ivar_types(node.then, cls_info)
        prescan_method_ivar_types(node.else, cls_info)
      when Crystal::Unless
        prescan_method_ivar_types(node.then, cls_info)
        prescan_method_ivar_types(node.else, cls_info)
      when Crystal::ExceptionHandler
        prescan_method_ivar_types(node.body, cls_info)
        prescan_method_ivar_types(node.ensure, cls_info)
      end
    end

    private def resolve_class_delegates!(cls_info : ClassInfo) : Nil
      return if cls_info.delegates.empty?
      cls_info.delegates.each do |(m_name, target_ast)|
        next if cls_info.methods.has_key?(m_name)
        target_expr = case target_ast
                      when Crystal::SymbolLiteral then Crystal::Call.new(nil, target_ast.value)
                      when Crystal::Var           then Crystal::Call.new(nil, target_ast.name)
                      else                             target_ast.clone
                      end

        if m_name.ends_with?("=") && m_name != "==" && m_name != "!=" && m_name != "<=" && m_name != ">="
          fn_name = "#{cls_info.name}##{m_name}"
          val_arg = Crystal::Arg.new("__dval")
          fwd_call = Crystal::Call.new(target_expr.clone, m_name, [Crystal::Var.new("__dval").as(Crystal::ASTNode)])
          ddef = Crystal::Def.new(fn_name, [Crystal::Arg.new("self"), val_arg], fwd_call)
          cls_info.methods[m_name] = ddef
          register_overloaded_def(fn_name, [val_arg], ddef)
          next
        end

        target_t : String? = nil
        if target_expr.is_a?(Crystal::InstanceVar)
          target_t = cls_info.field_types[target_expr.name.gsub(/^@/, "")]?
        elsif target_expr.is_a?(Crystal::Call) && target_expr.obj.nil? && target_expr.args.empty?
          target_t = cls_info.method_return_types[target_expr.name]? || cls_info.field_types[target_expr.name]?
        end
        target_cls = target_t ? resolve_class_info(target_t) : nil

        if t_cls = target_cls
          # Find matching method(s) across target_cls and its superclasses
          found_defs = [] of Crystal::Def
          walk_t : String? = t_cls.name
          seen_t = Set(String).new
          while walk_t && !seen_t.includes?(walk_t)
            seen_t << walk_t
            if wci = resolve_class_info(walk_t)
              @program_defs.each do |pk, pd|
                if pk == "#{wci.name}##{m_name}" || pk.starts_with?("#{wci.name}##{m_name}$")
                  found_defs << pd unless found_defs.any? { |fd| fd.same?(pd) }
                end
              end
              if (mrt = wci.method_return_types[m_name]?) && !cls_info.method_return_types.has_key?(m_name)
                cls_info.method_return_types[m_name] = mrt
              end
              break unless found_defs.empty?
              walk_t = wci.superclass_name
            else
              break
            end
          end

          if !found_defs.empty?
            found_defs.each do |tdef|
              u_args = tdef.args.reject { |a| a.name == "self" }.map do |a|
                Crystal::Arg.new(a.name, default_value: a.default_value.try(&.clone), restriction: a.restriction.try(&.clone), external_name: a.external_name)
              end
              pass_vars = u_args.reject { |a| tdef.block_arg.try(&.name) == a.name }.map { |a| Crystal::Var.new(a.name).as(Crystal::ASTNode) }
              fwd_blk : Crystal::Block? = nil
              if has_yield_node?(tdef.body)
                # Forward inline yield blocks too (`delegate each, to: @items`)!
                y_vars = (0...4).map { |yi| Crystal::Var.new("__dy#{yi}") }
                fwd_blk = Crystal::Block.new(
                  [Crystal::Var.new("__dy0")],
                  Crystal::Yield.new([Crystal::Var.new("__dy0").as(Crystal::ASTNode)])
                )
                _ = y_vars
              end
              fwd_call = Crystal::Call.new(target_expr.clone, m_name, pass_vars, block: fwd_blk)
              fn_name = "#{cls_info.name}##{m_name}"
              ddef = Crystal::Def.new(fn_name, [Crystal::Arg.new("self")] + u_args, fwd_call, return_type: tdef.return_type.try(&.clone), block_arg: tdef.block_arg)
              cls_info.methods[m_name] = ddef
              register_overloaded_def(fn_name, u_args, ddef)
            end
            next
          end
        end

        # Builtin / untyped target fallback: synthesize 0, 1, and 2-arg forwarding overloads
        fn_name = "#{cls_info.name}##{m_name}"
        (0..2).each do |arity|
          u_args = (0...arity).map { |ai| Crystal::Arg.new("__da#{ai}") }
          pass_vars = u_args.map { |a| Crystal::Var.new(a.name).as(Crystal::ASTNode) }
          fwd_call = Crystal::Call.new(target_expr.clone, m_name, pass_vars)
          ddef = Crystal::Def.new(fn_name, [Crystal::Arg.new("self")] + u_args, fwd_call)
          cls_info.methods[m_name] ||= ddef
          register_overloaded_def(fn_name, u_args, ddef)
        end
      end
    end

    # Registers a method definition under its canonical name, and only emits arity/type-specialized
    # overload keys when a class/module actually defines multiple overloads of the same method name.
    private def register_overloaded_def(base_name : String, user_args : Array(Crystal::Arg), def_node : Crystal::Def)
      if prev_def = @program_defs[base_name]?
        prev_user_args = prev_def.args.reject { |a| a.name == "self" }
        register_overload_keys(base_name, prev_user_args, prev_def)
        register_overload_keys(base_name, user_args, def_node)
      end
      @program_defs[base_name] = def_node
    end

    private def overload_param_tag(type_str : String?) : String
      return "Any" unless type_str
      t = normalize_type_name(type_str).split("(").first.split("::").last.strip
      if t.empty? || t == "Number" || t == "Object" || t == "Value"
        "Any"
      else
        t
      end
    end

    private def register_overload_keys(base_name : String, user_args : Array(Crystal::Arg), def_node : Crystal::Def)
      arity = user_args.size
      min_arity = user_args.count { |ua| ua.default_value.nil? }
      (min_arity..arity).each do |a|
        if a == arity
          @program_defs["#{base_name}$#{a}"] = def_node
        else
          @program_defs["#{base_name}$#{a}"] ||= def_node
        end
      end
      tags = user_args.map { |ua| overload_param_tag(ua.restriction.try(&.to_s)) }
      if tags.any? { |tg| tg != "Any" }
        @program_defs["#{base_name}$#{arity}$#{tags.join("_")}"] = def_node
        if tags[0] != "Any" && (arity == 1 || tags[1..-1].all? { |tg| tg == "Any" })
          @program_defs["#{base_name}$#{arity}$#{tags[0]}"] = def_node
        elsif tags[0] != "Any"
          @program_defs["#{base_name}$#{arity}$#{tags[0]}"] ||= def_node
        end
      end
    end
  end
end
