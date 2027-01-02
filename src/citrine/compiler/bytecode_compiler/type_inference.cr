require "compiler/crystal/syntax"
require "./types"

module Citrine
  class BytecodeCompiler
    # Pre-pass over class constructors, call sites, and method bodies to infer
    # `@ivar` field types and method return types idiomatically from Crystal ASTs
    # without any variable-name substring guessing.
    private def infer_program_types(program : ParsedProgram)
      # 1. Infer @ivar types from assignments inside class definitions & methods
      @classes.each do |cls_name, cls_info|
        old_cls = @current_class
        @current_class = cls_info
        cls_info.methods.each do |m_name, m_def|
          old_vars = @var_types.dup
          m_def.args.each do |arg|
            clean_arg = arg.name.gsub(/^@/, "")
            if res = arg.restriction
              t_s = normalize_type_name(res.to_s)
              @var_types[clean_arg] = t_s
              if arg.name.starts_with?("@")
                cls_info.field_types[clean_arg] ||= t_s
              end
            elsif def_v = arg.default_value
              if inf = infer_expr_type(def_v)
                @var_types[clean_arg] = inf
                if arg.name.starts_with?("@")
                  cls_info.field_types[clean_arg] ||= inf
                end
              end
            end
          end
          scan_ivar_assignments(m_def.body, cls_info)
          @var_types = old_vars
        end
        @current_class = old_cls
      end

      # 1b. Infer untyped module @@class_var types (e.g. `@@world = nil` upgraded by `@@world = Foo.new`)
      @modules.each do |mod_name, mod_info|
        old_ns = @current_namespace
        @current_namespace = mod_name
        mod_info.methods.each do |_, m_def|
          old_vars = @var_types.dup
          m_def.args.each do |arg|
            if res = arg.restriction
              @var_types[arg.name.gsub(/^@/, "")] = normalize_type_name(res.to_s)
            end
          end
          scan_cvar_assignments(m_def.body, mod_name)
          @var_types = old_vars
        end
        @current_namespace = old_ns
      end

      # 2. Infer untyped constructor parameter / @ivar types from `ClassName.new(...)` call sites
      all_roots = program.top_level_nodes + @program_defs.values.map(&.body)
      all_roots.each do |root|
        scan_constructor_calls(root)
      end

      # 3. Propagate inferred @ivar types to synthesized getters and infer method return types
      2.times do
        @classes.each do |cls_name, cls_info|
          old_cls = @current_class
          @current_class = cls_info
          cls_info.field_types.each do |fname, ftype|
            if cls_info.methods.has_key?(fname)
              cls_info.method_return_types[fname] ||= ftype
            end
          end
          cls_info.methods.each do |m_name, m_def|
            next if m_name == "initialize" || cls_info.method_return_types.has_key?(m_name)
            old_vars = @var_types.dup
            m_def.args.each do |arg|
              clean_arg = arg.name.gsub(/^@/, "")
              if res = arg.restriction
                @var_types[clean_arg] = normalize_type_name(res.to_s)
              end
            end
            if ret_t = infer_expr_type(m_def.body)
              cls_info.method_return_types[m_name] = ret_t
            end
            @var_types = old_vars
          end
          @current_class = old_cls
        end
      end
    end

    private def scan_ivar_assignments(node : Crystal::ASTNode?, cls_info : ClassInfo)
      return unless node
      case node
      when Crystal::Expressions
        node.expressions.each { |e| scan_ivar_assignments(e, cls_info) }
      when Crystal::Assign
        if node.target.is_a?(Crystal::InstanceVar)
          clean = node.target.as(Crystal::InstanceVar).name.gsub(/^@/, "")
          if inf = infer_expr_type(node.value)
            cls_info.field_types[clean] ||= inf
          end
        elsif node.target.is_a?(Crystal::Var)
          if inf = infer_expr_type(node.value)
            @var_types[node.target.as(Crystal::Var).name] = inf
          end
        end
      when Crystal::If
        scan_ivar_assignments(node.then, cls_info)
        scan_ivar_assignments(node.else, cls_info)
      when Crystal::Unless
        scan_ivar_assignments(node.then, cls_info)
        scan_ivar_assignments(node.else, cls_info)
      when Crystal::While
        scan_ivar_assignments(node.body, cls_info)
      end
    end

    private def scan_cvar_assignments(node : Crystal::ASTNode?, scope_name : String)
      return unless node
      case node
      when Crystal::Expressions
        node.expressions.each { |e| scan_cvar_assignments(e, scope_name) }
      when Crystal::Assign
        if node.target.is_a?(Crystal::ClassVar)
          cv_s = node.target.as(Crystal::ClassVar).name
          if (inf = infer_expr_type(node.value)) && inf != "Nil"
            short = scope_name.split("::").last
            @class_var_types["#{short}::#{cv_s}"] ||= inf
            @class_var_types["#{scope_name}::#{cv_s}"] ||= inf
          end
        elsif node.target.is_a?(Crystal::Var)
          if inf = infer_expr_type(node.value)
            @var_types[node.target.as(Crystal::Var).name] = inf
          end
        end
      when Crystal::If
        scan_cvar_assignments(node.cond, scope_name)
        scan_cvar_assignments(node.then, scope_name)
        scan_cvar_assignments(node.else, scope_name)
      when Crystal::Unless
        scan_cvar_assignments(node.cond, scope_name)
        scan_cvar_assignments(node.then, scope_name)
        scan_cvar_assignments(node.else, scope_name)
      when Crystal::While
        scan_cvar_assignments(node.body, scope_name)
      end
    end

    private def scan_constructor_calls(node : Crystal::ASTNode?)
      return unless node
      case node
      when Crystal::Expressions
        node.expressions.each { |e| scan_constructor_calls(e) }
      when Crystal::Assign
        if node.target.is_a?(Crystal::Var)
          if inf = infer_expr_type(node.value)
            @var_types[node.target.as(Crystal::Var).name] ||= inf
          end
        end
        scan_constructor_calls(node.value)
      when Crystal::ArrayLiteral
        node.elements.each { |e| scan_constructor_calls(e) }
      when Crystal::If
        scan_constructor_calls(node.cond)
        scan_constructor_calls(node.then)
        scan_constructor_calls(node.else)
      when Crystal::Or, Crystal::And
        scan_constructor_calls(node.left)
        scan_constructor_calls(node.right)
      when Crystal::While
        scan_constructor_calls(node.cond)
        scan_constructor_calls(node.body)
      when Crystal::Call
        node.args.each { |a| scan_constructor_calls(a) }
        if blk = node.block
          scan_constructor_calls(blk.body)
        end
        if node.name == "new" && (recv = node.obj)
          cname = normalize_type_name(recv.to_s)
          if cls_info = (@classes[cname]? || @classes[cname.split("::").last]?)
            if init_def = cls_info.methods["initialize"]?
              init_def.args.each_with_index do |param, idx|
                arg_expr = node.args[idx]?
                next unless arg_expr
                if arg_t = infer_expr_type(arg_expr)
                  clean_p = param.name.gsub(/^@/, "")
                  if param.name.starts_with?("@") || cls_info.fields.has_key?(clean_p) || cls_info.fields.has_key?("@#{clean_p}")
                    cls_info.field_types[clean_p] ||= arg_t
                  end
                end
              end
            end
          end
        end
      end
    end

    private def qualify_scoped_alias_target(alias_key : String, raw_target : String, prog : ParsedProgram) : String
      return raw_target if raw_target.includes?("::") || !alias_key.includes?("::")
      ns = alias_key.split("::")[0...-1].join("::")
      scoped = "#{ns}::#{raw_target}"
      if @c_records.has_key?(scoped) || prog.c_raw_records.has_key?(scoped) ||
         prog.type_aliases.has_key?(scoped) || @classes.has_key?(scoped) ||
         prog.structs.has_key?(scoped) || @enums.has_key?(scoped) || prog.enums.has_key?(scoped)
        scoped
      else
        raw_target
      end
    end

    private def is_type_or_module_receiver_node?(obj : Crystal::ASTNode?) : Bool
      return false unless obj
      cur = obj
      while cur.is_a?(Crystal::Expressions) && cur.expressions.size == 1
        cur = cur.expressions.first
      end
      cur.is_a?(Crystal::Path) || cur.is_a?(Crystal::Generic) || cur.is_a?(Crystal::Metaclass) || cur.is_a?(Crystal::Self)
    end

    private def receiver_type_path_str(obj : Crystal::ASTNode?) : String
      return "" unless is_type_or_module_receiver_node?(obj)
      cur = obj.not_nil!
      while cur.is_a?(Crystal::Expressions) && cur.expressions.size == 1
        cur = cur.expressions.first
      end
      return "self" if cur.is_a?(Crystal::Self)
      normalize_type_name(cur.to_s)
    end

    private def normalize_type_name(raw : String, alias_depth : Int32 = 0) : String
      s = raw.strip
      s = s[2..-1] if s.starts_with?("::")

      # Pointer shorthand `T*`, `T**` (preserve exact C/Crystal element width inside Pointer!)
      if s.ends_with?("*") && !s.includes?("->") && !s.ends_with?("?*") &&
         s.matches?(/\A[A-Z][A-Za-z0-9_:\s*,()\[\]]*\*\z/)
        inner_raw = s[0...-1].strip
        inner_c = resolve_c_type_name_str(inner_raw, @current_namespace || "", @program)
        return "Pointer(#{inner_c})"
      end

      # Inline C array shorthand `T[N]` -> `StaticArray(T, N)` (strictly uppercase type syntax, never runtime `expr[idx]`)
      if (md_arr = s.match(/\A([A-Z][A-Za-z0-9_:\s*,()*]*)\[([A-Za-z0-9_:\s+\-*\/()]+)\]\z/)) &&
         !@program_constants.has_key?(md_arr[1].strip)
        inner_c = resolve_c_type_name_str(md_arr[1].strip, @current_namespace || "", @program)
        cnt = parse_c_const_int(md_arr[2].strip, @current_namespace || "", @program)
        return "StaticArray(#{inner_c}, #{cnt})"
      end

      if s.starts_with?("Pointer(") && s.ends_with?(")")
        inner_raw = s[8...-1].strip
        inner_c = resolve_c_type_name_str(inner_raw, @current_namespace || "", @program)
        return "Pointer(#{inner_c})"
      end

      if alias_depth < 4 && !@classes.has_key?(s) && !@modules.has_key?(s)
        if (prog_a = @program) && (aliased = prog_a.type_aliases[s]?)
          aliased_s = qualify_scoped_alias_target(s, aliased.to_s.strip.gsub(/^::/, ""), prog_a)
          if aliased_s != s && aliased_s != "Citrine::#{s}" && !aliased_s.includes?(s)
            return normalize_type_name(aliased_s, alias_depth + 1)
          end
        elsif s.ends_with?("?") && (prog_q = @program)
          base_q = s[0...-1].strip
          if !@classes.has_key?(base_q) && !@modules.has_key?(base_q) && (aliased_q = prog_q.type_aliases[base_q]?)
            aliased_qs = qualify_scoped_alias_target(base_q, aliased_q.to_s.strip.gsub(/^::/, ""), prog_q)
            if aliased_qs != base_q && aliased_qs != "Citrine::#{base_q}" && !aliased_qs.includes?(base_q)
              nt_q = normalize_type_name(aliased_qs, alias_depth + 1)
              return nt_q.ends_with?("?") ? nt_q : "#{nt_q}?"
            end
          end
        end
      end
      case s
      when "Bytes"
        "Slice(UInt8)"
      when "Citrine::Channel"
        "Channel"
      when "Citrine::Vector2"
        "Vector2"
      when "Citrine::Color"
        "Color"
      when "Citrine::Rect", "Citrine::Rectangle"
        "Rect"
      when "Rectangle"
        if (p = @program) && p.structs.has_key?("Rectangle") && !p.structs["Rectangle"]?.same?(p.structs["Rect"]?)
          "Rectangle"
        else
          "Rect"
        end
      when "Citrine::Vector3"
        "Vector3"
      when "Citrine::Camera3D"
        "Camera3D"
      when "Citrine::Texture"
        "Texture"
      when "Citrine::SpriteSheet"
        "SpriteSheet"
      when "Citrine::Font"
        "Font"
      when "Citrine::Sound"
        "Sound"
      when "Citrine::Music"
        "Music"
      when "Citrine::Video", "Citrine::VideoStream"
        "VideoStream"
      when "Video"
        if (p = @program) && p.structs.has_key?("Video") && !p.structs["Video"]?.same?(p.structs["VideoStream"]?)
          "Video"
        else
          "VideoStream"
        end
      when "Citrine::Random"
        "Random"
      when "File::Stream", "Citrine::File::Stream"
        "FileStream"
      when "Char"
        "Char"
      when "UInt32", "UInt64",
           "LibC::UInt", "LibC::ULong", "LibC::ULongLong",
           "LibC::SizeT", "LibC::UIntPtrT"
        "UInt32"
      when "Int", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16",
           "Int32 | UInt32", "UInt32 | Int32",
           "LibC::Char", "LibC::SChar", "LibC::UChar", "LibC::Short", "LibC::UShort",
           "LibC::Int", "LibC::Long", "LibC::LongLong",
           "LibC::SSizeT", "LibC::PtrDiffT", "LibC::IntPtrT"
        "Int32"
      when "Float", "Float32", "Float64", "Float32 | Float64", "Float64 | Float32",
           "LibC::Float", "LibC::Double"
        "Float32"
      when "Void", "LibC::Void"
        "Nil"
      else
        if s.starts_with?("Citrine::Channel(")
          s = s[9..-1]
        end
        if s.includes?("->")
          arrows = s.split("->").map(&.strip)
          if arrows.size == 2
            lhs_parts = arrows[0].empty? ? [] of String : arrows[0].gsub(/^\(|\)$/, "").split(",").map { |p| normalize_type_name(p) }
            rhs_t = normalize_type_name(arrows[1])
            return "Proc(#{(lhs_parts + [rhs_t]).join(", ")})"
          end
        end
        if paren = s.index('(')
          if s.ends_with?(")")
            g_base = s[0...paren].strip
            if generic_template_exists?(g_base)
              t_args = split_top_level_type_args(s[(paren + 1)...-1])
              return ensure_generic_instantiated(g_base, t_args)
            elsif generic_module_exists?(g_base)
              t_args = split_top_level_type_args(s[(paren + 1)...-1])
              return ensure_generic_module_instantiated(g_base, t_args)
            end
          elsif s.ends_with?(")?")
            g_base = s[0...paren].strip
            if generic_template_exists?(g_base)
              t_args = split_top_level_type_args(s[(paren + 1)...-2])
              return "#{ensure_generic_instantiated(g_base, t_args)}?"
            elsif generic_module_exists?(g_base)
              t_args = split_top_level_type_args(s[(paren + 1)...-2])
              return "#{ensure_generic_module_instantiated(g_base, t_args)}?"
            end
          end
        end
        s
      end
    end

    private def raw_container_elem_type(container_type : String?) : String?
      return nil unless container_type
      return "UInt8" if container_type == "Bytes"
      if md = container_type.match(/\A(?:Array|StaticArray|Pointer|Channel|Box|Slice)\((.+)\)\z/)
        inner = md[1].strip
        inner = inner[2..-1] if inner.starts_with?("::")
        inner
      else
        nil
      end
    end

    private def pointer_element_stride(ptr_type : String?) : Int32
      elem = raw_container_elem_type(ptr_type)
      if elem && elem.starts_with?("StaticArray(") && elem.ends_with?(")")
        targs = split_top_level_type_args(elem[12...-1])
        inner_t = targs[0]? || "UInt8"
        inner_cnt = (targs[1]?.try(&.to_i32?) || 1).clamp(1, 1_048_576)
        return pointer_element_stride("Pointer(#{inner_t})") * inner_cnt
      end
      case elem
      when "UInt8", "Int8", "Bool", "LibC::Char", "LibC::UChar", "LibC::SChar" then 1
      when "UInt16", "Int16", "LibC::Short", "LibC::UShort"                    then 2
      when "Int64", "UInt64", "Float64", "LibC::LongLong", "LibC::ULongLong", "LibC::Double"
        8
      else
        if rec = resolve_c_record(elem)
          rec.byte_size
        else
          4
        end
      end
    end

    private def pointer_get_op(ptr_type : String?) : NativeId
      case raw_container_elem_type(ptr_type)
      when "Int8", "LibC::SChar"                        then NativeId::PointerGetI8
      when "UInt8", "Bool", "LibC::Char", "LibC::UChar" then NativeId::PointerGetU8
      when "Int16", "LibC::Short"                       then NativeId::PointerGetI16
      when "UInt16", "LibC::UShort"                     then NativeId::PointerGetU16
      else                                                   NativeId::PointerGet
      end
    end

    private def is_nilable_int_type?(t : String?) : Bool
      return false unless t
      clean = t.strip
      clean == "Int32?" || clean == "Int32 | Nil" || clean == "Nil | Int32"
    end

    private def is_unsigned_int_type?(t : String?) : Bool
      return false unless t
      clean = strip_nilable_type(t)
      clean == "UInt32" || clean == "UInt64"
    end

    private def c_record_is_pointer_free?(rec : CAbiRecordLayout, depth : Int32 = 0) : Bool
      return false if depth > 6
      rec.fields.all? do |f|
        if f.prim_kind == CAbiPrimKind::Pointer || f.type_name.starts_with?("Pointer(") || f.type_name.ends_with?("*")
          false
        elsif f.is_inline_array
          !(f.array_elem_type.starts_with?("Pointer(") || f.array_elem_type.ends_with?("*")) &&
            (resolve_c_record(f.array_elem_type).try { |nr| c_record_is_pointer_free?(nr, depth + 1) } != false)
        elsif f.is_nested_record
          if nr = resolve_c_record(f.nested_record_name)
            c_record_is_pointer_free?(nr, depth + 1)
          else
            false
          end
        else
          true
        end
      end
    end

    private def c_record_malloc_op(rec : CAbiRecordLayout?) : NativeId
      (rec && c_record_is_pointer_free?(rec)) ? NativeId::PointerMallocAtomic : NativeId::PointerMallocBytes
    end

    private def pointer_is_atomic?(ptr_type : String?) : Bool
      elem = raw_container_elem_type(ptr_type)
      return false unless elem
      return true if ["UInt8", "Int8", "UInt16", "Int16", "Int32", "UInt32", "Int64", "UInt64", "Int", "Float32", "Float64", "Float", "Bool"].includes?(elem)
      if rec = resolve_c_record(elem)
        return c_record_is_pointer_free?(rec)
      end
      false
    end

    private def is_float_type?(t : String?) : Bool
      t == "Float32" || t == "Float64" || t == "Float"
    end

    private def is_ambiguous_number_type?(t : String?) : Bool
      return false unless t
      return true if t == "Number"
      if t.includes?("|")
        has_int = t.includes?("Int") || t.includes?("Number")
        has_flt = t.includes?("Float") || t.includes?("Number")
        return has_int && has_flt
      end
      false
    end

    private def merge_branch_types(t_type : String?, e_type : String?) : String?
      return e_type if t_type.nil?
      return t_type if e_type.nil?
      return t_type if t_type == e_type
      if t_type == "Nil"
        return e_type.ends_with?("?") || e_type.includes?("Nil") ? e_type : "#{e_type}?"
      end
      if e_type == "Nil"
        return t_type.ends_with?("?") || t_type.includes?("Nil") ? t_type : "#{t_type}?"
      end
      t_num = is_float_type?(t_type) || t_type == "Int32" || is_ambiguous_number_type?(t_type)
      e_num = is_float_type?(e_type) || e_type == "Int32" || is_ambiguous_number_type?(e_type)
      return "Number" if t_num && e_num
      t_type
    end

    private def is_string_type?(t : String?) : Bool
      t == "String"
    end

    private def strip_nilable_type(t : String?) : String?
      return nil unless t
      s = t.strip
      return nil if s == "Nil"
      s = s[0...-1] if s.ends_with?("?")
      if s.includes?("|")
        kept = s.split("|").map(&.strip).reject { |p| p == "Nil" }
        return nil if kept.empty?
        return kept.join(" | ")
      end
      s
    end

    private def is_bool_type?(t : String?) : Bool
      t == "Bool"
    end

    # In Crystal, only `false` (Bool) and `nil` (Nil) are falsy; all numbers (including 0 and 0.0),
    # strings, arrays, structs, and non-nilable objects are truthy.
    private def is_always_truthy_type?(t : String?) : Bool
      return false if t.nil? || t.empty?
      return false if t == "Bool" || t == "Nil" || t == "Object" || t == "Value"
      return false if t.includes?("?") || t.includes?("Nil") || t.includes?("|")
      t == "Int32" || t == "Float32" || t == "Char" || t == "String" || t.starts_with?("Array") || t.starts_with?("Hash") || t.starts_with?("Tuple") || t.starts_with?("NamedTuple") || t.starts_with?("Slice") || t.starts_with?("Range")
    end

    private def split_top_level_type_args(inner : String) : Array(String)
      parts = [] of String
      depth = 0
      start = 0
      inner.each_char_with_index do |ch, i|
        if ch == '('
          depth += 1
        elsif ch == ')'
          depth -= 1
        elsif ch == ',' && depth == 0
          parts << inner[start...i].strip
          start = i + 1
        end
      end
      parts << inner[start..-1].strip if start <= inner.size
      parts
    end

    private def unwrap_element_type(container_type : String?) : String?
      return nil unless container_type
      return "Int32" if container_type == "Bytes"
      if md = container_type.match(/\A(?:Array|StaticArray|Pointer|Channel|Box|Slice|Range)\((.+)\)\z/)
        parts = split_top_level_type_args(md[1])
        return normalize_type_name(parts.first) unless parts.empty?
      elsif md = container_type.match(/\AHash\((.+)\)\z/)
        parts = split_top_level_type_args(md[1])
        return normalize_type_name(parts[1]) if parts.size >= 2
      end
      nil
    end

    private def tuple_or_array_elem_type(container_type : String?, index : Int32) : String?
      return nil unless container_type
      if md = container_type.match(/\ATuple\((.+)\)\z/)
        parts = split_top_level_type_args(md[1])
        return parts[index]?.try { |p| normalize_type_name(p) }
      end
      unwrap_element_type(container_type)
    end

    private def named_tuple_field_type(nt_type : String?, key : String) : String?
      return nil unless nt_type
      if md = nt_type.match(/\ANamedTuple\((.+)\)\z/)
        split_top_level_type_args(md[1]).each do |entry|
          if colon = entry.index(':')
            k = entry[0...colon].strip
            v = entry[(colon + 1)..-1].strip
            return normalize_type_name(v) if k == key
          end
        end
      end
      nil
    end

    private def hash_key_val_types(hash_type : String?) : Tuple(String, String)?
      return nil unless hash_type
      if md = hash_type.match(/\AHash\((.+)\)\z/)
        parts = split_top_level_type_args(md[1])
        if parts.size >= 2
          return {normalize_type_name(parts[0]), normalize_type_name(parts[1])}
        end
      end
      nil
    end

    private def resolve_class_info(name : String?) : ClassInfo?
      return nil unless name
      clean = strip_nilable_type(name).split("(").first.strip
      clean = clean[2..-1] if clean.starts_with?("::")
      return nil if clean.empty?
      if direct = @classes[clean]?
        return direct
      end
      short = clean.split("::").last
      if by_short = @classes[short]?
        return by_short
      end
      suffix = "::#{short}"
      @classes.each do |k, v|
        return v if k.ends_with?(suffix)
      end
      nil
    end

    private def user_type_name_defines_method?(rt : String?, method_name : String) : Bool
      return false unless rt
      clean = rt.split("(").first.strip
      clean = clean[2..-1] if clean.starts_with?("::")
      if @enums.has_key?(clean) || @enums.has_key?(clean.split("::").last)
        short_e = clean.split("::").last
        return @program_defs.keys.any? do |k|
          k == "#{clean}##{method_name}" || k.starts_with?("#{clean}##{method_name}$") ||
            k == "#{short_e}##{method_name}" || k.starts_with?("#{short_e}##{method_name}$")
        end
      end
      curr : String? = clean
      seen = Set(String).new
      while curr && !seen.includes?(curr)
        seen << curr
        if cls = resolve_class_info(curr)
          return true if cls.methods.has_key?(method_name) ||
                         cls.field_types.has_key?(method_name) ||
                         cls.method_return_types.has_key?(method_name) ||
                         @program_defs.has_key?("#{cls.name}##{method_name}")
          curr = cls.superclass_name
        else
          break
        end
      end
      false
    end

    private def user_type_defines_method?(recv_node : Crystal::ASTNode?, method_name : String, depth : Int32 = 0) : Bool
      rt = if recv_node
             infer_expr_type(recv_node, depth + 1)
           elsif cls = @current_class
             cls.name
           else
             nil
           end
      user_type_name_defines_method?(rt, method_name)
    end

    private def infer_expr_type(node : Crystal::ASTNode?, depth : Int32 = 0) : String?
      return nil if node.nil? || depth > 28

      case node
      when Crystal::NilLiteral, Crystal::Nop
        "Nil"
      when Crystal::BoolLiteral, Crystal::Not, Crystal::IsA, Crystal::RespondsTo
        "Bool"
      when Crystal::StringLiteral, Crystal::StringInterpolation, Crystal::SymbolLiteral
        "String"
      when Crystal::CharLiteral
        "Char"
      when Crystal::RegexLiteral
        "Regex"
      when Crystal::NumberLiteral
        if node.kind.f32? || node.kind.f64? || node.value.includes?(".")
          "Float32"
        elsif node.kind.u32? || node.kind.u64?
          "UInt32"
        else
          "Int32"
        end
      when Crystal::Var
        if node.name == "self" && (cls = @current_class)
          cls.name
        else
          @var_types[node.name]?.try { |t| normalize_type_name(t) }
        end
      when Crystal::Global
        @var_types[node.name]?.try { |t| normalize_type_name(t) }
      when Crystal::Self
        @current_class.try(&.name) || @current_namespace
      when Crystal::InstanceVar
        clean = node.name.gsub(/^@/, "")
        if cls = @current_class
          if ft = cls.field_types[clean]?
            return normalize_type_name(ft)
          end
        end
        @var_types[node.name]?.try { |t| normalize_type_name(t) }
      when Crystal::ClassVar
        raw_scope = @current_class.try(&.name) || @current_namespace || ""
        scope = raw_scope.split("::").last
        if cvt = (@class_var_types["#{scope}::#{node.name}"]? || @class_var_types["#{raw_scope}::#{node.name}"]?)
          return normalize_type_name(cvt)
        end
        @var_types[node.name]?.try { |t| normalize_type_name(t) }
      when Crystal::Path
        full = node.names.join("::")
        return full if @modules.has_key?(full)
        return "Citrine::#{full}" if @modules.has_key?("Citrine::#{full}")
        if vt = @var_types[full]? || @var_types[node.names.last]?
          return normalize_type_name(vt)
        end
        if cnode = @program_constants[full]? || @program_constants[node.names.last]?
          return infer_expr_type(cnode, depth + 1)
        end
        if full == "PI" || full == "Math::PI" || full == "TAU" || full == "Math::TAU" || full == "E" || full == "Math::E" || full.starts_with?("Float32::") || full.starts_with?("Float64::")
          return "Float32"
        end
        if full.starts_with?("Color::") || full.starts_with?("Citrine::Color::")
          return "Color"
        end
        if full.starts_with?("Button::") || full.starts_with?("Citrine::Button::") ||
           full.starts_with?("Port::") || full.starts_with?("Citrine::Port::") ||
           full.starts_with?("TextAlign::") || full.starts_with?("Citrine::TextAlign::")
          return "Int32"
        end
        if node.names.size >= 2
          ename = node.names[0...-1].join("::")
          return ename if @enums.has_key?(ename)
          norm_ename = normalize_type_name(ename)
          return norm_ename if @enums.has_key?(norm_ename)
          short_ename = ename.split("::").last
          return short_ename if @enums.has_key?(short_ename)
        end
        nil
      when Crystal::ArrayLiteral
        if nm = node.name
          nm_s = nm.to_s.gsub(/^::/, "")
          if nm_s != "Array" && nm_s != "StaticArray"
            if nm.is_a?(Crystal::Generic)
              return normalize_type_name(nm.to_s)
            elsif generic_template_exists?(nm_s)
              elem_t = node.of ? normalize_type_name(node.of.to_s) : (infer_expr_type(node.elements.first?, depth + 1) || "Int32")
              return ensure_generic_instantiated(nm_s, [elem_t])
            else
              return normalize_type_name(nm_s)
            end
          end
        end
        if of_type = node.of
          "Array(#{normalize_type_name(of_type.to_s)})"
        elsif first = node.elements.first?
          if elem_t = infer_expr_type(first, depth + 1)
            "Array(#{elem_t})"
          else
            "Array"
          end
        else
          "Array"
        end
      when Crystal::MagicConstant
        if node.name.magic_line? || node.name.magic_end_line?
          "Int32"
        else
          "String"
        end
      when Crystal::SizeOf, Crystal::InstanceSizeOf, Crystal::AlignOf, Crystal::InstanceAlignOf, Crystal::OffsetOf
        "Int32"
      when Crystal::TypeOf
        infer_typeof_string(node)
      when Crystal::Select
        node.whens.each do |w|
          if wt = infer_expr_type(w.body, depth + 1)
            return wt if wt != "Nil"
          end
        end
        infer_expr_type(node.else, depth + 1)
      when Crystal::TupleLiteral
        types = node.elements.map { |el| infer_expr_type(el, depth + 1) || "Object" }
        "Tuple(#{types.join(", ")})"
      when Crystal::NamedTupleLiteral
        entries = node.entries.map { |en| "#{en.key}: #{infer_expr_type(en.value, depth + 1) || "Object"}" }
        "NamedTuple(#{entries.join(", ")})"
      when Crystal::HashLiteral
        if of_entry = node.of
          "Hash(#{normalize_type_name(of_entry.key.to_s)}, #{normalize_type_name(of_entry.value.to_s)})"
        elsif first = node.entries.first?
          kt = infer_expr_type(first.key, depth + 1) || "Object"
          vt = infer_expr_type(first.value, depth + 1) || "Object"
          "Hash(#{kt}, #{vt})"
        else
          "Hash"
        end
      when Crystal::RangeLiteral
        "Range(#{infer_expr_type(node.from, depth + 1) || "Int32"})"
      when Crystal::ProcLiteral
        pdef = node.def
        arg_ts = pdef.args.map { |a| a.restriction ? normalize_type_name(a.restriction.to_s) : "Object" }
        ret_t = pdef.return_type ? normalize_type_name(pdef.return_type.to_s) : (infer_expr_type(pdef.body, depth + 1) || "Object")
        "Proc(#{(arg_ts + [ret_t]).join(", ")})"
      when Crystal::ProcPointer
        if recv = node.obj
          recv_s = recv.to_s.strip.gsub(/^::/, "")
          if imp = (@c_import_map["#{recv_s}.#{node.name}"]? || (@current_namespace ? @c_import_map["#{@current_namespace}::#{recv_s}.#{node.name}"]? : nil))
            p_norm = imp.param_types.map { |pt| normalize_type_name(pt) }
            r_norm = normalize_type_name(imp.return_type)
            return "Proc(#{(p_norm + [r_norm]).join(", ")})"
          end
        end
        "Proc"
      when Crystal::UninitializedVar
        resolved_c = resolve_c_type_string(node.declared_type, @current_namespace || "", @program)
        if rec = resolve_c_record(resolved_c)
          rec.full_name
        elsif resolved_c.starts_with?("StaticArray(") && resolved_c.ends_with?(")")
          targs = split_top_level_type_args(resolved_c[12...-1])
          "Pointer(#{targs[0]? || "UInt8"})"
        else
          normalize_type_name(node.declared_type.to_s)
        end
      when Crystal::PointerOf
        exp = node.exp
        if exp.is_a?(Crystal::ReadInstanceVar)
          fname = exp.name.gsub(/^@/, "")
          obj_t = infer_expr_type(exp.obj, depth + 1)
          c_rec = resolve_c_record(obj_t)
          if c_rec.nil? && obj_t && obj_t.starts_with?("Pointer(")
            c_rec = resolve_c_record(raw_container_elem_type(obj_t))
          end
          if c_rec && (fld = c_rec.field_map[fname]?)
            return fld.is_inline_array ? "Pointer(#{fld.array_elem_type})" : "Pointer(#{fld.type_name})"
          end
        end
        "Pointer(#{infer_expr_type(exp, depth + 1) || "Int32"})"
      when Crystal::ExceptionHandler
        infer_expr_type(node.else || node.body, depth + 1)
      when Crystal::Expressions
        infer_expr_type(node.expressions.last?, node.expressions.size == 1 ? depth : depth + 1)
      when Crystal::Assign
        infer_expr_type(node.value, depth + 1)
      when Crystal::Cast
        normalize_type_name(node.to.to_s)
      when Crystal::NilableCast
        nt = normalize_type_name(node.to.to_s)
        nt.ends_with?("?") || nt.includes?("Nil") ? nt : "#{nt}?"
      when Crystal::If
        t_type = infer_expr_type(node.then, depth + 1)
        e_type = infer_expr_type(node.else, depth + 1)
        merge_branch_types(t_type, e_type)
      when Crystal::Unless
        t_type = infer_expr_type(node.then, depth + 1)
        e_type = infer_expr_type(node.else, depth + 1)
        merge_branch_types(t_type, e_type)
      when Crystal::Or
        l_type = strip_nilable_type(infer_expr_type(node.left, depth + 1))
        r_type = infer_expr_type(node.right, depth + 1)
        if l_type.nil?
          r_type
        elsif r_type.nil?
          l_type
        else
          merge_branch_types(l_type, r_type)
        end
      when Crystal::And
        l_type = infer_expr_type(node.left, depth + 1)
        r_type = infer_expr_type(node.right, depth + 1)
        if l_type && is_always_truthy_type?(l_type)
          r_type
        elsif l_type == "Bool" && r_type == "Bool"
          "Bool"
        else
          merge_branch_types(r_type, "Nil")
        end
      when Crystal::Case
        node.whens.each do |w|
          if wt = infer_expr_type(w.body, depth + 1)
            return wt if wt != "Nil"
          end
        end
        infer_expr_type(node.else, depth + 1)
      when Crystal::Call
        infer_call_type(node, depth + 1)
      else
        nil
      end
    end

    private def infer_call_type(node : Crystal::Call, depth : Int32) : String?
      if node.obj.nil? && node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil?
        if lvt = @var_types[node.name]?
          return lvt
        end
      end

      if node.obj.nil? && !@with_scopes.empty? &&
         !(node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil? && @var_types.has_key?(node.name)) &&
         !["super", "previous_def", "asm", "raise", "typeof", "sizeof", "instance_sizeof", "offsetof", "pointerof"].includes?(node.name)
        (@with_scopes.size - 1).downto(0) do |ws_i|
          ws = @with_scopes[ws_i]
          if (mpath = ws.mod_path) && module_responds_to_with_call?(mpath.names.join("::"), node.name)
            return infer_call_type(Crystal::Call.new(mpath.clone, node.name, node.args, node.block, node.block_arg, node.named_args), depth + 1)
          elsif (ws.reg || ws.cls || ws.type_name) && with_scope_responds_to?(ws, node.name)
            next if (node.name == "puts" || node.name == "print") && !with_scope_responds_to?(ws, node.name)
            tmp_w = "__with_inf_#{ws_i}"
            prev_t = @var_types[tmp_w]?
            @var_types[tmp_w] = ws.cls.try(&.name) || ws.type_name || "Object"
            res_wt = infer_call_type(Crystal::Call.new(Crystal::Var.new(tmp_w), node.name, node.args, node.block, node.block_arg, node.named_args), depth + 1)
            if pt = prev_t
              @var_types[tmp_w] = pt
            else
              @var_types.delete(tmp_w)
            end
            return res_wt
          end
        end
      end

      obj_s = receiver_type_path_str(node.obj)
      raw_obj_s = if is_type_or_module_receiver_node?(node.obj)
                    cur_o = node.obj.not_nil!
                    while cur_o.is_a?(Crystal::Expressions) && cur_o.expressions.size == 1
                      cur_o = cur_o.expressions.first
                    end
                    cur_o.to_s.strip.gsub(/^::/, "")
                  else
                    ""
                  end

      # C-ABI `lib` fun imports, external C globals, C struct/union constructors & field access, Proc#pointer, FixedPoint intrinsics
      if (raw_obj_s == "FixedPoint" || raw_obj_s == "Citrine::FixedPoint") && (node.name == "mul16" || node.name == "div16")
        return "Int32"
      elsif (raw_obj_s == "Audio" || raw_obj_s == "Citrine::Audio" || raw_obj_s == "Citrine") && node.name == "encode_adpcm_blocks"
        return "Int32"
      end

      if !raw_obj_s.empty?
        if c_imp = @c_import_map["#{raw_obj_s}.#{node.name}"]?
          node.args.each_with_index do |a_node, a_idx|
            if a_node.is_a?(Crystal::Out) && a_node.exp.is_a?(Crystal::Var)
              pt = c_imp.param_types[a_idx]? || "Pointer(Int32)"
              elem_t = (pt.starts_with?("Pointer(") ? raw_container_elem_type(pt) : nil) || "Int32"
              rec = resolve_c_record(elem_t, c_imp.lib_name)
              @var_types[a_node.exp.as(Crystal::Var).name] = rec ? rec.full_name : normalize_type_name(elem_t)
            end
          end
          return normalize_type_name(c_imp.return_type)
        end
        raw_ev_name = node.name.ends_with?("=") ? node.name[0...-1] : node.name
        if ext_idx = @c_extern_var_map["#{raw_obj_s}.#{raw_ev_name}"]?
          _, _, _, ev_kind = @c_extern_vars[ext_idx]
          return ev_kind == CAbiPrimKind::Float32 || ev_kind == CAbiPrimKind::Float64 ? "Float32" : (ev_kind == CAbiPrimKind::Bool ? "Bool" : "Int32")
        end
        if node.name == "new"
          if c_rec = resolve_c_record(raw_obj_s)
            return c_rec.full_name
          end
        end
      end

      cached_obj_t : String? = node.obj ? infer_expr_type(node.obj, depth) : nil
      eff_recv_t : String? = node.obj ? cached_obj_t : @current_class.try(&.name)

      if node.obj
        if (node.name == "pointer" || node.name == "closure_data") && node.args.empty?
          return "Pointer(Void)"
        elsif node.name == "null?" && node.args.empty? && !user_type_name_defines_method?(cached_obj_t, "null?")
          return "Bool"
        end

        c_recv_t = cached_obj_t
        c_rec = resolve_c_record(c_recv_t)
        if node.name == "to_unsafe" && node.args.empty? && c_rec
          return "Pointer(#{c_rec.full_name})"
        end
        if c_rec
          fname = node.name.ends_with?("=") ? node.name[0...-1] : node.name
          if fld = c_rec.field_map[fname]?
            if fld.is_inline_array
              qual_elem = resolve_c_type_name_str(fld.array_elem_type, c_rec.lib_name, @program)
              return "Pointer(#{qual_elem})"
            elsif fld.is_nested_record
              return fld.nested_record_name
            else
              return normalize_type_name(fld.type_name)
            end
          end
        end
      end

      # PS2 Hardware Peripherals, File/Dir I/O, VFS, and SMAP Sockets
      if obj_s == "File" || obj_s == "Citrine::File"
        case node.name
        when "read"                                                then return "String"
        when "read?"                                               then return "String?"
        when "read_bytes"                                          then return "Slice(UInt8)"
        when "read_lines"                                          then return "Array(String)"
        when "write", "size", "read_at"                            then return "Int32"
        when "exists?", "file?", "directory?", "delete", "delete?" then return "Bool"
        when "open"
          if blk = node.block
            return infer_expr_type(blk.body, depth + 1)
          end
          return "FileStream"
        end
      elsif obj_s == "VFS" || obj_s == "Citrine::VFS"
        case node.name
        when "resolve_lba", "last_optical_lba", "last_optical_lba=", "set_last_optical_lba",
             "set_active_zone", "active_zone=", "active_zone", "last_resolved_size", "read_sectors"
          return "Int32"
        when "install_to_hdd", "hdd_cache_enabled?", "hdd_cache_enabled=", "clear_hdd_cache!", "host_override="
          return "Bool"
        end
      elsif (obj_s == "Float32" || obj_s == "Float") && node.name == "from_bits"
        return "Float32"
      elsif node.name == "unsafe_as" && node.args.size == 1
        return normalize_type_name(node.args[0].to_s)
      elsif (obj_s == "VideoStream" || obj_s == "Citrine::VideoStream") && (node.name == "open" || node.name == "load")
        return @classes.has_key?("Citrine::VideoStream") ? "Citrine::VideoStream" : "VideoStream"
      elsif (obj_s == "Font" || obj_s == "Citrine::Font") && (node.name == "load" || node.name == "default" || node.name == "new")
        return @classes.has_key?("Citrine::Font") ? "Citrine::Font" : "Font"
      elsif obj_s == "Texture" || obj_s == "Citrine::Texture"
        case node.name
        when "load", "create_rgba32", "create_psmt8"              then return "Texture"
        when "vram_free_blocks", "tbp0", "cbp", "width", "height" then return "Int32"
        when "valid?", "update_raw"                               then return "Bool"
        end
      elsif (obj_s.empty? || obj_s == "Citrine") && ["rtc_seed", "cpu_cycles", "cdvd_seek_entropy"].includes?(node.name)
        return "UInt32"
      elsif (obj_s == "Citrine" || (obj_s.empty? && !@program_defs.has_key?("rand"))) && node.name == "rand" && node.args.size <= 2
        return "Int32"
      elsif (obj_s.empty? || obj_s == "Citrine") && ["draw_tex_batch_3d", "overlay_load", "overlay_unload", "overlay_call", "overlay_step", "overlay_draw", "overlay_active_id", "overlay_code_bytes", "overlay_rodata_bytes", "overlay_shared_state", "system_metric", "register_overlay", "fs_size", "fs_read_chunk", "read_file_sectors", "spu_stereo_ring", "video_decode_cvf2", "set_video_mode", "get_video_mode", "video_mode", "get_fps"].includes?(node.name)
        return "Int32"
      elsif (obj_s.empty? || obj_s == "Citrine") && node.name == "sound_duration"
        return "Float32"
      elsif (obj_s.empty? || obj_s == "Citrine") && node.name == "overlay_loaded?"
        return "Bool"
      elsif (obj_s == "Model" || obj_s == "Citrine::Model") && node.name == "load"
        return @classes.has_key?("Citrine::Model") ? "Citrine::Model" : "Model"
      elsif (obj_s.empty? || obj_s == "Citrine") && node.name == "load_model"
        return @classes.has_key?("Citrine::Model") ? "Citrine::Model" : "Model"
      elsif node.name == "bounds" && node.args.empty? && (@classes.has_key?("BoundingBox") || @classes.has_key?("Citrine::BoundingBox"))
        return @classes.has_key?("Citrine::BoundingBox") ? "Citrine::BoundingBox" : "BoundingBox"
      elsif (node.name == "scale_uvs!" || node.name == "translate!") && node.obj
        return cached_obj_t
      elsif (obj_s == "Sound" || obj_s == "Citrine::Sound" || obj_s == "Audio::Sound" || obj_s == "Citrine::Audio::Sound") && node.name == "load"
        return @classes.has_key?("Citrine::Audio::Sound") ? "Citrine::Audio::Sound" : "Sound"
      elsif obj_s == "Assets" || obj_s == "Citrine::Assets"
        case node.name
        when "texture"    then return "Texture"
        when "model"      then return @classes.has_key?("Citrine::Model") ? "Citrine::Model" : "Model"
        when "font"       then return @classes.has_key?("Citrine::Font") ? "Citrine::Font" : "Font"
        when "sound"      then return @classes.has_key?("Citrine::Audio::Sound") ? "Citrine::Audio::Sound" : "Sound"
        when "enter_zone" then return "Int32"
        end
      elsif obj_s == "Dir" || obj_s == "Citrine::Dir"
        case node.name
        when "exists?", "mkdir", "mkdir_p" then return "Bool"
        when "children", "entries"         then return "Array(String)"
        end
      elsif obj_s == "MemoryCard" || obj_s == "Citrine::MemoryCard"
        case node.name
        when "present?", "formatted?", "format", "write_icon_sys", "save", "exists?", "delete" then return "Bool"
        when "free_space", "free_bytes", "card_type"                                           then return "Int32"
        when "save_path"                                                                       then return "String"
        when "load"                                                                            then return "String?"
        when "load_bytes"                                                                      then return "Slice(UInt8)?"
        when "list"                                                                            then return "Array(String)"
        end
      elsif obj_s == "HDD" || obj_s == "Citrine::HDD"
        case node.name
        when "present?", "format_fat32", "format"                                             then return "Bool"
        when "total_sectors", "capacity_mb", "free_space_kb", "read_sectors", "write_sectors" then return "Int32"
        end
      elsif obj_s == "USB" || obj_s == "Citrine::USB"
        case node.name
        when "present?", "keyboard_connected?", "mouse_connected?", "mass_storage_connected?", "eyetoy_connected?", "format_fat32", "format"
          return "Bool"
        when "ohci_revision", "mass_total_sectors", "mass_capacity_mb", "free_space_kb", "read_sectors", "write_sectors", "poll"
          return "Int32"
        end
      elsif obj_s == "EyeToy" || obj_s == "Citrine::EyeToy"
        case node.name
        when "present?", "connected?", "led?", "led=", "set_led", "mirror?", "mirror=", "set_resolution", "set_format", "start", "stop"
          return "Bool"
        when "model_name", "format_name"
          return "String"
        when "capture_frame", "capture_jpeg", "capture_raw_packet", "capture_audio_pcm"
          is_slice_ret = node.args.empty? || (node.args.size == 1 && infer_expr_type(node.args[0], depth + 1) == "Int32")
          return is_slice_ret ? "Slice(UInt8)" : "Int32"
        when "vendor_id", "product_id", "sensor_id", "width", "height", "read_reg", "write_reg", "read_sensor_reg", "write_sensor_reg", "gain", "gain=", "brightness", "brightness=", "contrast", "contrast=", "saturation", "saturation=", "frame_seq"
          return "Int32"
        end
      elsif obj_s == "Keyboard" || obj_s == "Input::Keyboard" || obj_s == "Citrine::Input::Keyboard"
        case node.name
        when "connected?", "key_down?", "key_pressed?", "key_released?" then return "Bool"
        when "poll", "modifiers"                                        then return "Int32"
        end
      elsif obj_s == "Mouse" || obj_s == "Input::Mouse" || obj_s == "Citrine::Input::Mouse"
        case node.name
        when "connected?", "button_down?"                               then return "Bool"
        when "poll", "x", "y", "delta_x", "delta_y", "buttons", "wheel" then return "Int32"
        end
      elsif obj_s == "FireWire" || obj_s == "Citrine::FireWire" || obj_s == "ILink" || obj_s == "Citrine::ILink"
        case node.name
        when "present?"           then return "Bool"
        when "controller_version" then return "Int32"
        end
      elsif obj_s == "Net" || obj_s == "Citrine::Net"
        case node.name
        when "present?", "dhcp!", "configure"                      then return "Bool"
        when "mac_address", "ip_address", "gateway", "subnet_mask" then return "String"
        end
      elsif (obj_s == "UDPSocket" || obj_s == "UdpSocket" || obj_s == "Net::UdpSocket" || obj_s == "Citrine::Net::UdpSocket") && node.name == "new"
        return "UDPSocket"
      elsif (obj_s == "TCPSocket" || obj_s == "TcpSocket" || obj_s == "Net::TcpSocket" || obj_s == "Citrine::Net::TcpSocket") && node.name == "new"
        return "TCPSocket"
      elsif (obj_s == "Random" || obj_s == "Citrine::Random") && node.name == "rand"
        return node.args.size == 1 && !is_float_type?(infer_expr_type(node.args[0], depth)) ? "Int32" : "Float32"
      elsif (obj_s == "StaticArray" || obj_s.starts_with?("StaticArray(") || obj_s == "::StaticArray") && node.name == "[]"
        elem_t = node.args.size > 0 ? (infer_expr_type(node.args[0], depth + 1) || "Int32") : "Int32"
        return "Array(#{elem_t})"
      end

      if node.obj
        sock_t = cached_obj_t
        if sock_t == "Random" || sock_t == "Citrine::Random"
          if node.name == "rand"
            return node.args.size == 1 && !is_float_type?(infer_expr_type(node.args[0], depth + 1)) ? "Int32" : "Float32"
          end
        end
        if sock_t == "UDPSocket" || sock_t == "UdpSocket" || sock_t == "Net::UdpSocket" || sock_t == "Citrine::Net::UdpSocket"
          case node.name
          when "receive"                          then return "String"
          when "send_to", "send", "bind", "close" then return "Int32"
          end
        elsif sock_t == "TCPSocket" || sock_t == "TcpSocket" || sock_t == "Net::TcpSocket" || sock_t == "Citrine::Net::TcpSocket"
          case node.name
          when "receive", "gets"       then return "String"
          when "connect", "connected?" then return "Bool"
          when "send", "<<", "close"   then return "Int32"
          end
        end
      end

      case node.name
      when "build"
        if obj_s == "String" || obj_s == "::String"
          return "String"
        end
      when "not_nil!"
        if node.obj && !user_type_name_defines_method?(eff_recv_t, node.name)
          return strip_nilable_type(cached_obj_t)
        end
      when "itself", "tap"
        if node.obj && !user_type_name_defines_method?(eff_recv_t, node.name)
          return cached_obj_t
        end
      when "dup", "clone"
        if node.obj && !user_type_name_defines_method?(eff_recv_t, node.name)
          return cached_obj_t
        end
      when "to_s", "strip", "downcase", "upcase", "chomp", "replace", "gsub", "sub", "join", "sprintf", "read_string"
        return "String"
      when "inspect"
        if cached_obj_t.try(&.starts_with?("Array")) == true
          return "String"
        end
      when "chr"
        return "Char"
      when "split"
        return "Array(String)"
      when "read_f32"
        return "Float32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "read_u8", "read_byte", "read_u16", "read_i16", "read_i32", "read_u32", "read_u16_be", "read_i32_be", "read_slice", "tell", "seek"
        return "Int32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "eof?", "closed?"
        return "Bool" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "keys"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          if kv = hash_key_val_types(cached_obj_t)
            return "Array(#{kv[0]})"
          end
          return "Array(String)"
        end
      when "values"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          if kv = hash_key_val_types(cached_obj_t)
            return "Array(#{kv[1]})"
          end
          return "Array"
        end
      when "to_a", "compact", "reverse!"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          rt = cached_obj_t
          if rt && rt.starts_with?("Range")
            return "Array(#{unwrap_element_type(rt) || "Int32"})"
          end
          return rt || "Array"
        end
      when "sort!"
        return cached_obj_t || "Array" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "round", "floor", "ceil", "trunc"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          rt = cached_obj_t
          return is_float_type?(rt) ? "Float32" : "Int32"
        end
      when "to_f", "to_f32", "to_f64", "get_delta_time", "get_analog", "analog_x", "analog_y", "left_stick_x", "left_stick_y", "right_stick_x", "right_stick_y"
        return "Float32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "player", "pad"
        return "Controller" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "index", "=~"
        return "Int32?" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "length"
        return "Float32" if cached_obj_t == "Vector2"
        return "Int32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "to_slice"
        return "Slice(UInt8)" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "memcmp"
        return "Int32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "to_u32", "to_u32!", "to_u64", "to_u64!", "address"
        return "UInt32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "tdiv", "remainder"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          return is_unsigned_int_type?(cached_obj_t) ? "UInt32" : "Int32"
        end
      when "to_i", "to_i!", "to_i8", "to_i8!", "to_i16", "to_i16!", "to_i32", "to_i32!", "to_i64", "to_i64!", "to_u8", "to_u8!", "to_u16", "to_u16!", "ord", "byte_at", "bytesize", "size", "count", "capacity", "arity", "pos", "heap_size", "free_bytes", "unmapped_bytes", "total_bytes", "<=>", "sign",
           "texture_width", "texture_height", "vram_free_blocks", "vram_free_kb"
        return "Int32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "arena", "make_vm_context", "vm_context"
        if (obj_s.empty? || obj_s == "Citrine") && (blk = node.block)
          return infer_expr_type(blk.body, depth + 1)
        end
      when "call"
        rt = cached_obj_t
        if rt && (md = rt.match(/\AProc\((.+)\)\z/))
          parts = split_top_level_type_args(md[1])
          return normalize_type_name(parts.last) unless parts.empty?
        end
        return nil
      when "from_value", "from_value?"
        return obj_s if @enums.has_key?(obj_s)
        return nil
      when "stats"
        return "GC::Stats" if obj_s == "GC" || obj_s.ends_with?("::GC")
        return "Int32" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "==", "!=", "<", "<=", ">", ">=", "==="
        return "Bool" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "!", "nil?", "empty?", "includes?", "has_key?", "any?", "all?", "none?", "excludes_end?", "even?", "odd?", "zero?", "positive?", "negative?", "ascii_number?", "ascii_letter?", "ascii_whitespace?", "starts_with?", "ends_with?", "matches?", "button_down?", "button_pressed?", "button_released?", "is_pressed?", "is_down?", "is_released?", "window_open?", "window_should_close?", "texture_valid?", "overlay_loaded?"
        return "Bool" unless user_type_name_defines_method?(eff_recv_t, node.name)
      when "sin", "cos", "tan", "sqrt", "atan2", "hypot",
           "get_frame_time", "delta_time", "sound_duration"
        return "Float32"
      when "get_fps", "get_screen_width", "screen_width", "get_screen_height", "screen_height", "get_video_mode", "video_mode"
        return "Int32"
      when "load_music_stream"
        return "Music"
      when "hex", "from_hex"
        if obj_s == "Color" || obj_s == "Citrine::Color"
          return "Color"
        end
      when "fade", "with_alpha", "alpha"
        if obj_s == "Color" || obj_s == "Citrine::Color"
          return "Color"
        end
        rt_c = cached_obj_t
        return "Color" if rt_c == "Color" || rt_c == "Citrine::Color"
      when "zero", "one"
        if obj_s == "Vector2" || obj_s == "Citrine::Vector2"
          return "Vector2"
        end
      when "**"
        lt = cached_obj_t
        rt = infer_expr_type(node.args.first?, depth + 1)
        return (is_float_type?(lt) || is_float_type?(rt)) ? "Float32" : "Int32"
      when "abs", "clamp"
        return cached_obj_t
      when "min", "max"
        if obj_s == "Math" || obj_s.ends_with?("::Math")
          lt = infer_expr_type(node.args[0]?, depth + 1)
          rt = infer_expr_type(node.args[1]?, depth + 1)
          return (is_float_type?(lt) || is_float_type?(rt)) ? "Float32" : (lt || rt || "Int32")
        end
        ot = cached_obj_t
        if ot == "BoundingBox" || ot == "Citrine::BoundingBox"
          return @classes.has_key?("Citrine::Vector3") ? "Citrine::Vector3" : "Vector3"
        end
        return unwrap_element_type(ot) || "Int32"
      when "sum"
        return unwrap_element_type(cached_obj_t) || "Int32"
      when "new"
        if obj_s == "Bytes" || obj_s == "Slice(UInt8)"
          return "Slice(UInt8)"
        elsif obj_s.starts_with?("Slice")
          if elem = raw_container_elem_type(obj_s)
            return "Slice(#{elem})"
          elsif arg_t = infer_expr_type(node.args[1]?, depth)
            return "Slice(#{arg_t})"
          end
          return "Slice(Int32)"
        elsif obj_s.starts_with?("Hash")
          return obj_s
        elsif obj_s.starts_with?("Box") && !generic_template_exists?(obj_s.split("(").first)
          if elem = unwrap_element_type(obj_s)
            return "Box(#{elem})"
          elsif arg_t = infer_expr_type(node.args.first?, depth)
            return "Box(#{arg_t})"
          end
          return "Box"
        elsif generic_template_exists?(obj_s) && (prog = @program)
          if tmpl = (prog.generic_structs[obj_s]? || prog.generic_structs[obj_s.split("::").last]?)
            inferred_targs = infer_generic_ctor_type_args(tmpl, node.args, node.named_args)
            return ensure_generic_instantiated(obj_s, inferred_targs)
          end
        end
        return normalize_type_name(obj_s) unless obj_s.empty?
      when "malloc"
        if obj_s == "GC" || obj_s.ends_with?("::GC")
          return "Pointer(Void)"
        end
        return obj_s.starts_with?("Pointer") ? obj_s : "Pointer(Int32)"
      when "open"
        if obj_s.starts_with?("Pointer")
          if blk = node.block
            return infer_expr_type(blk.body, depth + 1)
          end
          return obj_s
        end
      when "malloc_atomic"
        return "Pointer(UInt8)"
      when "box"
        if elem = unwrap_element_type(obj_s)
          return "Box(#{elem})"
        elsif arg_t = infer_expr_type(node.args.first?, depth)
          return "Box(#{arg_t})"
        end
        return "Box"
      when "unbox"
        if elem = unwrap_element_type(obj_s)
          return elem
        elsif arg_t = infer_expr_type(node.args.first?, depth)
          return unwrap_element_type(arg_t)
        end
        return nil
      when "[]", "[]?", "first", "last", "sample", "pop", "delete", "delete_at", "find", "begin", "end", "fetch", "receive", "try_receive", "value"
        recv_t = cached_obj_t
        if recv_t == "String" && (node.name == "[]" || node.name == "[]?")
          if node.args.size == 2 || node.args.first?.is_a?(Crystal::RangeLiteral) || infer_expr_type(node.args.first?, depth + 1).try(&.starts_with?("Range"))
            return "String"
          end
          return node.name == "[]?" ? "Char?" : "Char"
        end
        if recv_t && recv_t.starts_with?("NamedTuple") && (node.name == "[]" || node.name == "[]?")
          key_arg = node.args.first?
          key_s = case key_arg
                  when Crystal::SymbolLiteral then key_arg.value
                  when Crystal::StringLiteral then key_arg.value
                  else                             nil
                  end
          if key_s && (ft = named_tuple_field_type(recv_t, key_s))
            return ft
          end
        end
        if recv_t && recv_t.starts_with?("Tuple") && (node.name == "[]" || node.name == "[]?")
          if node.args.first?.is_a?(Crystal::NumberLiteral)
            if idx_v = node.args.first.as(Crystal::NumberLiteral).value.to_i?
              if te = tuple_or_array_elem_type(recv_t, idx_v)
                return te
              end
            end
          end
        end
        if raw_elem = raw_container_elem_type(recv_t)
          if recv_t && recv_t.starts_with?("Pointer(") && raw_elem.starts_with?("StaticArray(") && raw_elem.ends_with?(")")
            targs = split_top_level_type_args(raw_elem[12...-1])
            return "Pointer(#{targs[0]? || "UInt8"})"
          end
        end
        if elem_t = unwrap_element_type(recv_t)
          if (node.name == "[]?" && recv_t && (recv_t.starts_with?("Array") || recv_t.starts_with?("Hash") || recv_t.starts_with?("Slice"))) ||
             (node.name == "try_receive" && recv_t && recv_t.starts_with?("Channel"))
            return elem_t.ends_with?("?") ? elem_t : "#{elem_t}?"
          end
          return elem_t
        end
      when "to_unsafe"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          recv_t = cached_obj_t
          if is_bool_type?(recv_t) || (recv_t && is_enum_type_name?(recv_t))
            return "Int32"
          end
          if raw_e = raw_container_elem_type(recv_t)
            return "Pointer(#{raw_e})"
          end
          return "Pointer(UInt8)"
        end
      when "map"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          if blk = node.block
            if mapped_t = infer_expr_type(blk.body, depth + 1)
              return "Array(#{mapped_t})"
            end
          elsif ba = node.block_arg
            ba_t = infer_expr_type(ba, depth + 1)
            if ba_t && (md = ba_t.match(/\AProc\((.+)\)\z/))
              parts = split_top_level_type_args(md[1])
              return "Array(#{normalize_type_name(parts.last)})" unless parts.empty?
            end
          end
          rt = cached_obj_t
          if rt && rt.starts_with?("Range")
            return "Array(#{unwrap_element_type(rt) || "Int32"})"
          end
          return rt || "Array"
        end
      when "select", "find_all", "reject", "select!", "reject!"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          rt = cached_obj_t
          if rt && rt.starts_with?("Range")
            return "Array(#{unwrap_element_type(rt) || "Int32"})"
          end
          return rt || "Array"
        end
      when "+", "-", "*", "/"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          if node.args.empty?
            ut = cached_obj_t
            if node.name == "-"
              return (is_float_type?(ut) || ut == "Vector2") ? ut : "Int32"
            end
            return ut
          end
          lt = cached_obj_t
          rt = infer_expr_type(node.args.first?, depth + 1)
          if lt == "Vector2"
            return "Vector2"
          end
          if node.name == "+" && (is_string_type?(lt) || is_string_type?(rt))
            return "String"
          end
          if node.name == "-" && lt.try(&.starts_with?("Pointer")) == true && rt.try(&.starts_with?("Pointer")) == true
            return "Int32"
          end
          if is_float_type?(lt) || is_float_type?(rt)
            return "Float32"
          end
          if is_unsigned_int_type?(lt)
            return "UInt32"
          end
          return lt || rt || "Int32"
        end
      when "~"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          lt = cached_obj_t
          return lt if lt && (@enums.has_key?(lt) || is_unsigned_int_type?(lt))
          return "Int32"
        end
      when "//", "%"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          lt = cached_obj_t
          rt = infer_expr_type(node.args.first?, depth + 1)
          if is_float_type?(lt) || is_float_type?(rt)
            return "Float32"
          end
          return is_unsigned_int_type?(lt) ? "UInt32" : "Int32"
        end
      when "&", "|", "^", "<<", ">>", "&+", "&-", "&*"
        unless user_type_name_defines_method?(eff_recv_t, node.name)
          lt = cached_obj_t
          if node.name == "<<"
            return lt if lt && (lt.starts_with?("Array") || lt.includes?("IO"))
            return is_unsigned_int_type?(lt) ? "UInt32" : "Int32"
          elsif node.name == ">>"
            return is_unsigned_int_type?(lt) ? "UInt32" : "Int32"
          elsif node.name == "&" || node.name == "|" || node.name == "^"
            rt = infer_expr_type(node.args.first?, depth + 1)
            return lt if lt && lt == rt && @enums.has_key?(lt)
            return (is_unsigned_int_type?(lt) || is_unsigned_int_type?(rt)) ? "UInt32" : "Int32"
          end
          rt = infer_expr_type(node.args.first?, depth + 1)
          return (is_unsigned_int_type?(lt) || is_unsigned_int_type?(rt)) ? "UInt32" : "Int32"
        end
      end

      # User class / module method lookup (explicit receiver, implicit `self`, OR `super` inside a subclass!)
      is_super_call = node.obj.nil? && node.name == "super" && !@current_class.nil? && !@current_method_name.nil?
      lookup_method_name = is_super_call ? @current_method_name.not_nil! : node.name
      recv_t = if node.obj
                 cached_obj_t
               elsif is_super_call
                 @current_class.not_nil!.superclass_name
               elsif cls = @current_class
                 cls.name
               else
                 nil
               end
      if clean_rt = strip_nilable_type(recv_t)
        if (clean_rt == "Color" || clean_rt == "Citrine::Color") && node.args.empty?
          case lookup_method_name
          when "r", "g", "b", "a" then return "UInt8"
          when "to_u32"           then return "UInt32"
          end
        elsif clean_rt == "Vector2"
          case lookup_method_name
          when "x", "y", "dot", "length", "length_squared" then return "Float32"
          end
        end
        base_cls = clean_rt.split("(").first
        curr : String? = base_cls
        seen_cls = Set(String).new
        while curr && !seen_cls.includes?(curr)
          seen_cls << curr
          cls_info = resolve_class_info(curr)
          if cls_info
            if node.args.size > 0
              arg_tags = node.args.map { |a| overload_param_tag(infer_expr_type(a, depth + 1)) }
              exact_ovl = "#{cls_info.name}##{lookup_method_name}$#{node.args.size}$#{arg_tags.join("_")}"
              arity_ovl = "#{cls_info.name}##{lookup_method_name}$#{node.args.size}"
              if ovl_def = (@program_defs[exact_ovl]? || @program_defs[arity_ovl]?)
                if ort = ovl_def.return_type
                  ort_s = normalize_type_name(ort.to_s)
                  return resolve_class_info(ort_s).try(&.name) || ort_s
                end
              end
            end
            if (fa_spec = find_and_specialize_forall_callee("#{cls_info.name}##{lookup_method_name}", node)) && (fa_def = @program_defs[fa_spec]?)
              if rt_fa = fa_def.return_type
                rt_fas = normalize_type_name(rt_fa.to_s)
                return resolve_class_info(rt_fas).try(&.name) || rt_fas
              end
              return infer_expr_type(fa_def.body, depth + 6)
            end
            if mrt = cls_info.method_return_types[lookup_method_name]?
              return normalize_type_name(mrt)
            end
            if ft = cls_info.field_types[lookup_method_name]?
              return normalize_type_name(ft)
            end
            if (m_def = cls_info.methods[lookup_method_name]?) && (is_super_call || node.args.size <= m_def.args.size)
              if rt = m_def.return_type
                rt_s = normalize_type_name(rt.to_s)
                return resolve_class_info(rt_s).try(&.name) || rt_s
              end
              return infer_expr_type(m_def.body, depth + 6)
            end
            if mm_inf = cls_info.method_missing_macro
              old_c_inf = @current_class
              @current_class = cls_info
              exp_mm_inf = MacroExpander.expand_method_missing_ast(mm_inf, node, @filename)
              mm_rt = infer_expr_type(exp_mm_inf, depth + 6)
              @current_class = old_c_inf
              return mm_rt if mm_rt
            end
          end
          curr = cls_info.try(&.superclass_name)
        end

        if @enums.has_key?(base_cls) || @enums.has_key?(base_cls.split("::").last)
          short_er = base_cls.split("::").last
          edef_cand = @program_defs["#{base_cls}##{lookup_method_name}"]? ||
                      @program_defs["#{short_er}##{lookup_method_name}"]? ||
                      @program_defs["#{base_cls}##{lookup_method_name}$#{node.args.size}"]? ||
                      @program_defs["#{short_er}##{lookup_method_name}$#{node.args.size}"]?
          if edef_m = edef_cand
            if ert = edef_m.return_type
              ert_s = normalize_type_name(ert.to_s)
              return resolve_class_info(ert_s).try(&.name) || ert_s
            end
            return infer_expr_type(edef_m.body, depth + 6)
          end
        end
      end

      # Free function / class method lookup (including `forall` generic methods and module `method_missing`)
      cand_fn = obj_s.empty? ? node.name : "#{obj_s}.#{node.name}"
      if (fa_free = find_and_specialize_forall_callee(cand_fn, node)) && (fa_fdef = @program_defs[fa_free]?)
        if rt_f = fa_fdef.return_type
          rt_fs = normalize_type_name(rt_f.to_s)
          return resolve_class_info(rt_fs).try(&.name) || rt_fs
        end
        return infer_expr_type(fa_fdef.body, depth + 6)
      end
      def_node = @program_defs[cand_fn]?
      if def_node.nil? && !obj_s.empty?
        if resolved_cls = resolve_class_info(obj_s)
          if (fa_cls_m = find_and_specialize_forall_callee("#{resolved_cls.name}.#{node.name}", node)) && (fa_cdef = @program_defs[fa_cls_m]?)
            def_node = fa_cdef
          else
            def_node = @program_defs["#{resolved_cls.name}.#{node.name}"]? ||
                       @program_defs["#{resolved_cls.name}.#{node.name}$#{node.args.size}"]?
          end
        end
      end
      if def_node.nil? && (obj_s.empty? || obj_s == "self") && (ns = @current_namespace)
        ns_parts = ns.split("::")
        ns_parts.size.times do |i|
          cand_prefix = ns_parts[0..(ns_parts.size - 1 - i)].join("::")
          [".", "::"].each do |sep|
            cand_ns_fn = "#{cand_prefix}#{sep}#{node.name}"
            if (fa_ns = find_and_specialize_forall_callee(cand_ns_fn, node)) && (fa_ns_def = @program_defs[fa_ns]?)
              def_node = fa_ns_def
              break
            end
            if found_ns_def = (@program_defs[cand_ns_fn]? || @program_defs["#{cand_ns_fn}$#{node.args.size}"]?)
              def_node = found_ns_def
              break
            end
          end
          break if def_node
        end
      end
      def_node ||= (@program_defs[node.name]? || @program_defs["#{node.name}$#{node.args.size}"]?) if obj_s.empty?
      if def_node
        if rt = def_node.return_type
          rt_s = normalize_type_name(rt.to_s)
          return resolve_class_info(rt_s).try(&.name) || rt_s
        end
        if !obj_s.empty? && @modules.has_key?(obj_s)
          old_ns_inf = @current_namespace
          @current_namespace = obj_s
          inf_mod_ret = infer_expr_type(def_node.body, depth + 6)
          @current_namespace = old_ns_inf
          return inf_mod_ret
        end
        return infer_expr_type(def_node.body, depth + 6)
      elsif !obj_s.empty? && (mm_mod_inf = @modules[obj_s]?.try(&.method_missing_macro))
        exp_m_inf = MacroExpander.expand_method_missing_ast(mm_mod_inf, node, @filename)
        return infer_expr_type(exp_m_inf, depth + 6)
      end

      nil
    end
  end
end
