require "compiler/crystal/syntax"
require "./types"

module Citrine
  class BytecodeCompiler
    private def resolve_superclass_name(sc : Crystal::ASTNode) : String
      if sc.is_a?(Crystal::Generic)
        base = sc.name.to_s.gsub(/^::/, "")
        if generic_template_exists?(base)
          return ensure_generic_instantiated(base, sc.type_vars.map(&.to_s))
        end
      end
      sc_name = sc.to_s
      sc_name.starts_with?("::") ? sc_name[2..-1] : sc_name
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
      @classes[cls_name] = cls_info
    end

    private def extract_class_members(cls_node : Crystal::ClassDef, cls_info : ClassInfo)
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
        when Crystal::Include
          mod_name = child.name.to_s
          if mod_info = @modules[mod_name]?
            cls_info.included_module_ids << mod_info.module_id
            cls_info.included_module_ids.concat(mod_info.included_module_ids)
            cls_info.included_module_ids.uniq!
            mod_info.methods.each do |m_name, m_def|
              cls_info.methods[m_name] = m_def
              fn_name = "#{cls_info.name}##{m_name}"
              args = [Crystal::Arg.new("self")] + m_def.args.reject { |a| a.name == "self" }
              new_def = Crystal::Def.new(fn_name, args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg)
              @program_defs[fn_name] = new_def
            end
          end
        when Crystal::Extend
          mod_name = child.name.to_s
          if mod_info = @modules[mod_name]?
            mod_info.methods.each do |m_name, m_def|
              cls_info.class_methods[m_name] = m_def
              fn_name = "#{cls_info.name}.#{m_name}"
              new_def = Crystal::Def.new(fn_name, m_def.args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg)
              @program_defs[fn_name] = new_def
              @program_defs["#{cls_info.name}::#{m_name}"] = new_def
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
          extra_block_args = if (barg = child.block_arg) && !barg.name.empty?
                               [Crystal::Arg.new(barg.name, restriction: barg.restriction)]
                             else
                               [] of Crystal::Arg
                             end
          if child.abstract?
            cls_info.abstract_methods << child.name
          elsif child.receiver
            cls_info.class_methods[child.name] = child
            fn_name = "#{cls_info.name}.#{child.name}"
            new_def = Crystal::Def.new(fn_name, child.args + extra_block_args, child.body, return_type: child.return_type, block_arg: child.block_arg)
            register_overloaded_def(fn_name, child.args + extra_block_args, new_def)
            register_overloaded_def("#{cls_info.name}::#{child.name}", child.args + extra_block_args, new_def)
          else
            init_assigns = [] of Crystal::ASTNode
            has_at_args = child.args.any? { |a| a.name.starts_with?("@") }
            child.args.each do |arg|
              clean_name = arg.name.gsub(/^@/, "")
              ivar_name = "@#{clean_name}"
              if (res = arg.restriction)
                res_s = normalize_type_name(res.to_s)
                cls_info.field_types[clean_name] = res_s
              end
              if arg.name.starts_with?("@") || (!has_at_args && child.name == "initialize" && cls_info.fields.has_key?(clean_name))
                cls_info.field_index(ivar_name)
                init_assigns << Crystal::Assign.new(Crystal::InstanceVar.new(ivar_name), Crystal::Var.new(clean_name))
              end
            end
            fn_name = "#{cls_info.name}##{child.name}"
            converted_args = child.args.map do |arg|
              Crystal::Arg.new(arg.name.gsub(/^@/, ""), default_value: arg.default_value, restriction: arg.restriction)
            end + extra_block_args
            args = [Crystal::Arg.new("self")] + converted_args
            full_body = if init_assigns.empty?
                          child.body
                        elsif child.body.nil? || child.body.is_a?(Crystal::Nop)
                          Crystal::Expressions.new(init_assigns)
                        else
                          existing_nodes = child.body.is_a?(Crystal::Expressions) ? child.body.as(Crystal::Expressions).expressions : [child.body]
                          Crystal::Expressions.new(init_assigns + existing_nodes)
                        end
            new_def = Crystal::Def.new(fn_name, args, full_body, return_type: child.return_type, block_arg: child.block_arg)
            cls_info.methods[child.name] = new_def
            register_overloaded_def(fn_name, converted_args, new_def)
          end
        when Crystal::Call
          if (child.name == "include" || child.name == "extend") && child.args.size > 0
            mod_name = child.args[0].to_s
            if mod_info = @modules[mod_name]?
              if child.name == "include"
                cls_info.included_module_ids << mod_info.module_id
                cls_info.included_module_ids.concat(mod_info.included_module_ids)
                cls_info.included_module_ids.uniq!
                mod_info.methods.each do |m_name, m_def|
                  cls_info.methods[m_name] = m_def
                  fn_name = "#{cls_info.name}##{m_name}"
                  args = [Crystal::Arg.new("self")] + m_def.args.reject { |a| a.name == "self" }
                  new_def = Crystal::Def.new(fn_name, args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg)
                  @program_defs[fn_name] = new_def
                end
              else
                mod_info.methods.each do |m_name, m_def|
                  cls_info.class_methods[m_name] = m_def
                  fn_name = "#{cls_info.name}.#{m_name}"
                  new_def = Crystal::Def.new(fn_name, m_def.args, m_def.body, return_type: m_def.return_type, block_arg: m_def.block_arg)
                  @program_defs[fn_name] = new_def
                  @program_defs["#{cls_info.name}::#{m_name}"] = new_def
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
          elsif ["class_property", "class_getter", "class_setter"].includes?(child.name) && child.args.size > 0
            child.args.each do |prop_arg|
              prop_name = case prop_arg
                          when Crystal::TypeDeclaration then prop_arg.var.to_s
                          when Crystal::Assign          then prop_arg.target.to_s
                          when Crystal::SymbolLiteral   then prop_arg.value
                          else                               prop_arg.to_s
                          end
              cls_info.class_fields[prop_name] = cls_info.class_fields.size
              prop_key = "#{cls_info.name}::#{prop_name}"
              @class_prop_offsets[prop_key] ||= @class_prop_offsets.size
            end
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
            if inf_cv = infer_expr_type(child.value)
              @class_var_types["#{cls_info.name.split("::").last}::#{cv_s}"] ||= inf_cv
              @class_var_types["#{cls_info.name}::#{cv_s}"] ||= inf_cv
            end
          end
        end
      end
    end

    private def extract_module_members(mod_node : Crystal::ModuleDef, mod_name : String, mod_info : ModuleInfo? = nil)
      body = mod_node.body
      nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
      nodes.each do |raw_child|
        child = raw_child
        while child.is_a?(Crystal::VisibilityModifier)
          child = child.exp
        end
        if child.is_a?(Crystal::Include)
          inc_name = child.name.to_s
          if inc_mod = @modules[inc_name]?
            if mod_info
              mod_info.included_module_ids << inc_mod.module_id
              mod_info.included_module_ids.concat(inc_mod.included_module_ids)
              mod_info.included_module_ids.uniq!
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
        elsif child.is_a?(Crystal::Extend)
          inc_name = child.name.to_s
          if inc_mod = @modules[inc_name]?
            if mod_info
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
        elsif child.is_a?(Crystal::Def)
          extra_bargs = if (barg = child.block_arg) && !barg.name.empty?
                          [Crystal::Arg.new(barg.name, restriction: barg.restriction)]
                        else
                          [] of Crystal::Arg
                        end
          eff_def = extra_bargs.empty? ? child : Crystal::Def.new(child.name, child.args + extra_bargs, child.body, return_type: child.return_type, block_arg: child.block_arg)
          fn_name = "#{mod_name}.#{child.name}"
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
            if inf_cv = infer_expr_type(child.value)
              @class_var_types["#{mod_name.split("::").last}::#{cv_s}"] ||= inf_cv
              @class_var_types["#{mod_name}::#{cv_s}"] ||= inf_cv
            end
          else
            c_name = child.target.to_s
            @program_constants["#{mod_name}::#{c_name}"] = child.value
            @program_constants[c_name] = child.value
          end
        elsif child.is_a?(Crystal::Call) && (child.name == "include" || child.name == "extend") && child.args.size > 0
          inc_name = child.args[0].to_s
          if inc_mod = @modules[inc_name]?
            if mod_info
              if child.name == "include"
                mod_info.included_module_ids << inc_mod.module_id
                mod_info.included_module_ids.concat(inc_mod.included_module_ids)
                mod_info.included_module_ids.uniq!
              end
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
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
      @program_defs["#{base_name}$#{arity}"] = def_node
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
