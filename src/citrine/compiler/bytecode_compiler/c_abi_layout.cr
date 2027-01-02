require "compiler/crystal/syntax"
require "../c_abi_compiler"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    getter c_records : Hash(String, CAbiRecordLayout) = Hash(String, CAbiRecordLayout).new
    getter c_imports : Array(CAbiFunImport) = [] of CAbiFunImport
    getter c_import_map : Hash(String, CAbiFunImport) = Hash(String, CAbiFunImport).new
    getter c_exports : Array(CAbiFunExport) = [] of CAbiFunExport
    getter c_callback_sigs : Array(CAbiCallbackSig) = [] of CAbiCallbackSig
    getter c_callback_sig_map : Hash(String, Int32) = Hash(String, Int32).new
    getter c_extern_vars : Array(Tuple(String, String, String, CAbiPrimKind)) = [] of Tuple(String, String, String, CAbiPrimKind)
    getter c_extern_var_map : Hash(String, Int32) = Hash(String, Int32).new
    getter c_linked_objects : Array(String) = [] of String
    getter c_libs : Set(String) = Set(String).new
    getter used_c_imports : Set(Int32) = Set(Int32).new
    getter used_c_extern_vars : Set(Int32) = Set(Int32).new

    private def reset_c_abi_state!
      @c_records.clear
      @c_imports.clear
      @c_import_map.clear
      @c_exports.clear
      @c_callback_sigs.clear
      @c_callback_sig_map.clear
      @c_extern_vars.clear
      @c_extern_var_map.clear
      @c_linked_objects.clear
      @c_libs.clear
      @used_c_imports.clear
      @used_c_extern_vars.clear
    end

    # Initializes all C-ABI libraries, types, struct/union layouts, fun imports, extern vars,
    # and in-process Clang `.c`/`.cpp` -> MIPS `.o` compilations for `program`.
    private def prepare_c_abi!(program : ParsedProgram)
      reset_c_abi_state!
      @c_libs.concat(program.c_libs)

      # 1. Compile / stage @[Link] C/C++ translation units & prebuilt .o/.a archives
      unless program.c_link_directives.empty?
        @c_linked_objects.concat(
          CAbiCompiler.compile_directives(
            program.c_link_directives,
            program.project_dir,
            release_mode: @release_mode
          )
        )
      end

      # 2. Compute exact 32-bit MIPS O32 layouts for all `lib` structs and unions
      computing = Set(String).new
      program.c_raw_records.each_key do |full_name|
        resolve_c_record_layout(full_name, program, computing)
      end

      # 3. Resolve all external `fun` imports inside `lib` blocks
      program.c_raw_imports.each do |raw_imp|
        p_types = [] of String
        p_kinds = [] of CAbiPrimKind
        raw_imp.args.each do |arg|
          t_str = arg.restriction ? resolve_c_type_string(arg.restriction.not_nil!, raw_imp.lib_name, program) : "Int32"
          p_types << t_str
          p_kinds << classify_c_abi_type(t_str, raw_imp.lib_name)
        end
        ret_str = if rt = raw_imp.return_type
                    resolve_c_type_string(rt, raw_imp.lib_name, program)
                  else
                    "Void"
                  end
        ret_kind = classify_c_abi_type(ret_str, raw_imp.lib_name)

        idx = @c_imports.size
        imp = CAbiFunImport.new(
          import_idx: idx,
          lib_name: raw_imp.lib_name,
          crystal_name: raw_imp.crystal_name,
          c_symbol: raw_imp.c_symbol,
          param_types: p_types,
          param_kinds: p_kinds,
          return_type: ret_str,
          return_kind: ret_kind,
          variadic: raw_imp.variadic
        )
        @c_imports << imp
        @c_import_map["#{raw_imp.lib_name}.#{raw_imp.crystal_name}"] = imp
        short_lib = raw_imp.lib_name.split("::").last
        @c_import_map["#{short_lib}.#{raw_imp.crystal_name}"] ||= imp
      end

      # 4. Resolve external C variables (`$var : Type` inside `lib`)
      program.c_raw_extern_vars.each do |ev|
        t_str = resolve_c_type_string(ev.type_spec, ev.lib_name, program)
        v_kind = classify_c_abi_type(t_str, ev.lib_name)
        e_idx = @c_extern_vars.size
        @c_extern_vars << {ev.lib_name, ev.crystal_name, ev.c_symbol, v_kind}
        @c_extern_var_map["#{ev.lib_name}.#{ev.crystal_name}"] = e_idx
        short_lib = ev.lib_name.split("::").last
        @c_extern_var_map["#{short_lib}.#{ev.crystal_name}"] ||= e_idx
      end
    end

    # Emits `.cbc` string table metadata after function compilation & stdlib pruning so `fn_idx` values are final!
    private def emit_c_abi_cbc_metadata!(program : ParsedProgram)
      if @release_mode
        add_string("citrine:release\t1")
      end

      @c_linked_objects.each do |obj_path|
        add_string("citrine:c_obj\t#{obj_path}")
      end

      @c_imports.each do |imp|
        next unless @used_c_imports.includes?(imp.import_idx)
        p_csv = imp.param_kinds.map(&.code).join(",")
        var_flag = imp.variadic ? "1" : "0"
        add_string("citrine:c_import\t#{imp.import_idx}\t#{imp.c_symbol}\t#{imp.return_kind.code}\t#{var_flag}\t#{p_csv}")
      end

      @c_extern_vars.each_with_index do |(_, _, c_sym, v_kind), idx|
        next unless @used_c_extern_vars.includes?(idx)
        add_string("citrine:c_extvar\t#{idx}\t#{c_sym}\t#{v_kind.code}")
      end

      @c_exports.clear
      export_strings = [] of String
      program.c_raw_exports.each do |exp|
        fn_idx = @function_indices["#{exp.crystal_name}$#{exp.args.size}"]? || @function_indices[exp.crystal_name]?
        next unless fn_idx

        p_types = [] of String
        p_kinds = [] of CAbiPrimKind
        p_sigs = [] of Int32
        p_tokens = [] of String
        exp.args.each do |arg|
          t_str = arg.restriction ? resolve_c_type_string(arg.restriction.not_nil!, "", program) : "Int32"
          pk = classify_c_abi_type(t_str, "")
          sig_i = (pk == CAbiPrimKind::ProcPtr) ? parse_proc_type_c_sig(t_str) : -1
          p_types << t_str
          p_kinds << pk
          p_sigs << sig_i
          p_tokens << (sig_i >= 0 ? "fp:#{sig_i}" : pk.code)
        end
        ret_str = exp.return_type ? resolve_c_type_string(exp.return_type.not_nil!, "", program) : "Void"
        ret_kind = classify_c_abi_type(ret_str, "")
        ret_sig_i = (ret_kind == CAbiPrimKind::ProcPtr) ? parse_proc_type_c_sig(ret_str) : -1
        ret_tok = ret_sig_i >= 0 ? "fp:#{ret_sig_i}" : ret_kind.code

        resolved_exp = CAbiFunExport.new(
          c_symbol: exp.c_symbol,
          crystal_name: exp.crystal_name,
          fn_idx: fn_idx,
          param_types: p_types,
          param_kinds: p_kinds,
          return_type: ret_str,
          return_kind: ret_kind,
          param_sig_idxs: p_sigs,
          return_sig_idx: ret_sig_i
        )
        @c_exports << resolved_exp
        export_strings << "citrine:c_export\t#{exp.c_symbol}\t#{fn_idx}\t#{ret_tok}\t#{p_tokens.join(",")}"
      end

      @c_callback_sigs.each do |sig|
        p_csv = sig.param_kinds.map(&.code).join(",")
        add_string("citrine:c_sig\t#{sig.sig_idx}\t#{sig.return_kind.code}\t#{p_csv}")
      end

      export_strings.each { |es| add_string(es) }
    end

    def resolve_c_record(type_name : String?, scope_lib : String? = nil) : CAbiRecordLayout?
      return nil unless type_name
      clean = strip_nilable_type(type_name)
      return nil unless clean
      clean = clean.strip.gsub(/^::/, "")
      return nil if clean.empty? || clean.starts_with?("Pointer(") || clean.ends_with?("*")

      if direct = @c_records[clean]?
        return direct
      end
      if (slib = scope_lib) && !slib.empty?
        if scoped = @c_records["#{slib}::#{clean}"]?
          return scoped
        end
      end
      if (cur_ns = @current_namespace) && !cur_ns.empty?
        if ns_rec = @c_records["#{cur_ns}::#{clean}"]?
          return ns_rec
        end
      end
      nil
    end

    private def is_c_record_type?(type_name : String?) : Bool
      !resolve_c_record(type_name).nil?
    end

    # Resolves a C-ABI type AST or string preserving exact width (`UInt8`, `Int16`, `Float32`, `Pointer(...)`, `StaticArray(T, N)`).
    def resolve_c_type_string(node : Crystal::ASTNode, lib_name : String, program : ParsedProgram? = @program, depth : Int32 = 0) : String
      return "Pointer(Void)" if depth > 8
      case node
      when Crystal::Generic
        gname = node.name.to_s.gsub(/^::/, "")
        if gname == "Pointer" && node.type_vars.size == 1
          inner = resolve_c_type_string(node.type_vars[0], lib_name, program, depth + 1)
          return "Pointer(#{inner})"
        elsif gname == "StaticArray" && node.type_vars.size == 2
          elem_t = resolve_c_type_string(node.type_vars[0], lib_name, program, depth + 1)
          cnt = eval_static_array_count(node.type_vars[1], lib_name, program)
          return "StaticArray(#{elem_t}, #{cnt})"
        elsif gname == "Proc"
          parts = node.type_vars.map { |tv| resolve_c_type_string(tv, lib_name, program, depth + 1) }
          return "Proc(#{parts.join(", ")})"
        end
      when Crystal::ProcNotation
        ins = node.inputs ? node.inputs.not_nil!.map { |i| resolve_c_type_string(i, lib_name, program, depth + 1) } : [] of String
        out_t = node.output ? resolve_c_type_string(node.output.not_nil!, lib_name, program, depth + 1) : "Void"
        return "Proc(#{(ins + [out_t]).join(", ")})"
      when Crystal::Metaclass
        return "Pointer(Void)"
      end

      resolve_c_type_name_str(node.to_s, lib_name, program, depth)
    end

    def resolve_c_type_name_str(raw : String, lib_name : String = "", program : ParsedProgram? = @program, depth : Int32 = 0) : String
      return "Pointer(Void)" if depth > 8
      s = raw.strip.gsub(/^::/, "")

      # Pointer shorthand `T*`, `T**`
      if s.ends_with?("*") && !s.includes?("->")
        inner = s[0...-1].strip
        return "Pointer(#{resolve_c_type_name_str(inner, lib_name, program, depth + 1)})"
      end

      # Inline C array shorthand `T[N]`
      if md = s.match(/\A(.+)\[([^\[\]]+)\]\z/)
        elem_s = resolve_c_type_name_str(md[1].strip, lib_name, program, depth + 1)
        cnt = parse_c_const_int(md[2].strip, lib_name, program)
        return "StaticArray(#{elem_s}, #{cnt})"
      end

      if s.starts_with?("Pointer(") && s.ends_with?(")")
        inner = s[8...-1].strip
        return "Pointer(#{resolve_c_type_name_str(inner, lib_name, program, depth + 1)})"
      end

      if s.starts_with?("StaticArray(") && s.ends_with?(")")
        args = split_top_level_type_args(s[12...-1])
        if args.size == 2
          elem_s = resolve_c_type_name_str(args[0], lib_name, program, depth + 1)
          cnt = parse_c_const_int(args[1], lib_name, program)
          return "StaticArray(#{elem_s}, #{cnt})"
        end
      end

      if s.includes?("->")
        arrows = s.split("->").map(&.strip)
        if arrows.size == 2
          lhs = arrows[0].empty? ? [] of String : arrows[0].gsub(/^\(|\)$/, "").split(",").map { |p| resolve_c_type_name_str(p, lib_name, program, depth + 1) }
          rhs = arrows[1].empty? ? "Void" : resolve_c_type_name_str(arrows[1], lib_name, program, depth + 1)
          return "Proc(#{(lhs + [rhs]).join(", ")})"
        end
      end

      # Standard 32-bit PS2 MIPS O32 ILP32 `LibC` primitive aliases
      case s
      when "Void", "Nil", "LibC::Void"          then return "Void"
      when "Bool"                               then return "Bool"
      when "Int8", "LibC::SChar"                then return "Int8"
      when "UInt8", "LibC::Char", "LibC::UChar" then return "UInt8"
      when "Int16", "LibC::Short"               then return "Int16"
      when "UInt16", "LibC::UShort"             then return "UInt16"
      when "Int32", "Int", "LibC::Int", "LibC::Long",
           "LibC::SSizeT", "LibC::PtrDiffT", "LibC::IntPtrT"
        return "Int32"
      when "UInt32", "UInt", "LibC::UInt", "LibC::ULong",
           "LibC::SizeT", "LibC::UIntPtrT"
        return "UInt32"
      when "Int64", "LibC::LongLong"          then return "Int64"
      when "UInt64", "LibC::ULongLong"        then return "UInt64"
      when "Float32", "LibC::Float"           then return "Float32"
      when "Float64", "Float", "LibC::Double" then return "Float64"
      when "String"                           then return "String"
      end

      if prog = program
        cands = [] of String
        cands << "#{lib_name}::#{s}" unless lib_name.empty? || s.includes?("::")
        cands << s
        cands.each do |cand|
          if aliased = prog.type_aliases[cand]?
            eff_lib = cand.includes?("::") ? cand.split("::")[0...-1].join("::") : lib_name
            return resolve_c_type_string(aliased, eff_lib, prog, depth + 1)
          end
          if prog.c_raw_records.has_key?(cand)
            return cand
          end
          if prog.enums.has_key?(cand) || @enums.has_key?(cand)
            return cand
          end
        end
      end

      if @c_records.has_key?(s)
        return s
      elsif !lib_name.empty? && @c_records.has_key?("#{lib_name}::#{s}")
        return "#{lib_name}::#{s}"
      end

      s
    end

    private def eval_static_array_count(node : Crystal::ASTNode, lib_name : String, program : ParsedProgram?) : Int32
      if node.is_a?(Crystal::NumberLiteral)
        return (node.value.gsub("_", "").to_i32? || 1).clamp(1, 1_048_576)
      end
      parse_c_const_int(node.to_s, lib_name, program)
    end

    private def parse_c_const_int(raw : String, lib_name : String, program : ParsedProgram?) : Int32
      clean = raw.strip.gsub("_", "")
      if clean.starts_with?("0x") || clean.starts_with?("0X")
        if v = clean[2..].to_i32?(16)
          return v.clamp(1, 1_048_576)
        end
      elsif v = clean.to_i32?
        return v.clamp(1, 1_048_576)
      end
      if prog = program
        trimmed = raw.strip.gsub(/^::/, "")
        cands = [] of String
        cands << "#{lib_name}::#{trimmed}" unless lib_name.empty?
        cands << trimmed
        cands.each do |k|
          if cnode = prog.constants[k]?
            old_ns = @current_namespace
            @current_namespace = lib_name unless lib_name.empty?
            cv = eval_constant_ast(cnode)
            @current_namespace = old_ns
            if cv
              return cv.int_val.clamp(1, 1_048_576)
            end
          end
        end

        # Resolve `EnumType::MEMBER` (including `lib` type aliases like `alias Powertype = Doocr::Powertype`)
        if trimmed.includes?("::")
          parts = trimmed.split("::")
          mem_name = parts.last
          enum_prefix = parts[0...-1].join("::")
          enum_cands = [] of String
          enum_cands << "#{lib_name}::#{enum_prefix}" unless lib_name.empty?
          enum_cands << enum_prefix
          if !lib_name.empty? && (aliased = prog.type_aliases["#{lib_name}::#{enum_prefix}"]?)
            enum_cands << aliased.to_s.strip.gsub(/^::/, "")
          end
          if aliased2 = prog.type_aliases[enum_prefix]?
            enum_cands << aliased2.to_s.strip.gsub(/^::/, "")
          end
          enum_cands.uniq.each do |ec|
            emap = @enums[ec]? || @enums[ec.split("::").last]? || @enums.find { |(ek, _)| ek.ends_with?("::#{ec}") }.try(&.[1])
            if emap && (ev = emap[mem_name]?)
              return ev.to_i32.clamp(1, 1_048_576)
            end
          end
        end

        # Fallback: parse & evaluate arbitrary constant arithmetic expressions (`MAX + 1`, `1 << 8`)
        begin
          expr_ast = Crystal::Parser.parse(trimmed)
          old_ns = @current_namespace
          @current_namespace = lib_name unless lib_name.empty?
          cv_expr = eval_constant_ast(expr_ast)
          @current_namespace = old_ns
          if cv_expr
            return cv_expr.int_val.clamp(1, 1_048_576)
          end
        rescue
        end
      end
      1
    end

    def classify_c_abi_type(type_str : String, scope_lib : String = "") : CAbiPrimKind
      s = type_str.strip
      case s
      when "Void", "Nil"   then CAbiPrimKind::Void
      when "Bool"          then CAbiPrimKind::Bool
      when "Int8"          then CAbiPrimKind::Int8
      when "UInt8"         then CAbiPrimKind::UInt8
      when "Int16"         then CAbiPrimKind::Int16
      when "UInt16"        then CAbiPrimKind::UInt16
      when "Int32", "Char" then CAbiPrimKind::Int32
      when "UInt32"        then CAbiPrimKind::UInt32
      when "Int64"         then CAbiPrimKind::Int64
      when "UInt64"        then CAbiPrimKind::UInt64
      when "Float32"       then CAbiPrimKind::Float32
      when "Float64"       then CAbiPrimKind::Float64
      when "String"        then CAbiPrimKind::CString
      else
        if s.starts_with?("Pointer(") || s.ends_with?("*") || s == "Pointer" || s == "Bytes" || s.starts_with?("Slice(")
          CAbiPrimKind::Pointer
        elsif s.starts_with?("Proc(") || s == "Proc" || s.includes?("->")
          CAbiPrimKind::ProcPtr
        elsif resolve_c_record(s, scope_lib)
          CAbiPrimKind::CStructVal
        elsif @enums.has_key?(s) || (!scope_lib.empty? && @enums.has_key?("#{scope_lib}::#{s}"))
          if (prog = @program) && (edef = (prog.enums[s]? || (!scope_lib.empty? ? prog.enums["#{scope_lib}::#{s}"]? : nil))) && (bt = edef.base_type)
            bt_resolved = resolve_c_type_string(bt, scope_lib, prog)
            return classify_c_abi_type(bt_resolved, scope_lib) if bt_resolved != s && !@enums.has_key?(bt_resolved)
          end
          CAbiPrimKind::Int32
        else
          CAbiPrimKind::Pointer
        end
      end
    end

    private def align_up_c(val : Int32, align : Int32) : Int32
      return val if align <= 1
      (val + align - 1) & ~(align - 1)
    end

    private def resolve_c_record_layout(
      full_name : String,
      program : ParsedProgram,
      computing : Set(String),
    ) : CAbiRecordLayout
      if existing = @c_records[full_name]?
        return existing
      end

      raw_def = program.c_raw_records[full_name]?
      unless raw_def
        raise CompileError.new("Unknown C struct/union '#{full_name}'")
      end

      if computing.includes?(full_name)
        compile_error("Recursive by-value C struct/union definition '#{full_name}'", raw_def.node)
      end
      computing << full_name

      offset = 0
      max_size = 0
      max_align = 1
      field_layouts = [] of CAbiFieldLayout

      raw_def.fields.each do |(fname, ftype_node)|
        resolved_t = resolve_c_type_string(ftype_node, raw_def.lib_name, program)
        is_arr = false
        arr_elem_t = ""
        arr_cnt = 0
        is_nested = false
        nested_name = ""
        f_size = 4
        f_align = 4
        p_kind = CAbiPrimKind::Int32

        if resolved_t.starts_with?("StaticArray(") && resolved_t.ends_with?(")")
          is_arr = true
          targs = split_top_level_type_args(resolved_t[12...-1])
          arr_elem_t = targs[0]? || "UInt8"
          arr_cnt = (targs[1]?.try(&.to_i32?) || 1).clamp(1, 1_048_576)
          elem_size, elem_align, elem_kind = c_type_size_align_kind(arr_elem_t, raw_def.lib_name, program, computing)
          f_size = elem_size * arr_cnt
          f_align = elem_align
          p_kind = elem_kind
        else
          cand_nested = program.c_raw_records.has_key?(resolved_t) ? resolved_t : (
            program.c_raw_records.has_key?("#{raw_def.lib_name}::#{resolved_t}") ? "#{raw_def.lib_name}::#{resolved_t}" : nil
          )
          if nested_key = cand_nested
            nested_layout = resolve_c_record_layout(nested_key, program, computing)
            is_nested = true
            nested_name = nested_layout.full_name
            resolved_t = nested_layout.full_name
            f_size = nested_layout.byte_size
            f_align = nested_layout.alignment
            p_kind = CAbiPrimKind::CStructVal
          else
            f_size, f_align, p_kind = c_type_size_align_kind(resolved_t, raw_def.lib_name, program, computing)
          end
        end

        eff_align = raw_def.is_packed ? 1 : f_align
        max_align = eff_align if eff_align > max_align

        f_off = if raw_def.is_union
                  0
                else
                  aligned = align_up_c(offset, eff_align)
                  offset = aligned + f_size
                  aligned
                end
        max_size = f_size if f_size > max_size

        field_layouts << CAbiFieldLayout.new(
          name: fname,
          type_name: resolved_t,
          byte_offset: f_off,
          byte_size: f_size,
          alignment: eff_align,
          prim_kind: p_kind,
          is_inline_array: is_arr,
          array_elem_type: arr_elem_t,
          array_count: arr_cnt,
          is_nested_record: is_nested,
          nested_record_name: nested_name
        )
      end

      computing.delete(full_name)

      raw_total = raw_def.is_union ? max_size : offset
      raw_total = 1 if raw_total <= 0
      total_size = raw_def.is_packed ? raw_total : align_up_c(raw_total, max_align)

      layout = CAbiRecordLayout.new(
        lib_name: raw_def.lib_name,
        short_name: raw_def.short_name,
        full_name: raw_def.full_name,
        is_union: raw_def.is_union,
        is_packed: raw_def.is_packed,
        byte_size: total_size,
        alignment: raw_def.is_packed ? 1 : max_align,
        fields: field_layouts
      )
      @c_records[full_name] = layout
      short_lib = raw_def.lib_name.split("::").last
      @c_records["#{short_lib}::#{raw_def.short_name}"] ||= layout
      layout
    end

    private def c_type_size_align_kind(
      type_str : String,
      lib_name : String,
      program : ParsedProgram,
      computing : Set(String),
    ) : Tuple(Int32, Int32, CAbiPrimKind)
      if type_str.starts_with?("StaticArray(") && type_str.ends_with?(")")
        targs = split_top_level_type_args(type_str[12...-1])
        inner_t = targs[0]? || "UInt8"
        inner_cnt = (targs[1]?.try(&.to_i32?) || 1).clamp(1, 1_048_576)
        elem_sz, elem_al, elem_k = c_type_size_align_kind(inner_t, lib_name, program, computing)
        return {elem_sz * inner_cnt, elem_al, elem_k}
      end

      if program.c_raw_records.has_key?(type_str)
        rec = resolve_c_record_layout(type_str, program, computing)
        return {rec.byte_size, rec.alignment, CAbiPrimKind::CStructVal}
      elsif !lib_name.empty? && program.c_raw_records.has_key?("#{lib_name}::#{type_str}")
        rec = resolve_c_record_layout("#{lib_name}::#{type_str}", program, computing)
        return {rec.byte_size, rec.alignment, CAbiPrimKind::CStructVal}
      end

      kind = classify_c_abi_type(type_str, lib_name)
      case kind
      when CAbiPrimKind::Bool, CAbiPrimKind::Int8, CAbiPrimKind::UInt8
        {1, 1, kind}
      when CAbiPrimKind::Int16, CAbiPrimKind::UInt16
        {2, 2, kind}
      when CAbiPrimKind::Int64, CAbiPrimKind::UInt64, CAbiPrimKind::Float64
        {8, 8, kind}
      else
        {4, 4, kind}
      end
    end

    private def register_c_callback_sig(param_kinds : Array(CAbiPrimKind), return_kind : CAbiPrimKind) : Int32
      key = "#{return_kind.code}:#{param_kinds.map(&.code).join(",")}"
      if existing = @c_callback_sig_map[key]?
        return existing
      end
      idx = @c_callback_sigs.size
      @c_callback_sigs << CAbiCallbackSig.new(idx, param_kinds, return_kind)
      @c_callback_sig_map[key] = idx
      idx
    end

    private def parse_proc_type_c_sig(proc_type : String?) : Int32
      if proc_type && proc_type.starts_with?("Proc(") && proc_type.ends_with?(")")
        parts = split_top_level_type_args(proc_type[5...-1])
        if parts.size >= 1
          p_kinds = parts[0...-1].map { |pt| classify_c_abi_type(resolve_c_type_name_str(pt)) }
          r_kind = classify_c_abi_type(resolve_c_type_name_str(parts.last))
          return register_c_callback_sig(p_kinds, r_kind)
        end
      end
      register_c_callback_sig(([] of CAbiPrimKind), CAbiPrimKind::Int32)
    end

    # Emits `NativeId::CAbiDispatch` (`69`) with `[selector_int, ...args]` in a contiguous window.
    # Accepting `Int32` compile-time immediates directly emits `LoadImm`/`LoadConst` inside the contiguous
    # call window (with zero intervening jump labels), guaranteeing `@bb_known_ints` is always populated.
    private def emit_c_abi_dispatch(
      selector : Int32,
      args : Array(UInt8 | Int32),
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      dest : UInt8? = nil,
    ) : UInt8
      if selector >= 0
        @used_c_imports << selector
      elsif selector == CAbiDispatchOp::IMPORT_FN_ADDR && (imp_i = args[0]?).is_a?(Int32)
        @used_c_imports << imp_i
      elsif selector == CAbiDispatchOp::EXTERN_VAR_ADDR && (ext_i = args[0]?).is_a?(Int32)
        @used_c_extern_vars << ext_i
      end
      out_reg = dest || allocator.alloc_temp
      seq_base = allocator.alloc_contiguous(args.size + 1)
      emit_inline_int32_slot(seq_base, selector, instructions)
      args.each_with_index do |arg, idx|
        slot = (seq_base + 1 + idx).to_u8
        if arg.is_a?(Int32)
          emit_inline_int32_slot(slot, arg, instructions)
        else
          instructions << Instruction.encode_abc(Opcode::Move, slot, arg, 0_u8)
        end
      end
      instructions << Instruction.new(Instruction.call_native_raw(out_reg, seq_base, NativeId::CAbiDispatch))
      (args.size + 1).times { |idx| allocator.free_temp((seq_base + idx).to_u8) }
      out_reg
    end

    private def emit_c_abi_dispatch(
      selector : Int32,
      arg_regs : Array(UInt8),
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      dest : UInt8? = nil,
    ) : UInt8
      @used_c_imports << selector if selector >= 0
      out_reg = dest || allocator.alloc_temp
      seq_base = allocator.alloc_contiguous(arg_regs.size + 1)
      emit_inline_int32_slot(seq_base, selector, instructions)
      arg_regs.each_with_index do |ar, idx|
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1 + idx).to_u8, ar, 0_u8)
      end
      instructions << Instruction.new(Instruction.call_native_raw(out_reg, seq_base, NativeId::CAbiDispatch))
      (arg_regs.size + 1).times { |idx| allocator.free_temp((seq_base + idx).to_u8) }
      out_reg
    end

    private def emit_inline_int32_slot(reg : UInt8, val : Int32, instructions : Array(Instruction))
      if val >= -32768 && val <= 32767
        instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Int16.value, reg, (val & 0xFFFF).to_u16)
      else
        c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: val, uint_val: val.to_u32!))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, reg, c_idx.to_u16)
      end
    end

    # Allocates a zero-initialized atomic buffer of `layout.byte_size` bytes for `LibFoo::CStruct.new(...)`
    private def compile_c_record_constructor(
      layout : CAbiRecordLayout,
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
    ) : UInt8
      alloc_bytes = ::Math.max(layout.byte_size, 16)
      sz_reg = emit_int32_const_reg(alloc_bytes, allocator, instructions)
      instructions << Instruction.new(Instruction.call_native_raw(dest, sz_reg, c_record_malloc_op(layout)))
      allocator.free_temp(sz_reg)

      # Apply positional or named field initializers (`LibFoo::Pkt.new(tag: 1, len: 32)`)
      node.args.each_with_index do |arg_expr, idx|
        if fld = layout.fields[idx]?
          val_r = compile_c_field_rhs(fld, arg_expr, allocator, instructions, fn)
          emit_c_record_field_store(layout, fld, dest, val_r, allocator, instructions)
          allocator.free_temp(val_r)
        end
      end
      node.named_args.try(&.each do |na|
        if fld = layout.field_map[na.name]?
          val_r = compile_c_field_rhs(fld, na.value, allocator, instructions, fn)
          emit_c_record_field_store(layout, fld, dest, val_r, allocator, instructions)
          allocator.free_temp(val_r)
        else
          compile_error("Unknown field '#{na.name}' on C #{layout.is_union ? "union" : "struct"} '#{layout.full_name}'", na)
        end
      end)

      dest
    end

    private def emit_c_record_copy(
      layout : CAbiRecordLayout,
      src_ptr_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      dest : UInt8? = nil,
    ) : UInt8
      out_reg = dest || allocator.alloc_temp
      alloc_bytes = ::Math.max(layout.byte_size, 16)
      sz_reg = emit_int32_const_reg(alloc_bytes, allocator, instructions)
      instructions << Instruction.new(Instruction.call_native_raw(out_reg, sz_reg, c_record_malloc_op(layout)))
      allocator.free_temp(sz_reg)
      emit_c_bytes_memcpy(out_reg, src_ptr_reg, layout.byte_size, allocator, instructions)
      out_reg
    end

    private def emit_c_bytes_memcpy(
      dst_ptr_reg : UInt8,
      src_ptr_reg : UInt8,
      byte_count : Int32,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    )
      return if byte_count <= 0
      if byte_count <= 16 && (byte_count % 4 == 0)
        (byte_count // 4).times do |wi|
          off = wi * 4
          word_r = emit_c_abi_dispatch(
            CAbiDispatchOp::C_MEM_LOAD,
            [src_ptr_reg, off, CAbiDispatchOp::LOAD_U32_PACKED] of (UInt8 | Int32),
            allocator,
            instructions
          )
          dummy = emit_c_abi_dispatch(
            CAbiDispatchOp::C_MEM_STORE,
            [dst_ptr_reg, off, word_r, CAbiDispatchOp::STORE_U32_PACKED] of (UInt8 | Int32),
            allocator,
            instructions
          )
          allocator.free_temp(word_r)
          allocator.free_temp(dummy)
        end
      else
        dummy = emit_c_abi_dispatch(
          CAbiDispatchOp::C_MEM_COPY,
          [dst_ptr_reg, src_ptr_reg, byte_count] of (UInt8 | Int32),
          allocator,
          instructions
        )
        allocator.free_temp(dummy)
      end
    end

    private def compile_c_field_rhs(
      fld : CAbiFieldLayout,
      rhs_expr : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      case fld.prim_kind
      when CAbiPrimKind::Float32, CAbiPrimKind::Float64
        compile_gl_float32_arg(rhs_expr, allocator, instructions, fn)
      when CAbiPrimKind::ProcPtr
        rhs_t = infer_expr_type(rhs_expr)
        val_r = compile_node(rhs_expr, allocator, instructions, fn)
        if rhs_t && (rhs_t == "Proc" || rhs_t.starts_with?("Proc("))
          sig_idx = parse_proc_type_c_sig(fld.type_name)
          ptr_r = emit_c_abi_dispatch(CAbiDispatchOp::PROC_TO_C_PTR, [val_r, sig_idx] of (UInt8 | Int32), allocator, instructions)
          allocator.free_temp(val_r)
          ptr_r
        else
          val_r
        end
      else
        compile_node(rhs_expr, allocator, instructions, fn)
      end
    end

    private def emit_c_record_field_load(
      layout : CAbiRecordLayout,
      fld : CAbiFieldLayout,
      base_ptr_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      dest : UInt8,
    ) : UInt8
      # Inline fixed array (`buf : UInt8[8]`) or nested inline C struct/union decays to interior pointer `base + byte_offset`!
      if fld.is_inline_array || fld.is_nested_record
        off_r = emit_int32_const_reg(fld.byte_offset, allocator, instructions)
        instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dest, base_ptr_reg, off_r)
        allocator.free_temp(off_r)
        return dest
      end

      packed = layout.is_packed || ((fld.byte_offset % ::Math.max(fld.prim_kind.natural_align, 1)) != 0)
      load_mode = case fld.prim_kind
                  when CAbiPrimKind::Bool, CAbiPrimKind::UInt8
                    CAbiDispatchOp::LOAD_U8
                  when CAbiPrimKind::Int8
                    CAbiDispatchOp::LOAD_I8
                  when CAbiPrimKind::UInt16
                    packed ? CAbiDispatchOp::LOAD_U16_PACKED : CAbiDispatchOp::LOAD_U16_ALIGNED
                  when CAbiPrimKind::Int16
                    packed ? CAbiDispatchOp::LOAD_I16_PACKED : CAbiDispatchOp::LOAD_I16_ALIGNED
                  when CAbiPrimKind::Float64
                    packed ? CAbiDispatchOp::LOAD_F64_PACKED : CAbiDispatchOp::LOAD_F64_ALIGNED
                  else
                    packed ? CAbiDispatchOp::LOAD_U32_PACKED : CAbiDispatchOp::LOAD_U32_ALIGNED
                  end

      raw_r = (fld.prim_kind == CAbiPrimKind::ProcPtr) ? allocator.alloc_temp : dest
      emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_LOAD, [base_ptr_reg, fld.byte_offset, load_mode] of (UInt8 | Int32), allocator, instructions, raw_r)

      if fld.prim_kind == CAbiPrimKind::ProcPtr
        wrap_raw_c_fn_ptr_as_proc(raw_r, fld.type_name, allocator, instructions, dest)
        allocator.free_temp(raw_r)
      end
      dest
    end

    private def emit_c_record_field_store(
      layout : CAbiRecordLayout,
      fld : CAbiFieldLayout,
      base_ptr_reg : UInt8,
      val_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    )
      if fld.is_nested_record
        if nested_layout = resolve_c_record(fld.nested_record_name, layout.lib_name)
          off_r = emit_int32_const_reg(fld.byte_offset, allocator, instructions)
          dst_sub = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dst_sub, base_ptr_reg, off_r)
          allocator.free_temp(off_r)
          emit_c_bytes_memcpy(dst_sub, val_reg, nested_layout.byte_size, allocator, instructions)
          allocator.free_temp(dst_sub)
          return
        end
      elsif fld.is_inline_array
        elem_sz, _, _ = c_type_size_align_kind(fld.array_elem_type, layout.lib_name, @program.not_nil!, Set(String).new)
        off_r = emit_int32_const_reg(fld.byte_offset, allocator, instructions)
        dst_sub = allocator.alloc_temp
        instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dst_sub, base_ptr_reg, off_r)
        allocator.free_temp(off_r)
        emit_c_bytes_memcpy(dst_sub, val_reg, elem_sz * fld.array_count, allocator, instructions)
        allocator.free_temp(dst_sub)
        return
      end

      packed = layout.is_packed || ((fld.byte_offset % ::Math.max(fld.prim_kind.natural_align, 1)) != 0)
      store_mode = case fld.prim_kind
                   when CAbiPrimKind::Bool, CAbiPrimKind::UInt8, CAbiPrimKind::Int8
                     CAbiDispatchOp::STORE_U8
                   when CAbiPrimKind::UInt16, CAbiPrimKind::Int16
                     packed ? CAbiDispatchOp::STORE_U16_PACKED : CAbiDispatchOp::STORE_U16_ALIGNED
                   when CAbiPrimKind::Float64
                     packed ? CAbiDispatchOp::STORE_F64_PACKED : CAbiDispatchOp::STORE_F64_ALIGNED
                   else
                     packed ? CAbiDispatchOp::STORE_U32_PACKED : CAbiDispatchOp::STORE_U32_ALIGNED
                   end
      dummy = emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_STORE, [base_ptr_reg, fld.byte_offset, val_reg, store_mode] of (UInt8 | Int32), allocator, instructions)
      allocator.free_temp(dummy)
    end

    # Resolves `ptr.value` or `ptr[idx]` on `Pointer(CStruct)` to `{layout, in_place_addr_reg}` so
    # `ptr.value.field` / `ptr.value.field = v` / `ptr[i].field` / `ptr[i].field = v` mutate in place!
    private def try_compile_c_record_address_expr(
      expr : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : Tuple(CAbiRecordLayout, UInt8, Bool)?
      if expr.is_a?(Crystal::Call) && expr.name == "value" && expr.args.empty? && (p_obj = expr.obj)
        pt = infer_expr_type(p_obj)
        if pt && pt.starts_with?("Pointer(")
          elem_t = raw_container_elem_type(pt)
          if rec = resolve_c_record(elem_t)
            ptr_r = compile_node(p_obj, allocator, instructions, fn)
            return {rec, ptr_r, true}
          end
        end
      elsif expr.is_a?(Crystal::Call) && expr.name == "[]" && expr.args.size == 1 && (p_obj = expr.obj)
        pt = infer_expr_type(p_obj)
        if pt && pt.starts_with?("Pointer(")
          elem_t = raw_container_elem_type(pt)
          if rec = resolve_c_record(elem_t)
            ptr_r = compile_node(p_obj, allocator, instructions, fn)
            idx_r = compile_node(expr.args[0], allocator, instructions, fn)
            addr_r = allocator.alloc_temp
            if rec.byte_size == 1
              instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, addr_r, ptr_r, idx_r)
            else
              st_r = emit_int32_const_reg(rec.byte_size, allocator, instructions)
              off_r = allocator.alloc_temp
              instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, off_r, idx_r, st_r)
              instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, addr_r, ptr_r, off_r)
              allocator.free_temp(st_r)
              allocator.free_temp(off_r)
            end
            allocator.free_temp(ptr_r)
            allocator.free_temp(idx_r)
            return {rec, addr_r, true}
          end
        end
      end

      rt = infer_expr_type(expr)
      if rec = resolve_c_record(rt)
        base_r = compile_node(expr, allocator, instructions, fn)
        return {rec, base_r, false}
      end
      nil
    end

    # Marshal an argument expression for a C-ABI `fun` parameter.
    private def compile_c_abi_arg(
      arg_expr : Crystal::ASTNode,
      param_type : String,
      param_kind : CAbiPrimKind,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      case param_kind
      when CAbiPrimKind::Float32, CAbiPrimKind::Float64
        compile_gl_float32_arg(arg_expr, allocator, instructions, fn)
      when CAbiPrimKind::Pointer, CAbiPrimKind::CString
        if arg_expr.is_a?(Crystal::Out) && arg_expr.exp.is_a?(Crystal::Var)
          vname = arg_expr.exp.as(Crystal::Var).name
          elem_t = (param_type.starts_with?("Pointer(") ? raw_container_elem_type(param_type) : nil) || "Int32"
          if rec = resolve_c_record(elem_t)
            @var_types[vname] = rec.full_name
            alloc_bytes = ::Math.max(rec.byte_size, 16)
            sz_r = emit_int32_const_reg(alloc_bytes, allocator, instructions)
            buf_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(buf_r, sz_r, c_record_malloc_op(rec)))
            allocator.free_temp(sz_r)
            local_reg = allocator.allocate_local(vname)
            if @boxed_vars.includes?(vname)
              if @allocated_boxes.includes?(vname)
                zero_r = emit_int32_const_reg(0, allocator, instructions)
                dummy = emit_native_call(NativeId::PointerSet, [local_reg, zero_r, buf_r], allocator, instructions)
                allocator.free_temp(zero_r)
                allocator.free_temp(dummy)
              else
                emit_native_call(NativeId::BoxNew, [buf_r], allocator, instructions, local_reg)
                @allocated_boxes << vname
              end
            else
              instructions << Instruction.encode_abc(Opcode::Move, local_reg, buf_r, 0_u8)
            end
            return buf_r
          else
            @var_types[vname] = normalize_type_name(elem_t)
            ensure_var_boxed_in_frame(vname, allocator, instructions)
            box_reg = allocator.get_local(vname).not_nil!
            out_ptr_r = allocator.alloc_temp
            instructions << Instruction.encode_abc(Opcode::Move, out_ptr_r, box_reg, 0_u8)
            return out_ptr_r
          end
        end
        arg_t = infer_expr_type(arg_expr)
        if arg_expr.is_a?(Crystal::NilLiteral) || arg_t == "Nil"
          return emit_int32_const_reg(0, allocator, instructions)
        elsif arg_t == "Bytes" || arg_t.try(&.starts_with?("Slice")) == true
          return compile_sector_buffer_ptr(arg_expr, allocator, instructions, fn)
        end
        compile_node(arg_expr, allocator, instructions, fn)
      when CAbiPrimKind::ProcPtr
        arg_t = infer_expr_type(arg_expr)
        if arg_expr.is_a?(Crystal::NilLiteral) || arg_t == "Nil"
          return emit_int32_const_reg(0, allocator, instructions)
        end
        val_r = compile_node(arg_expr, allocator, instructions, fn)
        if arg_expr.is_a?(Crystal::ProcLiteral) || arg_expr.is_a?(Crystal::ProcPointer) ||
           (arg_t && (arg_t == "Proc" || arg_t.starts_with?("Proc(")))
          sig_idx = parse_proc_type_c_sig(param_type)
          ptr_r = emit_c_abi_dispatch(CAbiDispatchOp::PROC_TO_C_PTR, [val_r, sig_idx] of (UInt8 | Int32), allocator, instructions)
          allocator.free_temp(val_r)
          ptr_r
        else
          val_r
        end
      else
        arg_t = infer_expr_type(arg_expr)
        if is_float_type?(arg_t) && (param_kind == CAbiPrimKind::Int32 || param_kind == CAbiPrimKind::UInt32 ||
           param_kind == CAbiPrimKind::Int16 || param_kind == CAbiPrimKind::UInt16 ||
           param_kind == CAbiPrimKind::Int8 || param_kind == CAbiPrimKind::UInt8)
          compile_2d_int32_arg(arg_expr, allocator, instructions, fn)
        else
          compile_node(arg_expr, allocator, instructions, fn)
        end
      end
    end

    # Compiles C-ABI calls:
    #   1. `LibName.fun_name(args...)` / `LibName.ext_var` / `LibName.ext_var = v`
    #   2. `LibName::CStruct.new(...)`
    #   3. `c_struct.field`, `c_struct.field = v`, `c_struct.to_unsafe`, `ptr.value.field`, `ptr.value.field = v`
    #   4. `Proc#pointer`, `Proc#closure_data`, `Proc#c_fun?`, `Proc(T..., R).new(fn_ptr, closure_ptr)`
    private def compile_c_abi_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      clean_obj = obj_str.gsub(/^::/, "")

      # 1. FixedPoint hardware intrinsics: `FixedPoint.mul16(a, b)` & `FixedPoint.div16(a, b)`
      if (clean_obj == "FixedPoint" || clean_obj == "Citrine::FixedPoint") && (node.name == "mul16" || node.name == "div16") && node.args.size == 2
        a_r = compile_node(node.args[0], allocator, instructions, fn)
        b_r = compile_node(node.args[1], allocator, instructions, fn)
        op_sel = node.name == "mul16" ? CAbiDispatchOp::FIXED_MUL16 : CAbiDispatchOp::FIXED_DIV16
        emit_c_abi_dispatch(op_sel, [a_r, b_r], allocator, instructions, dest)
        allocator.free_temp(a_r)
        allocator.free_temp(b_r)
        return dest
      end

      # 1b. SPU2 hardware ADPCM encoder intrinsic: `Citrine::Audio.encode_adpcm_blocks(...)`
      if (clean_obj == "Audio" || clean_obj == "Citrine::Audio" || clean_obj == "Citrine") &&
         node.name == "encode_adpcm_blocks" && node.args.size == 6
        arg_regs = node.args.map { |a| compile_sector_buffer_ptr(a, allocator, instructions, fn) }
        emit_c_abi_dispatch(CAbiDispatchOp::ENCODE_ADPCM_BLOCKS, arg_regs, allocator, instructions, dest)
        arg_regs.each { |r| allocator.free_temp(r) }
        return dest
      end

      # 2. C struct / union constructor: `LibFoo::Bar.new(...)`
      if node.name == "new" && !clean_obj.empty?
        if rec = resolve_c_record(clean_obj)
          return compile_c_record_constructor(rec, node, allocator, instructions, fn, dest)
        end
      end

      # 3. `Proc(T..., R).new(c_fn_ptr : Void*, closure_data : Void* = Pointer(Void).null)` (including `alias Actionf = Proc(...)`)
      resolved_proc_obj = !clean_obj.empty? ? resolve_c_type_name_str(clean_obj, @current_namespace || "", @program) : ""
      eff_proc_obj = (clean_obj == "Proc" || clean_obj.starts_with?("Proc(")) ? clean_obj : (
        (resolved_proc_obj == "Proc" || resolved_proc_obj.starts_with?("Proc(")) ? resolved_proc_obj : ""
      )
      if node.name == "new" && !eff_proc_obj.empty? &&
         (node.args.size == 1 || node.args.size == 2) && node.block.nil?
        fn_ptr_r = compile_node(node.args[0], allocator, instructions, fn)
        clos_r = node.args.size == 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
        sig_idx = parse_proc_type_c_sig(eff_proc_obj)
        # Represent raw C function pointer Proc as a 3-field Proc object with `fn_idx = -1 - sig_idx`, `env = fn_ptr`, `arity = argc`
        arity = (eff_proc_obj.starts_with?("Proc(") ? ::Math.max(split_top_level_type_args(eff_proc_obj[5...-1]).size - 1, 0) : 0)
        seq_new = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_load_int(seq_new, -1 - sig_idx)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_new + 1).to_u8, fn_ptr_r, 0_u8)
        instructions << Instruction.encode_load_int((seq_new + 2).to_u8, arity)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ProcNew))
        allocator.free_temp(fn_ptr_r)
        allocator.free_temp(clos_r)
        3.times { |i| allocator.free_temp((seq_new + i).to_u8) }
        return dest
      end

      # 4. `Proc#pointer` and `Proc#closure_data`
      if node.obj && node.args.empty? && (node.name == "pointer" || node.name == "closure_data")
        recv_t = infer_expr_type(node.obj)
        if (recv_t && (recv_t == "Proc" || recv_t.starts_with?("Proc("))) ||
           node.obj.is_a?(Crystal::ProcLiteral) || node.obj.is_a?(Crystal::ProcPointer)
          proc_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          if node.name == "closure_data"
            f_r = emit_int32_const_reg(2, allocator, instructions)
            emit_native_call(NativeId::ObjectGetField, [proc_r, f_r], allocator, instructions, dest)
            allocator.free_temp(f_r)
          else
            sig_idx = parse_proc_type_c_sig(recv_t)
            emit_c_abi_dispatch(CAbiDispatchOp::PROC_TO_C_PTR, [proc_r, sig_idx] of (UInt8 | Int32), allocator, instructions, dest)
          end
          allocator.free_temp(proc_r)
          return dest
        end
      end

      # 5. External C `lib` function call or external C global variable read/write
      if !clean_obj.empty?
        if imp = @c_import_map["#{clean_obj}.#{node.name}"]?
          if !imp.variadic && node.args.size != imp.param_types.size
            compile_error(
              "Wrong number of arguments for '#{imp.lib_name}.#{imp.crystal_name}' (given #{node.args.size}, expected #{imp.param_types.size})",
              node
            )
          elsif imp.variadic && node.args.size < imp.param_types.size
            compile_error(
              "Wrong number of arguments for variadic '#{imp.lib_name}.#{imp.crystal_name}' (given #{node.args.size}, expected at least #{imp.param_types.size})",
              node
            )
          end

          has_byval_struct = (imp.return_kind == CAbiPrimKind::CStructVal) || imp.param_kinds.any?(&.== CAbiPrimKind::CStructVal)
          arg_regs = [] of UInt8
          call_kinds = [] of CAbiPrimKind
          sret_reg : UInt8? = nil
          word_cursor = 0

          # On MIPS O32, ALL aggregate return values (structs & unions of any size) use a hidden `sret` pointer in `$a0`!
          if imp.return_kind == CAbiPrimKind::CStructVal
            ret_rec = resolve_c_record(imp.return_type, imp.lib_name)
            alloc_sz = ::Math.max(ret_rec ? ret_rec.byte_size : 16, 16)
            sz_r = emit_int32_const_reg(alloc_sz, allocator, instructions)
            sr = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sr, sz_r, c_record_malloc_op(ret_rec)))
            allocator.free_temp(sz_r)
            sret_reg = sr
            arg_regs << sr
            call_kinds << CAbiPrimKind::Pointer
            word_cursor += 1
          end

          node.args.each_with_index do |arg_expr, idx|
            ptype = idx < imp.param_types.size ? imp.param_types[idx] : (infer_expr_type(arg_expr) || "Int32")
            pk = if idx < imp.param_types.size
                   imp.param_kinds[idx]
                 else
                   vk = classify_c_abi_type(ptype, imp.lib_name)
                   # C variadic default argument promotion: float -> double (64-bit IEEE-754 pair in MIPS O32)
                   (vk == CAbiPrimKind::Float32) ? CAbiPrimKind::Float64 : vk
                 end

            if pk == CAbiPrimKind::CStructVal
              arg_rec = resolve_c_record(ptype, imp.lib_name)
              struct_ptr_r = compile_node(arg_expr, allocator, instructions, fn)
              if arg_rec && arg_rec.alignment >= 8 && (word_cursor & 1) == 1
                arg_regs << emit_int32_const_reg(0, allocator, instructions)
                call_kinds << CAbiPrimKind::Int32
                word_cursor += 1
              end
              bsz = arg_rec ? ::Math.max(arg_rec.byte_size, 1) : 4
              n_words = (bsz + 3) // 4
              is_pk = arg_rec ? arg_rec.is_packed : false
              n_words.times do |wi|
                byte_off = wi * 4
                rem = bsz - byte_off
                w_r = if rem >= 4
                        ld_m = is_pk ? CAbiDispatchOp::LOAD_U32_PACKED : CAbiDispatchOp::LOAD_U32_ALIGNED
                        emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_LOAD, [struct_ptr_r, byte_off, ld_m] of (UInt8 | Int32), allocator, instructions)
                      else
                        acc_w = emit_int32_const_reg(0, allocator, instructions)
                        rem.times do |bi|
                          b_r = emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_LOAD, [struct_ptr_r, byte_off + bi, CAbiDispatchOp::LOAD_U8] of (UInt8 | Int32), allocator, instructions)
                          if bi > 0
                            sh_r = emit_int32_const_reg(bi * 8, allocator, instructions)
                            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, b_r, b_r, sh_r)
                            allocator.free_temp(sh_r)
                          end
                          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, acc_w, acc_w, b_r)
                          allocator.free_temp(b_r)
                        end
                        acc_w
                      end
                arg_regs << w_r
                call_kinds << CAbiPrimKind::UInt32
                word_cursor += 1
              end
              allocator.free_temp(struct_ptr_r)
            else
              if pk == CAbiPrimKind::Float64 || pk == CAbiPrimKind::Int64 || pk == CAbiPrimKind::UInt64
                word_cursor = (word_cursor + 1) & ~1
                word_cursor += 2
              else
                word_cursor += 1
              end
              call_kinds << pk
              arg_regs << compile_c_abi_arg(arg_expr, ptype, pk, allocator, instructions, fn)
            end
          end

          eff_ret_kind = (imp.return_kind == CAbiPrimKind::CStructVal) ? CAbiPrimKind::Void : imp.return_kind
          eff_import_idx = if imp.variadic || has_byval_struct
                             resolve_lowered_call_import_idx(imp, call_kinds, eff_ret_kind)
                           else
                             imp.import_idx
                           end
          raw_dst = (imp.return_kind == CAbiPrimKind::ProcPtr || !sret_reg.nil?) ? allocator.alloc_temp : dest
          emit_c_abi_dispatch(eff_import_idx, arg_regs, allocator, instructions, raw_dst)
          arg_regs.each { |r| allocator.free_temp(r) unless r == sret_reg }

          if sr = sret_reg
            instructions << Instruction.encode_abc(Opcode::Move, dest, sr, 0_u8)
            allocator.free_temp(raw_dst)
            allocator.free_temp(sr)
          elsif imp.return_kind == CAbiPrimKind::Bool
            z_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, dest, z_r)
            allocator.free_temp(z_r)
          elsif imp.return_kind == CAbiPrimKind::ProcPtr
            wrap_raw_c_fn_ptr_as_proc(raw_dst, imp.return_type, allocator, instructions, dest)
            allocator.free_temp(raw_dst)
          end
          return dest
        end

        raw_vname = node.name.ends_with?("=") ? node.name[0...-1] : node.name
        if ext_idx = @c_extern_var_map["#{clean_obj}.#{raw_vname}"]?
          _, _, _, v_kind = @c_extern_vars[ext_idx]
          addr_r = emit_c_abi_dispatch(CAbiDispatchOp::EXTERN_VAR_ADDR, [ext_idx] of (UInt8 | Int32), allocator, instructions)

          if node.name.ends_with?("=") && node.args.size == 1
            val_r = (v_kind == CAbiPrimKind::Float32 || v_kind == CAbiPrimKind::Float64) ? compile_gl_float32_arg(node.args[0], allocator, instructions, fn) : compile_node(node.args[0], allocator, instructions, fn)
            st_mode = case v_kind
                      when CAbiPrimKind::Bool, CAbiPrimKind::Int8, CAbiPrimKind::UInt8 then CAbiDispatchOp::STORE_U8
                      when CAbiPrimKind::Int16, CAbiPrimKind::UInt16                   then CAbiDispatchOp::STORE_U16_ALIGNED
                      when CAbiPrimKind::Float64                                       then CAbiDispatchOp::STORE_F64_ALIGNED
                      else                                                                  CAbiDispatchOp::STORE_U32_ALIGNED
                      end
            emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_STORE, [addr_r, 0, val_r, st_mode] of (UInt8 | Int32), allocator, instructions, dest)
            allocator.free_temp(addr_r)
            allocator.free_temp(val_r)
            return dest
          elsif node.args.empty?
            ld_mode = case v_kind
                      when CAbiPrimKind::Bool, CAbiPrimKind::UInt8 then CAbiDispatchOp::LOAD_U8
                      when CAbiPrimKind::Int8                      then CAbiDispatchOp::LOAD_I8
                      when CAbiPrimKind::UInt16                    then CAbiDispatchOp::LOAD_U16_ALIGNED
                      when CAbiPrimKind::Int16                     then CAbiDispatchOp::LOAD_I16_ALIGNED
                      when CAbiPrimKind::Float64                   then CAbiDispatchOp::LOAD_F64_ALIGNED
                      else                                              CAbiDispatchOp::LOAD_U32_ALIGNED
                      end
            emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_LOAD, [addr_r, 0, ld_mode] of (UInt8 | Int32), allocator, instructions, dest)
            allocator.free_temp(addr_r)
            return dest
          end
          allocator.free_temp(addr_r)
        end
      end

      # 6. C struct / union field read, field write, `#to_unsafe`, and in-place `ptr.value.field` / `ptr[i].field`
      if recv_node = node.obj
        if node.name == "to_unsafe" && node.args.empty? && is_c_record_type?(infer_expr_type(recv_node))
          src_r = compile_node(recv_node, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, src_r, 0_u8)
          allocator.free_temp(src_r)
          return dest
        end

        is_setter = node.name.ends_with?("=") && node.name != "==" && node.name != "!=" &&
                    node.name != "<=" && node.name != ">=" && node.name != "[]=" && node.args.size == 1
        is_getter = !is_setter && node.args.empty?

        if is_setter || is_getter
          fname = is_setter ? node.name[0...-1] : node.name
          if tup = try_compile_c_record_address_expr(recv_node, allocator, instructions, fn)
            rec_layout, base_r, _ = tup
            if fld = rec_layout.field_map[fname]?
              if is_setter
                val_r = compile_c_field_rhs(fld, node.args[0], allocator, instructions, fn)
                emit_c_record_field_store(rec_layout, fld, base_r, val_r, allocator, instructions)
                instructions << Instruction.encode_abc(Opcode::Move, dest, val_r, 0_u8)
                allocator.free_temp(val_r)
                allocator.free_temp(base_r)
                return dest
              else
                emit_c_record_field_load(rec_layout, fld, base_r, allocator, instructions, dest)
                allocator.free_temp(base_r)
                return dest
              end
            end
            allocator.free_temp(base_r)
          end
        end
      end

      nil
    end

    # Specializes a variadic or by-value-struct `CAbiFunImport` with exact lowered MIPS O32 parameter kinds.
    private def resolve_lowered_call_import_idx(
      base_imp : CAbiFunImport,
      call_kinds : Array(CAbiPrimKind),
      eff_ret_kind : CAbiPrimKind = base_imp.return_kind,
    ) : Int32
      key = "__low$#{base_imp.c_symbol}$#{base_imp.variadic ? 1 : 0}$#{eff_ret_kind.code}$#{call_kinds.map(&.code).join(",")}"
      if existing = @c_import_map[key]?
        return existing.import_idx
      end
      idx = @c_imports.size
      spec_imp = CAbiFunImport.new(
        import_idx: idx,
        lib_name: base_imp.lib_name,
        crystal_name: base_imp.crystal_name,
        c_symbol: base_imp.c_symbol,
        param_types: call_kinds.map(&.code),
        param_kinds: call_kinds,
        return_type: eff_ret_kind.code,
        return_kind: eff_ret_kind,
        variadic: base_imp.variadic
      )
      @c_imports << spec_imp
      @c_import_map[key] = spec_imp
      idx
    end

    # Wraps a non-null 32-bit C function pointer into a callable Citrine `Proc` (`fn_idx = -1 - sig_idx`, `env = raw_ptr`).
    private def wrap_raw_c_fn_ptr_as_proc(
      raw_ptr_reg : UInt8,
      proc_type_str : String,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      dest : UInt8,
    )
      sig_idx = parse_proc_type_c_sig(proc_type_str)
      arity = (proc_type_str.starts_with?("Proc(") ? ::Math.max(split_top_level_type_args(proc_type_str[5...-1]).size - 1, 0) : 0)
      instructions << Instruction.encode_load_int(dest, 0)
      j_null = instructions.size
      instructions << Instruction.encode_jump_if_false(raw_ptr_reg, 0_i16)
      seq_new = allocator.alloc_contiguous(3)
      instructions << Instruction.encode_load_int(seq_new, -1 - sig_idx)
      instructions << Instruction.encode_abc(Opcode::Move, (seq_new + 1).to_u8, raw_ptr_reg, 0_u8)
      instructions << Instruction.encode_load_int((seq_new + 2).to_u8, arity)
      instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ProcNew))
      3.times { |i| allocator.free_temp((seq_new + i).to_u8) }
      instructions[j_null] = Instruction.encode_jump_if_false(raw_ptr_reg, (instructions.size - j_null - 1).to_i16)
    end
  end
end
