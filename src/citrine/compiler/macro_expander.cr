require "compiler/crystal/syntax"
require "json"
require "../parser/error"
require "../importers/fluorite_media"
require "../importers/mesh_importer"
require "../importers/font_importer"
require "../iso/disc_manifest"
require "../iso/pak_builder"

module Citrine
  class VarInfo
    getter name : String
    getter type_name : String

    def initialize(@name : String, @type_name : String)
    end
  end

  class MethodInfo
    getter name : String
    getter args : Array(String)

    def initialize(@name : String, @args : Array(String) = [] of String)
    end
  end

  class TypeInfo
    getter name : String
    getter instance_vars : Array(VarInfo)
    getter methods : Array(MethodInfo)

    def initialize(@name : String)
      @instance_vars = [] of VarInfo
      @methods = [] of MethodInfo
    end
  end

  class MacroExpander
    getter macros : Hash(String, Crystal::Macro)
    getter inherited_hooks : Hash(String, Crystal::Macro)
    getter included_hooks : Hash(String, Crystal::Macro)
    getter constant_arrays : Hash(String, Crystal::ArrayLiteral)
    property current_type : TypeInfo? = nil
    property current_module_name : String? = nil
    property filename : String? = nil

    def initialize(@filename : String? = nil)
      @macros = {} of String => Crystal::Macro
      @inherited_hooks = {} of String => Crystal::Macro
      @included_hooks = {} of String => Crystal::Macro
      @constant_arrays = {} of String => Crystal::ArrayLiteral
    end

    private def parse_macro_generated_code(code_str : String, origin_name : String, call_node : Crystal::ASTNode? = nil) : Crystal::ASTNode
      return Crystal::Nop.new if code_str.strip.empty?
      begin
        Crystal::Parser.new(code_str).parse
      rescue ex : Crystal::SyntaxException
        loc = call_node.try(&.location)
        raise ParseError.new(
          "Syntax error in expanded macro '#{origin_name}': #{ex.message}\nExpanded source:\n#{code_str}",
          filename: @filename,
          line_number: loc.try(&.line_number) || ex.line_number,
          column_number: loc.try(&.column_number) || ex.column_number
        )
      end
    end

    def expand(node : Crystal::ASTNode) : Crystal::ASTNode
      case node
      when Crystal::Expressions
        expanded_exprs = [] of Crystal::ASTNode
        node.expressions.each do |child|
          if child.is_a?(Crystal::Macro)
            if child.name == "inherited" && (ct = @current_type)
              @inherited_hooks[ct.name] = child
              @inherited_hooks[ct.name.split("::").last] = child
            elsif child.name == "included" && (cm = @current_module_name)
              @included_hooks[cm] = child
              @included_hooks[cm.split("::").last] = child
            else
              @macros[child.name] = child
            end
            # Strip macro definition node from runtime AST
            expanded_exprs << Crystal::Nop.new
          elsif child.is_a?(Crystal::Include)
            expanded_exprs << child
            mod_n = child.name.to_s.gsub(/^::/, "")
            if (hook = (@included_hooks[mod_n]? || @included_hooks[mod_n.split("::").last]?)) && (ct = @current_type)
              hook_src = String.build { |io| dump_macro_body(hook.body, {"@type.name" => ct.name, "@type" => ct.name}, io) }
              hook_ast = expand(parse_macro_generated_code(hook_src, "#{mod_n}::included", child))
              if hook_ast.is_a?(Crystal::Expressions)
                hook_ast.expressions.each { |he| expanded_exprs << he }
              else
                expanded_exprs << hook_ast
              end
            end
          elsif child.is_a?(Crystal::Call) && child.obj.nil? && child.name == "include" && child.args.size == 1
            expanded_exprs << child
            mod_n = child.args[0].to_s.gsub(/^::/, "")
            if (hook = (@included_hooks[mod_n]? || @included_hooks[mod_n.split("::").last]?)) && (ct = @current_type)
              hook_src = String.build { |io| dump_macro_body(hook.body, {"@type.name" => ct.name, "@type" => ct.name}, io) }
              hook_ast = expand(parse_macro_generated_code(hook_src, "#{mod_n}::included", child))
              if hook_ast.is_a?(Crystal::Expressions)
                hook_ast.expressions.each { |he| expanded_exprs << he }
              else
                expanded_exprs << hook_ast
              end
            end
          elsif child.is_a?(Crystal::Call) && is_macro_call?(child)
            expanded = expand_call(child)
            if expanded.same?(child)
              expanded_exprs << expand_call_children(child)
            elsif expanded.is_a?(Crystal::Expressions)
              expanded.expressions.each { |e| expanded_exprs << expand(e) }
            else
              expanded_exprs << expand(expanded)
            end
          elsif child.is_a?(Crystal::MacroFor)
            expanded = expand_macro_for(child)
            if expanded.is_a?(Crystal::Expressions)
              expanded.expressions.each { |e| expanded_exprs << expand(e) }
            else
              expanded_exprs << expand(expanded)
            end
          elsif child.is_a?(Crystal::MacroIf)
            expanded = expand_macro_if(child)
            if expanded.is_a?(Crystal::Expressions)
              expanded.expressions.each { |e| expanded_exprs << expand(e) }
            else
              expanded_exprs << expand(expanded)
            end
          else
            expanded_exprs << expand(child)
          end
        end
        Crystal::Expressions.new(expanded_exprs)
      when Crystal::ClassDef
        cls_name = node.name.to_s
        type_info = TypeInfo.new(cls_name)
        prescan_class_body(node.body, type_info)

        old_type = @current_type
        @current_type = type_info

        hook_prepend = [] of Crystal::ASTNode
        if sc = node.superclass
          sc_n = sc.to_s.gsub(/^::/, "")
          if hook = (@inherited_hooks[sc_n]? || @inherited_hooks[sc_n.split("::").last]?)
            hook_src = String.build { |io| dump_macro_body(hook.body, {"@type.name" => cls_name, "@type" => cls_name}, io) }
            hook_ast = expand(parse_macro_generated_code(hook_src, "#{sc_n}::inherited", node))
            if hook_ast.is_a?(Crystal::Expressions)
              hook_prepend.concat(hook_ast.expressions)
            else
              hook_prepend << hook_ast
            end
          end
        end

        if body = node.body
          norm_body = body.is_a?(Crystal::Expressions) ? body : Crystal::Expressions.new([body])
          exp_body = expand(norm_body)
          if !hook_prepend.empty?
            existing = exp_body.is_a?(Crystal::Expressions) ? exp_body.as(Crystal::Expressions).expressions : [exp_body]
            node.body = Crystal::Expressions.new(hook_prepend + existing)
          else
            node.body = exp_body
          end
        elsif !hook_prepend.empty?
          node.body = Crystal::Expressions.new(hook_prepend)
        end

        @current_type = old_type
        node
      when Crystal::ModuleDef
        mod_name = node.name.to_s
        old_mod = @current_module_name
        @current_module_name = mod_name
        if body = node.body
          norm_body = body.is_a?(Crystal::Expressions) ? body : Crystal::Expressions.new([body])
          node.body = expand(norm_body)
        end
        @current_module_name = old_mod
        node
      when Crystal::Def
        if body = node.body
          node.body = expand(body)
        end
        node
      when Crystal::MacroFor
        expand_macro_for(node)
      when Crystal::MacroIf
        expand(expand_macro_if(node))
      when Crystal::MacroVerbatim
        raw_src = String.build { |io| dump_verbatim_body(node.exp, io) }
        return Crystal::Nop.new if raw_src.strip.empty?
        expand(parse_macro_generated_code(raw_src, "verbatim", node))
      when Crystal::Assign
        node.target = expand(node.target)
        node.value = expand(node.value)
        if node.value.is_a?(Crystal::ArrayLiteral)
          t_str = node.target.to_s
          if t_str =~ /^[A-Z]/
            @constant_arrays[t_str] = node.value.as(Crystal::ArrayLiteral)
          end
        end
        node
      when Crystal::BinaryOp
        node.left = expand(node.left)
        node.right = expand(node.right)
        node
      when Crystal::If
        node.cond = expand(node.cond)
        node.then = expand(node.then)
        if node_else = node.else
          node.else = expand(node_else)
        end
        node
      when Crystal::Unless
        node.cond = expand(node.cond)
        node.then = expand(node.then)
        if node_else = node.else
          node.else = expand(node_else)
        end
        node
      when Crystal::While
        node.cond = expand(node.cond)
        node.body = expand(node.body)
        node
      when Crystal::Until
        node.cond = expand(node.cond)
        node.body = expand(node.body)
        node
      when Crystal::Case
        if c_cond = node.cond
          node.cond = expand(c_cond)
        end
        node.whens.each do |w|
          w.conds = w.conds.map { |wc| expand(wc).as(Crystal::ASTNode) }
          w.body = expand(w.body)
        end
        if c_else = node.else
          node.else = expand(c_else)
        end
        node
      when Crystal::ExceptionHandler
        node.body = expand(node.body)
        node.rescues.try(&.each { |r| r.body = expand(r.body) })
        if eh_else = node.else
          node.else = expand(eh_else)
        end
        if eh_ens = node.ensure
          node.ensure = expand(eh_ens)
        end
        node
      when Crystal::OpAssign
        node.target = expand(node.target)
        node.value = expand(node.value)
        node
      when Crystal::Return, Crystal::Break, Crystal::Next
        if r_exp = node.exp
          node.exp = expand(r_exp)
        end
        node
      when Crystal::ArrayLiteral
        node.elements = node.elements.map { |el| expand(el).as(Crystal::ASTNode) }
        node
      when Crystal::TupleLiteral
        node.elements = node.elements.map { |el| expand(el).as(Crystal::ASTNode) }
        node
      when Crystal::HashLiteral
        node.entries = node.entries.map do |en|
          Crystal::HashLiteral::Entry.new(expand(en.key), expand(en.value))
        end
        node
      when Crystal::NamedTupleLiteral
        node.entries = node.entries.map do |en|
          Crystal::NamedTupleLiteral::Entry.new(en.key, expand(en.value))
        end
        node
      when Crystal::StringInterpolation
        node.expressions = node.expressions.map { |ex| expand(ex).as(Crystal::ASTNode) }
        node
      when Crystal::ProcLiteral
        if p_body = node.def.body
          node.def.body = expand(p_body)
        end
        node
      when Crystal::Call
        if is_macro_call?(node)
          expanded = expand_call(node)
          expanded.same?(node) ? expand_call_children(node) : expand(expanded)
        else
          expand_call_children(node)
        end
      else
        node
      end
    end

    private def expand_call_children(node : Crystal::Call) : Crystal::ASTNode
      if block = node.block
        if body = block.body
          block.body = expand(body)
        end
      end
      if obj = node.obj
        node.obj = expand(obj)
      end
      node.args = node.args.map { |a| expand(a) }
      node.named_args.try(&.each { |na| na.value = expand(na.value) })

      # Constant folding for .size / .length on ArrayLiteral
      if (node.name == "size" || node.name == "length") && node.args.empty?
        if (obj = node.obj)
          if obj.is_a?(Crystal::ArrayLiteral)
            return Crystal::NumberLiteral.new(obj.as(Crystal::ArrayLiteral).elements.size)
          elsif obj.is_a?(Crystal::Path)
            target_name = obj.names.last
            if target_name =~ /^[A-Z]/ && (arr_lit = @constant_arrays[target_name]?)
              return Crystal::NumberLiteral.new(arr_lit.elements.size)
            end
          end
        end
      end

      node
    end

    private def prescan_class_body(node : Crystal::ASTNode?, type_info : TypeInfo)
      return unless node
      nodes = node.is_a?(Crystal::Expressions) ? node.expressions : [node]

      nodes.each do |child|
        case child
        when Crystal::TypeDeclaration
          if child.var.is_a?(Crystal::InstanceVar)
            vname = child.var.to_s.gsub(/^@/, "")
            tname = child.declared_type.to_s
            type_info.instance_vars << VarInfo.new(vname, tname) unless type_info.instance_vars.any? { |v| v.name == vname }
          end
        when Crystal::Assign
          if child.target.is_a?(Crystal::InstanceVar)
            vname = child.target.to_s.gsub(/^@/, "")
            type_info.instance_vars << VarInfo.new(vname, "Object") unless type_info.instance_vars.any? { |v| v.name == vname }
          end
        when Crystal::Call
          if ["property", "getter", "setter", "property?", "getter?", "property!", "getter!"].includes?(child.name) && child.args.size > 0
            child.args.each do |arg_item|
              if arg_item.is_a?(Crystal::TypeDeclaration)
                vname = arg_item.var.to_s.gsub(/^@/, "")
                tname = arg_item.declared_type.to_s
                type_info.instance_vars << VarInfo.new(vname, tname) unless type_info.instance_vars.any? { |v| v.name == vname }
              elsif arg_item.is_a?(Crystal::Assign)
                vname = arg_item.target.to_s.gsub(/^@/, "")
                type_info.instance_vars << VarInfo.new(vname, "Object") unless type_info.instance_vars.any? { |v| v.name == vname }
              else
                vname = arg_item.to_s.gsub(/^@/, "").gsub(/^:/, "")
                type_info.instance_vars << VarInfo.new(vname, "Object") unless type_info.instance_vars.any? { |v| v.name == vname }
              end
            end
          end
        when Crystal::Def
          type_info.methods << MethodInfo.new(child.name, child.args.map(&.name))
          child.args.each do |a|
            if a.name.starts_with?("@")
              vname = a.name.gsub(/^@/, "")
              tname = a.restriction.try(&.to_s) || "Object"
              type_info.instance_vars << VarInfo.new(vname, tname) unless type_info.instance_vars.any? { |v| v.name == vname }
            end
          end
        end
      end
    end

    private def is_macro_call?(call : Crystal::Call) : Bool
      is_citrine_bake_macro = (call.obj.nil? || call.obj.to_s == "Citrine") && [
        "bake",
        "bake_asset",
        "bake_texture",
        "bake_model",
        "bake_mesh",
        "bake_cd_track",
        "bake_cd_album",
        "bake_stream",
        "bake_stream_album",
        "bake_dvd_video",
        "bake_video",
        "bake_font",
        "bake_pack",
        "bake_spu2_sound",
        "disc_layout",
        "export_overlay",
        "zone_id",
        "album_track_count",
        "disc_files",
      ].includes?(call.name)

      is_citrine_media_macro = (call.obj.nil? || ["Citrine", "Citrine::Audio", "Audio"].includes?(call.obj.to_s)) && [
        "album",
        "load_album",
        "load_track_titles",
        "load_track_durations",
        "album_track_titles",
        "album_track_durations",
        "album_optical_tracks",
        "album_optical_track_strings",
        "album_track_dur_strings",
        "album_track_duration_strings",
        "album_title",
        "album_name",
        "album_artist",
      ].includes?(call.name)

      is_citrine_bake_macro ||
        is_citrine_media_macro ||
        (call.obj.nil? && (call.name == "record" || call.name == "fsm" || call.name == "fsm!" || call.name == "citrine_ecs" || call.name == "citrine_ecs!")) ||
        @macros.has_key?(call.name)
    end

    private def expand_call(call : Crystal::Call) : Crystal::ASTNode
      case call.name
      when "record"
        expand_record(call)
      when "citrine_ecs!", "citrine_ecs"
        expand_ecs(call)
      when "fsm!", "fsm"
        expand_fsm(call)
      when "bake", "bake_asset"
        expand_bake(call)
      when "bake_texture"
        expand_bake_texture(call)
      when "bake_model"
        expand_bake_model(call)
      when "bake_mesh"
        expand_bake_mesh(call)
      when "bake_cd_track"
        expand_bake_cd_track(call)
      when "bake_cd_album"
        expand_bake_cd_album(call)
      when "bake_stream"
        expand_bake_stream(call)
      when "bake_stream_album"
        expand_bake_stream_album(call)
      when "bake_dvd_video"
        expand_bake_dvd_video(call)
      when "bake_video"
        expand_bake_video(call)
      when "bake_font"
        expand_bake_font(call)
      when "bake_pack"
        expand_bake_pack(call)
      when "disc_layout"
        expand_disc_layout(call)
      when "export_overlay"
        expand_export_overlay(call)
      when "zone_id"
        expand_zone_id(call)
      when "bake_spu2_sound"
        expand_bake_spu2_sound(call)
      when "album_track_count"
        expand_album_track_count(call)
      when "disc_files"
        expand_disc_files(call)
      when "album", "load_album"
        expand_album(call)
      when "load_track_titles", "album_track_titles"
        expand_track_titles(call)
      when "load_track_durations", "album_track_durations"
        expand_track_durations(call)
      when "album_optical_tracks", "album_optical_track_strings"
        expand_optical_tracks(call)
      when "album_track_dur_strings", "album_track_duration_strings"
        expand_track_dur_strings(call)
      when "album_title", "album_name"
        expand_album_title(call)
      when "album_artist"
        expand_album_artist(call)
      else
        if mac = @macros[call.name]?
          expand_user_macro(mac, call)
        else
          call
        end
      end
    end

    # Expands user macro by substituting arguments and re-parsing
    private def expand_user_macro(mac : Crystal::Macro, call : Crystal::Call) : Crystal::ASTNode
      arg_map = {} of String => String
      if t = @current_type
        arg_map["@type.name"] = t.name
      end
      mac.args.each_with_index do |param, idx|
        if actual = call.args[idx]?
          arg_map[param.name] = actual.to_s
        end
      end

      code_str = String.build do |io|
        dump_macro_body(mac.body, arg_map, io)
      end

      parse_macro_generated_code(code_str, mac.name, call)
    end

    private def format_macro_iter_value(item : Crystal::ASTNode) : String
      case item
      when Crystal::StringLiteral then item.value
      when Crystal::SymbolLiteral then item.value
      else                             item.to_s
      end
    end

    private def expand_macro_for(node : Crystal::MacroFor) : Crystal::ASTNode
      var_name = node.vars.first?.try(&.name) || "item"
      exp_str = node.exp.to_s
      code_str = String.build do |io|
        dump_macro_for(node, {} of String => String, io, newline_between: true)
      end
      parse_macro_generated_code(code_str, "for #{var_name} in #{exp_str}", node)
    end

    private def dump_macro_for(
      node : Crystal::MacroFor,
      outer_env : Hash(String, String),
      io : IO,
      newline_between : Bool = false,
    )
      var_name = node.vars.first?.try(&.name) || "item"
      idx_var_name = node.vars[1]?.try(&.name)
      exp_str = node.exp.to_s

      if (exp_str.includes?("@type.instance_vars") || exp_str.includes?("instance_vars")) && (t = @current_type)
        t.instance_vars.each_with_index do |iv, idx|
          env = outer_env.dup
          env[var_name] = iv.name
          env["#{var_name}.name"] = iv.name
          env["#{var_name}.id"] = iv.name
          env["#{var_name}.type"] = iv.type_name
          env["@type.name"] = t.name
          env[idx_var_name] = idx.to_s if idx_var_name
          io << '\n' if newline_between && idx > 0
          dump_macro_body(node.body, env, io)
        end
      elsif (exp_str.includes?("@type.methods") || exp_str.includes?("methods")) && (t = @current_type)
        t.methods.each_with_index do |m, idx|
          env = outer_env.dup
          env[var_name] = m.name
          env["#{var_name}.name"] = m.name
          env["#{var_name}.id"] = m.name
          env["@type.name"] = t.name
          env[idx_var_name] = idx.to_s if idx_var_name
          io << '\n' if newline_between && idx > 0
          dump_macro_body(node.body, env, io)
        end
      else
        iter_items : Array(Crystal::ASTNode)? = nil
        exp_node = node.exp
        case exp_node
        when Crystal::ArrayLiteral
          iter_items = exp_node.elements
        when Crystal::TupleLiteral
          iter_items = exp_node.elements
        when Crystal::RangeLiteral
          if exp_node.from.is_a?(Crystal::NumberLiteral) && exp_node.to.is_a?(Crystal::NumberLiteral)
            if (f_i = exp_node.from.as(Crystal::NumberLiteral).value.to_i?) && (t_i = exp_node.to.as(Crystal::NumberLiteral).value.to_i?)
              rng = exp_node.exclusive? ? (f_i...t_i) : (f_i..t_i)
              iter_items = rng.map { |v| Crystal::NumberLiteral.new(v).as(Crystal::ASTNode) }
            end
          end
        when Crystal::Path
          if arr = (@constant_arrays[exp_node.to_s]? || @constant_arrays[exp_node.names.last]?)
            iter_items = arr.elements
          end
        when Crystal::Var
          if arr = @constant_arrays[exp_node.name]?
            iter_items = arr.elements
          end
        end

        if items = iter_items
          items.each_with_index do |it, idx|
            id_s = format_macro_iter_value(it)
            lit_s = it.to_s
            env = outer_env.dup
            env[var_name] = lit_s
            env["#{var_name}.id"] = id_s
            env["#{var_name}.name"] = id_s
            env["#{var_name}.stringify"] = id_s.inspect
            if t = @current_type
              env["@type.name"] = t.name
            end
            env[idx_var_name] = idx.to_s if idx_var_name
            io << '\n' if newline_between && idx > 0
            dump_macro_body(node.body, env, io)
          end
        end
      end
    end

    private def eval_macro_cond(cond : Crystal::ASTNode, env : Hash(String, String) = {} of String => String) : Bool
      case cond
      when Crystal::BoolLiteral
        cond.value
      when Crystal::NilLiteral
        false
      when Crystal::Not
        !eval_macro_cond(cond.exp, env)
      when Crystal::And
        eval_macro_cond(cond.left, env) && eval_macro_cond(cond.right, env)
      when Crystal::Or
        eval_macro_cond(cond.left, env) || eval_macro_cond(cond.right, env)
      when Crystal::Call
        if cond.obj.nil? && cond.name == "flag?" && cond.args.size == 1
          flg = cond.args[0].to_s.gsub(/^:/, "").gsub(/^"|"$/, "")
          return ["ps2", "mips", "r5900", "little_endian", "bits32"].includes?(flg)
        elsif cond.name == "==" && cond.obj && cond.args.size == 1
          lhs = eval_macro_atom(cond.obj.not_nil!, env)
          rhs = eval_macro_atom(cond.args[0], env)
          return lhs == rhs
        elsif cond.name == "!=" && cond.obj && cond.args.size == 1
          lhs = eval_macro_atom(cond.obj.not_nil!, env)
          rhs = eval_macro_atom(cond.args[0], env)
          return lhs != rhs
        elsif cond.name == ">" && cond.obj && cond.args.size == 1
          l_i = eval_macro_atom(cond.obj.not_nil!, env).to_i? || 0
          r_i = eval_macro_atom(cond.args[0], env).to_i? || 0
          return l_i > r_i
        elsif cond.name == "<" && cond.obj && cond.args.size == 1
          l_i = eval_macro_atom(cond.obj.not_nil!, env).to_i? || 0
          r_i = eval_macro_atom(cond.args[0], env).to_i? || 0
          return l_i < r_i
        end
        true
      else
        s = eval_macro_atom(cond, env)
        s != "false" && s != "nil" && !s.empty?
      end
    end

    private def eval_macro_atom(node : Crystal::ASTNode, env : Hash(String, String)) : String
      key = node.to_s
      return env[key] if env.has_key?(key)
      case node
      when Crystal::StringLiteral then node.value
      when Crystal::SymbolLiteral then node.value
      when Crystal::NumberLiteral then node.value
      when Crystal::BoolLiteral   then node.value.to_s
      when Crystal::Path          then node.names.join("::")
      when Crystal::Var           then env[node.name]? || node.name
      when Crystal::Call
        if node.obj.to_s == "@type"
          if node.name == "name"
            return env["@type.name"]? || @current_type.try(&.name) || ""
          end
        elsif node.obj.try(&.to_s) == "@type.instance_vars" && node.name == "size"
          return (@current_type.try(&.instance_vars.size) || 0).to_s
        elsif node.obj.try(&.to_s) == "@type.methods" && node.name == "size"
          return (@current_type.try(&.methods.size) || 0).to_s
        elsif node.obj.is_a?(Crystal::Var) && (node.name == "name" || node.name == "type")
          v = node.obj.as(Crystal::Var).name
          return env["#{v}.#{node.name}"]? || ""
        end
        key
      else
        key
      end
    end

    private def expand_macro_if(node : Crystal::MacroIf) : Crystal::ASTNode
      branch = eval_macro_cond(node.cond) ? node.then : node.else
      return Crystal::Nop.new if branch.nil? || branch.is_a?(Crystal::Nop)
      code_str = String.build do |io|
        dump_macro_body(branch, {} of String => String, io)
      end
      parse_macro_generated_code(code_str, "macro if", node)
    end

    # Expands `record Point, x : Int32, y : Int32 = 0 do ... end` into an immutable value `struct`
    private def expand_record(call : Crystal::Call) : Crystal::ASTNode
      return call if call.args.empty?
      rec_name = call.args[0].to_s
      body_nodes = [] of Crystal::ASTNode
      init_args = [] of Crystal::Arg

      call.args[1..-1].each do |field_spec|
        case field_spec
        when Crystal::TypeDeclaration
          fname = field_spec.var.to_s.gsub(/^@/, "")
          ftype = field_spec.declared_type
          def_val = field_spec.value
          getter_decl = Crystal::TypeDeclaration.new(Crystal::Var.new(fname), ftype)
          body_nodes << Crystal::Call.new(nil, "getter", [getter_decl] of Crystal::ASTNode)
          init_args << Crystal::Arg.new("@#{fname}", default_value: def_val, restriction: ftype)
        when Crystal::Assign
          fname = field_spec.target.to_s.gsub(/^@/, "")
          def_val = field_spec.value
          body_nodes << Crystal::Call.new(nil, "getter", [Crystal::Var.new(fname)] of Crystal::ASTNode)
          init_args << Crystal::Arg.new("@#{fname}", default_value: def_val)
        else
          fname = field_spec.to_s.gsub(/^@/, "").gsub(/^:/, "")
          body_nodes << Crystal::Call.new(nil, "getter", [Crystal::Var.new(fname)] of Crystal::ASTNode)
          init_args << Crystal::Arg.new("@#{fname}")
        end
      end

      body_nodes << Crystal::Def.new("initialize", init_args, Crystal::Nop.new)
      if blk = call.block
        if b_body = blk.body
          if b_body.is_a?(Crystal::Expressions)
            body_nodes.concat(b_body.expressions)
          else
            body_nodes << b_body
          end
        end
      end

      Crystal::ClassDef.new(Crystal::Path.new([rec_name]), Crystal::Expressions.new(body_nodes), struct: true)
    end

    private def dump_macro_body(node : Crystal::ASTNode, env : Hash(String, String), io : IO)
      case node
      when Crystal::Expressions
        node.expressions.each { |child| dump_macro_body(child, env, io) }
      when Crystal::MacroLiteral
        io << node.value
      when Crystal::MacroExpression
        if exp = node.exp
          key = exp.to_s
          if env.has_key?(key)
            io << env[key]
          elsif exp.is_a?(Crystal::Call) && exp.obj.is_a?(Crystal::Var) && exp.name == "name"
            v = exp.obj.as(Crystal::Var).name
            io << env["#{v}.name"]? || env[v]? || ""
          elsif exp.is_a?(Crystal::Call) && exp.obj.is_a?(Crystal::Var) && exp.name == "type"
            v = exp.obj.as(Crystal::Var).name
            io << env["#{v}.type"]? || ""
          elsif exp.is_a?(Crystal::Call) && exp.obj.to_s == "@type" && exp.name == "name"
            io << env["@type.name"]? || @current_type.try(&.name) || ""
          elsif exp.is_a?(Crystal::Var) && env.has_key?(exp.name)
            io << env[exp.name]
          else
            io << exp.to_s
          end
        end
      when Crystal::MacroIf
        if eval_macro_cond(node.cond, env)
          dump_macro_body(node.then, env, io)
        elsif node_else = node.else
          dump_macro_body(node_else, env, io)
        end
      when Crystal::MacroVerbatim
        dump_verbatim_body(node.exp, io)
      when Crystal::MacroFor
        dump_macro_for(node, env, io)
      when Crystal::Var
        if env.has_key?(node.name)
          io << env[node.name]
        else
          io << node.to_s
        end
      else
        io << node.to_s
      end
    end

    private def dump_verbatim_body(node : Crystal::ASTNode, io : IO)
      case node
      when Crystal::Expressions
        node.expressions.each { |child| dump_verbatim_body(child, io) }
      when Crystal::MacroLiteral
        io << node.value
      when Crystal::MacroExpression
        if node.output?
          io << "{{" << node.exp.to_s << "}}"
        else
          io << "{% " << node.exp.to_s << " %}"
        end
      when Crystal::MacroVerbatim
        dump_verbatim_body(node.exp, io)
      else
        io << node.to_s
      end
    end

    # Expands citrine_ecs! into typed component structs, ID constants, and archetype bitmasks
    private def expand_ecs(call : Crystal::Call) : Crystal::ASTNode
      block = call.block
      return call unless block

      exprs = [] of Crystal::ASTNode
      component_names = [] of String

      if body = block.body
        body_nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
        body_nodes.each do |child|
          if child.is_a?(Crystal::Call) && (child.name == "component" || child.name == "entity")
            if first_arg = child.args.first?
              cname = first_arg.to_s
              bit_shift = component_names.size
              component_names << cname
              exprs << Crystal::Assign.new(
                Crystal::Var.new("COMPONENT_#{cname.upcase}"),
                Crystal::NumberLiteral.new(component_names.size)
              )
              if bit_shift < 30
                exprs << Crystal::Assign.new(
                  Crystal::Var.new("MASK_#{cname.upcase}"),
                  Crystal::NumberLiteral.new(1 << bit_shift)
                )
              end
              if (nargs = child.named_args) && !nargs.empty? && cname =~ /\A[A-Z]\w*\z/
                struct_src = String.build do |io|
                  io << "struct " << cname << "\n"
                  nargs.each do |na|
                    io << "  property " << na.name << " : " << na.value.to_s << "\n"
                  end
                  io << "  def initialize("
                  nargs.each_with_index do |na, idx|
                    io << ", " if idx > 0
                    io << "@" << na.name << " : " << na.value.to_s
                  end
                  io << ")\n  end\nend\n"
                end
                struct_ast = expand(parse_macro_generated_code(struct_src, "citrine_ecs!(#{cname})", child))
                exprs << struct_ast
              end
            end
          end
        end
      end

      # Emit total component count
      exprs << Crystal::Assign.new(
        Crystal::Var.new("TOTAL_COMPONENTS"),
        Crystal::NumberLiteral.new(component_names.size)
      )

      Crystal::Expressions.new(exprs)
    end

    # Expands fsm! BossAI, initial: :idle do ... end
    private def expand_fsm(call : Crystal::Call) : Crystal::ASTNode
      block = call.block
      return call unless block

      fsm_name = call.args.first?.try(&.to_s) || "FSM"
      var_name = "#{fsm_name.underscore}_state"

      exprs = [] of Crystal::ASTNode
      state_names = [] of String

      if body = block.body
        body_nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
        body_nodes.each do |child|
          if child.is_a?(Crystal::Call) && child.name == "state"
            if s_arg = child.args.first?
              s_name = s_arg.to_s.gsub(/^:/, "")
              state_names << s_name
              # STATE_<NAME> = idx
              exprs << Crystal::Assign.new(
                Crystal::Var.new("STATE_#{s_name.upcase}"),
                Crystal::NumberLiteral.new(state_names.size - 1)
              )
            end
          end
        end
      end

      # Initial state assignment
      exprs << Crystal::Assign.new(
        Crystal::Var.new(var_name),
        Crystal::NumberLiteral.new(0)
      )

      Crystal::Expressions.new(exprs)
    end

    private def resolve_asset_path(rel_path : String) : String
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      File.expand_path(rel_path, base_dir)
    end

    private def expand_bake(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      full_src = resolve_asset_path(src_rel)
      asset = Citrine::ISO::DiscManifest.current.add_file(full_src, target_rel)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_texture(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      width = (call.args.size > 2 && call.args[2].is_a?(Crystal::NumberLiteral)) ? call.args[2].as(Crystal::NumberLiteral).value.to_i : 128
      height = (call.args.size > 3 && call.args[3].is_a?(Crystal::NumberLiteral)) ? call.args[3].as(Crystal::NumberLiteral).value.to_i : 128
      clut = (call.args.size > 4 && call.args[4].is_a?(Crystal::NumberLiteral)) ? call.args[4].as(Crystal::NumberLiteral).value.to_i : 8

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(png|jpg|jpeg|bmp)$/i, ".cbt")
      out_full = File.join(base_dir, out_target)

      # Convert if source is an image and target is .cbt and target is missing, stale, or mismatched dimensions
      if File.exists?(full_src)
        ext = File.extname(full_src).downcase
        if [".png", ".jpg", ".jpeg", ".bmp"].includes?(ext) && out_full.ends_with?(".cbt")
          dim_mismatch = false
          if File.exists?(out_full) && File.size(out_full) >= 10
            hdr = Bytes.new(10)
            if (File.open(out_full) { |f| f.read_fully?(hdr) } rescue nil) && hdr[0, 4] == "CBT1".to_slice
              cur_w = IO::ByteFormat::LittleEndian.decode(UInt16, hdr[4, 2]).to_i
              cur_h = IO::ByteFormat::LittleEndian.decode(UInt16, hdr[6, 2]).to_i
              dim_mismatch = (cur_w != width || cur_h != height)
            end
          end
          is_stale = !File.exists?(out_full) || dim_mismatch || (File.info(full_src).modification_time > File.info(out_full).modification_time)
          if is_stale
            begin
              Importers::FluoriteMedia.convert_texture(
                full_src,
                out_full,
                Importers::FluoriteMedia::TextureConfig.new(width: width, height: height, clut_bits: clut)
              )
            rescue
            end
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_texture(
        File.exists?(out_full) ? out_full : full_src,
        out_target,
        width: width,
        height: height,
        clut: clut
      )
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_mesh(call : Crystal::Call) : Crystal::ASTNode
      expand_bake_model(call)
    end

    private def expand_bake_model(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      tex_size = (call.args.size > 2 && call.args[2].is_a?(Crystal::NumberLiteral)) ? call.args[2].as(Crystal::NumberLiteral).value.to_i : 128
      clut = (call.args.size > 3 && call.args[3].is_a?(Crystal::NumberLiteral)) ? call.args[3].as(Crystal::NumberLiteral).value.to_i : 8

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(glb|gltf|obj|fbx)$/i, ".cbm")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src)
        ext = File.extname(full_src).downcase
        is_stale = !File.exists?(out_full) || (File.info(full_src).modification_time > File.info(out_full).modification_time)
        if is_stale
          begin
            model = case ext
                    when ".glb"
                      Importers::MeshImporter.import_glb(File.read(full_src).to_slice, File.basename(src_rel, ext))
                    when ".gltf"
                      Importers::MeshImporter.import_gltf_model(File.read(full_src), nil, File.basename(src_rel, ext))
                    when ".obj"
                      Importers::MeshImporter.import_obj_model(File.read(full_src), File.basename(src_rel, ext))
                    when ".fbx"
                      Importers::FbxImporter.import(File.read(full_src).to_slice, File.basename(src_rel, ext))
                    else
                      nil
                    end

            if model
              # Process materials and convert embedded or referenced textures to .cbt
              model.materials.each_with_index do |mat, mat_idx|
                if embedded_bytes = mat.embedded_image_bytes
                  img_ext = mat.embedded_image_mime == "image/jpeg" ? ".jpg" : ".png"
                  temp_img = File.join(base_dir, "#{File.basename(src_rel, ext)}_mat#{mat_idx}#{img_ext}")
                  File.write(temp_img, embedded_bytes)

                  cbt_name = "#{File.basename(src_rel, ext)}_mat#{mat_idx}.cbt"
                  cbt_full = File.join(base_dir, cbt_name)
                  begin
                    Importers::FluoriteMedia.convert_texture(
                      temp_img,
                      cbt_full,
                      Importers::FluoriteMedia::TextureConfig.new(width: tex_size, height: tex_size, clut_bits: clut)
                    )
                    mat.texture_path = cbt_name
                    Citrine::ISO::DiscManifest.current.add_file(cbt_full, cbt_name)
                  rescue
                  end
                elsif !mat.texture_path.empty?
                  tex_full = resolve_asset_path(mat.texture_path)
                  if File.exists?(tex_full)
                    cbt_name = File.basename(mat.texture_path).sub(/\.(png|jpg|jpeg|bmp)$/i, ".cbt")
                    cbt_full = File.join(base_dir, cbt_name)
                    begin
                      Importers::FluoriteMedia.convert_texture(
                        tex_full,
                        cbt_full,
                        Importers::FluoriteMedia::TextureConfig.new(width: tex_size, height: tex_size, clut_bits: clut)
                      )
                      mat.texture_path = cbt_name
                      Citrine::ISO::DiscManifest.current.add_file(cbt_full, cbt_name)
                    rescue
                    end
                  end
                end
              end

              # Export to CBM2 format
              cbm_data = Importers::MeshImporter.export_cbm2(model)
              File.write(out_full, cbm_data)
            end
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_file(
        File.exists?(out_full) ? out_full : full_src,
        out_target
      )
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_cd_track(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::NumberLiteral.new(0) if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      track_num = (call.args.size > 1 && call.args[1].is_a?(Crystal::NumberLiteral)) ? call.args[1].as(Crystal::NumberLiteral).value.to_i : nil

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      ext = File.extname(full_src).downcase
      final_track_path = full_src
      if [".wav", ".mp3", ".ogg", ".flac"].includes?(ext)
        out_raw_name = sprintf("track%02d.raw", track_num || Citrine::ISO::DiscManifest.current.next_cd_track_number)
        out_raw_path = File.join(base_dir, out_raw_name)
        if !File.exists?(out_raw_path) || (File.info(full_src).modification_time > File.info(out_raw_path).modification_time)
          begin
            Citrine::Importers::FluoriteMedia.convert_cdda(full_src, out_raw_path)
          rescue
          end
        end
        final_track_path = out_raw_path if File.exists?(out_raw_path)
      end

      asset = Citrine::ISO::DiscManifest.current.add_cd_track(final_track_path, track_num)
      Crystal::NumberLiteral.new(asset.track_number || 2)
    end

    private def expand_bake_cd_album(call : Crystal::Call) : Crystal::ASTNode
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      meta = load_album_metadata(call)

      # Register all generated track*.raw into DiscManifest
      if Dir.exists?(base_dir)
        raw_tracks = Dir.children(base_dir).select { |f| f =~ /^track\d+\.raw$/i }.sort_by do |f|
          md = f.match(/track(\d+)/i)
          md ? md[1].to_i : 999
        end

        raw_tracks.each do |raw_f|
          raw_path = File.join(base_dir, raw_f)
          md = raw_f.match(/track(\d+)/i)
          t_num = md ? md[1].to_i : nil
          Citrine::ISO::DiscManifest.current.add_cd_track(raw_path, t_num)
        end

        # Register cover.cbt if present
        cbt_path = File.join(base_dir, "cover.cbt")
        if File.exists?(cbt_path)
          Citrine::ISO::DiscManifest.current.add_file(cbt_path, "COVER.CBT")
        end

        # Register album_metadata.json if present
        json_path = File.join(base_dir, "album_metadata.json")
        if File.exists?(json_path)
          Citrine::ISO::DiscManifest.current.add_file(json_path, "ALBUM.JSON")
        end
      end

      count = meta ? meta.size : Citrine::ISO::DiscManifest.current.cd_audio_tracks.size
      Crystal::NumberLiteral.new(count)
    end

    private def expand_bake_stream(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      bitrate = 96_000
      call.named_args.try(&.each do |narg|
        if narg.name == "bitrate"
          if narg.value.is_a?(Crystal::NumberLiteral)
            bitrate = narg.value.as(Crystal::NumberLiteral).value.to_i
          elsif narg.value.is_a?(Crystal::Call) && narg.value.as(Crystal::Call).name == "kbps"
            obj = narg.value.as(Crystal::Call).obj
            if obj.is_a?(Crystal::NumberLiteral)
              bitrate = obj.as(Crystal::NumberLiteral).value.to_i * 1000
            end
          end
        elsif narg.name == "quality"
          val = narg.value.to_s.sub(/^:/, "")
          case val
          when "hi", "high", "studio"      then bitrate = 192_000
          when "mid", "medium", "standard" then bitrate = 96_000
          when "low", "compact"            then bitrate = 64_000
          when "voice", "speech"           then bitrate = 32_000
          end
        end
      end)

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(wav|ogg|mp3|flac|m4a|aac)$/i, ".cas")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && (!File.exists?(out_full) || File.info(full_src).modification_time > File.info(out_full).modification_time)
        ext = File.extname(full_src).downcase
        if [".wav", ".ogg", ".mp3", ".flac", ".m4a", ".aac"].includes?(ext)
          begin
            Citrine::Importers::FluoriteMedia.convert_to_cas(full_src, out_full, bitrate: bitrate)
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_file(File.exists?(out_full) ? out_full : full_src, out_target)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_stream_album(call : Crystal::Call) : Crystal::ASTNode
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      album_dir = File.join(base_dir, "album")
      if call.args.size > 0 && call.args.first.is_a?(Crystal::StringLiteral)
        arg_val = call.args.first.as(Crystal::StringLiteral).value
        expanded = File.expand_path(arg_val, base_dir)
        album_dir = expanded if Dir.exists?(expanded)
      end

      bitrate = 96_000
      call.named_args.try(&.each do |narg|
        if narg.name == "bitrate"
          if narg.value.is_a?(Crystal::NumberLiteral)
            bitrate = narg.value.as(Crystal::NumberLiteral).value.to_i
          elsif narg.value.is_a?(Crystal::Call) && narg.value.as(Crystal::Call).name == "kbps"
            obj = narg.value.as(Crystal::Call).obj
            if obj.is_a?(Crystal::NumberLiteral)
              bitrate = obj.as(Crystal::NumberLiteral).value.to_i * 1000
            end
          end
        elsif narg.name == "quality"
          val = narg.value.to_s.sub(/^:/, "")
          case val
          when "hi", "high", "studio"      then bitrate = 192_000
          when "mid", "medium", "standard" then bitrate = 96_000
          when "low", "compact"            then bitrate = 64_000
          when "voice", "speech"           then bitrate = 32_000
          end
        end
      end)

      if Dir.exists?(album_dir)
        json_path = File.join(base_dir, "album_metadata.json")
        existing_cas = Dir.children(base_dir).any? { |f| f =~ /^track\d+\.cas$/i }
        needs_regen = false
        if !existing_cas || !File.exists?(json_path)
          needs_regen = true
        else
          meta_mtime = File.info(json_path).modification_time
          audio_exts = [".ogg", ".mp3", ".wav", ".flac", ".m4a"]
          album_files = Dir.children(album_dir).select do |f|
            audio_exts.includes?(File.extname(f).downcase)
          end
          if album_files.any? { |f| File.info(File.join(album_dir, f)).modification_time > meta_mtime }
            needs_regen = true
          end
        end

        if !needs_regen && existing_cas
          first_cas = Dir.children(base_dir).find { |f| f =~ /^track\d+\.cas$/i }
          if first_cas
            f_path = File.join(base_dir, first_cas)
            if File.size(f_path) >= 16
              hdr_bytes = Bytes.new(16)
              has_hdr = File.open(f_path) do |f|
                f.read_fully?(hdr_bytes) != nil
              end rescue false
              if has_hdr && hdr_bytes[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01]
                cas_sr = IO::ByteFormat::LittleEndian.decode(UInt32, hdr_bytes[8, 4])
                target_sr = Citrine::Importers::CasConfig.new(bitrate: bitrate).sample_rate.to_u32
                if cas_sr != target_sr
                  needs_regen = true
                end
              end
            end
          end
        end

        if needs_regen
          Citrine::Importers::FluoriteMedia.import_stream_album(album_dir, base_dir, bitrate: bitrate) rescue nil
        end
      end

      count = 0
      if Dir.exists?(base_dir)
        cas_tracks = Dir.children(base_dir).select { |f| f =~ /^track\d+\.cas$/i }.sort_by do |f|
          md = f.match(/track(\d+)/i)
          md ? md[1].to_i : 999
        end

        cas_tracks.each do |cas_f|
          cas_path = File.join(base_dir, cas_f)
          Citrine::ISO::DiscManifest.current.add_file(cas_path, cas_f.upcase)
          count += 1
        end

        cbt_path = File.join(base_dir, "cover.cbt")
        if File.exists?(cbt_path)
          Citrine::ISO::DiscManifest.current.add_file(cbt_path, "COVER.CBT")
        end

        json_path = File.join(base_dir, "album_metadata.json")
        if File.exists?(json_path)
          Citrine::ISO::DiscManifest.current.add_file(json_path, "ALBUM.JSON")
        end
      end

      Crystal::NumberLiteral.new(count)
    end

    private def expand_bake_dvd_video(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(mp4|avi|mov|mkv)$/i, ".pss")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && (!File.exists?(out_full) || File.info(full_src).modification_time > File.info(out_full).modification_time)
        ext = File.extname(full_src).downcase
        if [".mp4", ".avi", ".mov", ".mkv", ".webm"].includes?(ext)
          begin
            Citrine::Importers::FluoriteMedia.convert_video(full_src, out_full, Citrine::Importers::FluoriteMedia::VideoConfig.new(fps: 15))
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_dvd_video(File.exists?(out_full) ? out_full : full_src, out_target)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_spu2_sound(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(wav|ogg|mp3|flac)$/i, ".vag")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && (!File.exists?(out_full) || File.info(full_src).modification_time > File.info(out_full).modification_time)
        ext = File.extname(full_src).downcase
        if [".wav", ".ogg", ".mp3", ".flac"].includes?(ext)
          begin
            Citrine::Importers::FluoriteMedia.convert_audio(full_src, out_full, Citrine::Importers::FluoriteMedia::AudioConfig.new(sample_rate: 22050))
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_spu2_sound(File.exists?(out_full) ? out_full : full_src, out_target)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_album_track_count(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      count = meta ? meta.size : 0
      Crystal::NumberLiteral.new(count)
    end

    private def expand_disc_files(call : Crystal::Call) : Crystal::ASTNode
      elems = [] of Crystal::ASTNode
      Citrine::ISO::DiscManifest.current.data_files.each do |a|
        elems << Crystal::StringLiteral.new(a.target_name)
      end
      Crystal::ArrayLiteral.new(elems)
    end

    private def load_album_metadata(call : Crystal::Call) : Array(JSON::Any)?
      arg_path = if call.args.size > 0 && call.args.first.is_a?(Crystal::StringLiteral)
                   call.args.first.as(Crystal::StringLiteral).value
                 else
                   nil
                 end

      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      album_dir = File.join(base_dir, "album")
      full_path = File.join(base_dir, "album_metadata.json")

      if arg_path
        expanded = File.expand_path(arg_path, base_dir)
        if Dir.exists?(expanded) || arg_path.ends_with?("/") || arg_path.ends_with?("\\")
          album_dir = expanded
        elsif arg_path.ends_with?(".json")
          full_path = expanded
        end
      end

      # If metadata JSON does not exist or is stale, check if an album directory exists to auto-generate it
      if Dir.exists?(album_dir)
        needs_regen = false
        if !File.exists?(full_path)
          needs_regen = true
        else
          meta_mtime = File.info(full_path).modification_time
          audio_exts = [".ogg", ".mp3", ".wav", ".flac", ".m4a"]
          album_files = Dir.children(album_dir).select do |f|
            audio_exts.includes?(File.extname(f).downcase)
          end
          if album_files.any? { |f| File.info(File.join(album_dir, f)).modification_time > meta_mtime }
            needs_regen = true
          else
            begin
              parsed_check = JSON.parse(File.read(full_path)).as_a
              needs_regen = (parsed_check.size != album_files.size)
            rescue
              needs_regen = true
            end
          end
        end

        if needs_regen
          Importers::FluoriteMedia.import_album(album_dir, base_dir) rescue nil
        end
      end

      if File.exists?(full_path)
        begin
          JSON.parse(File.read(full_path)).as_a
        rescue
          nil
        end
      else
        nil
      end
    end

    private def expand_track_titles(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      elements = [] of Crystal::ASTNode
      if meta
        meta.each do |item|
          t_num = item["track_number"]?.try(&.as_i?) || 1
          t_title = item["title"]?.try(&.as_s?) || "Track"
          if md = t_title.match(/^\d+\s*[\.\-]?\s*(.+)$/)
            t_title = md[1].strip
          end
          prefix = t_num < 10 ? "0#{t_num}" : "#{t_num}"
          elements << Crystal::StringLiteral.new("#{prefix} #{t_title}")
        end
      end
      Crystal::ArrayLiteral.new(elements)
    end

    private def expand_track_durations(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      elements = [] of Crystal::ASTNode
      if meta
        meta.each do |item|
          dur_any = item["duration_seconds"]?
          dur = if dur_any
                  dur_any.as_f? || dur_any.as_i?.try(&.to_f) || 0.0
                else
                  0.0
                end
          elements << Crystal::NumberLiteral.new(dur.to_i)
        end
      end
      Crystal::ArrayLiteral.new(elements)
    end

    private def expand_album_title(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      first = meta ? meta.first? : nil
      album_name = first ? (first["album"]?.try(&.as_s?) || "Unknown Album") : "Unknown Album"
      Crystal::StringLiteral.new(album_name)
    end

    private def expand_album_artist(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      first = meta ? meta.first? : nil
      artist_name = first ? (first["artist"]?.try(&.as_s?) || "Unknown Artist") : "Unknown Artist"
      Crystal::StringLiteral.new(artist_name)
    end

    private def expand_optical_tracks(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      elements = [] of Crystal::ASTNode
      if meta
        meta.each_with_index do |item, idx|
          t_num = item["track_number"]?.try(&.as_i?) || (idx + 1)
          prefix = t_num < 10 ? "0#{t_num}" : "#{t_num}"
          elements << Crystal::StringLiteral.new("Track #{prefix}: TRACK#{prefix}.CAS (96 kbps SPU2 Stream)")
        end
      end
      Crystal::ArrayLiteral.new(elements)
    end

    private def expand_track_dur_strings(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      elements = [] of Crystal::ASTNode
      if meta
        meta.each do |item|
          dur_any = item["duration_seconds"]?
          dur = if dur_any
                  dur_any.as_f? || dur_any.as_i?.try(&.to_f) || 0.0
                else
                  0.0
                end
          dur_i = dur.to_i
          m = dur_i // 60
          s = dur_i % 60
          m_str = m < 10 ? "0#{m}" : "#{m}"
          s_str = s < 10 ? "0#{s}" : "#{s}"
          elements << Crystal::StringLiteral.new("#{m_str}:#{s_str}")
        end
      end
      Crystal::ArrayLiteral.new(elements)
    end

    private def expand_album(call : Crystal::Call) : Crystal::ASTNode
      meta = load_album_metadata(call)
      first = meta ? meta.first? : nil
      album_title = first ? (first["album"]?.try(&.as_s?) || "Unknown Album") : "Unknown Album"
      album_artist = first ? (first["artist"]?.try(&.as_s?) || "Unknown Artist") : "Unknown Artist"

      track_nodes = [] of Crystal::ASTNode
      if meta
        meta.each_with_index do |item, idx|
          t_num = item["track_number"]?.try(&.as_i?) || (idx + 1)
          prefix = t_num < 10 ? "0#{t_num}" : "#{t_num}"
          title = item["title"]?.try(&.as_s?) || "Track #{prefix}"
          artist = item["artist"]?.try(&.as_s?) || album_artist
          album = item["album"]?.try(&.as_s?) || album_title

          dur_any = item["duration_seconds"]?
          dur = if dur_any
                  dur_any.as_f? || dur_any.as_i?.try(&.to_f) || 0.0
                else
                  0.0
                end
          dur_i = dur.to_i
          m = dur_i // 60
          s = dur_i % 60
          m_str = m < 10 ? "0#{m}" : "#{m}"
          s_str = s < 10 ? "0#{s}" : "#{s}"
          dur_s = "#{m_str}:#{s_str}"

          stream_file = item["output_file"]?.try(&.as_s?) || "track#{prefix}.cas"
          stream_basename = File.basename(stream_file)
          optical_str = "Track #{prefix}: TRACK#{prefix}.CAS (96 kbps SPU2 Stream)"

          track_call = Crystal::Call.new(
            Crystal::Path.new(["Citrine", "Audio", "Track"]),
            "new",
            [
              Crystal::NumberLiteral.new(idx),
              Crystal::NumberLiteral.new(t_num),
              Crystal::StringLiteral.new(title),
              Crystal::StringLiteral.new(artist),
              Crystal::StringLiteral.new(album),
              Crystal::NumberLiteral.new(dur_i),
              Crystal::StringLiteral.new(dur_s),
              Crystal::StringLiteral.new(stream_basename),
              Crystal::StringLiteral.new(optical_str),
            ] of Crystal::ASTNode
          )
          track_nodes << track_call
        end
      end

      tracks_array = Crystal::ArrayLiteral.new(track_nodes)
      Crystal::Call.new(
        Crystal::Path.new(["Citrine", "Audio", "Album"]),
        "new",
        [
          Crystal::StringLiteral.new(album_title),
          Crystal::StringLiteral.new(album_artist),
          tracks_array,
        ] of Crystal::ASTNode
      )
    end

    private def extract_macro_str(node : Crystal::ASTNode) : String
      case node
      when Crystal::StringLiteral then node.value
      when Crystal::SymbolLiteral then node.value
      when Crystal::Var           then node.name
      else                             node.to_s.gsub(/^:/, "").gsub(/^"|"$/, "")
      end
    end

    private def expand_zone_id(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::NumberLiteral.new(0) if call.args.empty?
      zname = extract_macro_str(call.args[0])
      zid = Citrine::ISO::DiscManifest.current.zone_id_for(zname)
      Crystal::NumberLiteral.new(zid.to_i32)
    end

    # Declarative physical disc LBA layout DSL:
    # Citrine.disc_layout do
    #   pack_by_default true
    #   zone :downtown, pack: "DOWNTOWN.PAK" do
    #     place "assets/downtown/**"
    #     replicate "assets/shared/**"
    #     side_by_side "DOWNTOWN.PAK", "assets/music/downtown.cas"
    #   end
    #   loose "assets/config/**"
    # end
    private def expand_disc_layout(call : Crystal::Call) : Crystal::ASTNode
      manifest = Citrine::ISO::DiscManifest.current
      emitted_calls = [] of Crystal::ASTNode
      if blk = call.block
        stmts = blk.body.is_a?(Crystal::Expressions) ? blk.body.as(Crystal::Expressions).expressions : [blk.body]
        stmts.each do |stmt|
          next unless stmt.is_a?(Crystal::Call)
          case stmt.name
          when "media"
            if a0 = stmt.args.first?
              mstr = extract_macro_str(a0).downcase
              manifest.media_type = (mstr == "cd" || mstr == "cdrom") ? :cd : :dvd
            end
          when "contiguous_zones!", "contiguous_zones"
            if a0 = stmt.args.first?
              manifest.require_contiguous_zones = (a0.to_s != "false")
            else
              manifest.require_contiguous_zones = true
            end
          when "pack_by_default"
            if a0 = stmt.args.first?
              manifest.pack_by_default = (a0.to_s != "false")
            end
          when "default_pack"
            if a0 = stmt.args.first?
              manifest.default_pack_name = extract_macro_str(a0)
            end
          when "loose"
            stmt.args.each { |a| manifest.add_loose_pattern(extract_macro_str(a)) }
          when "side_by_side"
            manifest.add_side_by_side(stmt.args.map { |a| extract_macro_str(a) })
          when "replicate", "duplicate"
            next if stmt.args.empty?
            pat = extract_macro_str(stmt.args[0])
            stmt.named_args.try(&.each do |na|
              if (na.name == "across" || na.name == "zones") && na.value.is_a?(Crystal::ArrayLiteral)
                na.value.as(Crystal::ArrayLiteral).elements.each do |el|
                  zn = extract_macro_str(el)
                  zspec = manifest.ensure_zone(zn)
                  zspec.replicate_patterns << pat unless zspec.replicate_patterns.includes?(pat)
                end
              end
            end)
          when "rooms"
            next if stmt.args.empty?
            glob_rel = extract_macro_str(stmt.args[0])
            assets_dir = "assets/rooms"
            pack_prefix = "R"
            ovl_dir = "ovl"
            start_id = 1
            stmt.named_args.try(&.each do |na|
              case na.name
              when "assets_dir"  then assets_dir = extract_macro_str(na.value).gsub('\\', '/').rstrip('/')
              when "pack_prefix" then pack_prefix = extract_macro_str(na.value)
              when "ovl_dir"     then ovl_dir = extract_macro_str(na.value).gsub('\\', '/').strip('/')
              when "start_id"    then start_id = na.value.to_s.to_i? || 1
              end
            end)
            base_dir = @filename ? File.dirname(@filename.not_nil!) : Dir.current
            abs_glob = File.expand_path(glob_rel, base_dir).gsub('\\', '/')
            matched_files = Dir.glob(abs_glob).select { |p| File.file?(p) }.sort!
            matched_files.each_with_index do |full_src, idx|
              norm_src = full_src.gsub('\\', '/')
              stem = File.basename(norm_src, ".cr")
              short_tag = stem.includes?("_") ? stem.split("_").first : stem
              pack_name = sprintf("%s%02d.PAK", pack_prefix, idx)
              oid = start_id + idx
              clean_ov_tgt = "#{ovl_dir}/#{short_tag}.ovl"
              zspec = manifest.ensure_zone(stem, pack_name)
              zspec.contiguous = true
              manifest.add_overlay(oid, clean_ov_tgt, norm_src)
              zspec.overlay_target = clean_ov_tgt
              zspec.place_patterns << "#{assets_dir}/#{stem}/**"
              zspec.stream_patterns << "#{assets_dir}/#{stem}/*.cas"
              emitted_calls << Crystal::Call.new(
                Crystal::Path.new(["Citrine"]),
                "register_overlay",
                [
                  Crystal::NumberLiteral.new(oid),
                  Crystal::StringLiteral.new(clean_ov_tgt),
                  Crystal::StringLiteral.new(norm_src),
                ] of Crystal::ASTNode
              )
            end
          when "zone", "room"
            next if stmt.args.empty?
            zname = extract_macro_str(stmt.args[0])
            pack_name : String? = nil
            is_contig = (stmt.name == "room") || manifest.require_contiguous_zones
            if stmt.args.size > 1 && stmt.args[1].is_a?(Crystal::StringLiteral)
              pack_name = stmt.args[1].as(Crystal::StringLiteral).value
            end
            stmt.named_args.try(&.each do |na|
              if na.name == "pack"
                pack_name = extract_macro_str(na.value)
              elsif na.name == "contiguous"
                is_contig = (na.value.to_s != "false")
              end
            end)
            zspec = manifest.ensure_zone(zname, pack_name)
            zspec.contiguous = true if is_contig
            if zblk = stmt.block
              zstmts = zblk.body.is_a?(Crystal::Expressions) ? zblk.body.as(Crystal::Expressions).expressions : [zblk.body]
              zstmts.each do |zs|
                next unless zs.is_a?(Crystal::Call)
                case zs.name
                when "contiguous!", "contiguous"
                  zspec.contiguous = zs.args.empty? ? true : (zs.args[0].to_s != "false")
                when "overlay"
                  if zs.args.size >= 2
                    oid = zs.args[0].to_s.to_i? || zspec.zone_id.to_i
                    src_rel = extract_macro_str(zs.args[1])
                    tgt_rel = if zs.args.size >= 3
                                extract_macro_str(zs.args[2])
                              else
                                named_tgt : String? = nil
                                zs.named_args.try(&.each do |na|
                                  named_tgt = extract_macro_str(na.value) if na.name == "target"
                                end)
                                named_tgt || "ovl/#{zspec.name}.ovl"
                              end
                    full_ov_src = resolve_asset_path(src_rel).gsub('\\', '/')
                    clean_ov_tgt = tgt_rel.gsub('\\', '/').lstrip('/')
                    manifest.add_overlay(oid, clean_ov_tgt, full_ov_src)
                    zspec.overlay_target = clean_ov_tgt
                    zspec.contiguous = true
                    emitted_calls << Crystal::Call.new(
                      Crystal::Path.new(["Citrine"]),
                      "register_overlay",
                      [
                        Crystal::NumberLiteral.new(oid),
                        Crystal::StringLiteral.new(clean_ov_tgt),
                        Crystal::StringLiteral.new(full_ov_src),
                      ] of Crystal::ASTNode
                    )
                  elsif zs.args.size == 1
                    zspec.overlay_target = extract_macro_str(zs.args[0]).gsub('\\', '/').lstrip('/')
                    zspec.contiguous = true
                  end
                when "place", "include_files"
                  zs.args.each { |a| zspec.place_patterns << extract_macro_str(a) }
                when "replicate", "duplicate"
                  zs.args.each { |a| zspec.replicate_patterns << extract_macro_str(a) }
                when "side_by_side"
                  zs.args.each { |a| zspec.side_by_side_items << extract_macro_str(a) }
                when "stream"
                  if zspec.contiguous
                    zs.args.each { |a| zspec.stream_patterns << extract_macro_str(a) }
                  else
                    p_label = zspec.pack_name || "#{zspec.name.upcase}.PAK"
                    zspec.side_by_side_items << p_label unless zspec.side_by_side_items.includes?(p_label)
                    zs.args.each { |a| zspec.side_by_side_items << extract_macro_str(a) }
                  end
                end
              end
            end
          end
        end
      end
      emitted_calls << Crystal::NilLiteral.new
      Crystal::Expressions.new(emitted_calls)
    end

    # Declarative COV1 dynamic code overlay entrypoint generator:
    #   Citrine.export_overlay(MyRoomScene)
    #   Citrine.export_overlay(MyRoomScene, MySharedState)
    private def expand_export_overlay(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::Nop.new if call.args.empty?
      scene_type = call.args[0].to_s.strip
      state_type = call.args.size >= 2 ? call.args[1].to_s.strip : nil

      code = if st = state_type
               <<-CR
               module CitrineOverlayExportHost
                 @@scene : #{scene_type}? = nil

                 def self.init(state : #{st}) : Int32
                   sc = #{scene_type}.new(state)
                   sc.enter
                   @@scene = sc
                   1
                 end

                 def self.step : Int32
                   if sc = @@scene
                     sc.update(Citrine.get_delta_time)
                   end
                   1
                 end

                 def self.draw : Int32
                   if sc = @@scene
                     sc.draw
                   end
                   1
                 end

                 def self.shutdown : Int32
                   if sc = @@scene
                     sc.exit
                   end
                   @@scene = nil
                   1
                 end
               end

               def __ovl_init(state : #{st}) : Int32
                 CitrineOverlayExportHost.init(state)
               end

               def __ovl_step : Int32
                 CitrineOverlayExportHost.step
               end

               def __ovl_draw : Int32
                 CitrineOverlayExportHost.draw
               end

               def __ovl_shutdown : Int32
                 CitrineOverlayExportHost.shutdown
               end
               CR
             else
               <<-CR
               module CitrineOverlayExportHost
                 @@scene : #{scene_type}? = nil

                 def self.init(seed : UInt32) : Int32
                   _ = seed
                   sc = #{scene_type}.new
                   sc.enter
                   @@scene = sc
                   1
                 end

                 def self.step : Int32
                   if sc = @@scene
                     sc.update(Citrine.get_delta_time)
                   end
                   1
                 end

                 def self.draw : Int32
                   if sc = @@scene
                     sc.draw
                   end
                   1
                 end

                 def self.shutdown : Int32
                   if sc = @@scene
                     sc.exit
                   end
                   @@scene = nil
                   1
                 end
               end

               def __ovl_init(seed : UInt32) : Int32
                 CitrineOverlayExportHost.init(seed)
               end

               def __ovl_step : Int32
                 CitrineOverlayExportHost.step
               end

               def __ovl_draw : Int32
                 CitrineOverlayExportHost.draw
               end

               def __ovl_shutdown : Int32
                 CitrineOverlayExportHost.shutdown
               end
               CR
             end

      parse_macro_generated_code(code, "Citrine.export_overlay", call)
    end

    private def expand_bake_pack(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.size < 2
      pak_name = extract_macro_str(call.args[0])
      src_dir_rel = extract_macro_str(call.args[1])
      zone_name = "default"
      call.named_args.try(&.each do |na|
        zone_name = extract_macro_str(na.value) if na.name == "zone"
      end)

      full_dir = resolve_asset_path(src_dir_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_full = File.join(base_dir, pak_name)

      if Dir.exists?(full_dir)
        raw_items = [] of Tuple(String, Bytes, UInt16)
        abs_root = File.expand_path(full_dir).gsub('\\', '/').rstrip('/')
        Dir.glob("#{abs_root}/**/*").sort!.each do |f|
          next unless File.file?(f)
          rel = f.gsub('\\', '/')[(abs_root.size + 1)..-1]
          raw_items << {rel, File.read(f).to_slice, 0_u16}
        end
        zid = Citrine::ISO::DiscManifest.current.zone_id_for(zone_name)
        arch = Citrine::ISO::PakBuilder.build(raw_items, name: pak_name.upcase, zone_id: zid)
        File.write(out_full, arch.bytes)
        Citrine::ISO::DiscManifest.current.add_file(out_full, pak_name)
      end
      Crystal::StringLiteral.new(pak_name)
    end

    private def expand_bake_video(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      src_rel = extract_macro_str(call.args[0])
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      fps = 15
      width = 320
      height = 224
      loop_vid = false
      call.named_args.try(&.each do |na|
        case na.name
        when "fps"    then fps = na.value.to_s.to_i? || fps
        when "width"  then width = na.value.to_s.to_i? || width
        when "height" then height = na.value.to_s.to_i? || height
        when "loop"   then loop_vid = (na.value.to_s == "true")
        end
      end)

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(mp4|mkv|avi|mov|webm)$/i, ".cvf")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && !full_src.downcase.ends_with?(".cvf")
        is_stale = !File.exists?(out_full) || (File.info(full_src).modification_time > File.info(out_full).modification_time)
        if is_stale && Importers::FluoriteMedia.ffmpeg_installed?
          Importers::FluoriteMedia.convert_to_cvf(full_src, out_full, fps: fps, width: width, height: height, loop_video: loop_vid) rescue nil
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_video(
        File.exists?(out_full) ? out_full : full_src,
        out_target,
        fps: fps,
        width: width,
        height: height
      )
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_font(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      src_rel = extract_macro_str(call.args[0])
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      pt_size = 16
      call.named_args.try(&.each do |na|
        pt_size = na.value.to_s.to_i? || pt_size if na.name == "size"
      end)

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(ttf|otf|fnt)$/i, ".cbf")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && !full_src.downcase.ends_with?(".cbf")
        is_stale = !File.exists?(out_full) || (File.info(full_src).modification_time > File.info(out_full).modification_time)
        if is_stale
          begin
            ext = File.extname(full_src).downcase
            fnt = ext == ".fnt" ? Importers::FontImporter.import_fnt(File.read(full_src), File.basename(src_rel, ext)) : Importers::FontImporter.import_ttf(File.read(full_src).to_slice, pt_size, File.basename(src_rel, ext))
            File.write(out_full, fnt.to_cbf)
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_file(
        File.exists?(out_full) ? out_full : full_src,
        out_target
      )
      Crystal::StringLiteral.new(asset.target_name)
    end
  end
end
