require "compiler/crystal/syntax"
require "./types"
require "./native_call_helpers"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_node(
      node : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      record_location(node, instructions.size, fn.name)

      case node
      when Crystal::Asm
        compile_asm_node(node, allocator, instructions)
      when Crystal::Expressions
        last_reg = 0_u8
        node.expressions.each_with_index do |child, idx|
          reg = compile_node(child, allocator, instructions, fn)
          if idx == node.expressions.size - 1
            last_reg = reg
          else
            allocator.free_temp(reg)
          end
        end
        last_reg
      when Crystal::Assign
        compile_assign_node(node, allocator, instructions, fn)
      when Crystal::OpAssign
        if (tcall = node.target).is_a?(Crystal::Call) && tcall.name != "[]" && tcall.args.empty? &&
           (icall = tcall.obj).is_a?(Crystal::Call) && icall.name == "[]" && icall.obj && icall.args.size == 1 &&
           is_struct_type_name?(infer_expr_type(icall))
          return compile_indexed_struct_field_write(icall, tcall.name, node.value, node.op, allocator, instructions, fn)
        end
        call = Crystal::Call.new(node.target, node.op, node.value)
        assign = Crystal::Assign.new(node.target, call)
        compile_node(assign, allocator, instructions, fn)
      when Crystal::MultiAssign
        compile_multi_assign_node(node, allocator, instructions, fn)
      when Crystal::Var
        name = node.name
        if @boxed_vars.includes?(name)
          ensure_var_boxed_in_frame(name, allocator, instructions)
          box_reg = allocator.get_local(name).not_nil!
          emit_native_call(NativeId::BoxUnbox, [box_reg], allocator, instructions)
        elsif reg = allocator.get_local(name)
          reg
        else
          reg = allocator.allocate_local(name)
          instructions << Instruction.encode_load_nil(reg)
          reg
        end
      when Crystal::NumberLiteral, Crystal::StringLiteral, Crystal::CharLiteral,
           Crystal::SymbolLiteral, Crystal::BoolLiteral, Crystal::NilLiteral, Crystal::RegexLiteral
        compile_scalar_literal_node(node, allocator, instructions)
      when Crystal::StringInterpolation
        compile_string_interpolation(node, allocator, instructions, fn)
      when Crystal::And, Crystal::Or, Crystal::Not, Crystal::If, Crystal::Unless, Crystal::While, Crystal::Until
        compile_branch_or_loop_node(node, allocator, instructions, fn)
      when Crystal::Break, Crystal::Next, Crystal::Return, Crystal::Yield
        compile_jump_or_yield_node(node, allocator, instructions, fn)
      when Crystal::Call
        compile_call(node, allocator, instructions, fn)
      when Crystal::Path
        compile_path_node(node, allocator, instructions)
      when Crystal::InstanceVar
        dest = allocator.alloc_temp
        if (cls = @current_class) && (self_reg = @current_self_reg)
          f_idx = cls.field_index(node.name)
          f_reg = emit_int32_const_reg(f_idx, allocator, instructions)
          emit_native_call(NativeId::ObjectGetField, [self_reg, f_reg], allocator, instructions, dest)
          allocator.free_temp(f_reg)
        else
          instructions << Instruction.encode_load_nil(dest)
        end
        dest
      when Crystal::ClassVar
        raw_scope = @current_class.try(&.name) || @current_namespace || fn.name.split("#").first.split(".").first
        scope = raw_scope.split("::").last
        emit_bss_slot_read("#{scope}::#{node.name}", allocator, instructions)
      when Crystal::Global
        emit_bss_slot_read("$global::#{node.name}", allocator, instructions)
      when Crystal::Self
        dest = allocator.alloc_temp
        if self_reg = @current_self_reg
          instructions << Instruction.encode_abc(Opcode::Move, dest, self_reg, 0_u8)
        else
          instructions << Instruction.encode_load_nil(dest)
        end
        dest
      when Crystal::ArrayLiteral, Crystal::TupleLiteral, Crystal::HashLiteral, Crystal::NamedTupleLiteral, Crystal::RangeLiteral
        compile_collection_literal_node(node, allocator, instructions, fn)
      when Crystal::IsA, Crystal::Cast, Crystal::NilableCast, Crystal::RespondsTo
        compile_type_reflection_node(node, allocator, instructions, fn)
      when Crystal::TypeDeclaration
        target_name = node.var.to_s
        decl_t = normalize_type_name(node.declared_type.to_s)
        @var_types[target_name] = decl_t
        if val = node.value
          compile_node(Crystal::Assign.new(node.var, val), allocator, instructions, fn)
        else
          local_reg = allocator.allocate_local(target_name)
          if is_nilable_int_type?(decl_t)
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, local_reg, 0x8000_u16)
          else
            instructions << Instruction.encode_load_nil(local_reg)
          end
          local_reg
        end
      when Crystal::UninitializedVar
        target_name = node.var.to_s
        raw_decl_s = node.declared_type.to_s
        resolved_c_t = resolve_c_type_string(node.declared_type, @current_namespace || "", @program)
        decl_t = normalize_type_name(raw_decl_s)
        @var_types[target_name] = decl_t
        local_reg = allocator.allocate_local(target_name)
        if rec = resolve_c_record(resolved_c_t) || resolve_c_record(decl_t)
          @var_types[target_name] = rec.full_name
          alloc_bytes = ::Math.max(rec.byte_size, 16)
          sz_r = emit_int32_const_reg(alloc_bytes, allocator, instructions)
          val_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(val_r, sz_r, NativeId::PointerMallocAtomic))
          allocator.free_temp(sz_r)
          if @boxed_vars.includes?(target_name)
            emit_native_call(NativeId::BoxNew, [val_r], allocator, instructions, local_reg)
            @allocated_boxes << target_name
            allocator.free_temp(val_r)
          else
            instructions << Instruction.encode_abc(Opcode::Move, local_reg, val_r, 0_u8)
            allocator.free_temp(val_r)
          end
        elsif resolved_c_t.starts_with?("StaticArray(") && resolved_c_t.ends_with?(")")
          targs = split_top_level_type_args(resolved_c_t[12...-1])
          elem_t = targs[0]? || "UInt8"
          cnt = (targs[1]?.try(&.to_i32?) || 1).clamp(1, 1_048_576)
          elem_sz = pointer_element_stride("Pointer(#{elem_t})")
          @var_types[target_name] = "Pointer(#{elem_t})"
          sz_r = emit_int32_const_reg(::Math.max(elem_sz * cnt, 16), allocator, instructions)
          val_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(val_r, sz_r, NativeId::PointerMallocAtomic))
          allocator.free_temp(sz_r)
          if @boxed_vars.includes?(target_name)
            emit_native_call(NativeId::BoxNew, [val_r], allocator, instructions, local_reg)
            @allocated_boxes << target_name
            allocator.free_temp(val_r)
          else
            instructions << Instruction.encode_abc(Opcode::Move, local_reg, val_r, 0_u8)
            allocator.free_temp(val_r)
          end
        else
          instructions << Instruction.encode_load_nil(local_reg)
        end
        local_reg
      when Crystal::Case
        compile_case(node, allocator, instructions, fn)
      when Crystal::Select
        compile_select(node, allocator, instructions, fn)
      when Crystal::ExceptionHandler
        compile_exception_handler(node, allocator, instructions, fn)
      when Crystal::ProcLiteral
        compile_proc_literal(node, allocator, instructions, fn)
      when Crystal::ProcPointer
        compile_proc_pointer(node, allocator, instructions, fn)
      when Crystal::SizeOf
        emit_int32_const_reg(compute_static_sizeof(node.exp, false), allocator, instructions)
      when Crystal::InstanceSizeOf
        emit_int32_const_reg(compute_static_sizeof(node.exp, true), allocator, instructions)
      when Crystal::AlignOf
        emit_int32_const_reg(compute_static_alignof(node.exp, false), allocator, instructions)
      when Crystal::InstanceAlignOf
        emit_int32_const_reg(compute_static_alignof(node.exp, true), allocator, instructions)
      when Crystal::OffsetOf
        emit_int32_const_reg(compute_static_offsetof(node), allocator, instructions)
      when Crystal::TypeOf
        tid = resolve_type_id(infer_typeof_string(node)) || 0_u32
        emit_int32_const_reg(tid.to_i32, allocator, instructions)
      when Crystal::MagicConstant
        compile_node(node.expand_node(node.location, node.end_location), allocator, instructions, fn)
      when Crystal::ReadInstanceVar
        recv_r = compile_node(node.obj, allocator, instructions, fn)
        rt = infer_expr_type(node.obj)
        cls = rt ? (@classes[rt]? || @classes[rt.split("::").last]?) : nil
        dest = allocator.alloc_temp
        if cls && (f_idx = cls.fields[node.name.gsub(/^@/, "")]?)
          f_reg = emit_int32_const_reg(f_idx, allocator, instructions)
          emit_native_call(NativeId::ObjectGetField, [recv_r, f_reg], allocator, instructions, dest)
          allocator.free_temp(f_reg)
        else
          instructions << Instruction.encode_load_nil(dest)
        end
        allocator.free_temp(recv_r)
        dest
      when Crystal::PointerOf
        compile_pointer_of(node, allocator, instructions, fn)
      when Crystal::Generic
        tid = resolve_type_id(normalize_type_name(node.to_s)) || 0_u32
        emit_int32_const_reg(tid.to_i32, allocator, instructions)
      when Crystal::VisibilityModifier
        compile_node(node.exp, allocator, instructions, fn)
      when Crystal::Nop, Crystal::Macro, Crystal::Def, Crystal::ClassDef, Crystal::ModuleDef, Crystal::EnumDef, Crystal::Alias,
           Crystal::Include, Crystal::Extend, Crystal::Annotation, Crystal::AnnotationDef, Crystal::Require,
           Crystal::LibDef, Crystal::FunDef, Crystal::CStructOrUnionDef, Crystal::TypeDef, Crystal::ExternalVar
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        dest
      else
        compile_error("Unsupported Crystal syntax node '#{node.class.name.split("::").last}'", node)
      end
    end

    private def emit_bss_slot_read(prop_key : String, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      prop_offset = @class_prop_offsets[prop_key] ||= @class_prop_offsets.size
      addr_val = @class_prop_base + (prop_offset.to_u32 * 4)
      addr_reg = emit_int32_const_reg(addr_val.to_i32!, allocator, instructions)
      idx_reg = emit_int32_const_reg(0, allocator, instructions)
      dest = emit_native_call(NativeId::PointerGet, [addr_reg, idx_reg], allocator, instructions)
      allocator.free_temp(addr_reg)
      allocator.free_temp(idx_reg)
      dest
    end

    private def emit_bss_slot_write(prop_key : String, val_reg : UInt8, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      prop_offset = @class_prop_offsets[prop_key] ||= @class_prop_offsets.size
      addr_val = @class_prop_base + (prop_offset.to_u32 * 4)
      addr_reg = emit_int32_const_reg(addr_val.to_i32!, allocator, instructions)
      idx_reg = emit_int32_const_reg(0, allocator, instructions)
      dummy = emit_native_call(NativeId::PointerSet, [addr_reg, idx_reg, val_reg], allocator, instructions)
      allocator.free_temp(addr_reg)
      allocator.free_temp(idx_reg)
      allocator.free_temp(dummy)
      val_reg
    end

    private def compile_asm_node(node : Crystal::Asm, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      dest = allocator.alloc_temp
      assembled_words = begin
        Citrine::MIPS::Assembler.assemble(node.text)
      rescue ex
        compile_error("Inline assembly syntax error: #{ex.message}", node)
      end

      if assembled_words.empty?
        instructions << Instruction.encode_load_int(dest, 0_u16)
      else
        assembled_words.each_with_index do |word, idx|
          const_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: word.to_i32!, uint_val: word))
          target_dest = (idx == assembled_words.size - 1) ? dest : 0_u8
          instructions << Instruction.encode_ab_imm(Opcode::InlineAsm, target_dest, const_idx.to_u16)
        end
      end
      dest
    end

    private def compile_scalar_literal_node(node : Crystal::ASTNode, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      case node
      when Crystal::NumberLiteral
        if node.kind == :i32 || node.kind == :i64 || node.kind == :u32 || node.kind == :u64 || !node.value.includes?(".")
          clean_str = node.value.gsub("_", "")
          is_unsigned_overflow = false
          v64 = if clean_str.starts_with?("0x") || clean_str.starts_with?("0X")
                  if u64 = clean_str[2..-1].to_u64?(16)
                    is_unsigned_overflow = u64 > 0xFFFF_FFFF_u64
                    u64.to_i64!
                  else
                    0_i64
                  end
                elsif i64 = clean_str.to_i64?
                  is_unsigned_overflow = i64 < -2_147_483_648_i64 || i64 > 4_294_967_295_i64
                  i64
                elsif u64 = clean_str.to_u64?
                  is_unsigned_overflow = u64 > 0xFFFF_FFFF_u64
                  u64.to_i64!
                else
                  0_i64
                end
          if is_unsigned_overflow
            loc_s = node.location.try { |l| " (#{l.filename || @filename}:#{l.line_number})" } || ""
            warn_msg = "[Citrine Warning] 64-bit integer literal '#{node.value}'#{loc_s} exceeds 32-bit Citrine-32 register range and will be truncated."
            @diagnostics << warn_msg
            STDERR.puts warn_msg
          end
          if v64 >= -32768 && v64 <= 32767
            dest = allocator.alloc_temp
            instructions << Instruction.encode_load_int(dest, v64)
            dest
          else
            dest = allocator.alloc_temp
            const_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: v64.to_i32!, uint_val: v64.to_u32!))
            instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
            dest
          end
        else
          dest = allocator.alloc_temp
          const_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: node.value.to_f32))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
          dest
        end
      when Crystal::StringLiteral
        emit_string_const_reg(node.value, allocator, instructions)
      when Crystal::SymbolLiteral
        emit_string_const_reg(node.value, allocator, instructions)
      when Crystal::CharLiteral
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_int(dest, node.value.ord.to_i32)
        dest
      when Crystal::BoolLiteral
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_bool(dest, node.value)
        dest
      when Crystal::RegexLiteral
        pat_str = node.value.is_a?(Crystal::StringLiteral) ? node.value.as(Crystal::StringLiteral).value : node.value.to_s
        pat_reg = emit_string_const_reg(pat_str, allocator, instructions)
        dest = emit_native_call(NativeId::RegexNew, [pat_reg], allocator, instructions)
        allocator.free_temp(pat_reg)
        dest
      else
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        dest
      end
    end

    private def compile_path_node(node : Crystal::Path, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      if node.names.size == 1 && (local_reg = allocator.get_local(node.names.first))
        if @boxed_vars.includes?(node.names.first)
          return emit_native_call(NativeId::BoxUnbox, [local_reg], allocator, instructions)
        else
          dest = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, dest, local_reg, 0_u8)
          return dest
        end
      end

      dest = allocator.alloc_temp
      val = resolve_constant_path(node)
      if val.type == ConstType::Int32 && val.int_val >= -32768 && val.int_val <= 32767
        instructions << Instruction.encode_load_int(dest, val.int_val)
      else
        const_idx = add_constant(val)
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
      end
      dest
    end

    private def is_struct_type_name?(val_type : String?) : Bool
      resolve_class_info(val_type).try(&.is_struct) == true
    end

    private def is_fresh_c_record_expr?(rhs : Crystal::ASTNode) : Bool
      return false unless rhs.is_a?(Crystal::Call)
      return true if rhs.name == "new"
      if r_obj = rhs.obj
        clean_o = r_obj.to_s.strip.gsub(/^::/, "")
        if imp = @c_import_map["#{clean_o}.#{rhs.name}"]?
          return imp.return_kind == CAbiPrimKind::CStructVal
        end
      end
      false
    end

    private def should_copy_struct_rhs?(rhs : Crystal::ASTNode, val_type : String?) : Bool
      return false unless is_struct_type_name?(val_type)
      if rhs.is_a?(Crystal::Call) && (rhs.name == "new" || rhs.name == "[]" || rhs.name == "+" || rhs.name == "-" || rhs.name == "*" || rhs.name == "/" || rhs.name == "cross")
        return false
      end
      true
    end

    # Compiles `arr[idx].field = val` and `arr[idx].field op= val` on `Array(Struct)` with single evaluation
    # and zero-heap-byte in-place `ArraySet` writeback into the existing heap struct slot.
    private def compile_indexed_struct_field_write(
      icall : Crystal::Call,
      field_name : String,
      rhs_expr : Crystal::ASTNode,
      op : String?,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      uid = (@inline_counter += 1)
      av = Crystal::Var.new("__st_arr_#{uid}")
      iv = Crystal::Var.new("__st_idx_#{uid}")
      ev = Crystal::Var.new("__st_el_#{uid}")
      rv = Crystal::Var.new("__st_res_#{uid}")

      computed_rhs = if op_s = op
                       Crystal::Call.new(Crystal::Call.new(ev.clone, field_name), op_s, [rhs_expr.clone])
                     else
                       rhs_expr.clone
                     end

      seq = Crystal::Expressions.new([
        Crystal::Assign.new(av.clone, icall.obj.not_nil!.clone).as(Crystal::ASTNode),
        Crystal::Assign.new(iv.clone, icall.args[0].clone).as(Crystal::ASTNode),
        Crystal::Assign.new(ev.clone, Crystal::Call.new(av.clone, "[]", [iv.clone.as(Crystal::ASTNode)])).as(Crystal::ASTNode),
        Crystal::Assign.new(rv.clone, computed_rhs).as(Crystal::ASTNode),
        Crystal::Call.new(ev.clone, "#{field_name}=", [rv.clone.as(Crystal::ASTNode)]).as(Crystal::ASTNode),
        Crystal::Call.new(av.clone, "[]=", [iv.clone.as(Crystal::ASTNode), ev.clone.as(Crystal::ASTNode)]).as(Crystal::ASTNode),
        rv.clone.as(Crystal::ASTNode),
      ])
      compile_node(seq, allocator, instructions, fn)
    end

    private def compile_assign_node(node : Crystal::Assign, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction) : UInt8
      if node.target.is_a?(Crystal::InstanceVar) && (cls = @current_class) && (self_reg = @current_self_reg)
        if !cls.is_struct && (is_scratch_only_struct_expression?(node.value) || (!@allow_struct_escape && is_struct_expression?(node.value)))
          compile_error("Safety Error: Value struct '#{node.value}' cannot escape to persistent class field '#{node.target}'. Allocate as a class or convert to heap object.", node)
        end
        clean_ivar = node.target.to_s.gsub(/^@/, "")
        inf_ivar = infer_expr_type(node.value)
        if inf_ivar
          cls.field_types[clean_ivar] ||= inf_ivar
        end
        raw_val_reg = compile_node(node.value, allocator, instructions, fn)
        val_reg = if should_copy_struct_rhs?(node.value, inf_ivar || cls.field_types[clean_ivar]?)
                    cp = emit_native_call(NativeId::StructCopy, [raw_val_reg], allocator, instructions)
                    allocator.free_temp(raw_val_reg)
                    cp
                  elsif (c_rec_iv = resolve_c_record(inf_ivar || cls.field_types[clean_ivar]?)) && !is_fresh_c_record_expr?(node.value)
                    cp = emit_c_record_copy(c_rec_iv, raw_val_reg, allocator, instructions)
                    allocator.free_temp(raw_val_reg)
                    cp
                  else
                    raw_val_reg
                  end
        f_reg = emit_int32_const_reg(cls.field_index(node.target.to_s), allocator, instructions)
        ret_dest = emit_native_call(NativeId::ObjectSetField, [self_reg, f_reg, val_reg], allocator, instructions)
        allocator.free_temp(f_reg)
        allocator.free_temp(val_reg)
        return ret_dest
      end

      if node.target.is_a?(Crystal::ClassVar)
        if is_scratch_only_struct_expression?(node.value) || (!@allow_struct_escape && is_struct_expression?(node.value))
          compile_error("Safety Error: Value struct '#{node.value}' cannot escape to persistent class variable '#{node.target}'. Allocate as a class or convert to heap object.", node)
        end
        inf_cv = infer_expr_type(node.value)
        raw_val_reg = compile_node(node.value, allocator, instructions, fn)
        val_reg = if should_copy_struct_rhs?(node.value, inf_cv)
                    cp = emit_native_call(NativeId::StructCopy, [raw_val_reg], allocator, instructions)
                    allocator.free_temp(raw_val_reg)
                    cp
                  else
                    raw_val_reg
                  end
        cvar_name = node.target.to_s
        raw_scope = @current_class.try(&.name) || @current_namespace || fn.name.split("#").first.split(".").first
        scope = raw_scope.split("::").last
        prop_key = "#{scope}::#{cvar_name}"
        if inf_cv
          @class_var_types[prop_key] ||= inf_cv
          @class_var_types["#{raw_scope}::#{cvar_name}"] ||= inf_cv
        end
        return emit_bss_slot_write(prop_key, val_reg, allocator, instructions)
      end

      if node.target.is_a?(Crystal::Global)
        g_name = node.target.as(Crystal::Global).name
        if inf_g = infer_expr_type(node.value)
          @var_types[g_name] = inf_g
        end
        val_reg = compile_node(node.value, allocator, instructions, fn)
        return emit_bss_slot_write("$global::#{g_name}", val_reg, allocator, instructions)
      end

      if node.target.is_a?(Crystal::Call)
        target_call = node.target.as(Crystal::Call)
        if target_call.name != "[]" && target_call.args.empty? &&
           (icall = target_call.obj).is_a?(Crystal::Call) && icall.name == "[]" && icall.obj && icall.args.size == 1 &&
           is_struct_type_name?(infer_expr_type(icall))
          return compile_indexed_struct_field_write(icall, target_call.name, node.value, nil, allocator, instructions, fn)
        end
        set_call = if target_call.name == "[]"
                     Crystal::Call.new(target_call.obj, "[]=", target_call.args + [node.value])
                   else
                     Crystal::Call.new(target_call.obj, "#{target_call.name}=", [node.value])
                   end
        return compile_node(set_call, allocator, instructions, fn)
      end

      target_name = node.target.to_s
      if val_type = infer_expr_type(node.value)
        if prev = @var_types[target_name]?
          if prev != val_type
            if prev == "Nil"
              @var_types[target_name] = val_type.ends_with?("?") ? val_type : "#{val_type}?"
            elsif val_type == "Nil"
              @var_types[target_name] = prev.ends_with?("?") ? prev : "#{prev}?"
            else
              @var_types[target_name] = val_type
            end
          end
        else
          @var_types[target_name] = val_type
        end
      end

      val_reg = if (node.value.is_a?(Crystal::NilLiteral) || val_type == "Nil") && is_nilable_int_type?(@var_types[target_name]?)
                  nr = allocator.alloc_temp
                  instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, nr, 0x8000_u16)
                  nr
                else
                  compile_node(node.value, allocator, instructions, fn)
                end
      local_reg = allocator.allocate_local(target_name)

      eff_val_reg = if should_copy_struct_rhs?(node.value, val_type || @var_types[target_name]?)
                      copy_dest = emit_native_call(NativeId::StructCopy, [val_reg], allocator, instructions)
                      allocator.free_temp(val_reg)
                      copy_dest
                    elsif (c_rec = resolve_c_record(val_type || @var_types[target_name]?)) &&
                          !is_fresh_c_record_expr?(node.value)
                      copy_dest = emit_c_record_copy(c_rec, val_reg, allocator, instructions)
                      allocator.free_temp(val_reg)
                      copy_dest
                    else
                      val_reg
                    end

      if @boxed_vars.includes?(target_name)
        if @allocated_boxes.includes?(target_name)
          zero_r = emit_int32_const_reg(0, allocator, instructions)
          dummy_b = emit_native_call(NativeId::ObjectSetField, [local_reg, zero_r, eff_val_reg], allocator, instructions)
          allocator.free_temp(zero_r)
          allocator.free_temp(dummy_b)
        else
          emit_native_call(NativeId::BoxNew, [eff_val_reg], allocator, instructions, local_reg)
          @allocated_boxes << target_name
        end
        @source_map.record_register(fn.name, local_reg.to_i32, target_name)
        eff_val_reg
      else
        instructions << Instruction.encode_abc(Opcode::Move, local_reg, eff_val_reg, 0_u8)
        @source_map.record_register(fn.name, local_reg.to_i32, target_name)
        allocator.free_temp(eff_val_reg)
        local_reg
      end
    end

    private def compile_multi_assign_node(node : Crystal::MultiAssign, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction) : UInt8
      if node.values.size == 1
        rhs = node.values.first
        rhs_type = infer_expr_type(rhs)
        val_reg = compile_node(rhs, allocator, instructions, fn)
        node.targets.each_with_index do |target, i|
          idx_reg = emit_int32_const_reg(i, allocator, instructions)
          elem_reg = emit_native_call(NativeId::ArrayGet, [val_reg, idx_reg], allocator, instructions)
          allocator.free_temp(idx_reg)

          elem_type = tuple_or_array_elem_type(rhs_type, i)
          if rhs.is_a?(Crystal::TupleLiteral) || rhs.is_a?(Crystal::ArrayLiteral)
            elems = rhs.is_a?(Crystal::TupleLiteral) ? rhs.as(Crystal::TupleLiteral).elements : rhs.as(Crystal::ArrayLiteral).elements
            elem_type ||= infer_expr_type(elems[i]?)
          end
          assign_target_value(target, elem_reg, elem_type, allocator, instructions, fn)
          allocator.free_temp(elem_reg)
        end
        allocator.free_temp(val_reg)
      else
        val_types = node.values.map { |v| infer_expr_type(v) }
        temp_regs = node.values.map do |val|
          raw_r = compile_node(val, allocator, instructions, fn)
          tmp_r = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, tmp_r, raw_r, 0_u8)
          allocator.free_temp(raw_r)
          tmp_r
        end
        node.targets.each_with_index do |target, i|
          if t_reg = temp_regs[i]?
            assign_target_value(target, t_reg, val_types[i]?, allocator, instructions, fn)
          else
            nil_reg = allocator.alloc_temp
            instructions << Instruction.encode_load_nil(nil_reg)
            assign_target_value(target, nil_reg, "Nil", allocator, instructions, fn)
            allocator.free_temp(nil_reg)
          end
        end
        temp_regs.each { |r| allocator.free_temp(r) }
      end
      dest = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(dest)
      dest
    end

    private def with_narrowed_types(narrowings : Hash(String, String), &block : -> UInt8) : UInt8
      return yield if narrowings.empty?
      saved = Hash(String, String?).new
      narrowings.each { |k, v| saved[k] = @var_types[k]?; @var_types[k] = v }
      res = yield
      saved.each { |k, prev| prev ? (@var_types[k] = prev) : @var_types.delete(k) }
      res
    end

    # Emits a boolean truthiness check register for `val_reg` (special-casing `Int32?` sentinel `0x80000000` so `0` is truthy).
    private def emit_truthy_cond(
      val_reg : UInt8,
      expr_type : String?,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    ) : Tuple(UInt8, Bool)
      if is_nilable_int_type?(expr_type)
        sent_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, sent_r, 0x8000_u16)
        instructions << Instruction.encode_cmp(CompareSubOp::Ne, cond_r, val_reg, sent_r)
        allocator.free_temp(sent_r)
        {cond_r, true}
      else
        {val_reg, false}
      end
    end

    private def compile_branch_or_loop_node(node : Crystal::ASTNode, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction) : UInt8
      case node
      when Crystal::And
        dest = allocator.alloc_temp
        left_type = infer_expr_type(node.left)
        and_truthy, _ = extract_type_narrowings(node.left)
        left_reg = compile_node(node.left, allocator, instructions, fn)
        if is_always_truthy_type?(left_type)
          allocator.free_temp(left_reg)
          right_reg = with_narrowed_types(and_truthy) { compile_node(node.right, allocator, instructions, fn) }
          instructions << Instruction.encode_abc(Opcode::Move, dest, right_reg, 0_u8)
          allocator.free_temp(right_reg)
          return dest
        end
        instructions << Instruction.encode_abc(Opcode::Move, dest, left_reg, 0_u8)
        cond_r, owns_c = emit_truthy_cond(dest, left_type, allocator, instructions)
        jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        right_reg = with_narrowed_types(and_truthy) { compile_node(node.right, allocator, instructions, fn) }
        instructions << Instruction.encode_abc(Opcode::Move, dest, right_reg, 0_u8)
        instructions[jump_idx] = Instruction.encode_jump_if_false(cond_r, (instructions.size - jump_idx - 1).to_i16)
        allocator.free_temp(cond_r) if owns_c
        allocator.free_temp(left_reg)
        allocator.free_temp(right_reg)
        dest
      when Crystal::Or
        dest = allocator.alloc_temp
        left_type = infer_expr_type(node.left)
        left_reg = compile_node(node.left, allocator, instructions, fn)
        if is_always_truthy_type?(left_type)
          instructions << Instruction.encode_abc(Opcode::Move, dest, left_reg, 0_u8)
          allocator.free_temp(left_reg)
          return dest
        end
        instructions << Instruction.encode_abc(Opcode::Move, dest, left_reg, 0_u8)
        cond_r, owns_c = emit_truthy_cond(dest, left_type, allocator, instructions)
        jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_true(cond_r, 0_i16)
        right_reg = compile_node(node.right, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, right_reg, 0_u8)
        instructions[jump_idx] = Instruction.encode_jump_if_true(cond_r, (instructions.size - jump_idx - 1).to_i16)
        allocator.free_temp(cond_r) if owns_c
        allocator.free_temp(left_reg)
        allocator.free_temp(right_reg)
        dest
      when Crystal::Not
        dest = allocator.alloc_temp
        exp_type = infer_expr_type(node.exp)
        inner_reg = compile_node(node.exp, allocator, instructions, fn)
        if is_always_truthy_type?(exp_type)
          allocator.free_temp(inner_reg)
          instructions << Instruction.encode_load_bool(dest, false)
          return dest
        end
        false_reg = allocator.alloc_temp
        if is_nilable_int_type?(exp_type)
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, false_reg, 0x8000_u16)
        else
          instructions << Instruction.encode_load_bool(false_reg, false)
        end
        instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, inner_reg, false_reg)
        allocator.free_temp(inner_reg)
        allocator.free_temp(false_reg)
        dest
      when Crystal::If
        dest = allocator.alloc_temp
        merged_if_t = infer_expr_type(node)
        use_int_nil_sent = is_nilable_int_type?(merged_if_t)
        cond_type = infer_expr_type(node.cond)
        truthy_narrow, falsy_narrow = extract_type_narrowings(node.cond)
        cond_reg = compile_node(node.cond, allocator, instructions, fn)
        if is_always_truthy_type?(cond_type)
          allocator.free_temp(cond_reg)
          then_reg = with_narrowed_types(truthy_narrow) { compile_node(node.then, allocator, instructions, fn) }
          instructions << Instruction.encode_abc(Opcode::Move, dest, then_reg, 0_u8)
          allocator.free_temp(then_reg)
          return dest
        end
        br_reg, owns_br = emit_truthy_cond(cond_reg, cond_type, allocator, instructions)
        jump_else_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(br_reg, 0_i16)

        if use_int_nil_sent && (node.then.is_a?(Crystal::NilLiteral) || node.then.is_a?(Crystal::Nop))
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
        else
          then_reg = with_narrowed_types(truthy_narrow) { compile_node(node.then, allocator, instructions, fn) }
          instructions << Instruction.encode_abc(Opcode::Move, dest, then_reg, 0_u8)
          allocator.free_temp(then_reg)
        end
        jump_end_idx = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

        instructions[jump_else_idx] = Instruction.encode_jump_if_false(br_reg, (instructions.size - jump_else_idx - 1).to_i16)

        if node.else && !node.else.is_a?(Crystal::Nop)
          if use_int_nil_sent && node.else.is_a?(Crystal::NilLiteral)
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
          else
            else_reg = with_narrowed_types(falsy_narrow) { compile_node(node.else, allocator, instructions, fn) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, else_reg, 0_u8)
            allocator.free_temp(else_reg)
          end
        elsif use_int_nil_sent
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
        else
          instructions << Instruction.encode_load_nil(dest)
        end

        instructions[jump_end_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - jump_end_idx - 1).to_i16)
        allocator.free_temp(br_reg) if owns_br
        allocator.free_temp(cond_reg)
        dest
      when Crystal::Unless
        dest = allocator.alloc_temp
        merged_un_t = infer_expr_type(node)
        use_int_nil_sent = is_nilable_int_type?(merged_un_t)
        cond_type = infer_expr_type(node.cond)
        truthy_narrow, falsy_narrow = extract_type_narrowings(node.cond)
        cond_reg = compile_node(node.cond, allocator, instructions, fn)
        if is_always_truthy_type?(cond_type)
          allocator.free_temp(cond_reg)
          if node.else && !node.else.is_a?(Crystal::Nop)
            else_reg = with_narrowed_types(truthy_narrow) { compile_node(node.else, allocator, instructions, fn) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, else_reg, 0_u8)
            allocator.free_temp(else_reg)
          elsif use_int_nil_sent
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
          else
            instructions << Instruction.encode_load_nil(dest)
          end
          return dest
        end
        br_reg, owns_br = emit_truthy_cond(cond_reg, cond_type, allocator, instructions)
        jump_else_idx = instructions.size
        instructions << Instruction.encode_jump_if_true(br_reg, 0_i16)

        if use_int_nil_sent && (node.then.is_a?(Crystal::NilLiteral) || node.then.is_a?(Crystal::Nop))
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
        else
          then_reg = with_narrowed_types(falsy_narrow) { compile_node(node.then, allocator, instructions, fn) }
          instructions << Instruction.encode_abc(Opcode::Move, dest, then_reg, 0_u8)
          allocator.free_temp(then_reg)
        end
        jump_end_idx = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

        instructions[jump_else_idx] = Instruction.encode_jump_if_true(br_reg, (instructions.size - jump_else_idx - 1).to_i16)

        if node.else && !node.else.is_a?(Crystal::Nop)
          if use_int_nil_sent && node.else.is_a?(Crystal::NilLiteral)
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
          else
            else_reg = with_narrowed_types(truthy_narrow) { compile_node(node.else, allocator, instructions, fn) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, else_reg, 0_u8)
            allocator.free_temp(else_reg)
          end
        elsif use_int_nil_sent
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
        else
          instructions << Instruction.encode_load_nil(dest)
        end

        instructions[jump_end_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - jump_end_idx - 1).to_i16)
        allocator.free_temp(br_reg) if owns_br
        allocator.free_temp(cond_reg)
        dest
      when Crystal::While
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        loop_start = instructions.size
        cond_type = infer_expr_type(node.cond)
        truthy_narrow, _ = extract_type_narrowings(node.cond)
        cond_reg = compile_node(node.cond, allocator, instructions, fn)
        br_reg, owns_br = emit_truthy_cond(cond_reg, cond_type, allocator, instructions)
        jump_exit_idx = -1
        unless is_always_truthy_type?(cond_type)
          jump_exit_idx = instructions.size
          instructions << Instruction.encode_jump_if_false(br_reg, 0_i16)
        end

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        nxt_scope = NextScope.new(nil, @unwind_stack.size)
        @break_scopes.push(brk_scope)
        @next_scopes.push(nxt_scope)

        body_reg = with_narrowed_types(truthy_narrow) { compile_node(node.body, allocator, instructions, fn) }
        allocator.free_temp(body_reg)

        @break_scopes.pop
        @next_scopes.pop

        nxt_scope.jumps.each do |n_idx|
          instructions[n_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - n_idx - 1).to_i16)
        end
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)

        if jump_exit_idx >= 0
          instructions[jump_exit_idx] = Instruction.encode_jump_if_false(br_reg, (instructions.size - jump_exit_idx - 1).to_i16)
        end

        end_pos = instructions.size
        brk_scope.jumps.each do |b_idx|
          instructions[b_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - b_idx - 1).to_i16)
        end

        allocator.free_temp(br_reg) if owns_br
        allocator.free_temp(cond_reg)
        dest
      when Crystal::Until
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        loop_start = instructions.size
        cond_type = infer_expr_type(node.cond)
        cond_reg = compile_node(node.cond, allocator, instructions, fn)
        br_reg, owns_br = emit_truthy_cond(cond_reg, cond_type, allocator, instructions)
        always_truthy = is_always_truthy_type?(cond_type)
        jump_exit_idx = instructions.size
        if always_truthy
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        else
          instructions << Instruction.encode_jump_if_true(br_reg, 0_i16)
        end

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        nxt_scope = NextScope.new(nil, @unwind_stack.size)
        @break_scopes.push(brk_scope)
        @next_scopes.push(nxt_scope)

        body_reg = compile_node(node.body, allocator, instructions, fn)
        allocator.free_temp(body_reg)

        @break_scopes.pop
        @next_scopes.pop

        nxt_scope.jumps.each do |n_idx|
          instructions[n_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - n_idx - 1).to_i16)
        end
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)

        exit_offset = (instructions.size - jump_exit_idx - 1).to_i16
        if always_truthy
          instructions[jump_exit_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, exit_offset)
        else
          instructions[jump_exit_idx] = Instruction.encode_jump_if_true(br_reg, exit_offset)
        end

        end_pos = instructions.size
        brk_scope.jumps.each do |b_idx|
          instructions[b_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - b_idx - 1).to_i16)
        end

        allocator.free_temp(br_reg) if owns_br
        allocator.free_temp(cond_reg)
        dest
      else
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        dest
      end
    end

    private def compile_jump_or_yield_node(node : Crystal::ASTNode, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction) : UInt8
      case node
      when Crystal::Break
        if @break_scopes.empty?
          compile_error("Invalid break outside of a loop or block", node)
        end
        bscope = @break_scopes.last
        if exp = node.exp
          v_reg = compile_node(exp, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, bscope.result_reg, v_reg, 0_u8)
          allocator.free_temp(v_reg)
        else
          instructions << Instruction.encode_load_nil(bscope.result_reg)
        end
        emit_unwind_to_depth(bscope.unwind_depth, allocator, instructions, fn)
        dest = allocator.alloc_temp
        j = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        bscope.jumps << j
        instructions << Instruction.encode_load_nil(dest)
        dest
      when Crystal::Next
        if @next_scopes.empty?
          compile_error("Invalid next outside of a loop or block", node)
        end
        nscope = @next_scopes.last
        if res_reg = nscope.result_reg
          if exp = node.exp
            v_reg = compile_node(exp, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, res_reg, v_reg, 0_u8)
            allocator.free_temp(v_reg)
          else
            instructions << Instruction.encode_load_nil(res_reg)
          end
        elsif exp = node.exp
          v_reg = compile_node(exp, allocator, instructions, fn)
          allocator.free_temp(v_reg)
        end
        emit_unwind_to_depth(nscope.unwind_depth, allocator, instructions, fn)
        dest = allocator.alloc_temp
        j = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        nscope.jumps << j
        instructions << Instruction.encode_load_nil(dest)
        dest
      when Crystal::Return
        ret_reg = if ret_val = node.exp
                    compile_node(ret_val, allocator, instructions, fn)
                  else
                    r = allocator.alloc_temp
                    instructions << Instruction.encode_load_nil(r)
                    r
                  end
        if !@inline_return_scopes.empty?
          iscope = @inline_return_scopes.last
          instructions << Instruction.encode_abc(Opcode::Move, iscope.result_reg, ret_reg, 0_u8)
          emit_unwind_to_depth(iscope.unwind_depth, allocator, instructions, fn)
          j = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          iscope.jumps << j
        else
          emit_unwind_to_depth(0, allocator, instructions, fn)
          instructions << Instruction.encode_ab_imm(Opcode::Return, ret_reg, 0_u16)
        end
        ret_reg
      when Crystal::Yield
        if @yield_contexts.empty?
          compile_error("Invalid yield outside of a method", node) if fn.name == "__main__"
          dest = allocator.alloc_temp
          instructions << Instruction.encode_load_nil(dest)
          return dest
        end

        peek_yctx = @yield_contexts.last
        mod_aliases = Hash(Int32, Crystal::Path).new
        node.exps.each_with_index do |exp, idx|
          next unless idx < peek_yctx.block.args.size
          b_arg_name = peek_yctx.block.args[idx].name
          next if b_arg_name.empty?
          if exp.is_a?(Crystal::Path)
            cand = exp.names.join("::")
            resolved_mod = if @modules.has_key?(cand) && !@classes.has_key?(cand)
                             cand
                           elsif @modules.has_key?("Citrine::#{cand}") && !@classes.has_key?("Citrine::#{cand}")
                             "Citrine::#{cand}"
                           elsif (cur_ns = @current_namespace) && @modules.has_key?("#{cur_ns}::#{cand}") && !@classes.has_key?("#{cur_ns}::#{cand}")
                             "#{cur_ns}::#{cand}"
                           else
                             nil
                           end
            if rmod = resolved_mod
              mod_aliases[idx] = Crystal::Path.new(rmod.split("::"))
            end
          end
        end

        exp_types = Array(String?).new(node.exps.size, nil)
        exp_regs = Array(UInt8?).new(node.exps.size, nil)
        node.exps.each_with_index do |e, idx|
          next if mod_aliases.has_key?(idx)
          exp_types[idx] = infer_expr_type(e)
          exp_regs[idx] = compile_node(e, allocator, instructions, fn)
        end

        scope_reg : UInt8? = nil
        scope_cls : ClassInfo? = nil
        scope_type_str : String? = nil
        scope_mod_path : Crystal::Path? = nil
        if sc_node = node.scope
          if sc_node.is_a?(Crystal::Generic)
            g_base = sc_node.name.to_s.gsub(/^::/, "")
            if generic_module_exists?(g_base)
              inst_m = ensure_generic_module_instantiated(g_base, sc_node.type_vars.map(&.to_s))
              scope_mod_path = Crystal::Path.new(inst_m.split("::"))
            end
          elsif sc_node.is_a?(Crystal::Path)
            cand_sc = normalize_type_name(sc_node.names.join("::"))
            res_sc_mod = if @modules.has_key?(cand_sc) && !@classes.has_key?(cand_sc)
                           cand_sc
                         elsif @modules.has_key?("Citrine::#{cand_sc}") && !@classes.has_key?("Citrine::#{cand_sc}")
                           "Citrine::#{cand_sc}"
                         else
                           nil
                         end
            if rsm = res_sc_mod
              scope_mod_path = Crystal::Path.new(rsm.split("::"))
            end
          end
          unless scope_mod_path
            sc_t = infer_expr_type(sc_node)
            scope_type_str = sc_t
            scope_reg = compile_node(sc_node, allocator, instructions, fn)
            if sc_t
              norm_sc = normalize_type_name(sc_t)
              scope_type_str = norm_sc
              base_sc = norm_sc.split("(").first.strip
              scope_cls = resolve_class_info(base_sc)
            end
          end
        end

        yctx = @yield_contexts.pop
        saved_self_reg = @current_self_reg
        saved_class = @current_class
        saved_namespace = @current_namespace
        saved_inl_rets = @inline_return_scopes
        saved_with_scopes = @with_scopes

        @current_self_reg = yctx.caller_self_reg
        @current_class = yctx.caller_class
        @current_namespace = yctx.caller_namespace
        @inline_return_scopes = yctx.caller_inline_return_scopes.dup
        @with_scopes = yctx.caller_with_scopes.dup
        if scope_mod_path || scope_reg
          @with_scopes << WithScopeEntry.new(
            reg: scope_reg,
            type_name: scope_cls.try(&.name) || scope_type_str,
            cls: scope_cls,
            mod_path: scope_mod_path
          )
        end

        eff_block_body = yctx.block.body
        if !mod_aliases.empty? || (scope_mod_path && node.exps.empty? && yctx.block.args.size > 0)
          eff_block_body = eff_block_body.clone
          if (smp = scope_mod_path) && node.exps.empty? && yctx.block.args.size > 0 && !yctx.block.args[0].name.empty?
            eff_block_body = eff_block_body.transform(ModuleAliasSubstituter.new(yctx.block.args[0].name, smp))
          end
          mod_aliases.each do |idx, mpath|
            eff_block_body = eff_block_body.transform(ModuleAliasSubstituter.new(yctx.block.args[idx].name, mpath))
          end
        end

        if scope_reg && node.exps.empty? && yctx.block.args.size > 0
          bind_block_arg(yctx.block, 0, scope_reg, scope_cls.try(&.name) || scope_type_str, allocator, instructions, fn)
        elsif !(scope_mod_path && node.exps.empty?)
          yctx.block.args.each_with_index do |_, idx|
            next if mod_aliases.has_key?(idx)
            if idx < exp_regs.size && (ereg = exp_regs[idx])
              bind_block_arg(yctx.block, idx, ereg, exp_types[idx]?, allocator, instructions, fn)
            else
              nil_r = allocator.alloc_temp
              instructions << Instruction.encode_load_nil(nil_r)
              bind_block_arg(yctx.block, idx, nil_r, "Nil", allocator, instructions, fn)
              allocator.free_temp(nil_r)
            end
          end
        end

        @break_scopes.push(yctx.call_break_scope)
        res = compile_block_body(eff_block_body, allocator, instructions, fn)
        @break_scopes.pop

        @with_scopes = saved_with_scopes
        @inline_return_scopes = saved_inl_rets
        @current_namespace = saved_namespace
        @current_class = saved_class
        @current_self_reg = saved_self_reg
        @yield_contexts.push(yctx)

        exp_regs.each { |r| allocator.free_temp(r) if r }
        allocator.free_temp(scope_reg) if scope_reg
        res
      else
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        dest
      end
    end

    private def compile_collection_literal_node(node : Crystal::ASTNode, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction) : UInt8
      case node
      when Crystal::ArrayLiteral, Crystal::TupleLiteral
        if node.is_a?(Crystal::ArrayLiteral) && (nm = node.name)
          nm_s = nm.to_s.gsub(/^::/, "")
          if nm_s != "Array" && nm_s != "StaticArray"
            target_ctor_obj = if nm.is_a?(Crystal::Generic)
                                nm.clone
                              elsif generic_template_exists?(nm_s)
                                elem_t = node.of ? normalize_type_name(node.of.to_s) : (infer_expr_type(node.elements.first?) || "Int32")
                                Crystal::Generic.new(nm.clone, [Crystal::Path.new([elem_t])] of Crystal::ASTNode)
                              else
                                nm.clone
                              end
            @inline_counter += 1
            col_tmp = "__collit_#{@inline_counter}"
            stmts = [] of Crystal::ASTNode
            stmts << Crystal::Assign.new(Crystal::Var.new(col_tmp), Crystal::Call.new(target_ctor_obj, "new"))
            node.elements.each do |el|
              stmts << Crystal::Call.new(Crystal::Var.new(col_tmp), "<<", [el.clone] of Crystal::ASTNode)
            end
            stmts << Crystal::Var.new(col_tmp)
            return compile_node(Crystal::Expressions.new(stmts), allocator, instructions, fn)
          end
        end

        cap = node.elements.size > 0 ? node.elements.size : 4
        cap_reg = emit_int32_const_reg(cap, allocator, instructions)
        dest = emit_native_call(NativeId::ArrayNew, [cap_reg], allocator, instructions)
        allocator.free_temp(cap_reg)

        node.elements.each do |elem|
          if elem.is_a?(Crystal::Splat)
            sp_arr = compile_node(elem.exp, allocator, instructions, fn)
            sp_sz = emit_native_call(NativeId::ArraySize, [sp_arr], allocator, instructions)
            sp_idx = emit_int32_const_reg(0, allocator, instructions)
            sp_one = emit_int32_const_reg(1, allocator, instructions)
            sp_cond = allocator.alloc_temp
            sp_loop = instructions.size
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, sp_cond, sp_idx, sp_sz)
            sp_exit = instructions.size
            instructions << Instruction.encode_jump_if_false(sp_cond, 0_i16)

            sp_item = emit_native_call(NativeId::ArrayGet, [sp_arr, sp_idx], allocator, instructions)
            emit_native_call(NativeId::ArrayPush, [dest, sp_item], allocator, instructions, dest)
            allocator.free_temp(sp_item)

            instructions << Instruction.encode_abc(Opcode::Add, sp_idx, sp_idx, sp_one)
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (sp_loop - instructions.size - 1).to_i16)
            instructions[sp_exit] = Instruction.encode_jump_if_false(sp_cond, (instructions.size - sp_exit - 1).to_i16)
            [sp_arr, sp_sz, sp_idx, sp_cond, sp_one].each { |r| allocator.free_temp(r) }
          else
            elem_reg = compile_node(elem, allocator, instructions, fn)
            emit_native_call(NativeId::ArrayPush, [dest, elem_reg], allocator, instructions, dest)
            allocator.free_temp(elem_reg)
          end
        end
        dest
      when Crystal::HashLiteral
        cap = Math.max(node.entries.size * 2, 16)
        cap_reg = emit_int32_const_reg(cap, allocator, instructions)
        dest = emit_native_call(NativeId::HashNew, [cap_reg], allocator, instructions)
        allocator.free_temp(cap_reg)

        node.entries.each do |entry|
          k_reg = compile_node(entry.key, allocator, instructions, fn)
          v_reg = compile_node(entry.value, allocator, instructions, fn)
          dummy = emit_native_call(NativeId::HashSet, [dest, k_reg, v_reg], allocator, instructions)
          allocator.free_temp(k_reg)
          allocator.free_temp(v_reg)
          allocator.free_temp(dummy)
        end
        dest
      when Crystal::NamedTupleLiteral
        cap = Math.max(node.entries.size * 2, 16)
        cap_reg = emit_int32_const_reg(cap, allocator, instructions)
        dest = emit_native_call(NativeId::HashNew, [cap_reg], allocator, instructions)
        allocator.free_temp(cap_reg)

        node.entries.each do |entry|
          k_reg = emit_string_const_reg(entry.key, allocator, instructions)
          v_reg = compile_node(entry.value, allocator, instructions, fn)
          dummy = emit_native_call(NativeId::HashSet, [dest, k_reg, v_reg], allocator, instructions)
          allocator.free_temp(k_reg)
          allocator.free_temp(v_reg)
          allocator.free_temp(dummy)
        end
        dest
      when Crystal::RangeLiteral
        cap_reg = emit_int32_const_reg(3, allocator, instructions)
        dest = emit_native_call(NativeId::ArrayNew, [cap_reg], allocator, instructions)
        allocator.free_temp(cap_reg)

        from_reg = compile_node(node.from, allocator, instructions, fn)
        to_reg = compile_node(node.to, allocator, instructions, fn)
        excl_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_bool(excl_reg, node.exclusive?)

        [from_reg, to_reg, excl_reg].each do |er|
          dummy = emit_native_call(NativeId::ArrayPush, [dest, er], allocator, instructions)
          allocator.free_temp(dummy)
          allocator.free_temp(er)
        end
        dest
      else
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        dest
      end
    end

    # Emits `obj_reg is_a? any(target_ids)` into a boolean register.
    private def emit_multi_type_isa_check(obj_reg : UInt8, target_ids : Array(UInt32), allocator : RegisterAllocator, instructions : Array(Instruction), dest : UInt8? = nil) : UInt8
      out_reg = dest || allocator.alloc_temp
      if target_ids.empty?
        instructions << Instruction.encode_load_bool(out_reg, false)
      elsif target_ids.size == 1
        tid_reg = emit_int32_const_reg(target_ids[0].to_i32, allocator, instructions)
        emit_native_call(NativeId::TypeIsA, [obj_reg, tid_reg], allocator, instructions, out_reg)
        allocator.free_temp(tid_reg)
      else
        instructions << Instruction.encode_load_bool(out_reg, false)
        jump_end_indices = [] of Int32
        target_ids.each do |tid|
          tid_reg = emit_int32_const_reg(tid.to_i32, allocator, instructions)
          cur_check = emit_native_call(NativeId::TypeIsA, [obj_reg, tid_reg], allocator, instructions)
          allocator.free_temp(tid_reg)

          j_next = instructions.size
          instructions << Instruction.encode_jump_if_false(cur_check, 0_i16)
          allocator.free_temp(cur_check)
          instructions << Instruction.encode_load_bool(out_reg, true)
          jump_end_indices << instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[j_next] = Instruction.encode_jump_if_false(cur_check, (instructions.size - j_next - 1).to_i16)
        end
        end_pos = instructions.size
        jump_end_indices.each do |j_end|
          instructions[j_end] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_end - 1).to_i16)
        end
      end
      out_reg
    end

    private def expand_target_type_ids(type_node : Crystal::ASTNode) : Array(UInt32)
      target_types = [] of String
      case type_node
      when Crystal::Union
        type_node.types.each { |t| target_types << t.to_s }
      else
        target_types << type_node.to_s
      end

      target_ids = [] of UInt32
      target_types.each do |tname|
        if tid = resolve_type_id(tname)
          matching = @classes.values.select { |c| c.ancestor_ids(@classes).includes?(tid) }.map(&.class_id)
          matching.empty? ? (target_ids << tid) : target_ids.concat(matching)
        end
      end
      target_ids.uniq!
      target_ids
    end

    private def compile_type_reflection_node(node : Crystal::ASTNode, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction) : UInt8
      case node
      when Crystal::IsA
        obj_type = infer_expr_type(node.obj)
        obj_reg = compile_node(node.obj, allocator, instructions, fn)
        target_ids = expand_target_type_ids(node.const)
        if is_nilable_int_type?(obj_type)
          dest = allocator.alloc_temp
          wants_nil = target_ids.includes?(TypeKind::Nil.value)
          wants_int = target_ids.includes?(TypeKind::Int32.value)
          if wants_nil && wants_int
            instructions << Instruction.encode_load_bool(dest, true)
          elsif wants_nil || wants_int
            sent_r = allocator.alloc_temp
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, sent_r, 0x8000_u16)
            cmp_op = wants_nil ? CompareSubOp::Eq : CompareSubOp::Ne
            instructions << Instruction.encode_cmp(cmp_op, dest, obj_reg, sent_r)
            allocator.free_temp(sent_r)
          else
            instructions << Instruction.encode_load_bool(dest, false)
          end
          allocator.free_temp(obj_reg)
          return dest
        end
        dest = emit_multi_type_isa_check(obj_reg, target_ids, allocator, instructions)
        allocator.free_temp(obj_reg)
        dest
      when Crystal::Cast
        dest = allocator.alloc_temp
        obj_reg = compile_node(node.obj, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
        allocator.free_temp(obj_reg)
        dest
      when Crystal::NilableCast
        dest = allocator.alloc_temp
        obj_type = infer_expr_type(node.obj)
        obj_reg = compile_node(node.obj, allocator, instructions, fn)
        target_ids = expand_target_type_ids(node.to)
        if is_nilable_int_type?(obj_type) && target_ids.includes?(TypeKind::Int32.value)
          instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
          allocator.free_temp(obj_reg)
          return dest
        end
        if target_ids.empty?
          instructions << Instruction.encode_load_nil(dest)
        else
          is_match = emit_multi_type_isa_check(obj_reg, target_ids, allocator, instructions)
          jump_nil = instructions.size
          instructions << Instruction.encode_jump_if_false(is_match, 0_i16)
          allocator.free_temp(is_match)
          instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
          jump_end = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[jump_nil] = Instruction.encode_jump_if_false(is_match, (instructions.size - jump_nil - 1).to_i16)
          instructions << Instruction.encode_load_nil(dest)
          instructions[jump_end] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - jump_end - 1).to_i16)
        end
        allocator.free_temp(obj_reg)
        dest
      when Crystal::RespondsTo
        method_name = node.name.to_s
        obj_reg = compile_node(node.obj, allocator, instructions, fn)
        matching_classes = @classes.values.select do |cls|
          cls.methods.has_key?(method_name) ||
            cls.ancestor_ids(@classes).any? do |aid|
              if anc = @classes.values.find { |c| c.class_id == aid }
                anc.methods.has_key?(method_name)
              elsif mod = @modules.values.find { |m| m.module_id == aid }
                mod.methods.has_key?(method_name)
              else
                false
              end
            end
        end
        dest = emit_multi_type_isa_check(obj_reg, matching_classes.map(&.class_id).uniq, allocator, instructions)
        allocator.free_temp(obj_reg)
        dest
      else
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        dest
      end
    end

    private def compile_block_body(
      body_node : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      blk_res = allocator.alloc_temp
      nxt_scope = NextScope.new(blk_res, @unwind_stack.size)
      @next_scopes.push(nxt_scope)
      body_reg = compile_node(body_node, allocator, instructions, fn)
      instructions << Instruction.encode_abc(Opcode::Move, blk_res, body_reg, 0_u8)
      allocator.free_temp(body_reg)
      @next_scopes.pop
      end_pos = instructions.size
      nxt_scope.jumps.each do |j_idx|
        instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
      end
      blk_res
    end

    private def bind_block_arg(
      block : Crystal::Block,
      arg_idx : Int32,
      val_reg : UInt8,
      val_type : String?,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    )
      if unpack_exprs = block.unpacks.try(&.[arg_idx]?)
        unpack_exprs.expressions.each_with_index do |sub_target, sub_idx|
          idx_reg = emit_int32_const_reg(sub_idx, allocator, instructions)
          elem_reg = emit_native_call(NativeId::ArrayGet, [val_reg, idx_reg], allocator, instructions)
          allocator.free_temp(idx_reg)
          sub_type = tuple_or_array_elem_type(val_type, sub_idx)
          assign_target_value(sub_target, elem_reg, sub_type, allocator, instructions, fn)
          allocator.free_temp(elem_reg)
        end
      elsif arg_idx < block.args.size
        b_arg = block.args[arg_idx]
        unless b_arg.name.empty?
          assign_target_value(b_arg, val_reg, val_type, allocator, instructions, fn)
        end
      end
    end

    private def assign_local_or_boxed(target_name : String, val_reg : UInt8, val_type : String?, allocator : RegisterAllocator, instructions : Array(Instruction), fn : CompiledFunction)
      return if target_name == "_"
      @var_types[target_name] = val_type if val_type
      loc_reg = allocator.allocate_local(target_name)
      if @boxed_vars.includes?(target_name)
        if @allocated_boxes.includes?(target_name)
          zero_r = emit_int32_const_reg(0, allocator, instructions)
          dummy_b = emit_native_call(NativeId::ObjectSetField, [loc_reg, zero_r, val_reg], allocator, instructions)
          allocator.free_temp(zero_r)
          allocator.free_temp(dummy_b)
        else
          emit_native_call(NativeId::BoxNew, [val_reg], allocator, instructions, loc_reg)
          @allocated_boxes << target_name
        end
      else
        instructions << Instruction.encode_abc(Opcode::Move, loc_reg, val_reg, 0_u8)
      end
      @source_map.record_register(fn.name, loc_reg.to_i32, target_name)
    end

    private def assign_target_value(
      target : Crystal::ASTNode,
      val_reg : UInt8,
      val_type : String?,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    )
      case target
      when Crystal::InstanceVar
        if (cls = @current_class) && (self_reg = @current_self_reg)
          clean_ivar = target.name.gsub(/^@/, "")
          cls.field_types[clean_ivar] ||= val_type if val_type
          f_reg = emit_int32_const_reg(cls.field_index(target.name), allocator, instructions)
          dummy = emit_native_call(NativeId::ObjectSetField, [self_reg, f_reg, val_reg], allocator, instructions)
          allocator.free_temp(f_reg)
          allocator.free_temp(dummy)
        end
      when Crystal::ClassVar
        raw_scope = @current_class.try(&.name) || @current_namespace || fn.name.split("#").first.split(".").first
        scope = raw_scope.split("::").last
        emit_bss_slot_write("#{scope}::#{target.name}", val_reg, allocator, instructions)
      when Crystal::Global
        @var_types[target.name] = val_type if val_type
        emit_bss_slot_write("$global::#{target.name}", val_reg, allocator, instructions)
      when Crystal::Call
        if target.name == "[]" && target.obj && target.args.size == 1
          obj_r = compile_node(target.obj.not_nil!, allocator, instructions, fn)
          idx_r = compile_node(target.args[0], allocator, instructions, fn)
          rt = infer_expr_type(target.obj)
          set_op = if rt && rt.starts_with?("Hash")
                     NativeId::HashSet
                   elsif rt && rt.starts_with?("Pointer")
                     case pointer_element_stride(rt)
                     when 1 then NativeId::PointerSetU8
                     when 2 then NativeId::PointerSetU16
                     else        NativeId::PointerSet
                     end
                   else
                     NativeId::ArraySet
                   end
          dummy = emit_native_call(set_op, [obj_r, idx_r, val_reg], allocator, instructions)
          allocator.free_temp(obj_r)
          allocator.free_temp(idx_r)
          allocator.free_temp(dummy)
        else
          assign_local_or_boxed(target.name, val_reg, val_type, allocator, instructions, fn)
        end
      else
        return if target.is_a?(Crystal::Underscore)
        assign_local_or_boxed(target.to_s, val_reg, val_type, allocator, instructions, fn)
      end
    end
  end
end
