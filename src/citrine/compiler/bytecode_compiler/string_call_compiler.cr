require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_string_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      # String.build([capacity]) { |io| ... } -> allocates IO::Memory, yields it, returns built String
      if (obj_str == "String" || obj_str == "::String") && node.name == "build" && (blk = node.block)
        cap_r = if node.args.size >= 1
                  compile_node(node.args[0], allocator, instructions, fn)
                else
                  emit_int32_const_reg(64, allocator, instructions)
                end
        io_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(io_r, cap_r, NativeId::MemoryIONew))
        allocator.free_temp(cap_r)

        old_local_r : UInt8? = nil
        old_var_t : String? = nil
        ba_name : String? = nil
        if ba = blk.args.first?
          ba_name = ba.name
          old_local_r = allocator.local_map[ba_name]?
          old_var_t = @var_types[ba_name]?
          allocator.local_map[ba_name] = io_r
          @var_types[ba_name] = "IO::Memory"
        end

        body_r = compile_node(blk.body, allocator, instructions, fn)
        allocator.free_temp(body_r) if body_r != io_r

        if b_n = ba_name
          if orig_r = old_local_r
            allocator.local_map[b_n] = orig_r
          else
            allocator.local_map.delete(b_n)
          end
          if orig_t = old_var_t
            @var_types[b_n] = orig_t
          else
            @var_types.delete(b_n)
          end
        end

        instructions << Instruction.new(Instruction.call_native_raw(dest, io_r, NativeId::MemoryIOToS))
        fb = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(fb, io_r, NativeId::PointerFree))
        allocator.free_temp(fb)
        allocator.free_temp(io_r)
        return dest
      end

      # String#to_slice -> zero-copy Slice(UInt8) backed by this String's NUL-terminated buffer
      if node.name == "to_slice" && node.obj && node.args.empty? &&
         !user_type_defines_method?(node.obj, "to_slice") && is_string_type?(infer_expr_type(node.obj))
        str_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        len_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(len_r, str_r, NativeId::StringSize))
        one_r = emit_int32_const_reg(1, allocator, instructions)

        seq_new = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_load_int(seq_new, TypeKind::Slice.value)
        instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 4_u16)
        instructions << Instruction.encode_load_int((seq_new + 2).to_u8, 0_u16)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ObjectNew))
        3.times { |i| allocator.free_temp((seq_new + i).to_u8) }

        [{0_u16, str_r}, {1_u16, len_r}, {2_u16, one_r}, {3_u16, str_r}].each do |(f_idx, f_reg)|
          seq_s = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq_s, dest, 0_u8)
          instructions << Instruction.encode_load_int((seq_s + 1).to_u8, f_idx)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, f_reg, 0_u8)
          dummy = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ObjectSetField))
          allocator.free_temp(dummy)
          3.times { |i| allocator.free_temp((seq_s + i).to_u8) }
        end
        [str_r, len_r, one_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      # String#dup / String#clone -> allocates a fresh heap-backed String copy
      if (node.name == "dup" || node.name == "clone") && node.obj && node.args.empty? &&
         !user_type_defines_method?(node.obj, node.name) && is_string_type?(infer_expr_type(node.obj))
        src_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        cap_r = emit_int32_const_reg(32, allocator, instructions)
        io_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(io_r, cap_r, NativeId::MemoryIONew))
        allocator.free_temp(cap_r)
        seq_w = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_w, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_w + 1).to_u8, src_r, 0_u8)
        dw = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dw, seq_w, NativeId::MemoryIOWrite))
        allocator.free_temp(dw)
        allocator.free_temp(seq_w)
        allocator.free_temp((seq_w + 1).to_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, io_r, NativeId::MemoryIOToS))
        fb = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(fb, io_r, NativeId::PointerFree))
        [fb, io_r, src_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      # String.new(bytes : Bytes) / String.new(ptr : Pointer(UInt8), len : Int32)
      if (obj_str == "String" || obj_str == "::String") && node.name == "new"
        if node.args.empty?
          s_i = add_string("")
          c_i = add_constant(ConstValue.new(ConstType::String, int_val: s_i, str_val: ""))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_i.to_u16)
          return dest
        elsif node.args.size == 1 || node.args.size == 2
          ptr_reg : UInt8
          len_reg : UInt8
          if node.args.size == 2
            ptr_reg = compile_sector_buffer_ptr(node.args[0], allocator, instructions, fn)
            len_reg = compile_node(node.args[1], allocator, instructions, fn)
          else
            arg0_t = infer_expr_type(node.args[0])
            if arg0_t.try(&.starts_with?("Pointer")) == true
              ptr_reg = compile_node(node.args[0], allocator, instructions, fn)
              len_reg = emit_c_abi_dispatch(CAbiDispatchOp::C_STRLEN, [ptr_reg], allocator, instructions)
            else
              ptr_reg, len_reg = compile_raw_buffer_ptr_and_len(node.args[0], allocator, instructions, fn)
            end
          end
          cap_r = allocator.alloc_temp
          one_r = emit_int32_const_reg(1, allocator, instructions)
          instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, cap_r, len_reg, one_r)
          io_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(io_r, cap_r, NativeId::MemoryIONew))
          allocator.free_temp(cap_r)

          idx_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(idx_r, 0_u16)
          cond_r = allocator.alloc_temp
          byte_r = allocator.alloc_temp
          zero_r = emit_int32_const_reg(0, allocator, instructions)

          l_top = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, idx_r, len_reg)
          j_done = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          seq_rd = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_rd, ptr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 1).to_u8, idx_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(byte_r, seq_rd, NativeId::PointerGetU8))
          allocator.free_temp(seq_rd)
          allocator.free_temp((seq_rd + 1).to_u8)

          is_nul = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_nul, byte_r, zero_r)
          j_nul = instructions.size
          instructions << Instruction.encode_jump_if_true(is_nul, 0_i16)
          allocator.free_temp(is_nul)

          seq_wr = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_wr, io_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_wr + 1).to_u8, byte_r, 0_u8)
          dummy = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_wr, NativeId::MemoryIOWriteByte))
          allocator.free_temp(dummy)
          allocator.free_temp(seq_wr)
          allocator.free_temp((seq_wr + 1).to_u8)

          instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, idx_r, idx_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_top - instructions.size - 1).to_i16)

          end_p = instructions.size
          instructions[j_done] = Instruction.encode_jump_if_false(cond_r, (end_p - j_done - 1).to_i16)
          instructions[j_nul] = Instruction.encode_jump_if_true(is_nul, (end_p - j_nul - 1).to_i16)

          instructions << Instruction.new(Instruction.call_native_raw(dest, io_r, NativeId::MemoryIOToS))
          free_d = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(free_d, io_r, NativeId::PointerFree))
          [free_d, io_r, idx_r, cond_r, byte_r, zero_r, one_r, ptr_reg, len_reg].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      clean_str_obj = receiver_type_path_str(node.obj)

      # Enum.new(val) / Enum.from_value(val) / Enum.from_value?(val) constructor
      if !clean_str_obj.empty? && (node.name == "new" || node.name == "from_value" || node.name == "from_value?") &&
         (@enums.has_key?(obj_str) || @enums.has_key?(clean_str_obj)) && node.args.size > 0
        arg_reg = compile_node(node.args.first, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, arg_reg, 0_u8)
        allocator.free_temp(arg_reg)
        return dest
      end
      if (node.obj.is_a?(Crystal::Path) || node.obj.is_a?(Crystal::Generic)) && node.name != "to_s"
        if @modules.has_key?(clean_str_obj) ||
           @classes[clean_str_obj]?.try(&.class_methods.has_key?(node.name)) == true ||
           @function_indices.has_key?("#{clean_str_obj}.#{node.name}") ||
           @function_indices.has_key?("#{clean_str_obj}::#{node.name}")
          return nil
        end
      end

      # .to_s on any value/expression (unless user class defines custom #to_s)
      if node.name == "to_s" && node.args.empty? && node.obj
        obj = node.obj.not_nil!
        if obj.is_a?(Crystal::TypeOf)
          t_str = infer_typeof_string(obj)
          s_i = add_string(t_str)
          c_i = add_constant(ConstValue.new(ConstType::String, int_val: s_i, str_val: t_str))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_i.to_u16)
          return dest
        end
        unless user_type_defines_method?(obj, "to_s")
          obj_t = infer_expr_type(obj)
          if obj_t && (emap = @enums[obj_t]?)
            val_reg = compile_node(obj, allocator, instructions, fn)
            end_jumps = [] of Int32
            emap.each do |mem_name, mem_val|
              mv_reg = allocator.alloc_temp
              if mem_val >= -32768 && mem_val <= 32767
                instructions << Instruction.encode_load_int(mv_reg, mem_val.to_i32)
              else
                c_i = add_constant(ConstValue.new(ConstType::Int32, int_val: mem_val.to_i32!, uint_val: mem_val.to_u32!))
                instructions << Instruction.encode_ab_imm(Opcode::LoadConst, mv_reg, c_i.to_u16)
              end
              cmp_r = allocator.alloc_temp
              instructions << Instruction.encode_cmp(CompareSubOp::Eq, cmp_r, val_reg, mv_reg)
              allocator.free_temp(mv_reg)
              j_skip = instructions.size
              instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
              allocator.free_temp(cmp_r)
              s_i = add_string(mem_name)
              sc_i = add_constant(ConstValue.new(ConstType::String, int_val: s_i, str_val: mem_name))
              instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, sc_i.to_u16)
              end_jumps << instructions.size
              instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
              instructions[j_skip] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_skip - 1).to_i16)
            end
            fallback_s = emit_to_string(val_reg, 0_u16, allocator, instructions)
            instructions << Instruction.encode_abc(Opcode::Move, dest, fallback_s, 0_u8)
            allocator.free_temp(fallback_s)
            end_p = instructions.size
            end_jumps.each { |ej| instructions[ej] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - ej - 1).to_i16) }
            return dest
          elsif is_string_type?(obj_t)
            obj_reg = compile_node(obj, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
            allocator.free_temp(obj_reg)
            return dest
          elsif obj_t == "Char"
            val_reg = compile_node(obj, allocator, instructions, fn)
            res_reg = emit_char_to_string(val_reg, allocator, instructions)
            instructions << Instruction.encode_abc(Opcode::Move, dest, res_reg, 0_u8)
            allocator.free_temp(res_reg)
            return dest
          elsif is_nilable_int_type?(obj_t)
            val_reg = compile_node(obj, allocator, instructions, fn)
            res_reg = emit_nilable_int_to_string(val_reg, allocator, instructions)
            instructions << Instruction.encode_abc(Opcode::Move, dest, res_reg, 0_u8)
            allocator.free_temp(res_reg)
            return dest
          else
            hint = if is_bool_type?(obj_t)
                     2_u16
                   elsif is_float_type?(obj_t)
                     1_u16
                   elsif obj_t == "Nil"
                     3_u16
                   elsif obj_t.nil? || obj_t == "Object"
                     4_u16
                   else
                     0_u16
                   end
            val_reg = compile_node(obj, allocator, instructions, fn)
            res_reg = emit_to_string(val_reg, hint, allocator, instructions)
            instructions << Instruction.encode_abc(Opcode::Move, dest, res_reg, 0_u8)
            allocator.free_temp(res_reg)
            return dest
          end
        end
      end

      # Integer radix formatting: `val.to_s(16)`, `val.to_s(2)`, `val.to_s(16, upcase: true)`
      if node.name == "to_s" && node.args.size >= 1 && node.obj && !user_type_defines_method?(node.obj, "to_s")
        raw_val = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        base_reg = compile_node(node.args[0], allocator, instructions, fn)
        upcase_node : Crystal::ASTNode? = node.args[1]?
        node.named_args.try(&.each { |na| upcase_node = na.value if na.name == "upcase" })
        up_reg = upcase_node ? compile_node(upcase_node, allocator, instructions, fn) : nil

        cur_r = allocator.alloc_temp
        neg_r = allocator.alloc_temp
        zero_r = emit_int32_const_reg(0, allocator, instructions)
        one_r = emit_int32_const_reg(1, allocator, instructions)
        ten_r = emit_int32_const_reg(10, allocator, instructions)
        c48_r = emit_int32_const_reg(48, allocator, instructions) # '0'
        alpha_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(alpha_r, 87_u16) # 'a' - 10 = 97 - 10 = 87
        if ur = up_reg
          j_low = instructions.size
          instructions << Instruction.encode_jump_if_false(ur, 0_i16)
          instructions << Instruction.encode_load_int(alpha_r, 55_u16) # 'A' - 10 = 65 - 10 = 55
          instructions[j_low] = Instruction.encode_jump_if_false(ur, (instructions.size - j_low - 1).to_i16)
          allocator.free_temp(ur)
        end

        instructions << Instruction.encode_abc(Opcode::Move, cur_r, raw_val, 0_u8)
        allocator.free_temp(raw_val)
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, neg_r, cur_r, zero_r)
        j_nonneg = instructions.size
        instructions << Instruction.encode_jump_if_false(neg_r, 0_i16)
        instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, cur_r, zero_r, cur_r)
        instructions[j_nonneg] = Instruction.encode_jump_if_false(neg_r, (instructions.size - j_nonneg - 1).to_i16)

        cap_r = emit_int32_const_reg(40, allocator, instructions)
        buf_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(buf_r, cap_r, NativeId::PointerMallocAtomic))
        io_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(io_r, cap_r, NativeId::MemoryIONew))
        allocator.free_temp(cap_r)

        pos_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(pos_r, 38_u16)

        is_z = allocator.alloc_temp
        instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_z, cur_r, zero_r)
        j_nz = instructions.size
        instructions << Instruction.encode_jump_if_false(is_z, 0_i16)
        seq_z = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_abc(Opcode::Move, seq_z, buf_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_z + 1).to_u8, pos_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_z + 2).to_u8, c48_r, 0_u8)
        dz = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dz, seq_z, NativeId::PointerSetU8))
        allocator.free_temp(dz)
        3.times { |i| allocator.free_temp((seq_z + i).to_u8) }
        instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, pos_r, pos_r, one_r)
        j_digits_done = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        instructions[j_nz] = Instruction.encode_jump_if_false(is_z, (instructions.size - j_nz - 1).to_i16)
        allocator.free_temp(is_z)

        rem_r = allocator.alloc_temp
        chr_r = allocator.alloc_temp
        cmp_d = allocator.alloc_temp
        l_dig = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Gt, cmp_d, cur_r, zero_r)
        j_end_dig = instructions.size
        instructions << Instruction.encode_jump_if_false(cmp_d, 0_i16)
        instructions << Instruction.encode_rrr(Opcode::DivMod, DivModSubOp::ModU32.value, rem_r, cur_r, base_reg)
        instructions << Instruction.encode_rrr(Opcode::DivMod, DivModSubOp::DivU32.value, cur_r, cur_r, base_reg)
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_d, rem_r, ten_r)
        instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, chr_r, rem_r, alpha_r)
        j_al = instructions.size
        instructions << Instruction.encode_jump_if_false(cmp_d, 0_i16)
        instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, chr_r, rem_r, c48_r)
        instructions[j_al] = Instruction.encode_jump_if_false(cmp_d, (instructions.size - j_al - 1).to_i16)

        seq_st = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_abc(Opcode::Move, seq_st, buf_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_st + 1).to_u8, pos_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_st + 2).to_u8, chr_r, 0_u8)
        dst_d = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dst_d, seq_st, NativeId::PointerSetU8))
        allocator.free_temp(dst_d)
        3.times { |i| allocator.free_temp((seq_st + i).to_u8) }
        instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, pos_r, pos_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_dig - instructions.size - 1).to_i16)

        after_dig = instructions.size
        instructions[j_end_dig] = Instruction.encode_jump_if_false(cmp_d, (after_dig - j_end_dig - 1).to_i16)
        instructions[j_digits_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (after_dig - j_digits_done - 1).to_i16)

        j_no_minus = instructions.size
        instructions << Instruction.encode_jump_if_false(neg_r, 0_i16)
        minus_r = emit_int32_const_reg(45, allocator, instructions) # '-'
        seq_m = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_m, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_m + 1).to_u8, minus_r, 0_u8)
        dm = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dm, seq_m, NativeId::MemoryIOWriteByte))
        allocator.free_temp(dm)
        allocator.free_temp(minus_r)
        allocator.free_temp(seq_m)
        allocator.free_temp((seq_m + 1).to_u8)
        instructions[j_no_minus] = Instruction.encode_jump_if_false(neg_r, (instructions.size - j_no_minus - 1).to_i16)

        end_idx_r = emit_int32_const_reg(38, allocator, instructions)
        instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, pos_r, pos_r, one_r)
        l_emit = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Le, cmp_d, pos_r, end_idx_r)
        j_emit_done = instructions.size
        instructions << Instruction.encode_jump_if_false(cmp_d, 0_i16)
        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, buf_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, pos_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(chr_r, seq_g, NativeId::PointerGetU8))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        seq_w = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_w, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_w + 1).to_u8, chr_r, 0_u8)
        dw = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dw, seq_w, NativeId::MemoryIOWriteByte))
        allocator.free_temp(dw)
        allocator.free_temp(seq_w)
        allocator.free_temp((seq_w + 1).to_u8)
        instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, pos_r, pos_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_emit - instructions.size - 1).to_i16)
        instructions[j_emit_done] = Instruction.encode_jump_if_false(cmp_d, (instructions.size - j_emit_done - 1).to_i16)

        instructions << Instruction.new(Instruction.call_native_raw(dest, io_r, NativeId::MemoryIOToS))
        fb = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(fb, buf_r, NativeId::PointerFree))
        instructions << Instruction.new(Instruction.call_native_raw(fb, io_r, NativeId::PointerFree))
        [fb, base_reg, cur_r, neg_r, zero_r, one_r, ten_r, c48_r, alpha_r, buf_r, io_r, pos_r, rem_r, chr_r, cmp_d, end_idx_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      # Char / Int codepoint helpers: ord, chr, ascii_number?, ascii_letter?, ascii_whitespace?
      if (node.name == "ord" || node.name == "chr") && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, node.name)
        val_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, val_reg, 0_u8)
        allocator.free_temp(val_reg)
        return dest
      end

      if ["ascii_number?", "ascii_letter?", "ascii_whitespace?"].includes?(node.name) && node.obj && node.args.empty?
        c_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        case node.name
        when "ascii_number?"
          lo = allocator.alloc_temp
          hi = allocator.alloc_temp
          g1 = allocator.alloc_temp
          g2 = allocator.alloc_temp
          instructions << Instruction.encode_load_int(lo, 48_u16)
          instructions << Instruction.encode_load_int(hi, 57_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Ge, g1, c_reg, lo)
          instructions << Instruction.encode_cmp(CompareSubOp::Le, g2, c_reg, hi)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, g1, g2)
          [lo, hi, g1, g2].each { |r| allocator.free_temp(r) }
        when "ascii_letter?"
          lo1 = allocator.alloc_temp
          hi1 = allocator.alloc_temp
          g1 = allocator.alloc_temp
          g2 = allocator.alloc_temp
          up = allocator.alloc_temp
          instructions << Instruction.encode_load_int(lo1, 65_u16)
          instructions << Instruction.encode_load_int(hi1, 90_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Ge, g1, c_reg, lo1)
          instructions << Instruction.encode_cmp(CompareSubOp::Le, g2, c_reg, hi1)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, up, g1, g2)

          instructions << Instruction.encode_load_int(lo1, 97_u16)
          instructions << Instruction.encode_load_int(hi1, 122_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Ge, g1, c_reg, lo1)
          instructions << Instruction.encode_cmp(CompareSubOp::Le, g2, c_reg, hi1)
          low = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, low, g1, g2)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, up, low)
          [lo1, hi1, g1, g2, up, low].each { |r| allocator.free_temp(r) }
        when "ascii_whitespace?"
          sp_r = allocator.alloc_temp
          lo = allocator.alloc_temp
          hi = allocator.alloc_temp
          is_sp = allocator.alloc_temp
          g1 = allocator.alloc_temp
          g2 = allocator.alloc_temp
          is_ctl = allocator.alloc_temp
          instructions << Instruction.encode_load_int(sp_r, 32_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_sp, c_reg, sp_r)
          instructions << Instruction.encode_load_int(lo, 9_u16)
          instructions << Instruction.encode_load_int(hi, 13_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Ge, g1, c_reg, lo)
          instructions << Instruction.encode_cmp(CompareSubOp::Le, g2, c_reg, hi)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, is_ctl, g1, g2)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, is_sp, is_ctl)
          [sp_r, lo, hi, is_sp, g1, g2, is_ctl].each { |r| allocator.free_temp(r) }
        end
        allocator.free_temp(c_reg)
        return dest
      end

      # Regex.new(pattern)
      if (obj_str == "Regex" || obj_str.ends_with?("::Regex")) && node.name == "new" && node.args.size > 0
        pat_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(1)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, pat_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::RegexNew)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(pat_reg)
        allocator.free_temp(seq_base)
        return dest
      end

      # Regex match / =~ operator: regex =~ str or str =~ regex
      if node.name == "=~" && node.obj && node.args.size == 1
        left_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        right_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, left_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, right_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::RegexMatch)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(left_reg)
        allocator.free_temp(right_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        return dest
      end

      # Regex#matches? or Regex#match
      if (node.name == "matches?" || node.name == "match") && node.obj && node.args.size == 1
        obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        str_reg = compile_node(node.args[0], allocator, instructions, fn)
        match_pos = allocator.alloc_temp
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, obj_reg, 0_u8)
        instr_val = Instruction.call_native_raw(match_pos, seq_base, NativeId::RegexMatch)
        instructions << Instruction.new(instr_val)
        zero_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(zero_reg, 0_u16)
        instructions << Instruction.encode_cmp(CompareSubOp::Ge, dest, match_pos, zero_reg)
        allocator.free_temp(obj_reg)
        allocator.free_temp(str_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        allocator.free_temp(match_pos)
        allocator.free_temp(zero_reg)
        return dest
      end

      # String helper methods: strip, downcase, upcase, chomp, bytesize
      if ["strip", "downcase", "upcase", "chomp", "bytesize"].includes?(node.name) && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, node.name)
        s_op = case node.name
               when "strip"    then NativeId::StringStrip
               when "downcase" then NativeId::StringDowncase
               when "upcase"   then NativeId::StringUpcase
               when "chomp"    then NativeId::StringChomp
               when "bytesize" then NativeId::StringSize
               else                 NativeId::StringStrip
               end
        str_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(1)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, s_op)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(str_reg)
        allocator.free_temp(seq_base)
        return dest
      end

      # String#byte_at(idx)
      if node.name == "byte_at" && node.obj && node.args.size == 1 && !user_type_defines_method?(node.obj, "byte_at")
        str_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        idx_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StringByteAt))
        allocator.free_temp(str_reg)
        allocator.free_temp(idx_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        return dest
      end

      # String#replace / gsub / sub (old_sub, new_sub)
      if ["replace", "gsub", "sub"].includes?(node.name) && node.obj && node.args.size == 2 && !user_type_defines_method?(node.obj, node.name)
        str_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        old_reg = compile_node(node.args[0], allocator, instructions, fn)
        new_reg = compile_node(node.args[1], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, old_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, new_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StringReplace))
        allocator.free_temp(str_reg)
        allocator.free_temp(old_reg)
        allocator.free_temp(new_reg)
        3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
        return dest
      end

      # String helper methods: starts_with?, ends_with?, includes?, split
      if ["starts_with?", "ends_with?", "includes?", "split"].includes?(node.name) && node.obj && !user_type_defines_method?(node.obj, node.name)
        s_op = case node.name
               when "starts_with?" then NativeId::StringStartsWith
               when "ends_with?"   then NativeId::StringEndsWith
               when "includes?"    then NativeId::StringIncludes
               when "split"        then NativeId::StringSplit
               else                     NativeId::StringIncludes
               end
        str_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        arg_reg = if node.args.size > 0
                    compile_node(node.args[0], allocator, instructions, fn)
                  else
                    sp_reg = allocator.alloc_temp
                    sp_idx = add_string(" ")
                    c_idx = add_constant(ConstValue.new(ConstType::String, int_val: sp_idx, str_val: " "))
                    instructions << Instruction.encode_ab_imm(Opcode::LoadConst, sp_reg, c_idx.to_u16)
                    sp_reg
                  end
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, arg_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, s_op)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(str_reg)
        allocator.free_temp(arg_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        return dest
      end

      nil
    end
  end
end
